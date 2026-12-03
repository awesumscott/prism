//! `Grid` — track-sized layout (the WPF `Grid`). Each axis is a list of tracks: `.fixed` (a column
//! count), `.auto` (the max desired size of the children in that track), or `.star` (a weighted share
//! of the space left after fixed+auto). Children are placed by (row, col); `placement` is parallel to
//! `children` (so the tree walk / semantic projection still gets a plain `[]const *Control`).

const std = @import("std");
const core = @import("../../core/core.zig");
const panel_attrs = @import("panel_attrs.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Thickness = core.Thickness;
const Surface = core.Surface;

/// A track's size: `.fixed` in **abstract layout units** (scaled by the layout context's `unit_w`/
/// `unit_h`; 1 unit = 1 cell), `.auto` = max child desired, `.star` = a weighted share of the leftover.
pub const Track = union(enum) { fixed: u16, auto, star: u16 };
pub const GridPos = struct { row: u16 = 0, col: u16 = 0 };
pub const MAX_GRID_TRACKS = 16;

/// Per-child layout attributes for `Grid`, parallel to `children`. Only margin is relevant here —
/// track sizes already define the cell bounds, so alignment would be a separate future concern.
pub const GridChildAttrs = struct {
    /// Per-side margin applied inside the child's grid cell, in abstract layout units.
    margin: Thickness = Thickness.zero,
};

pub const Grid = struct {
    control: Control,
    cols: []const Track,
    rows: []const Track,
    children: []const *Control,
    placement: []const GridPos, // placement[i] = the cell of children[i]
    col_px: [MAX_GRID_TRACKS]u16 = @splat(0), // resolved track sizes (measure→arrange)
    row_px: [MAX_GRID_TRACKS]u16 = @splat(0),
    /// Inter-column gap in abstract layout units (gap between adjacent columns, not before the first
    /// or after the last). Scaled by `LayoutContext.unit_w`. `null` (default) seeds from
    /// `theme.density.gap`. An explicit value (including 0) always wins.
    spacing_col: ?u16 = null,
    /// Inter-row gap in abstract layout units. Scaled by `LayoutContext.unit_h`. `null` (default)
    /// seeds from `theme.density.gap`. An explicit value (including 0) always wins.
    spacing_row: ?u16 = null,
    /// Resolved gaps (set once per measureFn; arrangeFn reads these since Arrange has no ctx).
    spacing_col_resolved: u16 = 0,
    spacing_row_resolved: u16 = 0,
    /// The layout unit scale the last `measureFn` resolved; `arrangeFn` scales the gaps and margins by it so the two
    /// passes agree in a pixel projection. 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,
    /// Theme pointer for density resolution when spacing fields are null. Defaults to the built-in
    /// default theme (density 0/0). Set to `s.theme` before measure for density to flow through.
    theme: *const core.Theme = core.default_theme,
    /// Per-child margin attributes, parallel to `children`. Missing entries use zero margin.
    child_attrs: []const GridChildAttrs = &.{},

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(cols: []const Track, rows: []const Track, children: []const *Control, placement: []const GridPos) Grid {
        return .{ .control = .{ .vtable = &vtable }, .cols = cols, .rows = rows, .children = children, .placement = placement };
    }

    fn attrsAt(self: *const Grid, i: usize) GridChildAttrs {
        return panel_attrs.attrsAt(GridChildAttrs, self.child_attrs, i);
    }

    /// The max desired extent of the children in track `t` along one axis (for `.auto` resolution).
    fn autoExtent(self: *const Grid, axis_is_col: bool, t: u16, ctx: core.LayoutContext) u16 {
        var m: u16 = 0;
        for (self.children, self.placement, 0..) |child, p, i| {
            const in_track = if (axis_is_col) p.col == t else p.row == t;
            if (!in_track) continue;
            const attrs = self.attrsAt(i);
            const margin_w = attrs.margin.horiz() *| ctx.unit_w;
            const margin_h = attrs.margin.vert() *| ctx.unit_h;
            const extent = if (axis_is_col) child.desired.w +| margin_w else child.desired.h +| margin_h;
            m = @max(m, extent);
        }
        return m;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Grid = @fieldParentPtr("control", c);
        for (self.children) |child| _ = child.measure(avail, ctx); // cache desired for auto/render
        // Resolve spacing: explicit value wins; null falls back to theme.density.gap.
        const sc_abs: u16 = self.spacing_col orelse self.theme.density.gap;
        const sr_abs: u16 = self.spacing_row orelse self.theme.density.gap;
        self.spacing_col_resolved = sc_abs;
        self.spacing_row_resolved = sr_abs;
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
        const gap_col = sc_abs *| ctx.unit_w;
        const gap_row = sr_abs *| ctx.unit_h;
        var w: u16 = 0;
        for (self.cols, 0..) |t, i| {
            self.col_px[i] = switch (t) {
                .fixed => |v| v *| ctx.unit_w,
                .auto => self.autoExtent(true, @intCast(i), ctx),
                .star => 0,
            };
            w +|= self.col_px[i];
        }
        // Add inter-column gap cost to the total width.
        if (self.cols.len > 1) w +|= gap_col *| @as(u16, @intCast(self.cols.len - 1));
        var h: u16 = 0;
        for (self.rows, 0..) |t, i| {
            self.row_px[i] = switch (t) {
                .fixed => |v| v *| ctx.unit_h,
                .auto => self.autoExtent(false, @intCast(i), ctx),
                .star => 0,
            };
            h +|= self.row_px[i];
        }
        if (self.rows.len > 1) h +|= gap_row *| @as(u16, @intCast(self.rows.len - 1));
        return .{ .w = @min(w, avail.w), .h = @min(h, avail.h) };
    }

    /// Distribute the space left after fixed+auto (and gap) among the `.star` tracks by weight.
    fn resolveStars(tracks: []const Track, px: []u16, total: u16, gap: u16) void {
        var used: u16 = 0;
        var weight: u32 = 0;
        for (tracks, 0..) |t, i| {
            used +|= px[i];
            if (t == .star) weight += t.star;
        }
        // Total gap space consumed between ALL tracks (N-1 gaps for N tracks).
        const total_gap: u16 = if (tracks.len > 1) gap *| @as(u16, @intCast(tracks.len - 1)) else 0;
        if (weight == 0) return;
        const leftover: u16 = if (total > used +| total_gap) total - used - total_gap else 0;
        for (tracks, 0..) |t, i| {
            if (t != .star) continue;
            const share: u16 = @intCast(@as(u32, leftover) * t.star / weight);
            px[i] = share;
        }
        // Hand any rounding remainder to the first star track so the tracks fill `total` exactly.
        var assigned: u16 = 0;
        for (tracks, 0..) |t, i| {
            if (t == .star) assigned +|= px[i];
        }
        const target = if (total > used +| total_gap) total - used - total_gap else 0;
        if (assigned < target) {
            for (tracks, 0..) |t, i| {
                if (t == .star) {
                    px[i] +|= target - assigned;
                    break;
                }
            }
        }
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Grid = @fieldParentPtr("control", c);
        // Arrange has no LayoutContext: the gaps (`spacing_*_resolved`, abstract units) and margins are scaled by the unit
        // measureFn resolved, as measure scaled them, so the tracks and gaps tile the same extent in both passes.
        const gap_col = self.spacing_col_resolved *| self.unit_w;
        const gap_row = self.spacing_row_resolved *| self.unit_h;
        resolveStars(self.cols, self.col_px[0..self.cols.len], final.w, gap_col);
        resolveStars(self.rows, self.row_px[0..self.rows.len], final.h, gap_row);
        for (self.children, self.placement, 0..) |child, p, i| {
            if (p.col >= self.cols.len or p.row >= self.rows.len) continue;
            // Walk tracks to find cell origin, accounting for inter-track gaps.
            var x = final.x;
            var ci: u16 = 0;
            while (ci < p.col) : (ci += 1) x +|= self.col_px[ci] +| gap_col;
            var y = final.y;
            var ri: u16 = 0;
            while (ri < p.row) : (ri += 1) y +|= self.row_px[ri] +| gap_row;
            // Apply per-child margin inside the cell.
            const attrs = self.attrsAt(i);
            const mx = attrs.margin.left *| self.unit_w;
            const my = attrs.margin.top *| self.unit_h;
            const mw = attrs.margin.horiz() *| self.unit_w;
            const mh = attrs.margin.vert() *| self.unit_h;
            const cw = self.col_px[p.col];
            const ch = self.row_px[p.row];
            child.arrange(.{
                .x = x +| mx,
                .y = y +| my,
                .w = if (cw > mw) cw - mw else 0,
                .h = if (ch > mh) ch - mh else 0,
            });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Grid = @fieldParentPtr("control", c);
        // Fill the panel's background before children (the `theme.bg` consumer for a region root).
        if (c.rect.w > 0 and c.rect.h > 0) s.theme.fillBackground(s, c.rect);
        for (self.children) |child| child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Grid = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "Grid: fixed + star columns resolve; children land in their cells" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .fixed = 10 }, .{ .star = 1 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    _ = g.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x); // col0 at x=0
    try testing.expectEqual(@as(u16, 10), a.control.rect.w); // fixed 10
    try testing.expectEqual(@as(u16, 10), b.control.rect.x); // col1 starts after the fixed col
    try testing.expectEqual(@as(u16, 30), b.control.rect.w); // the star column takes the remaining 30
}

test "Grid: a fixed track is in abstract units, scaled by the layout context" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .fixed = 10 }, .{ .star = 1 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    // a context where one abstract unit is 2 measure-units wide (e.g. a pixel projection)
    const ctx = core.LayoutContext{ .textWidthFn = core.layout.cell.textWidthFn, .unit_w = 2 };
    _ = g.control.measure(.{ .w = 60, .h = 5 }, ctx);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 60, .h = 5 });
    try testing.expectEqual(@as(u16, 20), a.control.rect.w); // fixed 10 units × unit_w 2 = 20
    try testing.expectEqual(@as(u16, 40), b.control.rect.w); // star takes the remaining 40
}

test "Grid: two star columns split the space by weight" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .star = 1 }, .{ .star = 3 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    _ = g.control.measure(.{ .w = 40, .h = 2 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 2 });
    try testing.expectEqual(@as(u16, 10), a.control.rect.w); // 1/4 of 40
    try testing.expectEqual(@as(u16, 30), b.control.rect.w); // 3/4 of 40
}

// ── spacing tests ────────────────────────────────────────────────────────────────────────────────

test "Grid: spacing_col inserts gaps between columns in arranged rects" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .fixed = 5 }, .{ .fixed = 5 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.spacing_col = 2;
    _ = g.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x); // col0 at x=0
    try testing.expectEqual(@as(u16, 7), b.control.rect.x); // col0_w=5 + gap=2
}

test "Grid: spacing_row inserts gaps between rows in arranged rects" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{.auto};
    const rows = [_]Track{ .{ .fixed = 3 }, .{ .fixed = 3 } };
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 1, .col = 0 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.spacing_row = 2;
    _ = g.control.measure(.{ .w = 20, .h = 40 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 40 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y); // row0 at y=0
    try testing.expectEqual(@as(u16, 5), b.control.rect.y); // row0_h=3 + gap=2
}

test "Grid: star columns account for column gap space" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .star = 1 }, .{ .star = 1 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.spacing_col = 2;
    _ = g.control.measure(.{ .w = 22, .h = 5 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 22, .h = 5 });
    // total=22, gap=2 → star pool=20, each star col gets 10
    try testing.expectEqual(@as(u16, 10), a.control.rect.w);
    try testing.expectEqual(@as(u16, 12), b.control.rect.x); // 10 + gap=2
    try testing.expectEqual(@as(u16, 10), b.control.rect.w);
}

// ── Grid margin tests ────────────────────────────────────────────────────────────────────────────

test "Grid: per-child margin insets child within its cell" {
    var a = TextBlock.init("A");
    const cols = [_]Track{.{ .fixed = 10 }};
    const rows = [_]Track{.{ .fixed = 5 }};
    const kids = [_]*Control{&a.control};
    const place = [_]GridPos{.{ .col = 0, .row = 0 }};
    const child_attrs = [_]GridChildAttrs{.{
        .margin = .{ .left = 1, .top = 1, .right = 2, .bottom = 1 },
    }};
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.child_attrs = &child_attrs;
    _ = g.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 20 });
    // cell is 10×5; margin left=1,top=1,right=2,bottom=1 → child at x=1,y=1, w=7,h=3
    try testing.expectEqual(@as(u16, 1), a.control.rect.x);
    try testing.expectEqual(@as(u16, 1), a.control.rect.y);
    try testing.expectEqual(@as(u16, 7), a.control.rect.w); // 10 - 1 - 2 = 7
    try testing.expectEqual(@as(u16, 3), a.control.rect.h); // 5 - 1 - 1 = 3
}

// ── density seeding tests ────────────────────────────────────────────────────────────────────────

const grid_dense_theme = core.Theme{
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

test "Grid: null spacing_col seeds gap from theme.density.gap" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .fixed = 5 }, .{ .fixed = 5 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.theme = &grid_dense_theme; // density.gap = 1
    // spacing_col is null ⇒ seeded to 1
    _ = g.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x); // col0 at x=0
    try testing.expectEqual(@as(u16, 6), b.control.rect.x); // col0_w=5 + gap=1
}

test "Grid: null spacing_row seeds gap from theme.density.gap" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{.auto};
    const rows = [_]Track{ .{ .fixed = 3 }, .{ .fixed = 3 } };
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 1, .col = 0 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.theme = &grid_dense_theme; // density.gap = 1
    _ = g.control.measure(.{ .w = 20, .h = 40 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 40 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y); // row0 at y=0
    try testing.expectEqual(@as(u16, 4), b.control.rect.y); // row0_h=3 + gap=1
}

test "Grid: explicit spacing_col=0 wins over theme density (non-breaking)" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .fixed = 5 }, .{ .fixed = 5 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    g.theme = &grid_dense_theme; // density.gap = 1
    g.spacing_col = 0; // explicit wins: no gap
    _ = g.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    try testing.expectEqual(@as(u16, 5), b.control.rect.x); // col0_w=5 + gap=0
}

// ── fillBackground test ──────────────────────────────────────────────────────────────────────────

const grid_blue_theme = core.Theme{
    .bg = .blue,
    .fg = .white,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .white,
    .bevel_light = .white,
    .bevel_dark = .black,
};

test "Grid: render fills background with surface theme.bg before children" {
    var a = TextBlock.init("A");
    const cols = [_]Track{.{ .fixed = 5 }};
    const rows = [_]Track{.{ .fixed = 3 }};
    const kids = [_]*Control{&a.control};
    const place = [_]GridPos{.{ .col = 0, .row = 0 }};
    var g = Grid.init(&cols, &rows, &kids, &place);
    _ = g.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    g.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 3 });
    var s = try Surface.init(testing.allocator, 5, 3);
    defer s.deinit(testing.allocator);
    s.theme = &grid_blue_theme;
    g.control.render(&s);
    // Row 1 is background (text only at row 0, col 0); should carry bg = .blue
    try testing.expectEqual(core.Color.blue, s.at(1, 1).bg);
    try testing.expectEqual(core.Color.blue, s.at(4, 2).bg);
}

// ── units: arrange scales gaps and margins as measure does (01M8X8EN3 review) ─────────────────────
test "Grid: the column gap and a child margin are scaled in arrange as in measure (cell and pixel unit)" {
    const units = [_][2]u16{ .{ 1, 1 }, .{ 8, 16 } };
    for (units) |u| {
        var a = TextBlock.init("AA");
        var b = TextBlock.init("B");
        const cols = [_]Track{ .auto, .auto };
        const rows = [_]Track{.auto};
        const kids = [_]*Control{ &a.control, &b.control };
        const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
        const attrs = [_]GridChildAttrs{ .{}, .{ .margin = .{ .left = 1, .top = 1 } } };
        var g = Grid.init(&cols, &rows, &kids, &place);
        g.spacing_col = 1;
        g.spacing_row = 0;
        g.child_attrs = &attrs;
        var ctx = core.layout.cell;
        ctx.unit_w = u[0];
        ctx.unit_h = u[1];
        const d = g.control.measure(.{ .w = 400, .h = 400 }, ctx);
        g.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
        // col 1 starts after col 0 and one scaled gap; b sits one scaled margin inside it
        try testing.expectEqual(a.control.rect.w + 1 * u[0] + 1 * u[0], b.control.rect.x);
        try testing.expectEqual(1 * u[1], b.control.rect.y);
        // b's cell ends at the grid's measured right edge
        try testing.expectEqual(d.w, b.control.rect.x + b.control.rect.w);
    }
}
