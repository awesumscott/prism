//! `Image` — a placeholder image view (WPF Image / GtkImage / NSImageView).
//!
//! Since prism's render target is a cell `Surface` (no real bitmaps yet), this renders a
//! **bordered placeholder box** at the requested size with a centered marker glyph and the `alt`
//! text (or a ▦ symbol if `alt` is empty). Theme: `border` color for the box frame, `fg` for the
//! interior text.
//!
//! **Pixels**: an optional borrowed source (`bindPixels` / `bindPixelSlice`: `0x00RRGGBB` words, the
//! surface's own format) is shown by the pixel paint at the largest integer scale that fits, centred
//! (`PixelPainter.blitScaled`). A cell cannot show a pixel, so the cell face stays this box. A new frame
//! written into the bound buffer is the caller's `control.invalidate(.visual)`. role = `.region`. Not focusable. No native widget mapping (`widget = null`).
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
    /// Desired width of the image box in the context's unit (cells, or pixels natively). 0 ⇒ take all available width.
    desired_w: u16 = 0,
    /// Desired height of the placeholder box in text rows (each `line_height` high: a cell, or a pixel line). 0 ⇒ 8
    /// rows. Over a bound pixel source it is pixels.
    desired_h: u16 = 0,
    /// Alt text / description. The semantic projection reads it live (`vtable.semanticName`); `control.name` keeps the construction-time copy.
    alt: []const u8 = "",
    /// Per-instance foreground override for the interior marker. `.default` ⇒ theme fg.
    fg: Color = .default,
    /// Borrowed pixel source; null ⇒ the placeholder. Set only by `bindPixels`/`bindPixelSlice` (which
    /// check the extent against the buffer) and cleared by `clearPixels`; read it with `hasSource`.
    src: ?Source = null,

    /// A borrowed `0x00RRGGBB` buffer, row-major, exactly `w * h` words (both non-zero).
    pub const Source = struct { pixels: []const u32, w: u16, h: u16 };

    /// Whether a pixel source is bound (the placeholder is shown otherwise).
    pub fn hasSource(self: *const Image) bool {
        return self.src != null;
    }

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — no native widget (cell placeholder; pixel backend maps this later)
        .owner_draw = true,
        .semanticName = semanticNameFn,
    };

    /// The projected name is the live `alt`: assigning the public field is reflected on the next walk.
    fn semanticNameFn(c: *const Control) []const u8 {
        const self: *const Image = @fieldParentPtr("control", c);
        return self.alt;
    }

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

    /// Show the app-owned `w` x `h` buffer. The extent is comptime so a mis-sized buffer is a compile error.
    /// The buffer is borrowed: it must outlive the binding. Invalidates `.measure`; a new frame written into
    /// the same buffer is the caller's `control.invalidate(.visual)`.
    pub fn bindPixels(self: *Image, comptime w: u16, comptime h: u16, buf: *const [@as(usize, w) * h]u32) void {
        if (w == 0 or h == 0) @compileError("Image.bindPixels: zero extent");
        self.src = .{ .pixels = buf, .w = w, .h = h };
        self.control.invalidate(.measure);
    }

    /// Runtime form of `bindPixels`: rejects a zero extent or `buf.len < w * h`, leaving the previous source.
    pub fn bindPixelSlice(self: *Image, w: u16, h: u16, buf: []const u32) error{BadGeometry}!void {
        if (w == 0 or h == 0) return error.BadGeometry;
        const n = @as(usize, w) * h;
        if (buf.len < n) return error.BadGeometry;
        self.src = .{ .pixels = buf[0..n], .w = w, .h = h };
        self.control.invalidate(.measure);
    }

    /// A source pixel.
    pub const Point = struct { x: u16, y: u16 };

    /// The source pixel shown at local `(x, y)` (a pointer event's coordinates, in the native look's
    /// pixels, relative to the image's shown origin): the inverse of `paintFn`'s blit, the largest integer
    /// scale that fits, centred. Null in the letterbox around it, outside the control, or with no source.
    /// For a program that sets `on_pointer_event` on its instance to make the image an emulated device's
    /// screen (a mouse, a light pen, a touch panel).
    pub fn sourcePoint(self: *const Image, x: i32, y: i32) ?Point {
        const src = self.src orelse return null;
        if (x < 0 or y < 0) return null;
        const r = self.control.rect;
        const f = self.fit(r.w, r.h) orelse return null;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux < f.ox or uy < f.oy or ux >= r.w or uy >= r.h) return null;
        const px = (ux - f.ox) / f.scale;
        const py = (uy - f.oy) / f.scale;
        if (px >= src.w or py >= src.h) return null;
        return .{ .x = @intCast(px), .y = @intCast(py) };
    }

    /// Where the source lands in a `w` x `h` area: the largest integer scale that fits (at least 1, so
    /// the picture is cropped when the area is smaller than the source), centred. `ox`/`oy` are the
    /// top-left of the scaled picture; null with no source. The one geometry the pixel paint, the
    /// inverse `sourcePoint` and the native owner-draw island share.
    pub const Fit = struct { scale: u32, ox: u32, oy: u32 };

    pub fn fit(self: *const Image, w: u32, h: u32) ?Fit {
        const src = self.src orelse return null;
        const sw: u32 = src.w;
        const sh: u32 = src.h;
        const scale = @max(1, @min(w / sw, h / sh));
        return .{
            .scale = scale,
            .ox = pixel_surface.centerOffset(w, sw * scale),
            .oy = pixel_surface.centerOffset(h, sh * scale),
        };
    }

    /// The `Image` a control is, or null for any other kind (a host walking `Control`s that must treat
    /// an Image specially, as the native owner-draw island does).
    pub fn fromControl(c: *const Control) ?*const Image {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    /// Rasterize the bound source into `out` (`w * h` words, `0x00RRGGBB`): `bg` everywhere, then the
    /// source at its `fit`, nearest-neighbour, cropped to the area. For a host that blits a client-sized
    /// DIB (the Win32 owner-draw island). False, with `out` untouched, when there is no source or `out`
    /// is shorter than `w * h`.
    pub fn renderSourceInto(self: *const Image, out: []u32, w: u32, h: u32, bg: u32) bool {
        const f = self.fit(w, h) orelse return false;
        if (out.len < @as(usize, w) * h) return false;
        @memset(out[0 .. @as(usize, w) * h], bg);
        const src = self.src.?; // `fit` returned non-null
        const sw: u32 = src.w;
        const sh: u32 = src.h;
        const x1 = @min(w, f.ox +| sw *| f.scale);
        const y1 = @min(h, f.oy +| sh *| f.scale);
        var y = f.oy;
        while (y < y1) : (y += 1) {
            const src_row = src.pixels[((y - f.oy) / f.scale) * sw ..][0..sw];
            const drow = out[@as(usize, y) * w ..][0..w];
            var x = f.ox;
            while (x < x1) : (x += 1) drow[x] = src_row[(x - f.ox) / f.scale];
        }
        return true;
    }

    /// Drop the pixel source; the control returns to the placeholder. Invalidates `.measure`.
    pub fn clearPixels(self: *Image) void {
        self.src = null;
        self.control.invalidate(.measure);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Image = @fieldParentPtr("control", c);
        if (ctx.pixel != null and self.src != null) {
            // A pixel source: its own extent unless the app named one, clamped to what is offered.
            const pw: u16 = if (self.desired_w > 0) self.desired_w else self.src.?.w;
            const ph: u16 = if (self.desired_h > 0) self.desired_h else self.src.?.h;
            return .{ .w = @min(pw, avail.w), .h = @min(ph, avail.h) };
        }
        const w: u16 = if (self.desired_w > 0) @min(self.desired_w, avail.w) else avail.w;
        // The placeholder is text rows: `desired_h` of them (default 8), each one line high in this context's unit,
        // never more than is offered (a frame needs 3 rows, but a smaller offer is not exceeded).
        const rows: u16 = if (self.desired_h > 0) self.desired_h else 8;
        return .{ .w = w, .h = @min(rows *| ctx.line_height, avail.h) };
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
        _ = render.drawText(s, x0, y0, x0 +| 1, tl, border_col);
        var bx = x0 +| 1;
        while (bx < x1) : (bx += 1) {
            _ = render.drawText(s, bx, y0, bx +| 1, hz, border_col);
        }
        if (r.w >= 2) _ = render.drawText(s, x1, y0, x1 +| 1, tr, border_col);

        // Bottom border (only if height >= 2)
        if (r.h >= 2) {
            _ = render.drawText(s, x0, y1, x0 +| 1, bl, border_col);
            bx = x0 +| 1;
            while (bx < x1) : (bx += 1) {
                _ = render.drawText(s, bx, y1, bx +| 1, hz, border_col);
            }
            if (r.w >= 2) _ = render.drawText(s, x1, y1, x1 +| 1, br, border_col);
        }

        // Side verticals (rows between top and bottom border)
        var by = y0 +| 1;
        while (by < y1) : (by += 1) {
            _ = render.drawText(s, x0, by, x0 +| 1, vt, border_col);
            if (r.w >= 2) _ = render.drawText(s, x1, by, x1 +| 1, vt, border_col);
        }

        // ── Draw interior marker + alt text (centered on the middle row) ─────────────────────────
        if (r.h >= 3 and r.w >= 3) {
            const mid_y: u16 = y0 +| r.h / 2;
            // Compose: [marker_glyph] [alt text] (space-separated if alt is non-empty)
            const marker: []const u8 = if (tier == .ascii7) "[?]" else "\xe2\x96\xa6"; // ▦
            // Measure and center within the inner area [x0+1 .. x1).
            const inner_w: u16 = if (r.w >= 3) r.w - 2 else 0;
            if (inner_w == 0) return;

            // Draw marker at the inner left; if there's room, draw alt text beside it.
            const inner_x0 = x0 +| 1;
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

        // A pixel source replaces the placeholder: the largest integer scale that fits (at least 1,
        // clipped when the rect is smaller than the source), centred.
        if (self.fit(r.w, r.h)) |f| {
            const src = self.src.?; // `fit` returned non-null
            const sw: u32 = src.w;
            const sh: u32 = src.h;
            const scale = f.scale;
            const dw = sw * scale;
            const dh = sh * scale;
            const dst = PixelRect{
                .x = r.x +| f.ox,
                .y = r.y +| f.oy,
                .w = @min(dw, r.w),
                .h = @min(dh, r.h),
            };
            painter.blitScaled(dst, src.pixels, sw, sh, scale);
            return;
        }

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
            const tw = @as(u32, painter.ps.metrics.textWidth(marker));
            const tx = inner.x +| pixel_surface.centerOffset(inner.w, tw);
            painter.drawText(tx, mid_y, marker, fg, bg);
        } else {
            // Marker + space + alt text, left-aligned inside the frame (mirrors renderFn's left path).
            const marker_w = @as(u32, painter.ps.metrics.textWidth(marker));
            const space_w = @as(u32, painter.ps.metrics.textWidth(" "));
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

test "Image: alt text is the projected name, and reassigning `alt` is followed" {
    var img = Image.init("a cat");
    try testing.expectEqualStrings("a cat", img.alt);
    try testing.expectEqualStrings("a cat", img.control.vtable.semanticName.?(&img.control));
    img.alt = "a dog";
    try testing.expectEqualStrings("a dog", img.control.vtable.semanticName.?(&img.control));
    var v = @import("../semantic/text_sink.zig").SemanticText{};
    @import("../semantic/projection.zig").semanticView(&img.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "\"a dog\"") != null);
}

test "Image: role = .region, not focusable, no native widget" {
    const img = Image.init("x");
    try testing.expectEqual(core.Role.region, img.control.role);
    try testing.expect(!img.control.takesKeys());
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

    var pixels: [PX_W * PX_H]Rgba = @splat(0);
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

    var pixels: [PX_W * PX_H]Rgba = @splat(0);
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

    try testing.expect(!img.control.paintEngages(&cell_only_theme)); // guard: confirms no-engage

    var pixels: [PX_W * PX_H]Rgba = @splat(0);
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

// ── pixel source (rendering-projections.md "Pixel hosts" item 7) ──────────────────────────────────

fn testSurface(pixels: []Rgba, w: u32, h: u32) PixelSurface {
    return .{
        .pixels = pixels,
        .width = w,
        .height = h,
        .pitch = w,
        .theme = &pixel_surface.default_pixel_theme,
        .metrics = pixel_surface.font8x8_metrics,
    };
}

fn paintImage(img: *Image, ps: *PixelSurface, clip: PixelRect) void {
    var painter = PixelPainter.init(ps, clip);
    img.control.paint(&painter, img.control.rect, &native_test_theme);
}

test "Image pixels: a source paints differently from none, and its centre is the source color exactly" {
    var fb: [320 * 240]u32 = undefined;
    @memset(&fb, 0x00123456);
    var img = Image.init("fb");
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = 320, .h = 240 };

    var with_buf: [320 * 240]Rgba = @splat(0);
    var without_buf: [320 * 240]Rgba = @splat(0);
    var ps_without = testSurface(&without_buf, 320, 240);
    paintImage(&img, &ps_without, .{ .x = 0, .y = 0, .w = 320, .h = 240 });

    img.bindPixels(320, 240, &fb);
    var ps_with = testSurface(&with_buf, 320, 240);
    paintImage(&img, &ps_with, .{ .x = 0, .y = 0, .w = 320, .h = 240 });

    try testing.expect(!std.mem.eql(Rgba, &with_buf, &without_buf));
    try testing.expectEqual(@as(Rgba, 0x00123456), ps_with.get(160, 120));
}

test "Image pixels: an integer scale covers each source pixel with exactly its block" {
    const src = [_]u32{ 0x00AA0000, 0x0000BB00, 0x000000CC, 0x00DDDD00 };
    var img = Image.init("");
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 4 };
    img.bindPixels(2, 2, &src);
    var buf: [16]Rgba = @splat(0);
    var ps = testSurface(&buf, 4, 4);
    paintImage(&img, &ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    var y: u32 = 0;
    while (y < 4) : (y += 1) {
        var x: u32 = 0;
        while (x < 4) : (x += 1) {
            try testing.expectEqual(@as(Rgba, src[(y / 2) * 2 + x / 2]), ps.get(x, y));
        }
    }
}

test "Image pixels: nothing is written outside the painter clip, something inside" {
    const canary: Rgba = 0x00FEDCBA;
    const src: [16]u32 = @splat(0x00112233);
    var img = Image.init("");
    img.control.native_paint = true;
    img.control.rect = .{ .x = 4, .y = 4, .w = 8, .h = 8 };
    img.bindPixels(4, 4, &src);
    var buf: [256]Rgba = @splat(canary);
    var ps = testSurface(&buf, 16, 16);
    const clip = PixelRect{ .x = 6, .y = 6, .w = 3, .h = 3 };
    paintImage(&img, &ps, clip);
    var inside_changed = false;
    var y: u32 = 0;
    while (y < 16) : (y += 1) {
        var x: u32 = 0;
        while (x < 16) : (x += 1) {
            if (clip.contains(x, y)) {
                if (ps.get(x, y) != canary) inside_changed = true;
            } else try testing.expectEqual(canary, ps.get(x, y));
        }
    }
    try testing.expect(inside_changed);
}

test "Image pixels: bindPixelSlice rejects a short buffer and keeps the previous source" {
    var buf: [16]u32 = @splat(0x00010203);
    var other: [4]u32 = @splat(0x00FFFFFF);
    var img = Image.init("");
    try img.bindPixelSlice(2, 2, &other);
    try testing.expectError(error.BadGeometry, img.bindPixelSlice(4, 4, buf[0..15]));
    try testing.expectEqual(@as(u16, 2), img.src.?.w);
    try testing.expectEqual(@as(u32, 0x00FFFFFF), img.src.?.pixels[0]);
    try testing.expectError(error.BadGeometry, img.bindPixelSlice(0, 4, buf[0..16]));
    try img.bindPixelSlice(4, 4, buf[0..16]);
    try testing.expectEqual(@as(u16, 4), img.src.?.w);
    img.clearPixels();
    try testing.expect(!img.hasSource());
}

test "Image pixels: a new frame in the bound buffer shows only after invalidate(.visual)" {
    const Scheduler = @import("../scheduling/scheduling.zig").Scheduler;
    var fb: [16]u32 = @splat(0x00111111);
    var img = Image.init("");
    img.control.native_paint = true;
    img.bindPixels(4, 4, &fb);
    const m = core.PixelMetrics{};
    var sched = Scheduler.init(&img.control);
    sched.ctx = .{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &m };
    const area = Rect{ .x = 0, .y = 0, .w = 4, .h = 4 };
    var buf: [16]Rgba = @splat(0);
    var ps = testSurface(&buf, 4, 4);
    const clip = PixelRect{ .x = 0, .y = 0, .w = 4, .h = 4 };

    try testing.expect(sched.frameLayout(area));
    paintImage(&img, &ps, clip);
    try testing.expectEqual(@as(Rgba, 0x00111111), ps.get(1, 1));

    fb[5] = 0x00222222; // pixel (1,1): written, not yet announced
    try testing.expect(!sched.frameLayout(area)); // idle
    img.control.invalidate(.visual);
    try testing.expect(sched.frameLayout(area));
    paintImage(&img, &ps, clip);
    try testing.expectEqual(@as(Rgba, 0x00222222), ps.get(1, 1));
}

test "Image pixels: measure under a pixel context is the source extent clamped to avail; cell ctx unchanged" {
    var fb: [12]u32 = @splat(0);
    var img = Image.init("x");
    img.bindPixels(4, 3, &fb);
    const m = core.PixelMetrics{};
    const pctx: core.LayoutContext = .{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &m };
    const d = img.control.measure(.{ .w = 100, .h = 100 }, pctx);
    try testing.expectEqual(@as(u16, 4), d.w);
    try testing.expectEqual(@as(u16, 3), d.h);
    img.control.invalidate(.measure);
    const clamped = img.control.measure(.{ .w = 2, .h = 100 }, pctx);
    try testing.expectEqual(@as(u16, 2), clamped.w);
    // The cell measure ignores the source: default 8-row placeholder.
    img.control.invalidate(.measure);
    const cd = img.control.measure(.{ .w = 30, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 30), cd.w);
    try testing.expectEqual(@as(u16, 8), cd.h);
}

test "Image.sourcePoint: the blit centre is the source centre, the letterbox is null, a scale maps blocks back" {
    var src5: [25]u32 = @splat(0);
    var img = Image.init("");
    img.control.rect = .{ .x = 0, .y = 0, .w = 15, .h = 15 }; // 5x5 at scale 3 fills it
    try testing.expectEqual(@as(?Image.Point, null), img.sourcePoint(7, 7)); // no source bound
    img.bindPixels(5, 5, &src5);
    try testing.expectEqual(Image.Point{ .x = 2, .y = 2 }, img.sourcePoint(7, 7).?);
    try testing.expectEqual(Image.Point{ .x = 0, .y = 0 }, img.sourcePoint(0, 0).?);
    try testing.expectEqual(Image.Point{ .x = 4, .y = 4 }, img.sourcePoint(14, 14).?);
    try testing.expectEqual(Image.Point{ .x = 1, .y = 0 }, img.sourcePoint(3, 2).?);
    try testing.expectEqual(@as(?Image.Point, null), img.sourcePoint(15, 7)); // outside
    try testing.expectEqual(@as(?Image.Point, null), img.sourcePoint(-1, 7)); // a drag past the edge

    // 4x2 in 20x10: scale 5, 20x10 blit, no letterbox on y, none on x; make it letterboxed: 4x4 in 20x10.
    var src44: [16]u32 = @splat(0);
    var lb = Image.init("");
    lb.control.rect = .{ .x = 3, .y = 5, .w = 20, .h = 10 }; // arranged position is not the origin of local coordinates
    lb.bindPixels(4, 4, &src44); // scale 2 (10 / 4), an 8x8 blit centred: x from 6, y from 1
    try testing.expectEqual(@as(?Image.Point, null), lb.sourcePoint(5, 4)); // left letterbox
    try testing.expectEqual(@as(?Image.Point, null), lb.sourcePoint(14, 4)); // right letterbox
    try testing.expectEqual(@as(?Image.Point, null), lb.sourcePoint(8, 0)); // above the blit
    try testing.expectEqual(@as(?Image.Point, null), lb.sourcePoint(8, 9)); // below it
    try testing.expectEqual(Image.Point{ .x = 0, .y = 0 }, lb.sourcePoint(6, 1).?);
    try testing.expectEqual(Image.Point{ .x = 3, .y = 3 }, lb.sourcePoint(13, 8).?);
    try testing.expectEqual(Image.Point{ .x = 2, .y = 1 }, lb.sourcePoint(10, 3).?);
}

test "Image.sourcePoint agrees with where the blit paints each source pixel" {
    const src = [_]u32{ 0x00AA0000, 0x0000BB00, 0x000000CC, 0x00DDDD00 };
    var img = Image.init("");
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = 7, .h = 5 }; // 2x2 at scale 2, centred: x from 1, y from 0 (5 - 4 = 1 / 2)
    img.bindPixels(2, 2, &src);
    var buf: [35]Rgba = @splat(0);
    var ps = testSurface(&buf, 7, 5);
    paintImage(&img, &ps, .{ .x = 0, .y = 0, .w = 7, .h = 5 });
    var y: i32 = 0;
    while (y < 5) : (y += 1) {
        var x: i32 = 0;
        while (x < 7) : (x += 1) {
            if (img.sourcePoint(x, y)) |p| {
                try testing.expectEqual(@as(Rgba, src[@as(usize, p.y) * 2 + p.x]), ps.get(@intCast(x), @intCast(y)));
            }
        }
    }
    try testing.expect(img.sourcePoint(3, 2) != null);
    try testing.expect(img.sourcePoint(0, 2) == null);
}

test "Image.renderSourceInto: the DIB the native island blits matches the pixel paint, bg in the letterbox" {
    const src = [_]u32{ 0x00AA0000, 0x0000BB00, 0x000000CC, 0x00DDDD00 };
    var img = Image.init("");
    img.control.native_paint = true;
    img.control.rect = .{ .x = 0, .y = 0, .w = 7, .h = 5 };
    img.bindPixels(2, 2, &src);
    var buf: [35]Rgba = @splat(0);
    var ps = testSurface(&buf, 7, 5);
    paintImage(&img, &ps, .{ .x = 0, .y = 0, .w = 7, .h = 5 });
    var out: [35]u32 = @splat(0);
    try testing.expect(img.renderSourceInto(&out, 7, 5, 0x00FEDCBA));
    var inside: usize = 0;
    var y: u32 = 0;
    while (y < 5) : (y += 1) {
        var x: u32 = 0;
        while (x < 7) : (x += 1) {
            if (img.sourcePoint(@intCast(x), @intCast(y)) != null) {
                inside += 1;
                try testing.expectEqual(@as(u32, ps.get(x, y)), out[y * 7 + x]);
            } else try testing.expectEqual(@as(u32, 0x00FEDCBA), out[y * 7 + x]);
        }
    }
    try testing.expectEqual(@as(usize, 16), inside); // the 4x4 blit
}

test "Image.renderSourceInto: a smaller area crops, and no source or a short buffer is refused untouched" {
    const src = [_]u32{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    var img = Image.init("");
    var out: [4]u32 = @splat(0xEE);
    try testing.expect(!img.renderSourceInto(&out, 2, 2, 0)); // no source
    img.bindPixels(3, 3, &src);
    try testing.expect(!img.renderSourceInto(out[0..3], 2, 2, 0)); // short
    try testing.expectEqual(@as(u32, 0xEE), out[0]);
    try testing.expect(img.renderSourceInto(&out, 2, 2, 0)); // scale 1, cropped to the top-left 2x2
    try testing.expectEqualSlices(u32, &.{ 1, 2, 4, 5 }, &out);
}

test "Image.fromControl: an Image is found, any other control is not" {
    var img = Image.init("");
    try testing.expect(Image.fromControl(&img.control) == &img);
    var sp = @import("separator.zig").Separator.init();
    try testing.expect(Image.fromControl(&sp.control) == null);
}

test "Image placeholder: rows go through line_height and the measure never exceeds avail (01M970B8H)" {
    var img = Image.init("x");
    const m = core.PixelMetrics{};
    const pctx: core.LayoutContext = .{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &m };
    // No source, default 8 rows of 8 px, offered plenty.
    try testing.expectEqual(@as(u16, 64), img.control.measure(.{ .w = 100, .h = 200 }, pctx).h);
    // Offered less than 3 rows: not exceeded.
    img.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 10), img.control.measure(.{ .w = 100, .h = 10 }, pctx).h);
    // desired_h is rows too.
    img.desired_h = 2;
    img.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 16), img.control.measure(.{ .w = 100, .h = 200 }, pctx).h);
    // Cells unchanged.
    img.desired_h = 0;
    img.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 8), img.control.measure(.{ .w = 30, .h = 20 }, core.layout.cell).h);
}
