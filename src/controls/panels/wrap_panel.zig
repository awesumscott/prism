//! `WrapPanel` — flow layout with wrapping (WPF WrapPanel). Children are laid out along the main
//! axis (left-to-right for `horizontal`, top-to-bottom for `vertical`), wrapping to a new line/
//! column when the main axis runs out of room. `spacing` applies between children on the main axis;
//! `line_spacing` applies between wrapped lines. Widget is null — pure layout.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Thickness = core.Thickness;
const Surface = core.Surface;

pub const Orientation = @import("stack_panel.zig").Orientation;

/// Per-child layout attributes for `WrapPanel`.
pub const WrapChildAttrs = struct {
    margin: Thickness = Thickness.zero,
};

pub const WrapPanel = struct {
    control: Control,
    children: []const *Control,
    orientation: Orientation = .horizontal,
    /// Gap between children along the main axis, in abstract layout units.
    spacing: u16 = 0,
    /// Gap between wrapped lines along the cross axis, in abstract layout units.
    line_spacing: u16 = 0,
    /// Per-child margin attributes, parallel to `children`. Missing entries use zero margin.
    child_attrs: []const WrapChildAttrs = &.{},

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) WrapPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn attrsAt(self: *const WrapPanel, i: usize) WrapChildAttrs {
        return if (i < self.child_attrs.len) self.child_attrs[i] else .{};
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *WrapPanel = @fieldParentPtr("control", c);
        const gap: u16 = switch (self.orientation) {
            .horizontal => self.spacing *| ctx.unit_w,
            .vertical => self.spacing *| ctx.unit_h,
        };
        const line_gap: u16 = switch (self.orientation) {
            .horizontal => self.line_spacing *| ctx.unit_h,
            .vertical => self.line_spacing *| ctx.unit_w,
        };
        const main_limit: u16 = switch (self.orientation) {
            .horizontal => avail.w,
            .vertical => avail.h,
        };

        var total_main: u16 = 0;
        var total_cross: u16 = 0;
        var line_main: u16 = 0;
        var line_cross: u16 = 0;
        var first_on_line = true;
        var lines: u16 = 0; // number of completed lines so far

        for (self.children, 0..) |child, i| {
            const attrs = self.attrsAt(i);
            const mw = attrs.margin.horiz() *| ctx.unit_w;
            const mh = attrs.margin.vert() *| ctx.unit_h;
            const d = child.measure(avail, ctx);
            const outer_main: u16 = switch (self.orientation) {
                .horizontal => d.w +| mw,
                .vertical => d.h +| mh,
            };
            const outer_cross: u16 = switch (self.orientation) {
                .horizontal => d.h +| mh,
                .vertical => d.w +| mw,
            };

            const needed = if (first_on_line) outer_main else line_main +| gap +| outer_main;
            if (!first_on_line and needed > main_limit and main_limit > 0) {
                // Wrap: commit current line.
                total_main = @max(total_main, line_main);
                total_cross +|= line_cross;
                if (lines > 0) total_cross +|= line_gap;
                lines +|= 1;
                line_main = outer_main;
                line_cross = outer_cross;
            } else {
                if (!first_on_line) line_main +|= gap;
                line_main +|= outer_main;
                line_cross = @max(line_cross, outer_cross);
                first_on_line = false;
            }
        }
        // Commit last line.
        total_main = @max(total_main, line_main);
        if (lines > 0) total_cross +|= line_gap;
        total_cross +|= line_cross;

        return switch (self.orientation) {
            .horizontal => .{ .w = total_main, .h = total_cross },
            .vertical => .{ .w = total_cross, .h = total_main },
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *WrapPanel = @fieldParentPtr("control", c);
        // NOTE: LayoutContext not threaded to Arrange; units equal measure-units for cell context.
        const gap: u16 = self.spacing;
        const line_gap: u16 = self.line_spacing;
        const main_limit: u16 = switch (self.orientation) {
            .horizontal => final.w,
            .vertical => final.h,
        };

        // Use fixed-capacity line-break tables (stack allocated).
        const MAX_LINES = 128;
        var line_break: [MAX_LINES]usize = undefined; // index of first child on each line
        var line_cross_px: [MAX_LINES]u16 = undefined;
        var n_lines: usize = 0;

        var line_main: u16 = 0;
        var line_cross: u16 = 0;
        var first_on_line = true;
        var line_start: usize = 0;

        // Pass 1: determine line breaks using cached desired sizes.
        for (self.children, 0..) |child, i| {
            const attrs = self.attrsAt(i);
            const mw = attrs.margin.horiz();
            const mh = attrs.margin.vert();
            const outer_main: u16 = switch (self.orientation) {
                .horizontal => child.desired.w +| mw,
                .vertical => child.desired.h +| mh,
            };
            const outer_cross: u16 = switch (self.orientation) {
                .horizontal => child.desired.h +| mh,
                .vertical => child.desired.w +| mw,
            };

            const needed = if (first_on_line) outer_main else line_main +| gap +| outer_main;
            if (!first_on_line and needed > main_limit and main_limit > 0) {
                if (n_lines < MAX_LINES) {
                    line_break[n_lines] = line_start;
                    line_cross_px[n_lines] = line_cross;
                    n_lines += 1;
                }
                line_start = i;
                line_main = outer_main;
                line_cross = outer_cross;
                first_on_line = false;
            } else {
                if (!first_on_line) line_main +|= gap;
                line_main +|= outer_main;
                line_cross = @max(line_cross, outer_cross);
                first_on_line = false;
            }
        }
        if (n_lines < MAX_LINES) {
            line_break[n_lines] = line_start;
            line_cross_px[n_lines] = line_cross;
            n_lines += 1;
        }

        // Pass 2: place children.
        var cross_cursor: u16 = switch (self.orientation) {
            .horizontal => final.y,
            .vertical => final.x,
        };

        var child_idx: usize = 0;
        for (0..n_lines) |li| {
            const next_line_start = if (li + 1 < n_lines) line_break[li + 1] else self.children.len;
            const lh = line_cross_px[li];
            var main_cursor: u16 = switch (self.orientation) {
                .horizontal => final.x,
                .vertical => final.y,
            };
            var first = true;

            while (child_idx < next_line_start) : (child_idx += 1) {
                const child = self.children[child_idx];
                const attrs = self.attrsAt(child_idx);
                if (!first) main_cursor +|= gap;
                first = false;

                switch (self.orientation) {
                    .horizontal => {
                        const cx = main_cursor +| attrs.margin.left;
                        const cy = cross_cursor +| attrs.margin.top;
                        const cw = child.desired.w;
                        const ch = if (lh > attrs.margin.vert()) lh - attrs.margin.vert() else 0;
                        child.arrange(.{ .x = cx, .y = cy, .w = cw, .h = ch });
                        main_cursor +|= cw +| attrs.margin.horiz();
                    },
                    .vertical => {
                        const cx = cross_cursor +| attrs.margin.left;
                        const cy = main_cursor +| attrs.margin.top;
                        const cw = if (lh > attrs.margin.horiz()) lh - attrs.margin.horiz() else 0;
                        const ch = child.desired.h;
                        child.arrange(.{ .x = cx, .y = cy, .w = cw, .h = ch });
                        main_cursor +|= ch +| attrs.margin.vert();
                    },
                }
            }
            cross_cursor +|= lh;
            if (li + 1 < n_lines) cross_cursor +|= line_gap;
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const WrapPanel = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const WrapPanel = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "WrapPanel: layout-only — no native widget" {
    const wp = WrapPanel.init(&.{});
    try testing.expect(wp.control.vtable.widget == null);
}

test "WrapPanel(horizontal): children that fit on one line are laid out left-to-right" {
    var a = TextBlock.init("ab"); // w=2, h=1
    var b = TextBlock.init("cd"); // w=2, h=1
    var wp = WrapPanel.init(&.{ &a.control, &b.control });
    _ = wp.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    wp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 2), b.control.rect.x);
    try testing.expectEqual(@as(u16, 0), b.control.rect.y);
}

test "WrapPanel(horizontal): wraps to second line when children overflow the width" {
    var a = TextBlock.init("abcd"); // w=4, h=1
    var b = TextBlock.init("efgh"); // w=4, h=1
    var c = TextBlock.init("ij"); // w=2, h=1 — should wrap to next line
    var wp = WrapPanel.init(&.{ &a.control, &b.control, &c.control });
    // Available width = 8 → a(4)+b(4)=8 fits; c(2) wraps.
    _ = wp.control.measure(.{ .w = 8, .h = 10 }, core.layout.cell);
    wp.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 10 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 4), b.control.rect.x);
    try testing.expectEqual(@as(u16, 0), b.control.rect.y);
    // c wraps to the next line.
    try testing.expectEqual(@as(u16, 0), c.control.rect.x);
    try testing.expectEqual(@as(u16, 1), c.control.rect.y); // second line at y=1 (line height=1)
}

test "WrapPanel(horizontal): spacing adds gap between children on the same line" {
    var a = TextBlock.init("a"); // w=1
    var b = TextBlock.init("b"); // w=1
    var wp = WrapPanel.init(&.{ &a.control, &b.control });
    wp.spacing = 2;
    _ = wp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    wp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 3), b.control.rect.x); // 1 + gap=2
}

test "WrapPanel(horizontal): measure desired size = bounding box of all wrapped lines" {
    var a = TextBlock.init("abcd"); // w=4, h=1
    var b = TextBlock.init("efgh"); // w=4, h=1
    var c = TextBlock.init("ij"); // w=2, h=1
    var wp = WrapPanel.init(&.{ &a.control, &b.control, &c.control });
    const d = wp.control.measure(.{ .w = 8, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 8), d.w); // widest line = 8
    try testing.expectEqual(@as(u16, 2), d.h); // two lines, each h=1
}

test "WrapPanel(vertical): wraps to second column when children overflow the height" {
    var a = TextBlock.init("a"); // w=1, h=1
    var b = TextBlock.init("b"); // w=1, h=1
    var c = TextBlock.init("c"); // w=1, h=1
    var wp = WrapPanel.init(&.{ &a.control, &b.control, &c.control });
    wp.orientation = .vertical;
    // Available height = 2 → a(1)+b(1)=2 fits; c(1) wraps to next column.
    _ = wp.control.measure(.{ .w = 10, .h = 2 }, core.layout.cell);
    wp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 2 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 1), b.control.rect.y);
    // c wraps to the next column.
    try testing.expectEqual(@as(u16, 0), c.control.rect.y);
    try testing.expectEqual(@as(u16, 1), c.control.rect.x); // second column at x=1 (col width=1)
}
