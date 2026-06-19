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
    // Frame thickness in the layout unit, resolved in measure (one glyph wide × one line tall) and
    // reused by arrange. Cell ⇒ 1×1 (the current behaviour); a pixel context ⇒ the glyph/line size.
    inset_w: u16 = 1,
    inset_h: u16 = 1,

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

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Border = @fieldParentPtr("control", c);
        self.inset_w = ctx.textWidth("│"); // one vertical-edge glyph wide (cell ⇒ 1)
        self.inset_h = ctx.line_height; //    one line tall          (cell ⇒ 1)
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const inner = Size{ .w = if (avail.w > dw) avail.w - dw else 0, .h = if (avail.h > dh) avail.h - dh else 0 };
        const d = self.child.measure(inner, ctx);
        return .{ .w = d.w +| dw, .h = d.h +| dh };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Border = @fieldParentPtr("control", c);
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const inner = Rect{
            .x = final.x +| self.inset_w,
            .y = final.y +| self.inset_h,
            .w = if (final.w > dw) final.w - dw else 0,
            .h = if (final.h > dh) final.h - dh else 0,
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
        // The frame inks in the theme's `border` token (visible borders are the ruled identity) unless
        // this Border carries an explicit per-instance `fg` override (≠ .default).
        const col: Color = if (self.fg == .default) s.theme.color(.border) else self.fg;
        s.putCluster(r.x, r.y, g.tl, 1, col, .default);
        s.putCluster(right, r.y, g.tr, 1, col, .default);
        s.putCluster(r.x, bottom, g.bl, 1, col, .default);
        s.putCluster(right, bottom, g.br, 1, col, .default);
        var x = r.x + 1;
        while (x < right) : (x += 1) {
            s.putCluster(x, r.y, g.h, 1, col, .default);
            s.putCluster(x, bottom, g.h, 1, col, .default);
        }
        var y = r.y + 1;
        while (y < bottom) : (y += 1) {
            s.putCluster(r.x, y, g.v, 1, col, .default);
            s.putCluster(right, y, g.v, 1, col, .default);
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
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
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
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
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

test "Border: the frame inks from the theme's border token; a swapped theme drives it" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    // default theme ⇒ green border
    {
        var s = try renderBox(&bd, testing.allocator);
        defer s.deinit(testing.allocator);
        try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // ┌ inks the theme border (green)
    }
    // a swapped theme ⇒ its border color reaches the frame cells (the seam, end-to-end)
    const custom = core.Theme{
        .bg = .black,    .fg = .white, .accent = .yellow, .danger = .red,
        .hover = .cyan,  .border = .magenta, .bevel_light = .white, .bevel_dark = .black,
    };
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bd.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(testing.allocator, d.w, d.h);
    defer s.deinit(testing.allocator);
    s.theme = &custom;
    bd.control.render(&s);
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // ┌ now the custom border color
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
