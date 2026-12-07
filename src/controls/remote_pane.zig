//! `remote_pane` — the prism-pure CONSUMER substrate for embedding ANOTHER program's cap-gated semantic
//! projection, plus the `RemotePane` control that renders it into a sub-rectangle (Enix's semantic-embed.md S1).
//!
//! Two layers live here, both platform-free + host-tested (no syscalls, no crt0):
//!
//!   1. The reconstruct→render CORE — `ReconNode`, `reconstruct(bytes, out)`, `renderInto(nodes, surface,
//!      rect)`. Decode a serialized cap-gated projection (`prism.SemWireReader` over the exact bytes the
//!      WIN_SEM_READ wire pages) back into a typed node tree, query it, and render it to a cell `Surface`
//!      CLIPPED to an arranged rect. The cap discipline survives the hop by CONSTRUCTION: a redacted subtree
//!      was omitted before `serialize`, so its bytes never reach `reconstruct` — there is nothing here to
//!      filter; the secret simply isn't in the stream. (This core was MOVED here from `user/semview_core.zig`,
//!      which now thin-delegates — one home, no duplication; the move keeps prism platform-free because the
//!      core only ever imported `prism` itself.)
//!
//!   2. The `RemotePane` CONTROL — a `Control` holding a remote window's `(handle, cap-set)` and the bytes
//!      of its public projection; on render it reconstructs + draws clipped to `control.rect`. A `Control`
//!      like any other, so it composes into a host tree (e.g. a `SplitView` half). It is `semview`'s
//!      reconstruct→render path packaged as a composable, sub-rectangle-clipped control. RemotePane RELOCATES
//!      NOTHING and adds ZERO trust surface on the projection leg: it is a pure consumer of the already-
//!      serialized, already-redacted PUBLIC projection (Enix's semantic-embed.md "no new trust boundary").

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const semantic = @import("../semantic/semantic.zig");
const draw = @import("../render/draw.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const unicode = @import("../text/unicode.zig");

const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Role = core.Role;
const State = core.State;
const Verb = core.Verb;
const SemWireReader = semantic.SemWireReader;

// ── the reconstruct→render core ───────────────────────────────────────────────────────────────────

/// One reconstructed semantic node — the consumer's typed re-materialization of a producer's projected
/// `Control`. `depth` is the tree level (0 = the projection root), recovered from the open/close balance
/// of the event stream, so a consumer can re-render the hierarchy (indented cell render, a TreeView, …).
/// `tomb` marks an existence-disclosed-but-redacted node (a sealed marker: role only, no name). `verbs`
/// is the cap-ATTENUATED verb set the producer let this viewer see — the consumer can offer exactly those
/// as WIN_SEM_INVOKE targets (S4), never a verb the projection hid.
pub const ReconNode = struct {
    role: Role = .group,
    name_buf: [NAME_CAP]u8 = @splat(0),
    name_len: u8 = 0,
    id_buf: [core.ID_MAX]u8 = @splat(0),
    id_len: u8 = 0,
    /// The node's LIVE display value ("" = none) — a `TextInput`'s typed buffer, distinct from `name`
    /// (the static label, which an edit never changes). See `wire_sink.zig`'s `Event.value` doc: sourced
    /// from the producer's `Control.vtable.widget(node).text`, so a masked field's value is already
    /// starred here, never the secret.
    value_buf: [VALUE_CAP]u8 = @splat(0),
    value_len: u8 = 0,
    state: State = .{},
    depth: u8 = 0,
    /// Which part of the producer's forest the node is in: 0 = the base tree, k = the k-th floating
    /// overlay layer in z-order (bottom first; Enix's semantic-ui.md "What floats above the tree"). `depth` is
    /// relative to the node's own layer root, so an open menu's root is depth 0 in its layer.
    layer: u8 = 0,
    tomb: bool = false,
    verbs: [MAX_VERBS_WIRE]Verb = undefined,
    verb_n: u8 = 0,
    // The producer's own declared typed value (core.SemanticValue) — e.g. a remote Calendar's selected
    // date, a remote Stepper's current step. Stored FIELD-WISE (not as a `SemanticValue` holding a live
    // slice) because `ReconNode` is copied by VALUE into `out[n]` during reconstruction — a slice
    // captured before that copy would keep pointing at the pre-copy storage, the same "self-referential
    // struct" trap `name_buf`/`id_buf`/`value_buf` sidestep by exposing an ACCESSOR over a fixed array
    // instead of a stored slice. `typedValue()` below reconstructs the union fresh on every call.
    typed_tag: TypedTag = .none,
    typed_year: u16 = 0,
    typed_month: std.time.epoch.Month = .jan,
    typed_day: u8 = 0,
    typed_index: u32 = 0,
    typed_count: u32 = 0,
    typed_label_buf: [VALUE_CAP]u8 = @splat(0),
    typed_label_len: u8 = 0,

    pub const TypedTag = enum(u8) { none, date, index, text };

    /// Max reconstructed node-name bytes. The wire allows up to 255; a representative UI tree's names are
    /// short, so 48 is ample and keeps `ReconNode` small (the consumer holds a fixed `[MAX_NODES]` array).
    pub const NAME_CAP = 48;
    /// Max reconstructed node-value bytes — sized like `NAME_CAP` (a representative embedded field's live
    /// text, e.g. a shell's command line, is short; a longer value clamps rather than blowing up ReconNode).
    pub const VALUE_CAP = 48;
    /// Max cap-attenuated verbs a node carries on the wire — DERIVED from prism's `SemanticWire.MAX_VERBS`
    /// (= the Verb enum cardinality, A4). Deriving it (not a hand-pinned literal) keeps this ReconNode's
    /// verb array in lockstep with the wire's `SemWireReader.verb_scratch` cap, so the copy in `reconstruct`
    /// never clamps a verb the wire disclosed.
    pub const MAX_VERBS_WIRE = semantic.MAX_VERBS;

    pub fn name(self: *const ReconNode) []const u8 {
        return self.name_buf[0..self.name_len];
    }
    /// The author automation id ("" = none) — the ACT address a consumer sends over the invoke/key wire
    /// (never the ordinal, which is a render/row convenience only). An id-less node is not act-addressable.
    pub fn id(self: *const ReconNode) []const u8 {
        return self.id_buf[0..self.id_len];
    }
    /// The node's live display value ("" = none / no widget face) — see the field doc above.
    pub fn value(self: *const ReconNode) []const u8 {
        return self.value_buf[0..self.value_len];
    }
    /// The producer's declared typed value (core.SemanticValue), reconstructed fresh from the field-wise
    /// storage above — `.none` if the node declared none.
    pub fn typedValue(self: *const ReconNode) core.SemanticValue {
        return switch (self.typed_tag) {
            .none => .none,
            .date => .{ .date = .{ .year = self.typed_year, .month = self.typed_month, .day = self.typed_day } },
            .index => .{ .index = .{ .index = self.typed_index, .count = self.typed_count, .label = self.typed_label_buf[0..self.typed_label_len] } },
            .text => .{ .text = self.typed_label_buf[0..self.typed_label_len] },
        };
    }
    pub fn hasVerb(self: *const ReconNode, v: Verb) bool {
        for (self.verbs[0..self.verb_n]) |x| if (x == v) return true;
        return false;
    }
};

/// Max nodes a reconstruction holds (the wire sink caps a projection at 64 events; opens ≤ events, so
/// 64 is a safe ceiling). Overflow clamps (drops the surplus tail) — the wire-sink `FixedBuf` discipline.
pub const MAX_NODES = 64;

/// The result of `reconstruct`: the decoded node count + whether the view is PARTIAL. `truncated` is
/// true iff the wire's `FLAG_TRUNCATED` header was set (the producer's sink overflowed a `FixedBuf`
/// bound and the projection tail was clamped) OR the consumer's own `out` buffer was too small to hold
/// all emitted events (the `out.len` clamp). Either way the returned nodes are a PREFIX of the full
/// projection — a consumer MUST treat a truncated reconstruction as partial, never as a complete tree.
/// This is the A4 surface-truncation property carried one layer downstream into the consumer API.
pub const ReconResult = struct {
    /// Nodes written into `out` (0 ≤ n ≤ out.len).
    n: usize,
    /// True iff the view is partial — one or both truncation sources fired.
    truncated: bool,
    /// The floating layer the producer routes keys to (`ReconNode.layer`), or 0 when none does — the
    /// base tree has the keyboard. A consumer that sees `key_layer > 0` knows keys go to that popup, not
    /// the page, whether or not the producer's window currently has the keyboard (`state.focused`).
    key_layer: u8 = 0,
};

/// Decode the serialized projection `bytes` (the `prism.SemanticWire.serialize` stream the compositor
/// pages over WIN_SEM_READ) back into a typed node tree in `out`, recovering each node's tree DEPTH from
/// the open/close balance. Returns a `ReconResult` with `.n` = node count written (≤ out.len) and
/// `.truncated` = true iff either truncation source fired: the wire's `FLAG_TRUNCATED` header (the
/// producer's sink clamped) OR the consumer's `out` buffer ran out (its own clamp). `close` events only
/// pop depth (no node); `open`/`tomb` record a node at the current depth. A bad/truncated record stops
/// the walk (the reader's `next` returns null), so a clamped stream reconstructs the parsable prefix.
///
/// This is the heart of "tree-into-app": the consumer re-materializes the producer's projected structure
/// from bytes alone — it never saw the source `Control`s, only the cap-attenuated event stream.
pub fn reconstruct(bytes: []const u8, out: []ReconNode) ReconResult {
    var rd = SemWireReader.init(bytes);
    var n: usize = 0;
    var depth: u8 = 0;
    var layer: u8 = 0; // 0 = the base tree; each `layer` event begins the next floating layer
    var key_layer: u8 = 0;
    var clamped = false; // true when out.len runs out (the consumer-side truncation source)
    while (rd.next()) |e| {
        switch (e.kind) {
            .layer => {
                // A floating entry follows, at the top level (the producer's validator-checked shape).
                layer +|= 1;
                depth = 0;
                if (e.keys) key_layer = layer;
            },
            .close => {
                if (depth > 0) depth -= 1; // a child group ended — pop a level
            },
            .open, .tomb => {
                if (n >= out.len) {
                    clamped = true;
                    break; // clamp (drop the surplus tail) — the FixedBuf discipline
                }
                var node = ReconNode{ .role = e.role, .state = e.state, .depth = depth, .layer = layer, .tomb = e.kind == .tomb };
                const nl: u8 = @intCast(unicode.cutScalar(e.name, ReconNode.NAME_CAP).len);
                @memcpy(node.name_buf[0..nl], e.name[0..nl]);
                node.name_len = nl;
                const il: u8 = @intCast(@min(e.id.len, core.ID_MAX)); // the reader bounds id_len ≤ ID_MAX already
                @memcpy(node.id_buf[0..il], e.id[0..il]);
                node.id_len = il;
                const vl: u8 = @intCast(unicode.cutScalar(e.value, ReconNode.VALUE_CAP).len);
                @memcpy(node.value_buf[0..vl], e.value[0..vl]);
                node.value_len = vl;
                // The typed value: stored FIELD-WISE (see `ReconNode`'s doc) so nothing here captures a
                // slice into local storage that a later `out[n] = node` value-copy would leave dangling.
                switch (e.typed) {
                    .none => {},
                    .date => |d| {
                        node.typed_tag = .date;
                        node.typed_year = d.year;
                        node.typed_month = d.month;
                        node.typed_day = d.day;
                    },
                    .index => |ix| {
                        node.typed_tag = .index;
                        node.typed_index = ix.index;
                        node.typed_count = ix.count;
                        const ll: u8 = @intCast(unicode.cutScalar(ix.label, ReconNode.VALUE_CAP).len);
                        @memcpy(node.typed_label_buf[0..ll], ix.label[0..ll]);
                        node.typed_label_len = ll;
                    },
                    .text => |t| {
                        node.typed_tag = .text;
                        const tl: u8 = @intCast(unicode.cutScalar(t, ReconNode.VALUE_CAP).len);
                        @memcpy(node.typed_label_buf[0..tl], t[0..tl]);
                        node.typed_label_len = tl;
                    },
                }
                var vn: u8 = 0;
                for (e.verbs) |v| {
                    if (vn >= node.verbs.len) break;
                    node.verbs[vn] = v;
                    vn += 1;
                }
                node.verb_n = vn;
                out[n] = node;
                n += 1;
                // An `open` parents the following nodes until its matching `close`; a `tomb` is a leaf
                // (the producer emits no `close` for a sealed marker), so only `open` descends a level.
                if (e.kind == .open) depth +|= 1;
            },
        }
    }
    // Both truncation sources are OR-ed: a wire clamp (FLAG_TRUNCATED, set at producer-sink time) and a
    // consumer-buffer clamp (out.len too small). Either alone is enough to make the view partial.
    return .{ .n = n, .truncated = rd.truncated or clamped, .key_layer = key_layer };
}

/// The first reconstructed node with `role` whose name equals `want`, or null. The consumer's structural
/// query over the re-materialized tree — e.g. "is there a button named Run?" (faithful-reconstruct proof)
/// or "is there a field named API key?" (which must be NULL for a non-owner — the cap-gate proof).
pub fn findByRoleName(nodes: []const ReconNode, role: Role, want: []const u8) ?*const ReconNode {
    for (nodes) |*node| {
        if (node.role == role and !node.tomb and std.mem.eql(u8, node.name(), want)) return node;
    }
    return null;
}

/// True iff some reconstructed node carries `want` as its name (any role) — the consumer-side twin of the
/// integration test's byte `semContains`, but over the TYPED reconstruction (a name only counts if it
/// survived decode into a node, not merely as incidental bytes). The cap-gate negative proof keys on this.
pub fn anyNamed(nodes: []const ReconNode, want: []const u8) bool {
    for (nodes) |*node| {
        if (!node.tomb and std.mem.eql(u8, node.name(), want)) return true;
    }
    return false;
}

/// True iff some reconstructed (non-tomb) node's `state.focused` bit is set — the consumer-side
/// SEMANTIC-PROJECTION query for 01KWHRVE's window-level focus signal: a screen-reader/embedding-host
/// consumer reconstructs ANOTHER window's tree and asks "does anything here claim the keyboard?" without
/// needing to know which control it is. A tomb (existence-disclosed, redacted) node carries no live state
/// by construction, so it never counts. Paired with `anyNamed`'s shape (a boolean existence query over the
/// typed reconstruction, not the raw wire bytes) — the twin that closes the loop `takeFocus`/`ringSetFocus`
/// opened at the ring-header LEVEL: this proves the bit actually reaches a PUBLISHED, cap-attenuated tree a
/// non-owner consumer can page, not merely the producer's own ring.
pub fn anyFocused(nodes: []const ReconNode) bool {
    for (nodes) |*node| {
        if (!node.tomb and node.state.focused) return true;
    }
    return false;
}

/// Does forwarding THIS keystroke to `node` mean "run its default action" rather than "edit its text"?
/// Enter (the `.enter` chord) asks for INVOKE when the addressed node offers that verb — `TextInput.onKeystroke`
/// deliberately leaves Enter unconsumed "for an enclosing FocusRing to act on" (its own doc comment); an
/// embedder forwarding keys with no FocusRing of its own (Enix's semantic-embed.md's B′ note: "the HOST decides
/// when to address an INVOKE at 'input' instead of forwarding another KEY") is exactly that missing
/// decision-maker, and this is the one-line rule it applies. Anything else (a printed char, an arrow,
/// Backspace, Tab) stays a plain KEY forward — never misroutes a real edit into a spurious invoke.
pub fn wantsInvokeOnKey(ks: Keystroke, node: *const ReconNode) bool {
    return ks == .chord and ks.chord.key == .enter and node.hasVerb(.invoke);
}

/// Render the reconstructed tree into `surface` as one indented row per node, ORIGIN-anchored at the
/// surface's (0,0) and clipped only to the surface bounds — the full-screen consumer's render (semview).
/// `truncated` appends the partial-view indicator (the caller's `ReconResult.truncated`). Returns the row
/// count drawn (≤ surface.h). Equivalent to `renderInto(nodes, surface, {0,0,w,h}, truncated)`.
pub fn renderToSurface(nodes: []const ReconNode, surface: *Surface, truncated: bool) u16 {
    return renderInto(nodes, surface, .{ .x = 0, .y = 0, .w = surface.w, .h = surface.h }, truncated);
}

/// The partial-view indicator row (01KWJDMTP): a styled marker telling the embedder's end-user the
/// reconstruction is a PREFIX, not the whole remote tree. Drawn below the last node when `truncated`.
pub const TRUNCATED_INDICATOR = "... (truncated)";

/// One run of a node's row: `text`, drawn `gap` cells after the previous run.
const RowToken = struct { text: []const u8, gap: u16 = 0 };

/// A node's row as runs, the ONE producer both `renderInto` (cells) and `paintFn` (pixels) walk, so the
/// two cannot drift in marker, focus cue or value. `indent` is where the first run starts, in cells from
/// the pane's left; `accent` is the focus cue's colour flag (every run of a focused row is accent).
/// Runs: a floating layer's root marker `^ ` (one indent left of the row's own), the focus `>`, the role,
/// the name (`<redacted>` for a tomb), `=` and the live value when it adds to the name, then each verb.
const RowTokens = struct {
    indent: u16,
    accent: bool,
    n: usize = 0,
    buf: [6 + ReconNode.MAX_VERBS_WIRE]RowToken = undefined,

    fn push(self: *RowTokens, text: []const u8, gap: u16) void {
        self.buf[self.n] = .{ .text = text, .gap = gap };
        self.n += 1;
    }
    fn runs(self: *const RowTokens) []const RowToken {
        return self.buf[0..self.n];
    }
};

fn rowTokens(node: *const ReconNode) RowTokens {
    // A floating layer's nodes sit one indent in, and its root row carries `^`: the popup reads as floating
    // over the page. Still one row per node, so row i stays ordinal i.
    const indent: u16 = (@as(u16, node.depth) +| @intFromBool(node.layer > 0)) *| 2;
    const marked = node.layer > 0 and node.depth == 0;
    var t = RowTokens{ .indent = if (marked) indent -| 2 else indent, .accent = node.state.focused };
    if (marked) t.push("^ ", 0);
    if (node.state.focused) t.push(">", 0);
    t.push(roleName(node.role), 0);
    t.push(if (node.tomb) "<redacted>" else node.name(), 1);
    if (!node.tomb) {
        // The LIVE value (e.g. a TextInput's typed buffer), distinct from `name`, which never changes on edit.
        // Shown only when non-empty and different from the name (printing it twice would be noise).
        const val = node.value();
        if (val.len > 0 and !std.mem.eql(u8, val, node.name())) {
            t.push("=", 1);
            t.push(val, 1);
        }
        for (node.verbs[0..node.verb_n]) |v| t.push(verbName(v), 1);
    }
    return t;
}

/// Render the reconstructed tree into `surface` laid into the sub-rectangle `rect`, CLIPPED to the rect's
/// boundary on every side — the RemotePane render. Each node is one indented row:
///   `<role>  <name>  <verb verb…>`   (depth → 2-space indent; a tomb shows `<role>  <redacted>`).
/// Rows lay from `rect.y` down to `rect.y + rect.h` (a taller projection is truncated at the bottom edge);
/// every `drawText` clips at `rect.x + rect.w` (a wider row is truncated at the right edge) AND at the
/// surface's own bounds underneath. Returns the row count actually drawn (≤ rect.h, ≤ rows below surface.h).
/// When `truncated` (the caller's `isTruncated()` / `ReconResult.truncated` — the wire's FLAG_TRUNCATED or
/// the consumer's node-buffer clamp; NOT the rect clip below, which is a THIRD, render-only truncation this
/// flag does not track), a styled `TRUNCATED_INDICATOR` row is appended below the last node. It is subject to
/// the SAME rect clip as a node row, so a pane already FULL to its bottom edge clips the indicator away — i.e.
/// the indicator surfaces truncation only when a row is free below the content, NOT when the tree also
/// overflows the pane height. That over-full case is exactly when truncation is most likely, so an embedder
/// that must never mis-show a partial tree should ALSO surface `isTruncated()` in its own chrome; this
/// in-pane row is a best-effort hint, not a guarantee.
/// Pure over a `*Surface`, so the host suite renders into a static grid and asserts the clip.
pub fn renderInto(nodes: []const ReconNode, surface: *Surface, rect: Rect, truncated: bool) u16 {
    // The right clip column: the rect's own right edge, never past the surface (drawText also clips to its
    // `end` argument, so passing the min makes the rect boundary the binding clip on a too-wide projection).
    const right: u16 = @min(rect.x +| rect.w, surface.w);
    // The bottom clip row: one past the last row the rect admits. A taller projection stops here.
    const bottom: u16 = @min(rect.y +| rect.h, surface.h);
    var drawn: u16 = 0;
    var y: u16 = rect.y;
    for (nodes) |*node| {
        if (y >= bottom) break; // clip to the rect's bottom edge (a taller-than-rect projection truncates)
        // The focus AFFORDANCE: a focused row draws in the accent colour behind a leading `>`, so a remote field
        // reads as selectable at a glance (`RowTokens`).
        const row = rowTokens(node);
        const fg: Color = if (row.accent) Color.yellow else Color.default;
        var x = rect.x +| row.indent;
        for (row.runs()) |tk| x = draw.drawText(surface, x +| tk.gap, y, right, tk.text, fg);
        y += 1;
        drawn += 1;
    }
    // Partial-view indicator: below the last drawn node, clipped to the rect like any row (a full pane clips
    // it away — the same bottom-edge clip the nodes obey). Styled `.yellow` to read as a warning, distinct
    // from the `.default` node rows.
    if (truncated and y < bottom) {
        _ = draw.drawText(surface, rect.x, y, right, TRUNCATED_INDICATOR, Color.yellow);
        drawn += 1;
    }
    return drawn;
}

/// S4 / B′ pointer-forward seam (Enix's semantic-embed.md §Input routing): map a WINDOW-RELATIVE click landing
/// inside a RemotePane's arranged `rect` to the PROJECTION-STABLE ORDINAL of the row it hit — the same
/// `node_id` a `WIN_SEM_INVOKE` (or `WIN_SEM_KEY`) addresses. `renderInto` lays exactly ONE row per
/// reconstructed node, top-down, in reconstruction order — and `reconstruct` emits nodes in the wire's
/// pre-order OPEN sequence, so the rendered row index `i` IS ordinal `i` (the index the embeddee's own
/// `resolveProjected` walk will land on). The embedder calls this to translate a pointer-down inside the
/// pane into the (handle, node_id) pair it forwards to the embeddee — the INVOKE op already exists; this is
/// purely the embedder-side hit→ordinal mapping, with no dependency on any host (S5 wires the forward).
///
/// `row_h` is the height of one node-row IN THE SAME UNITS as `rect` and `click_xy`:
///   * cell mode  — `row_h = 1` (rect/click are in cell units; one row = one cell = 1 unit)
///   * native/pixel mode — `row_h = line_height` (rect/click are in pixels; one row = ch pixels)
/// Cell mode is the common case; callers in cell mode should always pass 1. `row_h == 0` is null (no row exists).
///
/// Returns null when the click is OUTSIDE the pane's rect: left of `rect.x`, right of `rect.x+rect.w`,
/// above `rect.y`, or on a row past the LAST node actually drawn (`@min(node_count, rect.h / row_h)` rows
/// — a taller projection truncates at the rect's bottom, exactly as `renderInto`/`paintFn` clip, so a
/// click in the empty tail maps to nothing). The horizontal bound is the SAME half-open `[x, x+w)`
/// `Rect.contains` uses: the pane is a sub-rectangle (a SplitView half), so a click past its right edge
/// belongs to the NEIGHBOUR, not this pane — mapping it to a row here would steal the neighbour's clicks
/// (the S5 capstone's hit-clip exposed exactly this: a click 5px right of the pane resolved to a row).
/// Rows still span the full pane width; the bound is the pane's own width, not a per-row extent.
pub fn hitOrdinal(node_count: usize, rect: Rect, click_x: u16, click_y: u16, row_h: u16) ?usize {
    if (row_h == 0) return null; // no row height, no row
    if (click_x < rect.x or click_y < rect.y) return null; // left of / above the pane
    if (click_x - rect.x >= rect.w) return null; // right of the pane (half-open [x, x+w); click_x>=rect.x here, no underflow)
    const avail_rows: u16 = rect.h / row_h; // floor: how many complete rows fit in the rect (both units)
    const drawn_rows: u16 = @intCast(@min(node_count, @as(usize, avail_rows))); // renderInto/paintFn bottom clip
    const row: u16 = (click_y - rect.y) / row_h; // 0-based row ordinal (click_y>=rect.y checked above)
    if (row >= drawn_rows) return null; // below the last drawn row (the truncated/empty tail)
    return row;
}

/// A stable display string for a `Role` (the consumer's own label vocabulary — it never sees the
/// producer's `@tagName`; the wire carries the enum ordinal, which `SemWireReader` validated).
pub fn roleName(r: Role) []const u8 {
    return switch (r) {
        .group => "group",
        .region => "region",
        .label => "label",
        .button => "button",
        .field => "field",
        .toggle => "toggle",
        .list => "list",
        .listitem => "item",
        .menuitem => "menuitem",
    };
}
pub fn verbName(v: Verb) []const u8 {
    return switch (v) {
        .invoke => "invoke",
        .toggle => "toggle",
        .set_value => "set",
        .focus => "focus",
        .scroll => "scroll",
        .text => "text", // S4/B′: the free-form keystroke affordance (gated by a per-action text cap)
    };
}

// ── the RemotePane control ────────────────────────────────────────────────────────────────────────

/// A `Control` that renders a remote window's reconstructed semantic projection into its own arranged
/// sub-rectangle, clipped to it. It holds the remote `(handle, caps)` identity plus the bytes of that
/// window's PUBLIC projection (the host pages them over WIN_SEM_READ — that paging loop is the host's job,
/// S3/S4, NOT this control's). On `setProjection` it reconstructs the typed tree into its own fixed buffer;
/// on `render` it lays that tree into `control.rect`, clipped. Composes like any other control (a SplitView
/// half). Adds ZERO trust surface: it consumes only the already-redacted public bytes (Enix's semantic-embed.md).
pub const RemotePane = struct {
    control: Control,
    /// The remote window's compositor handle — the projection's source. RemotePane addresses the embeddee
    /// by HANDLE, never by focus (audit A5: an embedded pane is never `s.focused`).
    handle: u32,
    /// The cap-set this pane reads the remote projection UNDER. A non-owner cap-set selects the PUBLIC
    /// class at the producer, so a secret's bytes never reach `bytes` — the cap-gate holds by construction.
    caps: core.CapSet,
    /// The reconstructed node tree (re-materialized from the last `setProjection` bytes). A fixed buffer —
    /// no allocation, the wire-sink `FixedBuf` discipline. `node_n` is how many of `nodes` are live.
    nodes: [MAX_NODES]ReconNode = undefined,
    node_n: usize = 0,
    /// True iff the last `setProjection` call yielded a PARTIAL view (the wire flagged truncation or the
    /// consumer's node buffer clamped). The embedder can query this to show a "more…" indicator or log a
    /// warning — a truncated reconstruction must not be treated as the complete projection.
    view_truncated: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // COMPOSITE control: it draws its own cells (the reconstructed projection) but has no native-widget
        // mapping. owner_draw=true so the win32 backend rasterizes its cell Surface via a child window.
        // paint=paintFn handles the PIXEL (Enix-native) backend: renders the reconstructed tree directly to
        // pixels so the pane is NOT blank in native/pixel render mode (Enix's semantic-embed.md S1 capstone fix).
        .owner_draw = true,
        .paint = paintFn,
    };

    /// Construct a pane bound to remote window `handle`, read under `caps`. Starts with an EMPTY projection
    /// (no bytes yet) — the host calls `setProjection` once it has paged the wire.
    pub fn init(handle: u32, caps: core.CapSet) RemotePane {
        return .{ .control = .{ .vtable = &vtable, .role = .region }, .handle = handle, .caps = caps };
    }

    /// Reconstruct the remote projection from `bytes` (the serialized, already-cap-redacted public stream
    /// the host paged over WIN_SEM_READ for `handle`) into this pane's node buffer, and mark it for repaint.
    /// An EMPTY `bytes` (a closed/empty/silent projection) reconstructs to zero nodes — a blank pane, no
    /// crash. The cap-gate held UPSTREAM: a redacted node never appeared in `bytes`, so it can't appear here.
    /// Sets `view_truncated` from the `ReconResult` so the embedder can detect a partial view.
    pub fn setProjection(self: *RemotePane, bytes: []const u8) void {
        const r = reconstruct(bytes, &self.nodes);
        self.node_n = r.n;
        self.view_truncated = r.truncated;
        self.control.invalidate(.visual); // bytes changed ⇒ repaint (layout is fixed: the pane fills its rect)
    }

    /// True iff the last `setProjection` call yielded a partial view (truncation from the wire or from
    /// this pane's fixed node buffer). An embedder should not treat a truncated pane as showing the complete
    /// remote tree — the reconstruction is a prefix only.
    pub fn isTruncated(self: *const RemotePane) bool {
        return self.view_truncated;
    }

    /// The live reconstructed tree (a slice of the fixed buffer) — for the host to query/hit-test (S4).
    pub fn tree(self: *const RemotePane) []const ReconNode {
        return self.nodes[0..self.node_n];
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        _ = ctx;
        return avail; // a pane is greedy — it fills whatever the parent grants (a SplitView half, etc.)
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // the base already stored `rect`; the pane has no sub-controls to place
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const RemotePane = @fieldParentPtr("control", c);
        _ = renderInto(self.tree(), s, c.rect, self.view_truncated); // reconstruction into the arranged rect, clipped + partial-view indicator
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // the remote tree is reconstructed DATA, not child controls (it lives across the boundary)
    }

    /// Pixel-paint body (Projection 2) — renders the reconstructed semantic tree DIRECTLY to pixels so
    /// the pane is visible in native/pixel render mode (it has no `paint` vtable otherwise → `paintNode`
    /// falls back to `adapter.flushRegion`, but the cell buffer is blank in native mode → blank pixels).
    ///
    /// Mirrors `renderInto`'s layout exactly in pixel space (both walk `rowTokens`): one row per node, left-to-right
    /// `[^ ][>]<role> <name> [= value] [verb …]`, indented by `depth × 2 × cell_w` pixels, accent for a focused row. Background is filled
    /// to the pixel theme's bg token first; `Color.default` resolves as fg/bg through `PixelTheme`; the
    /// partial-view indicator (`TRUNCATED_INDICATOR`) is drawn in yellow below the last node if there is room.
    ///
    /// Allocation-free: no scratch cell buffer; pixels are written directly via `PixelPainter.drawText`.
    /// Engages only when `native_paint = true` AND `theme.pixel != null` (the standard dual-mode gate):
    /// cell mode (native_paint=false) returns immediately, leaving the cell render path (renderFn) intact.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const core.Theme) void {
        const self: *const RemotePane = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const r = pc.r;
        // Font dimensions — pixel stride between cells. `painter.ps.metrics` is the surface's FontMetrics,
        // set by the DualMode harness to the same font as the CellAdapter fallback (the dual-mode point).
        const cw = @as(u32, painter.ps.metrics.cellW());
        const ch = @as(u32, painter.ps.metrics.line_height);
        const fg = painter.resolveColor(.default, false);
        const bg = painter.resolveColor(.default, true);
        const accent_fg = painter.resolveColor(.yellow, false);

        // Clear the pane region to the background (native present clears only what it paints).
        painter.fillRect(r, bg);

        // Render each reconstructed node as one pixel row: indent + role + name/redacted + verbs.
        // Mirrors renderInto's cell-unit layout, translated to pixel coordinates.
        var row: u32 = 0;
        for (self.tree()) |*node| {
            const py = r.y +| row *| ch;
            if (py >= r.y +| r.h) break; // clip to the rect height (the renderInto bottom-clip equivalent)
            // The same runs `renderInto` draws (`RowTokens`), in pixels: gap cells, then the text's pixel width.
            const toks = rowTokens(node);
            const ink = if (toks.accent) accent_fg else fg;
            var px = r.x +| @as(u32, toks.indent) *| cw;
            for (toks.runs()) |tk| {
                px +|= @as(u32, tk.gap) *| cw;
                painter.drawText(px, py, tk.text, ink, bg);
                px +|= @as(u32, painter.ps.metrics.textWidth(tk.text));
            }
            row += 1;
        }
        // Partial-view indicator: same clip as renderInto (only appears when a row below the last node
        // is within the rect). Styled yellow to read as a warning, matching the cell path's Color.yellow.
        if (self.view_truncated) {
            const py = r.y +| row *| ch;
            if (py < r.y +| r.h) {
                const ind_fg = painter.resolveColor(.yellow, false);
                painter.drawText(r.x, py, TRUNCATED_INDICATOR, ind_fg, bg);
            }
        }
    }
};

// ── host tests: the reconstruct→render core + the RemotePane clip + the cap-gate revert-proof ───────
const testing = std.testing;
const Cap = core.Cap;
const CapSet = core.CapSet;
const SemanticWire = semantic.SemanticWire;
const semanticView = semantic.semanticView;
// Producer-side fixture controls (only used to MANUFACTURE wire bytes for the consumer to decode).
const TextBlock = @import("text_block.zig").TextBlock;
const StackPanel = @import("panels/panels.zig").StackPanel;
const Calendar = @import("calendar.zig").Calendar;

const SECRET: Cap = 1;

/// A small fixture mirroring the compositor's representative tree (a StackPanel parent of a PUBLIC "Run"
/// button + a SECRET-gated "API key" field), serialized through the REAL producer sink so the consumer
/// decodes exactly the bytes the wire carries. `viewer` is the cap-set the projection runs under.
fn serializeFixture(out: []u8, viewer: CapSet) usize {
    var run_tb = TextBlock.init("Run");
    run_tb.control.role = .button;
    run_tb.control.id = "run"; // actable ⇒ the wire sink's id authoring gate requires one
    const acts = [_]core.Action{.{ .verb = .invoke }}; // PUBLIC invoke
    run_tb.control.actions = &acts;
    var sec = TextBlock.init("k");
    sec.control.role = .field;
    sec.control.name = "API key";
    sec.control.observe_cap = SECRET; // unobservable without SECRET ⇒ silence (redaction-before-serialize)
    var kids = [_]*Control{ &run_tb.control, &sec.control };
    var panel = StackPanel.init(&kids);
    var sink = SemanticWire{};
    semanticView(&panel.control, .{ .caps = viewer, .host_focused = true, .overlay = null }, &sink);
    return sink.serialize(out);
}

/// True iff the substring `needle`'s bytes appear contiguously across `surface`'s cell glyphs on any row.
fn surfaceHas(surface: *const Surface, needle: []const u8) bool {
    var row: [256]u8 = undefined;
    var y: u16 = 0;
    while (y < surface.h) : (y += 1) {
        var nlen: usize = 0;
        var x: u16 = 0;
        while (x < surface.w and nlen < row.len) : (x += 1) {
            const g = surface.at(x, y).glyph();
            row[nlen] = if (g.len == 1) g[0] else ' ';
            nlen += 1;
        }
        if (std.mem.find(u8, row[0..nlen], needle) != null) return true;
    }
    return false;
}

test "remote_pane core: reconstructs the PUBLIC projection — Run button + depth + its invoke verb, no secret" {
    var buf: [1024]u8 = undefined;
    const n = serializeFixture(&buf, .{}); // PUBLIC-only viewer (holds no caps)
    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(!r.truncated); // a small fixture fits — not truncated
    const t = out[0..r.n];

    const run = findByRoleName(t, .button, "Run") orelse return error.RunMissing;
    try testing.expectEqual(@as(u8, 1), run.depth); // a child of the panel root
    try testing.expect(run.hasVerb(.invoke)); // the PUBLIC verb survived the byte trip as a typed value
    try testing.expect(!run.hasVerb(.toggle)); // no gated verb leaked into a PUBLIC view

    // THE CAP-GATE: the SECRET field was redacted BEFORE serialize, so it never reconstructs.
    try testing.expect(findByRoleName(t, .field, "API key") == null);
    try testing.expect(!anyNamed(t, "API key"));
}

test "remote_pane core: an OWNER projection (full caps) DOES reconstruct the secret — the redaction revert-proof" {
    var buf: [1024]u8 = undefined;
    const n = serializeFixture(&buf, .{ .held = &.{SECRET} }); // OWNER: full authority
    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(!r.truncated); // still fits; truncated stays false
    const t = out[0..r.n];
    try testing.expect(findByRoleName(t, .button, "Run") != null); // still there
    const sec = findByRoleName(t, .field, "API key") orelse return error.SecretMissingForOwner;
    try testing.expect(sec.depth == 1); // also a child of the root panel
}

/// A minimal single-button PUBLIC fixture whose `sem_state.focused` bit is set as directed — the
/// `anyFocused` twin of `serializeFixture` above (whose own "Run" button never carries a focus cue).
/// Reused by both legs of the paired anyFocused test below so the ONLY thing that differs between them
/// is the bit under test (Enix's debugging.md's "no negative-only assertion without a paired positive").
fn serializeFocusFixture(out: []u8, focused: bool) usize {
    var run_tb = TextBlock.init("Run");
    run_tb.control.role = .button;
    run_tb.control.id = "run"; // actable ⇒ the wire sink's id authoring gate requires one
    run_tb.control.focused = focused;
    const acts = [_]core.Action{.{ .verb = .invoke }};
    run_tb.control.actions = &acts;
    var sink = SemanticWire{};
    semanticView(&run_tb.control, .{ .host_focused = true, .overlay = null }, &sink); // PUBLIC viewer (holds no caps)
    return sink.serialize(out);
}

test "remote_pane core: anyFocused is TRUE when the reconstructed tree carries a focused node — 01KWHRVE's semantic-projection twin (positive leg)" {
    var buf: [256]u8 = undefined;
    const n = serializeFocusFixture(&buf, true);
    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(!r.truncated);
    try testing.expect(anyFocused(out[0..r.n])); // the reconstructed "Run" button's state.focused survived the trip
}

test "remote_pane core: anyFocused is FALSE when no reconstructed node is focused — the paired negative (a background window's projection)" {
    var buf: [256]u8 = undefined;
    const n = serializeFocusFixture(&buf, false);
    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(!r.truncated);
    try testing.expect(!anyFocused(out[0..r.n]));
}

test "RemotePane: renders a serialized projection into its arranged sub-rect, clipped at the rect boundary" {
    // The projection is laid into the pane's OWN rect — a half of a wider surface — and must not paint
    // outside it. We arrange the pane at x=10 in a 64-wide surface and assert the Run glyphs land at/after
    // the rect's left edge and that nothing painted left of it.
    var buf: [1024]u8 = undefined;
    const n = serializeFixture(&buf, .{}); // PUBLIC-only

    var pane = RemotePane.init(7, .{}); // remote handle 7, public cap-set
    pane.setProjection(buf[0..n]);
    try testing.expect(!pane.isTruncated()); // the fixture is small — a complete, non-truncated view
    pane.control.arrange(.{ .x = 10, .y = 2, .w = 30, .h = 20 }); // a sub-rectangle of a larger host surface

    var cells: [@as(usize, 64) * 24]core.Cell = @splat(.{});
    var surface = Surface{ .cells = &cells, .w = 64, .h = 24 };
    pane.control.render(&surface);

    // The reconstruction reached the cells, and the Run glyphs sit INSIDE the rect (x ≥ 10, y ≥ 2).
    try testing.expect(surfaceHas(&surface, "Run"));
    // Nothing painted left of the rect (columns 0..9 on every row are blank) — the left/origin clip held.
    var y: u16 = 0;
    while (y < surface.h) : (y += 1) {
        var x: u16 = 0;
        while (x < 10) : (x += 1) {
            try testing.expect(std.mem.eql(u8, surface.at(x, y).glyph(), " "));
        }
    }
    // Nothing painted above the rect (rows 0..1 are entirely blank) — the top clip held.
    var x2: u16 = 0;
    while (x2 < surface.w) : (x2 += 1) {
        try testing.expect(std.mem.eql(u8, surface.at(x2, 0).glyph(), " "));
        try testing.expect(std.mem.eql(u8, surface.at(x2, 1).glyph(), " "));
    }
    // The cap-gate held through to cells: the redacted secret never reconstructed, so never rendered.
    try testing.expect(!surfaceHas(&surface, "API key"));
}

test "RemotePane: a projection TALLER/WIDER than the rect is clipped at the bottom and right edges" {
    // Build a deep projection (many nodes) and a NARROW, SHORT rect: the render must truncate at the rect's
    // bottom (rows drawn ≤ rect.h) and never paint past the rect's right edge.
    var nodes: [MAX_NODES]ReconNode = undefined;
    var i: usize = 0;
    while (i < 12) : (i += 1) {
        nodes[i] = ReconNode{ .role = .label };
        const nm = "abcdefghijklmnopqrstuvwxyz0123456789"; // 36 chars — wider than the rect below
        @memcpy(nodes[i].name_buf[0..nm.len], nm);
        nodes[i].name_len = nm.len;
    }
    const tree = nodes[0..12];

    var cells: [@as(usize, 64) * 24]core.Cell = @splat(.{});
    var surface = Surface{ .cells = &cells, .w = 64, .h = 24 };
    const rect = Rect{ .x = 5, .y = 5, .w = 12, .h = 4 }; // only 4 rows tall, 12 cols wide
    const drawn = renderInto(tree, &surface, rect, false);

    try testing.expectEqual(@as(u16, 4), drawn); // clipped to rect.h — 12 nodes, only 4 rows fit
    // Nothing painted past the right edge (x ≥ rect.x + rect.w = 17) on any row.
    var y: u16 = 0;
    while (y < surface.h) : (y += 1) {
        var x: u16 = 17;
        while (x < surface.w) : (x += 1) {
            try testing.expect(std.mem.eql(u8, surface.at(x, y).glyph(), " "));
        }
    }
    // Nothing painted below the rect (rows ≥ rect.y + rect.h = 9) are blank.
    var y2: u16 = 9;
    while (y2 < surface.h) : (y2 += 1) {
        var x: u16 = 0;
        while (x < surface.w) : (x += 1) {
            try testing.expect(std.mem.eql(u8, surface.at(x, y2).glyph(), " "));
        }
    }
}

test "RemotePane: the partial-view indicator draws below the last node when truncated, and is itself clipped" {
    // Three nodes, rendered into a rect with ROOM below them: truncated ⇒ a "... (truncated)" row appears on
    // the row right after the last node; not-truncated ⇒ it does not.
    var nodes: [MAX_NODES]ReconNode = undefined;
    var i: usize = 0;
    while (i < 3) : (i += 1) {
        nodes[i] = ReconNode{ .role = .label };
        const nm = "node";
        @memcpy(nodes[i].name_buf[0..nm.len], nm);
        nodes[i].name_len = nm.len;
    }
    const tree = nodes[0..3];
    var cells: [@as(usize, 64) * 24]core.Cell = @splat(.{});

    // (a) room below (rect 8 tall, 3 nodes): the indicator draws on row 3 (the 4th row), drawn == nodes + 1.
    {
        var surface = Surface{ .cells = &cells, .w = 64, .h = 24 };
        const rect = Rect{ .x = 0, .y = 0, .w = 40, .h = 8 };
        const drawn = renderInto(tree, &surface, rect, true);
        try testing.expectEqual(@as(u16, 4), drawn); // 3 node rows + the indicator row
        try testing.expect(surfaceHas(&surface, TRUNCATED_INDICATOR));
    }
    // (b) not truncated: no indicator, drawn == node count.
    {
        var c2: [@as(usize, 64) * 24]core.Cell = @splat(.{});
        var surface = Surface{ .cells = &c2, .w = 64, .h = 24 };
        const rect = Rect{ .x = 0, .y = 0, .w = 40, .h = 8 };
        const drawn = renderInto(tree, &surface, rect, false);
        try testing.expectEqual(@as(u16, 3), drawn);
        try testing.expect(!surfaceHas(&surface, TRUNCATED_INDICATOR));
    }
    // (c) the indicator obeys the SAME clip as a node row: a rect exactly as tall as the node count leaves no
    // row below, so the indicator is clipped away (drawn == rect.h, no marker) — the clip covers it.
    {
        var c3: [@as(usize, 64) * 24]core.Cell = @splat(.{});
        var surface = Surface{ .cells = &c3, .w = 64, .h = 24 };
        const rect = Rect{ .x = 0, .y = 0, .w = 40, .h = 3 }; // exactly the 3 nodes — no room for the indicator
        const drawn = renderInto(tree, &surface, rect, true);
        try testing.expectEqual(@as(u16, 3), drawn); // nodes fill the rect; the indicator is bottom-clipped
        try testing.expect(!surfaceHas(&surface, TRUNCATED_INDICATOR));
    }
}

test "RemotePane: an EMPTY projection renders nothing (a blank pane, no crash)" {
    var pane = RemotePane.init(3, .{});
    pane.setProjection(&.{}); // no bytes — a closed/silent remote window
    try testing.expectEqual(@as(usize, 0), pane.tree().len);
    pane.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var cells: [@as(usize, 20) * 10]core.Cell = @splat(.{});
    var surface = Surface{ .cells = &cells, .w = 20, .h = 10 };
    pane.control.render(&surface); // must not crash; paints nothing
    var x: u16 = 0;
    while (x < surface.w) : (x += 1) {
        var y: u16 = 0;
        while (y < surface.h) : (y += 1) try testing.expect(std.mem.eql(u8, surface.at(x, y).glyph(), " "));
    }
}

test "RemotePane: a non-owner cap-set yields NO secret bytes in the rendered pane (cap-gate by construction)" {
    // The cap-gate-survives property mirrored at the control level: a PUBLIC (capless) projection, fed to a
    // RemotePane, renders the public Run button but NEVER the secret's name — the redaction held upstream of
    // the bytes, so the secret is not in `pane.tree()` and cannot reach the pane's cells.
    var buf: [1024]u8 = undefined;
    const n = serializeFixture(&buf, .{}); // PUBLIC-only producer
    var pane = RemotePane.init(9, .{}); // a non-owner cap-set
    pane.setProjection(buf[0..n]);
    pane.control.arrange(.{ .x = 0, .y = 0, .w = 64, .h = 24 });
    var cells: [@as(usize, 64) * 24]core.Cell = @splat(.{});
    var surface = Surface{ .cells = &cells, .w = 64, .h = 24 };
    pane.control.render(&surface);
    try testing.expect(surfaceHas(&surface, "Run")); // public content present
    try testing.expect(!surfaceHas(&surface, "API key")); // secret never reached the bytes ⇒ never the cells
    try testing.expect(!anyNamed(pane.tree(), "API key")); // and not in the typed reconstruction either
}

test "remote_pane core: a tomb (existence-disclosed redacted node) reconstructs as a nameless sealed marker" {
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true;
    var sink = SemanticWire{};
    semanticView(&pw.control, .{ .host_focused = true, .overlay = null }, &sink); // capless viewer
    var buf: [256]u8 = undefined;
    const n = sink.serialize(&buf);

    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(!r.truncated); // a single tomb fits cleanly
    try testing.expectEqual(@as(usize, 1), r.n);
    try testing.expect(out[0].tomb);
    try testing.expectEqual(Role.field, out[0].role);
    try testing.expectEqual(@as(u8, 0), out[0].name_len); // nameless — the secret stays hidden
    try testing.expect(!anyNamed(out[0..r.n], "password"));
}

test "remote_pane core: wire FLAG_TRUNCATED propagates into ReconResult.truncated (A4 consumer surface)" {
    // Force the producer's sink to overflow its name arena so it sets FLAG_TRUNCATED in the serialized
    // stream. A name longer than NAME_CAP (1024) overflows the FixedBuf — sink.overflowed becomes true,
    // serialize writes the FLAG_TRUNCATED header byte, and the reader's `truncated` field becomes true.
    // `reconstruct` must surface that as ReconResult.truncated = true (the A4 property one layer down).
    var huge_name: [1040]u8 = undefined; // > 1024 = NAME_CAP in wire_sink.zig — guaranteed overflow
    @memset(&huge_name, 'x');
    var tb = TextBlock.init("x");
    tb.control.name = &huge_name;
    var sink = SemanticWire{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(sink.overflowed); // the producer side saw the clamp

    var buf: [2048]u8 = undefined;
    const nb = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_TRUNCATED) != 0); // the wire byte carries the flag

    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..nb], &out);
    try testing.expect(r.truncated); // FLAG_TRUNCATED propagated through reconstruct → ReconResult

    // Revert-proof: a normal (non-overflowing) tree sets no flag → truncated = false.
    var small_tb = TextBlock.init("ok");
    var small_sink = SemanticWire{};
    semanticView(&small_tb.control, .{ .host_focused = true, .overlay = null }, &small_sink);
    try testing.expect(!small_sink.overflowed);
    var small_buf: [128]u8 = undefined;
    const snb = small_sink.serialize(&small_buf);
    const sr = reconstruct(small_buf[0..snb], &out);
    try testing.expect(!sr.truncated); // non-truncated tree: ReconResult.truncated stays false
}

test "remote_pane core: out.len overflow sets ReconResult.truncated (consumer-side clamp)" {
    // Build a tree with 3 visible nodes (panel root + 2 leaf buttons) and pass an out slice of only 2
    // slots. The third node (second button) can't fit → the consumer-side clamp fires → truncated = true,
    // even though the wire carried no FLAG_TRUNCATED (the producer fit fine).
    var btn1 = TextBlock.init("A");
    btn1.control.role = .button;
    var btn2 = TextBlock.init("B");
    btn2.control.role = .button;
    var kids = [_]*Control{ &btn1.control, &btn2.control };
    var panel = StackPanel.init(&kids);
    var sink = SemanticWire{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(!sink.overflowed); // producer fit fine — no wire truncation

    var buf: [512]u8 = undefined;
    const nb = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_TRUNCATED) == 0); // no wire flag

    // Only 2 output slots — panel(0) and btn1(1) fit; btn2(2) overflows → clamped = true.
    var out_small: [2]ReconNode = undefined;
    const r = reconstruct(buf[0..nb], &out_small);
    try testing.expect(r.truncated); // consumer out.len clamp → truncated even with clean wire
    try testing.expectEqual(@as(usize, 2), r.n); // 2 nodes reconstructed (panel + btn1)

    // Revert-proof: a full-size out buffer holds all 3 nodes with truncated = false.
    var out_full: [MAX_NODES]ReconNode = undefined;
    const rf = reconstruct(buf[0..nb], &out_full);
    try testing.expect(!rf.truncated); // enough room → NOT truncated
    try testing.expectEqual(@as(usize, 3), rf.n); // panel + btn1 + btn2 all fit

    // RemotePane: setProjection with a too-small node buffer sets isTruncated().
    // (RemotePane uses MAX_NODES = 64, plenty for our fixture — we prove the false case;
    // the truncated=true RemotePane path is proven by the out_small arms above at the reconstruct level.)
    var pane = RemotePane.init(1, .{});
    pane.setProjection(buf[0..nb]);
    try testing.expect(!pane.isTruncated()); // MAX_NODES is ample — view is complete
}

test "wantsInvokeOnKey: Enter asks for INVOKE only when the node offers it; any other key stays a KEY forward" {
    var invokable = ReconNode{};
    invokable.verbs[0] = .invoke;
    invokable.verb_n = 1;
    var textOnly = ReconNode{};
    textOnly.verbs[0] = .text;
    textOnly.verb_n = 1;

    try testing.expect(wantsInvokeOnKey(Keystroke.key(.enter), &invokable));
    try testing.expect(!wantsInvokeOnKey(Keystroke.key(.enter), &textOnly)); // no .invoke verb ⇒ Enter stays a raw KEY
    try testing.expect(!wantsInvokeOnKey(Keystroke.char('a'), &invokable)); // a printed char is never an invoke, even if offered
    try testing.expect(!wantsInvokeOnKey(Keystroke.key(.arrow_left), &invokable)); // an arrow stays a KEY forward
    try testing.expect(!wantsInvokeOnKey(Keystroke.with(.m, .{ .ctrl = true }), &invokable)); // Ctrl+M is not Enter
    try testing.expect(!wantsInvokeOnKey(Keystroke.char(0xF004), &invokable)); // private-use text is text
}

test "remote_pane S4: hitOrdinal maps a window-relative click to the row's projection-stable ordinal" {
    // A pane of 5 nodes arranged at (10, 4), 100 wide, 3 rows tall (so it TRUNCATES at 3 of 5 nodes — the
    // renderInto bottom clip). One row per node, top-down, so row i == ordinal i. row_h=1 (cell mode).
    const rect = Rect{ .x = 10, .y = 4, .w = 100, .h = 3 };
    const n: usize = 5;
    // A click on each drawn row resolves to that row's ordinal (the index resolveProjected lands on).
    try testing.expectEqual(@as(?usize, 0), hitOrdinal(n, rect, 10, 4, 1)); // top row, at the left edge
    try testing.expectEqual(@as(?usize, 1), hitOrdinal(n, rect, 55, 5, 1)); // mid-width is still that row
    try testing.expectEqual(@as(?usize, 2), hitOrdinal(n, rect, 10, 6, 1)); // last DRAWN row (h=3 ⇒ rows 0..2)
    // Past the bottom clip (row 3 of a 3-row pane) ⇒ null even though node 3/4 exist (truncated tail).
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 10, 7, 1));
    // Above / left / right of the pane ⇒ null (outside the pane rect — half-open [x, x+w) × [y, y+h)).
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 10, 3, 1)); // one row above rect.y
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 9, 4, 1)); // one column left of rect.x
    try testing.expectEqual(@as(?usize, 0), hitOrdinal(n, rect, 109, 4, 1)); // rightmost in-pane column (x+w-1)
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 110, 4, 1)); // x+w — belongs to the NEIGHBOUR (S5 hit-clip)
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 200, 4, 1)); // well right of the pane
    // A SHORTER projection than the pane height: only the nodes that exist are hittable (min(count,h)).
    try testing.expectEqual(@as(?usize, 1), hitOrdinal(2, rect, 10, 5, 1)); // 2 nodes ⇒ rows 0,1 drawn
    try testing.expectEqual(@as(?usize, null), hitOrdinal(2, rect, 10, 6, 1)); // row 2 has no node
}

test "remote_pane S4: hitOrdinal in pixel/native mode (row_h=ch) maps pixel clicks to node ordinals" {
    // Native/pixel mode: rect and click are in PIXELS; row_h = line_height (here 16 to mirror font8x16).
    // paintFn renders node i at y = rect.y + i * row_h, so a click at that pixel must → ordinal i.
    // This is the embedhost native-mode click path: pointerToTree returns pixel coords (aligned to ch),
    // pane.control.rect is in pixels, and forwardClick divides by row_h before hitOrdinal.
    const ch: u16 = 16; // line_height for font8x16 — the native row height in pixels
    // A 3-node pane at pixel (0,0), 512 wide, 480 px tall (30 rows at ch=16 — more than node_count).
    const rect = Rect{ .x = 0, .y = 0, .w = 512, .h = 480 };
    const n: usize = 3;
    // Row 0 → pixels [0, 16); Row 1 → [16, 32); Row 2 → [32, 48).
    try testing.expectEqual(@as(?usize, 0), hitOrdinal(n, rect, 0, 0, ch)); // first pixel of row 0
    try testing.expectEqual(@as(?usize, 0), hitOrdinal(n, rect, 0, 15, ch)); // last pixel of row 0
    try testing.expectEqual(@as(?usize, 1), hitOrdinal(n, rect, 0, 16, ch)); // first pixel of row 1
    try testing.expectEqual(@as(?usize, 1), hitOrdinal(n, rect, 0, 31, ch)); // last pixel of row 1
    try testing.expectEqual(@as(?usize, 2), hitOrdinal(n, rect, 0, 32, ch)); // first pixel of row 2
    try testing.expectEqual(@as(?usize, 2), hitOrdinal(n, rect, 0, 47, ch)); // last pixel of row 2
    // Row 3 (pixel 48+) — past the 3-node clip → null.
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 0, 48, ch));
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 0, 63, ch));
    // x-bounds still hold (pixel units for width too).
    try testing.expectEqual(@as(?usize, 0), hitOrdinal(n, rect, 511, 0, ch)); // rightmost pixel in-pane
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, rect, 512, 0, ch)); // x+w — out of pane
    // Non-zero rect origin: pane at (32, 64) pixels.
    const r2 = Rect{ .x = 32, .y = 64, .w = 256, .h = 480 };
    try testing.expectEqual(@as(?usize, 0), hitOrdinal(n, r2, 32, 64, ch)); // top-left of pane
    try testing.expectEqual(@as(?usize, 1), hitOrdinal(n, r2, 32, 80, ch)); // row 1 (64+16)
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, r2, 32, 63, ch)); // one pixel above the pane
    try testing.expectEqual(@as(?usize, null), hitOrdinal(n, r2, 31, 64, ch)); // one pixel left
}

// ── paint vtable tests: native/pixel render mode (the S1 capstone fix) ──────────────────────────────
//
// These exercise the Projection-2 `paintFn` path that the embedhost capstone exposed as blank: in
// native (pixel) render mode the cell buffer is intentionally left blank by DualMode.arrange, so
// RemotePane's old `owner_draw=true`-only vtable caused `paintNode` to flush blank cells → blank pixels.
// The fix: a `paint` vtable renders the tree directly to a `PixelSurface` via `PixelPainter.drawText`.

const psx = pixel_surface;
/// A minimal pixel-capable theme for the paint tests: `pixel = .{}` (non-null) so `paintEngages` returns
/// true when `native_paint = true`. Cell tokens match `theme.default` (black/green identity).
const paint_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
    .pixel = .{}, // non-null ⇒ pixel-capable ⇒ paintEngages() is true when native_paint=true
};
/// A cell-only theme (same tokens, pixel=null): `paintEngages` returns false → paintFn is a no-op.
const cell_only_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
};

/// Check that AT LEAST one pixel in `pixels` is non-zero (non-background — a glyph was drawn).
fn hasNonZeroPixel(pixels: []const u32) bool {
    for (pixels) |p| if (p != 0) return true;
    return false;
}

test "RemotePane: paintFn rasterizes the projection to pixels in native mode (S1 capstone fix)" {
    // Serialize a PUBLIC fixture (the same StackPanel + Run button + secret field as the core tests).
    var buf: [1024]u8 = undefined;
    const n = serializeFixture(&buf, .{}); // PUBLIC viewer — Run button present, API key absent

    var pane = RemotePane.init(42, .{});
    pane.setProjection(buf[0..n]);
    try testing.expect(!pane.isTruncated());

    // Arrange at pixel coordinates (native mode: rects are pixel units, not cell units).
    // 160×64 pixels at the font8x8 cell size = 20×8 cells — enough for several rows.
    const PX_W: u32 = 160;
    const PX_H: u32 = 64;
    pane.control.native_paint = true; // simulate DualMode.arrange's setNativePaintAll
    pane.control.arrange(.{ .x = 0, .y = 0, .w = @intCast(PX_W), .h = @intCast(PX_H) });

    // Set up a PixelSurface and zero it (so non-zero pixels prove paint wrote something).
    var pixels: [PX_W * PX_H]u32 = @splat(0);
    var ps = psx.PixelSurface{
        .pixels = &pixels,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &psx.default_pixel_theme,
        .metrics = psx.font8x8_metrics,
    };
    var painter = psx.PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });

    // Invoke paintFn via the vtable (pixel-capable theme + native_paint=true → engages).
    pane.control.paint(&painter, pane.control.rect, &paint_test_theme);

    // paintFn must have written pixels — at least the "Run" button's role/name glyphs.
    try testing.expect(hasNonZeroPixel(&pixels));
}

test "RemotePane: paintFn is a no-op in cell mode (cell-only theme → no pixel writes)" {
    // Same fixture: with a cell-only theme, paintEngages() returns false → paintFn returns immediately
    // without writing any pixels. This ensures the cell→present fallback is NOT disturbed by the paint vtable.
    var buf: [1024]u8 = undefined;
    const n = serializeFixture(&buf, .{});
    var pane = RemotePane.init(42, .{});
    pane.setProjection(buf[0..n]);
    pane.control.native_paint = false; // cell mode: setNativePaintAll was NOT called

    pane.control.arrange(.{ .x = 0, .y = 0, .w = 160, .h = 64 });

    var pixels: [160 * 64]u32 = @splat(0);
    var ps = psx.PixelSurface{
        .pixels = &pixels,
        .width = 160,
        .height = 64,
        .pitch = 160,
        .theme = &psx.default_pixel_theme,
        .metrics = psx.font8x8_metrics,
    };
    var painter = psx.PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 64 });

    // cell-only theme → paintEngages() false → no-op (beginPaint returns null).
    pane.control.paint(&painter, pane.control.rect, &cell_only_theme);

    // No pixels should have been written (cell theme: paintFn bailed out immediately).
    try testing.expect(!hasNonZeroPixel(&pixels));
}

test "RemotePane: hasPaint() is true (paint vtable present — paintNode takes the native branch)" {
    // Regression guard: paintFn must be wired on the vtable so hasPaint() returns true,
    // ensuring paintNode dispatches via the paint vtable (not the blank-cell flushRegion fallback).
    const pane = RemotePane.init(0, .{});
    try testing.expect(pane.control.hasPaint());
    // owner_draw must also remain set (win32 backend still needs it).
    try testing.expect(pane.control.vtable.owner_draw);
}

test "RemotePane: paintFn renders a tombstone as non-blank pixels in native mode (redaction path exercised)" {
    // A pane whose ONLY node is a tombstone (existence-disclosed redacted field). paintFn must write
    // non-zero pixels — the "<redacted>" text must have been drawn, proving the tomb branch in paintFn
    // is exercised and produces visible output. Verifies: redaction == visible marker, NOT blank.
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true;
    var sink = SemanticWire{};
    semanticView(&pw.control, .{ .host_focused = true, .overlay = null }, &sink); // capless viewer — sees only the tombstone
    var buf: [256]u8 = undefined;
    const n = sink.serialize(&buf);

    var pane = RemotePane.init(1, .{});
    pane.setProjection(buf[0..n]);
    try testing.expect(pane.tree().len == 1); // the tombstone reconstructed
    try testing.expect(pane.tree()[0].tomb); // and is indeed sealed
    try testing.expect(pane.tree()[0].name_len == 0); // nameless — the password bytes never reached the host

    const PX_W: u32 = 160;
    const PX_H: u32 = 64;
    pane.control.native_paint = true;
    pane.control.arrange(.{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });

    var pixels: [PX_W * PX_H]u32 = @splat(0);
    var ps = psx.PixelSurface{
        .pixels = &pixels,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &psx.default_pixel_theme,
        .metrics = psx.font8x8_metrics,
    };
    var painter = psx.PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    pane.control.paint(&painter, pane.control.rect, &paint_test_theme);

    // paintFn drew the "<redacted>" tombstone marker — non-blank output.
    try testing.expect(hasNonZeroPixel(&pixels));
}

fn testNode(name: []const u8, value: []const u8, focused: bool) ReconNode {
    var n = ReconNode{ .role = .field, .state = .{ .focused = focused } };
    @memcpy(n.name_buf[0..name.len], name);
    n.name_len = @intCast(name.len);
    @memcpy(n.value_buf[0..value.len], value);
    n.value_len = @intCast(value.len);
    return n;
}

test "RemotePane: paintFn draws a focused row's accent cue and its `= value` (parity with renderInto)" {
    // Row: ">field n = v" -> '>' col 0, role cols 1-5, name col 7, '=' col 9, value col 11 (8px cells).
    var pane = RemotePane.init(1, .{});
    pane.nodes[0] = testNode("n", "v", true);
    pane.node_n = 1;
    const PX_W: u32 = 160;
    const PX_H: u32 = 16;
    pane.control.native_paint = true;
    pane.control.arrange(.{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    var pixels: [PX_W * PX_H]u32 = @splat(0);
    var ps = psx.PixelSurface{ .pixels = &pixels, .width = PX_W, .height = PX_H, .pitch = PX_W, .theme = &psx.default_pixel_theme, .metrics = psx.font8x8_metrics };
    var painter = psx.PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    pane.control.paint(&painter, pane.control.rect, &paint_test_theme);
    const accent = painter.resolveColor(.yellow, false);
    const inkIn = struct {
        fn f(px: []const u32, color: u32, x0: u32, x1: u32) bool {
            var y: u32 = 0;
            while (y < PX_H) : (y += 1) {
                var x = x0;
                while (x < x1) : (x += 1) if (px[y * PX_W + x] == color) return true;
            }
            return false;
        }
    }.f;
    try testing.expect(inkIn(&pixels, accent, 0, 8)); // the `>` focus marker
    try testing.expect(inkIn(&pixels, accent, 88, 96)); // the value `v`
    try testing.expect(inkIn(&pixels, accent, 72, 80)); // the `=`

    // Unfocused: no accent anywhere, the value still drawn (ink in column 11).
    pane.nodes[0] = testNode("n", "v", false);
    @memset(&pixels, 0);
    pane.control.paint(&painter, pane.control.rect, &paint_test_theme);
    try testing.expect(!inkIn(&pixels, accent, 0, PX_W));
}

test "RemotePane: a floating layer's root row carries `^ ` in the cell render and the same runs in pixels" {
    var node = testNode("m", "", false);
    node.layer = 1;
    node.role = .group;
    const row = rowTokens(&node);
    try testing.expectEqualStrings("^ ", row.runs()[0].text);
    try testing.expectEqual(@as(u16, 0), row.indent); // one indent in, the marker one indent back out
    var s = try Surface.init(testing.allocator, 20, 2);
    defer s.deinit(testing.allocator);
    _ = renderInto(&.{node}, &s, .{ .x = 0, .y = 0, .w = 20, .h = 2 }, false);
    try testing.expectEqualStrings("^", s.at(0, 0).glyph());
    try testing.expectEqualStrings("g", s.at(2, 0).glyph());
}

test "RemotePane: renderInto does not count rows past the surface; hitOrdinal(row_h = 0) is null" {
    var nodes: [5]ReconNode = undefined;
    for (&nodes) |*n| n.* = testNode("n", "", false);
    var s = try Surface.init(testing.allocator, 20, 3);
    defer s.deinit(testing.allocator);
    const drawn = renderInto(&nodes, &s, .{ .x = 0, .y = 0, .w = 20, .h = 10 }, true);
    try testing.expectEqual(@as(u16, 3), drawn); // the surface's rows, not the rect's
    try testing.expectEqual(@as(?usize, null), hitOrdinal(5, .{ .x = 0, .y = 0, .w = 20, .h = 10 }, 1, 1, 0));
    try testing.expectEqual(@as(?usize, 1), hitOrdinal(5, .{ .x = 0, .y = 0, .w = 20, .h = 10 }, 1, 1, 1));
}

test "RemotePane: reconstruct cuts a name at a scalar boundary, never through one" {
    // 47 ASCII + a 2-byte scalar: NAME_CAP (48) would split it.
    const long = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\u{e9}"; // 47 x a
    var tb = TextBlock.init(long);
    tb.control.role = .label;
    var sink = SemanticWire{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [1024]u8 = undefined;
    const n = sink.serialize(&buf);
    var out: [4]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(r.n >= 1);
    try testing.expect(std.unicode.utf8ValidateSlice(out[0].name()));
    try testing.expectEqual(@as(usize, 47), out[0].name().len);
}

test "RemotePane: paintFn cap-gate — owner view has MORE pixel content than public view (secret extra row)" {
    // A fixture with a PUBLIC Run button + a SECRET API key field (same as serializeFixture).
    // PUBLIC view  → only Run button reconstructs → fewer rows of drawn text → fewer non-zero pixels.
    // OWNER  view  → Run + API key both reconstruct → more rows → more non-zero pixels.
    // Proves the cap-gate holds through the PIXEL path: secret content is absent from the public pixel
    // output, and present in the owner output. Background = 0x000000 (default_pixel_theme.bg) so the
    // count of non-zero pixels counts only glyph pixels — reliable signal for "more rows drawn".
    const PX_W: u32 = 160;
    const PX_H: u32 = 64;

    // --- public view ---
    var buf_pub: [1024]u8 = undefined;
    const n_pub = serializeFixture(&buf_pub, .{}); // PUBLIC-only: Run present, API key absent
    var pane_pub = RemotePane.init(1, .{});
    pane_pub.setProjection(buf_pub[0..n_pub]);
    pane_pub.control.native_paint = true;
    pane_pub.control.arrange(.{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    var pixels_pub: [PX_W * PX_H]u32 = @splat(0);
    var ps_pub = psx.PixelSurface{
        .pixels = &pixels_pub,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &psx.default_pixel_theme,
        .metrics = psx.font8x8_metrics,
    };
    var painter_pub = psx.PixelPainter.init(&ps_pub, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    pane_pub.control.paint(&painter_pub, pane_pub.control.rect, &paint_test_theme);

    // --- owner view ---
    var buf_own: [1024]u8 = undefined;
    const n_own = serializeFixture(&buf_own, .{ .held = &.{SECRET} }); // OWNER: Run + API key present
    var pane_own = RemotePane.init(2, .{});
    pane_own.setProjection(buf_own[0..n_own]);
    pane_own.control.native_paint = true;
    pane_own.control.arrange(.{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    var pixels_own: [PX_W * PX_H]u32 = @splat(0);
    var ps_own = psx.PixelSurface{
        .pixels = &pixels_own,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &psx.default_pixel_theme,
        .metrics = psx.font8x8_metrics,
    };
    var painter_own = psx.PixelPainter.init(&ps_own, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    pane_own.control.paint(&painter_own, pane_own.control.rect, &paint_test_theme);

    // Count non-zero (glyph) pixels in each view — bg=0x000000 so background pixels are 0.
    var count_pub: usize = 0;
    var count_own: usize = 0;
    for (pixels_pub) |p| if (p != 0) {
        count_pub += 1;
    };
    for (pixels_own) |p| if (p != 0) {
        count_own += 1;
    };

    // The owner view drew MORE glyph pixels: the API key field adds an extra row the public view lacks.
    try testing.expect(count_own > count_pub);
}

test "reconstruct: a producer's typed semantic VALUE survives the cross-process byte trip" {
    // A real Calendar (not a synthetic fixture) is the producer here — the consumer never saw the
    // source Control, only the cap-attenuated wire bytes, exactly the "tree-into-app" property this
    // module's doc comment names.
    var cal = try Calendar.init(2026, 9);
    cal.setDay(11);
    var sink = SemanticWire{};
    semanticView(&cal.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [256]u8 = undefined;
    const n = sink.serialize(&buf);

    var out: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &out);
    try testing.expect(!r.truncated);
    try testing.expectEqual(@as(usize, 1), r.n);
    switch (out[0].typedValue()) {
        .date => |d| {
            try testing.expectEqual(@as(u16, 2026), d.year);
            try testing.expectEqual(std.time.epoch.Month.sep, d.month);
            try testing.expectEqual(@as(u8, 11), d.day);
        },
        else => return error.WrongTypedVariant,
    }

    // REVERT-PROOF: a control with no declared value (no selection ⇒ producer-side `.none`) reconstructs
    // as `.none`, not a stale/leftover date from a differently-shaped ReconNode reused across calls.
    cal.setDay(0);
    var sink2 = SemanticWire{};
    semanticView(&cal.control, .{ .host_focused = true, .overlay = null }, &sink2);
    var buf2: [256]u8 = undefined;
    const n2 = sink2.serialize(&buf2);
    var out2: [MAX_NODES]ReconNode = undefined;
    const r2 = reconstruct(buf2[0..n2], &out2);
    try testing.expectEqual(@as(usize, 1), r2.n);
    try testing.expectEqual(core.SemanticValue.none, out2[0].typedValue());
}

test "reconstruct: an open menu reconstructs as a keys LAYER after the base — its own depth, the base's ordinals unmoved, rendered floating" {
    const ContextMenu = @import("context_menu.zig").ContextMenu;
    const Item = @import("context_menu.zig").Item;
    const OverlayLayer = render.OverlayLayer;
    var run_tb = TextBlock.init("Run");
    run_tb.control.role = .button;
    run_tb.control.focused = true; // the base's ring target
    var kids = [_]*Control{&run_tb.control};
    var panel = StackPanel.init(&kids);
    const items = [_]Item{
        .{ .menu_item = .{ .label = "&Cut" } },
        .{ .menu_item = .{ .label = "&Copy" } },
    };
    var menu = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    try menu.open(&layer, &run_tb.control, 0, 2, .{ .w = 30, .h = 8 }); // a menu FOR the Run button

    var sink = SemanticWire{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = &layer }, &sink);
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect(semantic.streamWellFormed(buf[0..n]));
    var nodes: [MAX_NODES]ReconNode = undefined;
    const r = reconstruct(buf[0..n], &nodes);
    try testing.expectEqual(@as(usize, 5), r.n); // group, Run | list, Cut, Copy
    try testing.expectEqual(@as(u8, 1), r.key_layer); // the menu is where keys go
    // Base: layer 0, the ordinals a closed menu would give them.
    try testing.expectEqual(@as(u8, 0), nodes[0].layer);
    try testing.expectEqualStrings("Run", nodes[1].name());
    try testing.expectEqual(@as(u8, 0), nodes[1].layer);
    try testing.expect(!nodes[1].state.focused); // the base does not have the keys while the menu does
    // The menu: layer 1, depth relative to its own root.
    try testing.expectEqual(Role.list, nodes[2].role);
    try testing.expectEqual(@as(u8, 1), nodes[2].layer);
    try testing.expectEqual(@as(u8, 0), nodes[2].depth);
    try testing.expectEqualStrings("Cut", nodes[3].name());
    try testing.expectEqual(@as(u8, 1), nodes[3].depth);
    try testing.expect(nodes[3].state.focused and nodes[3].state.selected);
    // Every reconstruction index IS the producer's ordinal for the same node (READ = INVOKE addressing).
    try testing.expectEqual(&menu.control, semantic.resolveProjected(&panel.control, &layer, .{}, @fromBackingInt(@intCast(2))).?);
    try testing.expectEqualStrings("Copy", semantic.resolveProjected(&panel.control, &layer, .{}, @fromBackingInt(@intCast(4))).?.name);

    // Rendered: one row per node (row i = ordinal i), the layer root marked floating.
    var cells: [30 * 6]core.Cell = @splat(.{});
    var s = Surface{ .cells = &cells, .w = 30, .h = 6 };
    try testing.expectEqual(@as(u16, 5), renderToSurface(nodes[0..r.n], &s, r.truncated));
    try testing.expect(surfaceHas(&s, "^ list"));
    try testing.expect(surfaceHas(&s, ">menuitem Cut"));
}
