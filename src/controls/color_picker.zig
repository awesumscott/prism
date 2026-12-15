//! `ColorPicker` — a palette swatch grid of the named terminal colors.
//!
//! Displays every named color of `core.Color` except `.default` as a swatch grid. Each swatch is 3
//! columns wide (2-char color name abbreviation + 1 space), arranged in a horizontal row. The
//! selected `Color` is highlighted with a `[…]` bracket marker.
//!
//! Layout: 2 rows — row 0 is the bracket markers (`[ ]` / `   `), row 1 is the color abbreviations
//! (rendered in their own color as the swatch). Arrow keys (Left/Right) move the selection. Enter
//! does NOT consume (the parent acts on the selection).
//!
//! The selection is a palette index (`index`, written only by `setIndex`); `selected()` derives the colour.
//! Every route (arrows, Home/End, `setSelected`) goes through it, so each real change invalidates and fires
//! `on_change` once. `setSelected` with a colour the palette lacks (`.default`) does nothing.
//!
//! Design call: only the 8 named non-default colors are shown (`black`…`white`). `Color.default` is
//! not a selectable swatch — the picker is for explicit color choice. The palette could grow; the
//! layout is factored for that (SWATCH_COUNT drives the width).
//!
//! **Semantic face**: `role = .group`, focusable; the swatches are not individual nodes.
//! **Composite layout**: cells, 2 rows × (SWATCH_COUNT * SWATCH_W) columns; native, one control-high row of square chips.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// One palette entry: the colour and its 2-char swatch label.
const Swatch = struct { color: Color, abbrev: []const u8 };

/// The swatch label of `c`. Exhaustive: a colour added to `Color` must be given one here.
fn abbrevOf(c: Color) []const u8 {
    return switch (c) {
        .default => "",
        .black => "Bk",
        .red => "Rd",
        .green => "Gn",
        .yellow => "Yw",
        .blue => "Bl",
        .magenta => "Mg",
        .cyan => "Cy",
        .white => "Wh",
        // A host-role colour is not a swatch the picker offers (`SWATCHES`).
        .sys_accent, .sys_danger, .sys_hover, .sys_border, .sys_bevel_light, .sys_bevel_dark, .sys_bg, .sys_fg => "",
    };
}

/// The eight named colours in `Color` order, `.default` and the `sys_*` host roles excluded, each with its label.
const SWATCHES = blk: {
    var t: [8]Swatch = undefined;
    var n: usize = 0;
    for (std.enums.values(Color)) |c| {
        if (c == .default or @backingInt(c) > @backingInt(Color.white)) continue;
        t[n] = .{ .color = c, .abbrev = abbrevOf(c) };
        n += 1;
    }
    break :blk t;
};

/// The palette — the named terminal colors, in `Color` order. `Color.default` is excluded.
pub const PALETTE = blk: {
    var p: [SWATCHES.len]Color = undefined;
    for (SWATCHES, 0..) |sw, i| p[i] = sw.color;
    break :blk p;
};
pub const Index = std.math.IntFittingRange(0, PALETTE.len - 1);
pub const SWATCH_COUNT: u16 = @intCast(PALETTE.len);
/// Each swatch is 3 columns: 2-char abbreviation + 1 space (last swatch has no trailing space but
/// we still allocate it so the width formula is uniform).
pub const SWATCH_W: u16 = 3;
/// Total width: every swatch slot.
pub const COLOR_PICKER_W: u16 = SWATCH_COUNT * SWATCH_W;
/// Total height: 2 rows (marker row + name row).
pub const COLOR_PICKER_H: u16 = 2;

comptime {
    for (SWATCHES) |sw| std.debug.assert(sw.abbrev.len + 1 == SWATCH_W); // 2-char label + 1 space
}

pub const ColorPicker = struct {
    control: Control,
    /// Index of the selected swatch in PALETTE. Private: written only by `setIndex`; read the colour with `selected()`.
    index: Index = PALETTE.len - 1,
    /// Optional on_change callback. Fires when selection changes.
    on_change: ?*const fn (*Control, Color, ctx: ?*anyopaque) void = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell control
        .native = .owner_draw,
    };

    pub fn init(initial: Color) ColorPicker {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_keystroke = onKeystroke,
            },
            .index = paletteIndexOf(initial) orelse 0, // a colour outside the palette starts on the first entry
        };
    }

    /// The palette slot of `c`, null for a colour the palette does not hold (`.default`).
    fn paletteIndexOf(c: Color) ?Index {
        for (PALETTE, 0..) |p, i| if (p == c) return @intCast(i);
        return null;
    }

    /// The selected colour, derived from the stored index.
    pub fn selected(self: *const ColorPicker) Color {
        return PALETTE[self.index];
    }

    fn selectedIndex(self: *const ColorPicker) usize {
        return self.index;
    }

    /// The one writer of the selection: invalidates and fires `on_change` on a real change.
    fn setIndex(self: *ColorPicker, i: Index) void {
        if (i == self.index) return;
        self.index = i;
        self.control.invalidate(.visual);
        if (self.on_change) |f| f(&self.control, self.selected(), self.control.ctx);
    }

    /// Move selection by `delta` (-1 or +1) within the palette (clamps at ends, no wrap).
    pub fn adjustSelection(self: *ColorPicker, delta: i8) void {
        const idx = self.index;
        if (delta < 0) {
            if (idx > 0) self.setIndex(idx - 1);
        } else if (@as(usize, idx) + 1 < PALETTE.len) {
            self.setIndex(idx + 1);
        }
    }

    /// Directly set the selected color. A real no-op for a colour not in PALETTE (`.default` included).
    pub fn setSelected(self: *ColorPicker, c: Color) void {
        if (paletteIndexOf(c)) |i| self.setIndex(i);
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        return .{
            .w = @min(SWATCH_COUNT *| swatchPitch(ctx), avail.w),
            .h = @min(naturalH(ctx, avail.h), avail.h),
        };
    }

    /// One swatch slot's width: native, a square chip one control high plus the gap the paint leaves between
    /// chips; cells, `"Bk "` (`SWATCH_W`).
    fn swatchPitch(ctx: core.LayoutContext) u16 {
        const m = ctx.pixel orelse return ctx.textWidth("Bk ");
        return ctx.nativeControlH(1) +| m.control_gap;
    }

    /// Native: one chip row; cells: the marker row and the name row (`COLOR_PICKER_H`).
    fn naturalH(ctx: core.LayoutContext, avail_h: u16) u16 {
        if (ctx.pixel != null) return ctx.nativeControlH(avail_h);
        return ctx.nativeLinesH(2, avail_h);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ColorPicker = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end_x = r.x +| r.w;
        const sel_idx = self.selectedIndex();
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        const base: Color = s.theme.ink(.{});

        // Row 0: bracket markers — "[" before selected, "]" after; "  " for others
        if (r.h >= 1) {
            for (PALETTE, 0..) |_, i| {
                const sx: u16 = r.x +| (@as(u16, @intCast(i)) *| SWATCH_W);
                if (sx +| 2 > end_x) break;
                const marker_col = if (c.focusLit(s.host_focused)) accent else base;
                if (i == sel_idx) {
                    _ = render.drawText(s, sx, r.y, sx +| 2, "[]", marker_col);
                } else {
                    _ = render.drawText(s, sx, r.y, sx +| 2, "  ", base);
                }
                // trailing space of the swatch slot
                if (i + 1 < PALETTE.len and sx +| 3 <= end_x) {
                    _ = render.drawText(s, sx +| 2, r.y, sx +| 3, " ", base);
                }
            }
        }

        // Row 1: color abbreviations rendered in their own color (the "swatch")
        if (r.h >= 2) {
            for (PALETTE, 0..) |col, i| {
                const sx: u16 = r.x +| (@as(u16, @intCast(i)) *| SWATCH_W);
                if (sx +| 2 > end_x) break;
                const text_col = if (col == .black) border else col; // black-on-black invisible; use border
                _ = render.drawText(s, sx, r.y +| 1, sx +| 2, SWATCHES[i].abbrev, text_col);
                if (i + 1 < PALETTE.len and sx +| 3 <= end_x) {
                    _ = render.drawText(s, sx +| 2, r.y +| 1, sx +| 3, " ", base);
                }
            }
        }
    }

    /// Pixel-paint vtable body (Projection 2) — the native swatch row: each palette color drawn as a filled
    /// `fillRect` swatch with a thin bevel frame, and the SELECTED swatch ringed by a `focusRing` in the
    /// accent (the selection cue). Each swatch resolves its `Color` token through `resolveColor`. No-op
    /// fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ColorPicker = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const sel_idx = self.selectedIndex();
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        const accent = painter.ink(theme, .accent);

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
                // The keyboard-focus cue (01M9V1JDR): the selection ring marks the swatch focused or not, so a focus-lit
                // picker adds a second, bg-inked ring just inside it.
                const pull: u32 = 2 *| (@as(u32, m.focus_ring_inset) + 1);
                if (sw.w > pull and sw.h > pull) {
                    const inner = PixelRect{ .x = sw.x +| pull / 2, .y = sw.y +| pull / 2, .w = sw.w - pull, .h = sw.h - pull };
                    painter.focusCueInk(c, theme, inner, m, .bg);
                }
            }
        }
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *ColorPicker = @fieldParentPtr("control", c);
        switch (ks) {
            .text => return false,
            .chord => |ch| switch (ch.key) {
                .arrow_right, .arrow_down => {
                    self.adjustSelection(1);
                    return true;
                }, // Right/Down → next
                .arrow_left, .arrow_up => {
                    self.adjustSelection(-1);
                    return true;
                }, // Left/Up → prev
                .home => {
                    self.setIndex(0);
                    return true;
                }, // Home
                .end => {
                    self.setIndex(PALETTE.len - 1);
                    return true;
                }, // End
                else => return false,
            },
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "ColorPicker: init normalizes to a palette entry; default.white is valid" {
    const cp = ColorPicker.init(.white);
    try testing.expectEqual(Color.white, cp.selected());
    try testing.expectEqual(core.Role.group, cp.control.role);
    try testing.expect(cp.control.on_keystroke != null);
    try testing.expect(cp.control.nativeWidget() == null);
}

test "ColorPicker: init normalizes Color.default to black (first palette entry)" {
    const cp = ColorPicker.init(.default);
    try testing.expectEqual(Color.black, cp.selected());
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
    try testing.expectEqual(Color.red, cp.selected());
    cp.adjustSelection(-1); // → black (index 0)
    try testing.expectEqual(Color.black, cp.selected());
    cp.adjustSelection(-1); // already at 0 — no-op
    try testing.expectEqual(Color.black, cp.selected());
    // Jump to white (last)
    cp.setIndex(PALETTE.len - 1);
    cp.adjustSelection(1); // already last — no-op
    try testing.expectEqual(Color.white, cp.selected());
}

test "ColorPicker: Home/End fire on_change; setSelected(.default) and out-of-palette are real no-ops" {
    var count: u32 = 0;
    var cp = ColorPicker.init(.green);
    cp.on_change = struct {
        fn f(_: *Control, _: Color, ctx: ?*anyopaque) void {
            const c: *u32 = @ptrCast(@alignCast(ctx.?));
            c.* += 1;
        }
    }.f;
    cp.control.ctx = &count;
    try testing.expect(cp.control.keystroke(Keystroke.key(.home)));
    try testing.expectEqual(Color.black, cp.selected());
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expect(cp.control.keystroke(Keystroke.key(.end)));
    try testing.expectEqual(Color.white, cp.selected());
    try testing.expectEqual(@as(u32, 2), count);
    cp.control.needs_render = false;
    cp.setSelected(.default); // not a swatch: nothing changes, nothing fires
    try testing.expectEqual(Color.white, cp.selected());
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expect(!cp.control.needs_render);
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
    try testing.expectEqual(Color.green, cp.selected());
    try testing.expectEqual(@as(u32, 1), count);
    cp.setSelected(.green); // same → no callback
    try testing.expectEqual(@as(u32, 1), count);
}

test "ColorPicker: Right/Left/Home/End keys navigate; unknown keys not consumed" {
    var cp = ColorPicker.init(.black);
    try testing.expect(cp.control.keystroke(Keystroke.key(.arrow_right))); // Right → red
    try testing.expectEqual(Color.red, cp.selected());
    try testing.expect(cp.control.keystroke(Keystroke.key(.arrow_left))); // Left → black
    try testing.expectEqual(Color.black, cp.selected());
    try testing.expect(cp.control.keystroke(Keystroke.key(.end))); // End → white
    try testing.expectEqual(Color.white, cp.selected());
    try testing.expect(cp.control.keystroke(Keystroke.key(.home))); // Home → black
    try testing.expectEqual(Color.black, cp.selected());
    try testing.expect(!cp.control.keystroke(Keystroke.char('x')));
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
    _ = cp.control.keystroke(Keystroke.key(.arrow_right)); // Right → red
    try testing.expectEqual(Color.red, last);
}

// ── native pixel paint — the swatch row + selection focus ring (rendering Projection 2) ─────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;

test "ColorPicker native paint: filled swatches + an accent focus ring on the selected one (defining)" {
    var cp = ColorPicker.init(.red); // index 1
    cp.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 32 };
    var ps = try PixelSurface.init(testing.allocator, 160, 32);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 32 });
    cp.control.paint(&painter, cp.control.rect, &pxt.native_theme);
    // 8 swatches, pitch = 20. Swatch 1 (red) spans x in [20, 36); its fill survives the 1px bevel.
    // Sample well inside its interior (avoiding the bevel edges + focus ring).
    try testing.expectEqual(pxt.rgbaOf(.red, true), ps.get(28, 16)); // red swatch fill
    try testing.expectEqual(pxt.rgbaOf(.green, true), ps.get(48, 16)); // swatch 2 (green) fill
    // The accent (yellow) focus ring is present somewhere over the selected (red) swatch region.
    const accent = pxt.rgbaOf(.yellow, false);
    var found = false;
    var x: u32 = 20;
    while (x < 36) : (x += 1) {
        var y: u32 = 0;
        while (y < 32) : (y += 1) {
            if (ps.get(x, y) == accent) {
                found = true;
                break;
            }
        }
        if (found) break;
    }
    try testing.expect(found);
}

test "ColorPicker native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var cp = ColorPicker.init(.red);
    cp.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 32 };
    try testing.expect(!cp.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 160, 32);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 32 });
    cp.control.paint(&painter, cp.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ColorPicker native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    var cp = ColorPicker.init(.black);
    _ = cp.control.measure(.{ .w = COLOR_PICKER_W, .h = COLOR_PICKER_H }, core.layout.cell);
    cp.control.arrange(.{ .x = 0, .y = 0, .w = COLOR_PICKER_W, .h = COLOR_PICKER_H });
    var s = try Surface.init(testing.allocator, COLOR_PICKER_W, COLOR_PICKER_H);
    defer s.deinit(testing.allocator);
    cp.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph()); // bracket marker on selected swatch unchanged
    try testing.expectEqualStrings("]", s.at(1, 0).glyph());
}

test "ColorPicker: private-use text is not a key; a modified arrow steps as the plain arrow" {
    var cp = ColorPicker.init(.black);
    try testing.expect(!cp.control.keystroke(Keystroke.char(0xF005)));
    try testing.expectEqual(Color.black, cp.selected());
    try testing.expect(cp.control.keystroke(Keystroke.with(.arrow_right, .{ .ctrl = true })));
    try testing.expectEqual(Color.red, cp.selected());
}

test "ColorPicker native: measure under the native context sizes the chips it paints (01M970B8H)" {
    var cp = ColorPicker.init(.red);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = cp.control.measure(.{ .w = 400, .h = 100 }, ctx);
    try testing.expectEqual(ctx.nativeControlH(100), d.h);
    // Eight chips, each at least a line plus its frame wide, with the control gap between them.
    try testing.expect(d.w >= SWATCH_COUNT * (ctx.line_height + 2 * ctx.fieldInset()));
    cp.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, d.w, d.h);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    cp.control.paint(&painter, cp.control.rect, &pxt.native_theme);
    // The last chip's fill (white) reaches the last painted column: the row is not cut short of the rect.
    const pitch = d.w / SWATCH_COUNT;
    const last_x = (SWATCH_COUNT - 1) * pitch + (pitch - pm.control_gap) / 2;
    try testing.expectEqual(pxt.rgbaOf(.white, true), ps.get(last_x, d.h / 2));
    // Cells unchanged.
    cp.control.invalidate(.measure);
    const cd = cp.control.measure(.{ .w = 80, .h = 20 }, core.layout.cell);
    try testing.expectEqual(COLOR_PICKER_W, cd.w);
    try testing.expectEqual(COLOR_PICKER_H, cd.h);
}
