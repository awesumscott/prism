//! `DockPanel` — docks children to edges (WPF DockPanel). Each child declares its edge via a
//! parallel `[]const Dock` slice; children are measured + arranged in order, consuming their edge's
//! space. The last child (when `last_child_fill` is true, the default) fills the remaining centre
//! rectangle. Widget is null — pure layout.

const std = @import("std");
const core = @import("../../core/core.zig");
const panel_attrs = @import("panel_attrs.zig");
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
    /// The layout unit scale resolved by the last `measureFn` (arrange has no `LayoutContext`); 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) DockPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn dockAt(self: *const DockPanel, i: usize) Dock {
        return if (i < self.docks.len) self.docks[i] else .left;
    }

    fn attrsAt(self: *const DockPanel, i: usize) DockChildAttrs {
        return panel_attrs.attrsAt(DockChildAttrs, self.child_attrs, i);
    }

    /// Child `i`'s margin in the measure projection's units: the abstract-unit `Thickness` times the scale measure resolved.
    fn scaledMargin(self: *const DockPanel, i: usize) Thickness {
        return self.attrsAt(i).margin.scaled(self.unit_w, self.unit_h);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *DockPanel = @fieldParentPtr("control", c);
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
        // Track remaining space as we consume it for each docked child. WPF's sizing: a child docked on one axis
        // extends the panel's extent on the OTHER axis to `consumed so far + its own outer size`, and consumes its own
        // axis; the panel is the larger of that extent and what was consumed, so a wide top child is not added to the
        // width of a left child docked after it.
        var rem = avail;
        var acc_w: u16 = 0; // consumed by left/right docks so far
        var acc_h: u16 = 0; // consumed by top/bottom docks so far
        var parent_w: u16 = 0;
        var parent_h: u16 = 0;
        const n = self.children.len;
        for (self.children, 0..) |child, i| {
            const m = self.scaledMargin(i);
            const mw = m.horiz();
            const mh = m.vert();
            const is_fill = self.last_child_fill and i == n - 1 and n > 0;
            const child_avail = Size{
                .w = rem.w -| mw,
                .h = rem.h -| mh,
            };
            const d = child.measure(child_avail, ctx);
            const outer_w = d.w +| mw;
            const outer_h = d.h +| mh;
            if (is_fill) {
                // Fill child desires whatever's left: it extends both axes past what the docks consumed.
                parent_w = @max(parent_w, acc_w +| outer_w);
                parent_h = @max(parent_h, acc_h +| outer_h);
            } else {
                switch (self.dockAt(i)) {
                    .left, .right => {
                        parent_h = @max(parent_h, acc_h +| outer_h);
                        acc_w +|= outer_w;
                        rem.w = rem.w -| outer_w;
                    },
                    .top, .bottom => {
                        parent_w = @max(parent_w, acc_w +| outer_w);
                        acc_h +|= outer_h;
                        rem.h = rem.h -| outer_h;
                    },
                }
            }
        }
        return .{
            .w = @max(parent_w, acc_w),
            .h = @max(parent_h, acc_h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *DockPanel = @fieldParentPtr("control", c);
        // Arrange has no LayoutContext: the scale measureFn resolved (`unit_w`/`unit_h`, like Grid's resolved spacing)
        // scales each margin here, so measure and arrange reserve the same extent in the cell AND pixel projections.
        var left: u16 = final.x;
        var top: u16 = final.y;
        var right: u16 = final.x +| final.w;
        var bottom: u16 = final.y +| final.h;

        const n = self.children.len;
        for (self.children, 0..) |child, i| {
            const m = self.scaledMargin(i);
            const is_fill = self.last_child_fill and i == n - 1 and n > 0;
            if (is_fill) {
                const cw = if (right > left +| m.left +| m.right)
                    right - left - m.left - m.right
                else
                    0;
                const ch = if (bottom > top +| m.top +| m.bottom)
                    bottom - top - m.top - m.bottom
                else
                    0;
                child.arrange(.{
                    .x = left +| m.left,
                    .y = top +| m.top,
                    .w = cw,
                    .h = ch,
                });
                break;
            }
            switch (self.dockAt(i)) {
                .left => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > m.horiz()) avail_w - m.horiz() else 0;
                    const inner_h = if (avail_h > m.vert()) avail_h - m.vert() else 0;
                    const cw = @min(child.desired.w, inner_w);
                    child.arrange(.{
                        .x = left +| m.left,
                        .y = top +| m.top,
                        .w = cw,
                        .h = inner_h,
                    });
                    left +|= cw +| m.horiz();
                },
                .right => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > m.horiz()) avail_w - m.horiz() else 0;
                    const inner_h = if (avail_h > m.vert()) avail_h - m.vert() else 0;
                    const cw = @min(child.desired.w, inner_w);
                    const cx = if (right > cw +| m.right) right - cw - m.right else left +| m.left;
                    child.arrange(.{
                        .x = cx,
                        .y = top +| m.top,
                        .w = cw,
                        .h = inner_h,
                    });
                    right = if (right > cw +| m.horiz()) right - cw - m.horiz() else left;
                },
                .top => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > m.horiz()) avail_w - m.horiz() else 0;
                    const inner_h = if (avail_h > m.vert()) avail_h - m.vert() else 0;
                    const ch = @min(child.desired.h, inner_h);
                    child.arrange(.{
                        .x = left +| m.left,
                        .y = top +| m.top,
                        .w = inner_w,
                        .h = ch,
                    });
                    top +|= ch +| m.vert();
                },
                .bottom => {
                    const avail_w = if (right > left) right - left else 0;
                    const avail_h = if (bottom > top) bottom - top else 0;
                    const inner_w = if (avail_w > m.horiz()) avail_w - m.horiz() else 0;
                    const inner_h = if (avail_h > m.vert()) avail_h - m.vert() else 0;
                    const ch = @min(child.desired.h, inner_h);
                    const cy = if (bottom > ch +| m.bottom) bottom - ch - m.bottom else top +| m.top;
                    child.arrange(.{
                        .x = left +| m.left,
                        .y = cy,
                        .w = inner_w,
                        .h = ch,
                    });
                    bottom = if (bottom > ch +| m.vert()) bottom - ch - m.vert() else top;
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
    try testing.expect(dp.control.nativeWidget() == null);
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

test "DockPanel: top + bottom docks pin their edges and the fill child takes ALL the remainder (progman shape)" {
    // progman's render_root: a title docked top (one row), a status bar docked bottom (one row, PINNED to the
    // window's bottom edge), and the body as the LAST/fill child taking every remaining row — a fullscreen
    // tab body with no dead space. Children order = [title, status, body]; the body is last ⇒ fills.
    var title = TextBlock.init("T"); // desired h=1
    var status = TextBlock.init("S"); // desired h=1 (a real StatusBar measures one row in cell too)
    var body = TextBlock.init("B");
    const docks = [_]Dock{ .top, .bottom }; // parallel to the first two; body is last ⇒ fill (dock ignored)
    var dp = DockPanel.init(&.{ &title.control, &status.control, &body.control });
    dp.docks = &docks;
    _ = dp.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 20 });
    // title pinned to the top edge (y=0, one row)
    try testing.expectEqual(@as(u16, 0), title.control.rect.y);
    try testing.expectEqual(@as(u16, 1), title.control.rect.h);
    // status PINNED to the bottom edge (y=19 in a 20-tall frame), one row — never floats under the body
    try testing.expectEqual(@as(u16, 19), status.control.rect.y);
    try testing.expectEqual(@as(u16, 1), status.control.rect.h);
    // body fills ALL the remaining height between them: y=1, h = 20 - 1(title) - 1(status) = 18, full width
    try testing.expectEqual(@as(u16, 1), body.control.rect.y);
    try testing.expectEqual(@as(u16, 18), body.control.rect.h);
    try testing.expectEqual(@as(u16, 40), body.control.rect.w);
}

test "DockPanel: a frame SHORTER than the docked edges clamps the fill child to zero (no underflow)" {
    // Self-red-team: the window is shorter than title+status need. The fill child must clamp to zero height,
    // not wrap/underflow, and the bottom-docked status must not escape the (tiny) frame.
    var title = TextBlock.init("T");
    var status = TextBlock.init("S");
    var body = TextBlock.init("B");
    const docks = [_]Dock{ .top, .bottom };
    var dp = DockPanel.init(&.{ &title.control, &status.control, &body.control });
    dp.docks = &docks;
    _ = dp.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell); // only one row for two 1-row edges
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    // title takes the one row; the bottom dock has nothing left, the fill body collapses to h=0 (no crash).
    try testing.expectEqual(@as(u16, 0), title.control.rect.y);
    try testing.expectEqual(@as(u16, 1), title.control.rect.h);
    try testing.expectEqual(@as(u16, 0), body.control.rect.h);
}

// ── progman's chrome shape: a bottom-docked StatusBar must not be overpainted by the fill child ──
// Metal-observed on the 1000HA (2026-08-25, Scott): progman's status bar renders with the TOP of
// every glyph sliced off — "Tab: switch" reads as "lab. switch". Measured from a panel grab: the
// bar's band starts at y=566 but its text ink only survives from y=580, so ~13 rows of the bar were
// painted over. progman's render tree is exactly this DockPanel shape — { TextBlock .top,
// StatusBar .bottom, TabControl fill } with `last_child_fill` — and the fill child renders LAST, so
// any overlap between its rect and the bar's is the bar losing.
//
// This pins the geometry contract the paint order depends on: the fill child's rect must END where
// the bottom-docked child's rect BEGINS. Pure arrange arithmetic, so it needs no surface.
const pixel_surface_dp = @import("../../render/pixel_surface.zig");
const dp_native_pm = core.PixelMetrics{};
const dp_native_theme = core.Theme{
    .bg = .black,
    .fg = .white,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

test "DockPanel: the fill child never overlaps a bottom-docked child (progman's status-bar band)" {
    const StatusBar = @import("../status_bar.zig").StatusBar;

    var title = TextBlock.init("progman");
    var panes = [_][]const u8{ "Tab: switch", "arrows: nav", "Enter: act" };
    var status = StatusBar.init(&panes);
    var body = TextBlock.init("body"); // stands in for the TabControl: any greedy fill child

    var kids = [_]*Control{ &title.control, &status.control, &body.control };
    var docks = [_]Dock{ .top, .bottom, .top }; // the fill child's own dock is ignored (last_child_fill)
    var panel = DockPanel.init(&kids);
    panel.docks = &docks;

    const ctx = pixel_surface_dp.layoutContextNative(pixel_surface_dp.font8x8_metrics, &dp_native_pm);
    const W: u16 = 1024;
    const H: u16 = 600;
    _ = panel.control.measure(.{ .w = W, .h = H }, ctx);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    const sb = status.control.rect;
    const fb = body.control.rect;
    try testing.expect(sb.h > 0); // the bar got a real band (a zero-height bar would pass vacuously)
    // THE CONTRACT: the fill child stops at the bar's top edge. If this fails, the fill child paints
    // over the bar and the bar's text is clipped by exactly the overlap.
    try testing.expectEqual(sb.y, fb.y +| fb.h);
    // …and the bar reaches the panel's bottom edge (it is pinned there, not floating).
    try testing.expectEqual(@as(u16, H), sb.y +| sb.h);
}

// ── margins: measure and arrange agree on the extent a margin reserves, in both projections ──────────
test "DockPanel: a docked child's margin reserves the same extent in measure and arrange (cell and pixel unit)" {
    const units = [_][2]u16{ .{ 1, 1 }, .{ 8, 16 } }; // cell, and a pixel projection (unit_w, unit_h)
    for (units) |u| {
        var side = TextBlock.init("SS"); // docks left; desired w = 2 * glyph width, h = 1 line
        var body = TextBlock.init("BODY"); // fill child
        const docks = [_]Dock{.left};
        const attrs = [_]DockChildAttrs{ .{ .margin = .{ .left = 1, .right = 2, .top = 1, .bottom = 3 } }, .{ .margin = .{ .left = 1, .top = 1 } } };
        var dp = DockPanel.init(&.{ &side.control, &body.control });
        dp.docks = &docks;
        dp.child_attrs = &attrs;
        var ctx = core.layout.cell;
        ctx.unit_w = u[0];
        ctx.unit_h = u[1];
        const avail = Size{ .w = 40 * u[0], .h = 20 * u[1] };
        const d = dp.control.measure(avail, ctx);
        dp.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
        // measure's per-child outer extent = desired + SCALED margin; the left child's outer width + the fill child's outer
        // width must tile the panel's desired width exactly.
        const sw = side.control.rect.w;
        try testing.expectEqual(d.w, sw +| 3 * u[0] + body.control.rect.w +| 1 * u[0]);
        // the left child starts at its scaled left margin, the fill child right after the left child's outer extent
        try testing.expectEqual(1 * u[0], side.control.rect.x);
        try testing.expectEqual(1 * u[1], side.control.rect.y);
        try testing.expectEqual(sw +| 3 * u[0] + 1 * u[0], body.control.rect.x);
        try testing.expectEqual(1 * u[1], body.control.rect.y);
        // vertical: the left child's outer height (desired + 4 scaled rows) fits inside the panel's desired height
        try testing.expect(side.control.rect.y +| side.control.rect.h +| 3 * u[1] <= d.h);
    }
}

test "DockPanel: a bottom-docked child's scaled margin keeps it off the bottom edge by exactly margin.bottom * unit_h" {
    var foot = TextBlock.init("F");
    var body = TextBlock.init("B");
    const docks = [_]Dock{.bottom};
    const attrs = [_]DockChildAttrs{.{ .margin = .{ .bottom = 2 } }};
    var dp = DockPanel.init(&.{ &foot.control, &body.control });
    dp.docks = &docks;
    dp.child_attrs = &attrs;
    var ctx = core.layout.cell;
    ctx.unit_w = 8;
    ctx.unit_h = 16;
    _ = dp.control.measure(.{ .w = 200, .h = 200 }, ctx);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 200 });
    try testing.expectEqual(@as(u16, 200 - 2 * 16), foot.control.rect.y +| foot.control.rect.h);
    // the fill child ends where the footer's outer extent (incl. the scaled margin) begins
    try testing.expectEqual(foot.control.rect.y, body.control.rect.y +| body.control.rect.h);
}

// ── 01M970B8F: mixed docks measure like WPF ───────────────────────────────────────────────────────
test "DockPanel: top(20) + left(5) + fill(1) measures 20 wide (a later left dock does not add to an earlier wide top)" {
    var top = TextBlock.init("12345678901234567890"); // 20 wide
    var left = TextBlock.init("12345"); // 5 wide
    var fill = TextBlock.init("1");
    var dp = DockPanel.init(&.{ &top.control, &left.control, &fill.control });
    dp.docks = &.{ .top, .left, .left };
    const sz = dp.control.measure(.{ .w = 80, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 20), sz.w);
    try testing.expectEqual(@as(u16, 2), sz.h); // the top row, then the taller of the left dock and the fill
}
