//! `UniformGrid` — N children in equal-sized cells arranged row-major (WPF UniformGrid). When one
//! of `rows`/`cols` is zero it is auto-derived from the child count (like WPF: `rows = ceil(n/cols)`
//! or `cols = ceil(n/rows)`; when both are zero: `cols = ceil(sqrt(n))`, `rows = ceil(n/cols)`).
//! All cells share the same size; children fill their cell. Widget is null — pure layout.
//!
//! Desired size (WPF): the largest child's outer size (desired + margin) per axis, times the row/column
//! count, plus the gaps. It is NOT the offered space, so a UniformGrid in a ScrollViewer reports its content.
//! Arrange divides the final rect equally; a child with no cell (more children than rows x cols) is arranged
//! to an empty rect at the panel's far corner.

const std = @import("std");
const core = @import("../../core/core.zig");
const panel_attrs = @import("panel_attrs.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Thickness = core.Thickness;
const Surface = core.Surface;

/// Per-child layout attributes for `UniformGrid`.
pub const UniformGridChildAttrs = struct {
    margin: Thickness = Thickness.zero,
};

pub const UniformGrid = struct {
    control: Control,
    children: []const *Control,
    /// Number of rows (0 = auto-derive from child count + cols).
    rows: u16 = 0,
    /// Number of columns (0 = auto-derive from child count + rows).
    cols: u16 = 0,
    /// Gap between columns in abstract layout units.
    spacing_col: u16 = 0,
    /// Gap between rows in abstract layout units.
    spacing_row: u16 = 0,
    /// The layout unit scale the last `measureFn` resolved; `arrangeFn` scales the gaps and margins by it so the two
    /// passes agree in a pixel projection. 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,
    /// Per-child margin attributes, parallel to `children`. Missing entries use zero margin.
    child_attrs: []const UniformGridChildAttrs = &.{},

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) UniformGrid {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn attrsAt(self: *const UniformGrid, i: usize) UniformGridChildAttrs {
        return panel_attrs.attrsAt(UniformGridChildAttrs, self.child_attrs, i);
    }

    /// Derive the effective rows/cols from the child count and the configured rows/cols values.
    pub fn effectiveGrid(self: *const UniformGrid) struct { rows: u16, cols: u16 } {
        const n: u16 = @intCast(@min(self.children.len, std.math.maxInt(u16)));
        if (n == 0) return .{ .rows = 1, .cols = 1 };
        if (self.rows != 0 and self.cols != 0) return .{ .rows = self.rows, .cols = self.cols };
        if (self.cols != 0) {
            const r: u16 = @intCast(@divCeil(@as(u32, n), self.cols));
            return .{ .rows = if (r == 0) 1 else r, .cols = self.cols };
        }
        if (self.rows != 0) {
            const c: u16 = @intCast(@divCeil(@as(u32, n), self.rows));
            return .{ .rows = self.rows, .cols = if (c == 0) 1 else c };
        }
        // Both zero: pick cols = ceil(sqrt(n)).
        var c: u16 = 1;
        while (@as(u32, c) * c < n) c +|= 1;
        const r: u16 = @intCast(@divCeil(@as(u32, n), c));
        return .{ .rows = r, .cols = c };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *UniformGrid = @fieldParentPtr("control", c);
        const g = self.effectiveGrid();
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
        const gap_col = self.spacing_col *| ctx.unit_w;
        const gap_row = self.spacing_row *| ctx.unit_h;
        const total_gap_col: u16 = if (g.cols > 1) gap_col *| (g.cols - 1) else 0;
        const total_gap_row: u16 = if (g.rows > 1) gap_row *| (g.rows - 1) else 0;
        const cell_w: u16 = if (avail.w > total_gap_col) (avail.w - total_gap_col) / g.cols else 0;
        const cell_h: u16 = if (avail.h > total_gap_row) (avail.h - total_gap_row) / g.rows else 0;
        // Measure each child at the cell it would get from `avail` (minus its margin) and take the largest
        // outer desired size per axis: that is the cell size this panel asks for (WPF's UniformGrid), so the
        // panel reports what its children need, not the space it was offered.
        var want_w: u16 = 0;
        var want_h: u16 = 0;
        for (self.children, 0..) |child, i| {
            const margin = self.attrsAt(i).margin.scaled(ctx.unit_w, ctx.unit_h);
            const child_avail = Size{
                .w = cell_w -| margin.horiz(),
                .h = cell_h -| margin.vert(),
            };
            const d = child.measure(child_avail, ctx);
            want_w = @max(want_w, d.w +| margin.horiz());
            want_h = @max(want_h, d.h +| margin.vert());
        }
        return .{
            .w = want_w *| g.cols +| total_gap_col,
            .h = want_h *| g.rows +| total_gap_row,
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *UniformGrid = @fieldParentPtr("control", c);
        // Arrange has no LayoutContext: gaps and margins are abstract units, scaled by the unit measureFn resolved.
        const g = self.effectiveGrid();
        const gap_col: u16 = self.spacing_col *| self.unit_w;
        const gap_row: u16 = self.spacing_row *| self.unit_h;
        const total_gap_col: u16 = if (g.cols > 1) gap_col *| (g.cols - 1) else 0;
        const total_gap_row: u16 = if (g.rows > 1) gap_row *| (g.rows - 1) else 0;
        const cell_w: u16 = if (final.w > total_gap_col) (final.w - total_gap_col) / g.cols else 0;
        const cell_h: u16 = if (final.h > total_gap_row) (final.h - total_gap_row) / g.rows else 0;
        for (self.children, 0..) |child, i| {
            const row: u32 = @intCast(i / g.cols);
            const col: u16 = @intCast(i % g.cols);
            if (row >= g.rows) {
                // More children than cells (explicit rows x cols): empty rect at the panel's edge, not last frame's.
                child.arrange(.{ .x = final.x +| final.w, .y = final.y +| final.h, .w = 0, .h = 0 });
                continue;
            }
            const margin = self.attrsAt(i).margin.scaled(self.unit_w, self.unit_h);
            const cell_x = final.x +| col *| (cell_w +| gap_col);
            const cell_y = final.y +| @as(u16, @intCast(row)) *| (cell_h +| gap_row);
            child.arrange(.{
                .x = cell_x +| margin.left,
                .y = cell_y +| margin.top,
                .w = cell_w -| margin.horiz(),
                .h = cell_h -| margin.vert(),
            });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const UniformGrid = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const UniformGrid = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "UniformGrid: layout-only — no native widget" {
    const ug = UniformGrid.init(&.{});
    try testing.expect(ug.control.nativeWidget() == null);
}

test "UniformGrid: explicit 2x2 splits space into equal cells" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var c = TextBlock.init("C");
    var d = TextBlock.init("D");
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control, &d.control });
    ug.rows = 2;
    ug.cols = 2;
    _ = ug.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    ug.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // cell_w=10, cell_h=5, no gaps
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 10), a.control.rect.w);
    try testing.expectEqual(@as(u16, 5), a.control.rect.h);
    try testing.expectEqual(@as(u16, 10), b.control.rect.x); // col 1
    try testing.expectEqual(@as(u16, 0), b.control.rect.y);
    try testing.expectEqual(@as(u16, 0), c.control.rect.x); // row 1, col 0
    try testing.expectEqual(@as(u16, 5), c.control.rect.y);
    try testing.expectEqual(@as(u16, 10), d.control.rect.x); // row 1, col 1
    try testing.expectEqual(@as(u16, 5), d.control.rect.y);
}

test "UniformGrid: auto-derive rows from child count and explicit cols" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var c = TextBlock.init("C");
    // cols=2, rows=0 → rows=ceil(3/2)=2
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control });
    ug.cols = 2;
    _ = ug.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    ug.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // cell_w=10, cell_h=5 (2 rows×2 cols in 20×10)
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 10), b.control.rect.x);
    try testing.expectEqual(@as(u16, 0), b.control.rect.y);
    try testing.expectEqual(@as(u16, 0), c.control.rect.x);
    try testing.expectEqual(@as(u16, 5), c.control.rect.y); // row 1
}

test "UniformGrid: auto-derive cols from child count and explicit rows" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var c = TextBlock.init("C");
    // rows=1, cols=0 → cols=ceil(3/1)=3
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control });
    ug.rows = 1;
    _ = ug.control.measure(.{ .w = 30, .h = 5 }, core.layout.cell);
    ug.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 5 });
    // cell_w=10, one row
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 10), b.control.rect.x);
    try testing.expectEqual(@as(u16, 20), c.control.rect.x);
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
}

test "UniformGrid: spacing_col and spacing_row insert gaps between cells" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var c = TextBlock.init("C");
    var d = TextBlock.init("D");
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control, &d.control });
    ug.rows = 2;
    ug.cols = 2;
    ug.spacing_col = 2;
    ug.spacing_row = 1;
    // avail 22×11: total_gap_col=2, total_gap_row=1 → cell_w=(22-2)/2=10, cell_h=(11-1)/2=5
    _ = ug.control.measure(.{ .w = 22, .h = 11 }, core.layout.cell);
    ug.control.arrange(.{ .x = 0, .y = 0, .w = 22, .h = 11 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 12), b.control.rect.x); // cell_w=10 + gap=2
    try testing.expectEqual(@as(u16, 6), c.control.rect.y); // row1: cell_h=5 + gap=1
    try testing.expectEqual(@as(u16, 12), d.control.rect.x);
    try testing.expectEqual(@as(u16, 6), d.control.rect.y);
}

test "UniformGrid: both rows and cols zero → auto square-ish grid" {
    // 4 children → cols=ceil(sqrt(4))=2, rows=ceil(4/2)=2
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var c = TextBlock.init("C");
    var d = TextBlock.init("D");
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control, &d.control });
    const g = ug.effectiveGrid();
    try testing.expectEqual(@as(u16, 2), g.rows);
    try testing.expectEqual(@as(u16, 2), g.cols);
}

// ── units: arrange scales gaps and margins as measure does (01M8X8EN3 review) ─────────────────────
test "UniformGrid: the gap and a child margin are scaled in arrange as in measure (cell and pixel unit)" {
    const units = [_][2]u16{ .{ 1, 1 }, .{ 8, 16 } };
    for (units) |u| {
        var a = TextBlock.init("A");
        var b = TextBlock.init("B");
        const attrs = [_]UniformGridChildAttrs{ .{}, .{ .margin = .{ .left = 1, .top = 1 } } };
        var ug = UniformGrid.init(&.{ &a.control, &b.control });
        ug.cols = 2;
        ug.rows = 1;
        ug.spacing_col = 1;
        ug.child_attrs = &attrs;
        var ctx = core.layout.cell;
        ctx.unit_w = u[0];
        ctx.unit_h = u[1];
        const avail_w: u16 = 41 * u[0];
        _ = ug.control.measure(.{ .w = avail_w, .h = 10 * u[1] }, ctx);
        ug.control.arrange(.{ .x = 0, .y = 0, .w = avail_w, .h = 10 * u[1] });
        const cell_w = (avail_w - 1 * u[0]) / 2; // measure's cell: the scaled gap taken out first
        try testing.expectEqual(cell_w, a.control.rect.w);
        try testing.expectEqual(cell_w + 1 * u[0] + 1 * u[0], b.control.rect.x); // cell 1 + scaled gap + scaled margin
        try testing.expectEqual(1 * u[1], b.control.rect.y);
    }
}

// ── 01M970B8F: overflow children, desired size ────────────────────────────────────────────────────
test "UniformGrid: arrange with room for fewer cells: the children with no cell get an empty rect" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var ug = UniformGrid.init(&.{ &a.control, &b.control });
    ug.cols = 1;
    ug.rows = 2;
    _ = ug.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    ug.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    try testing.expect(b.control.rect.w > 0 and b.control.rect.h > 0);
    ug.rows = 1; // one cell now: b has none
    ug.control.invalidate(.arrange);
    ug.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    try testing.expect(a.control.rect.w > 0);
    try testing.expect(b.control.rect.w == 0 and b.control.rect.h == 0);
}

test "UniformGrid: desired size is the largest child per cell times the count, not the offered space" {
    var a = TextBlock.init("AAAA"); // 4 wide
    var b = TextBlock.init("B");
    var c = TextBlock.init("CC");
    var d = TextBlock.init("D");
    const attrs = [_]UniformGridChildAttrs{ .{}, .{}, .{ .margin = .{ .left = 1, .right = 1 } }, .{} };
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control, &d.control });
    ug.cols = 2;
    ug.rows = 2;
    ug.spacing_col = 1;
    ug.child_attrs = &attrs;
    const sz = ug.control.measure(.{ .w = 200, .h = 100 }, core.layout.cell);
    // widest outer child: AAAA = 4 (CC + margin = 4); cell 4 x 2 cols + 1 gap = 9; every row 1 high x 2 rows
    try testing.expectEqual(@as(u16, 9), sz.w);
    try testing.expectEqual(@as(u16, 2), sz.h);
}

test "UniformGrid: inside a ScrollViewer it reports its children's extent, not the 65535 it was offered" {
    const ScrollViewer = @import("../scroll_viewer.zig").ScrollViewer;
    var a = TextBlock.init("AA");
    var b = TextBlock.init("BB");
    var c = TextBlock.init("CC");
    var d = TextBlock.init("DD");
    var ug = UniformGrid.init(&.{ &a.control, &b.control, &c.control, &d.control });
    ug.cols = 2;
    var sv = ScrollViewer.init(testing.allocator, &ug.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), sv.child_w);
    try testing.expectEqual(@as(u16, 2), sv.child_h);
}
