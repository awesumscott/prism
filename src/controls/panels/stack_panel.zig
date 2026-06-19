//! `StackPanel` — stacks its children top-to-bottom, each at its desired height across the panel's
//! width (the canonical vertical stack). Orientation, spacing, and the other panels follow the same
//! MeasureOverride/ArrangeOverride shape.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Thickness = core.Thickness;
const Alignment = core.Alignment;
const Surface = core.Surface;

/// Stacking axis. `vertical` (default) stacks top-to-bottom across the panel's width; `horizontal`
/// stacks left-to-right down the panel's height — the cross axis gets the full extent, the main axis
/// sums (WPF's StackPanel.Orientation).
pub const Orientation = enum { vertical, horizontal };

/// Per-child layout attributes, stored in a parallel slice beside `children`. Callers may omit
/// the slice entirely (or leave it shorter than `children`) — missing entries use zero-margin +
/// Stretch defaults. Living on the panel (not the `Control` base) keeps the base lean; the parent
/// is the natural owner of how it spaces and aligns its children.
pub const ChildAttrs = struct {
    /// Per-side margin in abstract layout units (scaled by `LayoutContext.unit_w`/`unit_h`).
    margin: Thickness = Thickness.zero,
    /// Cross-axis alignment: how the child sits in the panel's cross dimension.
    /// `.stretch` (default) grows the child to the full cross extent — the pre-existing behaviour.
    cross_align: Alignment = .stretch,
};

pub const StackPanel = struct {
    control: Control,
    children: []const *Control,
    orientation: Orientation = .vertical,
    /// Gap between successive children along the stacking axis, in abstract layout units.
    /// Scaled by `unit_h` (vertical) or `unit_w` (horizontal) during Measure/Arrange.
    spacing: u16 = 0,
    /// Per-child layout attributes, parallel to `children`. Entries past `.len` use defaults.
    child_attrs: []const ChildAttrs = &.{},

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) StackPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn attrsAt(self: *const StackPanel, i: usize) ChildAttrs {
        return if (i < self.child_attrs.len) self.child_attrs[i] else .{};
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *StackPanel = @fieldParentPtr("control", c);
        const gap = switch (self.orientation) {
            .vertical => self.spacing *| ctx.unit_h,
            .horizontal => self.spacing *| ctx.unit_w,
        };
        var main: u16 = 0;
        var cross: u16 = 0;
        for (self.children, 0..) |child, i| {
            const attrs = self.attrsAt(i);
            const margin_main = switch (self.orientation) {
                .vertical => attrs.margin.vert() *| ctx.unit_h,
                .horizontal => attrs.margin.horiz() *| ctx.unit_w,
            };
            const margin_cross = switch (self.orientation) {
                .vertical => attrs.margin.horiz() *| ctx.unit_w,
                .horizontal => attrs.margin.vert() *| ctx.unit_h,
            };
            // Budget already spent on the main axis before this child.
            const pre_gap: u16 = if (i > 0) gap else 0;
            const main_spent = main +| pre_gap +| margin_main;
            const child_avail = switch (self.orientation) {
                .vertical => Size{
                    .w = if (avail.w > margin_cross) avail.w - margin_cross else 0,
                    .h = if (avail.h > main_spent) avail.h - main_spent else 0,
                },
                .horizontal => Size{
                    .w = if (avail.w > main_spent) avail.w - main_spent else 0,
                    .h = if (avail.h > margin_cross) avail.h - margin_cross else 0,
                },
            };
            const d = child.measure(child_avail, ctx);
            switch (self.orientation) {
                .vertical => {
                    cross = @max(cross, d.w +| margin_cross);
                    if (i > 0) main +|= gap;
                    main +|= d.h +| margin_main;
                },
                .horizontal => {
                    cross = @max(cross, d.h +| margin_cross);
                    if (i > 0) main +|= gap;
                    main +|= d.w +| margin_main;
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
        // NOTE: LayoutContext is not threaded to Arrange in this protocol. For the cell context
        // (unit_w = unit_h = 1) the spacing value in abstract units equals the pixel count, which
        // is correct. A pixel-projection adoption that threads ctx to Arrange can scale here.
        switch (self.orientation) {
            .vertical => {
                var y = final.y;
                const bottom = final.y +| final.h;
                for (self.children, 0..) |child, i| {
                    if (y >= bottom) break;
                    const attrs = self.attrsAt(i);
                    if (i > 0) y +|= self.spacing;
                    if (y >= bottom) break;
                    y +|= attrs.margin.top;
                    if (y >= bottom) {
                        child.arrange(.{ .x = final.x, .y = y, .w = 0, .h = 0 });
                        continue;
                    }
                    const remaining_h = bottom - y;
                    const ch = @min(child.desired.h, if (remaining_h > attrs.margin.bottom) remaining_h - attrs.margin.bottom else 0);
                    const left_px = attrs.margin.left;
                    const right_px = attrs.margin.right;
                    const cross_origin = final.x +| left_px;
                    const cross_avail: u16 = if (final.w > left_px +| right_px) final.w - left_px -| right_px else 0;
                    const child_x, const child_w = alignCross(attrs.cross_align, cross_origin, cross_avail, child.desired.w);
                    child.arrange(.{ .x = child_x, .y = y, .w = child_w, .h = ch });
                    y +|= ch +| attrs.margin.bottom;
                }
            },
            .horizontal => {
                var x = final.x;
                const right = final.x +| final.w;
                for (self.children, 0..) |child, i| {
                    if (x >= right) break;
                    const attrs = self.attrsAt(i);
                    if (i > 0) x +|= self.spacing;
                    if (x >= right) break;
                    x +|= attrs.margin.left;
                    if (x >= right) {
                        child.arrange(.{ .x = x, .y = final.y, .w = 0, .h = 0 });
                        continue;
                    }
                    const remaining_w = right - x;
                    const cw = @min(child.desired.w, if (remaining_w > attrs.margin.right) remaining_w - attrs.margin.right else 0);
                    const top_px = attrs.margin.top;
                    const bot_px = attrs.margin.bottom;
                    const cross_origin = final.y +| top_px;
                    const cross_avail: u16 = if (final.h > top_px +| bot_px) final.h - top_px -| bot_px else 0;
                    const child_y, const child_h = alignCross(attrs.cross_align, cross_origin, cross_avail, child.desired.h);
                    child.arrange(.{ .x = x, .y = child_y, .w = cw, .h = child_h });
                    x +|= cw +| attrs.margin.right;
                }
            },
        }
    }

    /// Compute child cross-axis offset + size given alignment, the available cross extent, and the
    /// child's desired cross size. Returns `{offset, size}`.
    fn alignCross(a: Alignment, cross_origin: u16, cross_avail: u16, desired_cross: u16) struct { u16, u16 } {
        return switch (a) {
            .stretch => .{ cross_origin, cross_avail },
            .start => .{ cross_origin, @min(desired_cross, cross_avail) },
            .end => blk: {
                const sz = @min(desired_cross, cross_avail);
                const offset = cross_origin +| (if (cross_avail > sz) cross_avail - sz else 0);
                break :blk .{ offset, sz };
            },
            .center => blk: {
                const sz = @min(desired_cross, cross_avail);
                const slack = if (cross_avail > sz) cross_avail - sz else 0;
                break :blk .{ cross_origin +| (slack / 2), sz };
            },
        };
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

// ── spacing tests ────────────────────────────────────────────────────────────────────────────────

test "StackPanel(vertical): spacing N inserts N-unit gaps between children in arranged rects" {
    var a = TextBlock.init("a"); // desired h=1
    var b = TextBlock.init("b"); // desired h=1
    var c = TextBlock.init("c"); // desired h=1
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    panel.spacing = 2; // 2-unit gap between children
    const d = panel.control.measure(.{ .w = 20, .h = 30 }, core.layout.cell);
    // total h = 1 + 2 + 1 + 2 + 1 = 7
    try testing.expectEqual(@as(u16, 7), d.h);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 30 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y); // first child starts at y=0
    try testing.expectEqual(@as(u16, 3), b.control.rect.y); // h=1 + gap=2
    try testing.expectEqual(@as(u16, 6), c.control.rect.y); // h=1 + gap=2 + h=1 + gap=2
}

test "StackPanel(horizontal): spacing N inserts N-unit gaps between children" {
    var a = TextBlock.init("a"); // desired w=1
    var b = TextBlock.init("b"); // desired w=1
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    panel.orientation = .horizontal;
    panel.spacing = 3;
    const d = panel.control.measure(.{ .w = 30, .h = 5 }, core.layout.cell);
    // total w = 1 + 3 + 1 = 5
    try testing.expectEqual(@as(u16, 5), d.w);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 4), b.control.rect.x); // 1 + gap=3
}

// ── margin tests ─────────────────────────────────────────────────────────────────────────────────

test "StackPanel: per-child margin insets child on all four sides (vertical)" {
    var a = TextBlock.init("x"); // desired w=1, h=1
    const attrs = [_]ChildAttrs{.{
        .margin = .{ .left = 2, .top = 1, .right = 3, .bottom = 1 },
    }};
    var panel = StackPanel.init(&.{&a.control});
    panel.child_attrs = &attrs;
    const d = panel.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    // w = 1 (child) + 2 (left) + 3 (right) = 6; h = 1 (child) + 1 (top) + 1 (bottom) = 3
    try testing.expectEqual(@as(u16, 6), d.w);
    try testing.expectEqual(@as(u16, 3), d.h);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 20 });
    try testing.expectEqual(@as(u16, 2), a.control.rect.x); // inset by left=2
    try testing.expectEqual(@as(u16, 1), a.control.rect.y); // inset by top=1
}

test "StackPanel: spacing and margin combine correctly" {
    var a = TextBlock.init("a"); // h=1
    var b = TextBlock.init("b"); // h=1
    // a: bottom margin=1; b: top margin=2; panel spacing=1 between children
    const attrs = [_]ChildAttrs{
        .{ .margin = .{ .bottom = 1 } },
        .{ .margin = .{ .top = 2 } },
    };
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    panel.child_attrs = &attrs;
    panel.spacing = 1;
    _ = panel.control.measure(.{ .w = 20, .h = 30 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 30 });
    // a: y=0, h=1 → after: y moves by h=1 + margin_bottom=1 = 2; then gap=1; then b top_margin=2
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 5), b.control.rect.y); // 0 + 1 (h) + 1 (bot margin) + 1 (gap) + 2 (top margin)
}

// ── cross-axis alignment tests ────────────────────────────────────────────────────────────────────

test "StackPanel(horizontal): Stretch fills cross extent (default)" {
    var a = TextBlock.init("hi"); // desired h=1
    var panel = StackPanel.init(&.{&a.control});
    panel.orientation = .horizontal;
    _ = panel.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 5), a.control.rect.h); // stretched to full cross h=5
    try testing.expectEqual(@as(u16, 0), a.control.rect.y); // at the top
}

test "StackPanel(horizontal): Start pins child to near cross edge at its desired size" {
    var a = TextBlock.init("hi"); // desired h=1
    const attrs = [_]ChildAttrs{.{ .cross_align = .start }};
    var panel = StackPanel.init(&.{&a.control});
    panel.orientation = .horizontal;
    panel.child_attrs = &attrs;
    _ = panel.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.h); // sized to desired h=1
    try testing.expectEqual(@as(u16, 0), a.control.rect.y); // pinned to y=0
}

test "StackPanel(horizontal): End pins child to far cross edge at its desired size" {
    var a = TextBlock.init("hi"); // desired h=1
    const attrs = [_]ChildAttrs{.{ .cross_align = .end }};
    var panel = StackPanel.init(&.{&a.control});
    panel.orientation = .horizontal;
    panel.child_attrs = &attrs;
    _ = panel.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.h); // sized to desired h=1
    try testing.expectEqual(@as(u16, 4), a.control.rect.y); // bottom: 5 - 1 = 4
}

test "StackPanel(horizontal): Center places child in the middle of the cross extent" {
    var a = TextBlock.init("hi"); // desired h=1
    const attrs = [_]ChildAttrs{.{ .cross_align = .center }};
    var panel = StackPanel.init(&.{&a.control});
    panel.orientation = .horizontal;
    panel.child_attrs = &attrs;
    _ = panel.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.h); // sized to desired h=1
    try testing.expectEqual(@as(u16, 2), a.control.rect.y); // centered: (5-1)/2 = 2
}

test "StackPanel(vertical): Center alignment applies on the width (cross) axis" {
    var a = TextBlock.init("hi"); // desired w=2, h=1
    const attrs = [_]ChildAttrs{.{ .cross_align = .center }};
    var panel = StackPanel.init(&.{&a.control});
    panel.child_attrs = &attrs;
    _ = panel.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    try testing.expectEqual(@as(u16, 2), a.control.rect.w); // sized to desired w=2
    try testing.expectEqual(@as(u16, 4), a.control.rect.x); // centered in 10: (10-2)/2 = 4
}
