//! `Grid` — track-sized layout (the WPF `Grid`). Each axis is a list of tracks: `.fixed` (a column
//! count), `.auto` (the max desired size of the children in that track), or `.star` (a weighted share
//! of the space left after fixed+auto). Children are placed by (row, col); `placement` is parallel to
//! `children` (so the tree walk / semantic projection still gets a plain `[]const *Control`).

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

/// A track's size: `.fixed` in **abstract layout units** (scaled by the layout context's `unit_w`/
/// `unit_h`; 1 unit = 1 cell), `.auto` = max child desired, `.star` = a weighted share of the leftover.
pub const Track = union(enum) { fixed: u16, auto, star: u16 };
pub const GridPos = struct { row: u16 = 0, col: u16 = 0 };
pub const MAX_GRID_TRACKS = 16;

pub const Grid = struct {
    control: Control,
    cols: []const Track,
    rows: []const Track,
    children: []const *Control,
    placement: []const GridPos, // placement[i] = the cell of children[i]
    col_px: [MAX_GRID_TRACKS]u16 = [_]u16{0} ** MAX_GRID_TRACKS, // resolved track sizes (measure→arrange)
    row_px: [MAX_GRID_TRACKS]u16 = [_]u16{0} ** MAX_GRID_TRACKS,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(cols: []const Track, rows: []const Track, children: []const *Control, placement: []const GridPos) Grid {
        return .{ .control = .{ .vtable = &vtable }, .cols = cols, .rows = rows, .children = children, .placement = placement };
    }

    /// The max desired extent of the children in track `t` along one axis (for `.auto` resolution).
    fn autoExtent(self: *const Grid, axis_is_col: bool, t: u16) u16 {
        var m: u16 = 0;
        for (self.children, self.placement) |child, p| {
            const in_track = if (axis_is_col) p.col == t else p.row == t;
            if (in_track) m = @max(m, if (axis_is_col) child.desired.w else child.desired.h);
        }
        return m;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Grid = @fieldParentPtr("control", c);
        for (self.children) |child| _ = child.measure(avail, ctx); // cache each child's desired for auto/render
        var w: u16 = 0;
        for (self.cols, 0..) |t, i| {
            self.col_px[i] = switch (t) {
                .fixed => |v| v *| ctx.unit_w, // abstract units → this projection's measure-units
                .auto => self.autoExtent(true, @intCast(i)),
                .star => 0, // resolved against the final width in arrange
            };
            w +|= self.col_px[i];
        }
        var h: u16 = 0;
        for (self.rows, 0..) |t, i| {
            self.row_px[i] = switch (t) {
                .fixed => |v| v *| ctx.unit_h,
                .auto => self.autoExtent(false, @intCast(i)),
                .star => 0,
            };
            h +|= self.row_px[i];
        }
        return .{ .w = @min(w, avail.w), .h = @min(h, avail.h) };
    }

    /// Distribute `space` left over after fixed+auto among the `.star` tracks by weight, writing the
    /// resolved sizes back into `px`. (Equal split of any rounding remainder to the first star tracks.)
    fn resolveStars(tracks: []const Track, px: []u16, total: u16) void {
        var used: u16 = 0;
        var weight: u32 = 0;
        for (tracks, 0..) |t, i| {
            used +|= px[i];
            if (t == .star) weight += t.star;
        }
        if (weight == 0) return;
        const leftover: u16 = if (total > used) total - used else 0;
        for (tracks, 0..) |t, i| {
            if (t != .star) continue;
            const share: u16 = @intCast(@as(u32, leftover) * t.star / weight);
            px[i] = share;
        }
        // hand any rounding remainder to the first star track so the tracks fill `total` exactly
        var assigned: u16 = 0;
        for (tracks, 0..) |t, i| {
            if (t == .star) assigned +|= px[i];
        }
        if (total > used and assigned < (total - used)) {
            for (tracks, 0..) |t, i| {
                if (t == .star) {
                    px[i] +|= (total - used) - assigned;
                    break;
                }
            }
        }
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Grid = @fieldParentPtr("control", c);
        resolveStars(self.cols, self.col_px[0..self.cols.len], final.w);
        resolveStars(self.rows, self.row_px[0..self.rows.len], final.h);
        for (self.children, self.placement) |child, p| {
            if (p.col >= self.cols.len or p.row >= self.rows.len) continue;
            var x = final.x;
            var ci: u16 = 0;
            while (ci < p.col) : (ci += 1) x +|= self.col_px[ci];
            var y = final.y;
            var ri: u16 = 0;
            while (ri < p.row) : (ri += 1) y +|= self.row_px[ri];
            child.arrange(.{ .x = x, .y = y, .w = self.col_px[p.col], .h = self.row_px[p.row] });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Grid = @fieldParentPtr("control", c);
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
    const ctx = core.LayoutContext{ .textWidth = core.layout.cell.textWidth, .unit_w = 2 };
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
