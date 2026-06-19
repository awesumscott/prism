//! `StackPanel` — stacks its children top-to-bottom, each at its desired height across the panel's
//! width (the canonical vertical stack). Orientation, spacing, and the other panels follow the same
//! MeasureOverride/ArrangeOverride shape.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

pub const StackPanel = struct {
    control: Control,
    children: []const *Control,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) StackPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.children) |child| {
            const remaining = Size{ .w = avail.w, .h = if (avail.h > h) avail.h - h else 0 };
            const d = child.measure(remaining, ctx);
            w = @max(w, d.w);
            h +|= d.h; // saturating: a child wanting more than fits is clamped by Arrange, not here
        }
        return .{ .w = w, .h = h };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.children) |child| {
            if (y >= bottom) break; // out of vertical room — remaining children get a zero-height slot
            const ch = @min(child.desired.h, bottom - y);
            child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
            y +|= ch;
        }
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const StackPanel = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const StackPanel = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "StackPanel: layout-only — no native widget (it only positions its children)" {
    const sp = StackPanel.init(&.{});
    try testing.expect(sp.control.vtable.widget == null);
}

test "StackPanel: measure sums child heights + takes the max width" {
    var a = TextBlock.init("hello"); // 5 wide
    var b = TextBlock.init("worldwide"); // 9 wide
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    const d = panel.control.measure(.{ .w = 80, .h = 24 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 9), d.w);
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "StackPanel: arrange stacks children top-to-bottom at their origins" {
    var a = TextBlock.init("one");
    var b = TextBlock.init("two");
    var c = TextBlock.init("three");
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = panel.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    panel.control.arrange(.{ .x = 2, .y = 1, .w = 40, .h = 10 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.y);
    try testing.expectEqual(@as(u16, 2), b.control.rect.y);
    try testing.expectEqual(@as(u16, 3), c.control.rect.y);
    try testing.expectEqual(@as(u16, 2), a.control.rect.x); // panel x flows to children
}

test "render: a laid-out tree paints text into the surface at its arranged rects" {
    var a = TextBlock.init("hi");
    var b = TextBlock.init("yo");
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    _ = panel.control.measure(.{ .w = 10, .h = 4 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    var s = try Surface.init(testing.allocator, 10, 4);
    defer s.deinit(testing.allocator);
    panel.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "h"));
    try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "i"));
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "y"));
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "o"));
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), " ")); // past the text ⇒ blank
}

test "StackPanel: arrange clamps children that overflow the vertical room" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = panel.control.measure(.{ .w = 8, .h = 2 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 2 }); // only 2 rows for 3 lines
    try testing.expectEqual(@as(u16, 1), a.control.rect.h);
    try testing.expectEqual(@as(u16, 1), b.control.rect.h);
    try testing.expectEqual(@as(u16, 0), c.control.rect.h); // no room left
}
