//! `WrapPanel` — flow layout with wrapping (WPF WrapPanel). Children are laid out along the main
//! axis (left-to-right for `horizontal`, top-to-bottom for `vertical`), wrapping to a new line/
//! column when the main axis runs out of room. `spacing` applies between children on the main axis;
//! `line_spacing` applies between wrapped lines. Widget is null — pure layout.

const std = @import("std");
const core = @import("../../core/core.zig");
const panel_attrs = @import("panel_attrs.zig");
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
    /// The layout unit scale the last `measureFn` resolved; `arrangeFn` scales spacing and margins by it so its line
    /// breaks and positions match measure's in a pixel projection. 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) WrapPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn attrsAt(self: *const WrapPanel, i: usize) WrapChildAttrs {
        return panel_attrs.attrsAt(WrapChildAttrs, self.child_attrs, i);
    }

    /// Child `i`'s attributes with its margin in measure units (the abstract `Thickness` times the resolved scale).
    fn scaledAttrsAt(self: *const WrapPanel, i: usize) WrapChildAttrs {
        var a = self.attrsAt(i);
        a.margin = a.margin.scaled(self.unit_w, self.unit_h);
        return a;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *WrapPanel = @fieldParentPtr("control", c);
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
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
            const margin = self.attrsAt(i).margin.scaled(ctx.unit_w, ctx.unit_h);
            const mw = margin.horiz();
            const mh = margin.vert();
            // The child gets what is left of `avail` inside its margin, as StackPanel/Grid give it.
            const d = child.measure(.{ .w = avail.w -| mw, .h = avail.h -| mh }, ctx);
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
        // Arrange has no LayoutContext: spacing and margins are abstract units, scaled by the unit measureFn resolved (as
        // measure scaled them), so both passes break lines at the same children.
        const gap: u16 = switch (self.orientation) {
            .horizontal => self.spacing *| self.unit_w,
            .vertical => self.spacing *| self.unit_h,
        };
        const line_gap: u16 = switch (self.orientation) {
            .horizontal => self.line_spacing *| self.unit_h,
            .vertical => self.line_spacing *| self.unit_w,
        };
        const main_limit: u16 = switch (self.orientation) {
            .horizontal => final.w,
            .vertical => final.h,
        };

        // Line-break table (stack allocated). Cap: 128 lines maximum. When a WrapPanel has more than
        // 128 wrapped lines (rare in practice), overflow is clamped: once the cap is reached, the
        // remaining children are packed onto the LAST line (no further line breaks are inserted). This
        // is a graceful, documented degradation — layout is still correct for the first 127 lines; the
        // 128th line absorbs the tail. Callers that need more than 128 lines should decompose into
        // nested panels or use a virtualized control (e.g. List).
        //
        // The `>256 children` robustness test exercises overflow via child count, but the cap is on
        // LINES, not children: a panel with 512 same-size children that all fit on one line uses 1 line.
        // The line count only exceeds 128 if the number of WRAPPED lines exceeds 128.
        const MAX_LINES: usize = 128;
        var line_break: [MAX_LINES]usize = undefined; // index of first child on each line
        var line_cross_px: [MAX_LINES]u16 = undefined;
        var n_lines: usize = 0;

        var line_main: u16 = 0;
        var line_cross: u16 = 0;
        var first_on_line = true;
        var line_start: usize = 0;
        var cap_reached = false; // once true, no more line breaks are added

        // Pass 1: determine line breaks using cached desired sizes.
        for (self.children, 0..) |child, i| {
            const attrs = self.scaledAttrsAt(i);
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
            if (!first_on_line and needed > main_limit and main_limit > 0 and !cap_reached) {
                // Commit the current line to the break table.
                if (n_lines < MAX_LINES) {
                    line_break[n_lines] = line_start;
                    line_cross_px[n_lines] = line_cross;
                    n_lines += 1;
                }
                // Check whether we've reached the cap (need room for one more entry for the last line).
                if (n_lines >= MAX_LINES - 1) cap_reached = true;
                line_start = i;
                line_main = outer_main;
                line_cross = outer_cross;
                first_on_line = false;
            } else {
                // On the same line (either fits, or cap reached — pack onto current line).
                if (!first_on_line) line_main +|= gap;
                line_main +|= outer_main;
                line_cross = @max(line_cross, outer_cross);
                first_on_line = false;
            }
        }
        // Commit the last line (always room: cap_reached is set at n_lines == MAX_LINES - 1,
        // leaving exactly one slot for this final commit).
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
                const attrs = self.scaledAttrsAt(child_idx);
                if (!first) main_cursor +|= gap;
                first = false;

                switch (self.orientation) {
                    .horizontal => {
                        const cx = main_cursor +| attrs.margin.left;
                        const cy = cross_cursor +| attrs.margin.top;
                        const cw = child.desired.w;
                        const ch = if (lh > attrs.margin.vert()) lh - attrs.margin.vert() else 0;
                        child.arrange(inside(.{ .x = cx, .y = cy, .w = cw, .h = ch }, final));
                        main_cursor +|= cw +| attrs.margin.horiz();
                    },
                    .vertical => {
                        const cx = cross_cursor +| attrs.margin.left;
                        const cy = main_cursor +| attrs.margin.top;
                        const cw = if (lh > attrs.margin.horiz()) lh - attrs.margin.horiz() else 0;
                        const ch = child.desired.h;
                        child.arrange(inside(.{ .x = cx, .y = cy, .w = cw, .h = ch }, final));
                        main_cursor +|= ch +| attrs.margin.vert();
                    },
                }
            }
            cross_cursor +|= lh;
            if (li + 1 < n_lines) cross_cursor +|= line_gap;
        }
    }

    /// `r` cut to `bounds`: a child wider than the panel, or on a line past its bottom, never lands outside it.
    /// A child entirely outside gets an empty rect at the nearest edge.
    fn inside(r: Rect, bounds: Rect) Rect {
        const right = bounds.x +| bounds.w;
        const bottom = bounds.y +| bounds.h;
        const x = @min(r.x, right);
        const y = @min(r.y, bottom);
        return .{ .x = x, .y = y, .w = @min(r.x +| r.w, right) -| x, .h = @min(r.y +| r.h, bottom) -| y };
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
    try testing.expect(wp.control.nativeWidget() == null);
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

// ── overflow / break-table cap tests ────────────────────────────────────────────────────────────

test "WrapPanel: >256 children with wrapping — does not panic or corrupt (graceful clamp)" {
    // 300 children, each 1 wide, viewport 1 wide → each child normally wants its own line
    // (300 lines), which exceeds MAX_LINES=128. The cap clamps: the 128th line absorbs the tail.
    // Key invariant: no panic, and ALL 300 children get arranged (none left at default zero-rect
    // after arrange completes).
    const N = 300;
    var blocks: [N]TextBlock = undefined;
    var kids: [N]*Control = undefined;
    for (&blocks, 0..) |*b, i| {
        b.* = TextBlock.init(if (i % 2 == 0) "A" else "B"); // w=1, h=1
        kids[i] = &b.control;
    }
    var wp = WrapPanel.init(&kids);
    // Measure with width=1 → each child wraps (each is 1 wide, no room for 2 on one line).
    _ = wp.control.measure(.{ .w = 1, .h = 200 }, core.layout.cell);
    // Arrange — must not panic.
    wp.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 200 });
    // Every child was arranged (none left at a stale rect) and none lies outside the panel: the tail the line cap
    // packs past the 1-wide panel is cut to an empty rect at its edge.
    for (&blocks) |*b| {
        try testing.expectEqual(@as(u16, 1), b.control.desired.w);
        try testing.expectEqual(@as(u16, 1), b.control.desired.h);
        const r = b.control.rect;
        try testing.expect(r.x +| r.w <= 1 and r.y +| r.h <= 200);
    }
    try testing.expectEqual(@as(u16, 1), blocks[0].control.rect.w);
    try testing.expectEqual(@as(u16, 1), blocks[0].control.rect.h);
}

test "WrapPanel: >256 children on a SINGLE line (wide viewport) — no wrap, no cap issue" {
    // 300 single-char children on one wide line. n_lines = 1 always; the cap is irrelevant.
    // This verifies that a large child count with no wrapping works correctly.
    const N = 300;
    var blocks: [N]TextBlock = undefined;
    var kids: [N]*Control = undefined;
    for (&blocks, 0..) |*b, i| {
        b.* = TextBlock.init(if (i % 2 == 0) "A" else "B");
        kids[i] = &b.control;
    }
    var wp = WrapPanel.init(&kids);
    _ = wp.control.measure(.{ .w = 2000, .h = 10 }, core.layout.cell);
    wp.control.arrange(.{ .x = 0, .y = 0, .w = 2000, .h = 10 });
    // All 300 children should be on row 0, laid out left-to-right.
    for (&blocks, 0..) |*b, i| {
        try testing.expectEqual(@as(u16, @intCast(i)), b.control.rect.x);
        try testing.expectEqual(@as(u16, 0), b.control.rect.y);
    }
}

// ── units: arrange scales spacing and margins as measure does (01M8X8EN3 review) ──────────────────
test "WrapPanel: spacing and margins are scaled in arrange as in measure (cell and pixel unit)" {
    const units = [_][2]u16{ .{ 1, 1 }, .{ 8, 16 } };
    for (units) |u| {
        var a = TextBlock.init("A");
        var b = TextBlock.init("B");
        const attrs = [_]WrapChildAttrs{ .{ .margin = .{ .left = 1 } }, .{ .margin = .{ .left = 1, .top = 1 } } };
        var wp = WrapPanel.init(&.{ &a.control, &b.control });
        wp.spacing = 1;
        wp.child_attrs = &attrs;
        var ctx = core.layout.cell;
        ctx.unit_w = u[0];
        ctx.unit_h = u[1];
        const d = wp.control.measure(.{ .w = 400, .h = 400 }, ctx);
        wp.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
        try testing.expectEqual(1 * u[0], a.control.rect.x);
        try testing.expectEqual(a.control.rect.x + a.control.rect.w + 1 * u[0] + 1 * u[0], b.control.rect.x); // gap + margin
        try testing.expectEqual(1 * u[1], b.control.rect.y);
        try testing.expectEqual(d.w, b.control.rect.x + b.control.rect.w); // one line, ending at measure's width
    }
}

// ── 01M970B8F: children stay inside the panel; measure honors the child margin ────────────────────
test "WrapPanel: a child wider than the panel, and lines past its height, are cut to the panel" {
    var a = TextBlock.init("abcdefghij"); // 10 wide
    var b = TextBlock.init("kl");
    var c = TextBlock.init("mn");
    var wp = WrapPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = wp.control.measure(.{ .w = 6, .h = 2 }, core.layout.cell);
    wp.control.arrange(.{ .x = 2, .y = 1, .w = 6, .h = 2 });
    const bounds = Rect{ .x = 2, .y = 1, .w = 6, .h = 2 };
    const kids = [_]*Control{ &a.control, &b.control, &c.control };
    for (kids) |k| {
        const r = k.rect;
        try testing.expect(r.x >= bounds.x and r.x +| r.w <= bounds.x + bounds.w);
        try testing.expect(r.y >= bounds.y and r.y +| r.h <= bounds.y + bounds.h);
    }
    try testing.expectEqual(@as(u16, 6), a.control.rect.w); // cut, not 10
    // three lines were needed (10 / 2 / 2 in a 6-wide panel gives 2 lines of 1 row each here); the one past h=2 is empty
    var d = TextBlock.init("xxxxxx");
    var e = TextBlock.init("yyyyyy");
    var f = TextBlock.init("zzzzzz");
    var wp2 = WrapPanel.init(&.{ &d.control, &e.control, &f.control });
    _ = wp2.control.measure(.{ .w = 6, .h = 2 }, core.layout.cell);
    wp2.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 2 });
    try testing.expectEqual(@as(u16, 0), f.control.rect.h); // empty, at the panel's bottom edge
    try testing.expectEqual(@as(u16, 2), f.control.rect.y);
}

test "WrapPanel: measure gives a child the avail left inside its margin" {
    var a = TextBlock.init("abcdefgh"); // 8 wide if it fits
    a.wrap = true;
    const attrs = [_]WrapChildAttrs{.{ .margin = .{ .left = 2, .right = 2 } }};
    var wp = WrapPanel.init(&.{&a.control});
    wp.child_attrs = &attrs;
    _ = wp.control.measure(.{ .w = 6, .h = 10 }, core.layout.cell);
    try testing.expect(a.control.desired.w <= 2); // 6 - 4 margin
}
