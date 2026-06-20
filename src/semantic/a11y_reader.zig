//! `A11yReader` — an AT-style accessibility consumer driven off `semanticView`.
//!
//! Purpose: prove the a11y thesis by realizing a SCREEN-READER-STYLE sink that projects the same
//! capability-shaped tree into a linear reading-order transcript — one record per observable node,
//! each carrying role + name + state + attenuated verbs. The transcript is what an AT (screen
//! reader, agent overlay, braille driver) consumes: a flat, reading-order sequence of "what the
//! viewer is allowed to know", derived from `semanticView` without any post-filter.
//!
//! Relationship to the agent-substrate consumer (`SemanticWire`):
//!   • `SemanticWire` emits TYPED, structured events for cross-process transport (paged over IPC).
//!     It preserves the open/close NESTING so a reader can reconstruct the tree hierarchy.
//!   • `A11yReader` FLATTENS the tree into a reading-order list — the AT model (a screen reader
//!     speaks each focusable node in document order; hierarchy is redundant once the semantic labels
//!     are present). The two sinks are complementary; both live on the same `semanticView` chassis.
//!
//! Redaction guarantee (the load-bearing property): `semanticView` NEVER calls `open` for an
//! unobservable + non-tombstoned node, and never descends into its subtree. Therefore `A11yReader`
//! never receives — and can never record — a redacted node's name or value. The assertion test in
//! this file proves this structurally (the secret name is absent from the raw `Entry` bytes, not
//! merely filtered out after the fact).
//!
//! Tombstoned nodes (unobservable but existence-disclosed) appear as a SEALED entry: role is
//! present (so a screen reader can say "there is a hidden field here"), but name and verbs are
//! empty. This mirrors `SemanticText`'s `<sealed: role>` marker.

const std = @import("std");
const core = @import("../core/core.zig");
const Role = core.Role;
const State = core.State;
const Action = core.Action;
const CapSet = core.CapSet;
const Verb = core.Verb;
const Cap = core.Cap;

/// Maximum entries in the flat transcript (nodes the viewer may observe + tombstones).
pub const MAX_ENTRIES = 64;
/// Maximum verbs per entry (attenuated to caps the viewer holds).
pub const MAX_ENTRY_VERBS = 4;
/// Maximum total name bytes (sum across all entries; fixed-budget arena).
pub const NAME_ARENA_CAP = 1024;

/// A name arena backed by a fixed buffer — the same FixedBuf discipline the rest of prism uses.
const NameArena = struct {
    buf: [NAME_ARENA_CAP]u8 = undefined,
    len: usize = 0,

    /// Append `s` and return a slice into the arena. Clamps silently if full.
    fn push(self: *NameArena, s: []const u8) []const u8 {
        const start = self.len;
        const cap = @min(s.len, NAME_ARENA_CAP - self.len);
        @memcpy(self.buf[start .. start + cap], s[0..cap]);
        self.len += cap;
        return self.buf[start .. start + cap];
    }
};

/// One AT-style transcript entry (one observable node in reading order).
pub const Entry = struct {
    /// The semantic role (button, field, label, …).
    role: Role,
    /// The node's name. Empty for sealed (tombstoned) entries — the name is hidden, not the node.
    name: []const u8,
    /// Observed state (focused, checked, …).
    state: State,
    /// Cap-attenuated verbs this viewer may invoke on the node.
    verbs: []const Verb,
    /// True iff this entry represents a tombstoned (sealed) node: the node exists but the viewer
    /// does NOT hold its `observe_cap` — only its existence (role) is disclosed. A screen reader
    /// may announce "sealed field" without revealing any content.
    sealed: bool,
};

/// The AT-style accessibility consumer. Implements the `open`/`tomb`/`close` sink protocol that
/// `semanticView` drives. Produces a FLAT, reading-order `[]Entry` transcript — the document-order
/// sequence a screen reader / AT walks. Tombstoned (sealed) nodes appear as an entry with
/// `sealed = true` and empty `name`; non-tombstoned redacted nodes are NEVER received (the
/// projection's silence rule ensures they are not walked at all).
pub const A11yReader = struct {
    entries: [MAX_ENTRIES]Entry = undefined,
    n: usize = 0,
    names: NameArena = .{},
    /// Per-entry verb storage. `Entry.verbs` slices into this (stable for the reader's lifetime).
    verb_buf: [MAX_ENTRIES][MAX_ENTRY_VERBS]Verb = undefined,
    overflowed: bool = false,

    /// Sink: an observable node. Records a flat entry (role + name + state + attenuated verbs).
    /// Depth/nesting is intentionally discarded — the AT transcript is document-order, not a tree.
    pub fn open(self: *A11yReader, role: Role, name: []const u8, state: State, actions: []const Action, caps: CapSet) void {
        if (self.n >= MAX_ENTRIES) {
            self.overflowed = true;
            return;
        }
        const stored_name = self.names.push(name);
        // Cap-attenuate verbs: a viewer never sees a verb whose cap it doesn't hold.
        var vbuf = &self.verb_buf[self.n];
        var vn: usize = 0;
        for (actions) |a| {
            if (!caps.has(a.cap)) continue;
            if (vn >= MAX_ENTRY_VERBS) {
                self.overflowed = true;
                break;
            }
            vbuf[vn] = a.verb;
            vn += 1;
        }
        self.entries[self.n] = .{
            .role = role,
            .name = stored_name,
            .state = state,
            .verbs = vbuf[0..vn],
            .sealed = false,
        };
        self.n += 1;
    }

    /// Sink: a tombstoned (sealed) node. The node is unobservable but existence-disclosed. The AT
    /// transcript records its role only — the name stays hidden (the secret does NOT leak).
    pub fn tomb(self: *A11yReader, role: Role) void {
        if (self.n >= MAX_ENTRIES) {
            self.overflowed = true;
            return;
        }
        self.entries[self.n] = .{
            .role = role,
            .name = "",
            .state = .{},
            .verbs = &.{},
            .sealed = true,
        };
        self.n += 1;
    }

    /// Sink: end of an opened node's children. A flat reader discards nesting, so this is a no-op
    /// (the depth is irrelevant to a reading-order transcript).
    pub fn close(self: *A11yReader, role: Role) void {
        _ = self;
        _ = role; // flat projection discards nesting depth
    }

    /// The recorded entries in reading order.
    pub fn slice(self: *const A11yReader) []const Entry {
        return self.entries[0..self.n];
    }

    /// Format the transcript as a human-readable AT narration into `buf` (allocator-free).
    /// Format per entry: "<role> <name> [state…] [verbs…]" (sealed: "sealed <role>").
    /// Returns the slice of `buf` that was written.
    pub fn narrate(self: *const A11yReader, buf: []u8) []const u8 {
        var pos: usize = 0;
        const put = struct {
            fn s(b: []u8, at: *usize, txt: []const u8) void {
                const space = if (at.* < b.len) b.len - at.* else 0;
                const cap = @min(txt.len, space);
                @memcpy(b[at.* .. at.* + cap], txt[0..cap]);
                at.* += cap;
            }
        }.s;
        for (self.entries[0..self.n]) |e| {
            if (e.sealed) {
                put(buf, &pos, "sealed ");
                put(buf, &pos, @tagName(e.role));
                put(buf, &pos, "\n");
                continue;
            }
            put(buf, &pos, @tagName(e.role));
            if (e.name.len > 0) {
                put(buf, &pos, " \"");
                put(buf, &pos, e.name);
                put(buf, &pos, "\"");
            }
            if (e.state.focused) put(buf, &pos, " focused");
            if (e.state.checked) put(buf, &pos, " checked");
            if (e.state.disabled) put(buf, &pos, " disabled");
            for (e.verbs) |v| {
                put(buf, &pos, " [");
                put(buf, &pos, @tagName(v));
                put(buf, &pos, "]");
            }
            put(buf, &pos, "\n");
        }
        return buf[0..@min(pos, buf.len)];
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const semanticView = @import("projection.zig").semanticView;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const Button = controls.Button;
const Checkbox = controls.Checkbox;
const StackPanel = controls.StackPanel;
const Control = core.Control;

test "A11yReader: reading-order transcript matches expected roles and names" {
    // Build a small tree: group > [label "title", button "Save" (public invoke), toggle "wrap text"]
    var lbl = TextBlock.init("title");
    lbl.control.role = .label;
    lbl.control.name = "title";

    var btn = Button.init("Save", &.{.{ .verb = .invoke }});
    // Button.init sets role .button; set name explicitly for the semantic face.
    btn.control.name = "Save";

    var cb = Checkbox.init("wrap text", false);
    // Checkbox role is .toggle (set by Checkbox.init).

    var panel = StackPanel.init(&.{ &lbl.control, &btn.control, &cb.control });
    panel.control.role = .group;
    panel.control.name = "settings";

    var reader = A11yReader{};
    semanticView(&panel.control, .{}, &reader);

    const entries = reader.slice();
    // Expected reading order: group "settings", label "title", button "Save", toggle "wrap text"
    // (group is opened first, then children in order, then closed — but close is a no-op here).
    try testing.expect(entries.len >= 4);
    try testing.expectEqual(Role.group, entries[0].role);
    try testing.expect(std.mem.eql(u8, "settings", entries[0].name));
    try testing.expectEqual(Role.label, entries[1].role);
    try testing.expect(std.mem.eql(u8, "title", entries[1].name));
    try testing.expectEqual(Role.button, entries[2].role);
    try testing.expect(std.mem.eql(u8, "Save", entries[2].name));
    // Save has a public invoke — verify the verb appears in the attenuated set.
    try testing.expectEqual(@as(usize, 1), entries[2].verbs.len);
    try testing.expectEqual(Verb.invoke, entries[2].verbs[0]);
    try testing.expectEqual(Role.toggle, entries[3].role);
    try testing.expect(std.mem.eql(u8, "wrap text", entries[3].name));
}

test "A11yReader: cap-attenuation — an ADMIN-gated verb is absent without the cap" {
    const ADMIN: Cap = 3;
    var btn = Button.init("Delete", &.{.{ .verb = .invoke, .cap = ADMIN }});
    btn.control.name = "Delete";

    // Without ADMIN: button visible (PUBLIC observe_cap), but invoke is absent.
    var no_cap = A11yReader{};
    semanticView(&btn.control, .{}, &no_cap);
    const e_no = no_cap.slice();
    try testing.expectEqual(@as(usize, 1), e_no.len);
    try testing.expectEqual(Role.button, e_no[0].role);
    try testing.expectEqual(@as(usize, 0), e_no[0].verbs.len); // invoke attenuated away

    // With ADMIN: invoke appears.
    var with_cap = A11yReader{};
    semanticView(&btn.control, .{ .held = &.{ADMIN} }, &with_cap);
    const e_with = with_cap.slice();
    try testing.expectEqual(@as(usize, 1), e_with.len);
    try testing.expectEqual(@as(usize, 1), e_with[0].verbs.len);
    try testing.expectEqual(Verb.invoke, e_with[0].verbs[0]);
}

// ── THE LOAD-BEARING TEST ────────────────────────────────────────────────────────────────────────
// A non-tombstoned redacted node's name must NOT appear in the transcript — not even as a partial
// byte match in the raw Entry name arena. This is structural: `semanticView` never calls `open`
// for such a node, so the name bytes are never handed to `A11yReader.open` at all.
// The REVERT-PROOF at the end confirms the guard isn't vacuous: the SAME tree WITH the cap DOES
// put the name into the transcript (proving the name was present in the source tree all along).
test "A11yReader LOAD-BEARING: redacted subtree name NEVER enters the transcript" {
    const SECRET: Cap = 7;

    // A field that requires SECRET to observe, NOT tombstoned ⇒ silence (not even a sealed marker).
    var secret_field = TextBlock.init("k");
    secret_field.control.role = .field;
    secret_field.control.name = "API key"; // this name must never appear in a capless transcript
    secret_field.control.observe_cap = SECRET;
    // tombstone is false (the default) ⇒ redacted+silent, NOT redacted+sealed

    // A publicly-observable sibling.
    var public_lbl = TextBlock.init("x");
    public_lbl.control.role = .label;
    public_lbl.control.name = "public";

    var panel = StackPanel.init(&.{ &public_lbl.control, &secret_field.control });

    // ── capless viewer: "API key" must be ABSENT ──────────────────────────────────────────────────
    var capless = A11yReader{};
    semanticView(&panel.control, .{}, &capless);

    // 1. Check the Entry slice — no entry has "API key" as name.
    for (capless.slice()) |e| {
        try testing.expect(!std.mem.eql(u8, e.name, "API key"));
        try testing.expect(std.mem.indexOf(u8, e.name, "API") == null);
    }

    // 2. Check the raw name ARENA bytes — the secret name bytes must not exist there at all.
    //    This is the structural guarantee: the arena only receives what `open()` was called with,
    //    and `open()` is only called for observable nodes. The name was never handed over.
    const arena_bytes = capless.names.buf[0..capless.names.len];
    try testing.expect(std.mem.indexOf(u8, arena_bytes, "API key") == null);

    // 3. Verify the public sibling IS present (the transcript isn't vacuously empty).
    var found_public = false;
    for (capless.slice()) |e| {
        if (std.mem.eql(u8, e.name, "public")) found_public = true;
    }
    try testing.expect(found_public);

    // 4. No sealed marker either (tombstone = false ⇒ pure silence).
    for (capless.slice()) |e| {
        try testing.expect(!e.sealed);
    }

    // ── REVERT-PROOF: the SAME tree with SECRET DOES put "API key" in the transcript ────────────
    var holder = A11yReader{};
    semanticView(&panel.control, .{ .held = &.{SECRET} }, &holder);
    var found_key = false;
    for (holder.slice()) |e| {
        if (std.mem.eql(u8, e.name, "API key")) found_key = true;
    }
    try testing.expect(found_key); // "API key" is reachable from the tree; the redaction is active
    const holder_arena = holder.names.buf[0..holder.names.len];
    try testing.expect(std.mem.indexOf(u8, holder_arena, "API key") != null);
}

test "A11yReader: tombstoned (sealed) node appears as a sealed entry with empty name" {
    const SECRET: Cap = 5;
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password"; // must NOT appear in the entry
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // existence-disclosed: a sealed marker is emitted

    var reader = A11yReader{};
    semanticView(&pw.control, .{}, &reader);

    const entries = reader.slice();
    try testing.expectEqual(@as(usize, 1), entries.len);
    try testing.expectEqual(Role.field, entries[0].role);
    try testing.expect(entries[0].sealed);
    try testing.expectEqualSlices(u8, "", entries[0].name); // sealed ⇒ name hidden
    // Confirm "password" is not in the name arena either (structural, not filtered).
    const arena = reader.names.buf[0..reader.names.len];
    try testing.expect(std.mem.indexOf(u8, arena, "password") == null);
}

test "A11yReader: state fields (focused, checked, disabled) are preserved in the entry" {
    var btn = Button.init("OK", &.{.{ .verb = .invoke }});
    btn.control.name = "OK";
    btn.control.sem_state = .{ .focused = true, .checked = false, .disabled = false };

    var cb = Checkbox.init("bold", true);

    var panel = StackPanel.init(&.{ &btn.control, &cb.control });

    var reader = A11yReader{};
    semanticView(&panel.control, .{}, &reader);

    const entries = reader.slice();
    // Find the button entry and assert focused = true.
    var found_btn = false;
    var found_cb = false;
    for (entries) |e| {
        if (e.role == .button and std.mem.eql(u8, e.name, "OK")) {
            try testing.expect(e.state.focused);
            found_btn = true;
        }
        if (e.role == .toggle and std.mem.eql(u8, e.name, "bold")) {
            try testing.expect(e.state.checked);
            found_cb = true;
        }
    }
    try testing.expect(found_btn);
    try testing.expect(found_cb);
}

test "A11yReader: narrate() produces human-readable AT output, sealed nodes show as 'sealed <role>'" {
    const SECRET: Cap = 11;

    var lbl = TextBlock.init("Status");
    lbl.control.role = .label;
    lbl.control.name = "Status";

    var btn = Button.init("Submit", &.{.{ .verb = .invoke }});
    btn.control.name = "Submit";

    var hidden = TextBlock.init("k");
    hidden.control.role = .field;
    hidden.control.name = "Password";
    hidden.control.observe_cap = SECRET;
    hidden.control.tombstone = true; // sealed marker

    var panel = StackPanel.init(&.{ &lbl.control, &btn.control, &hidden.control });

    var reader = A11yReader{};
    semanticView(&panel.control, .{}, &reader);

    var buf: [1024]u8 = undefined;
    const narration = reader.narrate(&buf);

    try testing.expect(std.mem.indexOf(u8, narration, "label \"Status\"") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "button \"Submit\"") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "[invoke]") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "sealed field") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "Password") == null); // name hidden
}

// ── Card in semantic + a11y projection ──────────────────────────────────────────────────────────
// Card: role = .group, name = title. The a11y reader MUST surface the title as the Card's name and
// expose its child content under the group. This test also acts as the projection smoke-test for Card.
test "A11yReader: Card exposes role=group with its title as name, child content reachable" {
    const Card = controls.Card;
    var body = TextBlock.init("body text");
    body.control.role = .label;
    body.control.name = "body text";

    var card = Card.init("My Card", &body.control);
    // Card.init already sets role = .group and name = "My Card" — verified below.

    var reader = A11yReader{};
    semanticView(&card.control, .{}, &reader);

    const entries = reader.slice();
    // The transcript: group "My Card" → label "body text"
    // (card is opened first as a group, then its one child)
    try testing.expect(entries.len >= 2);

    // First entry: the Card itself — role=group, name=title.
    var found_card = false;
    for (entries) |e| {
        if (e.role == .group and std.mem.eql(u8, e.name, "My Card")) {
            found_card = true;
            try testing.expect(!e.sealed);
        }
    }
    try testing.expect(found_card);

    // Card's child (label) must also appear in the transcript.
    var found_body = false;
    for (entries) |e| {
        if (e.role == .label and std.mem.eql(u8, e.name, "body text")) {
            found_body = true;
        }
    }
    try testing.expect(found_body);
}

// ── REVERT-PROOF for Card a11y ─────────────────────────────────────────────────────────────────
// The group-role + title-name property is load-bearing for AT identification of Card regions.
// This test fails if Card.init is changed to not set `role = .group` or `name = title`.
test "A11yReader REVERT-PROOF: Card role=group + name=title are the semantic identity (not layout-only)" {
    const Card = controls.Card;
    var stub = TextBlock.init("x");
    const card = Card.init("Notifications", &stub.control);

    // Structural: the control's semantic face must carry group+title before projection.
    try testing.expectEqual(Role.group, card.control.role);
    try testing.expectEqualStrings("Notifications", card.control.name);

    // Projection: the a11y reader surfaces it as the group "Notifications".
    var reader = A11yReader{};
    semanticView(&card.control, .{}, &reader);
    var found = false;
    for (reader.slice()) |e| {
        if (e.role == .group and std.mem.eql(u8, e.name, "Notifications")) found = true;
    }
    try testing.expect(found);
}

// ── TreeView in the a11y projection ─────────────────────────────────────────────────────────────
// TreeView: role = .list; each visible row is a .listitem with name = the node's label. A collapsed
// branch's children are NOT projected (the ruling: only visible rows in the semantic tree).
test "A11yReader: TreeView projects as list with listitem children (expanded rows only)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const TreeView = controls.TreeView;
    const TreeNode = controls.TreeNode;

    var src_kids = [_]TreeNode{ .{ .label = "alpha" }, .{ .label = "beta" } };
    var roots = [_]TreeNode{
        .{ .label = "src", .children = &src_kids, .expanded = false }, // collapsed ⇒ children not projected
        .{ .label = "docs" },
    };
    var tv = try TreeView.init(arena.allocator(), &roots);

    var reader = A11yReader{};
    semanticView(&tv.control, .{}, &reader);

    const entries = reader.slice();

    // The top-level list node itself must appear.
    var found_list = false;
    for (entries) |e| {
        if (e.role == .list) found_list = true;
    }
    try testing.expect(found_list);

    // The two visible root rows must appear as listitems.
    var found_src = false;
    var found_docs = false;
    for (entries) |e| {
        if (e.role == .listitem and std.mem.eql(u8, e.name, "src")) found_src = true;
        if (e.role == .listitem and std.mem.eql(u8, e.name, "docs")) found_docs = true;
    }
    try testing.expect(found_src);
    try testing.expect(found_docs);

    // Collapsed children "alpha"/"beta" must NOT appear (the ruling: collapse = not projected).
    for (entries) |e| {
        try testing.expect(!std.mem.eql(u8, e.name, "alpha"));
        try testing.expect(!std.mem.eql(u8, e.name, "beta"));
    }
}

// ── REVERT-PROOF for TreeView a11y ──────────────────────────────────────────────────────────────
// Expanding a branch makes its children enter the projected tree. If the collapse/expand ruling
// were violated (all nodes projected regardless of expansion), the REVERT-PROOF child test would
// still find "alpha" even when the branch is collapsed — so we prove both directions.
test "A11yReader REVERT-PROOF: TreeView collapsed children absent, expanded children present" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const TreeView = controls.TreeView;
    const TreeNode = controls.TreeNode;

    var kids = [_]TreeNode{.{ .label = "child-a" }};
    var roots = [_]TreeNode{.{ .label = "parent", .children = &kids, .expanded = false }};
    var tv = try TreeView.init(arena.allocator(), &roots);

    // Collapsed: "child-a" must NOT appear.
    var reader1 = A11yReader{};
    semanticView(&tv.control, .{}, &reader1);
    for (reader1.slice()) |e| {
        try testing.expect(!std.mem.eql(u8, e.name, "child-a"));
    }

    // Expand the branch and rebuild.
    roots[0].expanded = true;
    try tv.rebuild();

    // Now "child-a" MUST appear (proves the expansion gate is in the projection, not a no-op).
    var reader2 = A11yReader{};
    semanticView(&tv.control, .{}, &reader2);
    var found_child = false;
    for (reader2.slice()) |e| {
        if (std.mem.eql(u8, e.name, "child-a")) found_child = true;
    }
    try testing.expect(found_child);
}

// ── TableView in the a11y projection ────────────────────────────────────────────────────────────
// TableView: role = .list; each data row is a .listitem with name = its first cell. The header row
// is chrome (not a semantic listitem). The selected row's `selected` state is set in the face.
test "A11yReader: TableView projects as list with listitem rows, first-cell as name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const TableView = controls.TableView;
    const Column = controls.Column;

    const cols = [_]Column{ .{ .title = "Name", .width = 10 }, .{ .title = "Size", .width = 8 } };
    const row0 = [_][]const u8{ "README", "1 KB" };
    const row1 = [_][]const u8{ "main.zig", "8 KB" };
    const rows = [_][]const []const u8{ &row0, &row1 };

    var tv = try TableView.init(arena.allocator(), &cols, &rows);

    var reader = A11yReader{};
    semanticView(&tv.control, .{}, &reader);

    const entries = reader.slice();

    // The top-level list node.
    var found_list = false;
    for (entries) |e| {
        if (e.role == .list) found_list = true;
    }
    try testing.expect(found_list);

    // Both data rows appear as listitems, named by the first cell.
    var found_readme = false;
    var found_main = false;
    for (entries) |e| {
        if (e.role == .listitem and std.mem.eql(u8, e.name, "README")) found_readme = true;
        if (e.role == .listitem and std.mem.eql(u8, e.name, "main.zig")) found_main = true;
    }
    try testing.expect(found_readme);
    try testing.expect(found_main);
}

// ── TextInput in the a11y projection ────────────────────────────────────────────────────────────
// TextInput: role = .field, focusable, name-settable. An AT must be able to name the field (via
// a label association — the caller sets `control.name` or pairs it with a label control).
test "A11yReader: TextInput with a name projects as a named field" {
    const TextInput = controls.TextInput;
    var field = TextInput.init();
    field.control.name = "Email address"; // the caller assigns the accessible name (label association)

    var reader = A11yReader{};
    semanticView(&field.control, .{}, &reader);

    const entries = reader.slice();
    try testing.expect(entries.len >= 1);

    var found = false;
    for (entries) |e| {
        if (e.role == .field and std.mem.eql(u8, e.name, "Email address")) {
            found = true;
            // A TextInput is focusable — the AT can navigate to it.
        }
    }
    try testing.expect(found);
}

test "A11yReader: TextInput focused state is reflected in the transcript" {
    const TextInput = controls.TextInput;
    var field = TextInput.init();
    field.control.name = "Search";
    field.control.sem_state = .{ .focused = true };

    var reader = A11yReader{};
    semanticView(&field.control, .{}, &reader);

    const entries = reader.slice();
    var found_focused = false;
    for (entries) |e| {
        if (e.role == .field and std.mem.eql(u8, e.name, "Search")) {
            try testing.expect(e.state.focused);
            found_focused = true;
        }
    }
    try testing.expect(found_focused);

    // And the narrate() output must include "focused".
    var buf: [512]u8 = undefined;
    const narr = reader.narrate(&buf);
    try testing.expect(std.mem.indexOf(u8, narr, "focused") != null);
}

// ── Menu / ContextMenu in the a11y projection ───────────────────────────────────────────────────
// ContextMenu: role = .list. Its items are DRAWN but NOT exposed as retained child Controls in this
// version (childrenFn returns &.{} — "semantic rows are a later track", per the inline comment).
// This test documents the CURRENT projection boundary: the ContextMenu itself is a list-role node
// reachable by the AT, but individual items are not yet listitem children.
//
// FOLLOW-ON NOTE: when ContextMenu gains retained listitem children (the "later track"), the test
// below will pass with additional listitem entries; add assertions for those here at that time.
test "A11yReader: ContextMenu projects as a list node (item-level follow-on deferred)" {
    const ContextMenu = controls.ContextMenu;
    const ContextMenuItem = controls.ContextMenuItem;

    const items = [_]ContextMenuItem{
        .{ .menu_item = .{ .label = "Cut" } },
        .{ .menu_item = .{ .label = "Copy" } },
        .{ .menu_item = .{ .label = "Paste" } },
    };
    var cm = ContextMenu.init(&items);

    var reader = A11yReader{};
    semanticView(&cm.control, .{}, &reader);

    const entries = reader.slice();

    // The ContextMenu itself must project as a list node (AT can announce "context menu").
    var found_list = false;
    for (entries) |e| {
        if (e.role == .list) found_list = true;
    }
    try testing.expect(found_list);
    // Item-level projection is a follow-on (childrenFn currently returns &.{}).
    // When items become listitem children, add found_cut/found_copy/found_paste assertions here.
}

// ── Semantic group-of-listitems: the composable menu pattern ─────────────────────────────────────
// A caller who wants full a11y listitem coverage for a menu builds explicit listitem Controls (e.g.
// TextBlocks with role = .listitem set). This test demonstrates the pattern and proves the a11y
// reader projects them correctly, providing the reference model for when ContextMenu grows retained
// children (the "later track" noted in context_menu.zig).
test "A11yReader: group of explicit listitems projects all items (the composable menu pattern)" {
    // Three menu entries modelled as TextBlocks with role = .listitem (the canonical shape).
    var cut = TextBlock.init("Cut");
    cut.control.role = .listitem;
    cut.control.name = "Cut";
    var copy = TextBlock.init("Copy");
    copy.control.role = .listitem;
    copy.control.name = "Copy";
    var paste = TextBlock.init("Paste");
    paste.control.role = .listitem;
    paste.control.name = "Paste";

    // A group container acting as the "menu".
    var menu_panel = StackPanel.init(&.{ &cut.control, &copy.control, &paste.control });
    menu_panel.control.role = .list;
    menu_panel.control.name = "Edit menu";

    var reader = A11yReader{};
    semanticView(&menu_panel.control, .{}, &reader);

    const entries = reader.slice();

    // The list container and all three items must appear.
    var found_list = false;
    var found_cut = false;
    var found_copy = false;
    var found_paste = false;
    for (entries) |e| {
        if (e.role == .list) found_list = true;
        if (e.role == .listitem and std.mem.eql(u8, e.name, "Cut")) found_cut = true;
        if (e.role == .listitem and std.mem.eql(u8, e.name, "Copy")) found_copy = true;
        if (e.role == .listitem and std.mem.eql(u8, e.name, "Paste")) found_paste = true;
    }
    try testing.expect(found_list);
    try testing.expect(found_cut);
    try testing.expect(found_copy);
    try testing.expect(found_paste);
}
