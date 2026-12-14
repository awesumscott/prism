//! Style census (01M9V871A, design 2026-12-14 §1): `Control.style` is honoured by the dispatch wrappers, so a
//! control that reads the theme's `fg` / `bg` needs no code of its own. This test is the net for a control
//! that bypasses the theme: for each control, a style of `fg = red, bg = blue` must be visible in the cell
//! render (some cell inked red, some cell on blue) and in the native pixel paint (red ink, blue fill).
//! `known_gaps` lists the controls that do not yet show a channel; the test FAILS when a listed control
//! passes, so a fix has to delete its entry. The no-cascade half: a styled container leaves the content
//! child it was handed untouched, in both projections.

const std = @import("std");
const testing = std.testing;
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelSurface = pixel_surface.PixelSurface;
const Surface = core.Surface;
const Control = core.Control;

const TextBlock = @import("text_block.zig").TextBlock;
const GroupBox = @import("group_box.zig").GroupBox;
const Card = @import("card.zig").Card;
const Tag = @import("tag.zig").Tag;
const Badge = @import("badge.zig").Badge;
const Checkbox = @import("checkbox.zig").Checkbox;
const Breadcrumb = @import("breadcrumb.zig").Breadcrumb;
const ProgressBar = @import("progress_bar.zig").ProgressBar;
const Pagination = @import("pagination.zig").Pagination;
const Stepper = @import("stepper.zig").Stepper;
const Spinner = @import("spinner.zig").Spinner;
const Separator = @import("separator.zig").Separator;
const StatusBar = @import("status_bar.zig").StatusBar;
const TabControl = @import("tab_control.zig").TabControl;
const Button = @import("button.zig").Button;
const StackPanel = @import("panels/panels.zig").StackPanel;

const probe: core.Style = .{ .fg = .red, .bg = .blue };

const Seen = struct { cell_fg: bool, cell_bg: bool, px_fg: bool, px_bg: bool };

fn cellsOf(c: *Control, w: u16, h: u16) !Surface {
    _ = c.measure(.{ .w = w, .h = h }, core.layout.cell);
    c.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var s = try Surface.init(testing.allocator, w, h);
    c.render(&s);
    return s;
}

fn pixelsOf(c: *Control, w: u16, h: u16) !PixelSurface {
    var ps = try PixelSurface.init(testing.allocator, w, h);
    const theme = &pxt.native_theme;
    for (ps.pixels[0 .. @as(usize, w) * h]) |*p| p.* = ps.theme.resolveCell(theme.bg, true);
    const pm = theme.pixel.?;
    _ = c.measure(.{ .w = w, .h = h }, pixel_surface.layoutContextNative(ps.metrics, &pm));
    c.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var adapter = try pixel_surface.CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    pixel_surface.paintControl(c, &ps, theme, &adapter);
    return ps;
}

fn has(pixels: []const u32, v: u32) bool {
    for (pixels) |p| if (p == v) return true;
    return false;
}

fn census(c: *Control, cw: u16, ch: u16, pw: u16, ph: u16) !Seen {
    c.style = probe;
    defer c.style = .{};
    var r: Seen = .{ .cell_fg = false, .cell_bg = false, .px_fg = true, .px_bg = true };
    var s = try cellsOf(c, cw, ch);
    defer s.deinit(testing.allocator);
    for (s.cells) |cl| {
        if (cl.fg == .red and !cl.cont and cl.len > 0 and cl.glyph()[0] != ' ') r.cell_fg = true;
        if (cl.bg == .blue) r.cell_bg = true;
    }
    if (c.hasPaint()) {
        var ps = try pixelsOf(c, pw, ph);
        defer ps.deinit(testing.allocator);
        const n = @as(usize, pw) * ph;
        r.px_fg = has(ps.pixels[0..n], ps.theme.resolveCell(.red, false));
        r.px_bg = has(ps.pixels[0..n], ps.theme.resolveCell(.blue, true));
    }
    return r;
}

/// Controls known not to show a channel yet (the S2 migration and the part targets close these).
/// Tag and Stepper: the pixel paint inks from other tokens (border / accent), not `fg`; Badge: a fixed chip
/// colour in both projections. The S2 migration closes these.
const known_gaps = [_][]const u8{ "Tag", "Badge", "Stepper" };

var failures: usize = 0;

fn expectSeen(name: []const u8, r: Seen) !void {
    const all = r.cell_fg and r.cell_bg and r.px_fg and r.px_bg;
    var gap = false;
    for (known_gaps) |g| {
        if (std.mem.eql(u8, g, name)) gap = true;
    }
    if (gap) {
        if (all) {
            std.debug.print("style census: {s} now passes; remove it from known_gaps\n", .{name});
            failures += 1;
        }
        return;
    }
    if (!all) {
        std.debug.print("style census: {s}: {any}\n", .{ name, r });
        failures += 1;
    }
}

test "style census: fg and bg are visible in cell render and pixel paint" {
    failures = 0;
    defer failures = 0;
    var tb = TextBlock.init("text");
    try expectSeen("TextBlock", try census(&tb.control, 12, 1, 120, 24));
    var inner = TextBlock.init("in");
    var gb = GroupBox.init("title", &inner.control);
    try expectSeen("GroupBox", try census(&gb.control, 14, 4, 140, 64));
    var card = Card.init("title", &inner.control);
    try expectSeen("Card", try census(&card.control, 14, 4, 140, 64));
    var tag = Tag.init("tag");
    try expectSeen("Tag", try census(&tag.control, 8, 1, 80, 24));
    var badge = Badge.init("3");
    try expectSeen("Badge", try census(&badge.control, 4, 1, 40, 24));
    var cb = Checkbox.init("check", true);
    try expectSeen("Checkbox", try census(&cb.control, 12, 1, 120, 24));
    const segs = [_]@import("breadcrumb.zig").Segment{ .{ .label = "a" }, .{ .label = "b" } };
    var bc = Breadcrumb.init(&segs);
    try expectSeen("Breadcrumb", try census(&bc.control, 12, 1, 120, 24));
    var pg = Pagination.init(5, 2);
    try expectSeen("Pagination", try census(&pg.control, 24, 1, 200, 24));
    var st = Stepper.init(4, 1);
    try expectSeen("Stepper", try census(&st.control, 20, 1, 200, 24));
    var sb = StatusBar.init(&.{ "ready", "ln 1" });
    try expectSeen("StatusBar", try census(&sb.control, 20, 1, 200, 24));
    try testing.expectEqual(@as(usize, 0), failures);
}

test "style: a styled container does not restyle the content child it was handed (cells and pixels)" {
    var a = TextBlock.init("hello");
    var gb = GroupBox.init("t", &a.control);
    var sp = StackPanel.init(&.{&a.control});

    // GroupBox: the content child's cells are identical to the unstyled run (only frame/title may change).
    var base = try cellsOf(&gb.control, 14, 4);
    defer base.deinit(testing.allocator);
    gb.control.style = .{ .fg = .red };
    var styled = try cellsOf(&gb.control, 14, 4);
    defer styled.deinit(testing.allocator);
    var frame_changed = false;
    for (base.cells, styled.cells, 0..) |x, y, i| {
        const cx: u16 = @intCast(i % base.w);
        const cy: u16 = @intCast(i / base.w);
        const inside = cx >= 1 and cx <= 12 and cy >= 1 and cy <= 2;
        if (inside) {
            try testing.expect(std.meta.eql(x, y));
        } else if (!std.meta.eql(x, y)) frame_changed = true;
    }
    try testing.expect(frame_changed);

    // StackPanel with a bg: the child keeps its ink; its cells differ only in bg (the panel's surface).
    var sbase = try cellsOf(&sp.control, 8, 1);
    defer sbase.deinit(testing.allocator);
    sp.control.style = .{ .fg = .red, .bg = .blue };
    var sstyled = try cellsOf(&sp.control, 8, 1);
    defer sstyled.deinit(testing.allocator);
    for (sbase.cells, sstyled.cells) |x, y| {
        if (x.glyph()[0] != ' ') try testing.expectEqual(x.fg, y.fg); // blank cells are the panel's own fill
        try testing.expect(std.mem.eql(u8, x.glyph(), y.glyph()));
    }
    try testing.expectEqual(core.Color.blue, sstyled.at(0, 0).bg);

    // Pixels: a native-painted child (Checkbox) under a styled paintless panel is pixel-identical outside the bg.
    var cb = Checkbox.init("c", true);
    var sp2 = StackPanel.init(&.{&cb.control});
    var p0 = try pixelsOf(&sp2.control, 120, 24);
    defer p0.deinit(testing.allocator);
    sp2.control.style = .{ .fg = .red };
    var p1 = try pixelsOf(&sp2.control, 120, 24);
    defer p1.deinit(testing.allocator);
    try testing.expectEqualSlices(u32, p0.pixels, p1.pixels);
}
