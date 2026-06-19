//! `StackPanel` — stacks its children top-to-bottom, each at its desired height across the panel's
//! width (the canonical vertical stack). Orientation, spacing, and the other panels follow the same
//! MeasureOverride/ArrangeOverride shape.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

/// Stacking axis. `vertical` (default) stacks top-to-bottom across the panel's width; `horizontal`
/// stacks left-to-right down the panel's height — the cross axis gets the full extent, the main axis
/// sums (WPF's StackPanel.Orientation).
pub const Orientation = enum { vertical, horizontal };

pub const StackPanel = struct {
    control: Control,
    children: []const *Control,
    orientation: Orientation = .vertical,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) StackPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var main: u16 = 0; // along the stacking axis (sum); cross = max
        var cross: u16 = 0;
        for (self.children) |child| {
            const remaining = switch (self.orientation) {
                .vertical => Size{ .w = avail.w, .h = if (avail.h > main) avail.h - main else 0 },
                .horizontal => Size{ .w = if (avail.w > main) avail.w - main else 0, .h = avail.h },
            };
            const d = child.measure(remaining, ctx);
            switch (self.orientation) {
                .vertical => {
                    cross = @max(cross, d.w);
                    main +|= d.h; // saturating: an overflowing child is clamped by Arrange, not here
                },
                .horizontal => {
                    cross = @max(cross, d.h);
                    main +|= d.w;
                },
            }
        }
        return switch (self.orientation) {
            .vertical => .{ .w = cross, .h = main },
            .horizontal => .{ .w = main, .h = cross },
        };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *StackPanel = @fieldParentPtr("control", c);
        switch (self.orientation) {
            .vertical => {
                var y = final.y;
                const bottom = final.y +| final.h;
                for (self.children) |child| {
                    if (y >= bottom) break; // out of room — remaining children get a zero-size slot
                    const ch = @min(child.desired.h, bottom - y);
                    child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
                    y +|= ch;
                }
            },
            .horizontal => {
                var x = final.x;
                const right = final.x +| final.w;
                for (self.children) |child| {
                    if (x >= right) break;
                    const cw = @min(child.desired.w, right - x);
                    child.arrange(.{ .x = x, .y = final.y, .w = cw, .h = final.h });
                    x +|= cw;
                }
            },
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

test "StackPanel(horizontal): measure sums widths + takes the max height; arrange flows left-to-right" {
    var a = TextBlock.init("ab"); // 2 wide
    var b = TextBlock.init("cdef"); // 4 wide
    var sp = StackPanel.init(&.{ &a.control, &b.control });
    sp.orientation = .horizontal;
    const d = sp.control.measure(.{ .w = 40, .h = 3 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), d.w); // 2 + 4 along the main (x) axis
    try testing.expectEqual(@as(u16, 1), d.h); // max child height on the cross axis
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x); // first child at the left
    try testing.expectEqual(@as(u16, 2), b.control.rect.x); // second after a's width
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
