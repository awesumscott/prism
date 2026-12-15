//! Style census (01M9V871A, design 2026-12-14 §1): `Control.style` is honoured by the dispatch wrappers, so a
//! control that reads the theme's `fg` / `bg` needs no code of its own. This test is the net for a control
//! that bypasses the theme: for each control, a style of `fg = red, bg = blue` must be visible in the cell
//! render (some cell inked red, some cell on blue) and in the native pixel paint (red ink, blue fill).
//! Every visual control in `controls.zig` is probed. Not probed: the layout-only panels (StackPanel, Grid, Canvas, DockPanel,
//! WrapPanel, UniformGrid, TileBox; StackPanel's bg is covered by the no-cascade test), Mount and Themed (draw nothing),
//! RemotePane and WindowLeaf (opaque / reconstructed content with no theme-coloured cells of their own).
//! `known_gaps` lists the controls that cannot show a channel, each with the reason; the test FAILS when a
//! listed control passes, so an entry cannot go stale. The no-cascade half: a styled container leaves the content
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
const List = @import("list.zig").List;
const TextInput = @import("text_input.zig").TextInput;
const TextArea = @import("text_area.zig").TextArea;
const RadioButton = @import("radio_button.zig").RadioButton;
const ComboBox = @import("combo_box.zig").ComboBox;
const Slider = @import("slider.zig").Slider;
const ScrollBar = @import("scroll_bar.zig").ScrollBar;
const ScrollViewer = @import("scroll_viewer.zig").ScrollViewer;
const TreeView = @import("tree_view.zig").TreeView;
const TreeNode = @import("tree_view.zig").TreeNode;
const TableView = @import("table_view.zig").TableView;
const Column = @import("table_view.zig").Column;
const NumericUpDown = @import("numeric_up_down.zig").NumericUpDown;
const Image = @import("image.zig").Image;
const Expander = @import("expander.zig").Expander;
const ToolBar = @import("tool_bar.zig").ToolBar;
const Rebar = @import("rebar.zig").Rebar;
const SplitView = @import("split_view.zig").SplitView;
const Accordion = @import("accordion.zig").Accordion;
const AccordionSection = @import("accordion.zig").Section;
const Avatar = @import("avatar.zig").Avatar;
const PropertyGrid = @import("property_grid.zig").PropertyGrid;
const PropertyRow = @import("property_grid.zig").PropertyRow;
const Calendar = @import("calendar.zig").Calendar;
const DatePicker = @import("date_picker.zig").DatePicker;
const TimePicker = @import("time_picker.zig").TimePicker;
const ColorPicker = @import("color_picker.zig").ColorPicker;
const Tooltip = @import("tooltip.zig").Tooltip;
const Popup = @import("popup.zig").Popup;
const ContextMenu = @import("context_menu.zig").ContextMenu;
const CompletionPopup = @import("completion_popup.zig").CompletionPopup;
const RichText = @import("rich_text.zig").RichText;
const Console = @import("console.zig").Console;
const Repl = @import("repl.zig").Repl;
const Border = @import("decorators/decorators.zig").Border;
const Signal = @import("../reactivity/reactivity.zig").Signal;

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

/// Containers whose `fg` has no mark of their own to ink: the content they were handed keeps its ink (no cascade).
/// A gap still has to show `bg` in both projections; the test fails when a listed control shows every channel.
const Gap = struct { name: []const u8, why: []const u8 };
const known_gaps = [_]Gap{
    .{ .name = "ToolBar", .why = "container: its buttons keep their own ink (no cascade); bg is the face" },
    .{ .name = "Rebar", .why = "container: its bands keep their own ink (no cascade); bg is the face" },
    .{ .name = "Popup", .why = "container: its content keeps its own ink (no cascade); bg is the face" },
};

var failures: usize = 0;
/// Which `known_gaps` entries `expectSeen` reached: an entry whose control the test never probes would stay listed forever unchecked.
var gap_probed: [known_gaps.len]bool = @splat(false);

fn expectSeen(name: []const u8, r: Seen) !void {
    const all = r.cell_fg and r.cell_bg and r.px_fg and r.px_bg;
    var gap = false;
    for (known_gaps, 0..) |g, i| {
        if (std.mem.eql(u8, g.name, name)) {
            gap = true;
            gap_probed[i] = true;
        }
    }
    if (gap) {
        if (!(r.cell_bg and r.px_bg)) {
            std.debug.print("style census: {s} (container) must still show bg: {any}\n", .{ name, r });
            failures += 1;
        }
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
    gap_probed = @splat(false);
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
    var btn = Button.init("ok", &.{});
    try expectSeen("Button", try census(&btn.control, 8, 1, 80, 28));
    var tabs_page = TextBlock.init("page");
    const tab_pages = [_]@import("tab_control.zig").Page{ .{ .title = "one", .content = &tabs_page.control }, .{ .title = "two", .content = &tabs_page.control } };
    var tabs = TabControl.init(&tab_pages);
    try expectSeen("TabControl", try census(&tabs.control, 20, 4, 200, 80));
    var pb = ProgressBar.init("p");
    pb.setValue(0.5);
    try expectSeen("ProgressBar", try census(&pb.control, 12, 1, 120, 24));
    var spin = Spinner.init();
    spin.label = "go";
    try expectSeen("Spinner", try census(&spin.control, 8, 1, 80, 24));
    var sep = Separator.init(.horizontal);
    try expectSeen("Separator", try census(&sep.control, 8, 1, 80, 8));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    var list = try List.init(aa, &.{ "one", "two" });
    try expectSeen("List", try census(&list.control, 10, 3, 100, 70));
    var ti = TextInput.init();
    ti.setText("abc");
    try expectSeen("TextInput", try census(&ti.control, 10, 1, 100, 24));
    var ta = TextArea.init();
    try ta.setText("abc");
    try expectSeen("TextArea", try census(&ta.control, 10, 3, 100, 70));
    var group = Signal(usize).init(0);
    var radio = RadioButton.init("opt", 0, &group);
    try expectSeen("RadioButton", try census(&radio.control, 10, 1, 100, 24));
    var combo = ComboBox.initNamed("c", &.{ "one", "two" });
    try expectSeen("ComboBox", try census(&combo.control, 12, 1, 120, 24));
    var slider = try Slider.initRange(0, 10, 1, 4);
    try expectSeen("Slider", try census(&slider.control, 12, 1, 120, 24));
    var sbar = ScrollBar.init(.vertical);
    try expectSeen("ScrollBar", try census(&sbar.control, 1, 6, 16, 120));
    var sv_child = TextBlock.init("scroll");
    var sv = ScrollViewer.init(aa, &sv_child.control);
    try expectSeen("ScrollViewer", try census(&sv.control, 12, 3, 120, 70));
    var roots = [_]TreeNode{ .{ .label = "root" }, .{ .label = "next" } }; // the cursor row inks the accent; row 2 is plain
    var tree = try TreeView.init(aa, &roots);
    try expectSeen("TreeView", try census(&tree.control, 12, 3, 120, 90));
    const cols = [_]Column{.{ .title = "a", .width = 6 }};
    const trow = [_][]const u8{"x"};
    var table = try TableView.init(aa, &cols, &.{ &trow, &trow }); // row 0 is the cursor row (accent); row 1 is plain
    try expectSeen("TableView", try census(&table.control, 12, 3, 120, 90));
    var nud = try NumericUpDown.initRange(0, 10, 1, 3);
    try expectSeen("NumericUpDown", try census(&nud.control, 8, 1, 100, 24));
    var img = Image.initSized("alt", 4, 2);
    try expectSeen("Image", try census(&img.control, 14, 4, 140, 70));
    var ex = Expander.init("title", &inner.control);
    try expectSeen("Expander", try census(&ex.control, 14, 3, 140, 70));
    var tb_btn = Button.init("go", &.{});
    var toolbar = ToolBar.init(&.{&tb_btn.control});
    try expectSeen("ToolBar", try census(&toolbar.control, 14, 1, 140, 28));
    var rebar = Rebar.init(&.{&tb_btn.control});
    try expectSeen("Rebar", try census(&rebar.control, 14, 1, 140, 28));
    var sp_a = TextBlock.init("a");
    var sp_b = TextBlock.init("b");
    var split = SplitView.init(&sp_a.control, &sp_b.control);
    try expectSeen("SplitView", try census(&split.control, 12, 3, 120, 70));
    var acc_secs = [_]AccordionSection{.{ .title = "sec", .content = &inner.control, .expanded = true }};
    var acc = try Accordion.init(&acc_secs, false);
    try expectSeen("Accordion", try census(&acc.control, 14, 4, 140, 80));
    var avatar = Avatar.init("AB");
    try expectSeen("Avatar", try census(&avatar.control, 6, 3, 60, 70));
    const prow = [_]PropertyRow{.{ .name = "k", .value = "v" }};
    var pgrid = PropertyGrid.init(&prow);
    try expectSeen("PropertyGrid", try census(&pgrid.control, 14, 2, 140, 50));
    var cal = try Calendar.init(2026, 12);
    try expectSeen("Calendar", try census(&cal.control, 24, 9, 240, 200));
    var dp = try DatePicker.init(2026, 12, 14);
    try expectSeen("DatePicker", try census(&dp.control, 24, 3, 240, 80));
    var tp = TimePicker.init(9, 30);
    try expectSeen("TimePicker", try census(&tp.control, 12, 3, 120, 80));
    var cpick = ColorPicker.init(.red);
    try expectSeen("ColorPicker", try census(&cpick.control, 24, 6, 240, 140));
    var tip = Tooltip.init("tip");
    try expectSeen("Tooltip", try census(&tip.control, 8, 3, 80, 70));
    var pop = Popup.init(&inner.control);
    try expectSeen("Popup", try census(&pop.control, 10, 3, 100, 70));
    var cmenu = ContextMenu.init(&.{ .{ .menu_item = .{ .label = "Item" } }, .{ .menu_item = .{ .label = "Next" } } });
    try expectSeen("ContextMenu", try census(&cmenu.control, 12, 4, 120, 90));
    var cpop = CompletionPopup.init(&.{ "alpha", "beta" });
    try expectSeen("CompletionPopup", try census(&cpop.control, 10, 4, 100, 90));
    var rich = RichText.init(&.{.{ .text = "rich" }});
    try expectSeen("RichText", try census(&rich.control, 8, 1, 80, 24));
    var con = Console.init();
    con.appendLine("out");
    try expectSeen("Console", try census(&con.control, 12, 3, 120, 70));
    var repl = Repl.init();
    repl.appendLine("out");
    try expectSeen("Repl", try census(&repl.control, 12, 3, 120, 70));
    var border = Border.init(&inner.control);
    try expectSeen("Border", try census(&border.control, 8, 3, 80, 70));
    for (known_gaps, gap_probed) |g, probed| {
        if (!probed) {
            std.debug.print("style census: known_gaps lists {s}, which the census never probed\n", .{g.name});
            failures += 1;
        }
    }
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

// The one rule (S4 follow-up): `style.fg` is the control's primary mark ink, `style.bg` its face / track.

test "style: ProgressBar fg is the bar fill and bg the track (cells and pixels)" {
    var pb = ProgressBar.init("p");
    pb.setValue(0.5);
    pb.control.style = probe;
    var s = try cellsOf(&pb.control, 10, 1);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.red, s.at(0, 0).fg); // filled
    try testing.expect(s.at(9, 0).fg != core.Color.red); // empty track keeps the border ink
    try testing.expectEqual(core.Color.blue, s.at(9, 0).bg);
    var ps = try pixelsOf(&pb.control, 100, 24);
    defer ps.deinit(testing.allocator);
    const red = ps.theme.resolveCell(.red, false);
    const blue = ps.theme.resolveCell(.blue, true);
    try testing.expectEqual(red, ps.get(20, 12)); // inside the fill
    try testing.expectEqual(blue, ps.get(85, 12)); // inside the track
}

test "style: Badge bg is the chip and fg its text; no separate fill field" {
    var b = Badge.init("3");
    b.control.style = probe;
    var s = try cellsOf(&b.control, 5, 1);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.red, s.at(1, 0).fg);
    try testing.expectEqual(core.Color.blue, s.at(1, 0).bg);
    var ps = try pixelsOf(&b.control, 48, 24);
    defer ps.deinit(testing.allocator);
    try testing.expectEqual(ps.theme.resolveCell(.blue, true), ps.get(30, 20)); // the pill
    try testing.expect(has(ps.pixels[0 .. 48 * 24], ps.theme.resolveCell(.red, false))); // the text
}

test "style: Slider, ScrollBar and Separator ink their mark; Stepper keeps its done/current cue above fg" {
    var slider = try Slider.initRange(0, 10, 1, 4);
    slider.control.style = probe;
    var ss = try cellsOf(&slider.control, 12, 1);
    defer ss.deinit(testing.allocator);
    try testing.expectEqual(core.Color.red, ss.at(2, 0).fg); // filled part
    var sep = Separator.init(.horizontal);
    sep.control.style = probe;
    var sp = try cellsOf(&sep.control, 4, 1);
    defer sp.deinit(testing.allocator);
    try testing.expectEqual(core.Color.red, sp.at(1, 0).fg);
    var st = Stepper.init(3, 0);
    st.control.style = probe;
    var sc = try cellsOf(&st.control, 20, 1);
    defer sc.deinit(testing.allocator);
    try testing.expectEqual(sc.theme.color(.accent), sc.at(0, 0).fg); // current: the cue wins
    try testing.expectEqual(core.Color.red, sc.at(4, 0).fg); // pending: fg
}

test "style: ToolBar bg is a flat face; SplitView fg is the divider" {
    var tb_btn = Button.init("go", &.{});
    var toolbar = ToolBar.init(&.{&tb_btn.control});
    toolbar.control.style = .{ .bg = .blue };
    var ps = try pixelsOf(&toolbar.control, 140, 28);
    defer ps.deinit(testing.allocator);
    try testing.expectEqual(ps.theme.resolveCell(.blue, true), ps.get(130, 14));
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var split = SplitView.init(&a.control, &b.control);
    split.control.style = .{ .fg = .red };
    var sc = try cellsOf(&split.control, 12, 3);
    defer sc.deinit(testing.allocator);
    var red_div = false;
    for (sc.cells) |cl| {
        if (cl.fg == .red and cl.len > 0 and cl.glyph()[0] != ' ') red_div = true;
    }
    try testing.expect(red_div);
}
