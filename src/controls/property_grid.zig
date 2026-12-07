//! `PropertyGrid` — a 2-column name/value display grid with inline editing.
//!
//! Renders caller-owned rows of `{name, value}` pairs: the name column on the left (dimmed with the
//! theme `border` token) and the value column on the right (theme `fg`). A `selected` row index
//! highlights the selected row with the `accent` token.
//!
//! **Inline editing**: Press Enter (or `\r`/`\n`) when a row is selected to enter edit mode. The
//! value column becomes an inlay `TextInput` seeded with the current value. Keys are routed to it.
//! Pressing Enter again commits (fires `on_commit` with the row index and new value, then exits
//! edit mode). Pressing Escape cancels without firing `on_commit`. Tab is passed through so a
//! FocusRing can change focus. Enter with no row selected is a no-op.
//!
//! **Layout**: fixed column split: `name_width` cells for the name column (including one trailing
//! space separator), then `value` fills the remainder. Defaults to `name_width = 12`.
//!
//! **Semantic face**: `role = .group`; each row is logically a `.listitem`, but cell rendering
//! annotates them by position rather than materialising child controls. `widget = null`.
//!
//! **Storage**: the `rows` slice and the strings within are caller-owned and must outlive the
//! control. No copies are made; `on_commit` receives the edited text from the inline buffer.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const TextInputTyped = @import("text_input.zig").TextInputTyped;
const Control = core.Control;
const Keystroke = core.Keystroke;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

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
    /// True when the selected row is being edited inline.
    editing: bool = false,
    /// Inline text-input buffer for editing the value of the selected row.
    /// Only active while `editing == true`; seeded from `rows[selected].value` on edit entry.
    edit_field: TextInputTyped(256) = TextInputTyped(256).init(),
    /// Optional commit callback: fired when the user presses Enter to confirm an edit.
    /// Receives the `PropertyGrid`'s control, the selected row index, the new value slice
    /// (into the inline buffer — copy it if you need it to outlive the callback), and `control.ctx`.
    on_commit: ?*const fn (*Control, row: usize, new_value: []const u8, ctx: ?*anyopaque) void = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null: no direct native mapping; composite cell render.
        .owner_draw = true,
    };

    pub fn init(rows: []const PropertyRow) PropertyGrid {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_keystroke = onKeystroke,
            },
            .rows = rows,
        };
    }

    // ── editing helpers ─────────────────────────────────────────────────────────────────────────────

    /// Enter inline edit mode for the currently selected row. Seeds the edit field with the row's
    /// current value and marks the control dirty for a repaint.
    pub fn beginEdit(self: *PropertyGrid) void {
        const sel = self.selected orelse return;
        if (sel >= self.rows.len) return;
        self.edit_field = TextInputTyped(256).init();
        self.edit_field.setText(self.rows[sel].value);
        self.editing = true;
        self.control.invalidate(.visual);
    }

    /// Commit the current edit: fire `on_commit` and exit edit mode.
    pub fn commitEdit(self: *PropertyGrid) void {
        if (!self.editing) return;
        const sel = self.selected orelse {
            self.editing = false;
            return;
        };
        if (self.on_commit) |h| {
            h(&self.control, sel, self.edit_field.slice(), self.control.ctx);
        }
        self.editing = false;
        self.control.invalidate(.visual);
    }

    /// Cancel the current edit without firing `on_commit`.
    pub fn cancelEdit(self: *PropertyGrid) void {
        if (!self.editing) return;
        self.editing = false;
        self.control.invalidate(.visual);
    }

    // ── key handler ─────────────────────────────────────────────────────────────────────────────────

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *PropertyGrid = @fieldParentPtr("control", c);
        if (self.editing) {
            // Route keys to the inline TextInput first.
            if (ks == .chord) switch (ks.chord.key) {
                .enter => {
                    self.commitEdit();
                    return true;
                },
                .escape => {
                    self.cancelEdit();
                    return true;
                },
                .tab => return false, // let FocusRing act on Tab
                else => {},
            };
            // All other keys go to the text input (including Backspace, arrows, etc.)
            const consumed = self.edit_field.control.keystroke(ks);
            if (consumed) self.control.invalidate(.visual);
            // A caret at the field's edge keeps Left/Right, as every text field does (the arrow rule's
            // `accepts_text` clause, which reads the grid and not its inline field): focus must not
            // leave mid-edit on the arrow that walks the value.
            if (ks == .chord and (ks.chord.key == .arrow_left or ks.chord.key == .arrow_right)) return true;
            return consumed;
        } else {
            // Not editing: Enter on a selected row starts edit.
            if (ks == .chord and ks.chord.key == .enter) {
                if (self.selected != null) {
                    self.beginEdit();
                    return true;
                }
            }
            return false;
        }
    }

    // ── vtable ──────────────────────────────────────────────────────────────────────────────────────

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
                if (is_selected and self.editing) {
                    // Inline edit: render the TextInput content + caret.
                    const val_start = name_end_x;
                    const text = self.edit_field.slice();
                    const x_after = render.drawText(s, val_start, y, end, text, accent);
                    // Draw the caret after the text.
                    if (x_after < end) {
                        _ = render.drawText(s, x_after, y, end, "|", accent);
                    }
                } else {
                    _ = render.drawText(s, name_end_x, y, end, row.value, row_val_col);
                }
            }
        }
    }

    /// Pixel-paint vtable body (Projection 2) — the native property sheet: a SUNKEN field around alternating
    /// name | value rows, a 1px vertical divider (border token) between the two columns, the name column in
    /// the border token + the value column in fg, and the selected row inked as an accent-filled highlight.
    /// No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const PropertyGrid = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) Sunken recessed field.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        painter.sunkenFrame(r, lit_c, dark_c, m.bevel_width);

        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const x0 = r.x +| pad;
        const inner_right = r.x +| r.w -| pad;
        const inner_bottom = r.y +| r.h -| pad;
        const name_rgba = painter.resolveColor(theme.color(.border), false);
        const val_rgba = painter.resolveColor(theme.color(.fg), false);
        const border_rgba = painter.resolveColor(theme.color(.border), false);
        const accent_rgba = painter.resolveColor(theme.color(.accent), true);
        const sel_text = painter.resolveColor(theme.color(.bg), false);

        // The value column starts at name_width worth of glyph advances from x0.
        const adv = @as(u32, painter.ps.metrics.textWidth("0"));
        const name_col_w = @as(u32, self.name_width) *| adv;
        const div_x = x0 +| name_col_w;

        // 2) Rows.
        for (self.rows, 0..) |row, ri| {
            const ry = r.y +| pad +| @as(u32, @intCast(ri)) *| lh;
            if (ry +| lh > inner_bottom) break;
            const is_sel = if (self.selected) |sel| ri == sel else false;
            if (is_sel) {
                painter.fillRect(.{ .x = x0, .y = ry, .w = inner_right -| x0, .h = lh }, accent_rgba);
                painter.drawText(x0, ry, row.name, sel_text, accent_rgba);
                if (div_x < inner_right) painter.drawText(div_x +| 2, ry, row.value, sel_text, accent_rgba);
            } else {
                painter.drawText(x0, ry, row.name, name_rgba, bg_rgba);
                if (div_x < inner_right) painter.drawText(div_x +| 2, ry, row.value, val_rgba, bg_rgba);
            }
        }

        // 3) The 1px vertical column divider (drawn over the rows so it stays visible).
        if (div_x < inner_right and inner_bottom > r.y +| pad) {
            painter.fillRect(.{ .x = div_x, .y = r.y +| pad, .w = 1, .h = inner_bottom -| (r.y +| pad) }, border_rgba);
        }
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

test "PropertyGrid: has on_keystroke (now interactive)" {
    const pg = PropertyGrid.init(&.{});
    try testing.expectEqual(@as(usize, 0), pg.control.vtable.children(&pg.control).len);
    try testing.expect(pg.control.takesKeys()); // interactive since editing landed
}

// ── inline editing ────────────────────────────────────────────────────────────────────────────────

test "PropertyGrid: Enter with selection enters edit mode seeded with current value" {
    const rows = [_]PropertyRow{
        .{ .name = "Width", .value = "100" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.selected = 0;
    // Press Enter to enter edit mode.
    try testing.expect(pg.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(pg.editing);
    // Edit field should be seeded with the current value.
    try testing.expectEqualStrings("100", pg.edit_field.slice());
}

test "PropertyGrid: Enter with no selection is a no-op" {
    const rows = [_]PropertyRow{
        .{ .name = "Width", .value = "100" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.selected = null;
    try testing.expect(!pg.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(!pg.editing);
}

// File-scope state for on_commit capture (Zig closures can't capture locals across namespace boundaries).
var pg_commit_row: usize = 999;
var pg_commit_val_buf: [64]u8 = undefined;
var pg_commit_val_len: usize = 0;
var pg_commit_count: u32 = 0;
fn pgCommitCapture(c: *Control, row: usize, val: []const u8, ctx: ?*anyopaque) void {
    _ = c;
    _ = ctx;
    pg_commit_count += 1;
    pg_commit_row = row;
    const n = @min(val.len, pg_commit_val_buf.len);
    @memcpy(pg_commit_val_buf[0..n], val[0..n]);
    pg_commit_val_len = n;
}
fn pgLastCommitVal() []const u8 {
    return pg_commit_val_buf[0..pg_commit_val_len];
}

test "PropertyGrid: editing — keys routed to TextInput, Enter commits via on_commit" {
    pg_commit_count = 0;
    pg_commit_row = 999;
    pg_commit_val_len = 0;

    const rows = [_]PropertyRow{
        .{ .name = "Width", .value = "100" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.selected = 0;
    pg.on_commit = pgCommitCapture;

    // Enter edit mode.
    _ = pg.control.keystroke(Keystroke.key(.enter));
    try testing.expect(pg.editing);
    try testing.expectEqualStrings("100", pg.edit_field.slice());

    // Overwrite value: Backspace three times then type "200".
    _ = pg.control.keystroke(Keystroke.key(.backspace)); // delete '0'
    _ = pg.control.keystroke(Keystroke.key(.backspace)); // delete '0'
    _ = pg.control.keystroke(Keystroke.key(.backspace)); // delete '1'
    _ = pg.control.keystroke(Keystroke.char('2'));
    _ = pg.control.keystroke(Keystroke.char('0'));
    _ = pg.control.keystroke(Keystroke.char('0'));
    try testing.expectEqualStrings("200", pg.edit_field.slice());

    // Commit with Enter.
    _ = pg.control.keystroke(Keystroke.key(.enter));
    try testing.expect(!pg.editing);
    try testing.expectEqual(@as(u32, 1), pg_commit_count);
    try testing.expectEqual(@as(usize, 0), pg_commit_row);
    try testing.expectEqualStrings("200", pgLastCommitVal());
}

test "PropertyGrid: editing — Escape cancels without commit" {
    pg_commit_count = 0;

    const rows = [_]PropertyRow{
        .{ .name = "Width", .value = "100" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.selected = 0;
    pg.on_commit = pgCommitCapture;

    // Enter edit mode.
    _ = pg.control.keystroke(Keystroke.key(.enter));
    try testing.expect(pg.editing);
    // Type something then cancel.
    _ = pg.control.keystroke(Keystroke.char('X'));
    // Escape cancels without committing.
    try testing.expect(pg.control.keystroke(Keystroke.key(.escape)));
    try testing.expect(!pg.editing);
    try testing.expectEqual(@as(u32, 0), pg_commit_count);
}

test "PropertyGrid: editing — renders TextInput content in value column" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    const rows = [_]PropertyRow{
        .{ .name = "X", .value = "old" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.name_width = 4;
    pg.selected = 0;
    _ = pg.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });

    // Enter edit mode and type new content.
    _ = pg.control.keystroke(Keystroke.key(.enter));
    _ = pg.control.keystroke(Keystroke.key(.backspace)); // 'd'
    _ = pg.control.keystroke(Keystroke.key(.backspace)); // 'l'
    _ = pg.control.keystroke(Keystroke.key(.backspace)); // 'o'
    _ = pg.control.keystroke(Keystroke.char('N'));
    _ = pg.control.keystroke(Keystroke.char('E'));
    _ = pg.control.keystroke(Keystroke.char('W'));

    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    // Value column (start = name_width=4) should show "NEW" then caret.
    try testing.expectEqualStrings("N", s.at(4, 0).glyph());
    try testing.expectEqualStrings("E", s.at(5, 0).glyph());
    try testing.expectEqualStrings("W", s.at(6, 0).glyph());
    try testing.expectEqualStrings("|", s.at(7, 0).glyph()); // caret
}

// ── native pixel paint — the sunken two-column grid + divider + selection highlight (Projection 2) ──
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "PropertyGrid native paint: a sunken frame + a column divider + an accent selection highlight" {
    const rows = [_]PropertyRow{
        .{ .name = "Alpha", .value = "1" },
        .{ .name = "Beta", .value = "2" },
    };
    var pg = PropertyGrid.init(&rows);
    pg.name_width = 8;
    pg.selected = 1; // select Beta (row 1)
    pg.control.native_paint = true;
    pg.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 48 };
    var ps = try PixelSurface.init(testing.allocator, 200, 48);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 48 });
    pg.control.paint(&painter, pg.control.rect, &native_test_theme);
    // Sunken frame: top-left band reads the calculated shadow (a darken of the lit edge).
    const lit = rgbaOf(.cyan, false); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0));
    // The vertical column divider inks the border token (blue) somewhere on a mid column.
    const border = rgbaOf(.blue, false);
    var found_div = false;
    var y: u32 = 8;
    while (y < 40 and !found_div) : (y += 1) {
        var x: u32 = 8;
        while (x < 120) : (x += 1) {
            if (ps.get(x, y) == border) {
                found_div = true;
                break;
            }
        }
    }
    try testing.expect(found_div);
    // The selected-row highlight inks accent (yellow) somewhere.
    const accent = rgbaOf(.yellow, true);
    var found_sel = false;
    y = 0;
    while (y < 48 and !found_sel) : (y += 1) {
        var x: u32 = 0;
        while (x < 200) : (x += 1) {
            if (ps.get(x, y) == accent) {
                found_sel = true;
                break;
            }
        }
    }
    try testing.expect(found_sel);
}

test "PropertyGrid native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    const rows = [_]PropertyRow{.{ .name = "A", .value = "1" }};
    var pg = PropertyGrid.init(&rows);
    pg.control.native_paint = true;
    pg.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 48 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!pg.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 200, 48);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 48 });
    pg.control.paint(&painter, pg.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "PropertyGrid native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    const rows = [_]PropertyRow{.{ .name = "AB", .value = "XY" }};
    var pg = PropertyGrid.init(&rows); // native_paint = false (default)
    pg.name_width = 4;
    _ = pg.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph()); // name column unchanged
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // border token (green)
    try testing.expectEqualStrings("X", s.at(4, 0).glyph()); // value column unchanged
}

test "PropertyGrid: editing: a Private Use scalar reaches the value" {
    pg_commit_count = 0;
    pg_commit_val_len = 0;
    const rows = [_]PropertyRow{.{ .name = "Icon", .value = "x" }};
    var pg = PropertyGrid.init(&rows);
    try testing.expect(pg.control.on_keystroke != null);
    pg.selected = 0;
    pg.on_commit = pgCommitCapture;
    _ = pg.control.keystroke(Keystroke.key(.enter));
    try testing.expect(pg.control.keystroke(Keystroke.char(0xF003)));
    _ = pg.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(u32, 1), pg_commit_count);
    try testing.expectEqualStrings("x\u{F003}", pgLastCommitVal());
}
