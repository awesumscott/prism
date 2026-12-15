//! `Themed` — an explicit theme scope for a subtree (design 2026-12-14 §1, "No cascade"). It draws nothing and
//! sizes to its child; everything under it reads the outer theme with the scope's `Palette` (all eight colour
//! tokens: a dark sidebar needs `border`, `hover`, `accent` and the bevel pair too, not only `fg`/`bg`).
//! Non-colour fields (`pixel`, `density`) are inherited: a scope changes colours, never the drawing mode or
//! metrics. A control's own `style` still wins inside, and a nested `Themed` replaces an outer one's colours.
//! Cell projection: `render` installs the scoped theme and fills the scope's bg. Pixel projection:
//! `VTable.scope_theme` makes `paintNode` hand it to the children.
//! A `style` set on the `Themed` itself has no effect: the scope is the palette.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Theme = core.Theme;
const Palette = core.Palette;

pub const Themed = struct {
    control: Control,
    child: *Control,
    palette: *const Palette,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .scope_theme = scopeFn };

    pub fn init(child: *Control, palette: *const Palette) Themed {
        return .{ .control = .{ .vtable = &vtable }, .child = child, .palette = palette };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Themed = @fieldParentPtr("control", c);
        return self.child.measure(avail, ctx);
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Themed = @fieldParentPtr("control", c);
        self.child.arrange(final);
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Themed = @fieldParentPtr("control", c);
        const saved = .{ s.theme, s.styled_over };
        defer {
            s.theme = saved[0];
            s.styled_over = saved[1];
        }
        const scoped = self.palette.over(saved[1] orelse saved[0]);
        s.theme = &scoped;
        s.styled_over = null;
        self.child.render(s);
        s.fillDefaultBg(c.rect, scoped.bg);
    }
    fn childrenFn(c: *Control) []const *Control {
        const self: *const Themed = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
    fn scopeFn(c: *const Control, outer: *const Theme) Theme {
        const self: *const Themed = @fieldParentPtr("control", c);
        return self.palette.over(outer);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const render = @import("../../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelSurface = pixel_surface.PixelSurface;
const TextBlock = @import("../text_block.zig").TextBlock;
const Border = @import("border.zig").Border;
const Checkbox = @import("../checkbox.zig").Checkbox;

const scope: Palette = .{
    .bg = .white,
    .fg = .magenta,
    .accent = .cyan,
    .danger = .yellow,
    .hover = .blue,
    .border = .red,
    .bevel_light = .yellow,
    .bevel_dark = .magenta,
};

fn cellsOf(c: *Control, w: u16, h: u16) !Surface {
    _ = c.measure(.{ .w = w, .h = h }, core.layout.cell);
    c.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var s = try Surface.init(testing.allocator, w, h);
    c.render(&s);
    return s;
}

test "Themed: cell render reads every token from the scope (border frame, fg text); outside is unchanged" {
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    var th = Themed.init(&bd.control, &scope);
    var s = try cellsOf(&th.control, 6, 3);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.white, s.at(2, 1).bg); // the scope fills its rect with its `bg`
    try testing.expectEqual(core.Color.red, s.at(0, 0).fg); // the scope's `border` token (default theme's differs)
    try testing.expectEqual(core.Color.magenta, s.at(1, 1).fg); // the scope's `fg`
    try testing.expect(core.default_theme.border != .red and core.default_theme.fg != .magenta);

    // the same tree without the scope: the surface's own theme
    var s0 = try cellsOf(&bd.control, 6, 3);
    defer s0.deinit(testing.allocator);
    try testing.expectEqual(core.default_theme.color(.border), s0.at(0, 0).fg);
    try testing.expectEqual(core.default_theme.fg, s0.at(1, 1).fg);

    // a sibling after the scope is not touched: render restores the theme
    var s2 = try Surface.init(testing.allocator, 6, 3);
    defer s2.deinit(testing.allocator);
    const before = s2.theme;
    th.control.render(&s2);
    try testing.expectEqual(before, s2.theme);
    try testing.expectEqual(@as(?*const Theme, null), s2.styled_over);
}

test "Themed: a control's own style wins inside the scope; nested scopes: the inner" {
    var t = TextBlock.init("hi");
    t.control.style = .{ .fg = .green };
    var th = Themed.init(&t.control, &scope);
    var s = try cellsOf(&th.control, 4, 1);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg);

    const inner: Palette = blk: {
        var x = scope;
        x.fg = .blue;
        break :blk x;
    };
    var t2 = TextBlock.init("hi");
    var in = Themed.init(&t2.control, &inner);
    var out = Themed.init(&in.control, &scope);
    var s2 = try cellsOf(&out.control, 4, 1);
    defer s2.deinit(testing.allocator);
    try testing.expectEqual(core.Color.blue, s2.at(0, 0).fg);
}

test "Themed: a style on the Themed itself has no effect, even over a scope whose bg is .default (F9)" {
    var pal = scope;
    pal.bg = .default; // leaves the scope's own fill with nothing to fill: a stray style fill would show
    var tb = TextBlock.init("hi");
    var th = Themed.init(&tb.control, &pal);
    th.control.style = .{ .bg = .blue, .fg = .red };
    var s = try cellsOf(&th.control, 6, 1);
    defer s.deinit(testing.allocator);
    for (s.cells) |cl| {
        try testing.expect(cl.bg != .blue);
        try testing.expect(cl.fg != .red);
    }
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // the scope's fg, as ever
}

fn pixelsUnder(root: *Control, w: u16, h: u16) !PixelSurface {
    var ps = try PixelSurface.init(testing.allocator, w, h);
    const theme = &pxt.native_theme;
    for (ps.pixels[0 .. @as(usize, w) * h]) |*p| p.* = ps.theme.resolveCell(theme.bg, true);
    const pm = theme.pixel.?;
    _ = root.measure(.{ .w = w, .h = h }, pixel_surface.layoutContextNative(ps.metrics, &pm));
    root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var adapter = try pixel_surface.CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    pixel_surface.paintControl(root, &ps, theme, &adapter);
    return ps;
}

fn has(pixels: []const u32, v: u32) bool {
    for (pixels) |p| if (p == v) return true;
    return false;
}

test "Themed: pixel paint reads every token from the scope (ink, bevel); outside is unchanged" {
    // native root (so the walk recurses) > Themed > native Border > native Checkbox
    var cb = Checkbox.init("c", true);
    var inner_bd = Border.init(&cb.control);
    inner_bd.control.style.elevation = .raised;
    var th = Themed.init(&inner_bd.control, &scope);
    var root = Border.init(&th.control);
    var ps = try pixelsUnder(&root.control, 200, 80);
    defer ps.deinit(testing.allocator);
    const n = @as(usize, 200) * 80;
    try testing.expect(has(ps.pixels[0..n], ps.theme.resolveCell(.magenta, false))); // scope fg: the checkbox ink
    try testing.expect(has(ps.pixels[0..n], ps.theme.resolveCell(.yellow, false))); // scope bevel_light: the inner border

    // the same tree with no scope: neither scope colour appears (the window theme's green / cyan bevel)
    var cb2 = Checkbox.init("c", true);
    var bd2 = Border.init(&cb2.control);
    bd2.control.style.elevation = .raised;
    var root2 = Border.init(&bd2.control);
    var ps2 = try pixelsUnder(&root2.control, 200, 80);
    defer ps2.deinit(testing.allocator);
    try testing.expect(!has(ps2.pixels[0..n], ps2.theme.resolveCell(.magenta, false)));
    try testing.expect(!has(ps2.pixels[0..n], ps2.theme.resolveCell(.yellow, false)));

    // the scope's bg reaches the flushed cells of a cell subtree (cell layout, up-front cell render, then the walk)
    var tb = TextBlock.init("hi");
    var th3 = Themed.init(&tb.control, &scope);
    var ps3 = try PixelSurface.init(testing.allocator, 200, 80);
    defer ps3.deinit(testing.allocator);
    var adapter = try pixel_surface.CellAdapter.init(testing.allocator, &ps3);
    defer adapter.deinit(testing.allocator);
    _ = th3.control.measure(.{ .w = 6, .h = 2 }, core.layout.cell);
    th3.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 2 });
    th3.control.render(&adapter.surface);
    pixel_surface.paintControl(&th3.control, &ps3, &pxt.native_theme, &adapter);
    try testing.expect(has(ps3.pixels[0..n], ps3.theme.resolveCell(.white, true)));
}

test "Themed: a system scope inside a fixed pixel theme paints the HOST's bg and fg (F2: sys_bg / sys_fg), the cell adapter included" {
    const sys_palette: Palette = .{
        .bg = core.theme.system.bg,
        .fg = core.theme.system.fg,
        .accent = core.theme.system.accent,
        .danger = core.theme.system.danger,
        .hover = core.theme.system.hover,
        .border = core.theme.system.border,
        .bevel_light = core.theme.system.bevel_light,
        .bevel_dark = core.theme.system.bevel_dark,
    };
    const host = core.SystemColors{ .bg = 0x123456, .fg = 0xFEDCBA, .accent = 0x010203, .danger = 0x040506, .hover = 0x070809, .border = 0x0A0B0C, .bevel_light = 0x0D0E0F, .bevel_dark = 0x101112 };
    var tb = TextBlock.init("hi");
    var th = Themed.init(&tb.control, &sys_palette);
    var ps = try PixelSurface.init(testing.allocator, 200, 80);
    defer ps.deinit(testing.allocator);
    var pt = pixel_surface.default_pixel_theme;
    pt.system = &host;
    ps.theme = &pt;
    var adapter = try pixel_surface.CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    _ = th.control.measure(.{ .w = 6, .h = 2 }, core.layout.cell);
    th.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 2 });
    th.control.render(&adapter.surface);
    pixel_surface.paintControl(&th.control, &ps, &pxt.native_theme, &adapter);
    const n = @as(usize, 200) * 80;
    try testing.expect(has(ps.pixels[0..n], host.bg)); // the scope's field is the host's, not the fixed theme's
    try testing.expect(has(ps.pixels[0..n], host.fg)); // and so is the ink
    try testing.expect(ps.theme.bg != host.bg); // (the outer theme's own bg really differs)

    // A terminal projection is unchanged: both roles are the default colours (SGR 39 / 49).
    var s = try cellsOf(&th.control, 4, 1);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.sys_fg, s.at(0, 0).fg);
    try testing.expectEqual(core.Color.sys_bg, s.at(3, 0).bg);
    try testing.expectEqual(core.Color.default, render.framebuffer.terminalRole(.sys_fg).?);
    try testing.expectEqual(core.Color.default, render.framebuffer.terminalRole(.sys_bg).?);
}

const DensityProbe = struct {
    control: Control = .{ .vtable = &vt },
    seen: Theme = undefined,
    const vt = Control.VTable{ .measure = m, .arrange = a, .render = r, .children = ch };
    fn m(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{ .w = 1, .h = 1 };
    }
    fn a(c: *Control, f: Rect) void {
        c.rect = f;
    }
    fn r(c: *const Control, s: *Surface) void {
        const self: *DensityProbe = @constCast(@fieldParentPtr("control", c));
        self.seen = s.theme.*;
    }
    fn ch(_: *Control) []const *Control {
        return &.{};
    }
};

test "Themed: a colours-only scope inherits density and pixel from the outer theme (cell render, scope_theme)" {
    var outer = pxt.native_theme;
    outer.density = .{ .pad = 2, .gap = 3 };
    var probe: DensityProbe = .{};
    var th = Themed.init(&probe.control, &scope);

    // the pixel walk's value: outer's metrics, the scope's colours
    const v = th.control.vtable.scope_theme.?(&th.control, &outer);
    try testing.expectEqual(outer.density, v.density);
    try testing.expectEqual(outer.pixel, v.pixel);
    try testing.expect(v.pixel != null);
    try testing.expectEqual(core.Color.magenta, v.fg);

    // the cell render builds the same value from the surface's theme
    var s = try Surface.init(testing.allocator, 4, 2);
    defer s.deinit(testing.allocator);
    s.theme = &outer;
    _ = th.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    th.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 });
    th.control.render(&s);
    try testing.expectEqual(outer.density, probe.seen.density);
    try testing.expectEqual(outer.pixel, probe.seen.pixel);
    try testing.expectEqual(core.Color.magenta, probe.seen.fg);
}
