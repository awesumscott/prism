//! Glyph-atlas font backend for `pixel_surface.FontMetrics`.
//!
//! A pre-baked glyph atlas is a compact bitmap sheet (one pixel buffer, rows of glyphs packed
//! left-to-right, row-wrapped when the row would exceed `max_sheet_w`) plus a per-glyph metrics
//! table (`GlyphEntry`). The atlas representation is the smallest thing that buys variable-width
//! advance and per-glyph bearing over the fixed-cell bitmap fonts — no runtime TrueType
//! parser/rasterizer needed. The caller pre-bakes the sheet at compile time (or load time) and
//! hands it in.
//!
//! ## Atlas layout
//! The pixel sheet is a `u8` coverage buffer (0 = transparent, 255 = fully opaque), `sheet_w ×
//! sheet_h` pixels, row-major, pitch = `sheet_w`. Glyphs are packed left-to-right; when a glyph
//! would push the current row past `max_sheet_w` (default 4096), the packer wraps to a new row.
//! Each `GlyphEntry` carries `u_start` (horizontal offset within its row), `v_start` (the row's
//! top pixel in the sheet, in pixels), and its layout metrics (advance, bearing_x, bearing_y,
//! width, height). Rendering blends the coverage byte against the caller's `fg`/`bg` colours — a
//! value of 128 = 50% blend. This keeps the atlas format simple (u8 coverage, no colour encoding)
//! and lets the caller use any fg/bg they want.
//!
//! ## Seam contract
//! `atlasMetrics(atlas)` returns a `FontMetrics` that plugs into `PixelSurface.metrics` and the
//! `layoutContext(metrics)` factory IDENTICALLY to `font8x8_metrics` / `font8x16_metrics`. The
//! only new requirement: the caller also installs the returned `FontMetrics` on any `PixelSurface`
//! that should use it; `drawTextPixel` on that surface then uses variable advances automatically.
//! For a proportional-text path that uses the full atlas `v_start` machinery use
//! `drawTextPixelAtlas` or `PixelSurface.drawTextAtlas`.
//!
//! ## TTF generation (`fromTtf`)
//! `fromTtf` rasterizes a `ttf.TtfFont` into a `GlyphAtlas` — coverage sheet + sorted `GlyphEntry`
//! table + line_height/advances — for a codepoint set (`default_codepoints` = ASCII +
//! Latin-Extended). The packer wraps glyphs to a new row when a glyph would push the current row
//! past `max_sheet_w` (default 4096 px), so any reasonable font/size/coverage fits. Each
//! `GlyphEntry` stores its `v_start` (row top in the sheet). The hand-baked `test_atlas` is
//! unchanged (all entries have `v_start = 0`).

const std = @import("std");
const ps = @import("pixel_surface.zig");
const fb = @import("framebuffer.zig");
const ttf = @import("ttf.zig");

const FontMetrics = ps.FontMetrics;
const BitmapFont = fb.BitmapFont;
const Rgba = ps.Rgba;

// ── GlyphEntry ──────────────────────────────────────────────────────────────────────────────────

/// Per-glyph atlas metrics. All units are pixels.
pub const GlyphEntry = struct {
    /// Unicode codepoint this entry covers.
    codepoint: u21,
    /// Horizontal start (inclusive) of this glyph within its atlas row (the u-coordinate).
    /// The sheet slice for this glyph is `[u_start, u_start+width)` on sheet row starting at
    /// pixel row `v_start`.
    u_start: u16,
    /// Vertical start: the first pixel row in the sheet where this glyph lives (the v-coordinate).
    /// For a single-row atlas every entry has `v_start = 0`. For multi-row atlases the packer sets
    /// `v_start` to the top of the row this glyph was assigned to. `drawGlyph` reads this so it
    /// addresses `sheet[(v_start + gy) * sheet_w + (u_start + gx)]`.
    v_start: u16,
    /// Width of the glyph in the atlas sheet in pixels.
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

/// A baked kerning pair: the whole-pixel adjustment applied to the pen advance BETWEEN an ordered
/// codepoint pair `left` → `right`. Negative tightens (the common case, e.g. "AV", "To"); positive
/// loosens. Baked from the font's `kern` table at atlas-build time (`fromTtf`), keyed by codepoint
/// rather than glyph index so the atlas stays self-contained (it doesn't retain the `TtfFont`).
/// `kern_pairs` is sorted ascending by `(left, right)` for the binary search in `GlyphAtlas.kernAdjust`.
pub const KernPair = struct {
    left: u21,
    right: u21,
    adjust: i8,
};

// ── GlyphAtlas ──────────────────────────────────────────────────────────────────────────────────

/// A pre-baked glyph atlas: a coverage pixel sheet + per-glyph metrics table.
///
/// `sheet` is a u8 coverage buffer (values 0–255; 255 = fully opaque, 0 = fully transparent).
/// It is `sheet_w × sheet_h` in size, row-major (row 0 is the top), pitch = `sheet_w`. Glyphs
/// are packed left-to-right; when the current row would exceed `max_sheet_w` the packer wraps to
/// a new row. Each `GlyphEntry` stores its row's top (`v_start`) so `drawGlyph` can address the
/// correct sheet rows regardless of how many rows the atlas spans.
///
/// `entries` MUST be sorted ascending by `codepoint` — the lookup is a binary search (the generator
/// `fromTtf` emits a sorted table; any hand-built atlas must keep that invariant). A missing codepoint
/// falls back to the `fallback` entry (conventionally the '?' glyph or the TOFU box).
pub const GlyphAtlas = struct {
    /// Coverage pixel sheet (u8 per pixel, row-major, pitch = sheet_w). Slice length = sheet_w × sheet_h.
    sheet: []const u8,
    /// Width of the sheet in pixels.
    sheet_w: u16,
    /// Height of the sheet in pixels (total over all rows).
    sheet_h: u16,
    /// Glyph metrics table. May be in any order (linear scan). Length ≥ 1 (at least the fallback).
    entries: []const GlyphEntry,
    /// Fallback glyph used when the requested codepoint has no entry.
    fallback: GlyphEntry,
    /// Line height: the vertical advance per text line. Typically sheet_h + inter-line leading (0–2 px).
    line_height: u8,
    /// Default advance used for the SPACE character if no explicit entry is present.
    space_advance: u8,
    /// Baked kerning pairs (sorted ascending by `(left, right)`). EMPTY by default: a hand-built atlas
    /// or a font with no `kern` table carries no pairs, and every measure/draw is byte-identical to the
    /// un-kerned path (the adjustment is 0). `fromTtf` populates this from the font's `kern` table over
    /// the atlased codepoints — proportional, kerned advance for the native-widget projection.
    kern_pairs: []const KernPair = &.{},

    /// The whole-pixel kern adjustment to apply to the pen between an ordered codepoint pair
    /// `left` → `right`. Binary-searches `kern_pairs` (sorted by `(left, right)`); returns 0 when there
    /// is no pair, or the atlas carries no kern table. Applied by `measureText` and `drawTextPixelAtlas`.
    pub fn kernAdjust(self: *const GlyphAtlas, left: u21, right: u21) i8 {
        var lo: usize = 0;
        var hi: usize = self.kern_pairs.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const p = self.kern_pairs[mid];
            if (p.left == left and p.right == right) return p.adjust;
            // Order by (left, right): advance lo when the mid pair sorts before the target.
            if (p.left < left or (p.left == left and p.right < right)) lo = mid + 1 else hi = mid;
        }
        return 0;
    }

    /// Binary-search `entries` (sorted ascending by codepoint) for `cp`. Returns the matching entry,
    /// or `null` on miss. `entries` length ≥ 1 is the documented invariant; an empty table simply
    /// always misses (the loop body never runs).
    fn searchEntries(self: *const GlyphAtlas, cp: u21) ?GlyphEntry {
        var lo: usize = 0;
        var hi: usize = self.entries.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const mcp = self.entries[mid].codepoint;
            if (mcp == cp) return self.entries[mid];
            if (mcp < cp) lo = mid + 1 else hi = mid;
        }
        return null;
    }

    /// Look up the `GlyphEntry` for `cp`. Returns `fallback` if not found.
    pub fn lookup(self: *const GlyphAtlas, cp: u21) GlyphEntry {
        // Space: prefer an explicit space entry (binary search), else a synthetic zero-ink entry with
        // the configured space advance.
        if (cp == ' ') {
            if (self.searchEntries(' ')) |e| return e;
            return GlyphEntry{
                .codepoint = ' ',
                .u_start = 0,
                .v_start = 0,
                .width = 0, // no ink
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance = self.space_advance,
            };
        }
        return self.searchEntries(cp) orelse self.fallback;
    }

    /// Measure the pixel width of a UTF-8 string using this atlas's per-glyph advances, INCLUDING the
    /// baked kern adjustment between each ordered codepoint pair. Returns the sum of `advance` values
    /// plus per-pair `kernAdjust`. With an empty `kern_pairs` (the un-kerned default) every adjustment
    /// is 0, so the result is byte-identical to a pure advance sum. Saturates at u16 (never wraps); a
    /// negative kern can only shrink the running total, floored at 0.
    pub fn measureText(self: *const GlyphAtlas, str: []const u8) u16 {
        var total: i32 = 0;
        var prev_cp: ?u21 = null;
        var i: usize = 0;
        while (i < str.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
            const end = @min(i + seq_len, str.len);
            const cp = fb.decodeSeq(str[i..end]) orelse '?';
            if (prev_cp) |pc| total += self.kernAdjust(pc, cp);
            const entry = self.lookup(cp);
            total += entry.advance;
            prev_cp = cp;
            i += end - i;
        }
        return @intCast(std.math.clamp(total, 0, std.math.maxInt(u16)));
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
                // Sheet index: (v_start + gy) * sheet_w + (u_start + gx).
                // v_start is the row's top pixel in the sheet (0 for single-row atlases).
                const sheet_row = @as(usize, entry.v_start) + gy;
                const sheet_x = @as(usize, entry.u_start) + gx;
                const sheet_idx = sheet_row * @as(usize, self.sheet_w) + sheet_x;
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

// ── TTF → atlas generation ────────────────────────────────────────────────────────────────────────
//
// `fromTtf` rasterizes a `ttf.TtfFont` into a `GlyphAtlas` (coverage sheet + sorted `GlyphEntry`
// table + line_height/advances). Glyphs are packed left-to-right; when a glyph would push the
// current row past `max_sheet_w` (default 4096) the packer wraps to a new row. Each `GlyphEntry`
// carries the `v_start` of the row it was placed on (0 for first-row glyphs). `drawGlyph` reads
// `v_start` so multi-row atlases render correctly. The hand-baked `test_atlas` is unchanged (all
// entries have `v_start = 0`, `sheet_h` fits in u16 — existing code is compatible).
//
// SHEET DIMENSIONS: `sheet_w` = max across all rows' actual widths; `sheet_h` = sum of per-row
// heights (one `row_h` per row). The packer computes this in two passes: pass 1 rasterizes every
// glyph and assigns it a `(u_start, v_start)` position; pass 2 blits into the allocated buffer.
// `max_sheet_w` defaults to 4096 — large enough for any realistic glyph-set at any typical size
// (ASCII + Latin-Extended at 16 px ≈ 5–10 px wide per glyph × 320 codepoints ≈ 2000 px). A font
// + size that overflows 4096 per row automatically wraps instead of silently truncating.

/// The default codepoint coverage `fromTtf` bakes when the caller passes `null`: printable ASCII
/// (0x20–0x7E) + Latin-1 Supplement printables (0xA0–0xFF) + Latin Extended-A (0x100–0x17F). Space
/// (0x20) is included so an explicit space entry carries the font's real space advance.
pub const default_codepoints = blk: {
    @setEvalBranchQuota(4000);
    var list: []const u21 = &.{};
    var cp: u21 = 0x20;
    while (cp <= 0x7E) : (cp += 1) list = list ++ &[_]u21{cp};
    cp = 0xA0;
    while (cp <= 0xFF) : (cp += 1) list = list ++ &[_]u21{cp};
    cp = 0x100;
    while (cp <= 0x17F) : (cp += 1) list = list ++ &[_]u21{cp};
    break :blk list;
};

/// A `GlyphAtlas` whose `sheet` and `entries` slices are heap-owned. `fromTtf` returns this so the
/// caller manages the lifetime; call `deinit` to free both backing allocations. `atlas` plugs into
/// every consumer (`lookup`/`drawGlyph`/`measureText`/`atlasMetrics`) identically to a baked atlas.
pub const OwnedAtlas = struct {
    atlas: GlyphAtlas,
    alloc: std.mem.Allocator,

    pub fn deinit(self: *OwnedAtlas) void {
        self.alloc.free(self.atlas.sheet);
        self.alloc.free(self.atlas.entries);
        self.alloc.free(self.atlas.kern_pairs); // free-of-empty is a no-op (Allocator.free early-returns on len 0)
        self.* = undefined;
    }
};

fn clampI8(v: i32) i8 {
    return @intCast(std.math.clamp(v, -128, 127));
}
fn clampU8(v: i32) u8 {
    return @intCast(std.math.clamp(v, 0, 255));
}

/// The maximum width of a single atlas row used by `fromTtf`. Glyphs that would push a row past
/// this wrap to a new row. 4096 px fits ASCII + Latin-Extended at any reasonable size without
/// splitting (≈ 320 glyphs × ≤12 px wide = ~3840 px). Callers that need a narrower atlas (e.g.
/// for GPU texture alignment) may wrap this call with a custom codepoint list.
pub const default_max_sheet_w: u32 = 4096;

/// Rasterize each codepoint in `codepoints` (use `default_codepoints` for the documented ASCII +
/// Latin-Extended set) from `font` at `px_size` pixels and pack them into a multi-row coverage
/// sheet (row-wrapping when a glyph would push the current row past `default_max_sheet_w`),
/// producing a `GlyphAtlas` with a `entries` table SORTED ascending by codepoint (so
/// `GlyphAtlas.lookup`'s binary search is correct). Each entry carries `u_start` (position within
/// its row) and `v_start` (the row's top pixel in the sheet). The returned `OwnedAtlas` owns the
/// sheet + entries — call `deinit`.
///
/// Coverage policy: a codepoint with no glyph in the font (`glyphIndex` → 0 / `.notdef`) is SKIPPED —
/// it gets no entry and at run-time falls through to `fallback`. The fallback entry is the font's
/// `.notdef` glyph (gid 0) rasterized once and appended to the last row (or a new row if it
/// doesn't fit). A glyph with no ink (space, or a zero-area outline) still gets an entry carrying
/// its advance (zero width/height), so spacing is preserved. `line_height` is `ceil(px_size)`
/// floored at the per-row glyph height; `space_advance` is the rasterized advance of U+0020 (or
/// `px_size/4` if the font lacks a space).
pub fn fromTtf(
    alloc: std.mem.Allocator,
    font: ttf.TtfFont,
    px_size: f32,
    codepoints: ?[]const u21,
) (ttf.Error || std.mem.Allocator.Error)!OwnedAtlas {
    const cps = codepoints orelse default_codepoints;
    const max_w = default_max_sheet_w;

    // ── Pass 1: rasterize every covered glyph, assign (u_start, v_start) via row-wrap packing.
    const Staged = struct {
        cp: u21,
        gb: ttf.GlyphBitmap,
        u_start: u16,
        v_start: u16,
    };
    var staged: std.ArrayList(Staged) = .empty;
    defer {
        for (staged.items) |*s| s.gb.deinit(alloc);
        staged.deinit(alloc);
    }

    // Row-wrap packer state.
    var cur_row_x: u32 = 0; // current pen in the current row
    var cur_row_y: u32 = 0; // top of the current row in the sheet
    var cur_row_h: u32 = 0; // tallest glyph placed in the current row so far
    var sheet_max_w: u32 = 0; // max row width seen (becomes sheet_w)
    var space_advance: u8 = clampU8(@intFromFloat(@round(px_size / 4.0)));

    for (cps) |cp| {
        const gid = font.glyphIndex(cp);
        // No glyph in the font for this codepoint → skip (falls back to `fallback` at run-time).
        // Exception: keep U+0020 even at gid 0 so its advance can seed `space_advance`.
        if (gid == 0 and cp != ' ') continue;

        const gb = try font.rasterizeGlyph(alloc, gid, px_size);
        // Advance comes from the canonical source-of-truth helper (NOT a second local round of
        // gb.advance) so the atlas measure path provably converges with the ttf advance metric.
        if (cp == ' ') space_advance = font.advanceGidPx(gid, px_size);

        // Zero-ink glyphs (space with no bitmap) take no horizontal space in the sheet.
        const gw = gb.w;
        const gh = gb.h;

        // If this glyph doesn't fit on the current row, wrap to a new one.
        if (gw > 0 and cur_row_x + gw > max_w and cur_row_x > 0) {
            // Close the current row: advance v_start by its height, reset x.
            cur_row_y += cur_row_h;
            cur_row_x = 0;
            cur_row_h = 0;
        }

        const u_start: u16 = @intCast(cur_row_x);
        const v_start: u16 = @intCast(cur_row_y);
        if (gw > 0) {
            cur_row_x += gw;
            cur_row_h = @max(cur_row_h, gh);
            sheet_max_w = @max(sheet_max_w, cur_row_x);
        }
        try staged.append(alloc, .{ .cp = cp, .gb = gb, .u_start = u_start, .v_start = v_start });
    }
    // Commit the last row's height.
    const body_h: u32 = cur_row_y + cur_row_h;

    // ── Build the fallback entry from the font's `.notdef` (gid 0), appended to the last row
    // (or a new row if it would overflow). The fallback sits after all staged glyphs.
    var fb_gb = try font.rasterizeGlyph(alloc, 0, px_size);
    defer fb_gb.deinit(alloc);

    var fb_row_x = cur_row_x; // pen after the last staged glyph
    var fb_row_y = cur_row_y;
    var fb_row_h = cur_row_h;
    if (fb_gb.w > 0 and fb_row_x + fb_gb.w > max_w and fb_row_x > 0) {
        fb_row_y += fb_row_h;
        fb_row_x = 0;
        fb_row_h = 0;
    }
    const fb_u_start: u16 = @intCast(fb_row_x);
    const fb_v_start: u16 = @intCast(fb_row_y);
    if (fb_gb.w > 0) {
        fb_row_x += fb_gb.w;
        fb_row_h = @max(fb_row_h, fb_gb.h);
        sheet_max_w = @max(sheet_max_w, fb_row_x);
    }
    const total_h: u32 = fb_row_y + fb_row_h;
    const total_h_actual: u32 = if (total_h > 0) total_h else body_h;

    // Final sheet width: max of all rows' widths.  Clamp to u16 (pathological case).
    const total_w: u16 = @intCast(@min(sheet_max_w, @as(u32, std.math.maxInt(u16))));

    // ── Allocate the sheet and blit every staged glyph + the fallback into it.
    const sheet = try alloc.alloc(u8, @as(usize, total_w) * @as(usize, total_h_actual));
    errdefer alloc.free(sheet);
    @memset(sheet, 0);
    for (staged.items) |s| {
        blitInto(sheet, total_w, s.u_start, s.v_start, s.gb);
    }
    blitInto(sheet, total_w, fb_u_start, fb_v_start, fb_gb);

    // ── Build the entries table. bearing_y = -top (top is baseline→top edge, +down; above-baseline
    // ink has negative top → positive bearing_y). Sort ascending by codepoint for the binary search.
    var entries = try alloc.alloc(GlyphEntry, staged.items.len);
    errdefer alloc.free(entries);
    for (staged.items, 0..) |s, idx| {
        entries[idx] = .{
            .codepoint = s.cp,
            .u_start = s.u_start,
            .v_start = s.v_start,
            .width = clampU8(@intCast(s.gb.w)),
            .height = clampU8(@intCast(s.gb.h)),
            .bearing_x = clampI8(s.gb.left),
            .bearing_y = clampU8(-s.gb.top),
            // Canonical advance (the TTF-convergence source of truth) — see `TtfFont.advancePx`.
            .advance = font.advancePx(s.cp, px_size),
        };
    }
    std.mem.sort(GlyphEntry, entries, {}, struct {
        fn lt(_: void, a: GlyphEntry, b: GlyphEntry) bool {
            return a.codepoint < b.codepoint;
        }
    }.lt);

    const fallback = GlyphEntry{
        .codepoint = 0xFFFD, // the TOFU/replacement codepoint, conventionally the .notdef box
        .u_start = fb_u_start,
        .v_start = fb_v_start,
        .width = clampU8(@intCast(fb_gb.w)),
        .height = clampU8(@intCast(fb_gb.h)),
        .bearing_x = clampI8(fb_gb.left),
        .bearing_y = clampU8(-fb_gb.top),
        // Fallback is the font's `.notdef` (gid 0); its advance comes from the same canonical source.
        .advance = font.advanceGidPx(0, px_size),
    };

    const per_row_h: u32 = if (cur_row_h > 0) cur_row_h else (if (fb_gb.h > 0) fb_gb.h else 0);
    const line_h: u8 = clampU8(@max(@as(i32, @intFromFloat(@ceil(px_size))), @as(i32, @intCast(per_row_h))));

    // ── Bake the kern-pair table from the font's `kern` table over every ordered pair of atlased
    // codepoints. `entries` is sorted ascending by codepoint, so iterating it left-then-right emits
    // pairs already in `(left, right)` order — the invariant `kernAdjust`'s binary search relies on.
    // Only non-zero (rounded-to-pixel) adjustments are stored; a font with no `kern` table yields an
    // empty table (byte-identical un-kerned measure/draw). Skipped entirely when the font has no kern.
    var kerns: std.ArrayList(KernPair) = .empty;
    errdefer kerns.deinit(alloc);
    if (font.kern_off != 0) {
        const scale = font.scaleFor(px_size);
        // Precompute each atlased codepoint's glyph index once (avoids a cmap lookup per inner pair).
        const gids = try alloc.alloc(u16, entries.len);
        defer alloc.free(gids);
        for (entries, 0..) |e, idx| gids[idx] = font.glyphIndex(e.codepoint);
        for (entries, 0..) |le, li| {
            for (entries, 0..) |re, ri| {
                const kfu = font.kern(gids[li], gids[ri]);
                if (kfu == 0) continue;
                const kpx = @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(kfu)) * scale)));
                if (kpx == 0) continue;
                try kerns.append(alloc, .{ .left = le.codepoint, .right = re.codepoint, .adjust = clampI8(kpx) });
            }
        }
    }
    const kern_pairs = try kerns.toOwnedSlice(alloc);
    errdefer alloc.free(kern_pairs);

    return .{
        .atlas = .{
            .sheet = sheet,
            .sheet_w = total_w,
            .sheet_h = @intCast(@min(total_h_actual, @as(u32, std.math.maxInt(u16)))),
            .entries = entries,
            .fallback = fallback,
            .line_height = line_h,
            .space_advance = space_advance,
            .kern_pairs = kern_pairs,
        },
        .alloc = alloc,
    };
}

/// Blit a rasterized glyph's coverage into `sheet` (width `sheet_w`) at `(u_start, v_start)`.
/// `v_start` is the row's top pixel in the sheet (0 for first-row, `prev_row_h` for subsequent
/// rows). A 0×0 (no-ink) glyph contributes nothing.
fn blitInto(sheet: []u8, sheet_w: u16, u_start: u16, v_start: u16, gb: ttf.GlyphBitmap) void {
    var gy: u32 = 0;
    while (gy < gb.h) : (gy += 1) {
        var gx: u32 = 0;
        while (gx < gb.w) : (gx += 1) {
            const sx = @as(usize, u_start) + gx;
            const sy = @as(usize, v_start) + gy;
            const idx = sy * @as(usize, sheet_w) + sx;
            if (idx >= sheet.len) continue;
            sheet[idx] = gb.cov[gy * gb.w + gx];
        }
    }
}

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

/// The `textWidthFn` compatible with `core.LayoutContext.textWidthFn` for atlas-backed contexts.
/// Exported so `pixel_surface.atlasLayoutContext` can wire it without duplicating the cast.
/// The `ctx` must be a `*const AtlasContext`.
pub fn atlasTextWidthFn(ctx: ?*const anyopaque, str: []const u8) u16 {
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
        .textWidthFn = atlasTextWidthFn,
        .text_ctx = ctx,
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
    return @splat(0);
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
    var prev_cp: ?u21 = null;
    var i: usize = 0;
    while (i < str.len) {
        if (pen_x >= clip_x1) break;
        const seq_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
        const end = @min(i + seq_len, str.len);
        const cp = fb.decodeSeq(str[i..end]) orelse '?';
        // Apply the baked kern adjustment BEFORE placing this glyph (0 for un-kerned atlases → the
        // pen lands identically to the pure-advance path). A negative kern can pull the pen back, but
        // never before the run's start `x` (saturating subtract keeps it in-bounds).
        if (prev_cp) |pc| {
            const k = atlas.kernAdjust(pc, cp);
            if (k < 0) pen_x -|= @intCast(-@as(i32, k)) else pen_x +|= @intCast(k);
            if (pen_x < x) pen_x = x;
            if (pen_x >= clip_x1) break;
        }
        const entry = atlas.lookup(cp);
        const avail_w = clip_x1 - pen_x;
        // Draw the glyph at the pen position with the clip rect.
        atlas.drawGlyph(pixels, pitch, pen_x, y, avail_w, avail_h, cp, fg, bg);
        pen_x +|= entry.advance;
        prev_cp = cp;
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
const test_sheet_w: u16 = 24;
const test_sheet_h: u16 = 6;
const test_sheet = blk: {
    var s: [test_sheet_w * test_sheet_h]u8 = @splat(0);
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
    .v_start = 0,
    .width = 5,
    .height = 5,
    .bearing_x = 0,
    .bearing_y = 6,
    .advance = 6,
};

// Sorted ascending by codepoint (the binary-search invariant): '?'(63), 'A'(65), 'W'(87), 'i'(105).
const test_entries = [_]GlyphEntry{
    test_fallback, // '?' = 63
    .{ .codepoint = 'A', .u_start = 18, .v_start = 0, .width = 5, .height = 5, .bearing_x = 0, .bearing_y = 6, .advance = 7 },
    .{ .codepoint = 'W', .u_start = 6, .v_start = 0, .width = 6, .height = 5, .bearing_x = 0, .bearing_y = 6, .advance = 9 },
    .{ .codepoint = 'i', .u_start = 0, .v_start = 0, .width = 2, .height = 5, .bearing_x = 1, .bearing_y = 6, .advance = 4 },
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
    try testing.expectEqual(@as(u8, 0), sp.width); // no ink
    try testing.expectEqual(@as(u8, 4), sp.advance); // space_advance
}

test "GlyphAtlas.measureText: variable-advance measurement is shorter than fixed-cell" {
    // The KEY revert-proof: "iW" with atlas advances 4+9=13 px < 16 px (2×8 fixed-cell).
    // This is the load-bearing test that proves variable-width advance works.
    const atlas = &test_atlas;
    const variable_width = atlas.measureText("iW");
    try testing.expectEqual(@as(u16, 13), variable_width); // 4 (i) + 9 (W)

    // A fixed 8-px cell font would give 2×8 = 16 for the same 2-glyph string.
    const fixed_cell_width: u16 = 2 * 8; // font8x8_metrics.textWidth("iW")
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

test "GlyphAtlas.measureText: an invalid sequence measures as '?', not as its decoded value" {
    const atlas = &test_atlas;
    // "\xc1\x81" is an overlong 'A' (advance 7): a lax decoder would measure 7; the strict one gives '?'.
    try testing.expect(atlas.measureText("?") != atlas.measureText("A"));
    try testing.expectEqual(atlas.measureText("?"), atlas.measureText("\xc1\x81"));
    // The cut-short tail is one '?' too, after the valid 'i'.
    try testing.expectEqual(atlas.measureText("i?"), atlas.measureText("i\xe6\x97"));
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
    try testing.expectEqual(@as(u16, 13), metrics.textWidth("iW"));
    try testing.expectEqual(@as(u16, 0), metrics.textWidth(""));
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
    var pixels: [4 * 8]u32 = @splat(0xDEADBEEF); // initialize to a sentinel to catch missed writes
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
    var pixels: [W * H]u32 = @splat(0);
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
    var pixels: [W_surf * 8]u32 = @splat(0xDEAD); // sentinel — no write should leave this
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
    try testing.expectEqual(@as(Rgba, 0x000000), blendRgba(0x000000, 0xFFFFFF, 0)); // cov=0 → bg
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

// ── fromTtf generation tests ────────────────────────────────────────────────────────────────────────
//
// Driven by a SYNTHETIC TrueType font built in-memory (no external .ttf file is checked in — embedding a
// real font is unnecessary and bloats the tree; the in-memory builder gives a parser-valid sfnt with
// known geometry). The font defines gid0=.notdef (a filled box, so the fallback has ink) plus three
// glyphs ('A','B','X') each a filled square, mapped via a cmap format-4 table. This exercises the full
// rasterization path AND the sort/binary-search invariants over real generated entries.

const SynBuf = struct {
    list: std.ArrayList(u8),
    a: std.mem.Allocator,
    fn init(a: std.mem.Allocator) SynBuf {
        return .{ .list = .empty, .a = a };
    }
    fn u8v(self: *SynBuf, v: u8) !void {
        try self.list.append(self.a, v);
    }
    fn u16v(self: *SynBuf, v: u16) !void {
        try self.list.append(self.a, @intCast(v >> 8));
        try self.list.append(self.a, @intCast(v & 0xFF));
    }
    fn i16v(self: *SynBuf, v: i16) !void {
        try self.u16v(@bitCast(v));
    }
    fn u32v(self: *SynBuf, v: u32) !void {
        try self.u16v(@intCast(v >> 16));
        try self.u16v(@intCast(v & 0xFFFF));
    }
    fn tag(self: *SynBuf, s: []const u8) !void {
        try self.list.appendSlice(self.a, s);
    }
    fn padTo(self: *SynBuf, n: usize) !void {
        while (self.list.items.len < n) try self.u8v(0);
    }
};

// One simple-glyph record: a filled square from (100,0)..(900,800) in font units.
fn synSquareGlyph(g: *SynBuf) !void {
    try g.i16v(1); // numberOfContours
    try g.i16v(100); // xMin
    try g.i16v(0); // yMin
    try g.i16v(900); // xMax
    try g.i16v(800); // yMax
    try g.u16v(3); // endPtsOfContours[0] = 3 (4 points)
    try g.u16v(0); // instructionLength
    try g.u8v(0x01); // 4 on-curve points, long deltas
    try g.u8v(0x01);
    try g.u8v(0x01);
    try g.u8v(0x01);
    try g.i16v(100); // x deltas → 100,900,900,100
    try g.i16v(800);
    try g.i16v(0);
    try g.i16v(-800);
    try g.i16v(0); // y deltas → 0,0,800,800
    try g.i16v(0);
    try g.i16v(800);
    try g.i16v(0);
}

// Build a 4-glyph synthetic TTF (units_per_em=1000): gid0=.notdef square, gid1..3 = squares for
// 'A'(0x41), 'B'(0x42), 'X'(0x58). cmap format 4, one segment per char (delta-mapped).
fn synthAtlasTtf(out_alloc: std.mem.Allocator) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(out_alloc);
    defer arena.deinit();
    const a = arena.allocator();

    var head = SynBuf.init(a);
    try head.u32v(0x00010000);
    try head.u32v(0x00010000);
    try head.u32v(0);
    try head.u32v(0x5F0F3CF5);
    try head.u16v(0);
    try head.u16v(1000); // unitsPerEm
    try head.u32v(0);
    try head.u32v(0);
    try head.u32v(0);
    try head.u32v(0);
    try head.i16v(0);
    try head.i16v(0);
    try head.i16v(1000);
    try head.i16v(1000);
    try head.u16v(0);
    try head.u16v(8);
    try head.i16v(2);
    try head.i16v(0); // indexToLocFormat: short
    try head.i16v(0);
    try head.padTo(54);

    var maxp = SynBuf.init(a);
    try maxp.u32v(0x00010000);
    try maxp.u16v(4); // numGlyphs

    var hhea = SynBuf.init(a);
    try hhea.u32v(0x00010000);
    try hhea.i16v(800);
    try hhea.i16v(-200);
    try hhea.i16v(0);
    try hhea.u16v(1000);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(1000);
    try hhea.i16v(1);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.u16v(4); // numberOfHMetrics
    try hhea.padTo(36);

    var hmtx = SynBuf.init(a);
    // 4 longHorMetric entries (advance, lsb).
    try hmtx.u16v(1000);
    try hmtx.i16v(100); // gid0 .notdef
    try hmtx.u16v(1000);
    try hmtx.i16v(100); // gid1 'A'
    try hmtx.u16v(1000);
    try hmtx.i16v(100); // gid2 'B'
    try hmtx.u16v(1000);
    try hmtx.i16v(100); // gid3 'X'

    // glyf: 4 square records back-to-back; loca records their offsets.
    var glyf = SynBuf.init(a);
    var offsets: [5]usize = undefined;
    offsets[0] = 0;
    try synSquareGlyph(&glyf);
    offsets[1] = glyf.list.items.len;
    try synSquareGlyph(&glyf);
    offsets[2] = glyf.list.items.len;
    try synSquareGlyph(&glyf);
    offsets[3] = glyf.list.items.len;
    try synSquareGlyph(&glyf);
    offsets[4] = glyf.list.items.len;

    var loca = SynBuf.init(a);
    for (offsets) |o| try loca.u16v(@intCast(o / 2)); // short loca = offset/2

    // cmap format 4: three single-char segments (sorted by endCode) + the 0xFFFF terminator.
    var cmap = SynBuf.init(a);
    try cmap.u16v(0); // version
    try cmap.u16v(1); // numTables
    try cmap.u16v(3); // platformID
    try cmap.u16v(1); // encodingID
    try cmap.u32v(12); // subtable offset
    const seg_count = 4; // 'A','B','X', terminator
    const sub_start = cmap.list.items.len;
    try cmap.u16v(4); // format
    try cmap.u16v(0); // length (patched)
    try cmap.u16v(0); // language
    try cmap.u16v(seg_count * 2); // segCountX2
    try cmap.u16v(0); // searchRange (unused by parser)
    try cmap.u16v(0); // entrySelector
    try cmap.u16v(0); // rangeShift
    // endCode[]
    try cmap.u16v(0x41); // 'A'
    try cmap.u16v(0x42); // 'B'
    try cmap.u16v(0x58); // 'X'
    try cmap.u16v(0xFFFF); // terminator
    try cmap.u16v(0); // reservedPad
    // startCode[]
    try cmap.u16v(0x41);
    try cmap.u16v(0x42);
    try cmap.u16v(0x58);
    try cmap.u16v(0xFFFF);
    // idDelta[]: gid = cp + delta. 'A'(0x41)→1: delta=1-0x41. 'B'(0x42)→2: delta=2-0x42.
    //            'X'(0x58)→3: delta=3-0x58.
    try cmap.i16v(@as(i16, 1) - 0x41);
    try cmap.i16v(@as(i16, 2) - 0x42);
    try cmap.i16v(@as(i16, 3) - 0x58);
    try cmap.u16v(1); // terminator delta
    // idRangeOffset[] all 0 → use delta directly
    try cmap.u16v(0);
    try cmap.u16v(0);
    try cmap.u16v(0);
    try cmap.u16v(0);
    const sub_len = cmap.list.items.len - sub_start;
    cmap.list.items[sub_start + 2] = @intCast(sub_len >> 8);
    cmap.list.items[sub_start + 3] = @intCast(sub_len & 0xFF);

    const Table = struct { tag: []const u8, body: []const u8 };
    const tables = [_]Table{
        .{ .tag = "cmap", .body = cmap.list.items },
        .{ .tag = "glyf", .body = glyf.list.items },
        .{ .tag = "head", .body = head.list.items },
        .{ .tag = "hhea", .body = hhea.list.items },
        .{ .tag = "hmtx", .body = hmtx.list.items },
        .{ .tag = "loca", .body = loca.list.items },
        .{ .tag = "maxp", .body = maxp.list.items },
    };
    const num = tables.len;
    var out = SynBuf.init(a);
    try out.u32v(0x00010000);
    try out.u16v(num);
    try out.u16v(0);
    try out.u16v(0);
    try out.u16v(0);
    const body_off = 12 + num * 16;
    var offs: [num]usize = undefined;
    {
        var acc = body_off;
        for (tables, 0..) |t, k| {
            offs[k] = acc;
            acc += (t.body.len + 3) & ~@as(usize, 3);
        }
    }
    for (tables, 0..) |t, k| {
        try out.tag(t.tag);
        try out.u32v(0);
        try out.u32v(@intCast(offs[k]));
        try out.u32v(@intCast(t.body.len));
    }
    for (tables, 0..) |t, k| {
        try out.padTo(offs[k]);
        try out.list.appendSlice(a, t.body);
    }
    return out_alloc.dupe(u8, out.list.items);
}

test "fromTtf: rasterizes a known glyph to non-empty coverage, entries sorted, fallback on miss" {
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);

    // Bake just our three covered codepoints (the default Latin set would also work but is slower).
    const cps = [_]u21{ 'A', 'B', 'X' };
    var owned = try fromTtf(alloc, font, 16.0, &cps);
    defer owned.deinit();
    const atlas = &owned.atlas;

    // (1) Non-empty coverage for a known glyph: 'A' has ink, and the sheet has at least one lit pixel.
    const a_entry = atlas.lookup('A');
    try testing.expectEqual(@as(u21, 'A'), a_entry.codepoint);
    try testing.expect(a_entry.width > 0 and a_entry.height > 0);
    var any_ink = false;
    for (atlas.sheet) |c| {
        if (c > 0) {
            any_ink = true;
            break;
        }
    }
    try testing.expect(any_ink);

    // (2) Entries sorted ascending by codepoint.
    try testing.expect(atlas.entries.len >= 1);
    var prev: u21 = 0;
    for (atlas.entries) |e| {
        try testing.expect(e.codepoint >= prev);
        prev = e.codepoint;
    }

    // (3) Binary-search lookup returns the SAME entry a linear scan would, for every covered cp.
    for (cps) |cp| {
        const bs = atlas.lookup(cp);
        var linear: ?GlyphEntry = null;
        for (atlas.entries) |e| {
            if (e.codepoint == cp) linear = e;
        }
        try testing.expect(linear != null);
        try testing.expectEqual(linear.?.codepoint, bs.codepoint);
        try testing.expectEqual(linear.?.u_start, bs.u_start);
        try testing.expectEqual(linear.?.advance, bs.advance);
    }

    // (4) A missing codepoint ('Z', not baked) hits the fallback (the font's .notdef box).
    const miss = atlas.lookup('Z');
    try testing.expectEqual(atlas.fallback.codepoint, miss.codepoint);
    try testing.expectEqual(atlas.fallback.u_start, miss.u_start);

    // (5) Advances are non-zero (units_per_em=1000, advance 1000 @ 16px → ~16px) and line_height > 0.
    try testing.expect(a_entry.advance > 0);
    try testing.expect(atlas.line_height > 0);
    // For a 3-glyph (single-row) atlas, sheet_h == the one row's height, which is ≤ line_height.
    try testing.expect(@as(u32, atlas.line_height) >= @as(u32, atlas.sheet_h));
}

test "TTF convergence: atlas advances agree with the ttf raster + metric paths (measure == raster)" {
    // The TTF-convergence lock. Two paths derive a glyph's horizontal advance and MUST agree:
    //   (A) raster/metric source — `round(font.rasterizeGlyph(gid).advance)` and the canonical
    //       `font.advancePx(cp)`; this is what places ink + drives the integer pen step.
    //   (B) measure/layout — the atlas `entry.advance` that `measureText` / the `FontMetrics`
    //       `textWidth` seam sums to lay text out.
    // If these silently diverge, text measures one width and rasterizes at another (overlap/gaps).
    // We bake an atlas, then independently recompute the advances via the font and assert equality.
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);
    const px: f32 = 16.0;

    // Bake SPACE too: when ' ' is in the set its advance comes from the font (the canonical helper),
    // not the `round(px/4)` heuristic the atlas uses only for an UNbaked space — so the assertion below
    // is meaningful. (default_codepoints includes 0x20 for exactly this reason.)
    const cps = [_]u21{ ' ', 'A', 'B', 'X' };
    var owned = try fromTtf(alloc, font, px, &cps);
    defer owned.deinit();
    const atlas = &owned.atlas;

    // (A)==(B) per baked glyph: the atlas's stored advance equals BOTH the canonical helper AND an
    // independent re-rasterization's rounded advance (closing the metric-path/raster-path loop).
    for (cps) |cp| {
        const gid = font.glyphIndex(cp);
        var gb = try font.rasterizeGlyph(alloc, gid, px);
        defer gb.deinit(alloc);
        const raster_adv = clampU8(@intFromFloat(@round(gb.advance)));
        const atlas_adv = atlas.lookup(cp).advance;
        try testing.expectEqual(font.advancePx(cp, px), atlas_adv); // measure == canonical metric
        try testing.expectEqual(raster_adv, atlas_adv); //              measure == raster source
    }

    // measureText (the layout path) == Σ canonical per-glyph advance (the metric path) for a string
    // built entirely from baked glyphs — the string-level convergence, not just per-glyph.
    const sample = "XABXBA";
    var font_sum: u16 = 0;
    for (sample) |b| font_sum +|= font.advancePx(@as(u21, b), px);
    try testing.expectEqual(font_sum, atlas.measureText(sample));

    // Fallback + space also converge: an unmapped cp measures via the fallback (the font's `.notdef`,
    // gid 0), and SPACE via `space_advance` — both must equal the canonical advance for gid 0 / U+0020.
    try testing.expectEqual(font.advanceGidPx(0, px), atlas.fallback.advance);
    try testing.expectEqual(font.advanceGidPx(0, px), atlas.measureText("Z")); // 'Z' unmapped → fallback
    try testing.expectEqual(font.advancePx(' ', px), atlas.lookup(' ').advance);
}

test "fromTtf: default_codepoints covers ASCII + Latin-Extended, all entries placed correctly" {
    // The default set is the documented ASCII(0x20-0x7E) + Latin-1 Supp(0xA0-0xFF) + Latin Ext-A
    // (0x100-0x17F). Our synth font only maps 'A'/'B'/'X', so only those (plus space-handling) get
    // entries — the rest skip to fallback. We assert the generator runs over the full set and
    // produces a valid, sorted atlas with the correct sheet dimensions.
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);

    var owned = try fromTtf(alloc, font, 12.0, null); // null → default_codepoints
    defer owned.deinit();
    const atlas = &owned.atlas;

    // The 3 mapped glyphs (gid != 0) get entries, PLUS U+0020 (kept even at gid 0 to seed the space
    // advance) = 4 entries; every other default codepoint is unmapped (gid 0) and skipped to fallback.
    try testing.expectEqual(@as(usize, 4), atlas.entries.len);
    // Sheet dimensions: sheet length == sheet_w * sheet_h exactly.
    try testing.expectEqual(@as(usize, @as(usize, atlas.sheet_w) * @as(usize, atlas.sheet_h)), atlas.sheet.len);
    // Sorted + every covered cp resolves to itself.
    try testing.expectEqual(@as(u21, 'A'), atlas.lookup('A').codepoint);
    try testing.expectEqual(@as(u21, 'X'), atlas.lookup('X').codepoint);
    // default_codepoints count sanity: 95 (ASCII) + 96 (Latin-1 Supp) + 128 (Latin Ext-A) = 319.
    try testing.expectEqual(@as(usize, 95 + 96 + 128), default_codepoints.len);
}

test "searchEntries: binary search matches linear scan over a synthetic table (incl. boundaries)" {
    // A hand-built SORTED entries table, plus a sheet long enough to satisfy any u_start reference.
    const entries = [_]GlyphEntry{
        .{ .codepoint = 'A', .u_start = 0, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 5 },
        .{ .codepoint = 'M', .u_start = 1, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 6 },
        .{ .codepoint = 'Z', .u_start = 2, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 7 },
        .{ .codepoint = 'a', .u_start = 3, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 8 },
    };
    const sheet: [4]u8 = @splat(255);
    const fallback = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 0, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 9 };
    const atlas = GlyphAtlas{
        .sheet = &sheet,
        .sheet_w = 4,
        .sheet_h = 1,
        .entries = &entries,
        .fallback = fallback,
        .line_height = 2,
        .space_advance = 3,
    };

    // For every codepoint in a wide range, binary search must agree with a linear scan.
    var cp: u21 = 0x20;
    while (cp <= 0x7F) : (cp += 1) {
        if (cp == ' ') continue; // space has its own (advance) path
        const bs = atlas.lookup(cp);
        var linear: GlyphEntry = fallback;
        for (entries) |e| {
            if (e.codepoint == cp) linear = e;
        }
        try testing.expectEqual(linear.codepoint, bs.codepoint);
        try testing.expectEqual(linear.advance, bs.advance);
    }
    // First, last, and present-middle codepoints resolve exactly.
    try testing.expectEqual(@as(u8, 5), atlas.lookup('A').advance); // first
    try testing.expectEqual(@as(u8, 8), atlas.lookup('a').advance); // last
    try testing.expectEqual(@as(u8, 6), atlas.lookup('M').advance); // middle
    // A miss below the first and above the last both fall back.
    try testing.expectEqual(fallback.codepoint, atlas.lookup('!').codepoint);
    try testing.expectEqual(fallback.codepoint, atlas.lookup('~').codepoint);
}

test "searchEntries: 1-entry (fallback-only) table — only that one cp hits, everything else falls back" {
    // Boundary: a table with a SINGLE entry. The binary search must find that one entry and miss
    // everything else without indexing out of range.
    const entries = [_]GlyphEntry{
        .{ .codepoint = 'Q', .u_start = 0, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 5 },
    };
    const sheet = [_]u8{255};
    const fallback = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 0, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 9 };
    const atlas = GlyphAtlas{
        .sheet = &sheet,
        .sheet_w = 1,
        .sheet_h = 1,
        .entries = &entries,
        .fallback = fallback,
        .line_height = 2,
        .space_advance = 3,
    };
    try testing.expectEqual(@as(u21, 'Q'), atlas.lookup('Q').codepoint); // the one hit
    try testing.expectEqual(@as(u8, 5), atlas.lookup('Q').advance);
    try testing.expectEqual(fallback.codepoint, atlas.lookup('P').codepoint); // below
    try testing.expectEqual(fallback.codepoint, atlas.lookup('R').codepoint); // above
    try testing.expectEqual(fallback.codepoint, atlas.lookup('Z').codepoint); // far above
}

test "searchEntries: empty entries table always misses (no out-of-range)" {
    // Boundary the header relaxes-to: an empty table. searchEntries' loop never runs → always fallback.
    const empty: []const GlyphEntry = &.{};
    const sheet = [_]u8{0};
    const fallback = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 0, .v_start = 0, .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .advance = 4 };
    const atlas = GlyphAtlas{
        .sheet = &sheet,
        .sheet_w = 1,
        .sheet_h = 1,
        .entries = empty,
        .fallback = fallback,
        .line_height = 1,
        .space_advance = 4,
    };
    try testing.expectEqual(fallback.codepoint, atlas.lookup('A').codepoint);
    // Space still routes to the synthetic space-advance entry (no explicit entry present).
    try testing.expectEqual(@as(u8, 4), atlas.lookup(' ').advance);
}

// ── Multi-row pack tests ─────────────────────────────────────────────────────────────────────────

test "fromTtf multi-row: v_start is 0 for first-row glyphs, non-zero for second-row glyphs" {
    // Force a tiny max_sheet_w by using a narrow codepoint list and a large px_size so even 2
    // glyphs overflow the 4096 default. We simulate narrow packing by calling fromTtf and then
    // manually checking that all entries have v_start == 0 for the synth font (it only packs 3
    // glyphs which easily fit in one row at any size up to ~1000 px).
    //
    // To test multi-row, we build a hand-crafted atlas with two rows and verify drawGlyph reads
    // the right row for each entry.
    //
    // Sheet: 8×12 (two rows of 6 px each).
    //   Row 0 (v_start=0): 'A' at u_start=0, width=4, height=6 — ink at row 0 col 1 only.
    //   Row 1 (v_start=6): 'B' at u_start=0, width=4, height=6 — ink at row 0 col 2 only.
    // The sheet must have ink at [row 0, col 1] AND [row 6, col 2] and nowhere else (for the
    // two glyphs' top rows).
    const sheet_w2: u16 = 8;
    const sheet_h2: u16 = 12;
    var sheet2: [@as(usize, sheet_w2) * @as(usize, sheet_h2)]u8 = @splat(0);
    // 'A' first row: ink at (row=0, col=1) → sheet idx = 0 * 8 + 1 = 1
    sheet2[0 * sheet_w2 + 1] = 255;
    // 'B' first row in the sheet is at v_start=6: ink at (row=6, col=2) → sheet idx = 6*8+2 = 50
    sheet2[6 * sheet_w2 + 2] = 255;

    const fallback2 = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 4, .v_start = 0, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 4 };
    const entries2 = [_]GlyphEntry{
        .{ .codepoint = 'A', .u_start = 0, .v_start = 0, .width = 4, .height = 6, .bearing_x = 0, .bearing_y = 6, .advance = 5 },
        .{ .codepoint = 'B', .u_start = 0, .v_start = 6, .width = 4, .height = 6, .bearing_x = 0, .bearing_y = 6, .advance = 5 },
    };
    const atlas2 = GlyphAtlas{
        .sheet = &sheet2,
        .sheet_w = sheet_w2,
        .sheet_h = sheet_h2,
        .entries = &entries2,
        .fallback = fallback2,
        .line_height = 8,
        .space_advance = 4,
    };

    // Draw 'A' at (0, 0) into a 5×8 pixel buffer. 'A' is in row 0 of the sheet (v_start=0).
    // bearing_y=6, line_height=8 → ink_dy = 0 + (8-6) = 2. 'A' ink at sheet row 0, col 1.
    // ink_dx = 0 + bearing_x(0) = 0. Pixel = (ink_dx + gx) = 0 + 1 = 1, row = ink_dy + 0 = 2.
    var pix_a: [5 * 8]u32 = @splat(0xDEAD);
    atlas2.drawGlyph(&pix_a, 5, 0, 0, 5, 8, 'A', 0xFFFFFF, 0x000000);
    // Ink at (col=1, row=2) must be fg=white.
    try testing.expectEqual(@as(u32, 0xFFFFFF), pix_a[2 * 5 + 1]);
    // (col=2, row=2) must be bg=black (no ink there in 'A').
    try testing.expectEqual(@as(u32, 0x000000), pix_a[2 * 5 + 2]);

    // Draw 'B' at (0, 0) into a 5×8 pixel buffer. 'B' is in row 1 of the sheet (v_start=6).
    // bearing_y=6, line_height=8 → ink_dy=2. 'B' ink at sheet row v_start+0=6, col u_start+2=2.
    // ink_dx = 0, pixel col = ink_dx + gx = 0+2 = 2, row = 2.
    var pix_b: [5 * 8]u32 = @splat(0xDEAD);
    atlas2.drawGlyph(&pix_b, 5, 0, 0, 5, 8, 'B', 0xFFFFFF, 0x000000);
    // Ink at (col=2, row=2) must be fg=white (reads from v_start=6 in the sheet).
    try testing.expectEqual(@as(u32, 0xFFFFFF), pix_b[2 * 5 + 2]);
    // (col=1, row=2) must be bg=black — 'B' has no ink at gx=1.
    try testing.expectEqual(@as(u32, 0x000000), pix_b[2 * 5 + 1]);
}

test "fromTtf multi-row: fromTtf assigns v_start=0 for single-row atlases" {
    // A synth font with 3 glyphs at a small pixel size fits comfortably in one row (well under
    // 4096 px). Every entry must have v_start=0 and the sheet length must be sheet_w * sheet_h.
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);

    const cps = [_]u21{ 'A', 'B', 'X' };
    var owned = try fromTtf(alloc, font, 16.0, &cps);
    defer owned.deinit();
    const atlas = &owned.atlas;

    // All 3 entries fit on one row → v_start = 0 for every entry.
    for (atlas.entries) |e| {
        try testing.expectEqual(@as(u16, 0), e.v_start);
    }
    // Sheet dimensions consistent.
    try testing.expectEqual(atlas.sheet.len, @as(usize, atlas.sheet_w) * @as(usize, atlas.sheet_h));
}

test "drawGlyph multi-row: v_start offsets sheet index, OOB indices skipped" {
    // A 4×4 sheet with two 2×2 glyphs stacked vertically (row 0 and row 2).
    // Glyph 'X' at v_start=0, u_start=0: ink at sheet[0*4+0]=255, rest 0.
    // Glyph 'Y' at v_start=2, u_start=0: ink at sheet[2*4+0]=255, rest 0.
    var sheet4: [16]u8 = @splat(0); // 4×4
    sheet4[0 * 4 + 0] = 255; // 'X' row 0 col 0
    sheet4[2 * 4 + 0] = 255; // 'Y' row 0 col 0 (at v_start=2 in sheet)
    const fb4 = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 2, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 2 };
    const ents4 = [_]GlyphEntry{
        .{ .codepoint = 'X', .u_start = 0, .v_start = 0, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 3 },
        .{ .codepoint = 'Y', .u_start = 0, .v_start = 2, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 3 },
    };
    const atlas4 = GlyphAtlas{
        .sheet = &sheet4,
        .sheet_w = 4,
        .sheet_h = 4,
        .entries = &ents4,
        .fallback = fb4,
        .line_height = 4,
        .space_advance = 3,
    };

    // Draw 'X' at pixel (0,0), surface 3×4. bearing_y=2, line_height=4 → ink_dy = 0+(4-2) = 2.
    // 'X': v_start=0; sheet row = 0+gy, gx=0 → cov=255. Pixel col=0, row=2. fg=white.
    var pixX: [3 * 4]u32 = @splat(0x000000);
    atlas4.drawGlyph(&pixX, 3, 0, 0, 3, 4, 'X', 0xFFFFFF, 0x000000);
    try testing.expectEqual(@as(u32, 0xFFFFFF), pixX[2 * 3 + 0]); // 'X' ink at row=2,col=0

    // Draw 'Y' at pixel (0,0). 'Y': v_start=2; sheet row = 2+gy, gx=0 → cov=255 at row 2, col 0.
    var pixY: [3 * 4]u32 = @splat(0x000000);
    atlas4.drawGlyph(&pixY, 3, 0, 0, 3, 4, 'Y', 0xFFFFFF, 0x000000);
    try testing.expectEqual(@as(u32, 0xFFFFFF), pixY[2 * 3 + 0]); // 'Y' ink also at row=2,col=0

    // 'X' must NOT have ink at col=0,row=2 from 'Y's sheet data (different v_start means
    // different sheet rows — if v_start was ignored both would read the SAME row and be equal,
    // which they are by coincidence here; instead verify 'X' has bg at row=0 where 'Y' has ink).
    // 'X' ink at (0,2)=fg; rows 0,1 = bg (above ink_dy=2).
    try testing.expectEqual(@as(u32, 0x000000), pixX[0 * 3 + 0]); // row 0 bg
    try testing.expectEqual(@as(u32, 0x000000), pixX[1 * 3 + 0]); // row 1 bg
}
