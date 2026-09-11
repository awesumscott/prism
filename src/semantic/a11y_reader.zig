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
//!     are present).  The two sinks are complementary; both live on the same `semanticView` chassis.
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
const SemanticValue = core.SemanticValue;

/// Maximum entries in the flat transcript (nodes the viewer may observe + tombstones).
pub const MAX_ENTRIES = 64;
/// Max attenuated verbs per entry. MUST be ≥ the `Verb` enum's cardinality: a node can legitimately
/// offer every verb (each gated by a cap the viewer holds), and the A11y transcript is a DISCOVERY
/// surface — clamping below cardinality silently under-reports verbs the invoke path still enforces.
/// The comptime assert below makes that under-report unrepresentable (mirrors `wire_sink.zig` A4).
pub const MAX_ENTRY_VERBS = @typeInfo(Verb).@"enum".fields.len;
comptime {
    if (MAX_ENTRY_VERBS < @typeInfo(Verb).@"enum".fields.len)
        @compileError("MAX_ENTRY_VERBS must be >= the Verb enum cardinality so A11yReader can surface every verb a node offers");
}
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
    /// The control's own declared typed value (`SemanticValue`) — a Calendar/Stepper's current
    /// selection, independent of any `.edit`-widget text. `.none` for a control with no declared
    /// value or a sealed entry. Any text/label it carries lives in the reader's own name arena.
    typed: SemanticValue = .none,
    /// Which part of the forest the node is in: 0 = the base tree, k = the k-th floating layer in z-order
    /// (bottom first — a higher layer floats over every lower one; semantic-ui.md "What floats above the
    /// tree"). An AT announces a node with `layer > 0` as a popup, not as page content.
    layer: u8 = 0,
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
    /// The layer the next entry belongs to (0 = the base tree; bumped by each `layer` event).
    cur_layer: u8 = 0,
    /// The layer the keyboard is routed to (0 = the base tree — no floating layer owns the keys).
    key_layer: u8 = 0,

    /// Sink: a floating entry follows. Entries recorded after it carry the new `layer`; `keys` marks the
    /// layer every projection routes keys to.
    pub fn layer(self: *A11yReader, keys: bool) void {
        self.cur_layer +|= 1;
        if (keys) self.key_layer = self.cur_layer;
    }

    /// Sink: an observable node. Records a flat entry (role + name + state + attenuated verbs).
    /// Depth/nesting is intentionally discarded — the AT transcript is document-order, not a tree.
    /// The automation `id` is discarded too: the transcript reads content, it doesn't address it.
    pub fn open(self: *A11yReader, role: Role, name: []const u8, _: []const u8, state: State, actions: []const Action, caps: CapSet, _: []const u8, typed: SemanticValue) void {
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
        // The typed value's text/label is a slice of the projected tree's memory, transient like `name`:
        // copy it into the same arena so the transcript never borrows control memory (01M28T85G RISK 15).
        const stored_typed: SemanticValue = switch (typed) {
            .none, .date => typed,
            .index => |ix| .{ .index = .{ .index = ix.index, .count = ix.count, .label = self.names.push(ix.label) } },
            .text => |t| .{ .text = self.names.push(t) },
        };
        self.entries[self.n] = .{
            .role = role,
            .name = stored_name,
            .state = state,
            .verbs = vbuf[0..vn],
            .sealed = false,
            .typed = stored_typed,
            .layer = self.cur_layer,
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
            .layer = self.cur_layer,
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
        var at_layer: u8 = 0;
        for (self.entries[0..self.n]) |e| {
            if (e.layer != at_layer) { // a floating layer begins: announce it before its first node
                at_layer = e.layer;
                put(buf, &pos, if (e.layer == self.key_layer) "popup, keyboard\n" else "popup\n");
            }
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
            // Piece by piece, numbers through the infallible `decimalPadded` — never an intermediate
            // fixed buffer whose format error is swallowed (that narrated every date as a placeholder,
            // 01M28T85G BUG 2). The index is widened before the +1 so maxInt(u32) cannot overflow.
            switch (e.typed) {
                .none => {},
                .date => |d| {
                    var n: [core.DEC_MAX]u8 = undefined;
                    put(buf, &pos, " value ");
                    put(buf, &pos, core.decimalPadded(&n, d.year, 4));
                    put(buf, &pos, "-");
                    put(buf, &pos, core.decimalPadded(&n, d.month, 2));
                    put(buf, &pos, "-");
                    put(buf, &pos, core.decimalPadded(&n, d.day, 2));
                },
                .index => |ix| {
                    var n: [core.DEC_MAX]u8 = undefined;
                    put(buf, &pos, " value ");
                    put(buf, &pos, core.decimalPadded(&n, @as(u64, ix.index) + 1, 0));
                    put(buf, &pos, " of ");
                    put(buf, &pos, core.decimalPadded(&n, ix.count, 0));
                    if (ix.label.len > 0) {
                        put(buf, &pos, " \"");
                        put(buf, &pos, ix.label);
                        put(buf, &pos, "\"");
                    }
                },
                .text => |t| {
                    if (t.len > 0) {
                        put(buf, &pos, " value \"");
                        put(buf, &pos, t);
                        put(buf, &pos, "\"");
                    }
                },
            }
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
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &reader);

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
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &no_cap);
    const e_no = no_cap.slice();
    try testing.expectEqual(@as(usize, 1), e_no.len);
    try testing.expectEqual(Role.button, e_no[0].role);
    try testing.expectEqual(@as(usize, 0), e_no[0].verbs.len); // invoke attenuated away

    // With ADMIN: invoke appears.
    var with_cap = A11yReader{};
    semanticView(&btn.control, .{ .caps = .{ .held = &.{ADMIN} }, .host_focused = true, .overlay = null }, &with_cap);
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
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &capless);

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
    semanticView(&panel.control, .{ .caps = .{ .held = &.{SECRET} }, .host_focused = true, .overlay = null }, &holder);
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
    semanticView(&pw.control, .{ .host_focused = true, .overlay = null }, &reader);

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
    btn.control.focused = true;
    btn.control.sem_state = .{ .checked = false, .disabled = false };

    var cb = Checkbox.init("bold", true);

    var panel = StackPanel.init(&.{ &btn.control, &cb.control });

    var reader = A11yReader{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &reader);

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
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &reader);

    var buf: [1024]u8 = undefined;
    const narration = reader.narrate(&buf);

    try testing.expect(std.mem.indexOf(u8, narration, "label \"Status\"") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "button \"Submit\"") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "[invoke]") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "sealed field") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "Password") == null); // name hidden
}

// ── typed-value narration (01M28T85G BUG 2 / RISK 15) ────────────────────────────────────────────
// Every typed value must reach BOTH human-facing sinks in full. The date used to be formatted into a
// buffer one byte too small, so the swallowed format error made every date narrate as " value <date>"
// and no test asserted either sink's typed output at all.
const Calendar = controls.Calendar;
const Stepper = controls.Stepper;
const SemanticText = @import("text_sink.zig").SemanticText;

test "typed narration: a Calendar's date and a Stepper's step reach BOTH sinks in full (01M28T85G BUG 2)" {
    var cal = Calendar.init(2026, 9);
    cal.setDay(11);
    var step = Stepper.init(5, 3);
    var panel = StackPanel.init(&.{ &cal.control, &step.control });

    var reader = A11yReader{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &reader);
    var buf: [1024]u8 = undefined;
    const narration = reader.narrate(&buf);
    try testing.expect(std.mem.indexOf(u8, narration, " value 2026-09-11") != null);
    try testing.expect(std.mem.indexOf(u8, narration, " value 4 of 5") != null); // 0-based index 3 ⇒ "4 of 5"
    try testing.expect(std.mem.indexOf(u8, narration, "<date>") == null);

    var outline = SemanticText{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &outline);
    try testing.expect(std.mem.indexOf(u8, outline.slice(), " @2026-09-11") != null);
    try testing.expect(std.mem.indexOf(u8, outline.slice(), " @4/5") != null);
}

/// A leaf whose declared typed value is whatever `typed_fixture` holds — the shapes no shipping
/// control produces yet (a labelled index, an index at the u32 edge, free text) but every sink must.
var typed_fixture: SemanticValue = .none;
fn fixtureSemanticValue(_: *const Control) SemanticValue {
    return typed_fixture;
}

test "typed narration: a long index label, an index at maxInt(u32) and free text narrate whole in both sinks, and the reader owns its copy (01M28T85G RISK 15)" {
    var label_src: [48]u8 = undefined;
    @memcpy(&label_src, "the forty-eight byte step label nobody clamps!!!");
    var tb = TextBlock.init("x");
    var vt = tb.control.vtable.*;
    vt.semanticValue = fixtureSemanticValue;
    tb.control.vtable = &vt;

    typed_fixture = .{ .index = .{ .index = std.math.maxInt(u32), .count = std.math.maxInt(u32), .label = &label_src } };
    var reader = A11yReader{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &reader);
    var outline = SemanticText{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &outline);
    // The reader keeps the label in its OWN arena — clobbering the control's memory after the walk must
    // not change what it narrates (it used to store the borrowed slice as-is).
    @memset(&label_src, 'Z');
    var buf: [1024]u8 = undefined;
    const narration = reader.narrate(&buf);
    try testing.expect(std.mem.indexOf(u8, narration, " value 4294967296 of 4294967295") != null);
    try testing.expect(std.mem.indexOf(u8, narration, "the forty-eight byte step label nobody clamps!!!") != null);
    try testing.expect(std.mem.indexOf(u8, outline.slice(), " @4294967296/4294967295 \"the forty-eight byte step label nobody clamps!!!\"") != null);

    typed_fixture = .{ .text = "free text" };
    var r2 = A11yReader{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &r2);
    try testing.expect(std.mem.indexOf(u8, r2.narrate(&buf), " value \"free text\"") != null);
    typed_fixture = .none;
}

test "A11yReader A4: MAX_ENTRY_VERBS covers the full Verb cardinality (no verb under-reported)" {
    // The comptime invariant guarantees the build fails if MAX_ENTRY_VERBS < cardinality; this pins
    // the RUNTIME consequence: a node offering every verb (each cap-held) discloses all of them in
    // the transcript — the AT reader never silently under-reports a verb the invoke path enforces.
    comptime try testing.expect(MAX_ENTRY_VERBS >= @typeInfo(Verb).@"enum".fields.len);

    const ALLCAP: Cap = 1;
    const all_acts = [_]Action{
        .{ .verb = .invoke, .cap = ALLCAP },
        .{ .verb = .toggle, .cap = ALLCAP },
        .{ .verb = .set_value, .cap = ALLCAP },
        .{ .verb = .focus, .cap = ALLCAP },
        .{ .verb = .scroll, .cap = ALLCAP },
        .{ .verb = .text, .cap = ALLCAP },
    };
    var btn = Button.init("All", &all_acts);
    btn.control.name = "All";

    var reader = A11yReader{};
    semanticView(&btn.control, .{ .caps = .{ .held = &.{ALLCAP} }, .host_focused = true, .overlay = null }, &reader);
    try testing.expect(!reader.overflowed); // every verb fit — no silent clamp
    const entries = reader.slice();
    try testing.expectEqual(@as(usize, 1), entries.len);
    try testing.expectEqual(@typeInfo(Verb).@"enum".fields.len, entries[0].verbs.len); // ALL verbs disclosed
}
