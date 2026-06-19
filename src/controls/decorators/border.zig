//! `Border` — a single-child decorator: a one-cell box-drawing frame (+ a one-cell interior inset). Its
//! desired size is the child's plus 2 on each axis; it arranges the child inset by one and paints the
//! frame around the child's rect. (Unicode box-drawing glyphs — width 1 — exercise the cluster cells.)

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

pub const Border = struct {
    /// The six pieces of a box frame.
    pub const Glyphs = struct { tl: []const u8, tr: []const u8, bl: []const u8, br: []const u8, h: []const u8, v: []const u8 };
    const light: Glyphs = .{ .tl = "┌", .tr = "┐", .bl = "└", .br = "┘", .h = "─", .v = "│" }; // U+250x
    const double: Glyphs = .{ .tl = "╔", .tr = "╗", .bl = "╚", .br = "╝", .h = "═", .v = "║" }; // U+255x
    // 7-bit fallbacks: no box-drawing, so single is `+ - |`; double hints heaviness with `=`.
    const ascii_light: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "-", .v = "|" };
    const ascii_double: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "=", .v = "|" };

    control: Control,
    child: *Control,
    fg: Color = .default,
    /// Line weight. A GUI backend reads it as a numeric stroke width; on the terminal it selects single
    /// (`1`, the `┌─│` box) vs double (`≥2`, the `╔═║` box). The fallback is 7-bit ASCII `+ - |`, which
    /// has no box-drawing, so single/double collapse there. (Box-drawing also exists in CP437/8-bit
    /// encodings incl. the double set — but that's an encoding-translation concern for a CP437/VGA
    /// backend, which would map the Unicode `─`/`═` cells to their CP437 bytes and keep real frames.)
    thickness: u8 = 1,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(child: *Control) Border {
        return .{ .control = .{ .vtable = &vtable }, .child = child };
    }

    /// The frame glyphs to draw. `.unicode`/`.cp437` both have box-drawing (the Unicode `─`/`═` cells
    /// are mapped to CP437 bytes at present-time by a VGA backend); `.ascii7` falls back to `+ - |`,
    /// with `=` hinting a double. Single vs double is chosen by `thickness` (1 vs ≥2).
    fn currentGlyphs(self: *const Border) Glyphs {
        const dbl = self.thickness >= 2;
        return switch (core.glyphs.current()) {
            .unicode, .cp437 => if (dbl) double else light,
            .ascii7 => if (dbl) ascii_double else ascii_light,
        };
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *Border = @fieldParentPtr("control", c);
        const inner = Size{ .w = if (avail.w > 2) avail.w - 2 else 0, .h = if (avail.h > 2) avail.h - 2 else 0 };
        const d = self.child.measure(inner);
        return .{ .w = d.w +| 2, .h = d.h +| 2 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Border = @fieldParentPtr("control", c);
        const inner = Rect{
            .x = final.x +| 1,
            .y = final.y +| 1,
            .w = if (final.w > 2) final.w - 2 else 0,
            .h = if (final.h > 2) final.h - 2 else 0,
        };
        self.child.arrange(inner);
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Border = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w < 2 or r.h < 2) {
            self.child.render(s);
            return;
        }
        const right = r.x + r.w - 1;
        const bottom = r.y + r.h - 1;
        const g = self.currentGlyphs();
        s.putCluster(r.x, r.y, g.tl, 1, self.fg, .default);
        s.putCluster(right, r.y, g.tr, 1, self.fg, .default);
        s.putCluster(r.x, bottom, g.bl, 1, self.fg, .default);
        s.putCluster(right, bottom, g.br, 1, self.fg, .default);
        var x = r.x + 1;
        while (x < right) : (x += 1) {
            s.putCluster(x, r.y, g.h, 1, self.fg, .default);
            s.putCluster(x, bottom, g.h, 1, self.fg, .default);
        }
        var y = r.y + 1;
        while (y < bottom) : (y += 1) {
            s.putCluster(r.x, y, g.v, 1, self.fg, .default);
            s.putCluster(right, y, g.v, 1, self.fg, .default);
        }
        self.child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Border = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

fn renderBox(bd: *Border, alloc: std.mem.Allocator) !Surface {
    const d = bd.control.measure(.{ .w = 20, .h = 5 });
    bd.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(alloc, d.w, d.h);
    bd.control.render(&s);
    return s;
}

test "Border: single (light) frame by default; child is inset; content drawn" {
    core.glyphs.force(.unicode); // pin the policy for a deterministic assertion
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    const d = bd.control.measure(.{ .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 4), d.w); // "hi" (2) + 2
    try testing.expectEqual(@as(u16, 3), d.h); // 1 + 2
    var s = try renderBox(&bd, testing.allocator);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(@as(u16, 1), t.control.rect.x); // child inset by one cell
    try testing.expectEqual(@as(u16, 1), t.control.rect.y);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌"));
    try testing.expect(std.mem.eql(u8, s.at(3, 0).glyph(), "┐"));
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "└"));
    try testing.expect(std.mem.eql(u8, s.at(3, 2).glyph(), "┘"));
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "h")); // child content inside the frame
}

test "Border: thickness >= 2 draws the double frame on .unicode and .cp437" {
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    bd.thickness = 2;
    // .cp437 has the double box-drawing set too (the Unicode cells are CP437-encoded at present-time)
    for ([_]core.glyphs.Tier{ .unicode, .cp437 }) |tier| {
        core.glyphs.force(tier);
        var s = try renderBox(&bd, testing.allocator);
        defer s.deinit(testing.allocator);
        try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "╔"));
        try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "═"));
        try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "║"));
    }
}

test "Border: .ascii7 falls back to + - | (single) and + = | (double)" {
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var single = Border.init(&t.control); // thickness 1
    var s1 = try renderBox(&single, testing.allocator);
    defer s1.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s1.at(0, 0).glyph(), "+"));
    try testing.expect(std.mem.eql(u8, s1.at(1, 0).glyph(), "-"));
    try testing.expect(std.mem.eql(u8, s1.at(0, 1).glyph(), "|"));
    var dbl = Border.init(&t.control);
    dbl.thickness = 2; // no 7-bit double box ⇒ '=' hints heaviness
    var s2 = try renderBox(&dbl, testing.allocator);
    defer s2.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s2.at(0, 0).glyph(), "+"));
    try testing.expect(std.mem.eql(u8, s2.at(1, 0).glyph(), "=")); // double horizontal hint
    try testing.expect(std.mem.eql(u8, s2.at(0, 1).glyph(), "|"));
}
