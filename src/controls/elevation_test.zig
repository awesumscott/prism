//! `Style.elevation` is honoured by every frame drawer that carried an `elevation` field or drew a fixed bevel
//! (design 2026-12-14 §1, S2): the same control painted with and without the override differs exactly where
//! its frame is. Native theme: `bevel_light` cyan, lit edge = cyan, shadow = `shade(cyan)`, `border` magenta.

const std = @import("std");
const testing = std.testing;
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelSurface = pixel_surface.PixelSurface;
const PixelPainter = pixel_surface.PixelPainter;
const Control = core.Control;

const TextBlock = @import("text_block.zig").TextBlock;
const Card = @import("card.zig").Card;
const Tag = @import("tag.zig").Tag;
const Button = @import("button.zig").Button;
const Checkbox = @import("checkbox.zig").Checkbox;
const RadioButton = @import("radio_button.zig").RadioButton;
const GroupBox = @import("group_box.zig").GroupBox;
const Border = @import("decorators/decorators.zig").Border;
const TextInput = @import("text_input.zig").TextInput;
const TextArea = @import("text_area.zig").TextArea;
const ComboBox = @import("combo_box.zig").ComboBox;
const NumericUpDown = @import("numeric_up_down.zig").NumericUpDown;
const Console = @import("console.zig").Console;
const List = @import("list.zig").List;
const TableView = @import("table_view.zig").TableView;
const Column = @import("table_view.zig").Column;
const TreeView = @import("tree_view.zig").TreeView;
const TreeNode = @import("tree_view.zig").TreeNode;
const StatusBar = @import("status_bar.zig").StatusBar;
const CompletionPopup = @import("completion_popup.zig").CompletionPopup;
const DatePicker = @import("date_picker.zig").DatePicker;
const TimePicker = @import("time_picker.zig").TimePicker;
const Tooltip = @import("tooltip.zig").Tooltip;
const Popup = @import("popup.zig").Popup;
const ContextMenu = @import("context_menu.zig").ContextMenu;
const Signal = @import("../reactivity/reactivity.zig").Signal;

const theme = blk: {
    var t = pxt.native_theme;
    t.border = .magenta;
    break :blk t;
};
const W: u16 = 120;
const H: u16 = 40;

fn paintOf(c: *Control) !PixelSurface {
    var ps = try PixelSurface.init(testing.allocator, W, H);
    const m = theme.pixel.?;
    _ = c.measure(.{ .w = W, .h = H }, pixel_surface.layoutContextNative(ps.metrics, &m));
    c.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = W, .h = H });
    c.paint(&painter, c.rect, &theme);
    return ps;
}

fn count(ps: *const PixelSurface, v: u32) usize {
    var n: usize = 0;
    for (ps.pixels[0 .. @as(usize, W) * H]) |p| {
        if (p == v) n += 1;
    }
    return n;
}

const lit = pxt.rgbaOf(.cyan, false);
fn shadow() u32 {
    return pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
}
const edge = pxt.rgbaOf(.magenta, false);

test "style.elevation: Card frame" {
    var tb = TextBlock.init("x");
    var card = Card.init("", &tb.control);
    var raised = try paintOf(&card.control);
    defer raised.deinit(testing.allocator);
    try testing.expectEqual(lit, raised.get(0, 0)); // default raised
    card.control.style.elevation = .recessed;
    var rec = try paintOf(&card.control);
    defer rec.deinit(testing.allocator);
    try testing.expectEqual(shadow(), rec.get(0, 0));
    card.control.style.elevation = .flat;
    var flat = try paintOf(&card.control);
    defer flat.deinit(testing.allocator);
    try testing.expectEqual(edge, flat.get(0, 0));
    try testing.expectEqual(edge, flat.get(W - 1, H - 1));
}

test "style.elevation: Border frame" {
    var tb = TextBlock.init("x");
    var bd = Border.init(&tb.control);
    bd.control.style.elevation = .recessed;
    var rec = try paintOf(&bd.control);
    defer rec.deinit(testing.allocator);
    try testing.expectEqual(shadow(), rec.get(0, 0)); // recessed swaps the pair
    try testing.expectEqual(lit, rec.get(W - 1, H - 1));
    bd.control.style.elevation = .raised;
    var raised = try paintOf(&bd.control);
    defer raised.deinit(testing.allocator);
    try testing.expectEqual(lit, raised.get(0, 0));
}

test "style.elevation: Tag chip" {
    var tag = Tag.init("t");
    var raised = try paintOf(&tag.control);
    defer raised.deinit(testing.allocator);
    try testing.expectEqual(lit, raised.get(0, 0)); // default raised
    tag.control.style.elevation = .recessed;
    var rec = try paintOf(&tag.control);
    defer rec.deinit(testing.allocator);
    try testing.expectEqual(shadow(), rec.get(0, 0));
}

test "style.elevation: Button, and a pressed Button stays recessed whatever the override" {
    var b = Button.init("ok", &.{});
    var raised = try paintOf(&b.control);
    defer raised.deinit(testing.allocator);
    try testing.expectEqual(lit, raised.get(0, 0));
    b.control.style.elevation = .flat;
    var flat = try paintOf(&b.control);
    defer flat.deinit(testing.allocator);
    try testing.expectEqual(edge, flat.get(0, 0));
    b.control.style.elevation = .raised;
    b.control.sem_state.checked = true; // armed / pressed
    var pressed = try paintOf(&b.control);
    defer pressed.deinit(testing.allocator);
    try testing.expectEqual(shadow(), pressed.get(0, 0));
}

test "style.elevation: Checkbox box (pixel) and bracket bevel (cell)" {
    var cb = Checkbox.init("c", false);
    var rec = try paintOf(&cb.control); // the box defaults to recessed: no border-token pixels
    defer rec.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), count(&rec, edge));
    cb.control.style.elevation = .flat;
    var flat = try paintOf(&cb.control);
    defer flat.deinit(testing.allocator);
    try testing.expect(count(&flat, edge) > 0);

    // cell: `.flat` (default) draws no bevel; an elevation brackets the box in `bevelCell`
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var cb2 = Checkbox.init("c", false);
    const light = core.default_theme.bevelCell();
    _ = cb2.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb2.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try core.Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb2.control.render(&s);
    try testing.expect(s.at(0, 0).fg != light);
    cb2.control.style.elevation = .raised;
    cb2.control.render(&s);
    try testing.expectEqual(light, s.at(0, 0).fg);
}

test "style.elevation: RadioButton ring" {
    var group = Signal(usize).init(9);
    var radio = RadioButton.init("r", 0, &group);
    var rec = try paintOf(&radio.control);
    defer rec.deinit(testing.allocator);
    try testing.expect(count(&rec, shadow()) > 0); // default: the sunken ring
    try testing.expectEqual(@as(usize, 0), count(&rec, edge));
    radio.control.style.elevation = .flat;
    var flat = try paintOf(&radio.control);
    defer flat.deinit(testing.allocator);
    try testing.expect(count(&flat, edge) > 0);
    try testing.expectEqual(@as(usize, 0), count(&flat, shadow()));
}

test "style.elevation: GroupBox groove (flat) vs bevel" {
    var tb = TextBlock.init("x");
    var gb = GroupBox.init("", &tb.control);
    var flat = try paintOf(&gb.control);
    defer flat.deinit(testing.allocator);
    const notch: u32 = flat.metrics.line_height / 2;
    // etched groove: the outer top-left wall is the shadow, the inner line the lit edge
    try testing.expectEqual(shadow(), flat.get(0, notch));
    gb.control.style.elevation = .raised;
    var raised = try paintOf(&gb.control);
    defer raised.deinit(testing.allocator);
    try testing.expectEqual(lit, raised.get(0, notch));
    gb.control.style.elevation = .recessed;
    var rec = try paintOf(&gb.control);
    defer rec.deinit(testing.allocator);
    try testing.expectEqual(shadow(), rec.get(0, notch));
}

/// A sunken field's frame: shadow top-left and lit bottom-right by default (`.recessed`); `.raised` flips it,
/// `.flat` draws the plain border on both. `right` is the field's right edge, `bottom` its last row.
fn expectFieldElevation(c: *Control, right: u32, bottom: u32) !void {
    var def = try paintOf(c);
    defer def.deinit(testing.allocator);
    try testing.expectEqual(shadow(), def.get(0, 0));
    try testing.expectEqual(lit, def.get(right, bottom));
    c.style.elevation = .raised;
    var raised = try paintOf(c);
    defer raised.deinit(testing.allocator);
    try testing.expectEqual(lit, raised.get(0, 0));
    try testing.expectEqual(shadow(), raised.get(right, bottom));
    c.style.elevation = .flat;
    var flat = try paintOf(c);
    defer flat.deinit(testing.allocator);
    try testing.expectEqual(edge, flat.get(0, 0));
    try testing.expectEqual(edge, flat.get(right, bottom));
}

test "style.elevation: TextInput, TextArea and Console sunken field" {
    var ti = TextInput.init();
    var ta = TextArea.init();
    var con = Console.init();
    inline for (.{ &ti.control, &ta.control, &con.control }) |c| {
        // the painted rect is the whole W x H; its last pixel is the far corner of the frame
        try expectFieldElevation(c, W - 1, H - 1);
    }
}

test "style.elevation: ComboBox and NumericUpDown value field" {
    var cb = ComboBox.initNamed("c", &.{ "one", "two" });
    var nud = try NumericUpDown.initRange(0, 10, 1, 3);
    // the value field is the left part: its right edge is the split column, so check the bottom-left corner pair
    inline for (.{ &cb.control, &nud.control }) |c| {
        var def = try paintOf(c);
        defer def.deinit(testing.allocator);
        try testing.expectEqual(shadow(), def.get(0, 0));
        try testing.expectEqual(lit, def.get(0, H - 1)); // bottom edge: lit
        c.style.elevation = .raised;
        var raised = try paintOf(c);
        defer raised.deinit(testing.allocator);
        try testing.expectEqual(lit, raised.get(0, 0));
        try testing.expectEqual(shadow(), raised.get(0, H - 1));
        c.style.elevation = .flat;
        var flat = try paintOf(c);
        defer flat.deinit(testing.allocator);
        try testing.expectEqual(edge, flat.get(0, 0));
        try testing.expectEqual(edge, flat.get(0, H - 1));
    }
}

test "style.elevation: List, TableView, TreeView, StatusBar and CompletionPopup sunken field (S4)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    var list = try List.init(aa, &.{ "one", "two" });
    const cols = [_]Column{.{ .title = "a", .width = 6 }};
    const trow = [_][]const u8{"x"};
    var table = try TableView.init(aa, &cols, &.{&trow});
    var roots = [_]TreeNode{.{ .label = "root" }};
    var tree = try TreeView.init(aa, &roots);
    var sb = StatusBar.init(&.{"ready"});
    var cpop = CompletionPopup.init(&.{ "alpha", "beta" });
    inline for (.{ &list.control, &table.control, &tree.control, &sb.control, &cpop.control }) |c| {
        try expectFieldElevation(c, W - 1, H - 1);
    }
}

test "style.elevation: DatePicker and TimePicker value field (S4)" {
    var dp = try DatePicker.init(2026, 12, 14);
    var tp = TimePicker.init(9, 30);
    inline for (.{ &dp.control, &tp.control }) |c| {
        var def = try paintOf(c);
        defer def.deinit(testing.allocator);
        try testing.expectEqual(shadow(), def.get(0, 0));
        c.style.elevation = .raised;
        var raised = try paintOf(c);
        defer raised.deinit(testing.allocator);
        try testing.expectEqual(lit, raised.get(0, 0));
        c.style.elevation = .flat;
        var flat = try paintOf(c);
        defer flat.deinit(testing.allocator);
        try testing.expectEqual(edge, flat.get(0, 0));
    }
}

test "style.elevation: Tooltip, Popup and ContextMenu raised panel (S4)" {
    var inner = TextBlock.init("x");
    var tip = Tooltip.init("tip");
    var pop = Popup.init(&inner.control);
    var cmenu = ContextMenu.init(&.{.{ .menu_item = .{ .label = "Item" } }});
    inline for (.{ &tip.control, &pop.control, &cmenu.control }) |c| {
        var def = try paintOf(c);
        defer def.deinit(testing.allocator);
        try testing.expectEqual(lit, def.get(0, 0)); // default raised
        try testing.expectEqual(shadow(), def.get(W - 1, H - 1));
        c.style.elevation = .recessed;
        var rec = try paintOf(c);
        defer rec.deinit(testing.allocator);
        try testing.expectEqual(shadow(), rec.get(0, 0));
        try testing.expectEqual(lit, rec.get(W - 1, H - 1));
        c.style.elevation = .flat;
        var flat = try paintOf(c);
        defer flat.deinit(testing.allocator);
        try testing.expectEqual(edge, flat.get(0, 0));
        try testing.expectEqual(edge, flat.get(W - 1, H - 1));
    }
}
