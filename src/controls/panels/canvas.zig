//! `Canvas` — absolute-positioned layout panel (WPF Canvas). Each child is placed at an explicit
//! (x, y) position in abstract layout units. Children are measured at their desired size (no
//! constraint negotiation). The panel's desired size is the bounding box of all placed children,
//! or the available space if larger. Widget is null — pure layout.

const std = @import("std");
const core = @import("../../core/core.zig");
const panel_attrs = @import("panel_attrs.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Thickness = core.Thickness;
const Surface = core.Surface;

/// Position of one child on the canvas, in abstract layout units. Scaled by `LayoutContext.unit_w`
/// / `unit_h` during Measure + Arrange. Panel-local (no geometry.zig churn needed).
pub const CanvasPos = struct {
    x: u16 = 0,
    y: u16 = 0,
};

/// Per-child layout attributes for `Canvas`. Positions are in the parallel `positions` slice;
/// `child_attrs` carries the optional per-side margin (applied after the position offset).
pub const CanvasChildAttrs = struct {
    margin: Thickness = Thickness.zero,
};

pub const Canvas = struct {
    control: Control,
    children: []const *Control,
    /// Absolute positions for each child, parallel to `children`. Entries past `.len` default to
    /// {x=0, y=0}.
    positions: []const CanvasPos = &.{},
    /// Per-child margin attributes, parallel to `children`. Missing entries use zero margin.
    child_attrs: []const CanvasChildAttrs = &.{},
    /// The layout unit scale the last `measureFn` resolved; `arrangeFn` scales positions and margins by it so a child
    /// lands where measure's bounding box put it in a pixel projection. 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) Canvas {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn posAt(self: *const Canvas, i: usize) CanvasPos {
        return if (i < self.positions.len) self.positions[i] else .{};
    }

    fn attrsAt(self: *const Canvas, i: usize) CanvasChildAttrs {
        return panel_attrs.attrsAt(CanvasChildAttrs, self.child_attrs, i);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Canvas = @fieldParentPtr("control", c);
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
        var right: u16 = 0;
        var bottom: u16 = 0;
        for (self.children, 0..) |child, i| {
            const pos = self.posAt(i);
            const attrs = self.attrsAt(i);
            // Each child is measured unconstrained (give it the full available space; its desired
            // size drives bounding-box computation, not the constraint).
            const d = child.measure(avail, ctx);
            const px = pos.x *| ctx.unit_w;
            const py = pos.y *| ctx.unit_h;
            right = @max(right, px +| attrs.margin.left *| ctx.unit_w +| d.w +| attrs.margin.right *| ctx.unit_w);
            bottom = @max(bottom, py +| attrs.margin.top *| ctx.unit_h +| d.h +| attrs.margin.bottom *| ctx.unit_h);
        }
        return .{ .w = right, .h = bottom };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Canvas = @fieldParentPtr("control", c);
        for (self.children, 0..) |child, i| {
            const p = self.posAt(i);
            const a = self.attrsAt(i).margin;
            // Arrange has no LayoutContext: positions and margins are abstract units, scaled by the unit measureFn resolved.
            const pos = CanvasPos{ .x = p.x *| self.unit_w, .y = p.y *| self.unit_h };
            const m = Thickness{ .left = a.left *| self.unit_w, .right = a.right *| self.unit_w, .top = a.top *| self.unit_h, .bottom = a.bottom *| self.unit_h };
            const cx = final.x +| pos.x +| m.left;
            const cy = final.y +| pos.y +| m.top;
            // Clip to panel bounds.
            const max_w: u16 = if (final.w > pos.x +| m.left) final.w - pos.x -| m.left else 0;
            const max_h: u16 = if (final.h > pos.y +| m.top) final.h - pos.y -| m.top else 0;
            const cw = @min(child.desired.w, if (max_w > m.right) max_w - m.right else 0);
            const ch = @min(child.desired.h, if (max_h > m.bottom) max_h - m.bottom else 0);
            child.arrange(.{ .x = cx, .y = cy, .w = cw, .h = ch });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Canvas = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Canvas = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "Canvas: layout-only — no native widget" {
    const cv = Canvas.init(&.{});
    try testing.expect(cv.control.vtable.widget == null);
}

test "Canvas: children placed at their absolute positions" {
    var a = TextBlock.init("ab"); // desired w=2, h=1
    var b = TextBlock.init("cd"); // desired w=2, h=1
    const positions = [_]CanvasPos{ .{ .x = 1, .y = 2 }, .{ .x = 5, .y = 0 } };
    var cv = Canvas.init(&.{ &a.control, &b.control });
    cv.positions = &positions;
    _ = cv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    cv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.x);
    try testing.expectEqual(@as(u16, 2), a.control.rect.y);
    try testing.expectEqual(@as(u16, 5), b.control.rect.x);
    try testing.expectEqual(@as(u16, 0), b.control.rect.y);
}

test "Canvas: panel offset shifts all child positions" {
    var a = TextBlock.init("x");
    const positions = [_]CanvasPos{.{ .x = 3, .y = 1 }};
    var cv = Canvas.init(&.{&a.control});
    cv.positions = &positions;
    _ = cv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    cv.control.arrange(.{ .x = 4, .y = 2, .w = 20, .h = 10 }); // panel itself is offset
    try testing.expectEqual(@as(u16, 7), a.control.rect.x); // 4 + 3
    try testing.expectEqual(@as(u16, 3), a.control.rect.y); // 2 + 1
}

test "Canvas: desired size is the bounding box of placed children" {
    var a = TextBlock.init("hi"); // w=2, h=1 placed at (5, 3)
    const positions = [_]CanvasPos{.{ .x = 5, .y = 3 }};
    var cv = Canvas.init(&.{&a.control});
    cv.positions = &positions;
    const d = cv.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 7), d.w); // 5 + 2
    try testing.expectEqual(@as(u16, 4), d.h); // 3 + 1
}

test "Canvas: margin offsets child within its position" {
    var a = TextBlock.init("x");
    const positions = [_]CanvasPos{.{ .x = 2, .y = 1 }};
    const attrs = [_]CanvasChildAttrs{.{ .margin = .{ .left = 1, .top = 2 } }};
    var cv = Canvas.init(&.{&a.control});
    cv.positions = &positions;
    cv.child_attrs = &attrs;
    _ = cv.control.measure(.{ .w = 20, .h = 20 }, core.layout.cell);
    cv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 20 });
    try testing.expectEqual(@as(u16, 3), a.control.rect.x); // pos.x=2 + margin.left=1
    try testing.expectEqual(@as(u16, 3), a.control.rect.y); // pos.y=1 + margin.top=2
}

// ── units: arrange scales positions and margins as measure does (01M8X8EN3 review) ────────────────
test "Canvas: a child's position and margin are scaled in arrange as in measure (cell and pixel unit)" {
    const units = [_][2]u16{ .{ 1, 1 }, .{ 8, 16 } };
    for (units) |u| {
        var a = TextBlock.init("A");
        const pos = [_]CanvasPos{.{ .x = 2, .y = 1 }};
        const attrs = [_]CanvasChildAttrs{.{ .margin = .{ .left = 1, .top = 2 } }};
        var cv = Canvas.init(&.{&a.control});
        cv.positions = &pos;
        cv.child_attrs = &attrs;
        var ctx = core.layout.cell;
        ctx.unit_w = u[0];
        ctx.unit_h = u[1];
        const d = cv.control.measure(.{ .w = 400, .h = 400 }, ctx);
        cv.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
        try testing.expectEqual(3 * u[0], a.control.rect.x);
        try testing.expectEqual(3 * u[1], a.control.rect.y);
        try testing.expectEqual(d.w, a.control.rect.x + a.control.rect.w); // measure's bounding box is where it lands
        try testing.expectEqual(d.h, a.control.rect.y + a.control.rect.h);
    }
}
