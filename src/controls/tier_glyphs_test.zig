//! Tier-glyph contract (22b): every tier-aware control draws only glyphs its tier can show. On `.cp437`
//! every non-blank cell encodes to a real CP437 byte (not '?'); on `.ascii7` ProgressBar/RadioButton
//! (and every other control here) draw only 7-bit ASCII.

const std = @import("std");
const testing = std.testing;
const core = @import("../core/core.zig");
const cp437 = @import("../text/cp437.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Surface = core.Surface;
const Control = core.Control;
const glyphs = core.glyphs;

const NumericUpDown = @import("numeric_up_down.zig").NumericUpDown;
const TimePicker = @import("time_picker.zig").TimePicker;
const Spinner = @import("spinner.zig").Spinner;
const Accordion = @import("accordion.zig").Accordion;
const Section = @import("accordion.zig").Section;
const Expander = @import("expander.zig").Expander;
const Tag = @import("tag.zig").Tag;
const ProgressBar = @import("progress_bar.zig").ProgressBar;
const RadioButton = @import("radio_button.zig").RadioButton;
const Pagination = @import("pagination.zig").Pagination;
const Breadcrumb = @import("breadcrumb.zig").Breadcrumb;
const TextBlock = @import("text_block.zig").TextBlock;
const TreeView = @import("tree_view.zig").TreeView;
const TreeNode = @import("tree_view.zig").TreeNode;
const TableView = @import("table_view.zig").TableView;
const Column = @import("table_view.zig").Column;
const ComboBox = @import("combo_box.zig").ComboBox;
const ScrollBar = @import("scroll_bar.zig").ScrollBar;
const ScrollViewer = @import("scroll_viewer.zig").ScrollViewer;
const Image = @import("image.zig").Image;
const cm_mod = @import("context_menu.zig");
const ContextMenu = cm_mod.ContextMenu;
const OverlayLayer = @import("../render/overlay.zig").OverlayLayer;

const W = 24;

/// Render `c` into a fresh W x 3 surface and require every non-blank cell to be representable on the
/// current tier.
fn check(c: *Control) !void {
    _ = c.measure(.{ .w = W, .h = 3 }, core.layout.cell);
    c.arrange(.{ .x = 0, .y = 0, .w = W, .h = 3 });
    var s = try Surface.init(testing.allocator, W, 3);
    defer s.deinit(testing.allocator);
    c.render(&s);
    try expectTierClean(&s);
}

fn checkAll() !void {
    var nud = try NumericUpDown.initRange(0, 10, 1, 3);
    try check(&nud.control);
    var tp = TimePicker.init(9, 30);
    try check(&tp.control);
    var sp = Spinner.init();
    for (0..11) |_| {
        try check(&sp.control);
        sp.tick();
    }
    var body = TextBlock.init("body");
    var secs = [_]Section{ .{ .title = "A", .content = &body.control }, .{ .title = "B", .content = &body.control, .expanded = true } };
    var acc = try Accordion.init(&secs, false);
    try check(&acc.control);
    var body2 = TextBlock.init("body");
    var exp = Expander.init("Hi", &body2.control);
    try check(&exp.control);
    exp.toggle();
    try check(&exp.control);
    var tag = Tag.initClosable("zig", .{ .verb = .invoke });
    try check(&tag.control);
    var pb = ProgressBar.init("x");
    pb.setValue(0.5);
    try check(&pb.control);
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("X", 0, &group);
    var rb = RadioButton.init("Y", 1, &group);
    try check(&ra.control);
    try check(&rb.control);
    var pg = Pagination.init(30, 14);
    try check(&pg.control);
    var bc = Breadcrumb.init(&.{ .{ .label = "Home" }, .{ .label = "Docs" } });
    try check(&bc.control);

    // 18d: the tier-dependent glyphs the controls used to open-code (tree arrows, sort arrows, drop-down
    // marker, scroll arrows/thumbs, image placeholder, submenu marker) all route through `glyphs.set`.
    var kids = [_]TreeNode{.{ .label = "k" }};
    var roots = [_]TreeNode{ .{ .label = "open", .children = &kids, .expanded = true }, .{ .label = "shut", .children = &kids } };
    var tv = try TreeView.init(testing.allocator, &roots);
    defer tv.deinit();
    try check(&tv.control);
    const cols = [_]Column{.{ .title = "Name", .width = 8 }};
    const rows = [_][]const []const u8{ &.{"b"}, &.{"a"} };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &cols, &rows);
    tbl.clickHeader(0);
    try check(&tbl.control);
    tbl.clickHeader(0);
    try check(&tbl.control);
    var cb = ComboBox.initNamed("c", &.{ "one", "two" });
    try check(&cb.control);
    var vbar = ScrollBar.init(.vertical);
    vbar.thumb_ratio = 0.5;
    try check(&vbar.control);
    var hbar = ScrollBar.init(.horizontal);
    hbar.thumb_ratio = 0.5;
    try check(&hbar.control);
    var img = Image.initSized("pic", 10, 3);
    try check(&img.control);

    var items = [_]cm_mod.Item{
        .{ .menu_item = .{ .label = "Sub", .children = &.{.{ .label = "x" }} } },
        .{ .menu_item = .{ .label = "Leaf" } },
    };
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const rr = ContextMenu.rectFor(&items, 0, 0, .{ .w = W, .h = 6 });
    _ = try layer.push(&cm.control, rr, null);
    var s = try Surface.init(testing.allocator, W, 6);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);
    try expectTierClean(&s);
}

fn expectTierClean(s: *const Surface) !void {
    for (s.cells) |cell| {
        const g = cell.glyph();
        if (g.len == 0 or std.mem.eql(u8, g, " ")) continue;
        switch (glyphs.current()) {
            .cp437 => try testing.expect(cp437.encodeCluster(g) != '?' or std.mem.eql(u8, g, "?")),
            .ascii7 => for (g) |b| try testing.expect(b < 0x80),
            .unicode => {},
        }
    }
}

test "tier glyphs: .cp437 — every non-blank cell of every tier-aware control encodes != '?'" {
    const r = glyphs.force(.cp437);
    defer r.restore();
    try checkAll();
}

test "tier glyphs: .ascii7 — every cell of every tier-aware control is ASCII" {
    const r = glyphs.force(.ascii7);
    defer r.restore();
    try checkAll();
}

test "tier glyphs: ProgressBar draws #/- on ascii7 and RadioButton draws (*) on ascii7" {
    const r = glyphs.force(.ascii7);
    defer r.restore();
    var pb = ProgressBar.init("x");
    pb.setValue(0.5);
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("#", s.at(0, 0).glyph());
    try testing.expectEqualStrings("-", s.at(9, 0).glyph());

    var group = Signal(usize).init(0);
    var ra = RadioButton.init("X", 0, &group);
    _ = ra.control.measure(.{ .w = 8, .h = 1 }, core.layout.cell);
    ra.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    var s2 = try Surface.init(testing.allocator, 8, 1);
    defer s2.deinit(testing.allocator);
    ra.control.render(&s2);
    try testing.expectEqualStrings("*", s2.at(1, 0).glyph());
}

test "tier glyphs: NumericUpDown measures the strings it draws, not a fixed stand-in (a byte-counting width)" {
    // In the cell context every spin glyph is one column, so a measure of the ascii "^v" cannot be told from one of
    // the tier's own ▲▼. This context counts bytes: ▲ and ▼ are 3 bytes each, "^" and "v" are 1.
    const bytes = struct {
        fn width(_: ?*const anyopaque, str: []const u8) u16 {
            return @intCast(str.len);
        }
    };
    const ctx = core.LayoutContext{ .textWidthFn = bytes.width };
    for ([_]struct { tier: glyphs.Tier, w: u16 }{
        .{ .tier = .cp437, .w = 2 + 1 + 3 + 3 }, // widest value "10" + " " + ▲▼
        .{ .tier = .unicode, .w = 2 + 1 + 3 + 3 },
        .{ .tier = .ascii7, .w = 2 + 1 + 1 + 1 },
    }) |cs| {
        const r = glyphs.force(cs.tier);
        defer r.restore();
        var nud = try NumericUpDown.initRange(0, 10, 1, 3);
        const d = nud.control.measure(.{ .w = 40, .h = 1 }, ctx);
        try testing.expectEqual(cs.w, d.w);
    }
}
