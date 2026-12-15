//! Keyboard-focus cue contract (01M9V1JDR): every focusable control that draws a cue shows it in BOTH
//! projections only when focus-lit (focused AND the host owns focus). The same instance is drawn three ways
//! (unfocused / focused+host / focused with the host backgrounded); the lit draw must differ from the
//! unfocused one, and the backgrounded draw must equal it, cell for cell and pixel for pixel.

const std = @import("std");
const testing = std.testing;
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelSurface = pixel_surface.PixelSurface;
const PixelPainter = pixel_surface.PixelPainter;
const Surface = core.Surface;
const Control = core.Control;

const TabControl = @import("tab_control.zig").TabControl;
const ScrollBar = @import("scroll_bar.zig").ScrollBar;
const SplitView = @import("split_view.zig").SplitView;
const Pagination = @import("pagination.zig").Pagination;
const Calendar = @import("calendar.zig").Calendar;
const PropertyGrid = @import("property_grid.zig").PropertyGrid;
const PropertyRow = @import("property_grid.zig").PropertyRow;
const Stepper = @import("stepper.zig").Stepper;
const ColorPicker = @import("color_picker.zig").ColorPicker;
const Tag = @import("tag.zig").Tag;
const TextBlock = @import("text_block.zig").TextBlock;
const ScrollViewer = @import("scroll_viewer.zig").ScrollViewer;
const StackPanel = @import("panels/panels.zig").StackPanel;

fn cellDraw(c: *Control, w: u16, h: u16, focused: bool, host: bool) !Surface {
    _ = c.measure(.{ .w = w, .h = h }, core.layout.cell);
    c.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    c.focused = focused;
    var s = try Surface.init(testing.allocator, w, h);
    s.host_focused = host;
    c.render(&s);
    return s;
}

fn pixelDraw(c: *Control, w: u16, h: u16, focused: bool, host: bool) !PixelSurface {
    var ps = try PixelSurface.init(testing.allocator, w, h);
    ps.host_focused = host;
    const pm = pxt.native_theme.pixel.?;
    _ = c.measure(.{ .w = w, .h = h }, pixel_surface.layoutContextNative(ps.metrics, &pm));
    c.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    c.focused = focused;
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    c.paint(&painter, c.rect, &pxt.native_theme);
    return ps;
}

fn cellsEqual(a: *const Surface, b: *const Surface) bool {
    for (a.cells, b.cells) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

/// The cue contract for one control in both projections. `cw`x`ch` cells, `pw`x`ph` pixels.
fn expectCue(c: *Control, cw: u16, ch: u16, pw: u16, ph: u16) !void {
    var off = try cellDraw(c, cw, ch, false, true);
    defer off.deinit(testing.allocator);
    var lit = try cellDraw(c, cw, ch, true, true);
    defer lit.deinit(testing.allocator);
    var bg = try cellDraw(c, cw, ch, true, false);
    defer bg.deinit(testing.allocator);
    try testing.expect(!cellsEqual(&off, &lit)); // cell: focus-lit differs from unfocused
    try testing.expect(cellsEqual(&off, &bg)); // cell: host backgrounded looks unfocused

    var poff = try pixelDraw(c, pw, ph, false, true);
    defer poff.deinit(testing.allocator);
    var plit = try pixelDraw(c, pw, ph, true, true);
    defer plit.deinit(testing.allocator);
    var pbg = try pixelDraw(c, pw, ph, true, false);
    defer pbg.deinit(testing.allocator);
    try testing.expect(!std.mem.eql(u32, poff.pixels, plit.pixels)); // pixel: focus-lit differs
    try testing.expectEqualSlices(u32, poff.pixels, pbg.pixels); // pixel: host backgrounded looks unfocused
}

test "focus cue: TabControl" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{ .{ .title = "A", .content = &a.control }, .{ .title = "B", .content = &b.control } });
    try expectCue(&tc.control, 20, 4, 120, 64);
}

test "focus cue: TabControl cell cue lands on the selected tab only" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{ .{ .title = "A", .content = &a.control }, .{ .title = "B", .content = &b.control } });
    var s = try cellDraw(&tc.control, 20, 4, true, true);
    defer s.deinit(testing.allocator);
    // " A  B ": the selected tab A spans x 0..3 reversed (bg ink over accent fill); tab B (x 3..6) is untouched.
    try testing.expectEqual(s.theme.color(.accent), s.at(1, 0).bg);
    try testing.expectEqual(core.Color.default, s.at(4, 0).bg);
}

test "focus cue: ScrollBar vertical and horizontal" {
    var v = ScrollBar.init(.vertical);
    v.thumb_ratio = 0.3;
    try expectCue(&v.control, 1, 8, 17, 64);
    var h = ScrollBar.init(.horizontal);
    h.thumb_ratio = 0.3;
    try expectCue(&h.control, 12, 1, 120, 17);
}

test "focus cue: SplitView sash, horizontal and vertical" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sh = SplitView.init(&a.control, &b.control);
    try expectCue(&sh.control, 20, 4, 120, 64);
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    try expectCue(&sv.control, 20, 6, 120, 64);
}

test "focus cue: Pagination" {
    var p = Pagination.init(7, 2);
    try expectCue(&p.control, 30, 1, 200, 24);
}

test "focus cue: Calendar with a selected day, and with none" {
    var cal = try Calendar.init(2026, 12);
    cal.setDay(10);
    try expectCue(&cal.control, 24, 8, 200, 120);
    cal.setDay(0);
    try expectCue(&cal.control, 24, 8, 200, 120);
}

test "focus cue: PropertyGrid with a selected row, and with none" {
    const rows = [_]PropertyRow{ .{ .name = "Alpha", .value = "1" }, .{ .name = "Beta", .value = "two" } };
    var pg = PropertyGrid.init(&rows);
    pg.selected = 1;
    try expectCue(&pg.control, 20, 4, 200, 64);
    pg.selected = null;
    try expectCue(&pg.control, 20, 4, 200, 64);
}

test "focus cue: Stepper" {
    var st = Stepper.init(4, 1);
    try expectCue(&st.control, 20, 1, 200, 24);
}

test "focus cue: ScrollViewer gutter (cell and pixel) and no-gutter viewport (pixel)" {
    var rows: [8]TextBlock = undefined;
    var kids: [8]*Control = undefined;
    for (&rows, &kids) |*r, *k| {
        r.* = TextBlock.init("row");
        k.* = &r.control;
    }
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    try expectCue(&sv.control, 10, 5, 120, 80);

    // Without a gutter the viewer owns no cell to cue: the cell look is unchanged, the pixel look rings the viewport.
    sv.show_scrollbar = false;
    var off = try cellDraw(&sv.control, 10, 5, false, true);
    defer off.deinit(testing.allocator);
    var lit = try cellDraw(&sv.control, 10, 5, true, true);
    defer lit.deinit(testing.allocator);
    try testing.expect(cellsEqual(&off, &lit));
    var poff = try pixelDraw(&sv.control, 120, 80, false, true);
    defer poff.deinit(testing.allocator);
    var plit = try pixelDraw(&sv.control, 120, 80, true, true);
    defer plit.deinit(testing.allocator);
    try testing.expect(!std.mem.eql(u32, poff.pixels, plit.pixels));
}

test "focus cue: ColorPicker (the selection ring marks the swatch focused or not; the cue is a second ring) (01M9V1JDR)" {
    var cp = ColorPicker.init(.green);
    try expectCue(&cp.control, 40, 2, 240, 32);
}

test "focus cue: closable Tag, plain and with an fg override (an unstyled tag already inks accent; the cue is a reverse and a ring) (01M9V1JDR)" {
    var t = Tag.initClosable("zig", .{ .verb = .invoke });
    try expectCue(&t.control, 12, 1, 120, 24);
    t.control.style.fg = .green;
    try expectCue(&t.control, 12, 1, 120, 24);
}
