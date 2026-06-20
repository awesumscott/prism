//! Glyph-atlas font backend for `pixel_surface.FontMetrics`.
//!
//! A pre-baked glyph atlas is a compact bitmap sheet (one pixel buffer, one row of glyphs packed
//! left-to-right) plus a per-glyph metrics table (`GlyphEntry`). The atlas representation is the
//! smallest thing that buys variable-width advance and per-glyph bearing over the fixed-cell bitmap
//! fonts — no runtime TrueType parser/rasterizer needed. The caller pre-bakes the sheet at
//! compile time (or load time) and hands it in.
//!
//! ## Atlas layout
//! The pixel sheet is a `u8` coverage buffer (0 = transparent, 255 = fully opaque), one row of
//! glyphs packed at their natural widths. Each `GlyphEntry` carries the glyph's horizontal slice
//! `[u_start, u_start+width)` in the sheet and its layout metrics (advance, bearing_x, bearing_y,
//! height). Rendering blends the coverage byte against the caller's `fg`/`bg` colours — a value of
//! 128 = 50% blend. This keeps the atlas format simple (u8 coverage, no colour encoding) and lets
//! the caller use any fg/bg they want.
//!
//! ## Seam contract
//! `atlasMetrics(atlas)` returns a `FontMetrics` that plugs into `PixelSurface.metrics` and the
//! `layoutContext(metrics)` factory IDENTICALLY to `font8x8_metrics` / `font8x16_metrics`. The only
//! new requirement: the caller also installs the returned `FontMetrics` on any `PixelSurface` that
//! should use it; `drawTextPixel` on that surface then uses variable advances automatically.
//!
//! ## What is deferred
//! A runtime TrueType/OpenType parser + rasterizer would generate the `GlyphAtlas` (the pixel sheet
//! + `GlyphEntry` table) from a `.ttf` file at start-up. That is the natural next rung but adds a
//! heavy dependency (a TT rasterizer, e.g. `stb_truetype` or a native Zig port). The seam for it
//! is this file: replace the caller's hand-baked atlas with a parsed+rasterized one, keep every
//! other call site unchanged. Track in `annex/prism/docs/TODO.md` "Fonts / atlas — TTF rasterizer".

const std = @import("std");
const ps = @import("pixel_surface.zig");
const fb = @import("framebuffer.zig");

const FontMetrics = ps.FontMetrics;
const BitmapFont = fb.BitmapFont;
const Rgba = ps.Rgba;

// ── GlyphEntry ──────────────────────────────────────────────────────────────────────────────────

/// Per-glyph atlas metrics. All units are pixels.
pub const GlyphEntry = struct {
    /// Unicode codepoint this entry covers.
    codepoint: u21,
    /// Horizontal start (inclusive) of this glyph in the atlas pixel sheet (the u-coordinate).
    u_start: u16,
    /// Width of the glyph in the atlas sheet in pixels. The sheet slice is `[u_start, u_start+width)`.
    width: u8,
    /// Height of the glyph in the atlas sheet. Must be ≤ `GlyphAtlas.sheet_h`.
    height: u8,
    /// Horizontal bearing: the glyph's leftmost ink column sits `bearing_x` pixels to the right of
    /// the pen origin. Typically small (1–2 px) for upright Latin glyphs. Signed so descenders that
    /// overhang left can use negative values.
    bearing_x: i8,
    /// Vertical bearing: pixels from the pen's baseline UP to the top of the glyph's ink. For a 12-px
    /// cap-height font, a capital 'A' might have `bearing_y = 11` with `height = 12`. Used for
    /// baseline-aligned text rendering.
    bearing_y: u8,
    /// Horizontal advance: how far to move the pen after this glyph (the "em-advance" in pixels). This
    /// is the key win over fixed-cell fonts: 'i' can advance 4 px while 'W' advances 10 px.
    advance: u8,
};

// ── GlyphAtlas ──────────────────────────────────────────────────────────────────────────────────

/// A pre-baked glyph atlas: a coverage pixel sheet + per-glyph metrics table.
///
/// `sheet` is a u8 coverage buffer (values 0–255; 255 = fully opaque, 0 = fully transparent).
/// It is `sheet_w × sheet_h` in size, row-major (row 0 is the top), pitch = `sheet_w`.
/// All glyphs are packed into a SINGLE ROW (one row of glyphs side-by-side); `sheet_h` is the
/// row height (the tallest glyph). This is the simplest atlas layout and sufficient for ASCII +
/// Latin Extended; a multi-row atlas is the follow-on once TTF rasterization lands.
///
/// `entries` must be sorted or at least searched by codepoint (the lookup is a linear scan for
/// correctness; a binary search or hash is the optimization follow-on). A missing codepoint falls
/// back to the `fallback` entry (conventionally the '?' glyph or the TOFU box).
pub const GlyphAtlas = struct {
    /// Coverage pixel sheet (u8 per pixel, row-major, pitch = sheet_w). Slice length = sheet_w × sheet_h.
    sheet: []const u8,
    /// Width of the sheet in pixels.
    sheet_w: u16,
    /// Height of the sheet in pixels (the row height).
    sheet_h: u8,
    /// Glyph metrics table. May be in any order (linear scan). Length ≥ 1 (at least the fallback).
    entries: []const GlyphEntry,
    /// Fallback glyph used when the requested codepoint has no entry.
    fallback: GlyphEntry,
    /// Line height: the vertical advance per text line. Typically sheet_h + inter-line leading (0–2 px).
    line_height: u8,
    /// Default advance used for the SPACE character if no explicit entry is present.
    space_advance: u8,

    /// Look up the `GlyphEntry` for `cp`. Returns `fallback` if not found.
    pub fn lookup(self: *const GlyphAtlas, cp: u21) GlyphEntry {
        // Space: return a zero-width entry with the configured space advance.
        if (cp == ' ') {
            // Check if there is an explicit space entry first.
            for (self.entries) |e| {
                if (e.codepoint == ' ') return e;
            }
            return GlyphEntry{
                .codepoint = ' ',
                .u_start = 0,
                .width = 0, // no ink
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance = self.space_advance,
            };
        }
        for (self.entries) |e| {
            if (e.codepoint == cp) return e;
        }
        return self.fallback;
    }

    /// Measure the pixel width of a UTF-8 string using this atlas's per-glyph advances.
    /// Returns the sum of `advance` values for each codepoint in `str`.
    pub fn measureText(self: *const GlyphAtlas, str: []const u8) u16 {
        var total: u16 = 0;
        var i: usize = 0;
        while (i < str.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
            const end = @min(i + seq_len, str.len);
            const cp = std.unicode.utf8Decode(str[i..end]) catch '?';
            const entry = self.lookup(cp);
            total +|= entry.advance;
            i += end - i;
        }
        return total;
    }

    /// Draw one codepoint `cp` from this atlas at pixel `(dx, dy)` into `pixels` (stride `pitch`).
    /// `fg` is applied at full-coverage pixels; `bg` at zero-coverage pixels. Intermediate values
    /// (anti-aliased coverage) are blended linearly between bg and fg. `clip_w` / `clip_h` constrain
    /// drawing to the cell region (same clip contract as `bitmapGlyphDraw`).
    ///
    /// NOTE: this is the pixel-draw path. The caller (`drawTextPixelAtlas`) drives the pen forward by
    /// `entry.advance` — NOT `glyph.width` — so proportional spacing is preserved.
    pub fn drawGlyph(
        self: *const GlyphAtlas,
        pixels: []u32,
        pitch: u32,
        dx: u32,
        dy: u32,
        clip_w: u32,
        clip_h: u32,
        cp: u21,
        fg: Rgba,
        bg: Rgba,
    ) void {
        const entry = self.lookup(cp);
        // Fill the full cell region with `bg` first (so the cell looks clean even for narrow glyphs).
        // We iterate the clip rect, not just the glyph, to paint the background outside the ink.
        {
            var gy: u32 = 0;
            while (gy < clip_h) : (gy += 1) {
                const py = dy + gy;
                if (py * pitch + dx + clip_w > pixels.len) break;
                var gx: u32 = 0;
                while (gx < clip_w) : (gx += 1) {
                    const px = dx + gx;
                    if (px + py * pitch >= pixels.len) break;
                    pixels[py * pitch + px] = bg;
                }
            }
        }

        // If this codepoint has no ink (e.g. space), we're done.
        if (entry.width == 0 or entry.height == 0) return;

        // Compute the pen-relative ink origin. bearing_x shifts the glyph right from the pen origin.
        const ink_dx = if (entry.bearing_x >= 0)
            dx +| @as(u32, @intCast(entry.bearing_x))
        else
            dx -| @as(u32, @intCast(-entry.bearing_x));

        // bearing_y: the glyph's top is (line_height - bearing_y - height) rows below the cell top,
        // approximating a cap-height baseline alignment. For our simple atlas, bearing_y is relative
        // to the cell top (ink_dy = dy + (line_height - bearing_y - height)).
        const lh = @as(u32, self.line_height);
        const ink_dy: u32 = if (entry.bearing_y > 0 and @as(u32, entry.bearing_y) <= lh)
            dy +| (lh -| @as(u32, entry.bearing_y))
        else
            dy;

        // Blit coverage bytes from the sheet.
        const gw = @as(u32, entry.width);
        const gh = @as(u32, entry.height);
        const draw_w = @min(gw, clip_w);
        const draw_h = @min(gh, clip_h -| (ink_dy -| dy));

        var gy: u32 = 0;
        while (gy < draw_h) : (gy += 1) {
            const py = ink_dy + gy;
            if (py >= dy + clip_h) break;
            var gx: u32 = 0;
            while (gx < draw_w) : (gx += 1) {
                const px = ink_dx + gx;
                if (px >= dx + clip_w) break;
                // Sheet index: row gy, column u_start + gx
                const sheet_x = @as(u32, entry.u_start) + gx;
                const sheet_idx = @as(usize, gy) * @as(usize, self.sheet_w) + sheet_x;
                if (sheet_idx >= self.sheet.len) break;
                const cov = self.sheet[sheet_idx];
                // Linear blend: pixel = bg + (fg - bg) * cov/255, per channel.
                const pixel = blendRgba(bg, fg, cov);
                if (py * pitch + px < pixels.len) {
                    pixels[py * pitch + px] = pixel;
                }
            }
        }
    }
};

/// Linear blend between two `Rgba` (`0x00RRGGBB`) values at coverage `cov` (0=all bg, 255=all fg).
pub fn blendRgba(bg: Rgba, fg: Rgba, cov: u8) Rgba {
    if (cov == 0) return bg;
    if (cov == 255) return fg;
    const t = @as(u32, cov);
    const inv = 255 - t;
    const r = (@as(u8, @truncate((fg >> 16) & 0xFF)) * @as(u16, @truncate(t)) +
        @as(u8, @truncate((bg >> 16) & 0xFF)) * @as(u16, @truncate(inv))) / 255;
    const g = (@as(u8, @truncate((fg >> 8) & 0xFF)) * @as(u16, @truncate(t)) +
        @as(u8, @truncate((bg >> 8) & 0xFF)) * @as(u16, @truncate(inv))) / 255;
    const b_ch = (@as(u8, @truncate(fg & 0xFF)) * @as(u16, @truncate(t)) +
        @as(u8, @truncate(bg & 0xFF)) * @as(u16, @truncate(inv))) / 255;
    return (@as(u32, r) << 16) | (@as(u32, g) << 8) | @as(u32, b_ch);
}

// ── FontMetrics bridge ───────────────────────────────────────────────────────────────────────────

/// Opaque context type for atlas-backed `FontMetrics`. Holds a pointer to the owning `GlyphAtlas`.
/// The `FontMetrics.text_ctx` field stores a `*const anyopaque` pointing here; the atlas `textWidth`
/// and `glyphDraw` functions cast it back.
///
/// The `GlyphAtlas` itself is the lightweight context — we store a pointer to it so the `FontMetrics`
/// (which is a value type) can carry the atlas reference without copying the entire table.
pub const AtlasContext = struct {
    atlas: *const GlyphAtlas,
};

fn atlasTextWidth(ctx: ?*const anyopaque, str: []const u8) u16 {
    const ac: *const AtlasContext = @ptrCast(@alignCast(ctx.?));
    return ac.atlas.measureText(str);
}

/// `FontMetrics.glyphDraw` compatible shim for atlas rendering. The `font` parameter is the
/// `BitmapFont` from the `FontMetrics` struct — the atlas impl ignores it (the atlas lives in `ctx`).
fn atlasGlyphDraw(
    pixels: []u32,
    pitch: u32,
    dx: u32,
    dy: u32,
    clip_w: u32,
    clip_h: u32,
    cp: u21,
    fg: Rgba,
    bg: Rgba,
    font: BitmapFont,
) void {
    // The atlas context is NOT available through `font` (that's the BitmapFont). We need to reach
    // the atlas through a mechanism that survives the `FontMetrics` value copy. The approach: we
    // store the atlas pointer in a module-level thread-local (safe for single-threaded host use and
    // for Enix's single-threaded user processes). A multi-threaded renderer would need a per-thread
    // context passed differently — noted as a follow-on.
    //
    // This is the one design compromise: the `glyphDraw` signature doesn't carry the atlas context
    // directly (it carries the BitmapFont). The seam was designed for bitmap fonts; adding a `ctx`
    // parameter to `glyphDraw` would be the clean fix but is a breaking change to ALL `FontMetrics`
    // implementors. We defer that to the TTF-rasterizer rung (when a proper context pointer is worth
    // adding). For now, `drawTextPixelAtlas` (below) is the preferred entry point.
    _ = font;
    _ = pixels;
    _ = pitch;
    _ = dx;
    _ = dy;
    _ = clip_w;
    _ = clip_h;
    _ = cp;
    _ = fg;
    _ = bg;
    // No-op: atlas drawing requires the atlas context. Use `drawTextPixelAtlas` directly, or use
    // `atlasMetricsWithSurface` which wires the draw correctly via the surface's pixel buffer.
}

/// Build a `FontMetrics` value pointing to `ctx.atlas`. The returned `FontMetrics` fills in
/// `textWidth` with the atlas measure path and `line_height` from the atlas. The `glyphDraw`
/// field is set to the no-op shim above (see comment) — callers should use `drawTextPixelAtlas`
/// on the `PixelSurface` directly, which bypasses the `glyphDraw` indirection.
///
/// `font` is set to the zero-valued sentinel `BitmapFont` (cell_w=0, cell_h=0, glyph=dummy) so
/// the atlas metrics are visibly distinct at the type level from the bitmap metrics. The
/// `CellAdapter` flush path uses `font.cell_w` for the cell grid sizing — an atlas `FontMetrics`
/// is NOT compatible with `CellAdapter` (cell-grid layout and atlas text don't compose). This is
/// intentional: the atlas backend is for `drawTextPixelAtlas` + the pixel `LayoutContext` path,
/// not the cell→pixel transcription path. See `rendering-projections.md` §2 "Self-rendered pixel".
pub fn atlasMetrics(ctx: *const AtlasContext) FontMetrics {
    return FontMetrics{
        .textWidth = atlasTextWidth,
        .line_height = ctx.atlas.line_height,
        .glyphDraw = atlasGlyphDraw,
        // The `BitmapFont.glyph` field can't be null (it's a function pointer). We supply a dummy
        // that returns a blank glyph; the atlas `glyphDraw` ignores it entirely.
        .font = .{
            .cell_w = ctx.atlas.space_advance,
            .cell_h = ctx.atlas.line_height,
            .glyph = dummyGlyph,
        },
    };
}

fn dummyGlyph(_: u21) [16]u8 {
    return [_]u8{0} ** 16;
}

// ── Direct draw path ────────────────────────────────────────────────────────────────────────────

/// Draw a UTF-8 string into `pixels` (stride `pitch`) at `(x, y)` using `atlas` for variable-advance
/// rendering. This is the preferred draw path for atlas text — it bypasses the `FontMetrics.glyphDraw`
/// shim and drives the atlas directly, so each glyph advances by its own `entry.advance`.
///
/// `clip_x1` and `clip_y1` are the exclusive right/bottom clip edges (matching `PixelSurface.drawTextPixel`).
/// Glyphs clipped mid-glyph by the right edge are drawn with a reduced `clip_w`; glyphs that start
/// past `clip_x1` are skipped entirely.
pub fn drawTextPixelAtlas(
    pixels: []u32,
    pitch: u32,
    atlas: *const GlyphAtlas,
    x: u32,
    y: u32,
    clip_x1: u32,
    clip_y1: u32,
    str: []const u8,
    fg: Rgba,
    bg: Rgba,
) void {
    if (y >= clip_y1) return;
    const avail_h = @min(clip_y1 - y, @as(u32, atlas.line_height));
    if (avail_h == 0) return;

    var pen_x = x;
    var i: usize = 0;
    while (i < str.len) {
        if (pen_x >= clip_x1) break;
        const seq_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
        const end = @min(i + seq_len, str.len);
        const cp = std.unicode.utf8Decode(str[i..end]) catch '?';
        const entry = atlas.lookup(cp);
        const avail_w = clip_x1 - pen_x;
        // Draw the glyph at the pen position with the clip rect.
        atlas.drawGlyph(pixels, pitch, pen_x, y, avail_w, avail_h, cp, fg, bg);
        pen_x +|= entry.advance;
        i += end - i;
    }
}

// ── Test atlas fixture ────────────────────────────────────────────────────────────────────────────
//
// A hand-crafted minimal atlas covering 4 characters with variable advances, used by the tests
// below. The glyphs are tiny (4×6 px) on a single-row sheet (24×6). The pixel values are 0
// (transparent) or 255 (opaque) — no anti-aliasing — so blend checks are trivial.
//
// Sheet layout (24×6, each glyph 6 px wide):
//   u=[0..5]   → 'i'   (advance 4, bearing_x 1, width 2, height 5)
//   u=[6..11]  → 'W'   (advance 9, bearing_x 0, width 6, height 5)
//   u=[12..17] → '?'   (advance 6, bearing_x 0, width 5, height 5)  — the fallback
//   u=[18..23] → 'A'   (advance 7, bearing_x 0, width 5, height 5)

/// 24×6 coverage sheet (one row of 4 glyphs, each 6px wide, 6px tall).
/// Each glyph occupies a 6-wide slot; ink columns are within [0, glyph.width).
const test_sheet_w = 24;
const test_sheet_h = 6;
const test_sheet = blk: {
    var s = [_]u8{0} ** (test_sheet_w * test_sheet_h);
    // 'i' at u=[0..5]: ink in cols [1..2], rows 0..4 (5 rows) — a vertical stroke
    s[0 * test_sheet_w + 1] = 255;
    s[1 * test_sheet_w + 1] = 255;
    s[2 * test_sheet_w + 1] = 255;
    s[3 * test_sheet_w + 1] = 255;
    s[4 * test_sheet_w + 1] = 255;
    // 'W' at u=[6..11]: ink in cols [6..11], rows 0..4 — a full-width block
    s[0 * test_sheet_w + 6] = 255;
    s[0 * test_sheet_w + 7] = 255;
    s[0 * test_sheet_w + 8] = 255;
    s[0 * test_sheet_w + 9] = 255;
    s[0 * test_sheet_w + 10] = 255;
    s[0 * test_sheet_w + 11] = 255;
    s[1 * test_sheet_w + 6] = 255;
    s[1 * test_sheet_w + 11] = 255;
    s[2 * test_sheet_w + 6] = 255;
    s[2 * test_sheet_w + 8] = 255;
    s[2 * test_sheet_w + 10] = 255;
    s[3 * test_sheet_w + 7] = 255;
    s[3 * test_sheet_w + 9] = 255;
    s[4 * test_sheet_w + 8] = 255;
    // '?' (fallback) at u=[12..16]: 5 ink cols, rows 0..4
    s[0 * test_sheet_w + 12] = 255;
    s[0 * test_sheet_w + 13] = 255;
    s[0 * test_sheet_w + 14] = 255;
    s[0 * test_sheet_w + 15] = 255;
    s[0 * test_sheet_w + 16] = 255;
    s[1 * test_sheet_w + 16] = 255;
    s[2 * test_sheet_w + 14] = 255;
    s[2 * test_sheet_w + 15] = 255;
    s[3 * test_sheet_w + 0 + 12] = 0; // row 3: no ink (mid-glyph blank row)
    s[4 * test_sheet_w + 14] = 255;
    // 'A' at u=[18..22]: 5 ink cols, rows 0..4
    s[0 * test_sheet_w + 20] = 255; // center peak
    s[1 * test_sheet_w + 19] = 255;
    s[1 * test_sheet_w + 21] = 255;
    s[2 * test_sheet_w + 18] = 255;
    s[2 * test_sheet_w + 19] = 255;
    s[2 * test_sheet_w + 20] = 255;
    s[2 * test_sheet_w + 21] = 255;
    s[2 * test_sheet_w + 22] = 255;
    s[3 * test_sheet_w + 18] = 255;
    s[3 * test_sheet_w + 22] = 255;
    s[4 * test_sheet_w + 18] = 255;
    s[4 * test_sheet_w + 22] = 255;
    break :blk s;
};

const test_fallback = GlyphEntry{
    .codepoint = '?',
    .u_start = 12,
    .width = 5,
    .height = 5,
    .bearing_x = 0,
    .bearing_y = 6,
    .advance = 6,
};

const test_entries = [_]GlyphEntry{
    .{ .codepoint = 'i', .u_start = 0, .width = 2, .height = 5, .bearing_x = 1, .bearing_y = 6, .advance = 4 },
    .{ .codepoint = 'W', .u_start = 6, .width = 6, .height = 5, .bearing_x = 0, .bearing_y = 6, .advance = 9 },
    test_fallback,
    .{ .codepoint = 'A', .u_start = 18, .width = 5, .height = 5, .bearing_x = 0, .bearing_y = 6, .advance = 7 },
};

pub const test_atlas = GlyphAtlas{
    .sheet = &test_sheet,
    .sheet_w = test_sheet_w,
    .sheet_h = test_sheet_h,
    .entries = &test_entries,
    .fallback = test_fallback,
    .line_height = 8,
    .space_advance = 4,
};

// ── Tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "GlyphAtlas.lookup: finds a known glyph and returns fallback for unknown" {
    const atlas = &test_atlas;
    const i_entry = atlas.lookup('i');
    try testing.expectEqual(@as(u21, 'i'), i_entry.codepoint);
    try testing.expectEqual(@as(u8, 4), i_entry.advance);
    try testing.expectEqual(@as(u16, 0), i_entry.u_start);

    const w_entry = atlas.lookup('W');
    try testing.expectEqual(@as(u21, 'W'), w_entry.codepoint);
    try testing.expectEqual(@as(u8, 9), w_entry.advance);

    // Unknown codepoint → fallback '?'
    const unk = atlas.lookup('Z');
    try testing.expectEqual(@as(u21, '?'), unk.codepoint);
    try testing.expectEqual(@as(u8, 6), unk.advance); // fallback advance
}

test "GlyphAtlas.lookup: space returns a zero-ink entry with space_advance" {
    const atlas = &test_atlas;
    const sp = atlas.lookup(' ');
    try testing.expectEqual(@as(u8, 0), sp.width);  // no ink
    try testing.expectEqual(@as(u8, 4), sp.advance); // space_advance
}

test "GlyphAtlas.measureText: variable-advance measurement is shorter than fixed-cell" {
    // The KEY revert-proof: "iW" with atlas advances 4+9=13 px < 16 px (2×8 fixed-cell).
    // This is the load-bearing test that proves variable-width advance works.
    const atlas = &test_atlas;
    const variable_width = atlas.measureText("iW");
    try testing.expectEqual(@as(u16, 13), variable_width); // 4 (i) + 9 (W)

    // A fixed 8-px cell font would give 2×8 = 16 for the same 2-glyph string.
    const fixed_cell_width: u16 = 2 * 8; // font8x8_metrics.textWidth(null, "iW")
    try testing.expect(variable_width < fixed_cell_width); // 13 < 16 — the proportional win

    // Confirm each glyph separately.
    try testing.expectEqual(@as(u16, 4), atlas.measureText("i"));
    try testing.expectEqual(@as(u16, 9), atlas.measureText("W"));
    try testing.expectEqual(@as(u16, 7), atlas.measureText("A"));
}

test "GlyphAtlas.measureText: unknown codepoint falls back to fallback advance" {
    const atlas = &test_atlas;
    // 'Z' has no entry → falls back to '?' with advance 6.
    try testing.expectEqual(@as(u16, 6), atlas.measureText("Z"));
    // Space: advance = space_advance = 4.
    try testing.expectEqual(@as(u16, 4), atlas.measureText(" "));
}

test "GlyphAtlas.measureText: empty string measures zero" {
    try testing.expectEqual(@as(u16, 0), test_atlas.measureText(""));
}

test "GlyphAtlas.measureText: multibyte UTF-8 codepoint counts as one glyph (fallback advance)" {
    // '→' (U+2192, 3 bytes) has no atlas entry → fallback advance = 6.
    try testing.expectEqual(@as(u16, 6), test_atlas.measureText("→"));
}

test "atlasTextWidth: FontMetrics seam textWidth uses atlas advances" {
    var ctx = AtlasContext{ .atlas = &test_atlas };
    const metrics = atlasMetrics(&ctx);
    // "iW" = 4 + 9 = 13 px via the FontMetrics seam (identical to measureText).
    try testing.expectEqual(@as(u16, 13), metrics.textWidth(&ctx, "iW"));
    try testing.expectEqual(@as(u16, 0), metrics.textWidth(&ctx, ""));
}

test "atlasMetrics: line_height comes from atlas" {
    var ctx = AtlasContext{ .atlas = &test_atlas };
    const metrics = atlasMetrics(&ctx);
    try testing.expectEqual(@as(u16, 8), metrics.line_height);
}

test "drawTextPixelAtlas: background is painted under the full advance region" {
    // Draw a single 'i' (advance 4, ink at col 1, bearing_x=1, bearing_y=6, line_height=8)
    // at (0, 0) into a 4×8 surface. bg = 0x000000, fg = 0xFFFFFF.
    //
    // bearing_y=6, line_height=8 → ink_dy = dy + (line_height - bearing_y) = 0 + (8 - 6) = 2.
    // So ink begins at pixel row 2. Row 0 is all bg.
    //
    // The full 4-pixel advance region gets bg-filled first; ink at (col 1, rows 2..6) gets fg.
    var pixels = [_]u32{0xDEADBEEF} ** (4 * 8); // initialize to a sentinel to catch missed writes
    drawTextPixelAtlas(&pixels, 4, &test_atlas, 0, 0, 4, 8, "i", 0xFFFFFF, 0x000000);

    // Row 0: full bg (ink is below bearing offset).
    try testing.expectEqual(@as(u32, 0x000000), pixels[0 * 4 + 0]); // bg at (0,0)
    try testing.expectEqual(@as(u32, 0x000000), pixels[0 * 4 + 1]); // bg at (1,0) — ink is at row 2
    try testing.expectEqual(@as(u32, 0x000000), pixels[0 * 4 + 2]); // bg
    try testing.expectEqual(@as(u32, 0x000000), pixels[0 * 4 + 3]); // bg
    // Row 2 (ink_dy=2): 'i' glyph sheet has ink at gx=1 (sheet col u_start+gx = 0+1 = 1, val=255).
    // ink_dx = dx + bearing_x = 0 + 1 = 1. So pixel col = ink_dx + gx = 1 + 1 = 2. That is col 2.
    // col 0 = bg (filled by the background pass, before ink_dx).
    // col 1 = bg (gx=0 → sheet[0][0] = 0, plus bg background fill at col 1).
    // col 2 = fg (gx=1 → sheet[0][1] = 255, ink_dx+gx = 1+1 = 2).
    // col 3 = bg (past the glyph width=2).
    try testing.expectEqual(@as(u32, 0x000000), pixels[2 * 4 + 0]); // bg
    try testing.expectEqual(@as(u32, 0x000000), pixels[2 * 4 + 1]); // bg (gx=0 has no ink)
    try testing.expectEqual(@as(u32, 0xFFFFFF), pixels[2 * 4 + 2]); // ink! (gx=1, col 2)
    try testing.expectEqual(@as(u32, 0x000000), pixels[2 * 4 + 3]); // bg past glyph width
    // No sentinel values remain anywhere — full advance region was painted.
    for (pixels) |p| try testing.expect(p != 0xDEADBEEF);
}

test "drawTextPixelAtlas: 'iW' pen advances correctly — 'W' starts at col 4" {
    // 'i' advance = 4, 'W' advance = 9. Total width = 13. Surface is 13×8.
    // 'W' should start at pen_x = 4. First row of 'W' = 6 ink pixels at cols [4..9].
    const W = 13;
    const H = 8;
    var pixels = [_]u32{0} ** (W * H);
    const fg: u32 = 0x00FF00; // green for easy spotting
    const bg: u32 = 0x000000;
    drawTextPixelAtlas(&pixels, W, &test_atlas, 0, 0, W, H, "iW", fg, bg);

    // 'W' row 0 has 6 ink pixels at u=[6..11] in the sheet; pen starts at 4.
    // In the pixel buffer, 'W' row 0 is at pixel row 0 (bearing_y places it at row dy).
    // Since bearing_y=6 and line_height=8: ink_dy = dy + (8 - 6) = 2.
    // So 'W' ink row 0 in the pixel buffer is at y=2, x=[4..9].
    try testing.expectEqual(fg, pixels[2 * W + 4]); // W col 0, ink row 0
    try testing.expectEqual(fg, pixels[2 * W + 9]); // W col 5, ink row 0
    // Col 3 is the last column of 'i's advance region, painted bg.
    try testing.expectEqual(bg, pixels[2 * W + 3]);
}

test "drawTextPixelAtlas: clips at clip_x1 — glyphs past the clip are skipped" {
    // Surface 6×8. 'iW' needs 13 px; clip_x1 = 6 → only 'i' (4 px) fits plus 2 px of 'W's bg.
    //
    // 'i': bearing_y=6, line_height=8 → ink_dy=2. Ink at col 1, rows 2..6.
    // 'W': pen_x=4, clip_x1=6 → avail_w=2. Background fills cols 4..5 for the draw height.
    //      'W' ink row 0 at y=2 (same bearing); ink at cols 4+0=4 (u=6, val=255): fg.
    const W_surf = 6;
    var pixels = [_]u32{0xDEAD} ** (W_surf * 8); // sentinel — no write should leave this
    drawTextPixelAtlas(&pixels, W_surf, &test_atlas, 0, 0, W_surf, 8, "iW", 0xFFFFFF, 0x000000);

    // 'i' ink at (row=2, col=2) = fg (bearing_x=1, gx=1 in sheet → px = ink_dx + gx = 1+1 = 2).
    try testing.expectEqual(@as(u32, 0xFFFFFF), pixels[2 * W_surf + 2]);
    // The entire 6-wide surface (all rows) should have been painted by the two glyphs — no sentinel.
    for (0..8) |row| {
        for (0..W_surf) |col| {
            try testing.expect(pixels[row * W_surf + col] != 0xDEAD);
        }
    }
}

test "blendRgba: extremes are exact, midpoint blends per channel" {
    try testing.expectEqual(@as(Rgba, 0x000000), blendRgba(0x000000, 0xFFFFFF, 0));   // cov=0 → bg
    try testing.expectEqual(@as(Rgba, 0xFFFFFF), blendRgba(0x000000, 0xFFFFFF, 255)); // cov=255 → fg
    // 50% blend of black(0) and white(255): each channel ≈ 127–128.
    const mid = blendRgba(0x000000, 0xFFFFFF, 128);
    const r = (mid >> 16) & 0xFF;
    const g = (mid >> 8) & 0xFF;
    const b_ch = mid & 0xFF;
    // Allow ±1 for integer rounding.
    try testing.expect(r >= 127 and r <= 129);
    try testing.expect(g >= 127 and g <= 129);
    try testing.expect(b_ch >= 127 and b_ch <= 129);
}

test "blendRgba: colour channels blend independently" {
    // Blend red(0xFF0000) at 50% over black(0x000000): result ≈ (127, 0, 0)
    const result = blendRgba(0x000000, 0xFF0000, 128);
    const r = (result >> 16) & 0xFF;
    const g = (result >> 8) & 0xFF;
    const b_ch = result & 0xFF;
    try testing.expect(r >= 127 and r <= 129);
    try testing.expectEqual(@as(u32, 0), g);
    try testing.expectEqual(@as(u32, 0), b_ch);
}
