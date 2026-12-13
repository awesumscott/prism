//! `SemanticText` — a projection sink that renders the semantic tree as an indented text outline (the
//! verifiable demo/test output). A verb shows only if the viewer holds its cap (the projection attenuates once). Other sinks (an
//! automation/AT bridge, a structured-wire encoder) implement the same open/tomb/close/layer shape.

const std = @import("std");
const core = @import("../core/core.zig");
const Role = core.Role;
const State = core.State;
const VerbSet = core.VerbSet;
const FixedBuf = core.FixedBuf;
const SemanticValue = core.SemanticValue;

const BUF_CAP = 8192;

pub const SemanticText = struct {
    buf: FixedBuf(BUF_CAP) = .{},
    depth: usize = 0,

    fn indent(self: *SemanticText) void {
        var i: usize = 0;
        while (i < self.depth) : (i += 1) self.buf.put("  ");
    }
    // The automation `id` is deliberately not rendered — this is the human-facing outline; the id is
    // the machine address (the wire sink carries it).
    pub fn open(self: *SemanticText, role: Role, name: []const u8, _: []const u8, state: State, verbs: VerbSet, _: bool, value: []const u8, typed: SemanticValue) void {
        self.indent();
        self.buf.put(@tagName(role));
        if (name.len > 0) {
            self.buf.put(" \"");
            self.buf.put(name);
            self.buf.put("\"");
        }
        // The live value (a TextInput's typed buffer, …) — shown only when it differs from the static
        // name (most controls have no widget face, or their value IS their name; printing a redundant
        // duplicate would just be noise in the debug outline).
        if (value.len > 0 and !std.mem.eql(u8, value, name)) {
            self.buf.put(" = \"");
            self.buf.put(value);
            self.buf.put("\"");
        }
        // The control's own DECLARED typed value (a Calendar/Stepper's current selection), independent of
        // the `.edit`-widget `value` above.
        core.formatTyped(&self.buf, typed, .{ .lead = " @", .of = "/" });
        if (state.focused) self.buf.put(" *focused");
        if (state.tree.checked) self.buf.put(" *checked");
        if (state.tree.expanded) |e| self.buf.put(if (e) " *expanded" else " *collapsed");
        var it = verbs.iterator();
        while (it.next()) |v| {
            self.buf.put(" {");
            self.buf.put(@tagName(v));
            self.buf.put("}");
        }
        self.buf.put("\n");
        self.depth += 1;
    }
    pub fn tomb(self: *SemanticText, role: Role) void {
        self.indent();
        self.buf.put("<sealed: ");
        self.buf.put(@tagName(role));
        self.buf.put(">\n");
    }
    pub fn close(self: *SemanticText, role: Role) void {
        _ = role;
        self.depth -= 1;
    }
    /// A floating entry follows (Enix's semantic-ui.md "What floats above the tree"): a top-level `overlay`
    /// heading (`*keys` on the one the keyboard is routed to), the entry's subtree indented under it.
    pub fn layer(self: *SemanticText, keys: bool) void {
        self.depth = 0; // a layer begins at the top level, after the base tree / the previous entry
        self.buf.put("overlay");
        if (keys) self.buf.put(" *keys");
        self.buf.put("\n");
        self.depth = 1;
    }
    pub fn slice(self: *const SemanticText) []const u8 {
        return self.buf.slice();
    }
    /// True iff the outline outgrew its buffer and its tail was dropped.
    pub fn truncated(self: *const SemanticText) bool {
        return self.buf.truncated;
    }
    pub const REPORT_CAP = BUF_CAP + TRUNCATED_LINE.len;
    const TRUNCATED_LINE = "\xe2\x80\xa6 (truncated)\n";
    /// What a host prints: the outline, then a trailing "… (truncated)" line when it was cut — a cut outline
    /// is never presented as the whole tree. Written into `out`; the slice is the report.
    pub fn report(self: *const SemanticText, out: *[REPORT_CAP]u8) []const u8 {
        var w = core.SliceBuf.init(out);
        w.put(self.slice());
        if (self.truncated()) w.put(TRUNCATED_LINE);
        return w.slice();
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
test "SemanticText: an outline past the buffer is flagged truncated, cut on a scalar boundary, and the report ends with the marker" {
    const testing = std.testing;
    const controls = @import("../controls/controls.zig");
    const semanticView = @import("projection.zig").semanticView;
    // Euro signs (3 bytes each): 8192 is not a multiple of 3 past the `label "` prefix, so a byte clamp
    // would split one.
    var name: [BUF_CAP + 100]u8 = undefined;
    for (0..name.len / 3) |i| @memcpy(name[i * 3 ..][0..3], "\u{20AC}");
    var tb = controls.TextBlock.init("x");
    tb.control.name = name[0 .. name.len / 3 * 3];
    var v = SemanticText{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(v.truncated());
    try testing.expect(std.unicode.utf8ValidateSlice(v.slice())); // never a split scalar
    var out: [SemanticText.REPORT_CAP]u8 = undefined;
    try testing.expect(std.mem.endsWith(u8, v.report(&out), "\xe2\x80\xa6 (truncated)\n"));

    // A whole outline reports exactly itself.
    var small = SemanticText{};
    var ok_tb = controls.TextBlock.init("ok");
    semanticView(&ok_tb.control, .{ .host_focused = true, .overlay = null }, &small);
    try testing.expect(!small.truncated());
    try testing.expectEqualStrings(small.slice(), small.report(&out));
}

test "SemanticText: a disclosure row narrates expanded or collapsed; a leaf says neither" {
    const testing = std.testing;
    const controls = @import("../controls/controls.zig");
    const semanticView = @import("projection.zig").semanticView;
    var tb = controls.TextBlock.init("src");
    tb.control.role = .listitem;
    var v = SemanticText{};
    tb.control.sem_state.expanded = true;
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), " *expanded") != null);
    tb.control.sem_state.expanded = false;
    var v2 = SemanticText{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v2);
    try testing.expect(std.mem.find(u8, v2.slice(), " *collapsed") != null);
    tb.control.sem_state.expanded = null;
    var v3 = SemanticText{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v3);
    try testing.expect(std.mem.find(u8, v3.slice(), "*expanded") == null and std.mem.find(u8, v3.slice(), "*collapsed") == null);
}
