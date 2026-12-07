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
//! would push the current row past the row limit (default 4096) the packer wraps to a new row.
//! Each `GlyphEntry` carries `u_start` (horizontal offset within its row), `v_start` (the row's
//! top pixel in the sheet, in pixels), and its layout metrics (advance, bearing_x, bearing_y,
//! width, height). Rendering BLENDS the coverage byte over the pixel under it in the caller's `fg`
//! — a value of 128 = 50% blend — and writes nothing for zero coverage. This keeps the atlas format
//! simple (u8 coverage, no colour encoding) and lets the caller use any fg/bg they want.
//!
//! ## Baseline
//! `ascent`, `descent` and `line_gap` (the font's `hhea`) make `line_height = ascent + descent + line_gap`.
//! A glyph's ink top sits `ascent - bearing_y` rows below the line box top, with `bearing_y` signed (pixels
//! from the baseline UP to the ink top), so a descender hangs below the baseline row.
//!
//! ## Seam contract
//! `atlasMetrics(ctx)` returns a `FontMetrics` whose `face` is `.atlas`; it plugs into
//! `PixelSurface.metrics` and the `layoutContext(metrics)` factory like `font8x8_metrics` /
//! `font8x16_metrics`, and `drawTextPixel` on that surface switches on the face and uses variable
//! advances. An atlas face has no cell glyphs: the `CellAdapter` accepts only a bitmap face, so the
//! surface keeps one for its cell grid (`PixelSurface.cell_metrics`). For a direct proportional draw
//! use `drawTextPixelAtlas` or `PixelSurface.drawTextAtlas`.
//!
//! ## TTF generation (`fromTtf`)
//! `fromTtf` rasterizes a `ttf.TtfFont` into a `GlyphAtlas` — coverage sheet + sorted `GlyphEntry`
//! table + ascent/descent/line gap — for a codepoint set (`default_codepoints` = ASCII +
//! Latin-Extended). The packer wraps glyphs to a new row when a glyph would push the current row
//! past `FromTtfOpts.max_sheet_w` (default 4096 px). Each `GlyphEntry` stores its `v_start` (row top
//! in the sheet). A glyph or sheet the `u16` fields cannot hold is `error.SizeUnsupported`. A glyph the
//! rasterizer refuses is skipped (it draws as `.notdef`), so one bad glyph never fails the atlas. The
//! hand-baked `test_atlas` has all entries at `v_start = 0`; atlases are built only through
//! `GlyphAtlas.init`, which checks the entry and kern tables are sorted.

const std = @import("std");
const ps = @import("pixel_surface.zig");
const fb = @import("framebuffer.zig");
const ttf = @import("ttf.zig");

const FontMetrics = ps.FontMetrics;
const BitmapFont = fb.BitmapFont;
const Rgba = ps.Rgba;

// ── GlyphEntry ──────────────────────────────────────────────────────────────────────────────────

/// Per-glyph atlas metrics. All units are pixels. Every field is wide enough for `ttf.max_raster_dim`
/// (4096) glyphs, so no glyph the rasterizer can produce is cropped or wrapped; what the types cannot hold
/// is refused with `error.SizeUnsupported` (see `fromTtfOpts`).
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
    width: u16,
    /// Height of the glyph in the atlas sheet. Must be ≤ `GlyphAtlas.sheet_h`.
    height: u16,
    /// Horizontal bearing: the glyph's leftmost ink column sits `bearing_x` pixels to the right of
    /// the pen origin. Signed so glyphs that overhang left can use negative values.
    bearing_x: i16,
    /// Vertical bearing: pixels from the pen's BASELINE up to the top of the glyph's ink. Signed: a glyph
    /// that lies wholly below the baseline (an underscore) has a negative value. The top of the ink is
    /// drawn `ascent - bearing_y` rows below the top of the line box, so the descender of a 'g' lands below
    /// the baseline row instead of at the line top.
    bearing_y: i16,
    /// Horizontal advance: how far to move the pen after this glyph (the "em-advance" in pixels). This
    /// is the key win over fixed-cell fonts: 'i' can advance 4 px while 'W' advances 10 px.
    advance: u16,
};

/// A baked kerning pair: the whole-pixel adjustment applied to the pen advance BETWEEN an ordered
/// codepoint pair `left` → `right`. Negative tightens (the common case, e.g. "AV", "To"); positive
/// loosens. Baked from the font's `kern` table at atlas-build time (`fromTtf`), keyed by codepoint
/// rather than glyph index so the atlas stays self-contained (it doesn't retain the `TtfFont`).
/// Sorted ascending by `(left, right)` for the binary search in `GlyphAtlas.kernAdjust`.
pub const KernPair = struct {
    left: u21,
    right: u21,
    adjust: i16,
};

// ── GlyphAtlas ──────────────────────────────────────────────────────────────────────────────────

/// A pre-baked glyph atlas: a coverage pixel sheet + per-glyph metrics table.
///
/// `sheet` is a u8 coverage buffer (values 0–255; 255 = fully opaque, 0 = fully transparent).
/// It is `sheet_w × sheet_h` in size, row-major (row 0 is the top), pitch = `sheet_w`. Glyphs
/// are packed left-to-right; when the current row would exceed the row limit the packer wraps to
/// a new row. Each `GlyphEntry` stores its row's top (`v_start`) so `drawGlyph` can address the
/// correct sheet rows regardless of how many rows the atlas spans.
///
/// `entries` is sorted strictly ascending by `codepoint` and `kern_pairs` strictly ascending by
/// `(left, right)`: the lookups are binary searches. Build an atlas only through `init`, which checks both
/// orders (at compile time for a comptime atlas such as `test_atlas`); treat the two slices as read-only.
/// A missing codepoint falls back to the `fallback` entry (conventionally the '?' glyph or the .notdef box).
pub const GlyphAtlas = struct {
    /// Coverage pixel sheet (u8 per pixel, row-major, pitch = sheet_w). Slice length = sheet_w × sheet_h.
    sheet: []const u8,
    /// Width of the sheet in pixels.
    sheet_w: u16,
    /// Height of the sheet in pixels (total over all rows).
    sheet_h: u16,
    /// Glyph metrics table, sorted strictly ascending by codepoint (read-only; see `init`).
    entries: []const GlyphEntry,
    /// Fallback glyph used when the requested codepoint has no entry.
    fallback: GlyphEntry,
    /// Pixels from the baseline up to the line box top (the font's `hhea` ascender).
    ascent: u16,
    /// Pixels from the baseline down to the line box bottom (the `hhea` descender's magnitude).
    descent: u16,
    /// Extra leading below the line box's descent (the `hhea` lineGap).
    line_gap: u16,
    /// The vertical advance per text line: `ascent + descent + line_gap`.
    line_height: u16,
    /// Default advance used for the SPACE character if no explicit entry is present.
    space_advance: u16,
    /// Baked kerning pairs, sorted strictly ascending by `(left, right)` (read-only; see `init`). EMPTY by
    /// default: a hand-built atlas or a font with no `kern` table carries no pairs, and every measure/draw
    /// is byte-identical to the un-kerned path (the adjustment is 0).
    kern_pairs: []const KernPair,

    /// Everything an atlas holds besides the two sorted tables.
    pub const Parts = struct {
        sheet: []const u8,
        sheet_w: u16,
        sheet_h: u16,
        fallback: GlyphEntry,
        ascent: u16,
        descent: u16 = 0,
        line_gap: u16 = 0,
        space_advance: u16,
    };

    /// The only constructor. Checks `entries` is strictly ascending by codepoint and `kern_pairs` strictly
    /// ascending by `(left, right)` (a violation panics; evaluated at comptime it is a compile error), then
    /// derives `line_height`. The slices are borrowed: they must outlive the atlas.
    pub fn init(entries: []const GlyphEntry, kern_pairs: []const KernPair, parts: Parts) GlyphAtlas {
        for (entries, 0..) |e, i| {
            if (i > 0 and entries[i - 1].codepoint >= e.codepoint) @panic("GlyphAtlas.init: entries must be strictly ascending by codepoint");
        }
        for (kern_pairs, 0..) |k, i| {
            if (i == 0) continue;
            const p = kern_pairs[i - 1];
            if (p.left > k.left or (p.left == k.left and p.right >= k.right)) @panic("GlyphAtlas.init: kern_pairs must be strictly ascending by (left, right)");
        }
        return .{
            .sheet = parts.sheet,
            .sheet_w = parts.sheet_w,
            .sheet_h = parts.sheet_h,
            .entries = entries,
            .fallback = parts.fallback,
            .ascent = parts.ascent,
            .descent = parts.descent,
            .line_gap = parts.line_gap,
            .line_height = parts.ascent +| parts.descent +| parts.line_gap,
            .space_advance = parts.space_advance,
            .kern_pairs = kern_pairs,
        };
    }

    /// The whole-pixel kern adjustment to apply to the pen between an ordered codepoint pair
    /// `left` → `right`. Binary-searches `kern_pairs`; returns 0 when there is no pair, or the atlas carries
    /// no kern table. Applied by `measureText` and `drawTextPixelAtlas`.
    pub fn kernAdjust(self: *const GlyphAtlas, left: u21, right: u21) i16 {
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

    /// Binary-search `entries` for `cp`. Returns the matching entry, or `null` on miss. An empty table
    /// simply always misses (the loop body never runs).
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

    /// The pixel rectangle a glyph may touch: columns `[x0, x1)` and rows `[y0, y1)` of the destination.
    pub const Clip = struct { x0: u32, x1: u32, y0: u32, y1: u32 };

    /// Blend one codepoint `cp`'s coverage over the pixels already in `pixels` (stride `pitch`), in `fg`.
    /// `pen_x` is the pen origin and `line_y` the top of the line box; the ink lands at
    /// `(pen_x + bearing_x, line_y + ascent - bearing_y)`. Writes are cut to `clip`, so a glyph with a
    /// negative bearing never writes left of the run and a descender never writes below the clip. A pixel of
    /// zero coverage is not written, which is what keeps the previous glyph's ink under a tight kern: the
    /// background is the CALLER's to paint, once (`drawTextPixelAtlas` does).
    ///
    /// The caller drives the pen forward by `entry.advance`, NOT `glyph.width`, so proportional spacing holds.
    pub fn drawGlyph(
        self: *const GlyphAtlas,
        pixels: []u32,
        pitch: u32,
        pen_x: u32,
        line_y: i64,
        clip: Clip,
        cp: u21,
        fg: Rgba,
    ) void {
        const entry = self.lookup(cp);
        // No ink (a space): nothing to blend.
        if (entry.width == 0 or entry.height == 0) return;

        const ink_x: i64 = @as(i64, pen_x) + entry.bearing_x;
        const ink_y: i64 = line_y + @as(i64, self.ascent) - entry.bearing_y;
        // The visible window of the glyph's own pixel grid.
        const gx0: i64 = @max(0, @as(i64, clip.x0) - ink_x);
        const gx1: i64 = @min(entry.width, @as(i64, clip.x1) - ink_x);
        const gy0: i64 = @max(0, @as(i64, clip.y0) - ink_y);
        const gy1: i64 = @min(entry.height, @as(i64, clip.y1) - ink_y);
        if (gx0 >= gx1 or gy0 >= gy1) return;

        var gy: usize = @intCast(gy0);
        while (gy < gy1) : (gy += 1) {
            const py: usize = @intCast(ink_y + @as(i64, @intCast(gy)));
            const sheet_row = (@as(usize, entry.v_start) + gy) * @as(usize, self.sheet_w);
            var gx: usize = @intCast(gx0);
            while (gx < gx1) : (gx += 1) {
                const sheet_idx = sheet_row + @as(usize, entry.u_start) + gx;
                if (sheet_idx >= self.sheet.len) break;
                const cov = self.sheet[sheet_idx];
                if (cov == 0) continue;
                const px: usize = @intCast(ink_x + @as(i64, @intCast(gx)));
                const idx = py * @as(usize, pitch) + px;
                if (idx >= pixels.len) continue;
                pixels[idx] = blendRgba(pixels[idx], fg, cov);
            }
        }
    }
};

// ── TTF → atlas generation ────────────────────────────────────────────────────────────────────────
//
// `fromTtf` rasterizes a `ttf.TtfFont` into a `GlyphAtlas` (coverage sheet + sorted `GlyphEntry`
// table + ascent/descent/line gap). Glyphs are packed left-to-right; when a glyph would push the
// current row past the row limit (default 4096) the packer wraps to a new row. Each `GlyphEntry`
// carries the `v_start` of the row it was placed on (0 for first-row glyphs). `drawGlyph` reads
// `v_start` so multi-row atlases render correctly.
//
// SHEET DIMENSIONS: `sheet_w` = max across all rows' actual widths; `sheet_h` = sum of per-row
// heights (one row height per row). The packer rasterizes every glyph and assigns it a
// `(u_start, v_start)` position, then blits into the allocated buffer. A font + size whose sheet
// would not fit the entry/sheet types (65 535 px per axis) is `error.SizeUnsupported`, never a panic.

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

/// A `GlyphAtlas` whose `sheet`, `entries` and `kern_pairs` slices are heap-owned. `fromTtf` returns this so
/// the caller manages the lifetime; call `deinit` to free the backing allocations. `atlas` plugs into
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

/// What `fromTtf` can fail with: the font's own errors, allocation, and `SizeUnsupported` when a glyph or the
/// sheet would not fit the entry / sheet field types (`u16` per axis).
pub const BuildError = ttf.Error || std.mem.Allocator.Error || error{SizeUnsupported};

/// The default maximum width of one atlas row used by `fromTtf`. Glyphs that would push a row past
/// this wrap to a new row. 4096 px fits ASCII + Latin-Extended at any reasonable size without
/// splitting (≈ 320 glyphs × ≤12 px wide = ~3840 px).
pub const default_max_sheet_w: u32 = 4096;

/// `fromTtf` knobs.
pub const FromTtfOpts = struct {
    /// A glyph that would push the current row's width past this wraps to a new row.
    max_sheet_w: u32 = default_max_sheet_w,
};

/// `fromTtfOpts` with the defaults.
pub fn fromTtf(
    alloc: std.mem.Allocator,
    font: ttf.TtfFont,
    px_size: f32,
    codepoints: ?[]const u21,
) BuildError!OwnedAtlas {
    return fromTtfOpts(alloc, font, px_size, codepoints, .{});
}

/// Narrow `v` to `T`, or `SizeUnsupported`.
fn fit(comptime T: type, v: u32) error{SizeUnsupported}!T {
    if (v > std.math.maxInt(T)) return error.SizeUnsupported;
    return @intCast(v);
}

/// Rasterize each codepoint in `codepoints` (use `default_codepoints` for the documented ASCII +
/// Latin-Extended set) from `font` at `px_size` pixels and pack them into a multi-row coverage
/// sheet (row-wrapping when a glyph would push the current row past `opts.max_sheet_w`),
/// producing a `GlyphAtlas` with an `entries` table sorted ascending by codepoint (duplicates in
/// `codepoints` collapse to one entry). The returned `OwnedAtlas` owns the sheet + tables: call `deinit`.
///
/// Coverage policy: a codepoint with no glyph in the font (`glyphIndex` → 0 / `.notdef`) is SKIPPED, the
/// space included: it gets no entry and at run-time falls through to `fallback` (a space to
/// `space_advance`, `round(px_size / 4)`). A codepoint whose glyph the rasterizer refuses
/// (`Truncated` / `Malformed` / `OutOfRange`, a hostile or damaged outline) is skipped the same way, so one
/// bad glyph never fails the atlas; `OutOfMemory` propagates. The fallback entry is the font's `.notdef`
/// (gid 0) rasterized once and appended to the last row (or a new row if it doesn't fit); a `.notdef` that
/// cannot be rasterized is an empty fallback with its advance. A glyph with no ink (a mapped space) still
/// gets an entry carrying its advance (zero width/height).
///
/// Vertical metrics: `ascent`/`descent`/`line_gap` come from the font's `hhea`, so `line_height` is the
/// font's own line pitch and a glyph's ink is placed against the baseline (descenders hang below it). A font
/// whose `hhea` carries no ascent or descent takes the baked glyphs' ink extents instead.
///
/// `error.SizeUnsupported`: a glyph or the sheet exceeds what `GlyphEntry` and the sheet fields hold (derived
/// from the field types), caught as the packer reaches it.
pub fn fromTtfOpts(
    alloc: std.mem.Allocator,
    font: ttf.TtfFont,
    px_size: f32,
    codepoints: ?[]const u21,
    opts: FromTtfOpts,
) BuildError!OwnedAtlas {
    const cps = codepoints orelse default_codepoints;
    const max_w = @max(opts.max_sheet_w, 1);
    const glyph_max_w = std.math.maxInt(@FieldType(GlyphEntry, "width"));
    const glyph_max_h = std.math.maxInt(@FieldType(GlyphEntry, "height"));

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
    var space_advance: u16 = std.math.lossyCast(u16, @round(px_size / 4.0));

    for (cps) |cp| {
        const gid = font.glyphIndex(cp);
        // No glyph in the font for this codepoint → skip (falls back to `fallback` at run-time; a space
        // keeps the `px_size / 4` advance rather than drawing .notdef).
        if (gid == 0) continue;

        // Reserve the slot first: a failed append must not leave a rasterized bitmap to leak.
        try staged.ensureUnusedCapacity(alloc, 1);
        var gb = font.rasterizeGlyph(alloc, gid, px_size) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // A bitmap past the raster cap is a SIZE problem (a huge px_size), not a bad glyph: skipping
            // every glyph would build an empty atlas that draws nothing.
            error.TooLarge => return error.SizeUnsupported,
            // A hostile or damaged glyph draws as .notdef: no entry, the atlas still builds.
            error.Truncated, error.Malformed, error.OutOfRange => continue,
            else => |e| return e,
        };
        errdefer gb.deinit(alloc);
        // Advance comes from the canonical source-of-truth helper (NOT a second local round of
        // gb.advance) so the atlas measure path provably converges with the ttf advance metric.
        if (cp == ' ') space_advance = font.advanceGidPx(gid, px_size);

        // Zero-ink glyphs (a mapped space with no bitmap) take no horizontal space in the sheet.
        const gw = gb.w;
        const gh = gb.h;
        if (gw > glyph_max_w or gh > glyph_max_h) return error.SizeUnsupported;

        // If this glyph doesn't fit on the current row, wrap to a new one.
        if (gw > 0 and cur_row_x + gw > max_w and cur_row_x > 0) {
            // Close the current row: advance v_start by its height, reset x.
            cur_row_y += cur_row_h;
            cur_row_x = 0;
            cur_row_h = 0;
        }

        const u_start = try fit(u16, cur_row_x);
        const v_start = try fit(u16, cur_row_y);
        if (gw > 0) {
            cur_row_x += gw;
            cur_row_h = @max(cur_row_h, gh);
            sheet_max_w = @max(sheet_max_w, cur_row_x);
            // The sheet must stay addressable: refuse as soon as it cannot, before more glyphs are staged.
            _ = try fit(u16, cur_row_x);
            _ = try fit(u16, cur_row_y + cur_row_h);
        }
        staged.appendAssumeCapacity(.{ .cp = cp, .gb = gb, .u_start = u_start, .v_start = v_start });
    }
    const body_h: u32 = cur_row_y + cur_row_h;

    // Sorted by codepoint; a duplicate codepoint keeps its first glyph (the later one's sheet space is
    // simply unused) so the table is strictly ascending, as `GlyphAtlas.init` requires.
    std.mem.sort(Staged, staged.items, {}, struct {
        fn lt(_: void, a: Staged, b: Staged) bool {
            return a.cp < b.cp;
        }
    }.lt);
    {
        var w: usize = 0;
        for (staged.items, 0..) |s, r| {
            if (w > 0 and staged.items[w - 1].cp == s.cp) {
                var dup = s;
                dup.gb.deinit(alloc);
                continue;
            }
            staged.items[w] = staged.items[r];
            w += 1;
        }
        staged.shrinkRetainingCapacity(w);
    }

    // ── Build the fallback entry from the font's `.notdef` (gid 0), appended to the last row
    // (or a new row if it would overflow). The fallback sits after all staged glyphs.
    var fb_gb = font.rasterizeGlyph(alloc, 0, px_size) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return error.SizeUnsupported,
        error.Truncated, error.Malformed, error.OutOfRange => ttf.GlyphBitmap{ .cov = &[_]u8{}, .w = 0, .h = 0, .left = 0, .top = 0, .advance = 0 },
        else => |e| return e,
    };
    defer fb_gb.deinit(alloc);
    if (fb_gb.w > glyph_max_w or fb_gb.h > glyph_max_h) return error.SizeUnsupported;

    var fb_row_x = cur_row_x; // pen after the last staged glyph
    var fb_row_y = cur_row_y;
    var fb_row_h = cur_row_h;
    if (fb_gb.w > 0 and fb_row_x + fb_gb.w > max_w and fb_row_x > 0) {
        fb_row_y += fb_row_h;
        fb_row_x = 0;
        fb_row_h = 0;
    }
    const fb_u_start = try fit(u16, fb_row_x);
    const fb_v_start = try fit(u16, fb_row_y);
    if (fb_gb.w > 0) {
        fb_row_x += fb_gb.w;
        fb_row_h = @max(fb_row_h, fb_gb.h);
        sheet_max_w = @max(sheet_max_w, fb_row_x);
    }
    const total_h: u32 = fb_row_y + fb_row_h;
    const total_h_actual: u32 = if (total_h > 0) total_h else body_h;

    // Final sheet size: the widest row by the stacked rows, both within u16.
    const total_w = try fit(u16, sheet_max_w);
    const sheet_h = try fit(u16, total_h_actual);

    // ── Allocate the sheet and blit every staged glyph + the fallback into it.
    const sheet = try alloc.alloc(u8, @as(usize, total_w) * @as(usize, sheet_h));
    errdefer alloc.free(sheet);
    @memset(sheet, 0);
    for (staged.items) |s| {
        blitInto(sheet, total_w, s.u_start, s.v_start, s.gb);
    }
    blitInto(sheet, total_w, fb_u_start, fb_v_start, fb_gb);

    // ── Build the entries table (already sorted). bearing_y = -top (top is baseline→top edge, +down;
    // above-baseline ink has negative top → positive bearing_y, a glyph wholly below the baseline a negative one).
    var entries = try alloc.alloc(GlyphEntry, staged.items.len);
    errdefer alloc.free(entries);
    for (staged.items, 0..) |s, idx| {
        entries[idx] = .{
            .codepoint = s.cp,
            .u_start = s.u_start,
            .v_start = s.v_start,
            .width = @intCast(s.gb.w),
            .height = @intCast(s.gb.h),
            .bearing_x = std.math.lossyCast(i16, s.gb.left),
            .bearing_y = std.math.lossyCast(i16, @as(i32, 0) -| s.gb.top),
            // Canonical advance (the TTF-convergence source of truth) — see `TtfFont.advancePx`.
            .advance = font.advancePx(s.cp, px_size),
        };
    }

    const fallback = GlyphEntry{
        .codepoint = 0xFFFD, // the TOFU/replacement codepoint, conventionally the .notdef box
        .u_start = fb_u_start,
        .v_start = fb_v_start,
        .width = @intCast(fb_gb.w),
        .height = @intCast(fb_gb.h),
        .bearing_x = std.math.lossyCast(i16, fb_gb.left),
        .bearing_y = std.math.lossyCast(i16, @as(i32, 0) -| fb_gb.top),
        // Fallback is the font's `.notdef` (gid 0); its advance comes from the same canonical source.
        .advance = font.advanceGidPx(0, px_size),
    };

    // Vertical metrics from `hhea`. A font whose hhea names neither an ascent nor a descent takes the ink
    // extents of what was baked, so the line box is never empty.
    var ascent = font.ascentPx(px_size);
    var descent = font.descentPx(px_size);
    const line_gap = font.lineGapPx(px_size);
    if (ascent == 0 and descent == 0) {
        for (entries) |e| {
            ascent = @max(ascent, std.math.lossyCast(u16, @as(i32, e.bearing_y)));
            descent = @max(descent, std.math.lossyCast(u16, @as(i32, e.height) - @as(i32, e.bearing_y)));
        }
    }

    // ── Bake the kern-pair table from the font's `kern` table over every ordered pair of atlased
    // codepoints. `entries` is sorted ascending by codepoint, so iterating it left-then-right emits
    // pairs already in `(left, right)` order — the invariant `kernAdjust`'s binary search relies on.
    // Only non-zero (rounded-to-pixel) adjustments are stored; a font with no `kern` table yields an
    // empty table (byte-identical un-kerned measure/draw). Skipped entirely when the font has no kern.
    var kerns: std.ArrayList(KernPair) = .empty;
    errdefer kerns.deinit(alloc);
    if (font.kern_table != null) {
        const scale = font.scaleFor(px_size);
        // Precompute each atlased codepoint's glyph index once (avoids a cmap lookup per inner pair).
        const gids = try alloc.alloc(u16, entries.len);
        defer alloc.free(gids);
        for (entries, 0..) |e, idx| gids[idx] = font.glyphIndex(e.codepoint);
        for (entries, 0..) |le, li| {
            for (entries, 0..) |re, ri| {
                const kfu = font.kern(gids[li], gids[ri]);
                if (kfu == 0) continue;
                const kpx = std.math.lossyCast(i16, @round(@as(f32, @floatFromInt(kfu)) * scale));
                if (kpx == 0) continue;
                try kerns.append(alloc, .{ .left = le.codepoint, .right = re.codepoint, .adjust = kpx });
            }
        }
    }
    const kern_pairs = try kerns.toOwnedSlice(alloc);
    errdefer alloc.free(kern_pairs);

    return .{
        .atlas = GlyphAtlas.init(entries, kern_pairs, .{
            .sheet = sheet,
            .sheet_w = total_w,
            .sheet_h = sheet_h,
            .fallback = fallback,
            .ascent = ascent,
            .descent = descent,
            .line_gap = line_gap,
            .space_advance = space_advance,
        }),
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

/// Opaque context type for atlas-backed `FontMetrics`: the `FontMetrics.text_ctx` of an atlas face points
/// here and `atlasTextWidthFn` casts it back, so the `FontMetrics` (a value type) carries the atlas without
/// copying the table. The atlas the context names must outlive every `FontMetrics` built from it.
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

/// Build a `FontMetrics` whose face is `ctx.atlas`: `textWidth` is the atlas measure, `line_height` the
/// atlas's, and `drawTextPixel` draws through `drawTextPixelAtlas`. An atlas face has no cell glyphs: the
/// `CellAdapter` accepts only a bitmap face, so a surface that draws atlas text keeps a bitmap face for its
/// cell grid (`PixelSurface.cell_metrics`). See `rendering-projections.md` §2 "Self-rendered pixel".
pub fn atlasMetrics(ctx: *const AtlasContext) FontMetrics {
    return .{
        .textWidthFn = atlasTextWidthFn,
        .text_ctx = ctx,
        .line_height = ctx.atlas.line_height,
        .face = .{ .atlas = ctx.atlas },
    };
}

// ── Direct draw path ────────────────────────────────────────────────────────────────────────────

/// One pass over a UTF-8 run's pen positions: decodes each codepoint (an invalid sequence is '?'), applies
/// the baked kern before placing it, and steps the pen by the glyph's advance. Stops at the first glyph that
/// starts at or past `clip_x1`. Shared by the background fill and the glyph blend of `drawTextPixelAtlas`.
const Run = struct {
    atlas: *const GlyphAtlas,
    str: []const u8,
    x: u32,
    clip_x1: u32,
    i: usize = 0,
    pen: u32,
    prev: ?u21 = null,

    const Step = struct { cp: u21, pen: u32, advance: u16 };

    fn init(atlas: *const GlyphAtlas, x: u32, clip_x1: u32, str: []const u8) Run {
        return .{ .atlas = atlas, .str = str, .x = x, .clip_x1 = clip_x1, .pen = x };
    }

    fn next(self: *Run) ?Step {
        if (self.i >= self.str.len or self.pen >= self.clip_x1) return null;
        const seq_len = std.unicode.utf8ByteSequenceLength(self.str[self.i]) catch 1;
        const end = @min(self.i + seq_len, self.str.len);
        const cp = fb.decodeSeq(self.str[self.i..end]) orelse '?';
        // Apply the baked kern adjustment BEFORE placing this glyph (0 for un-kerned atlases → the pen
        // lands identically to the pure-advance path). A negative kern can pull the pen back, but never
        // before the run's start `x` (saturating subtract keeps it in-bounds).
        if (self.prev) |pc| {
            const k = self.atlas.kernAdjust(pc, cp);
            if (k < 0) self.pen -|= @intCast(-@as(i32, k)) else self.pen +|= @intCast(k);
            if (self.pen < self.x) self.pen = self.x;
            if (self.pen >= self.clip_x1) return null;
        }
        const advance = self.atlas.lookup(cp).advance;
        const step = Step{ .cp = cp, .pen = self.pen, .advance = advance };
        self.pen +|= advance;
        self.prev = cp;
        self.i = end;
        return step;
    }
};

/// Draw a UTF-8 string into `pixels` (stride `pitch`) at `(x, y)` using `atlas` for variable-advance
/// rendering, each glyph advancing by its own `entry.advance` (and the baked kern). `y` is the top of the
/// line box; the baseline is `atlas.ascent` below it.
///
/// `clip_x1` and `clip_y1` are the exclusive right/bottom clip edges (matching `PixelSurface.drawTextPixel`);
/// the run never writes left of `x`. A glyph clipped mid-way by an edge is cut there; one that starts past
/// `clip_x1` is skipped.
///
/// `bg`: non-null clears the run's advance extent to `bg` ONCE before any glyph is drawn; null leaves the
/// pixels under it alone (text over a gradient or a hover face). Either way each glyph's coverage is
/// BLENDED over what is there and a zero-coverage pixel is never written, so a glyph never erases its
/// neighbour (a negative kern, or a bearing that reaches into the previous advance).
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
    bg: ?Rgba,
) void {
    drawTextPixelAtlasAt(pixels, pitch, atlas, x, y, clip_x1, clip_y1, str, fg, bg);
}

/// `drawTextPixelAtlas` for a line whose top may lie ABOVE the buffer (`top < 0`): the rows of the line that
/// are inside `[0, clip_y1)` are drawn and the rest cut, unlike a bitmap cell an atlas run can start mid-row.
/// A scrolled band (`PixelSurface.origin_y`) draws the line that straddles its top edge this way.
pub fn drawTextPixelAtlasAt(
    pixels: []u32,
    pitch: u32,
    atlas: *const GlyphAtlas,
    x: u32,
    top: i64,
    clip_x1: u32,
    clip_y1: u32,
    str: []const u8,
    fg: Rgba,
    bg: ?Rgba,
) void {
    const row0: i64 = @max(top, 0);
    const row1: i64 = @min(top + atlas.line_height, clip_y1);
    if (row0 >= row1 or x >= clip_x1) return;
    const y: u32 = @intCast(row0);
    const avail_h: u32 = @intCast(row1 - row0);

    if (bg) |b| {
        var end = x;
        var fill = Run.init(atlas, x, clip_x1, str);
        while (fill.next()) |s| end = @max(end, s.pen +| s.advance);
        end = @min(end, clip_x1);
        var row: u32 = 0;
        while (row < avail_h) : (row += 1) {
            const start = (y + row) * pitch + x;
            if (start >= pixels.len) break;
            const stop = @min(start + (end - x), pixels.len);
            @memset(pixels[start..stop], b);
        }
    }

    const clip = GlyphAtlas.Clip{ .x0 = x, .x1 = clip_x1, .y0 = y, .y1 = y + avail_h };
    var run = Run.init(atlas, x, clip_x1, str);
    while (run.next()) |s| atlas.drawGlyph(pixels, pitch, s.pen, top, clip, s.cp, fg);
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

/// ascent = line height = 8, no descent: a glyph's ink top is `8 - bearing_y` rows below the line top.
pub const test_atlas = GlyphAtlas.init(&test_entries, &.{}, .{
    .sheet = &test_sheet,
    .sheet_w = test_sheet_w,
    .sheet_h = test_sheet_h,
    .fallback = test_fallback,
    .ascent = 8,
    .space_advance = 4,
});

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

const synth = @import("ttf_synth.zig");

// Build a 4-glyph synthetic TTF (units_per_em=1000): gid0=.notdef square, gid1..3 = squares for
// 'A'(0x41), 'B'(0x42), 'X'(0x58). cmap format 4, one segment per char (delta-mapped).
//
// `with_space` adds a fifth glyph (gid 4: no outline, advance 500) mapped from U+0020, so the font HAS a space.
fn synthAtlasTtf(out_alloc: std.mem.Allocator, with_space: bool) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(out_alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var sq = synth.Buf.init(a);
    try synth.squareGlyph(&sq);
    const segs = [_]synth.Seg4{
        .{ .start = 0x20, .end = 0x20, .delta = 4 - 0x20 },
        .{ .start = 0x41, .end = 0x41, .delta = 1 - 0x41 },
        .{ .start = 0x42, .end = 0x42, .delta = 2 - 0x42 },
        .{ .start = 0x58, .end = 0x58, .delta = 3 - 0x58 },
    };
    const cmap = try synth.cmap4(a, if (with_space) segs[0..] else segs[1..]);
    const m: synth.HMetric = .{ .advance = 1000, .lsb = 100 };
    const sp: synth.HMetric = .{ .advance = 500, .lsb = 0 };
    const metrics = [_]synth.HMetric{ m, m, m, m, sp };
    const records = [_][]const u8{ sq.bytes(), sq.bytes(), sq.bytes(), sq.bytes(), "" };
    const n: usize = if (with_space) 5 else 4;
    const blob = try synth.fontFromGlyphs(a, records[0..n], .{
        .cmap = cmap,
        .metrics = metrics[0..n],
    });
    return out_alloc.dupe(u8, blob);
}

test "fromTtf: rasterizes a known glyph to non-empty coverage, entries sorted, fallback on miss" {
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc, false);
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
    const bytes = try synthAtlasTtf(alloc, true);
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
        const raster_adv = std.math.lossyCast(u8, @round(gb.advance));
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
    const bytes = try synthAtlasTtf(alloc, false);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);

    var owned = try fromTtf(alloc, font, 12.0, null); // null → default_codepoints
    defer owned.deinit();
    const atlas = &owned.atlas;

    // The 3 mapped glyphs get entries; every other default codepoint is unmapped (gid 0), the space
    // included, and skipped to fallback.
    try testing.expectEqual(@as(usize, 3), atlas.entries.len);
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
    const atlas = GlyphAtlas.init(&entries, &.{}, .{
        .sheet = &sheet,
        .sheet_w = 4,
        .sheet_h = 1,
        .fallback = fallback,
        .ascent = 2,
        .space_advance = 3,
    });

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
    const atlas = GlyphAtlas.init(&entries, &.{}, .{
        .sheet = &sheet,
        .sheet_w = 1,
        .sheet_h = 1,
        .fallback = fallback,
        .ascent = 2,
        .space_advance = 3,
    });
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
    const atlas = GlyphAtlas.init(empty, &.{}, .{
        .sheet = &sheet,
        .sheet_w = 1,
        .sheet_h = 1,
        .fallback = fallback,
        .ascent = 1,
        .space_advance = 4,
    });
    try testing.expectEqual(fallback.codepoint, atlas.lookup('A').codepoint);
    // Space still routes to the synthetic space-advance entry (no explicit entry present).
    try testing.expectEqual(@as(u8, 4), atlas.lookup(' ').advance);
}

// ── Multi-row pack tests ─────────────────────────────────────────────────────────────────────────

test "drawGlyph multi-row: each entry reads its own sheet row (v_start)" {
    // Hand-built (no fromTtf): a sheet of two rows of 6 px each.
    //   Row 0 (v_start=0): 'A' at u_start=0, width=4, height=6: ink at row 0 col 1 only.
    //   Row 1 (v_start=6): 'B' at u_start=0, width=4, height=6: ink at row 0 col 2 only.
    const sheet_w2: u16 = 8;
    const sheet_h2: u16 = 12;
    var sheet2: [@as(usize, sheet_w2) * @as(usize, sheet_h2)]u8 = @splat(0);
    sheet2[0 * sheet_w2 + 1] = 255;
    sheet2[6 * sheet_w2 + 2] = 255;

    const fallback2 = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 4, .v_start = 0, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 4 };
    const entries2 = [_]GlyphEntry{
        .{ .codepoint = 'A', .u_start = 0, .v_start = 0, .width = 4, .height = 6, .bearing_x = 0, .bearing_y = 6, .advance = 5 },
        .{ .codepoint = 'B', .u_start = 0, .v_start = 6, .width = 4, .height = 6, .bearing_x = 0, .bearing_y = 6, .advance = 5 },
    };
    const atlas2 = GlyphAtlas.init(&entries2, &.{}, .{
        .sheet = &sheet2,
        .sheet_w = sheet_w2,
        .sheet_h = sheet_h2,
        .fallback = fallback2,
        .ascent = 8,
        .space_advance = 4,
    });
    const clip = GlyphAtlas.Clip{ .x0 = 0, .x1 = 5, .y0 = 0, .y1 = 8 };

    // bearing_y=6, ascent=8 → the ink top is 8-6 = 2 rows below the line top.
    var pix_a: [5 * 8]u32 = @splat(0x000000);
    atlas2.drawGlyph(&pix_a, 5, 0, 0, clip, 'A', 0xFFFFFF);
    try testing.expectEqual(@as(u32, 0xFFFFFF), pix_a[2 * 5 + 1]);
    try testing.expectEqual(@as(u32, 0x000000), pix_a[2 * 5 + 2]);

    var pix_b: [5 * 8]u32 = @splat(0x000000);
    atlas2.drawGlyph(&pix_b, 5, 0, 0, clip, 'B', 0xFFFFFF);
    try testing.expectEqual(@as(u32, 0xFFFFFF), pix_b[2 * 5 + 2]); // read from v_start = 6
    try testing.expectEqual(@as(u32, 0x000000), pix_b[2 * 5 + 1]);
}

test "fromTtf row wrap: a narrow max_sheet_w puts later glyphs on later rows and each reads its own bitmap" {
    // The real packer, not a hand-built sheet: the synth glyphs are one 13-px square each at 16 px, so a
    // 20-px row holds ONE and the next glyph wraps.
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc, false);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);

    const cps = [_]u21{ 'A', 'B', 'X' };
    var owned = try fromTtfOpts(alloc, font, 16.0, &cps, .{ .max_sheet_w = 20 });
    defer owned.deinit();
    const atlas = &owned.atlas;

    const ea = atlas.lookup('A');
    const eb = atlas.lookup('B');
    const ex = atlas.lookup('X');
    try testing.expect(ea.height > 0);
    try testing.expectEqual(@as(u16, 0), ea.v_start);
    try testing.expectEqual(ea.height, eb.v_start); // B starts one row height below A
    try testing.expectEqual(ea.height + eb.height, ex.v_start);
    try testing.expectEqual(@as(u16, 0), eb.u_start);
    // The fallback (.notdef) wraps too, below the last glyph.
    try testing.expectEqual(ea.height + eb.height + ex.height, atlas.fallback.v_start);
    try testing.expectEqual(@as(usize, atlas.sheet_w) * atlas.sheet_h, atlas.sheet.len);

    // Every glyph's own sheet rows hold ink (a wrong v_start would read blank rows).
    for ([_]GlyphEntry{ ea, eb, ex }) |e| {
        var any = false;
        for (0..e.height) |gy| {
            for (0..e.width) |gx| {
                if (atlas.sheet[(e.v_start + gy) * atlas.sheet_w + e.u_start + gx] != 0) any = true;
            }
        }
        try testing.expect(any);
    }

    // And a wide row keeps them on one row (the default limit): v_start 0 for all.
    var one_row = try fromTtf(alloc, font, 16.0, &cps);
    defer one_row.deinit();
    for (one_row.atlas.entries) |e| try testing.expectEqual(@as(u16, 0), e.v_start);
}

test "drawGlyph multi-row: v_start offsets the sheet index, so two glyphs on different rows differ" {
    // A 4×4 sheet with two 2×2 glyphs stacked vertically: 'X' at v_start=0 (ink at column 0), 'Y' at
    // v_start=2 (ink at column 1). If v_start were ignored both would read the SAME row and draw alike.
    var sheet4: [16]u8 = @splat(0);
    sheet4[0 * 4 + 0] = 255; // 'X' row 0 col 0
    sheet4[2 * 4 + 1] = 255; // 'Y' row 0 col 1 (sheet row 2)
    const fb4 = GlyphEntry{ .codepoint = 0xFFFD, .u_start = 2, .v_start = 0, .width = 1, .height = 1, .bearing_x = 0, .bearing_y = 1, .advance = 2 };
    const ents4 = [_]GlyphEntry{
        .{ .codepoint = 'X', .u_start = 0, .v_start = 0, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 3 },
        .{ .codepoint = 'Y', .u_start = 0, .v_start = 2, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 3 },
    };
    const atlas4 = GlyphAtlas.init(&ents4, &.{}, .{
        .sheet = &sheet4,
        .sheet_w = 4,
        .sheet_h = 4,
        .fallback = fb4,
        .ascent = 4,
        .space_advance = 3,
    });
    const clip = GlyphAtlas.Clip{ .x0 = 0, .x1 = 3, .y0 = 0, .y1 = 4 };

    // ascent 4, bearing_y 2 → ink top at row 2.
    var pixX: [3 * 4]u32 = @splat(0x000000);
    atlas4.drawGlyph(&pixX, 3, 0, 0, clip, 'X', 0xFFFFFF);
    try testing.expectEqual(@as(u32, 0xFFFFFF), pixX[2 * 3 + 0]);
    try testing.expectEqual(@as(u32, 0x000000), pixX[2 * 3 + 1]);
    try testing.expectEqual(@as(u32, 0x000000), pixX[0 * 3 + 0]); // above the ink

    var pixY: [3 * 4]u32 = @splat(0x000000);
    atlas4.drawGlyph(&pixY, 3, 0, 0, clip, 'Y', 0xFFFFFF);
    try testing.expectEqual(@as(u32, 0xFFFFFF), pixY[2 * 3 + 1]);
    try testing.expectEqual(@as(u32, 0x000000), pixY[2 * 3 + 0]);
}

// ── 01M970B8K: baseline, blending, clips, sizes, bad glyphs ─────────────────────────────────────────

/// A hand-built atlas of one solid block glyph per codepoint, for placement tests.
fn blockAtlas(comptime entries: []const GlyphEntry, comptime ascent: u16, comptime descent: u16) GlyphAtlas {
    const sheet: [64]u8 = @splat(255);
    return GlyphAtlas.init(entries, &.{}, .{
        .sheet = &sheet,
        .sheet_w = 8,
        .sheet_h = 8,
        .fallback = entries[0],
        .ascent = ascent,
        .descent = descent,
        .space_advance = 3,
    });
}

test "drawGlyph: a glyph below the baseline is drawn below it, not at the line top (descenders)" {
    // ascent 4, descent 2: the baseline is row 4. 'g' is 2 rows tall with bearing_y 0 (its ink starts AT the
    // baseline and hangs below it); 'A' is 4 tall with bearing_y 4 (sits on the baseline).
    const ents = [_]GlyphEntry{
        .{ .codepoint = 'A', .u_start = 0, .v_start = 0, .width = 2, .height = 4, .bearing_x = 0, .bearing_y = 4, .advance = 3 },
        .{ .codepoint = 'g', .u_start = 0, .v_start = 0, .width = 2, .height = 2, .bearing_x = 0, .bearing_y = 0, .advance = 3 },
    };
    const atlas = comptime blockAtlas(&ents, 4, 2);
    try testing.expectEqual(@as(u16, 6), atlas.line_height);
    var px: [3 * 6]u32 = @splat(0);
    drawTextPixelAtlas(&px, 3, &atlas, 0, 0, 3, 6, "g", 0xFFFFFF, null);
    for (0..6) |row| {
        const want: u32 = if (row == 4 or row == 5) 0xFFFFFF else 0;
        try testing.expectEqual(want, px[row * 3 + 0]);
    }
    // The capital occupies the rows ABOVE the baseline only.
    @memset(&px, 0);
    drawTextPixelAtlas(&px, 3, &atlas, 0, 0, 3, 6, "A", 0xFFFFFF, null);
    for (0..6) |row| {
        const want: u32 = if (row < 4) 0xFFFFFF else 0;
        try testing.expectEqual(want, px[row * 3 + 0]);
    }
}

test "drawTextPixelAtlas: ink never lands left of the run, and a transparent run leaves other pixels alone" {
    // 'N' reaches 2 px LEFT of its pen (bearing_x = -2). Drawn at x = 3, columns 0..2 must stay as they were.
    const ents = [_]GlyphEntry{
        .{ .codepoint = 'N', .u_start = 0, .v_start = 0, .width = 4, .height = 2, .bearing_x = -2, .bearing_y = 2, .advance = 3 },
    };
    const atlas = comptime blockAtlas(&ents, 2, 0);
    var px: [10 * 2]u32 = @splat(0xABCDEF);
    drawTextPixelAtlas(&px, 10, &atlas, 3, 0, 10, 2, "N", 0x112233, null);
    for (0..2) |row| {
        for (0..3) |col| try testing.expectEqual(@as(u32, 0xABCDEF), px[row * 10 + col]); // left of the run
        for (3..5) |col| try testing.expectEqual(@as(u32, 0x112233), px[row * 10 + col]); // the clipped ink
        try testing.expectEqual(@as(u32, 0xABCDEF), px[row * 10 + 9]); // nothing past it
    }
}

test "drawTextPixelAtlas: bg clears the run's advance extent once; a glyph never erases the one before it" {
    // 'W' is 4 wide with advance 4; 'T' pulls back 2 px (a baked kern pair) and has an empty left half in the
    // sheet. A per-glyph bg fill would paint T's cell over the right half of W.
    var sheet: [8 * 2]u8 = @splat(0);
    for (0..4) |x| for (0..2) |y| {
        sheet[y * 8 + x] = 255; // 'W': a solid 4x2 block at u=0..3
    };
    for (6..8) |x| for (0..2) |y| {
        sheet[y * 8 + x] = 255; // 'T': ink only in its right half, u=6..7
    };
    const ents = [_]GlyphEntry{
        .{ .codepoint = 'T', .u_start = 4, .v_start = 0, .width = 4, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 4 },
        .{ .codepoint = 'W', .u_start = 0, .v_start = 0, .width = 4, .height = 2, .bearing_x = 0, .bearing_y = 2, .advance = 4 },
    };
    const kern = [_]KernPair{.{ .left = 'W', .right = 'T', .adjust = -2 }};
    const atlas = GlyphAtlas.init(&ents, &kern, .{ .sheet = &sheet, .sheet_w = 8, .sheet_h = 2, .fallback = ents[0], .ascent = 2, .space_advance = 3 });
    var px: [8 * 2]u32 = @splat(0xDEAD00);
    drawTextPixelAtlas(&px, 8, &atlas, 0, 0, 8, 2, "WT", 0xFFFFFF, 0x000000);
    for (0..2) |row| {
        // W's block (cols 0..3) survives T's pen sitting at col 2.
        for (0..4) |col| try testing.expectEqual(@as(u32, 0xFFFFFF), px[row * 8 + col]);
        // T's ink is its right half: pen 2 + u offset (6-4=2..3) -> cols 4..5, white.
        try testing.expectEqual(@as(u32, 0xFFFFFF), px[row * 8 + 4]);
        try testing.expectEqual(@as(u32, 0xFFFFFF), px[row * 8 + 5]);
        // Past the run's extent (2 + 4 = 6) bg is NOT painted: the sentinel stays.
        try testing.expectEqual(@as(u32, 0xDEAD00), px[row * 8 + 6]);
        try testing.expectEqual(@as(u32, 0xDEAD00), px[row * 8 + 7]);
    }
}

fn synthFor(a: std.mem.Allocator, records: []const []const u8, with_cmap: bool) ![]u8 {
    _ = with_cmap;
    const cmap = try synth.cmap4(a, &.{
        .{ .start = 0x41, .end = 0x41, .delta = 1 - 0x41 },
        .{ .start = 0x42, .end = 0x42, .delta = 2 - 0x42 },
        .{ .start = 0x58, .end = 0x58, .delta = 3 - 0x58 },
    });
    return synth.fontFromGlyphs(a, records, .{ .cmap = cmap });
}

fn buildAndFree(alloc: std.mem.Allocator, font: ttf.TtfFont) !void {
    const cps = [_]u21{ 'A', 'B', 'X' };
    var owned = try fromTtf(alloc, font, 16.0, &cps);
    owned.deinit();
}

test "fromTtf: a glyph the rasterizer refuses is skipped (draws as .notdef), the atlas still builds; OOM propagates without leaks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sq = synth.Buf.init(a);
    try synth.squareGlyph(&sq);
    var bad = synth.Buf.init(a);
    for (0..5) |_| try bad.i16v(1); // a header that promises a contour and then ends: Truncated
    const bytes = try synthFor(a, &.{ "", sq.bytes(), bad.bytes(), sq.bytes() }, true);
    const font = try ttf.TtfFont.init(bytes);
    try testing.expectError(ttf.Error.Truncated, font.rasterizeGlyph(testing.allocator, 2, 16));

    var owned = try fromTtf(testing.allocator, font, 16.0, &[_]u21{ 'A', 'B', 'X' });
    defer owned.deinit();
    const atlas = &owned.atlas;
    try testing.expectEqual(@as(usize, 2), atlas.entries.len); // A and X; B has none
    try testing.expectEqual(@as(u21, 'A'), atlas.lookup('A').codepoint);
    try testing.expectEqual(@as(u21, 'X'), atlas.lookup('X').codepoint);
    try testing.expectEqual(@as(u21, 0xFFFD), atlas.lookup('B').codepoint); // the fallback, advance and all
    try testing.expectEqual(atlas.fallback.advance, atlas.lookup('B').advance);

    // A broken .notdef is an empty fallback, not a failed atlas.
    const bytes2 = try synthFor(a, &.{ bad.bytes(), sq.bytes(), sq.bytes(), sq.bytes() }, true);
    const font2 = try ttf.TtfFont.init(bytes2);
    var owned2 = try fromTtf(testing.allocator, font2, 16.0, &[_]u21{ 'A', 'B', 'X' });
    defer owned2.deinit();
    try testing.expectEqual(@as(usize, 3), owned2.atlas.entries.len);
    try testing.expectEqual(@as(u16, 0), owned2.atlas.fallback.width);

    // Every allocation failure surfaces as OutOfMemory and leaves nothing behind (a bitmap rasterized
    // while the staging list could not grow is freed).
    try testing.checkAllAllocationFailures(testing.allocator, buildAndFree, .{font});
}

test "fromTtf: a font with no space has no space entry and no tofu; the advance stays px/4" {
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc, false);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);
    var owned = try fromTtf(alloc, font, 16.0, &[_]u21{ ' ', 'A' });
    defer owned.deinit();
    const atlas = &owned.atlas;
    try testing.expectEqual(@as(usize, 1), atlas.entries.len); // 'A' only: no entry rasterized from .notdef
    const sp = atlas.lookup(' ');
    try testing.expectEqual(@as(u16, 0), sp.width); // no ink
    try testing.expectEqual(@as(u16, 4), sp.advance); // round(16 / 4)
    try testing.expectEqual(@as(u16, 4), atlas.space_advance);
    // Drawn, a space paints only its background.
    var px: [8 * 20]u32 = @splat(0x222222);
    drawTextPixelAtlas(&px, 8, atlas, 0, 0, 8, 20, " ", 0xFFFFFF, 0x000000);
    for (px[0..4]) |p| try testing.expectEqual(@as(u32, 0x000000), p);
    for (px) |p| try testing.expect(p != 0xFFFFFF);
}

test "fromTtf: duplicate codepoints collapse to one entry (the table stays strictly ascending)" {
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc, false);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);
    var owned = try fromTtf(alloc, font, 16.0, &[_]u21{ 'B', 'A', 'B', 'A' });
    defer owned.deinit();
    try testing.expectEqual(@as(usize, 2), owned.atlas.entries.len);
    try testing.expectEqual(@as(u21, 'A'), owned.atlas.entries[0].codepoint);
    try testing.expectEqual(@as(u21, 'B'), owned.atlas.entries[1].codepoint);
}

test "fromTtf: the font's hhea vertical metrics become ascent, descent and line_height" {
    const alloc = testing.allocator;
    const bytes = try synthAtlasTtf(alloc, false);
    defer alloc.free(bytes);
    const font = try ttf.TtfFont.init(bytes);
    var owned = try fromTtf(alloc, font, 16.0, &[_]u21{'A'});
    defer owned.deinit();
    const atlas = &owned.atlas;
    // The synth hhea: ascender 800, descender -200, lineGap 0, unitsPerEm 1000.
    try testing.expectEqual(@as(u16, 13), atlas.ascent); // 12.8
    try testing.expectEqual(@as(u16, 3), atlas.descent); // 3.2
    try testing.expectEqual(@as(u16, 0), atlas.line_gap);
    try testing.expectEqual(@as(u16, 16), atlas.line_height);
    // The glyph is an 800-unit square sitting ON the baseline: its ink bottom (height - bearing_y) is the
    // baseline, give or take the one anti-aliasing row.
    const ea = atlas.lookup('A');
    const below: i32 = @as(i32, ea.height) - ea.bearing_y;
    try testing.expect(below >= 0 and below <= 1);
}
