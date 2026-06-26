//! `ColorPicker` — a palette swatch grid for the theme/ANSI 8–16 terminal colors.
//!
//! Displays the 8 named ANSI colors (`black` through `white`, from `core.Color`) as a swatch grid.
//! Each swatch is 3 columns wide (2-char color name abbreviation + 1 space), arranged in a
//! horizontal row (all 8 fit in 24 columns). The selected `Color` is highlighted with a `[…]`
//! bracket marker.
//!
//! Layout: 2 rows — row 0 is the bracket markers (`[ ]` / `   `), row 1 is the color abbreviations
//! (rendered in their own color as the swatch). Arrow keys (Left/Right) move the selection. Enter
//! does NOT consume (the parent acts on the selection).
//!
//! Design call: only the 8 named non-default colors are shown (`black`…`white`). `Color.default` is
//! not a selectable swatch — the picker is for explicit color choice. The palette could grow; the
//! layout is factored for that (SWATCH_COUNT drives the width).
//!
//! **Semantic face**: `role = .group`, swatches are `.listitem`, focusable.
//! **Composite layout**: fixed 2 rows × (SWATCH_COUNT * SWATCH_W) columns.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// The palette — the 8 named ANSI terminal colors, in order. `Color.default` is excluded.
pub const PALETTE = [_]Color{ .black, .red, .green, .yellow, .blue, .magenta, .cyan, .white };
pub const SWATCH_COUNT: u16 = @intCast(PALETTE.len);
/// Each swatch is 3 columns: 2-char abbreviation + 1 space (last swatch has no trailing space but
/// we still allocate it so the width formula is uniform).
pub const SWATCH_W: u16 = 3;
/// Total width: 8 swatches × 3 = 24 columns.
pub const COLOR_PICKER_W: u16 = SWATCH_COUNT * SWATCH_W;
/// Total height: 2 rows (marker row + name row).
pub const COLOR_PICKER_H: u16 = 2;

/// Short 2-char abbreviation for each palette color (parallel to PALETTE).
const ABBREV = [_][]const u8{ "Bk", "Rd", "Gn", "Yw", "Bl", "Mg", "Cy", "Wh" };

pub const ColorPicker = struct {
    control: Control,
    /// Currently selected color (must be one of the PALETTE entries).
    selected: Color = .white,
    /// Per-instance foreground for the marker/bracket. `.default` ⇒ theme fg.
    fg: Color = .default,
    /// Optional on_change callback. Fires when selection changes.
    on_change: ?*const fn (*Control, Color, ctx: ?*anyopaque) void = null,
    /// Backend-selection opt-in (mirrors `Button.native_paint`). When `true` AND the theme is pixel-capable
    /// (`Theme.pixel != null`), the native `paint` body draws a row of filled color swatches + a focus ring
    /// around the selected one via `paintFn` instead of CellAdapter rasterization. The CELL `render` path is
    /// UNTOUCHED. S7 generalizes the per-control bool into a per-surface policy.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite cell control
        .owner_draw = true,
    };

    pub fn init(selected: Color) ColorPicker {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_key = onKey,
            },
            .selected = normalizePaletteColor(selected),
        };
    }

    /// Ensure the color is in PALETTE. Falls back to the first palette entry if not.
    fn normalizePaletteColor(c: Color) Color {
        for (PALETTE) |p| if (p == c) return c;
        return PALETTE[0];
    }

    /// Index of `selected` in PALETTE (0-based). Always valid after normalization.
    fn selectedIndex(self: *const ColorPicker) usize {
        for (PALETTE, 0..) |p, i| if (p == self.selected) return i;
        return 0;
    }

    /// Move selection by `delta` (-1 or +1) within the palette (clamps at ends, no wrap).
    pub fn adjustSelection(self: *ColorPicker, delta: i8) void {
        const idx = self.selectedIndex();
        const new_idx: usize = blk: {
            if (delta < 0) {
                if (idx == 0) break :blk 0;
                break :blk idx - 1;
            } else {
                if (idx + 1 >= PALETTE.len) break :blk PALETTE.len - 1;
                break :blk idx + 1;
            }
        };
        if (new_idx == idx) return;
        self.selected = PALETTE[new_idx];
        self.control.invalidate(.visual);
        if (self.on_change) |f| f(&self.control, self.selected, self.control.ctx);
    }

    /// Directly set the selected color. No-op if not in PALETTE.
    pub fn setSelected(self: *ColorPicker, c: Color) void {
        const normalized = normalizePaletteColor(c);
        if (normalized == self.selected) return;
        self.selected = normalized;
        self.control.invalidate(.visual);
        if (self.on_change) |f| f(&self.control, self.selected, self.control.ctx);
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c; _ = ctx;
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        return .{
            .w = @min(COLOR_PICKER_W, avail.w),
            .h = @min(COLOR_PICKER_H, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c; _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ColorPicker = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end_x = r.x +| r.w;
        const sel_idx = self.selectedIndex();
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;

        // Row 0: bracket markers — "[" before selected, "]" after; "  " for others
        if (r.h >= 1) {
            for (PALETTE, 0..) |_, i| {
                const sx: u16 = r.x +| (@as(u16, @intCast(i)) * SWATCH_W);
                if (sx + 2 > end_x) break;
                const marker_col = if (c.sem_state.focused) accent else base;
                if (i == sel_idx) {
                    _ = render.drawText(s, sx, r.y, sx + 2, "[]", marker_col);
                } else {
                    _ = render.drawText(s, sx, r.y, sx + 2, "  ", base);
                }
                // trailing space of the swatch slot
                if (i + 1 < PALETTE.len and sx + 3 <= end_x) {
                    _ = render.drawText(s, sx + 2, r.y, sx + 3, " ", base);
                }
            }
        }

        // Row 1: color abbreviations rendered in their own color (the "swatch")
        if (r.h >= 2) {
            for (PALETTE, 0..) |col, i| {
                const sx: u16 = r.x +| (@as(u16, @intCast(i)) * SWATCH_W);
                if (sx + 2 > end_x) break;
                const text_col = if (col == .black) border else col; // black-on-black invisible; use border
                _ = render.drawText(s, sx, r.y + 1, sx + 2, ABBREV[i], text_col);
                if (i + 1 < PALETTE.len and sx + 3 <= end_x) {
                    _ = render.drawText(s, sx + 2, r.y + 1, sx + 3, " ", base);
                }
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel theme;
    /// a cell-only theme NEVER engages (closes the no-crash red-team case before any pixel primitive runs).
    pub fn paintEngages(self: *const ColorPicker, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (Projection 2) — the native swatch row: each palette color drawn as a filled
    /// `fillRect` swatch with a thin bevel frame, and the SELECTED swatch ringed by a `focusRing` in the
    /// accent (the selection cue). Each swatch resolves its `Color` token through `resolveColor`. No-op
    /// fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ColorPicker = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        const sel_idx = self.selectedIndex();
        const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);
        const accent = painter.resolveColor(theme.color(.accent), false);

        const gap: u32 = @as(u32, m.control_gap);
        const n: u32 = PALETTE.len;
        // Swatch pitch divides the inner width evenly across the palette.
        const pitch: u32 = r.w / n;
        if (pitch == 0) return;
        const sw_w: u32 = if (pitch > gap) pitch - gap else pitch;

        for (PALETTE, 0..) |col, i| {
            const sx = r.x +| @as(u32, @intCast(i)) *| pitch;
            const sw = PixelRect{ .x = sx, .y = r.y, .w = sw_w, .h = r.h };
            // The swatch fill is the palette color itself.
            painter.fillRect(sw, painter.resolveColor(col, true));
            // A thin bevel frame so each swatch reads as a raised chip.
            painter.bevelFrame(sw, lit_c, dark_c, 1);
            // The selected swatch gets an accent focus ring (the selection cue).
            if (i == sel_idx) {
                painter.focusRing(sw, accent, m.focus_ring_inset);
            }
        }
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *ColorPicker = @fieldParentPtr("control", c);
        switch (key) {
            0xF005, 0xF003 => { self.adjustSelection(1);  return true; }, // Right/Up → next
            0xF004, 0xF002 => { self.adjustSelection(-1); return true; }, // Left/Down → prev
            0xF006 => { self.selected = PALETTE[0]; self.control.invalidate(.visual); return true; }, // Home
            0xF007 => { self.selected = PALETTE[PALETTE.len - 1]; self.control.invalidate(.visual); return true; }, // End
            else => return false,
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "ColorPicker: init normalizes to a palette entry; default.white is valid" {
    const cp = ColorPicker.init(.white);
    try testing.expectEqual(Color.white, cp.selected);
    try testing.expectEqual(core.Role.group, cp.control.role);
    try testing.expect(cp.control.on_key != null);
    try testing.expect(cp.control.vtable.widget == null);
}

test "ColorPicker: init normalizes Color.default to black (first palette entry)" {
    const cp = ColorPicker.init(.default);
    try testing.expectEqual(Color.black, cp.selected);
}

test "ColorPicker: measure returns COLOR_PICKER_W x COLOR_PICKER_H when avail is large" {
    var cp = ColorPicker.init(.white);
    const d = cp.control.measure(.{ .w = 80, .h = 20 }, core.layout.cell);
    try testing.expectEqual(COLOR_PICKER_W, d.w);
    try testing.expectEqual(COLOR_PICKER_H, d.h);
}

test "ColorPicker: measure returns zero for zero avail" {
    var cp = ColorPicker.init(.white);
    const d = cp.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "ColorPicker: adjustSelection moves through palette; clamps at ends (no wrap)" {
    var cp = ColorPicker.init(.black); // index 0
    try testing.expectEqual(@as(usize, 0), cp.selectedIndex());
    cp.adjustSelection(1); // → red (index 1)
    try testing.expectEqual(Color.red, cp.selected);
    cp.adjustSelection(-1); // → black (index 0)
    try testing.expectEqual(Color.black, cp.selected);
    cp.adjustSelection(-1); // already at 0 — no-op
    try testing.expectEqual(Color.black, cp.selected);
    // Jump to white (last)
    cp.selected = Color.white;
    cp.adjustSelection(1); // already last — no-op
    try testing.expectEqual(Color.white, cp.selected);
}

test "ColorPicker: setSelected changes color; same color is no-op (callback not fired)" {
    var count: u32 = 0;
    var cp = ColorPicker.init(.black);
    cp.on_change = struct {
        fn f(_: *Control, _: Color, ctx: ?*anyopaque) void {
            const c: *u32 = @ptrCast(@alignCast(ctx.?));
            c.* += 1;
        }
    }.f;
    cp.control.ctx = &count;
    cp.setSelected(.green);
    try testing.expectEqual(Color.green, cp.selected);
    try testing.expectEqual(@as(u32, 1), count);
    cp.setSelected(.green); // same → no callback
    try testing.expectEqual(@as(u32, 1), count);
}

test "ColorPicker: Right/Left/Home/End keys navigate; unknown keys not consumed" {
    var cp = ColorPicker.init(.black);
    try testing.expect(cp.control.on_key.?(&cp.control, 0xF005)); // Right → red
    try testing.expectEqual(Color.red, cp.selected);
    try testing.expect(cp.control.on_key.?(&cp.control, 0xF004)); // Left → black
    try testing.expectEqual(Color.black, cp.selected);
    try testing.expect(cp.control.on_key.?(&cp.control, 0xF007)); // End → white
    try testing.expectEqual(Color.white, cp.selected);
    try testing.expect(cp.control.on_key.?(&cp.control, 0xF006)); // Home → black
    try testing.expectEqual(Color.black, cp.selected);
    try testing.expect(!cp.control.on_key.?(&cp.control, 'x'));
}

test "ColorPicker: row 0 renders '[]' marker at selected swatch position" {
    // black is at index 0 (x=0), so "[]" appears at x=0,1 of row 0
    var cp = ColorPicker.init(.black);
    _ = cp.control.measure(.{ .w = COLOR_PICKER_W, .h = COLOR_PICKER_H }, core.layout.cell);
    cp.control.arrange(.{ .x = 0, .y = 0, .w = COLOR_PICKER_W, .h = COLOR_PICKER_H });
    var s = try Surface.init(testing.allocator, COLOR_PICKER_W, COLOR_PICKER_H);
    defer s.deinit(testing.allocator);
    cp.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqualStrings("]", s.at(1, 0).glyph());
    // red (index 1) at x=3 should NOT have brackets
    try testing.expectEqualStrings(" ", s.at(3, 0).glyph());
}

test "ColorPicker: row 0 marker moves when selection changes" {
    var cp = ColorPicker.init(.red); // index 1, x=3
    _ = cp.control.measure(.{ .w = COLOR_PICKER_W, .h = COLOR_PICKER_H }, core.layout.cell);
    cp.control.arrange(.{ .x = 0, .y = 0, .w = COLOR_PICKER_W, .h = COLOR_PICKER_H });
    var s = try Surface.init(testing.allocator, COLOR_PICKER_W, COLOR_PICKER_H);
    defer s.deinit(testing.allocator);
    cp.control.render(&s);
    // red (idx 1) → x offset = 1*3 = 3
    try testing.expectEqualStrings("[", s.at(3, 0).glyph());
    try testing.expectEqualStrings("]", s.at(4, 0).glyph());
    // black (idx 0, x=0) should be blank
    try testing.expectEqualStrings(" ", s.at(0, 0).glyph());
}

test "ColorPicker: row 1 renders color abbreviations" {
    var cp = ColorPicker.init(.black);
    _ = cp.control.measure(.{ .w = COLOR_PICKER_W, .h = COLOR_PICKER_H }, core.layout.cell);
    cp.control.arrange(.{ .x = 0, .y = 0, .w = COLOR_PICKER_W, .h = COLOR_PICKER_H });
    var s = try Surface.init(testing.allocator, COLOR_PICKER_W, COLOR_PICKER_H);
    defer s.deinit(testing.allocator);
    cp.control.render(&s);
    // "Bk" at x=0,1 of row 1 (black)
    try testing.expectEqualStrings("B", s.at(0, 1).glyph());
    try testing.expectEqualStrings("k", s.at(1, 1).glyph());
    // "Rd" at x=3,4 of row 1 (red)
    try testing.expectEqualStrings("R", s.at(3, 1).glyph());
    try testing.expectEqualStrings("d", s.at(4, 1).glyph());
    // "Wh" at x=21,22 of row 1 (white, index 7)
    try testing.expectEqualStrings("W", s.at(21, 1).glyph());
    try testing.expectEqualStrings("h", s.at(22, 1).glyph());
}

test "ColorPicker: on_change fires on navigation" {
    var last: Color = .default;
    var cp = ColorPicker.init(.black);
    cp.on_change = struct {
        fn f(_: *Control, c: Color, ctx: ?*anyopaque) void {
            const lp: *Color = @ptrCast(@alignCast(ctx.?));
            lp.* = c;
        }
    }.f;
    cp.control.ctx = &last;
    _ = cp.control.on_key.?(&cp.control, 0xF005); // Right → red
    try testing.expectEqual(Color.red, last);
}

// ── native pixel paint — the swatch row + selection focus ring (rendering Projection 2) ─────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .magenta,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "ColorPicker native paint: filled swatches + an accent focus ring on the selected one (defining)" {
    var cp = ColorPicker.init(.red); // index 1
    cp.native_paint = true;
    cp.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 32 };
    var ps = try PixelSurface.init(testing.allocator, 160, 32);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 32 });
    cp.control.paint(&painter, cp.control.rect, &native_test_theme);
    // 8 swatches, pitch = 20. Swatch 1 (red) spans x in [20, 36); its fill survives the 1px bevel.
    // Sample well inside its interior (avoiding the bevel edges + focus ring).
    try testing.expectEqual(rgbaOf(.red, true), ps.get(28, 16)); // red swatch fill
    try testing.expectEqual(rgbaOf(.green, true), ps.get(48, 16)); // swatch 2 (green) fill
    // The accent (yellow) focus ring is present somewhere over the selected (red) swatch region.
    const accent = rgbaOf(.yellow, false);
    var found = false;
    var x: u32 = 20;
    while (x < 36) : (x += 1) {
        var y: u32 = 0;
        while (y < 32) : (y += 1) {
            if (ps.get(x, y) == accent) { found = true; break; }
        }
        if (found) break;
    }
    try testing.expect(found);
}

test "ColorPicker native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var cp = ColorPicker.init(.red);
    cp.native_paint = true;
    cp.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 32 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!cp.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 160, 32);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 32 });
    cp.control.paint(&painter, cp.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ColorPicker native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    var cp = ColorPicker.init(.black); // native_paint = false (default)
    _ = cp.control.measure(.{ .w = COLOR_PICKER_W, .h = COLOR_PICKER_H }, core.layout.cell);
    cp.control.arrange(.{ .x = 0, .y = 0, .w = COLOR_PICKER_W, .h = COLOR_PICKER_H });
    var s = try Surface.init(testing.allocator, COLOR_PICKER_W, COLOR_PICKER_H);
    defer s.deinit(testing.allocator);
    cp.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph()); // bracket marker on selected swatch unchanged
    try testing.expectEqualStrings("]", s.at(1, 0).glyph());
}
