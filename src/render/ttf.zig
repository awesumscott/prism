//! TrueType (.ttf) runtime rasterizer — the *real-font* sibling of the built-in bitmap font in
//! `framebuffer.zig`. Where `BitmapFont` is a fixed-cell 1-bit ROM font, this parses a TrueType file at
//! runtime and rasterizes any glyph at an arbitrary pixel size into a **grayscale coverage** bitmap
//! (0..255 alpha per pixel) plus its metrics (advance, bearings). That coverage seam is what the
//! proportional / glyph-atlas text path (`glyph_atlas.fromTtf`) consumes.
//!
//! Pure Zig, no external deps (cross-builds to windows-gnu): the only allocation is the caller-owned
//! coverage buffer + small per-glyph temporaries. Endianness: TrueType is big-endian; all reads go through `be*`.
//!
//! TABLES PARSED: `head` (unitsPerEm, indexToLocFormat), `hhea` (numberOfHMetrics, ascender / descender / lineGap), `hmtx` (advanceWidth
//! / lsb), `maxp` (numGlyphs), `loca` (glyph offsets, short/long), `glyf` (glyph outlines, simple +
//! composite), `cmap` (char→glyph index; subtable formats 0, 4, 6, 12), `kern` (format-0 pair adjustment,
//! optional). Enough to lay out + rasterize Latin text with composites + kerning.
//!
//! UNTRUSTED INPUT: the bytes are treated as hostile. `init` validates every table-directory entry against
//! the file (`offset + length`, summed in u64 so a 32-bit usize cannot wrap) and keeps each table as its own
//! slice, so every later read is relative to, and bounded by, its table. Any malformed or truncated
//! structure is an `Error`, never a panic or an out-of-bounds read. The limits:
//!   - `min_units_per_em` (16, the spec minimum): a smaller unitsPerEm is `Malformed`.
//!   - `loca` ranges must satisfy `start <= end <= glyf.len` (`Malformed` / `Truncated`).
//!   - a simple glyph's `endPtsOfContours` must be strictly increasing (`Malformed`); every coordinate and
//!     flag read is bounds-checked (`Truncated`).
//!   - `max_composite_components` (4096): the total components visited while assembling one glyph, so a
//!     composite that lists itself K times cannot cost K^depth work (`Malformed` when exhausted).
//!   - `max_glyph_points`: the total flattened outline points of one glyph (`Malformed`).
//!   - `max_raster_dim` (4096): a glyph whose bitmap would exceed this per side is `TooLarge`.
//!   - every float→int goes through `satI32` (NaN → 0, clamped), so non-finite sizes and coordinates cannot
//!     trap. Fill buffers are sized from the bitmap width and the edge count.
//!
//! SCOPE / LIMITATIONS (documented TODOs):
//!   - COMPOSITE/compound glyphs ARE assembled: glyf component flags (ARG_1_AND_2_ARE_WORDS,
//!     ARGS_ARE_XY_VALUES, WE_HAVE_A_SCALE / X_AND_Y_SCALE / WE_HAVE_A_TWO_BY_TWO, MORE_COMPONENTS) are
//!     decoded; each component's outline is recursively assembled with its 2×2 transform + x/y offset.
//!     Recursion is depth-bounded (`MAX_COMPOSITE_DEPTH`) against cyclic/pathological fonts. Point-matched
//!     attach (ARGS_ARE_XY_VALUES==0) is treated as no-offset (the rare anchor-point form; see GUESS notes).
//!   - KERNING: the legacy `kern` table format 0 (horizontal pair adjustment) is parsed; `kern(l,r)` returns
//!     the font-unit adjustment for an ordered glyph pair (0 if none / no kern table). The subtable's
//!     `length` is ignored (it is a u16 and wraps past 10 920 pairs); the search is bounded by `nPairs` and
//!     the table. GPOS is NOT parsed.
//!   - No HINTING (TrueType bytecode is ignored). The rasterizer is unhinted: outlines are scaled + AA-filled
//!     directly. This is the modern AA-rendering choice (FreeType's `FT_LOAD_NO_HINTING` path) and is correct,
//!     just not grid-snapped at tiny ppem. A full bytecode interpreter is deliberately out of scope.
//!   - `cmap` pick: only subtable formats 0/4/6/12 qualify (`UnsupportedCmap` when none does). Platform
//!     preference is Unicode full (3,10) > BMP (3,1) > platform 0 (format 12 over the others) > symbol
//!     (3,0) > anything else. A symbol (3,0) font's PUA offset is not applied.
//!   - Font collections (`ttcf`) are rejected as `BadMagic`; only a bare sfnt (`0x00010000` / `true`) parses.

const std = @import("std");

pub const Error = error{
    BadMagic,
    TableMissing,
    Truncated,
    /// Structurally invalid data (bad unitsPerEm, non-monotonic contour end points, exhausted work budget).
    Malformed,
    UnsupportedCmap,
    /// A glyph index past numGlyphs.
    OutOfRange,
    /// A bitmap larger than `max_raster_dim` per side (a size problem, not a damaged glyph).
    TooLarge,
};

/// The smallest unitsPerEm the spec allows; anything below it is `Malformed`.
pub const min_units_per_em: u16 = 16;
/// Total composite components visited while assembling one glyph (the work budget).
pub const max_composite_components: u32 = 4096;
/// Total flattened outline points one glyph may produce (bounds the arena and the fill's edge count).
pub const max_glyph_points: u32 = 1 << 17;
/// Largest rasterized bitmap side, in pixels.
pub const max_raster_dim: u32 = 4096;

/// Float → i32 for pixel math: NaN → 0, out-of-range values clamp (never traps).
pub fn satI32(v: f32) i32 {
    return std.math.lossyCast(i32, v);
}

// ── big-endian readers (bounds-checked; the length test cannot wrap on a 32-bit usize) ──────────────
fn beU8(b: []const u8, off: usize) Error!u8 {
    if (off >= b.len) return Error.Truncated;
    return b[off];
}
fn beU16(b: []const u8, off: usize) Error!u16 {
    if (off > b.len or b.len - off < 2) return Error.Truncated;
    return (@as(u16, b[off]) << 8) | b[off + 1];
}
fn beI16(b: []const u8, off: usize) Error!i16 {
    return @bitCast(try beU16(b, off));
}
fn beU32(b: []const u8, off: usize) Error!u32 {
    if (off > b.len or b.len - off < 4) return Error.Truncated;
    return (@as(u32, b[off]) << 24) | (@as(u32, b[off + 1]) << 16) |
        (@as(u32, b[off + 2]) << 8) | b[off + 3];
}

/// A parsed glyph's horizontal metrics (in font units; scale by `font.scaleFor(px)`).
pub const HMetrics = struct {
    advance: u16, // advanceWidth in font units
    lsb: i16, // left side bearing in font units
};

/// A rasterized glyph: a `w×h` grayscale coverage bitmap (`cov[y*w + x]`, 0 = empty, 255 = solid) plus
/// the pixel placement (`left`/`top` = offset of the bitmap's top-left from the pen origin/baseline) and
/// the scaled horizontal advance. The caller owns `cov` (allocated with the allocator it passed in).
pub const GlyphBitmap = struct {
    cov: []u8,
    w: u32,
    h: u32,
    left: i32, // x of the bitmap's left edge relative to the pen origin (pixels)
    top: i32, // y of the bitmap's top edge relative to the baseline, +down (pixels; usually negative-up)
    advance: f32, // scaled horizontal advance (pixels)

    pub fn deinit(self: *GlyphBitmap, alloc: std.mem.Allocator) void {
        alloc.free(self.cov);
        self.* = undefined;
    }
};

/// A point on a glyph contour after flattening (pixel space, y-down).
const PointF = struct { x: f32, y: f32 };

/// Recursion bound for composite-glyph assembly (cyclic/pathological fonts can't loop us forever).
/// 8 is far past any real font's nesting (accents-on-composites rarely exceed 2–3).
const MAX_COMPOSITE_DEPTH: u8 = 8;

/// The work left while assembling one glyph (shared by every component it visits).
const Walk = struct {
    components: u32 = max_composite_components,
    points: u32 = max_glyph_points,
};

pub const TtfFont = struct {
    units_per_em: u16,
    index_to_loc_long: bool, // head.indexToLocFormat: false=short(u16 offsets/2), true=long(u32)
    num_glyphs: u16,
    num_h_metrics: u16,
    /// `hhea` vertical metrics in font units: `ascender` above the baseline (positive), `descender` below
    /// it (negative or zero), `line_gap` extra leading between lines (>= 0). A font that writes a
    /// positive descender or a negative gap is read as the magnitude the layout needs (see `descentPx`).
    ascender: i16,
    descender: i16,
    line_gap: i16,
    // Each table is its own slice of the font bytes (which must outlive the font); reads are relative to it.
    loca_table: []const u8,
    glyf_table: []const u8,
    hmtx_table: []const u8,
    cmap_sub: []const u8, // the CHOSEN cmap subtable, from its format field to the end of the cmap table
    cmap_format: u16,
    kern_table: ?[]const u8, // null = no `kern` table; see `kern()`

    /// Parse the TrueType directory + the tables we need. `bytes` must outlive the font (slices borrow).
    pub fn init(bytes: []const u8) Error!TtfFont {
        const ver = try beU32(bytes, 0);
        // 0x00010000 = TrueType outlines; 'true' (Apple) also seen. 'OTTO' = CFF outlines and 'ttcf'
        // collections are unsupported.
        if (ver != 0x00010000 and ver != 0x74727565) return Error.BadMagic;
        const num_tables = try beU16(bytes, 4);

        const wanted = [_][]const u8{ "head", "hhea", "maxp", "loca", "glyf", "hmtx", "cmap", "kern" };
        var found: [wanted.len]?[]const u8 = @splat(null);

        var i: usize = 0;
        while (i < num_tables) : (i += 1) {
            const rec = 12 + i * 16;
            if (rec > bytes.len or bytes.len - rec < 16) return Error.Truncated;
            const tag = bytes[rec .. rec + 4];
            const toff: u64 = try beU32(bytes, rec + 8);
            const tlen: u64 = try beU32(bytes, rec + 12);
            if (toff + tlen > bytes.len) return Error.Truncated;
            const body = bytes[@intCast(toff)..@intCast(toff + tlen)];
            for (wanted, 0..) |w, k| {
                if (found[k] == null and std.mem.eql(u8, tag, w)) found[k] = body;
            }
        }
        const head = found[0] orelse return Error.TableMissing;
        const hhea = found[1] orelse return Error.TableMissing;
        const maxp = found[2] orelse return Error.TableMissing;
        const loca = found[3] orelse return Error.TableMissing;
        const glyf = found[4] orelse return Error.TableMissing;
        const hmtx = found[5] orelse return Error.TableMissing;
        const cmap_tbl = found[6] orelse return Error.TableMissing;

        const units_per_em = try beU16(head, 18);
        if (units_per_em < min_units_per_em) return Error.Malformed;
        const idx_loc = try beI16(head, 50);
        const num_glyphs = try beU16(maxp, 4);
        const num_h_metrics = try beU16(hhea, 34);
        const ascender = try beI16(hhea, 4);
        const descender = try beI16(hhea, 6);
        const line_gap = try beI16(hhea, 8);

        const cmap = try pickCmap(cmap_tbl);

        return .{
            .units_per_em = units_per_em,
            .index_to_loc_long = idx_loc != 0,
            .num_glyphs = num_glyphs,
            .num_h_metrics = num_h_metrics,
            .ascender = ascender,
            .descender = descender,
            .line_gap = line_gap,
            .loca_table = loca,
            .glyf_table = glyf,
            .hmtx_table = hmtx,
            .cmap_sub = cmap.sub,
            .cmap_format = cmap.format,
            .kern_table = found[7],
        };
    }

    /// Pixels-per-font-unit for a target em pixel size (cap height / em box → `px`).
    pub fn scaleFor(self: TtfFont, px_size: f32) f32 {
        return px_size / @as(f32, @floatFromInt(self.units_per_em));
    }

    /// Whole pixels from the baseline UP to the line box top (`hhea.ascender` at `px_size`, rounded, floored
    /// at 0).
    pub fn ascentPx(self: TtfFont, px_size: f32) u16 {
        const v = @as(f32, @floatFromInt(self.ascender)) * self.scaleFor(px_size);
        return std.math.lossyCast(u16, @round(v));
    }

    /// Whole pixels from the baseline DOWN to the line box bottom: the magnitude of `hhea.descender` at
    /// `px_size` (a font that stores it positive reads the same), rounded.
    pub fn descentPx(self: TtfFont, px_size: f32) u16 {
        const v = @abs(@as(f32, @floatFromInt(self.descender))) * self.scaleFor(px_size);
        return std.math.lossyCast(u16, @round(v));
    }

    /// Whole pixels of extra leading between lines (`hhea.lineGap` at `px_size`, rounded, floored at 0).
    pub fn lineGapPx(self: TtfFont, px_size: f32) u16 {
        const v = @as(f32, @floatFromInt(self.line_gap)) * self.scaleFor(px_size);
        return std.math.lossyCast(u16, @round(v));
    }

    /// Map a Unicode code point to a glyph index (0 = `.notdef` / missing).
    pub fn glyphIndex(self: TtfFont, cp: u21) u16 {
        return cmapLookup(self.cmap_sub, self.cmap_format, self.num_glyphs, cp) catch 0;
    }

    /// Horizontal metrics (font units) for a glyph index. Glyphs ≥ numberOfHMetrics share the last
    /// advance (the monospaced-tail convention); the lsb still comes from the per-glyph tail array.
    pub fn hMetrics(self: TtfFont, gid: u16) HMetrics {
        const n = self.num_h_metrics;
        if (n == 0) return .{ .advance = 0, .lsb = 0 };
        if (gid < n) {
            const o = @as(usize, gid) * 4;
            return .{
                .advance = beU16(self.hmtx_table, o) catch 0,
                .lsb = beI16(self.hmtx_table, o + 2) catch 0,
            };
        }
        const last_adv = beU16(self.hmtx_table, (@as(usize, n) - 1) * 4) catch 0;
        const lsb_o = @as(usize, n) * 4 + (@as(usize, gid) - n) * 2;
        return .{ .advance = last_adv, .lsb = beI16(self.hmtx_table, lsb_o) catch 0 };
    }

    /// Canonical horizontal advance, in **whole pixels**, for glyph `gid` at `px_size`. This is the
    /// SINGLE SOURCE OF TRUTH for advance width: the glyph-atlas baker (`glyph_atlas.fromTtf`), the
    /// `FontMetrics` measure seam, and any future layout pass MUST derive pen advance from here, so the
    /// *measure* path (atlas `measureText` / `textWidth`) and the *raster* path (`rasterizeGlyph.advance`,
    /// which drives where ink lands) cannot silently diverge. This is the TTF-convergence invariant —
    /// locked by a host-unit test (`glyph_atlas.zig`: "TTF convergence …"). Equals
    /// `clamp(round(hMetrics(gid).advance * scaleFor(px_size)), 0, 65535)` — the same float expression
    /// `rasterizeGlyph` uses for its `.advance`, rounded to the integer pen step (NaN → 0).
    pub fn advanceGidPx(self: TtfFont, gid: u16, px_size: f32) u16 {
        const adv = @as(f32, @floatFromInt(self.hMetrics(gid).advance)) * self.scaleFor(px_size);
        return std.math.lossyCast(u16, @round(adv));
    }

    /// `advanceGidPx` keyed by Unicode codepoint: maps `cp` through the cmap (unmapped → `.notdef`
    /// gid 0) and returns the canonical whole-pixel advance. The codepoint-facing entry point for
    /// measuring text width without a baked atlas.
    pub fn advancePx(self: TtfFont, cp: u21, px_size: f32) u16 {
        return self.advanceGidPx(self.glyphIndex(cp), px_size);
    }

    /// Kerning adjustment (font units) to apply to the advance between an ordered glyph pair
    /// `left_gid` → `right_gid`. Reads the legacy `kern` table, format-0 horizontal subtables only
    /// (the pragmatic, by-far-most-common form). Returns 0 if there is no `kern` table, no matching
    /// pair, or only unsupported subtable formats. Multiple format-0 subtables are summed (the spec's
    /// OVERRIDE/min/max combine flags are NOT honored — a documented simplification; real fonts almost
    /// always ship a single horizontal format-0 subtable). Scale by `scaleFor(px)` like any font-unit
    /// metric.
    pub fn kern(self: TtfFont, left_gid: u16, right_gid: u16) i16 {
        const k = self.kern_table orelse return 0;
        return kernLookup(k, left_gid, right_gid) catch 0;
    }

    /// The `(start,end)` byte range of a glyph's record in `glyf`, via `loca`. An empty glyph (no
    /// outline, e.g. space) has start == end. `OutOfRange` for a gid past numGlyphs; a range that runs
    /// backwards is `Malformed`, one that leaves `glyf` is `Truncated`.
    fn glyfRange(self: TtfFont, gid: u16) Error!struct { start: usize, end: usize } {
        if (gid >= self.num_glyphs) return Error.OutOfRange;
        var a: u64 = undefined;
        var b: u64 = undefined;
        if (self.index_to_loc_long) {
            a = try beU32(self.loca_table, @as(usize, gid) * 4);
            b = try beU32(self.loca_table, (@as(usize, gid) + 1) * 4);
        } else {
            a = @as(u64, try beU16(self.loca_table, @as(usize, gid) * 2)) * 2;
            b = @as(u64, try beU16(self.loca_table, (@as(usize, gid) + 1) * 2)) * 2;
        }
        if (a > b) return Error.Malformed;
        if (b > self.glyf_table.len) return Error.Truncated;
        return .{ .start = @intCast(a), .end = @intCast(b) };
    }

    /// Rasterize glyph `gid` at `px_size` into a freshly-allocated grayscale coverage bitmap. An empty
    /// glyph (space / no outline) yields a 0×0 bitmap with the correct advance. SIMPLE and COMPOSITE
    /// glyphs are both rendered (composites recursively assembled). A malformed glyph is an `Error`; a
    /// bitmap wider or taller than `max_raster_dim` is `TooLarge`. The caller owns the result and must
    /// `deinit` it.
    pub fn rasterizeGlyph(self: TtfFont, alloc: std.mem.Allocator, gid: u16, px_size: f32) (Error || std.mem.Allocator.Error)!GlyphBitmap {
        const scale = self.scaleFor(px_size);
        const advance = @as(f32, @floatFromInt(self.hMetrics(gid).advance)) * scale;

        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const a = arena.allocator();

        // Collect every contour as flattened polylines in FONT-UNIT, y-UP space (identity transform for
        // the top-level glyph; composites recurse with their per-component 2×2 + offset transform).
        var contours: std.ArrayList(Contour) = .empty;
        var walk: Walk = .{};
        try self.collectContours(a, &contours, &walk, gid, Affine.identity, 0);
        if (contours.items.len == 0) return emptyGlyph(advance); // empty / all-empty composite

        // Bounding box from the assembled font-unit points (NOT the glyf header bbox — a composite's
        // header bbox can be stale/zero, and we already have the true geometry).
        var fx0: f32 = std.math.floatMax(f32);
        var fy0: f32 = std.math.floatMax(f32);
        var fx1: f32 = -std.math.floatMax(f32);
        var fy1: f32 = -std.math.floatMax(f32);
        for (contours.items) |c| {
            for (c) |pt| {
                fx0 = @min(fx0, pt.x);
                fy0 = @min(fy0, pt.y);
                fx1 = @max(fx1, pt.x);
                fy1 = @max(fy1, pt.y);
            }
        }
        if (fx1 < fx0 or fy1 < fy0) return emptyGlyph(advance);
        if (!(std.math.isFinite(fx0) and std.math.isFinite(fy0) and std.math.isFinite(fx1) and std.math.isFinite(fy1)))
            return Error.Malformed;

        // Pixel bbox. y is flipped (font y-up → bitmap y-down). Pad by 1px each side for AA edges.
        const px0 = std.math.floor(fx0 * scale) - 1;
        const py0 = std.math.floor(-fy1 * scale) - 1; // top (from font yMax)
        const px1 = std.math.ceil(fx1 * scale) + 1;
        const py1 = std.math.ceil(-fy0 * scale) + 1; // bottom (from font yMin)
        const w_f = px1 - px0;
        const h_f = py1 - py0;
        if (!(w_f > 0 and h_f > 0)) return emptyGlyph(advance); // also NaN (a NaN/inf size)
        if (w_f > max_raster_dim or h_f > max_raster_dim) return Error.TooLarge;
        const w: u32 = @intCast(satI32(w_f));
        const h: u32 = @intCast(satI32(h_f));

        // Transform the font-unit y-up contours into bitmap pixel space (scale, y-flip, offset) in place.
        for (contours.items) |c| {
            for (c) |*pt| {
                pt.x = pt.x * scale - px0;
                pt.y = -pt.y * scale - py0;
            }
        }

        const cov = try alloc.alloc(u8, @as(usize, w) * h);
        errdefer alloc.free(cov);
        @memset(cov, 0);
        try fillPolys(a, contours.items, cov, w, h);

        return .{
            .cov = cov,
            .w = w,
            .h = h,
            .left = satI32(px0),
            .top = satI32(py0),
            .advance = advance,
        };
    }

    /// Recursively gather a glyph's contours as flattened polylines in FONT-UNIT, y-UP space, applying the
    /// accumulated affine `xf` (component scale/offset for composites; identity for the top level). Empty
    /// and out-of-range glyphs contribute nothing. Depth-bounded by `MAX_COMPOSITE_DEPTH`; `walk` is the
    /// shared work budget.
    fn collectContours(self: TtfFont, a: std.mem.Allocator, out: *std.ArrayList(Contour), walk: *Walk, gid: u16, xf: Affine, depth: u8) (Error || std.mem.Allocator.Error)!void {
        if (depth >= MAX_COMPOSITE_DEPTH) return;
        const rng = self.glyfRange(gid) catch |e| switch (e) {
            Error.OutOfRange => return, // OOR / bad component → skip
            else => return e,
        };
        if (rng.end <= rng.start) return; // empty (space / no outline)
        const g = self.glyf_table[rng.start..rng.end];
        const num_contours = try beI16(g, 0);
        if (num_contours >= 0) {
            const polys = try decodeSimpleGlyph(a, g, @intCast(num_contours), walk);
            for (polys) |c| {
                // Apply the affine to every flattened point (font-unit y-up in, font-unit y-up out).
                for (c) |*pt| pt.* = xf.apply(pt.*);
                try out.append(a, c);
            }
            return;
        }
        // COMPOSITE: walk components, composing each child transform with `xf`, and recurse.
        try self.assembleComposite(a, out, walk, g, xf, depth);
    }

    /// Parse a composite glyph's component records and recurse into each child with the composed transform.
    fn assembleComposite(self: TtfFont, a: std.mem.Allocator, out: *std.ArrayList(Contour), walk: *Walk, g: []const u8, xf: Affine, depth: u8) (Error || std.mem.Allocator.Error)!void {
        var p: usize = 10; // after numContours + bbox
        while (true) {
            if (walk.components == 0) return Error.Malformed;
            walk.components -= 1;
            const flags = try beU16(g, p);
            const comp_gid = try beU16(g, p + 2);
            p += 4;
            // arg1/arg2: words (i16) when ARG_1_AND_2_ARE_WORDS, else bytes (i8).
            var arg1: f32 = 0;
            var arg2: f32 = 0;
            if (flags & 0x0001 != 0) { // ARG_1_AND_2_ARE_WORDS
                arg1 = @floatFromInt(try beI16(g, p));
                arg2 = @floatFromInt(try beI16(g, p + 2));
                p += 4;
            } else {
                arg1 = @floatFromInt(@as(i8, @bitCast(try beU8(g, p))));
                arg2 = @floatFromInt(@as(i8, @bitCast(try beU8(g, p + 1))));
                p += 2;
            }
            // The 2×2 component matrix. F2Dot14 fixed-point (i16 / 16384).
            var ma: f32 = 1;
            var mb: f32 = 0;
            var mc: f32 = 0;
            var md: f32 = 1;
            if (flags & 0x0008 != 0) { // WE_HAVE_A_SCALE
                ma = f2dot14(try beI16(g, p));
                md = ma;
                p += 2;
            } else if (flags & 0x0040 != 0) { // WE_HAVE_AN_X_AND_Y_SCALE
                ma = f2dot14(try beI16(g, p));
                md = f2dot14(try beI16(g, p + 2));
                p += 4;
            } else if (flags & 0x0080 != 0) { // WE_HAVE_A_TWO_BY_TWO
                ma = f2dot14(try beI16(g, p));
                mb = f2dot14(try beI16(g, p + 2));
                mc = f2dot14(try beI16(g, p + 4));
                md = f2dot14(try beI16(g, p + 6));
                p += 8;
            }
            // Offset: ARGS_ARE_XY_VALUES → (arg1,arg2) are a font-unit dx/dy. Otherwise they're point-match
            // anchor indices (parent-point == child-point); we treat that rare form as no offset (GUESS).
            const dx: f32 = if (flags & 0x0002 != 0) arg1 else 0;
            const dy: f32 = if (flags & 0x0002 != 0) arg2 else 0;
            // Child transform, then composed with the inherited `xf` (parent applies last).
            const child = Affine{ .a = ma, .b = mb, .c = mc, .d = md, .e = dx, .f = dy };
            try self.collectContours(a, out, walk, comp_gid, xf.compose(child), depth + 1);
            if (flags & 0x0020 == 0) break; // !MORE_COMPONENTS
        }
    }
};

/// A 2×3 affine transform over font-unit points: `[a b; c d]·p + (e,f)`. Composite components carry a 2×2
/// scale/rotate (F2Dot14) + an integer x/y offset; nesting composes these.
const Affine = struct {
    a: f32,
    b: f32,
    c: f32,
    d: f32,
    e: f32,
    f: f32,
    const identity = Affine{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 };
    fn apply(self: Affine, p: PointF) PointF {
        return .{
            .x = self.a * p.x + self.c * p.y + self.e,
            .y = self.b * p.x + self.d * p.y + self.f,
        };
    }
    /// `self ∘ inner` — apply `inner` first, then `self` (so the parent's transform wraps the child's).
    fn compose(self: Affine, inner: Affine) Affine {
        return .{
            .a = self.a * inner.a + self.c * inner.b,
            .b = self.b * inner.a + self.d * inner.b,
            .c = self.a * inner.c + self.c * inner.d,
            .d = self.b * inner.c + self.d * inner.d,
            .e = self.a * inner.e + self.c * inner.f + self.e,
            .f = self.b * inner.e + self.d * inner.f + self.f,
        };
    }
};

/// F2Dot14 fixed-point (signed 2.14) → f32.
fn f2dot14(v: i16) f32 {
    return @as(f32, @floatFromInt(v)) / 16384.0;
}

fn emptyGlyph(advance: f32) GlyphBitmap {
    return .{ .cov = &[_]u8{}, .w = 0, .h = 0, .left = 0, .top = 0, .advance = advance };
}

// ── cmap ────────────────────────────────────────────────────────────────────────────────────────────
/// Only formats 0/4/6/12 are decoded; a subtable of any other format never qualifies.
fn cmapFormatSupported(format: u16) bool {
    return format == 0 or format == 4 or format == 6 or format == 12;
}

fn pickCmap(cm: []const u8) Error!struct { sub: []const u8, format: u16 } {
    const n = try beU16(cm, 2);
    var best_off: usize = 0;
    var best_format: u16 = 0;
    var best_score: i32 = -1;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const rec = 4 + i * 8;
        const plat = try beU16(cm, rec);
        const enc = try beU16(cm, rec + 2);
        const sub_off: usize = std.math.cast(usize, try beU32(cm, rec + 4)) orelse continue;
        if (sub_off >= cm.len) continue;
        const fmt = try beU16(cm, sub_off);
        if (!cmapFormatSupported(fmt)) continue;
        // Prefer Unicode full (3,10) > Unicode BMP (3,1) > Unicode platform 0 (format 12 first) > symbol > rest.
        const score: i32 = if (plat == 3 and enc == 10) 10 else if (plat == 3 and enc == 1) 8 else if (plat == 0) (if (fmt == 12) 7 else 6) else if (plat == 3 and enc == 0) 2 else 0;
        if (score > best_score) {
            best_score = score;
            best_off = sub_off;
            best_format = fmt;
        }
    }
    if (best_score < 0) return Error.UnsupportedCmap;
    return .{ .sub = cm[best_off..], .format = best_format };
}

fn cmapLookup(sub: []const u8, format: u16, num_glyphs: u16, cp: u21) Error!u16 {
    return switch (format) {
        0 => cmapFmt0(sub, cp),
        4 => cmapFmt4(sub, cp),
        6 => cmapFmt6(sub, cp),
        12 => cmapFmt12(sub, num_glyphs, cp),
        else => Error.UnsupportedCmap,
    };
}

fn cmapFmt0(b: []const u8, cp: u21) Error!u16 {
    if (cp > 255) return 0;
    // header is 6 bytes, then 256 glyphIdArray bytes.
    return try beU8(b, 6 + @as(usize, cp));
}

fn cmapFmt6(b: []const u8, cp: u21) Error!u16 {
    const first = try beU16(b, 6);
    const count = try beU16(b, 8);
    if (cp < first or cp >= @as(u32, first) + count) return 0;
    return beU16(b, 10 + (@as(usize, cp) - first) * 2);
}

fn cmapFmt4(b: []const u8, cp: u21) Error!u16 {
    if (cp > 0xFFFF) return 0;
    const seg_x2 = try beU16(b, 6);
    const segs = seg_x2 / 2;
    const end_off: usize = 14;
    const start_off = end_off + seg_x2 + 2; // +2 reservedPad
    const delta_off = start_off + seg_x2;
    const range_off = delta_off + seg_x2;
    var i: usize = 0;
    while (i < segs) : (i += 1) {
        const end = try beU16(b, end_off + i * 2);
        if (cp <= end) {
            const start = try beU16(b, start_off + i * 2);
            if (cp < start) return 0;
            const delta = try beU16(b, delta_off + i * 2);
            const range = try beU16(b, range_off + i * 2);
            if (range == 0) {
                return @truncate(@as(u32, cp) + delta);
            }
            // glyphId via the rangeOffset indirection into glyphIdArray.
            const gi_addr = range_off + i * 2 + range + (@as(usize, cp) - start) * 2;
            const gid = try beU16(b, gi_addr);
            if (gid == 0) return 0;
            return @truncate(@as(u32, gid) + delta);
        }
    }
    return 0;
}

fn cmapFmt12(b: []const u8, num_glyphs: u16, cp: u21) Error!u16 {
    const n_groups = try beU32(b, 12);
    var i: usize = 0;
    while (i < n_groups) : (i += 1) {
        const g = 16 + i * 12;
        const start = try beU32(b, g);
        const end = try beU32(b, g + 4);
        const start_gid = try beU32(b, g + 8);
        if (cp >= start and cp <= end) {
            // u64: start_gid + (cp - start) can pass u32 on a hostile font. A glyph the font lacks is 0.
            const gid = @as(u64, start_gid) + (cp - start);
            if (gid >= num_glyphs) return 0;
            return @intCast(gid);
        }
    }
    return 0;
}

// ── kern (legacy `kern` table, format-0 horizontal pair adjustment) ──────────────────────────────────
// Table header: version(u16)=0, nTables(u16). Each subtable: version(u16), length(u16), coverage(u16).
// coverage high byte = format (0 here); coverage bit 0 (0x0001) = horizontal. Format-0 body: nPairs(u16) +
// searchRange/entrySelector/rangeShift (u16×3, ignored — we binary-search the sorted pairs), then
// nPairs × { left(u16), right(u16), value(i16) }, sorted ascending by (left<<16 | right). The subtable
// `length` is a u16 and wraps for more than 10 920 pairs, so a format-0 subtable is bounded by nPairs and
// the table itself, never by `length` (FreeType's rule).
fn kernLookup(k: []const u8, left: u16, right: u16) Error!i16 {
    const n_tables = try beU16(k, 2);
    var sum: i32 = 0;
    var p: usize = 4;
    var t: usize = 0;
    while (t < n_tables) : (t += 1) {
        if (p > k.len or k.len - p < 6) break;
        const st_len = try beU16(k, p + 2);
        const coverage = try beU16(k, p + 4);
        const format: u8 = @truncate(coverage >> 8); // high byte of coverage = subtable format
        const horizontal = (coverage & 0x0001) != 0;
        if (format == 0) {
            const n_pairs = beU16(k, p + 6) catch break;
            if (horizontal) sum += kernFmt0(k, p + 6, n_pairs, left, right);
            p += 14 + @as(usize, n_pairs) * 6; // next subtable: header + nPairs records, `length` ignored
        } else {
            // A zero/short length would loop us forever — guard with a min step.
            if (st_len < 6) break;
            p += st_len;
        }
    }
    // Clamp the (rare) multi-subtable sum into i16; a single subtable is already in range.
    return @intCast(std.math.clamp(sum, std.math.minInt(i16), std.math.maxInt(i16)));
}

// Binary-search a format-0 subtable's sorted pair array for (left,right). `body_off` points at nPairs.
// A record past the end of the table ends the search (0).
fn kernFmt0(k: []const u8, body_off: usize, n_pairs: u16, left: u16, right: u16) i16 {
    const pairs_off = body_off + 8; // skip nPairs + searchRange + entrySelector + rangeShift
    const key: u32 = (@as(u32, left) << 16) | right;
    var lo: usize = 0;
    var hi: usize = n_pairs;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const rec = pairs_off + mid * 6;
        const l = beU16(k, rec) catch return 0;
        const r = beU16(k, rec + 2) catch return 0;
        const kk: u32 = (@as(u32, l) << 16) | r;
        if (kk == key) return beI16(k, rec + 4) catch 0;
        if (kk < key) lo = mid + 1 else hi = mid;
    }
    return 0;
}

// ── simple-glyph decode → flattened polylines ────────────────────────────────────────────────────────
// On/off-curve points form quadratic béziers; we flatten each into line segments. Implied on-curve
// midpoints (TrueType's "two consecutive off-curve points imply an on-curve midpoint") are handled.
const Contour = []PointF;

// Points come out in FONT-UNIT, y-UP space (raw font coordinates as f32). The caller applies any composite
// transform, then the global scale + y-flip + offset. (Previously this baked scale/offset in; splitting it
// out is what lets composite components share one flatten path under their own 2×2 transforms.)
fn decodeSimpleGlyph(a: std.mem.Allocator, g: []const u8, num_contours: u16, walk: *Walk) (Error || std.mem.Allocator.Error)![]Contour {
    var p: usize = 10; // after the 10-byte glyph header (numContours, bbox)
    const end_pts = try a.alloc(u16, num_contours);
    var ci: usize = 0;
    while (ci < num_contours) : (ci += 1) {
        end_pts[ci] = try beU16(g, p);
        // The end points index one shared point array: each contour must end after the previous one.
        if (ci > 0 and end_pts[ci] <= end_pts[ci - 1]) return Error.Malformed;
        p += 2;
    }
    const num_points: usize = if (num_contours == 0) 0 else @as(usize, end_pts[num_contours - 1]) + 1;
    const instr_len = try beU16(g, p);
    p += 2 + @as(usize, instr_len); // skip hinting bytecode

    // Flags (run-length encoded via the REPEAT bit).
    const flags = try a.alloc(u8, num_points);
    var fi: usize = 0;
    while (fi < num_points) {
        const f = try beU8(g, p);
        p += 1;
        flags[fi] = f;
        fi += 1;
        if (f & 0x08 != 0) { // REPEAT
            var rep = try beU8(g, p);
            p += 1;
            while (rep > 0 and fi < num_points) : (rep -= 1) {
                flags[fi] = f;
                fi += 1;
            }
        }
    }

    // X coordinates (delta-encoded; flag bits 0x02 = short, 0x10 = same/positive-sign). Saturating adds:
    // 65 536 deltas of 32 767 can pass i32.
    const xs = try a.alloc(i32, num_points);
    var x: i32 = 0;
    for (flags, 0..) |f, k| {
        if (f & 0x02 != 0) {
            const dx: i32 = try beU8(g, p);
            p += 1;
            x +|= if (f & 0x10 != 0) dx else -dx;
        } else if (f & 0x10 == 0) {
            x +|= try beI16(g, p);
            p += 2;
        }
        xs[k] = x;
    }
    // Y coordinates (flag bits 0x04 = short, 0x20 = same/positive-sign).
    const ys = try a.alloc(i32, num_points);
    var y: i32 = 0;
    for (flags, 0..) |f, k| {
        if (f & 0x04 != 0) {
            const dy: i32 = try beU8(g, p);
            p += 1;
            y +|= if (f & 0x20 != 0) dy else -dy;
        } else if (f & 0x20 == 0) {
            y +|= try beI16(g, p);
            p += 2;
        }
        ys[k] = y;
    }

    // Per contour: build the on/off sequence, then flatten quadratics.
    const out = try a.alloc(Contour, num_contours);
    var start: usize = 0;
    ci = 0;
    while (ci < num_contours) : (ci += 1) {
        const last = end_pts[ci]; // strictly increasing, so last >= start
        const cnt = @as(usize, last) - start + 1;
        var pts: std.ArrayList(PointF) = .empty;
        // Map a contour-local index to FONT-UNIT, y-UP space (raw coords as f32). The scale + y-flip +
        // composite transform are applied later by the caller.
        const toUnits = struct {
            fn f(xi: i32, yi: i32) PointF {
                return .{ .x = @floatFromInt(xi), .y = @floatFromInt(yi) };
            }
        }.f;
        const onCurve = struct {
            fn f(fl: u8) bool {
                return fl & 0x01 != 0;
            }
        }.f;

        // Walk the contour, emitting flattened segments. We process as a closed loop.
        var k: usize = 0;
        // Find a starting on-curve point (or synthesize one from the first off-curve midpoint rule).
        var cur: PointF = undefined;
        if (onCurve(flags[start])) {
            cur = toUnits(xs[start], ys[start]);
        } else if (onCurve(flags[start + cnt - 1])) {
            cur = toUnits(xs[start + cnt - 1], ys[start + cnt - 1]);
        } else {
            // both ends off-curve → start at their midpoint
            const p0 = toUnits(xs[start], ys[start]);
            const pn = toUnits(xs[start + cnt - 1], ys[start + cnt - 1]);
            cur = .{ .x = (p0.x + pn.x) / 2, .y = (p0.y + pn.y) / 2 };
        }
        try pts.append(a, cur);

        while (k < cnt) : (k += 1) {
            const idx0 = start + k;
            const idx1 = start + (k + 1) % cnt;
            const on0 = onCurve(flags[idx0]);
            const on1 = onCurve(flags[idx1]);
            const pt0 = toUnits(xs[idx0], ys[idx0]);
            const pt1 = toUnits(xs[idx1], ys[idx1]);
            if (on1) {
                // line/curve ends on an on-curve point
                if (on0) {
                    try pts.append(a, pt1); // straight line
                } else {
                    // pt0 is a control point; cur is the start; pt1 the end
                    try flattenQuad(a, &pts, cur, pt0, pt1);
                }
                cur = pt1;
            } else {
                if (on0) {
                    // pt1 is a control; the end is the next on-curve (handled next iter via implied)
                    // nothing emitted here; the control is consumed when we reach the following point
                    // We DEFER: peek the point after i1.
                } else {
                    // two consecutive off-curve → implied on-curve midpoint between pt0 and pt1
                    const mid = PointF{ .x = (pt0.x + pt1.x) / 2, .y = (pt0.y + pt1.y) / 2 };
                    try flattenQuad(a, &pts, cur, pt0, mid);
                    cur = mid;
                }
            }
        }
        if (pts.items.len > walk.points) return Error.Malformed;
        walk.points -= @intCast(pts.items.len);
        out[ci] = try pts.toOwnedSlice(a);
        start = @as(usize, last) + 1;
    }
    return out;
}

// Flatten a quadratic bézier (start `s`, control `c`, end `e`) into line segments appended to `pts`.
fn flattenQuad(a: std.mem.Allocator, pts: *std.ArrayList(PointF), s: PointF, c: PointF, e: PointF) std.mem.Allocator.Error!void {
    // Subdivision count scaled by the control-polygon extent (cheap adaptive enough for AA).
    const dx = @abs(s.x - 2 * c.x + e.x);
    const dy = @abs(s.y - 2 * c.y + e.y);
    const dev = dx + dy;
    const steps: u32 = std.math.lossyCast(u32, @max(2, @min(32, std.math.sqrt(dev * 4))));
    var i: u32 = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const mt = 1 - t;
        const px = mt * mt * s.x + 2 * mt * t * c.x + t * t * e.x;
        const py = mt * mt * s.y + 2 * mt * t * c.y + t * t * e.y;
        try pts.append(a, .{ .x = px, .y = py });
    }
}

// ── scanline fill (non-zero winding, 4× vertical supersample for AA coverage) ────────────────────────
const SS = 4; // vertical supersamples per pixel row

const Edge = struct { x: f32, dir: i2 };

// `a` is the glyph's scratch arena: the crossings buffer holds one entry per polygon edge (a subscanline
// crosses each edge at most once) and the row accumulator one u16 per bitmap column, so neither can overflow.
fn fillPolys(a: std.mem.Allocator, polys: []const Contour, cov: []u8, w: u32, h: u32) std.mem.Allocator.Error!void {
    if (w == 0 or h == 0) return;
    var n_edges: usize = 0;
    for (polys) |contour| {
        if (contour.len >= 2) n_edges += contour.len;
    }
    const crossings = try a.alloc(Edge, n_edges);
    // Per-pixel coverage accumulator for one row (u16: each subscanline adds up to 256; /SS at end).
    const row_acc = try a.alloc(u16, w);

    var y: u32 = 0;
    while (y < h) : (y += 1) {
        @memset(row_acc, 0);

        var ss: u32 = 0;
        while (ss < SS) : (ss += 1) {
            const sy = @as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(ss)) + 0.5) / SS;
            // collect edge crossings at sy
            var nc: usize = 0;
            for (polys) |contour| {
                if (contour.len < 2) continue;
                var j: usize = 0;
                while (j < contour.len) : (j += 1) {
                    const p0 = contour[j];
                    const p1 = contour[(j + 1) % contour.len];
                    const ya = p0.y;
                    const yb = p1.y;
                    if (ya == yb) continue;
                    const lo = @min(ya, yb);
                    const hi = @max(ya, yb);
                    if (sy < lo or sy >= hi) continue;
                    const t = (sy - p0.y) / (p1.y - p0.y);
                    const xc = p0.x + t * (p1.x - p0.x);
                    crossings[nc] = .{ .x = xc, .dir = if (yb > ya) 1 else -1 };
                    nc += 1;
                }
            }
            if (nc < 2) continue;
            std.mem.sort(Edge, crossings[0..nc], {}, struct {
                fn lt(_: void, a2: Edge, b2: Edge) bool {
                    return a2.x < b2.x;
                }
            }.lt);
            // non-zero winding: accumulate winding, fill spans where winding != 0
            var wind: i32 = 0;
            var k: usize = 0;
            while (k + 1 < nc) : (k += 1) {
                wind += crossings[k].dir;
                if (wind == 0) continue;
                const xstart = crossings[k].x;
                const xend = crossings[k + 1].x;
                addSpan(row_acc, xstart, xend);
            }
        }
        // normalize: row_acc holds sum over SS subscanlines of (x-fractional coverage * 256). Each
        // subscanline contributes up to 256 per pixel; divide by SS.
        const row = cov[@as(usize, y) * w ..][0..w];
        for (row, row_acc) |*c, acc| c.* = @intCast(@min(255, acc / SS));
    }
}

// Add one horizontal span [x0,x1) to a subscanline's per-pixel coverage accumulator (256 = full pixel),
// with fractional coverage at the span's left/right edges (x-axis anti-aliasing).
fn addSpan(row: []u16, x0f: f32, x1f: f32) void {
    const rw: u32 = @intCast(row.len);
    if (x1f <= x0f) return;
    const x0 = @max(0.0, x0f);
    const x1 = @min(@as(f32, @floatFromInt(rw)), x1f);
    if (x1 <= x0) return;
    var px = std.math.lossyCast(u32, std.math.floor(x0));
    const last = std.math.lossyCast(u32, std.math.ceil(x1)) -| 1;
    while (px <= last and px < rw) : (px += 1) {
        const cell_l = @as(f32, @floatFromInt(px));
        const cell_r = cell_l + 1;
        const cl = @max(cell_l, x0);
        const cr = @min(cell_r, x1);
        const frac = cr - cl; // 0..1 coverage of this pixel
        if (frac <= 0) continue;
        const add = std.math.lossyCast(u32, frac * 256);
        const sum = @as(u32, row[px]) + add;
        row[px] = @intCast(@min(std.math.maxInt(u16), sum));
    }
}

// ════════════════════════════════════════════════════════════════════════════════════════════════════
// Tests — driven by SYNTHETIC TrueType fonts built in memory (`ttf_synth.zig`; no external font file). The
// builders emit a valid head/hhea/maxp/loca/glyf/hmtx/cmap directory; the hostile-input tests forge one
// field at a time. Each hostile-input test went red (a panic, a hang or a missing error) with its check
// removed.
// ════════════════════════════════════════════════════════════════════════════════════════════════════
const testing = std.testing;
const synth = @import("ttf_synth.zig");

// Build a minimal TTF: units_per_em=1000; glyph 0 = empty (.notdef), glyph 1 = a filled square outline
// from (100,0)..(900,800) in font units; cmap maps 'X' (0x58) → gid 1. advanceWidth[1]=1000.
fn synthTtf(a: std.mem.Allocator) ![]u8 {
    var sq = synth.Buf.init(a);
    try synth.squareGlyph(&sq);
    return synth.fontFromGlyphs(a, &.{ "", sq.bytes() }, .{
        .metrics = &.{ .{ .advance = 0, .lsb = 0 }, .{ .advance = 1000, .lsb = 100 } },
    });
}

// A richer synthetic font for the composite + kern paths: gid0 empty; gid1 = the filled square 'X' (as in
// `synthTtf`); gid2 = a COMPOSITE that references gid1 translated by (+200,+100) font units; and a `kern`
// table with one format-0 horizontal subtable mapping pair (gid1,gid1) → -75 font units. cmap maps 'X'→1.
fn synthTtf2(a: std.mem.Allocator) ![]u8 {
    var sq = synth.Buf.init(a);
    try synth.squareGlyph(&sq);
    var comp = synth.Buf.init(a);
    try comp.i16v(-1); // numberOfContours < 0 → composite
    try comp.i16v(300);
    try comp.i16v(100);
    try comp.i16v(1100);
    try comp.i16v(900); // bbox (offset square)
    // one component: ARG_1_AND_2_ARE_WORDS (0x0001) | ARGS_ARE_XY_VALUES (0x0002) = 0x0003, no MORE.
    try comp.u16v(0x0003); // flags
    try comp.u16v(1); // glyphIndex = gid1
    try comp.i16v(200); // arg1 = dx
    try comp.i16v(100); // arg2 = dy

    var kern = synth.Buf.init(a);
    try kern.u16v(0); // version
    try kern.u16v(1); // nTables
    try kern.u16v(0); // subtable version
    try kern.u16v(20); // length
    try kern.u16v(0x0001); // coverage: format 0 (high byte) | horizontal (bit 0)
    try kern.u16v(1); // nPairs
    try kern.u16v(6);
    try kern.u16v(0);
    try kern.u16v(0); // searchRange/entrySelector/rangeShift (ignored)
    try kern.u16v(1); // pair.left = gid1
    try kern.u16v(1); // pair.right = gid1
    try kern.i16v(-75); // value

    return synth.fontFromGlyphs(a, &.{ "", sq.bytes(), comp.bytes() }, .{
        .metrics = &.{ .{ .advance = 0, .lsb = 0 }, .{ .advance = 1000, .lsb = 100 }, .{ .advance = 1200, .lsb = 100 } },
        .kern = kern.bytes(),
    });
}

// A raw simple-glyph record: `end_pts` as given (no validation), every point on-curve with i16 deltas.
fn rawGlyph(a: std.mem.Allocator, end_pts: []const u16, pts: []const [2]i16) ![]u8 {
    var g = synth.Buf.init(a);
    try g.i16v(@intCast(end_pts.len));
    for (0..4) |_| try g.i16v(0); // bbox (unused: the rasterizer measures the geometry)
    for (end_pts) |e| try g.u16v(e);
    try g.u16v(0); // instructionLength
    for (pts) |_| try g.u8v(0x01);
    var prev: i32 = 0;
    for (pts) |pt| {
        try g.i16v(@intCast(pt[0] - prev));
        prev = pt[0];
    }
    prev = 0;
    for (pts) |pt| {
        try g.i16v(@intCast(pt[1] - prev));
        prev = pt[1];
    }
    return g.bytes();
}

// A glyph of closed on-curve polygons; points are absolute font units.
fn polyGlyph(a: std.mem.Allocator, contours: []const []const [2]i16) ![]u8 {
    var end_pts: std.ArrayList(u16) = .empty;
    var pts: std.ArrayList([2]i16) = .empty;
    for (contours) |c| {
        try pts.appendSlice(a, c);
        try end_pts.append(a, @intCast(pts.items.len - 1));
    }
    return rawGlyph(a, end_pts.items, pts.items);
}

fn boxPoints(x0: i16, y0: i16, x1: i16, y1: i16) [4][2]i16 {
    return .{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
}

fn cmapOf(a: std.mem.Allocator, subs: []const struct { plat: u16, enc: u16, body: []const u8 }) ![]u8 {
    var c = synth.Buf.init(a);
    try c.u16v(0);
    try c.u16v(@intCast(subs.len));
    var off: u32 = @intCast(4 + subs.len * 8);
    for (subs) |s| {
        try c.u16v(s.plat);
        try c.u16v(s.enc);
        try c.u32v(off);
        off += @intCast(s.body.len);
    }
    for (subs) |s| try c.list.appendSlice(a, s.body);
    return c.bytes();
}

// A cmap subtable of format 12 with `groups` of (startChar, endChar, startGlyph).
fn cmap12Body(a: std.mem.Allocator, groups: []const [3]u32) ![]u8 {
    var c = synth.Buf.init(a);
    try c.u16v(12);
    try c.u16v(0);
    try c.u32v(@intCast(16 + groups.len * 12));
    try c.u32v(0);
    try c.u32v(@intCast(groups.len));
    for (groups) |g| for (g) |v| try c.u32v(v);
    return c.bytes();
}

fn cmap4Body(a: std.mem.Allocator, segs: []const synth.Seg4) ![]u8 {
    return (try synth.cmap4(a, segs))[12..]; // drop the 12-byte cmap header + one record
}

test "ttf: parse head/hhea/maxp + cmap lookup + hmtx advances" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const bytes = try synthTtf(arena.allocator());
    const font = try TtfFont.init(bytes);
    try testing.expectEqual(@as(u16, 1000), font.units_per_em);
    try testing.expectEqual(@as(u16, 2), font.num_glyphs);
    try testing.expectEqual(@as(u16, 2), font.num_h_metrics);
    try testing.expectEqual(false, font.index_to_loc_long);

    // cmap: 'X' → gid 1; an unmapped char → gid 0 (.notdef)
    try testing.expectEqual(@as(u16, 1), font.glyphIndex('X'));
    try testing.expectEqual(@as(u16, 0), font.glyphIndex('Z'));
    try testing.expectEqual(@as(u16, 0), font.glyphIndex('A'));

    // hmtx: gid1 advance=1000, lsb=100; gid0 advance=0
    try testing.expectEqual(@as(u16, 1000), font.hMetrics(1).advance);
    try testing.expectEqual(@as(i16, 100), font.hMetrics(1).lsb);
    try testing.expectEqual(@as(u16, 0), font.hMetrics(0).advance);

    // scaleFor: a 1000-unit em at 16px → 0.016 px/unit; advance scales to 16px
    try testing.expectApproxEqAbs(@as(f32, 0.016), font.scaleFor(16), 1e-6);
}

test "ttf: rasterize a filled-square glyph → coverage bitmap (center solid, advance scaled)" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const bytes = try synthTtf(arena.allocator());
    const font = try TtfFont.init(bytes);

    const gid = font.glyphIndex('X');
    var gb = try font.rasterizeGlyph(a, gid, 32); // 32px em
    defer gb.deinit(a);

    // The square is 100..900 x, 0..800 y in a 1000-em → ~25.6px wide, ~25.6px tall (+1px AA pad each
    // side). Center of the bitmap must be SOLID (255), and there must be a non-trivial filled area.
    try testing.expect(gb.w > 20 and gb.w < 40);
    try testing.expect(gb.h > 20 and gb.h < 40);
    const cx = gb.w / 2;
    const cy = gb.h / 2;
    try testing.expectEqual(@as(u8, 255), gb.cov[cy * gb.w + cx]);

    // count solid-ish pixels — a filled square covers most of its bbox interior
    var solid: usize = 0;
    for (gb.cov) |c| {
        if (c >= 200) solid += 1;
    }
    try testing.expect(solid > 300); // ~24×24 interior worth of solid coverage

    // advance: 1000 units * (32/1000) = 32px
    try testing.expectApproxEqAbs(@as(f32, 32), gb.advance, 0.01);

    // REVERT-PROOF: the outline really drives the fill. If the winding fill were a no-op (e.g. the
    // non-zero accumulation broke), the center would be 0, not 255 — this assert fires. And an EMPTY
    // glyph (gid 0, .notdef) must rasterize to a 0×0 bitmap (no spurious coverage).
    var gb0 = try font.rasterizeGlyph(a, 0, 32);
    defer gb0.deinit(a);
    try testing.expectEqual(@as(u32, 0), gb0.w);
    try testing.expectEqual(@as(u32, 0), gb0.h);
}

test "ttf: advancePx is the canonical rounded advance — agrees with rasterizeGlyph.advance" {
    // `advancePx`/`advanceGidPx` are the TTF-convergence source of truth (the atlas baker + the
    // FontMetrics measure seam derive pen advance from here). It must equal `round(rasterizeGlyph
    // .advance)` for every glyph at every size, so the metric path and the raster path can't drift.
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const bytes = try synthTtf(arena.allocator());
    const font = try TtfFont.init(bytes);

    const gid = font.glyphIndex('X');
    for ([_]f32{ 8, 12, 16, 24, 32 }) |px| {
        var gb = try font.rasterizeGlyph(a, gid, px);
        defer gb.deinit(a);
        const want = std.math.lossyCast(u16, @round(gb.advance));
        try testing.expectEqual(want, font.advanceGidPx(gid, px)); // by-gid
        try testing.expectEqual(want, font.advancePx('X', px)); //    by-codepoint (cmap → gid)
    }
    // 1000-unit advance @ 16px em (units_per_em=1000) rounds to 16.
    try testing.expectEqual(@as(u16, 16), font.advancePx('X', 16));
    // An unmapped codepoint resolves to .notdef (gid 0), whose advance here is 0.
    try testing.expectEqual(@as(u16, 0), font.advancePx('Q', 16));
}

test "ttf: composite glyph assembles its component with the xy offset" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const bytes = try synthTtf2(arena.allocator());
    const font = try TtfFont.init(bytes);
    try testing.expectEqual(@as(u16, 3), font.num_glyphs);

    // gid1 = the plain square; gid2 = a composite of gid1 translated by (+200,+100) font units.
    var sq = try font.rasterizeGlyph(a, 1, 32);
    defer sq.deinit(a);
    var comp = try font.rasterizeGlyph(a, 2, 32);
    defer comp.deinit(a);

    // The composite must NOT be empty (the pre-fix behavior returned a 0×0 bitmap). Same SIZE as the
    // square within ±1px (a pure translation preserves extent; a sub-pixel offset can shift the floor/ceil
    // AA-padded bbox by one pixel), and its center must be solid coverage.
    try testing.expect(comp.w > 20 and comp.w < 40);
    try testing.expect(comp.h > 20 and comp.h < 40);
    try testing.expect(@abs(@as(i64, sq.w) - @as(i64, comp.w)) <= 1);
    try testing.expect(@abs(@as(i64, sq.h) - @as(i64, comp.h)) <= 1);
    const cx = comp.w / 2;
    const cy = comp.h / 2;
    try testing.expectEqual(@as(u8, 255), comp.cov[cy * comp.w + cx]);

    // The translation must MOVE the bitmap: +200 units in x → right (+left), +100 units up → the bitmap's
    // top edge rises (more negative `top`). At 32px/1000em the offset is ~6.4px in x, ~3.2px up.
    try testing.expect(comp.left > sq.left); // shifted right
    try testing.expect(comp.top < sq.top); // shifted up (smaller/more-negative top)
    try testing.expectApproxEqAbs(@as(f32, 6.4), @as(f32, @floatFromInt(comp.left - sq.left)), 1.5);
    try testing.expectApproxEqAbs(@as(f32, 3.2), @as(f32, @floatFromInt(sq.top - comp.top)), 1.5);

    // REVERT-PROOF: if assembly fell back to emptyGlyph (the old behavior), comp.w==0 and the size
    // asserts above fire. The offset asserts further prove the component's transform is actually applied.
}

test "ttf: kern table format-0 pair lookup" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const font = try TtfFont.init(try synthTtf2(a));

    // The synthetic kern table holds exactly one pair: (gid1,gid1) → -75 font units.
    try testing.expectEqual(@as(i16, -75), font.kern(1, 1));
    // Unkerned / out-of-table pairs → 0.
    try testing.expectEqual(@as(i16, 0), font.kern(1, 2));
    try testing.expectEqual(@as(i16, 0), font.kern(2, 1));
    try testing.expectEqual(@as(i16, 0), font.kern(0, 0));

    // A font WITHOUT a kern table (synthTtf) returns 0 for every pair.
    const pf = try TtfFont.init(try synthTtf(a));
    try testing.expect(pf.kern_table == null);
    try testing.expectEqual(@as(i16, 0), pf.kern(1, 1));
}

test "ttf: kern lookup ignores the u16 subtable length (11 000 pairs wrap it)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n_pairs = 11000;
    var kern = synth.Buf.init(a);
    try kern.u16v(0);
    try kern.u16v(1);
    try kern.u16v(0);
    try kern.u16v(@truncate(14 + 6 * n_pairs)); // 66 014 wraps to 478
    try kern.u16v(0x0001);
    try kern.u16v(n_pairs);
    for (0..3) |_| try kern.u16v(0);
    for (0..n_pairs) |i| {
        try kern.u16v(1);
        try kern.u16v(@intCast(i));
        try kern.i16v(@intCast(i % 100 + 1));
    }
    const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "" }, .{ .kern = kern.bytes() }));
    try testing.expectEqual(@as(i16, 1), font.kern(1, 0));
    try testing.expectEqual(@as(i16, 10999 % 100 + 1), font.kern(1, 10999)); // past the wrapped length
    try testing.expectEqual(@as(i16, 5000 % 100 + 1), font.kern(1, 5000));
    try testing.expectEqual(@as(i16, 0), font.kern(1, 11000)); // not a pair
}

test "ttf: a table-directory entry past the end of the file is Truncated" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try synthTtf(a);
    var i: usize = 0;
    while (i < 7) : (i += 1) {
        const rec = 12 + i * 16;
        if (std.mem.eql(u8, bytes[rec .. rec + 4], "hmtx")) {
            @memset(bytes[rec + 12 .. rec + 16], 0xFF); // length 0xFFFFFFFF; offset + length passes u32
            break;
        }
    }
    try testing.expectError(Error.Truncated, TtfFont.init(bytes));
}

test "ttf: unitsPerEm below the spec minimum is Malformed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]u16{ 0, 1, 15 }) |upem| {
        try testing.expectError(Error.Malformed, TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "" }, .{ .upem = upem })));
    }
    const ok = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "" }, .{ .upem = min_units_per_em }));
    try testing.expectEqual(min_units_per_em, ok.units_per_em);
}

test "ttf: a loca range past the end of glyf is Truncated, one running backwards is Malformed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sq = synth.Buf.init(a);
    try synth.squareGlyph(&sq);
    // short loca (offset / 2) for [empty, square]: gid1 ends far past the 36-byte glyf table.
    var past = synth.Buf.init(a);
    for ([_]u16{ 0, 0, 0x7FFF }) |v| try past.u16v(v);
    var font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", sq.bytes() }, .{ .loca = past.bytes() }));
    try testing.expectError(Error.Truncated, font.rasterizeGlyph(testing.allocator, 1, 16));
    // long loca with start > end.
    var back = synth.Buf.init(a);
    for ([_]u32{ 0, 20, 8 }) |v| try back.u32v(v);
    font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", sq.bytes() }, .{ .loc_long = true, .loca = back.bytes() }));
    try testing.expectError(Error.Malformed, font.rasterizeGlyph(testing.allocator, 1, 16));
}

test "ttf: a glyph cut inside its x array is Truncated" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // One contour of 4 points, every flag short-x / short-y positive (0x37): the x array is 4 bytes and
    // the record stops after 2 of them.
    var g = synth.Buf.init(a);
    try g.i16v(1);
    for (0..4) |_| try g.i16v(0);
    try g.u16v(3);
    try g.u16v(0);
    for (0..4) |_| try g.u8v(0x37);
    try g.u8v(10);
    try g.u8v(10);
    try testing.expectEqual(@as(usize, 20), g.bytes().len);
    const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", g.bytes() }, .{}));
    try testing.expectError(Error.Truncated, font.rasterizeGlyph(testing.allocator, 1, 16));
}

test "ttf: contour end points that are not strictly increasing are Malformed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pts: [12][2]i16 = @splat(.{ 0, 0 });
    for ([_][2]u16{ .{ 10, 3 }, .{ 3, 3 } }) |end_pts| {
        const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", try rawGlyph(a, &end_pts, &pts) }, .{}));
        try testing.expectError(Error.Malformed, font.rasterizeGlyph(testing.allocator, 1, 16));
    }
}

test "ttf: a composite that lists itself K times is Malformed within the work budget" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var self10 = synth.Buf.init(a);
    try synth.compositeGlyph(&self10, 1, 10);
    const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", self10.bytes() }, .{}));
    // 10 + 100 + ... down the depth bound is ~10^8 visits without the budget.
    try testing.expectError(Error.Malformed, font.rasterizeGlyph(testing.allocator, 1, 16));
    // K = 2 stays within the budget (510 visits) and renders as an empty glyph, not an error.
    var self2 = synth.Buf.init(a);
    try synth.compositeGlyph(&self2, 1, 2);
    const small = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", self2.bytes() }, .{}));
    var gb = try small.rasterizeGlyph(testing.allocator, 1, 16);
    defer gb.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 0), gb.w);
}

test "ttf: a composite whose component record is cut off is Truncated" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = synth.Buf.init(a);
    try g.i16v(-1);
    for (0..4) |_| try g.i16v(0);
    try g.u16v(0x0003); // words + xy
    try g.u16v(0); // component gid
    try g.i16v(5); // arg1; arg2 is missing (the record ends here, 16 bytes)
    const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", g.bytes() }, .{}));
    try testing.expectError(Error.Truncated, font.rasterizeGlyph(testing.allocator, 1, 16));
}

test "ttf: huge coordinates cap the raster instead of allocating it; non-finite sizes do not trap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = boxPoints(0, 0, 30000, 30000);
    const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", try polyGlyph(a, &.{&big}) }, .{ .upem = 16 }));
    // 30000 units at 100px / 16 upem is ~187 500 px per side.
    try testing.expectError(Error.TooLarge, font.rasterizeGlyph(testing.allocator, 1, 100));
    // Within the cap it still renders.
    var gb = try font.rasterizeGlyph(testing.allocator, 1, 0.1);
    gb.deinit(testing.allocator);

    // NaN / infinite sizes: the advance saturates, the bitmap is empty or capped, nothing traps.
    const sq = boxPoints(100, 100, 900, 800);
    const f2 = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", try polyGlyph(a, &.{&sq}) }, .{}));
    try testing.expectEqual(@as(u16, 0), f2.advanceGidPx(1, std.math.nan(f32)));
    try testing.expectEqual(@as(u16, 65535), f2.advanceGidPx(1, std.math.inf(f32)));
    try testing.expectEqual(@as(u16, 0), f2.advanceGidPx(1, -std.math.inf(f32)));
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32), 1e30 }) |px| {
        if (f2.rasterizeGlyph(testing.allocator, 1, px)) |gb2| {
            var m = gb2;
            defer m.deinit(testing.allocator);
            try testing.expect(m.w <= max_raster_dim);
        } else |_| {}
    }
}

test "ttf: a bitmap wider than 1024 px and a row with over 256 crossings are filled whole" {
    const ta = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(ta);
    defer arena.deinit();
    const a = arena.allocator();
    // 2002 px wide: the old fixed row accumulator stopped at column 1024.
    const wide = boxPoints(0, 0, 1000, 20);
    const f1 = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", try polyGlyph(a, &.{&wide}) }, .{}));
    var g1 = try f1.rasterizeGlyph(ta, 1, 2000);
    defer g1.deinit(ta);
    try testing.expect(g1.w > 1024);
    try testing.expectEqual(@as(u8, 255), g1.cov[(g1.h / 2) * g1.w + 1500]);

    // 300 squares of 2 units every 3 units at 1 px/unit: 600 crossings per subscanline (old buffer: 256).
    var boxes: [300][4][2]i16 = undefined;
    var slices: [300][]const [2]i16 = undefined;
    for (0..300) |i| {
        const x: i16 = @intCast(i * 3);
        boxes[i] = boxPoints(x, 0, x + 2, 10);
        slices[i] = &boxes[i];
    }
    const f2 = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", try polyGlyph(a, &slices) }, .{}));
    var g2 = try f2.rasterizeGlyph(ta, 1, 1000);
    defer g2.deinit(ta);
    const row = (g2.h / 2) * g2.w;
    // the last square spans units 897..899, so bitmap columns 898..900 (1 px of AA pad on the left).
    try testing.expectEqual(@as(u8, 255), g2.cov[row + 898]);
    try testing.expectEqual(@as(u8, 255), g2.cov[row + 4]); // and the first
    try testing.expectEqual(@as(u8, 0), g2.cov[row + 900 + 1]); // beyond the last square
}

test "ttf: a format-12 group whose startGlyphID overflows maps to glyph 0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = try cmap12Body(a, &.{.{ 0x20, 0x7E, 0xFFFFFFFF }});
    const cm = try cmapOf(a, &.{.{ .plat = 3, .enc = 10, .body = body }});
    const font = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "" }, .{ .cmap = cm }));
    try testing.expectEqual(@as(u16, 12), font.cmap_format);
    var cp: u21 = 0x20;
    while (cp <= 0x7E) : (cp += 1) try testing.expectEqual(@as(u16, 0), font.glyphIndex(cp));
    // an in-range group still maps: 'A'..'B' -> gid 1..2 in a 3-glyph font; a third char would be gid 3 (absent).
    const ok = try cmap12Body(a, &.{.{ 0x41, 0x43, 1 }});
    const f2 = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "", "" }, .{ .cmap = try cmapOf(a, &.{.{ .plat = 3, .enc = 10, .body = ok }}) }));
    try testing.expectEqual(@as(u16, 1), f2.glyphIndex('A'));
    try testing.expectEqual(@as(u16, 2), f2.glyphIndex('B'));
    try testing.expectEqual(@as(u16, 0), f2.glyphIndex('C'));
}

test "ttf: only cmap formats 0/4/6/12 qualify; format 12 wins within platform 0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A font whose only cmap is format 14 (variation selectors) has no usable subtable.
    var f14 = synth.Buf.init(a);
    try f14.u16v(14);
    try f14.u32v(10);
    try f14.u32v(0);
    const only14 = try cmapOf(a, &.{.{ .plat = 0, .enc = 5, .body = f14.bytes() }});
    try testing.expectError(Error.UnsupportedCmap, TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "" }, .{ .cmap = only14 })));

    // An unsupported best-scoring table must not shadow a usable one: (3,1) fmt 14 vs (0,3) fmt 4.
    const x_to_1 = try cmap4Body(a, &.{.{ .start = 0x58, .end = 0x58, .delta = 1 - 0x58 }});
    const skip = try cmapOf(a, &.{
        .{ .plat = 3, .enc = 1, .body = f14.bytes() },
        .{ .plat = 0, .enc = 3, .body = x_to_1 },
    });
    const fs = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "" }, .{ .cmap = skip }));
    try testing.expectEqual(@as(u16, 1), fs.glyphIndex('X'));

    // (0,3) format 4 maps 'X' to 1; (0,4) format 12 maps it to 2: the format-12 table is preferred.
    const x_to_2 = try cmap12Body(a, &.{.{ 0x58, 0x58, 2 }});
    const both = try cmapOf(a, &.{
        .{ .plat = 0, .enc = 3, .body = x_to_1 },
        .{ .plat = 0, .enc = 4, .body = x_to_2 },
    });
    const fb = try TtfFont.init(try synth.fontFromGlyphs(a, &.{ "", "", "" }, .{ .cmap = both }));
    try testing.expectEqual(@as(u16, 12), fb.cmap_format);
    try testing.expectEqual(@as(u16, 2), fb.glyphIndex('X'));
}

test "ttf: single-byte corruptions of a composite + kern font never trap" {
    // Deterministic mutation sweep (a stand-in for a fuzz corpus): flip each byte to four hostile values,
    // then parse and rasterize every glyph. Errors are fine; a panic, hang or leak fails the test.
    const ta = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(ta);
    defer arena.deinit();
    const a = arena.allocator();
    const orig = try synthTtf2(a);
    const work = try a.dupe(u8, orig);
    for (0..orig.len) |i| {
        for ([_]u8{ 0x00, 0x7F, 0x80, 0xFF }) |v| {
            @memcpy(work, orig);
            work[i] = v;
            const font = TtfFont.init(work) catch continue;
            var gid: u16 = 0;
            while (gid < @min(font.num_glyphs, 8) + 1) : (gid += 1) {
                _ = font.hMetrics(gid);
                _ = font.kern(gid, gid);
                _ = font.advanceGidPx(gid, 16);
                if (font.rasterizeGlyph(ta, gid, 16)) |gb| {
                    var m = gb;
                    m.deinit(ta);
                } else |e| switch (e) {
                    error.OutOfMemory => return e,
                    else => {},
                }
            }
            var cp: u21 = 0;
            while (cp < 0x80) : (cp += 1) _ = font.glyphIndex(cp);
        }
    }
}

test "ttf: hhea ascender, descender and lineGap read as whole pixels (the descender's magnitude)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const font = try TtfFont.init(try synth.fontFromGlyphs(arena.allocator(), &.{ "", "" }, .{}));
    // The synth hhea: ascender 800, descender -200, lineGap 0, unitsPerEm 1000.
    try testing.expectEqual(@as(i16, 800), font.ascender);
    try testing.expectEqual(@as(i16, -200), font.descender);
    try testing.expectEqual(@as(u16, 13), font.ascentPx(16)); // 12.8
    try testing.expectEqual(@as(u16, 3), font.descentPx(16)); // 3.2
    try testing.expectEqual(@as(u16, 0), font.lineGapPx(16));
    try testing.expectEqual(@as(u16, 0), font.ascentPx(std.math.nan(f32))); // never traps
    try testing.expectEqual(@as(u16, 65535), font.descentPx(std.math.inf(f32)));
}
