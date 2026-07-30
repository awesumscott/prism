//! `Image` — a placeholder image view (WPF Image / GtkImage / NSImageView).
//!
//! Since prism's render target is a cell `Surface` (no real bitmaps yet), this renders a
//! **bordered placeholder box** at the requested size with a centered marker glyph and the `alt`
//! text (or a ▦ symbol if `alt` is empty). Theme: `border` color for the box frame, `fg` for the
//! interior text.
//!
//! A pixel-Surface backend would later draw actual pixel data here — this is the cell-projection
//! face. role = `.region`. Not focusable. No native widget mapping (`widget = null`).
//!
//! **Alt text**: carried on the semantic face (`name` field) so an agent / AT can read it.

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
const glyphs = core.glyphs;

pub const Image = struct {
    control: Control,
    /// Desired width of the image box (in cells). 0 ⇒ take all available width.
    desired_w: u16 = 0,
    /// Desired height of the image box (in cells). 0 ⇒ take all available height (min 3).
    desired_h: u16 = 0,
    /// Alt text / description (also mirrored to `control.name` for the semantic projection).
    alt: []const u8 = "",
    /// Per-instance foreground override for the interior marker. `.default` ⇒ theme fg.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — no native widget (cell placeholder; pixel backend maps this later)
        .owner_draw = true,
    };

    pub fn init(alt: []const u8) Image {
        return .{
            .control = .{ .vtable = &vtable, .role = .region, .name = alt },
            .alt = alt,
        };
    }

    /// Construct with an explicit cell size. 0 in either dimension ⇒ fills available.
    pub fn initSized(alt: []const u8, w: u16, h: u16) Image {
        return .{
            .control = .{ .vtable = &vtable, .role = .region, .name = alt },
            .alt = alt,
            .desired_w = w,
            .desired_h = h,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Image = @fieldParentPtr("control", c);
        const w: u16 = if (self.desired_w > 0) @min(self.desired_w, avail.w) else avail.w;
        // Minimum sensible height: 3 rows (top border, content, bottom border).
        const min_h: u16 = 3 * ctx.line_height;
        const h: u16 = if (avail.h == 0)
            0
        else if (self.desired_h > 0)
            @min(self.desired_h, avail.h)
        else
            @max(@min(avail.h, 8), min_h); // default: 8 rows, at least 3
        return .{ .w = w, .h = h };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Image = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;

        const border_col = s.theme.color(.border);
        const inner_col: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const tier = glyphs.current();

        // ── Draw the border box ───────────────────────────────────────────────────────────────────
        // Corner and edge glyphs (ascii7 fallback).
        const tl: []const u8 = if (tier == .ascii7) "+" else "\xe2\x94\x8c"; // ┌
        const tr: []const u8 = if (tier == .ascii7) "+" else "\xe2\x94\x90"; // ┐
        const bl: []const u8 = if (tier == .ascii7) "+" else "\xe2\x94\x94"; // └
        const br: []const u8 = if (tier == .ascii7) "+" else "\xe2\x94\x98"; // ┘
        const hz: []const u8 = if (tier == .ascii7) "-" else "\xe2\x94\x80"; // ─
        const vt: []const u8 = if (tier == .ascii7) "|" else "\xe2\x94\x82"; // │

        const x0 = r.x;
        const y0 = r.y;
        const x1: u16 = r.x +| r.w -| 1; // last column
        const y1: u16 = r.y +| r.h -| 1; // last row
        const x_end = r.x +| r.w;

        // Top border
        _ = render.drawText(s, x0, y0, x0 + 1, tl, border_col);
        var bx = x0 + 1;
        while (bx < x1) : (bx += 1) {
            _ = render.drawText(s, bx, y0, bx + 1, hz, border_col);
        }
        if (r.w >= 2) _ = render.drawText(s, x1, y0, x1 + 1, tr, border_col);

        // Bottom border (only if height >= 2)
        if (r.h >= 2) {
            _ = render.drawText(s, x0, y1, x0 + 1, bl, border_col);
            bx = x0 + 1;
            while (bx < x1) : (bx += 1) {
                _ = render.drawText(s, bx, y1, bx + 1, hz, border_col);
            }
            if (r.w >= 2) _ = render.drawText(s, x1, y1, x1 + 1, br, border_col);
        }

        // Side verticals (rows between top and bottom border)
        var by = y0 + 1;
        while (by < y1) : (by += 1) {
            _ = render.drawText(s, x0, by, x0 + 1, vt, border_col);
            if (r.w >= 2) _ = render.drawText(s, x1, by, x1 + 1, vt, border_col);
        }

        // ── Draw interior marker + alt text (centered on the middle row) ─────────────────────────
        if (r.h >= 3 and r.w >= 3) {
            const mid_y: u16 = y0 + r.h / 2;
            // Compose: [marker_glyph] [alt text] (space-separated if alt is non-empty)
            const marker: []const u8 = if (tier == .ascii7) "[?]" else "\xe2\x96\xa6"; // ▦
            // Measure and center within the inner area [x0+1 .. x1).
            const inner_w: u16 = if (r.w >= 3) r.w - 2 else 0;
            if (inner_w == 0) return;

            // Draw marker at the inner left; if there's room, draw alt text beside it.
            const inner_x0 = x0 + 1;
            const inner_x_end = x_end -| 1;
            if (self.alt.len == 0) {
                // Just the marker, centered.
                const marker_w: u16 = if (tier == .ascii7) 3 else 1;
                const pad: u16 = if (inner_w > marker_w) (inner_w - marker_w) / 2 else 0;
                _ = render.drawText(s, inner_x0 +| pad, mid_y, inner_x_end, marker, inner_col);
            } else {
                // Marker + space + alt text, left-aligned inside the box.
                const mx = render.drawText(s, inner_x0, mid_y, inner_x_end, marker, inner_col);
                if (mx < inner_x_end) {
                    const sx = render.drawText(s, mx, mid_y, inner_x_end, " ", inner_col);
                    _ = render.drawText(s, sx, mid_y, inner_x_end, self.alt, inner_col);
                }
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors other owner_draw controls). Engages only on opt-in + a
    /// pixel-capable theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const Image, theme: *const Theme) bool {
        return self.control.paintEngages(theme);
    }

    /// Pixel-paint vtable body (rendering Projection 2 — a bordered placeholder). Draws an etched
    /// frame around the control rect and the marker ("[?]") + alt text in the interior — the pixel
    /// equivalent of the cell border-box + marker glyph. Layout mirrors `renderFn`: marker-only is
    /// centred horizontally; marker + alt text is left-aligned inside the frame. No-op when paint
    /// does not engage (cell-only theme / opt-out — the cell `renderFn` remains the primary path).
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Image = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const r = pc.r;

        // 1) Fill background first so the border frame has a clean surface.
        const bg = painter.resolveColor(.default, true);
        painter.fillRect(r, bg);

        // 2) Etched frame — the pixel-mode border box (mirrors the cell border-drawing chars).
        //    Uses the raised bevel pair so the groove reads naturally on any theme background.
        const bevel = painter.bevelPairPx(theme, .raised);
        painter.etchedFrame(r, bevel.light, bevel.dark);

        // 3) Interior content: inset by 2px for the two-line etched frame on each side.
        if (r.w <= 4 or r.h <= 4) return;
        const inner = PixelRect{ .x = r.x +| 2, .y = r.y +| 2, .w = r.w -| 4, .h = r.h -| 4 };
        const lh = @as(u32, painter.ps.metrics.line_height);
        if (lh == 0 or inner.h < lh) return;

        // Resolve foreground: respects per-instance override (mirrors renderFn's inner_col logic).
        const fg = painter.resolveColor(self.fg, false);

        // Centre the content band vertically in the inner area (mirrors renderFn's mid_y).
        const mid_y = inner.y +| pixel_surface.centerOffset(inner.h, lh);

        // ASCII marker — the pixel font renders "[?]" reliably at any size.
        const marker = "[?]";
        if (self.alt.len == 0) {
            // Just the marker, centred horizontally (mirrors renderFn's centered marker path).
            const tw = @as(u32, painter.ps.metrics.textWidth(null, marker));
            const tx = inner.x +| pixel_surface.centerOffset(inner.w, tw);
            painter.drawText(tx, mid_y, marker, fg, bg);
        } else {
            // Marker + space + alt text, left-aligned inside the frame (mirrors renderFn's left path).
            const marker_w = @as(u32, painter.ps.metrics.textWidth(null, marker));
            const space_w = @as(u32, painter.ps.metrics.textWidth(null, " "));
            painter.drawText(inner.x, mid_y, marker, fg, bg);
            painter.drawText(inner.x +| marker_w +| space_w, mid_y, self.alt, fg, bg);
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Image: measures to desired_w/desired_h when set" {
    var img = Image.initSized("logo", 10, 5);
    const d = img.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 10), d.w);
    try testing.expectEqual(@as(u16, 5), d.h);
}

test "Image: with no desired size, fills available (capped at 8 rows default)" {
    var img = Image.init("photo");
    const d = img.control.measure(.{ .w = 30, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 30), d.w);
    try testing.expectEqual(@as(u16, 8), d.h); // default: @min(avail=20, 8)
}

test "Image: avail h=0 → zero height" {
    var img = Image.init("x");
    const d = img.control.measure(.{ .w = 10, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Image: alt text mirrored to control.name for semantic projection" {
    const img = Image.init("a cat");
    try testing.expectEqualStrings("a cat", img.control.name);
    try testing.expectEqualStrings("a cat", img.alt);
}

test "Image: role = .region, not focusable, no native widget" {
    const img = Image.init("x");
    try testing.expectEqual(core.Role.region, img.control.role);
    try testing.expect(img.control.on_key == null);
    try testing.expect(img.control.vtable.widget == null);
}

test "Image: renders border corners into surface" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7); // deterministic
    defer glyphs.mode = saved;

    var img = Image.initSized("test", 6, 4);
    _ = img.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    img.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 4 });
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    img.control.render(&s);

    // Top-left and top-right corners
    try testing.expectEqualStrings("+", s.at(0, 0).glyph());
    try testing.expectEqualStrings("+", s.at(5, 0).glyph());
    // Bottom-left and bottom-right corners
    try testing.expectEqualStrings("+", s.at(0, 3).glyph());
    try testing.expectEqualStrings("+", s.at(5, 3).glyph());
    // Top and bottom edges
    try testing.expectEqualStrings("-", s.at(1, 0).glyph());
    try testing.expectEqualStrings("-", s.at(1, 3).glyph());
    // Side verticals
    try testing.expectEqualStrings("|", s.at(0, 1).glyph());
    try testing.expectEqualStrings("|", s.at(5, 1).glyph());
}

test "Image: renders placeholder at the requested size (box spans w×h)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var img = Image.initSized("pic", 8, 5);
    _ = img.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    img.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 5 });
    var s = try Surface.init(testing.allocator, 8, 5);
    defer s.deinit(testing.allocator);
    img.control.render(&s);
    // The outer edges (w=8, h=5) should be border cells.
    try testing.expectEqual(s.theme.color(.border), s.at(0, 0).fg); // top-left corner
    try testing.expectEqual(s.theme.color(.border), s.at(7, 4).fg); // bottom-right corner
}

// ── S10: native pixel paint — Image (bordered placeholder box in pixel mode) ──────────────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
    .pixel = .{}, // non-null ⇒ pixel-capable ⇒ paintEngages() is true when native_paint=true
};

const cell_only_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
    // pixel = null (default) ⇒ cell-only ⇒ paintEngages() is always false
};

/// True iff at least one pixel in `pixels` is non-zero (any glyph or frame was drawn).
fn hasNonZeroPixel(pixels: []const Rgba) bool {
    for (pixels) |p| if (p != 0) return true;
    return false;
}

test "Image native paint: paintFn writes pixels (etched frame + marker visible in native mode)" {
    // A 160×64 image box arranged at the origin; native_paint = true.
    // After paintFn the pixel buffer must be non-zero: the etched frame writes bevel_light (white =
    // 0xFFFFFF non-zero) even when bg = black (0x000000 = 0). So hasNonZeroPixel catches the frame.
    const PX_W: u32 = 160;
    const PX_H: u32 = 64;
    var img = Image.init("logo"); // non-empty alt so the left-aligned path exercises too
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = @intCast(PX_W), .h = @intCast(PX_H) };

    var pixels = [_]Rgba{0} ** (PX_W * PX_H);
    var ps = PixelSurface{
        .pixels = &pixels,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &pixel_surface.default_pixel_theme,
        .metrics = pixel_surface.font8x8_metrics,
    };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    img.control.paint(&painter, img.control.rect, &native_test_theme);

    // paintFn must have written pixels (the etched frame hits bevel_light = white = non-zero).
    try testing.expect(hasNonZeroPixel(&pixels));
}

test "Image native paint: no-alt marker path writes pixels (centered marker in empty Image)" {
    // Same as above but with an empty alt string, exercises the centred-marker path.
    const PX_W: u32 = 120;
    const PX_H: u32 = 48;
    var img = Image.init(""); // empty alt ⇒ centred "[?]" path
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = @intCast(PX_W), .h = @intCast(PX_H) };

    var pixels = [_]Rgba{0} ** (PX_W * PX_H);
    var ps = PixelSurface{
        .pixels = &pixels,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &pixel_surface.default_pixel_theme,
        .metrics = pixel_surface.font8x8_metrics,
    };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    img.control.paint(&painter, img.control.rect, &native_test_theme);

    try testing.expect(hasNonZeroPixel(&pixels));
}

test "Image native paint: a cell-only theme (pixel == null) does NOT engage (no pixel writes)" {
    // With a cell-only theme, paintEngages() returns false → paintFn is a no-op → no pixels written.
    const PX_W: u32 = 120;
    const PX_H: u32 = 48;
    var img = Image.init("x");
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = @intCast(PX_W), .h = @intCast(PX_H) };

    try testing.expect(!img.paintEngages(&cell_only_theme)); // guard: confirms no-engage

    var pixels = [_]Rgba{0} ** (PX_W * PX_H);
    var ps = PixelSurface{
        .pixels = &pixels,
        .width = PX_W,
        .height = PX_H,
        .pitch = PX_W,
        .theme = &pixel_surface.default_pixel_theme,
        .metrics = pixel_surface.font8x8_metrics,
    };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = PX_W, .h = PX_H });
    img.control.paint(&painter, img.control.rect, &cell_only_theme);

    // No pixels written (cell theme: paintFn bailed out immediately).
    try testing.expect(!hasNonZeroPixel(&pixels));
}

test "Image native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    // native_paint = false (default) → cell renderFn is the only active path.
    // Verifies the paint vtable does NOT disturb the cell projection when not engaged.
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var img = Image.initSized("test", 6, 4); // native_paint = false (default)
    _ = img.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    img.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 4 });
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    img.control.render(&s);

    // Cell border corners must still be present (same expectations as the pre-paint test).
    try testing.expectEqualStrings("+", s.at(0, 0).glyph());
    try testing.expectEqualStrings("+", s.at(5, 0).glyph());
    try testing.expectEqualStrings("+", s.at(0, 3).glyph());
    try testing.expectEqualStrings("+", s.at(5, 3).glyph());
}

test "Image: hasPaint() is true (paint vtable present — paintNode takes the native branch)" {
    // Regression guard: paintFn must be wired on the vtable so hasPaint() returns true,
    // ensuring paintNode dispatches via the paint vtable (not the blank-cell flushRegion fallback).
    const img = Image.init("x");
    try testing.expect(img.control.hasPaint());
    // owner_draw must also remain set (win32 backend still needs it).
    try testing.expect(img.control.vtable.owner_draw);
}
