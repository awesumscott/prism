//! `DockPanel` — docks children to edges (WPF DockPanel). Each child declares its edge via a
//! parallel `[]const Dock` slice; children are measured + arranged in order, consuming their edge's
//! space. The last child (when `last_child_fill` is true, the default) fills the remaining centre
//! rectangle. Widget is null — pure layout.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Thickness = core.Thickness;
const Surface = core.Surface;

/// The edge a child docks to. Panel-local (no geometry.zig churn needed).
pub const Dock = enum { left, top, right, bottom };

/// Per-child layout attributes for `DockPanel`.
pub const DockChildAttrs = struct {
    margin: Thickness = Thickness.zero,
};

pub const DockPanel = struct {
    control: Control,
    children: []const *Control,
    /// Which edge each child docks to, parallel to `children`. Entries past `.len` default to `.left`.
    docks: []const Dock = &.{},
    /// Per-child margin attributes, parallel to `children`. Missing entries use zero margin.
    child_attrs: []const DockChildAttrs = &.{},
    /// When true (default), the last child fills the remaining centre region regardless of its dock.
    last_child_fill: bool = true,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) DockPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn dockAt(self: *const DockPanel, i: usize) Dock {
        return if (i < self.docks.len) self.docks[i] else .left;
    }

    fn attrsAt(self: *const DockPanel, i: usize) DockChildAttrs {
        return if (i < self.child_attrs.len) self.child_attrs[i] else .{};
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *DockPanel = @fieldParentPtr("control", c);
        // Track remaining space as we consume it for each docked child.
        var rem = avail;
        var acc_w: u16 = 0; // accumulated horizontal cost from left+right docks
        var acc_h: u16 = 0; // accumulated vertical cost from top+bottom docks
        var cross_w: u16 = 0; // max cross-extent from top/bottom-docked children
        var cross_h: u16 = 0; // max cross-extent from left/right-docked children
        const n = self.children.len;
        for (self.children, 0..) |child, i| {
            const attrs = self.attrsAt(i);
            const mw = attrs.margin.horiz() *| ctx.unit_w;
            const mh = attrs.margin.vert() *| ctx.unit_h;
            const is_fill = self.last_child_fill and i == n - 1 and n > 0;
            const child_avail = Size{
                .w = if (rem.w > mw) rem.w - mw else 0,
                .h = if (rem.h > mh) rem.h - mh else 0,
            };
            const d = child.measure(child_avail, ctx);
            const outer_w = d.w +| mw;
            const outer_h = d.h +| mh;
            if (is_fill) {
                // Fill child desires whatever's left.
                cross_w = @max(cross_w, outer_w);
                cross_h = @max(cross_h, outer_h);
            } else {
                switch (self.dockAt(i)) {
                    .left, .right => {
                        acc_w +|= outer_w;
                        cross_h = @max(cross_h, outer_h);
                        rem.w = if (rem.w > outer_w) rem.w - outer_w else 0;
                    },
                    .top, .bottom => {
                        acc_h +|= outer_h;
                        cross_w = @max(cross_w, outer_w);
                        rem.h = if (rem.h > outer_h) rem.h - outer_h else 0;
                    },
                }
            }
        }
        return .{
            .w = acc_w +| cross_w,
            .h = acc_h +| cross_h,
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *DockPanel = @fieldParentPtr("control", c);
        // NOTE: LayoutContext not threaded to Arrange. Units = measure-units for cell context.
        var left: u16 = final.x;
        var top: u16 = final.y;
        var right: u16 = final.x +| final.w;
        var bottom: u16 = final.y +| final.h;

        const n = self.children.len;
        for (self.children, 0..) |child, i| {
            const attrs = self.attrsAt(i);
            const is_fill = self.last_child_fill and i == n - 1 and n > 0;
            if (is_fill) {
                const cw = if (right > left +| attrs.margin.left +| attrs.margin.right)
                    right - left - attrs.margin.left - attrs.margin.right
                else
                    0;
                const ch = if (bottom > top +| attrs.margin.top +| attrs.margin.bottom)
                    bottom - top - attrs.margin.top - attrs.margin.bottom
                else
                    0;
                child.arrange(.{
                    .x = left +| attrs.margin.left,
                    .y = top +| attrs.margin.top,
                    .w = cw,
                    .h = ch,
                });
                break;
            }
            switch (self.dockAt(i)) {
                .left => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > attrs.margin.horiz()) avail_w - attrs.margin.horiz() else 0;
                    const inner_h = if (avail_h > attrs.margin.vert()) avail_h - attrs.margin.vert() else 0;
                    const cw = @min(child.desired.w, inner_w);
                    child.arrange(.{
                        .x = left +| attrs.margin.left,
                        .y = top +| attrs.margin.top,
                        .w = cw,
                        .h = inner_h,
                    });
                    left +|= cw +| attrs.margin.horiz();
                },
                .right => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > attrs.margin.horiz()) avail_w - attrs.margin.horiz() else 0;
                    const inner_h = if (avail_h > attrs.margin.vert()) avail_h - attrs.margin.vert() else 0;
                    const cw = @min(child.desired.w, inner_w);
                    const cx = if (right > cw +| attrs.margin.right) right - cw - attrs.margin.right else left +| attrs.margin.left;
                    child.arrange(.{
                        .x = cx,
                        .y = top +| attrs.margin.top,
                        .w = cw,
                        .h = inner_h,
                    });
                    right = if (right > cw +| attrs.margin.horiz()) right - cw - attrs.margin.horiz() else left;
                },
                .top => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > attrs.margin.horiz()) avail_w - attrs.margin.horiz() else 0;
                    const inner_h = if (avail_h > attrs.margin.vert()) avail_h - attrs.margin.vert() else 0;
                    const ch = @min(child.desired.h, inner_h);
                    child.arrange(.{
                        .x = left +| attrs.margin.left,
                        .y = top +| attrs.margin.top,
                        .w = inner_w,
                        .h = ch,
                    });
                    top +|= ch +| attrs.margin.vert();
                },
                .bottom => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > attrs.margin.horiz()) avail_w - attrs.margin.horiz() else 0;
                    const inner_h = if (avail_h > attrs.margin.vert()) avail_h - attrs.margin.vert() else 0;
                    const ch = @min(child.desired.h, inner_h);
                    const cy = if (bottom > ch +| attrs.margin.bottom) bottom - ch - attrs.margin.bottom else top +| attrs.margin.top;
                    child.arrange(.{
                        .x = left +| attrs.margin.left,
                        .y = cy,
                        .w = inner_w,
                        .h = ch,
                    });
                    bottom = if (bottom > ch +| attrs.margin.vert()) bottom - ch - attrs.margin.vert() else top;
                },
            }
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const DockPanel = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const DockPanel = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "DockPanel: layout-only — no native widget" {
    const dp = DockPanel.init(&.{});
    try testing.expect(dp.control.vtable.widget == null);
}

test "DockPanel: left dock and fill child partition the width" {
    var sidebar = TextBlock.init("SB"); // desired w=2, h=1
    var content = TextBlock.init("CONTENT"); // desired w=7, h=1
    const docks = [_]Dock{.left}; // sidebar docks left; content fills
    var dp = DockPanel.init(&.{ &sidebar.control, &content.control });
    dp.docks = &docks;
    _ = dp.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // sidebar docks left at x=0, width=desired(2)
    try testing.expectEqual(@as(u16, 0), sidebar.control.rect.x);
    try testing.expectEqual(@as(u16, 2), sidebar.control.rect.w);
    // fill child gets the remaining width: 20 - 2 = 18
    try testing.expectEqual(@as(u16, 2), content.control.rect.x);
    try testing.expectEqual(@as(u16, 18), content.control.rect.w);
}

test "DockPanel: top dock and fill child partition the height" {
    var header = TextBlock.init("HDR"); // desired h=1
    var body = TextBlock.init("BODY"); // desired h=1
    const docks = [_]Dock{.top};
    var dp = DockPanel.init(&.{ &header.control, &body.control });
    dp.docks = &docks;
    _ = dp.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 0), header.control.rect.y);
    try testing.expectEqual(@as(u16, 1), header.control.rect.h);
    try testing.expectEqual(@as(u16, 1), body.control.rect.y);
    try testing.expectEqual(@as(u16, 9), body.control.rect.h); // 10 - 1 = 9
}

test "DockPanel: last_child_fill=false makes last child obey its dock" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const docks = [_]Dock{ .left, .left };
    var dp = DockPanel.init(&.{ &a.control, &b.control });
    dp.docks = &docks;
    dp.last_child_fill = false;
    _ = dp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // Both dock left at their desired widths, not fill.
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 1), a.control.rect.w); // desired w=1
    try testing.expectEqual(@as(u16, 1), b.control.rect.x);
    try testing.expectEqual(@as(u16, 1), b.control.rect.w);
}

test "DockPanel: right dock consumes from the right edge" {
    var aside = TextBlock.init("RR"); // desired w=2
    var fill = TextBlock.init("FILL");
    const docks = [_]Dock{.right};
    var dp = DockPanel.init(&.{ &aside.control, &fill.control });
    dp.docks = &docks;
    _ = dp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // aside docks to x=18, w=2
    try testing.expectEqual(@as(u16, 18), aside.control.rect.x);
    try testing.expectEqual(@as(u16, 2), aside.control.rect.w);
    // fill gets the rest: x=0, w=18
    try testing.expectEqual(@as(u16, 0), fill.control.rect.x);
    try testing.expectEqual(@as(u16, 18), fill.control.rect.w);
}

test "DockPanel: bottom dock consumes from the bottom edge" {
    var footer = TextBlock.init("FT");
    var body = TextBlock.init("BODY");
    const docks = [_]Dock{.bottom};
    var dp = DockPanel.init(&.{ &footer.control, &body.control });
    dp.docks = &docks;
    _ = dp.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // footer docks bottom at y=9, h=1
    try testing.expectEqual(@as(u16, 9), footer.control.rect.y);
    try testing.expectEqual(@as(u16, 1), footer.control.rect.h);
    // fill body: y=0, h=9
    try testing.expectEqual(@as(u16, 0), body.control.rect.y);
    try testing.expectEqual(@as(u16, 9), body.control.rect.h);
}
