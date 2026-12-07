//! `StackPanel` — stacks its children top-to-bottom, each at its desired height across the panel's
//! width (the canonical vertical stack). Orientation, spacing, and the other panels follow the same
//! MeasureOverride/ArrangeOverride shape.

const std = @import("std");
const core = @import("../../core/core.zig");
const panel_attrs = @import("panel_attrs.zig");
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
    /// `null` (the default) seeds the gap from `theme.density.gap` at measure time — the theme
    /// seeded via the `theme` field below. An explicit value (including 0) always wins, preserving
    /// the non-breaking contract for callers that set it today.
    spacing: ?u16 = null,
    /// Theme pointer used to resolve `density.gap` when `spacing` is null. Defaults to the built-in
    /// default theme (density 0/0). Set it to `s.theme` before measure if you want the theme's gap to
    /// flow through without setting `spacing` explicitly. The surface's own theme governs colors;
    /// this field only governs the layout gap seeding.
    theme: *const core.Theme = core.default_theme,
    /// Resolved spacing in abstract units, set once per `measureFn` call. `arrangeFn` reads it and scales it by
    /// `unit_w`/`unit_h` (Arrange has no ctx).
    spacing_resolved: u16 = 0,
    /// The layout unit scale the last `measureFn` resolved; `arrangeFn` scales spacing and margins by it so the two
    /// passes reserve the same extent in a pixel projection. 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,
    /// Per-child layout attributes, parallel to `children`. Entries past `.len` use defaults.
    child_attrs: []const ChildAttrs = &.{},

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) StackPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *StackPanel = @fieldParentPtr("control", c);
        // Resolve spacing: explicit value wins; null falls back to the density gap from `self.theme`.
        // Callers that want theme-driven density set `panel.theme = s.theme` before calling measure.
        // The zero default theme has density 0/0, so existing tests with no theme set are unaffected.
        self.spacing_resolved = self.spacing orelse self.theme.density.gap;
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
        return measureLine(self.children, self.child_attrs, self.orientation, self.spacing_resolved, avail, ctx);
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *StackPanel = @fieldParentPtr("control", c);
        // Arrange has no LayoutContext: the spacing and the unit scale measureFn resolved (`spacing_resolved`, `unit_w`/
        // `unit_h`) scale the gap and every margin here, so both passes reserve the same extent in cell and pixel units.
        arrangeLine(self.children, self.child_attrs, self.orientation, self.spacing_resolved, self.unit_w, self.unit_h, final);
    }

    /// The stacking algorithm's measure half, shared by `StackPanel` and `ToolBar` (a horizontal line with a
    /// 1-unit gap). `spacing` is the resolved gap in abstract units, scaled here by the main axis's unit.
    /// Sums the children's desired main extents (margins and gaps included) and takes the max cross extent.
    pub fn measureLine(children: []const *Control, child_attrs: []const ChildAttrs, orientation: Orientation, spacing: u16, avail: Size, ctx: core.LayoutContext) Size {
        const gap = switch (orientation) {
            .vertical => spacing *| ctx.unit_h,
            .horizontal => spacing *| ctx.unit_w,
        };
        var main: u16 = 0;
        var cross: u16 = 0;
        for (children, 0..) |child, i| {
            const margin = panel_attrs.attrsAt(ChildAttrs, child_attrs, i).margin.scaled(ctx.unit_w, ctx.unit_h);
            const margin_main = switch (orientation) {
                .vertical => margin.vert(),
                .horizontal => margin.horiz(),
            };
            const margin_cross = switch (orientation) {
                .vertical => margin.horiz(),
                .horizontal => margin.vert(),
            };
            // Budget already spent on the main axis before this child.
            const pre_gap: u16 = if (i > 0) gap else 0;
            const main_spent = main +| pre_gap +| margin_main;
            const child_avail = switch (orientation) {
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
            switch (orientation) {
                .vertical => {
                    cross = @max(cross, d.w +| margin_cross);
                    main +|= pre_gap +| d.h +| margin_main;
                },
                .horizontal => {
                    cross = @max(cross, d.h +| margin_cross);
                    main +|= pre_gap +| d.w +| margin_main;
                },
            }
        }
        return switch (orientation) {
            .vertical => .{ .w = cross, .h = main },
            .horizontal => .{ .w = main, .h = cross },
        };
    }

    /// The arrange half of `measureLine`. A child with no room left on the main axis is arranged to an empty
    /// rect at the panel's far edge (never skipped: a skipped child would keep last frame's rect and keep
    /// painting and hit-testing outside the panel).
    pub fn arrangeLine(children: []const *Control, child_attrs: []const ChildAttrs, orientation: Orientation, spacing: u16, unit_w: u16, unit_h: u16, final: Rect) void {
        const sp = spacing *| switch (orientation) {
            .vertical => unit_h,
            .horizontal => unit_w,
        };
        switch (orientation) {
            .vertical => {
                var y = final.y;
                const bottom = final.y +| final.h;
                for (children, 0..) |child, i| {
                    const attrs = panel_attrs.attrsAt(ChildAttrs, child_attrs, i);
                    const margin = attrs.margin.scaled(unit_w, unit_h);
                    if (i > 0) y +|= sp;
                    y +|= margin.top;
                    if (y >= bottom) {
                        child.arrange(.{ .x = final.x, .y = bottom, .w = 0, .h = 0 });
                        continue;
                    }
                    const remaining_h = bottom - y;
                    const ch = @min(child.desired.h, if (remaining_h > margin.bottom) remaining_h - margin.bottom else 0);
                    const cross_origin = final.x +| margin.left;
                    const cross_avail: u16 = if (final.w > margin.horiz()) final.w - margin.horiz() else 0;
                    const child_x, const child_w = alignCross(attrs.cross_align, cross_origin, cross_avail, child.desired.w);
                    child.arrange(.{ .x = child_x, .y = y, .w = child_w, .h = ch });
                    y +|= ch +| margin.bottom;
                }
            },
            .horizontal => {
                var x = final.x;
                const right = final.x +| final.w;
                for (children, 0..) |child, i| {
                    const attrs = panel_attrs.attrsAt(ChildAttrs, child_attrs, i);
                    const margin = attrs.margin.scaled(unit_w, unit_h);
                    if (i > 0) x +|= sp;
                    x +|= margin.left;
                    if (x >= right) {
                        child.arrange(.{ .x = right, .y = final.y, .w = 0, .h = 0 });
                        continue;
                    }
                    const remaining_w = right - x;
                    const cw = @min(child.desired.w, if (remaining_w > margin.right) remaining_w - margin.right else 0);
                    const cross_origin = final.y +| margin.top;
                    const cross_avail: u16 = if (final.h > margin.vert()) final.h - margin.vert() else 0;
                    const child_y, const child_h = alignCross(attrs.cross_align, cross_origin, cross_avail, child.desired.h);
                    child.arrange(.{ .x = x, .y = child_y, .w = cw, .h = child_h });
                    x +|= cw +| margin.right;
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
        // Fill the panel's background before children render (the `theme.bg` consumer for a region
        // root). Uses the surface's theme, not self.theme, so the rendering theme governs color.
        // Only paint if the rect is non-zero (guard: w==0/h==0 means not arranged yet).
        if (c.rect.w > 0 and c.rect.h > 0) s.theme.fillBackground(s, c.rect);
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
    try testing.expect(sp.control.nativeWidget() == null);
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

// ── density seeding tests ────────────────────────────────────────────────────────────────────────

// A theme with density.gap = 1 (mirroring the `classic` preset's contract).
const sp_dense_theme = core.Theme{
    .bg = .white,
    .fg = .black,
    .accent = .blue,
    .danger = .red,
    .hover = .cyan,
    .border = .black,
    .bevel_light = .white,
    .bevel_dark = .black,
    .density = .{ .pad = 1, .gap = 1 },
};

test "StackPanel: null spacing seeds gap from theme.density.gap (vertical)" {
    // With null spacing and a theme that has density.gap=1, children are spaced 1 apart.
    var a = TextBlock.init("a"); // desired h=1
    var b = TextBlock.init("b"); // desired h=1
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    panel.theme = &sp_dense_theme; // density.gap = 1
    const d = panel.control.measure(.{ .w = 20, .h = 30 }, core.layout.cell);
    // total h = 1 (a) + gap=1 + 1 (b) = 3
    try testing.expectEqual(@as(u16, 3), d.h);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 30 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 2), b.control.rect.y); // h=1 + gap=1
}

test "StackPanel: null spacing seeds gap from theme.density.gap (horizontal)" {
    var a = TextBlock.init("a"); // desired w=1
    var b = TextBlock.init("b"); // desired w=1
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    panel.orientation = .horizontal;
    panel.theme = &sp_dense_theme; // density.gap = 1
    const d = panel.control.measure(.{ .w = 30, .h = 5 }, core.layout.cell);
    // total w = 1 + gap=1 + 1 = 3
    try testing.expectEqual(@as(u16, 3), d.w);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 2), b.control.rect.x); // w=1 + gap=1
}

test "StackPanel: explicit spacing=0 wins over theme density (non-breaking)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    panel.theme = &sp_dense_theme; // density.gap = 1
    panel.spacing = 0; // explicit override: 0 gap, beats the theme
    const d = panel.control.measure(.{ .w = 20, .h = 30 }, core.layout.cell);
    // spacing=0 explicit ⇒ total h = 1 + 0 + 1 = 2 (theme density NOT used)
    try testing.expectEqual(@as(u16, 2), d.h);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 30 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 1), b.control.rect.y); // no gap: explicit wins
}

test "StackPanel: explicit spacing=2 wins over theme density (non-breaking)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    panel.theme = &sp_dense_theme; // density.gap = 1
    panel.spacing = 2; // explicit override: 2 gap beats the theme's 1
    const d = panel.control.measure(.{ .w = 20, .h = 30 }, core.layout.cell);
    // spacing=2 explicit ⇒ total h = 1 + 2 + 1 = 4
    try testing.expectEqual(@as(u16, 4), d.h);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 30 });
    try testing.expectEqual(@as(u16, 3), b.control.rect.y); // h=1 + gap=2
}

// ── fillBackground tests ─────────────────────────────────────────────────────────────────────────

const sp_blue_theme = core.Theme{
    .bg = .blue,
    .fg = .white,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .white,
    .bevel_light = .white,
    .bevel_dark = .black,
};

test "StackPanel: render fills background with surface theme.bg before children" {
    // Cells not written by text should carry the theme.bg color after render.
    var a = TextBlock.init("hi"); // renders at (0,0), length 2
    var panel = StackPanel.init(&.{&a.control});
    _ = panel.control.measure(.{ .w = 5, .h = 3 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 3 });
    var s = try Surface.init(testing.allocator, 5, 3);
    defer s.deinit(testing.allocator);
    s.theme = &sp_blue_theme; // bg = .blue
    panel.control.render(&s);
    // Row 1 and row 2 are pure background (no text there): must be .blue
    try testing.expectEqual(core.Color.blue, s.at(0, 1).bg);
    try testing.expectEqual(core.Color.blue, s.at(4, 2).bg);
    // Text renders on top at row 0 (cell 0 has 'h'); the glyph is still there
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "h"));
}

test "StackPanel: no fillBackground when rect is zero (zero-size guard)" {
    var a = TextBlock.init("x");
    var panel = StackPanel.init(&.{&a.control});
    _ = panel.control.measure(.{ .w = 5, .h = 3 }, core.layout.cell);
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 0, .h = 0 }); // zero size = not arranged
    var s = try Surface.init(testing.allocator, 5, 3);
    defer s.deinit(testing.allocator);
    s.theme = &sp_blue_theme;
    panel.control.render(&s); // must not panic or write
    try testing.expectEqual(core.Color.default, s.at(0, 0).bg); // untouched
}

// ── units: arrange scales spacing and margins as measure does (01M8X8EN3 review) ──────────────────
test "StackPanel: spacing and margins reserve the same extent in measure and arrange (cell and pixel unit)" {
    const units = [_][2]u16{ .{ 1, 1 }, .{ 8, 16 } };
    for (units) |u| {
        var a = TextBlock.init("A");
        var b = TextBlock.init("B");
        const attrs = [_]ChildAttrs{ .{ .margin = .{ .left = 2, .top = 1, .bottom = 1 } }, .{ .margin = .{ .top = 1, .bottom = 2 } } };
        var panel = StackPanel.init(&.{ &a.control, &b.control });
        panel.spacing = 1;
        panel.child_attrs = &attrs;
        var ctx = core.layout.cell;
        ctx.unit_w = u[0];
        ctx.unit_h = u[1];
        const d = panel.control.measure(.{ .w = 400, .h = 400 }, ctx);
        panel.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
        try testing.expectEqual(2 * u[0], a.control.rect.x);
        try testing.expectEqual(1 * u[1], a.control.rect.y);
        // a's bottom margin, the gap and b's top margin, all scaled
        try testing.expectEqual(a.control.rect.y + a.control.rect.h + 3 * u[1], b.control.rect.y);
        // b's outer extent ends exactly where measure said the panel does
        try testing.expectEqual(d.h, b.control.rect.y + b.control.rect.h + 2 * u[1]);
    }
}

// ── 01M970B8F: children past the room are zero-arranged, not left at last frame's rect ────────────
test "StackPanel: arrange large then small: the children that no longer fit get an empty rect (both orientations)" {
    const orients = [_]Orientation{ .vertical, .horizontal };
    for (orients) |o| {
        var a = TextBlock.init("aa");
        var b = TextBlock.init("bb");
        var c = TextBlock.init("cc");
        var sp = StackPanel.init(&.{ &a.control, &b.control, &c.control });
        sp.orientation = o;
        sp.spacing = 0;
        _ = sp.control.measure(.{ .w = 20, .h = 20 }, core.layout.cell);
        sp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 20 });
        try testing.expect(b.control.rect.w > 0 and b.control.rect.h > 0);
        try testing.expect(c.control.rect.w > 0 and c.control.rect.h > 0);
        // room for the first child only (vertical: 1 row; horizontal: 2 columns)
        const small = if (o == .vertical) Rect{ .x = 0, .y = 0, .w = 20, .h = 1 } else Rect{ .x = 0, .y = 0, .w = 2, .h = 20 };
        sp.control.invalidate(.arrange);
        sp.control.arrange(small);
        try testing.expect(a.control.rect.w > 0 and a.control.rect.h > 0);
        try testing.expectEqual(@as(u16, 0), b.control.rect.w * b.control.rect.h);
        try testing.expect(b.control.rect.w == 0 and b.control.rect.h == 0);
        try testing.expect(c.control.rect.w == 0 and c.control.rect.h == 0);
        try testing.expect(!b.control.rect.contains(0, 5) and !c.control.rect.contains(5, 0));
    }
}
