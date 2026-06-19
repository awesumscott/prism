//! `PropertyGrid` — a 2-column name/value display grid.
//!
//! Renders caller-owned rows of `{name, value}` pairs: the name column on the left (dimmed with the
//! theme `border` token) and the value column on the right (theme `fg`). A `selected` row index
//! highlights the selected row with the `accent` token.
//!
//! **v1 is read-only**. Inline editing is a follow-on (the selected row would become a focusable
//! TextInput inlay). The control is not currently interactive — `on_key` is null.
//!
//! **Layout**: fixed column split: `name_width` cells for the name column (including one trailing
//! space separator), then `value` fills the remainder. Defaults to `name_width = 12`.
//!
//! **Semantic face**: `role = .group`; each row is logically a `.listitem`, but cell rendering
//! annotates them by position rather than materialising child controls. `widget = null`.
//!
//! **Storage**: the `rows` slice and the strings within are caller-owned and must outlive the
//! control. No copies are made.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

/// A name/value row. Both slices are caller-owned.
pub const PropertyRow = struct {
    name: []const u8,
    value: []const u8,
};

pub const PropertyGrid = struct {
    control: Control,
    /// Caller-owned slice of rows to display. May be updated between frames.
    rows: []const PropertyRow = &.{},
    /// Optional selected-row index; `null` = no selection.
    selected: ?usize = null,
    /// Width of the name column in cell units (includes one trailing separator space). Default 12.
    name_width: u16 = 12,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null: no direct native mapping; read-only composite in v1. `owner_draw` ⇒ the native
        // backend rasterizes the 2-column name/value cell render to pixels rather than leaving it blank.
        .owner_draw = true,
    };

    pub fn init(rows: []const PropertyRow) PropertyGrid {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                // on_key null: read-only in v1; editing is a follow-on
            },
            .rows = rows,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *const PropertyGrid = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        // Height: one row per entry, clamped to available.
        const h: u16 = @min(@as(u16, @intCast(@min(self.rows.len, std.math.maxInt(u16)))), avail.h);
        // Width: name_width + widest value, at least name_width + 1; clamp to avail.
        var max_val_w: u16 = 0;
        for (self.rows) |row| {
            const vw = ctx.textWidth(row.value);
            if (vw > max_val_w) max_val_w = vw;
        }
        const w: u16 = @min(self.name_width +| max_val_w, avail.w);
        return .{ .w = w, .h = h };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const PropertyGrid = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const name_col = s.theme.color(.border); // dim: theme border token (secondary chrome)
        const val_col = s.theme.color(.fg);
        const accent = s.theme.color(.accent);

        for (self.rows, 0..) |row, ri| {
            if (ri >= r.h) break;
            const y = r.y +| @as(u16, @intCast(ri));
            const is_selected = if (self.selected) |sel| ri == sel else false;
            const row_name_col: Color = if (is_selected) accent else name_col;
            const row_val_col: Color = if (is_selected) accent else val_col;

            // Name column: draw up to name_width - 1 chars, then a separator space
            const name_end_x = r.x +| self.name_width;
            const name_clip = @min(name_end_x, end);
            var nx = render.drawText(s, r.x, y, name_clip, row.name, row_name_col);
            // Fill separator space (always draw at least the gap)
            if (nx < name_clip) {
                _ = render.drawText(s, nx, y, name_clip, " ", row_name_col);
                nx += 1;
            }

            // Value column: remainder of the row
            if (name_end_x < end) {
                _ = render.drawText(s, name_end_x, y, end, row.value, row_val_col);
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "PropertyGrid: init, zero rows, no selection" {
    const pg = PropertyGrid.init(&.{});
    try testing.expectEqual(@as(usize, 0), pg.rows.len);
    try testing.expect(pg.selected == null);
    try testing.expectEqual(core.Role.group, pg.control.role);
    try testing.expect(pg.control.vtable.widget == null);
}

test "PropertyGrid: measures height = row count, width = name_width + widest value" {
    const rows = [_]PropertyRow{
        .{ .name = "Alpha", .value = "1" },
        .{ .name = "Beta", .value = "long value" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.name_width = 8;
    const d = pg.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.h);
    // widest value = "long value" (10 cols), name_width = 8 → total 18
    try testing.expectEqual(@as(u16, 18), d.w);
}

test "PropertyGrid: renders name in border color, value in fg color (ascii7)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    const rows = [_]PropertyRow{
        .{ .name = "AB", .value = "XY" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.name_width = 4; // "AB" + 2 padding space + "|" at 3 → value starts at col 4
    _ = pg.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    // Name "AB" in border color at cols 0,1
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // default theme border = green
    // Value "XY" in fg color starting at col 4
    try testing.expectEqualStrings("X", s.at(4, 0).glyph());
    try testing.expectEqualStrings("Y", s.at(5, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(4, 0).fg); // default theme fg = green
}

test "PropertyGrid: selected row uses accent color" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    const rows = [_]PropertyRow{
        .{ .name = "X", .value = "1" },
        .{ .name = "Y", .value = "2" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.name_width = 4;
    pg.selected = 1; // second row selected
    _ = pg.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    // Row 0 (not selected): border color
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg);
    // Row 1 (selected): accent color
    try testing.expectEqual(core.Color.yellow, s.at(0, 1).fg); // default theme accent = yellow
}

test "PropertyGrid: two-column layout with glyphs.force(.ascii7)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    const rows = [_]PropertyRow{
        .{ .name = "Size", .value = "42" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.name_width = 6;
    _ = pg.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    // Name "Size" at cols 0-3
    try testing.expectEqualStrings("S", s.at(0, 0).glyph());
    try testing.expectEqualStrings("i", s.at(1, 0).glyph());
    try testing.expectEqualStrings("z", s.at(2, 0).glyph());
    try testing.expectEqualStrings("e", s.at(3, 0).glyph());
    // Value "42" starts at col 6 (name_width = 6)
    try testing.expectEqualStrings("4", s.at(6, 0).glyph());
    try testing.expectEqualStrings("2", s.at(7, 0).glyph());
}

test "PropertyGrid: zero rows renders nothing (no panic)" {
    var pg = PropertyGrid.init(&.{});
    _ = pg.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s); // must not panic
}

test "PropertyGrid: no children, not focusable" {
    const pg = PropertyGrid.init(&.{});
    try testing.expectEqual(@as(usize, 0), pg.control.vtable.children(&pg.control).len);
    try testing.expect(pg.control.on_key == null);
}
