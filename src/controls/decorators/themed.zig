//! `Themed` — an explicit theme scope for a subtree (design 2026-12-14 §1, "No cascade"). It draws nothing and
//! sizes to its child; everything under it reads `theme` as its base, replacing the WHOLE token set (a dark
//! sidebar needs `border`, `hover`, `accent` and the bevel pair too, not only `fg`/`bg`). A control's own
//! `style` still wins inside, and a nested `Themed` replaces an outer one. Cell projection: `render` installs
//! the theme. Pixel projection: `VTable.scope_theme` makes `paintNode` hand it to the children.
//! A `style` set on the `Themed` itself has no effect: the scope is the theme.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Theme = core.Theme;

pub const Themed = struct {
    control: Control,
    child: *Control,
    theme: *const Theme,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .scope_theme = scopeFn };

    pub fn init(child: *Control, theme: *const Theme) Themed {
        return .{ .control = .{ .vtable = &vtable }, .child = child, .theme = theme };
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
        s.theme = self.theme;
        s.styled_over = null;
        self.child.render(s);
    }
    fn childrenFn(c: *Control) []const *Control {
        const self: *const Themed = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
    fn scopeFn(c: *const Control) *const Theme {
        const self: *const Themed = @fieldParentPtr("control", c);
        return self.theme;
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

const scope: Theme = .{
    .bg = .white,
    .fg = .magenta,
    .accent = .cyan,
    .danger = .yellow,
    .hover = .blue,
    .border = .red,
    .bevel_light = .yellow,
    .bevel_dark = .magenta,
    .pixel = .{}, // the scope replaces `pixel` too: without it the subtree paints as cells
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

    const inner: Theme = blk: {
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
    inner_bd.elevation = .raised;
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
    bd2.elevation = .raised;
    var root2 = Border.init(&bd2.control);
    var ps2 = try pixelsUnder(&root2.control, 200, 80);
    defer ps2.deinit(testing.allocator);
    try testing.expect(!has(ps2.pixels[0..n], ps2.theme.resolveCell(.magenta, false)));
    try testing.expect(!has(ps2.pixels[0..n], ps2.theme.resolveCell(.yellow, false)));
}
