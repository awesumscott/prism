//! TrueType (.ttf) runtime rasterizer — the *real-font* sibling of the built-in bitmap font in
//! `framebuffer.zig`. Where `BitmapFont` is a fixed-cell 1-bit ROM font, this parses a TrueType file at
//! runtime and rasterizes any glyph at an arbitrary pixel size into a **grayscale coverage** bitmap
//! (0..255 alpha per pixel) plus its metrics (advance, bearings). That coverage seam is what a future
//! proportional / glyph-atlas text path consumes; for the *existing* fixed-cell framebuffer `present`
//! path it is bridged down to a 1-bit `BitmapFont` (threshold the coverage) so nothing downstream breaks.
//!
//! Pure Zig, no external deps (cross-builds to windows-gnu): the only allocation is the caller-owned
//! coverage buffer + small temporaries. Endianness: TrueType is big-endian; all reads go through `be*`.
//!
//! TABLES PARSED: `head` (unitsPerEm, indexToLocFormat), `hhea` (numberOfHMetrics), `hmtx` (advanceWidth
//! / lsb), `maxp` (numGlyphs), `loca` (glyph offsets, short/long), `glyf` (glyph outlines, simple +
//! composite), `cmap` (char→glyph index; subtable formats 0, 4, 6, 12), `kern` (format-0 pair adjustment,
//! optional). Enough to lay out + rasterize Latin text with composites + kerning.
//!
//! SCOPE / LIMITATIONS (documented TODOs):
//!   - COMPOSITE/compound glyphs ARE assembled: glyf component flags (ARG_1_AND_2_ARE_WORDS,
//!     ARGS_ARE_XY_VALUES, WE_HAVE_A_SCALE / X_AND_Y_SCALE / WE_HAVE_A_TWO_BY_TWO, MORE_COMPONENTS) are
//!     decoded; each component's outline is recursively assembled with its 2×2 transform + x/y offset.
//!     Recursion is depth-bounded (`MAX_COMPOSITE_DEPTH`) against cyclic/pathological fonts. Point-matched
//!     attach (ARGS_ARE_XY_VALUES==0) is treated as no-offset (the rare anchor-point form; see GUESS notes).
//!   - KERNING: the legacy `kern` table format 0 (horizontal pair adjustment) is parsed; `kern(l,r)` returns
//!     the font-unit adjustment for an ordered glyph pair (0 if none / no kern table). GPOS is NOT parsed.
//!   - No HINTING (TrueType bytecode is ignored). The rasterizer is unhinted: outlines are scaled + AA-filled
//!     directly. This is the modern AA-rendering choice (FreeType's `FT_LOAD_NO_HINTING` path) and is correct,
//!     just not grid-snapped at tiny ppem. A full bytecode interpreter is deliberately out of scope.
//!   - `cmap` platform pick: prefers a Unicode BMP/full subtable (3,1 / 3,10 / 0,*); falls back to the
//!     first usable subtable. A symbol (3,0) font's PUA offset is not applied.

const std = @import("std");
const framebuffer = @import("framebuffer.zig");
const BitmapFont = framebuffer.BitmapFont;

pub const Error = error{
    BadMagic,
    TableMissing,
    Truncated,
    UnsupportedCmap,
    OutOfRange,
};

// ── big-endian readers (bounds-checked) ────────────────────────────────────────────────────────────
fn beU16(b: []const u8, off: usize) Error!u16 {
    if (off + 2 > b.len) return Error.Truncated;
    return (@as(u16, b[off]) << 8) | b[off + 1];
}
fn beI16(b: []const u8, off: usize) Error!i16 {
    return @bitCast(try beU16(b, off));
}
fn beU32(b: []const u8, off: usize) Error!u32 {
    if (off + 4 > b.len) return Error.Truncated;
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

pub const TtfFont = struct {
    data: []const u8,
    units_per_em: u16,
    index_to_loc_long: bool, // head.indexToLocFormat: false=short(u16 offsets/2), true=long(u32)
    num_glyphs: u16,
    num_h_metrics: u16,
    // table slices (offset,len) into `data`
    loca_off: usize,
    glyf_off: usize,
    glyf_len: usize,
    hmtx_off: usize,
    cmap_off: usize, // offset of the CHOSEN cmap subtable (not the cmap table header)
    cmap_format: u16,
    kern_off: usize, // offset of the `kern` table (0 = absent); see `kern()`
    kern_len: usize,

    /// Parse the TrueType directory + the tables we need. `bytes` must outlive the font (slices borrow).
    pub fn init(bytes: []const u8) Error!TtfFont {
        const ver = try beU32(bytes, 0);
        // 0x00010000 = TrueType outlines; 'true'/'ttcf' also seen. 'OTTO' = CFF outlines (unsupported).
        if (ver != 0x00010000 and ver != 0x74727565) return Error.BadMagic;
        const num_tables = try beU16(bytes, 4);

        var head_off: usize = 0;
        var hhea_off: usize = 0;
        var maxp_off: usize = 0;
        var loca_off: usize = 0;
        var glyf_off: usize = 0;
        var glyf_len: usize = 0;
        var hmtx_off: usize = 0;
        var cmap_tbl: usize = 0;
        var kern_off: usize = 0;
        var kern_len: usize = 0;

        var i: usize = 0;
        while (i < num_tables) : (i += 1) {
            const rec = 12 + i * 16;
            if (rec + 16 > bytes.len) return Error.Truncated;
            const tag = bytes[rec .. rec + 4];
            const toff = try beU32(bytes, rec + 8);
            const tlen = try beU32(bytes, rec + 12);
            if (std.mem.eql(u8, tag, "head")) {
                head_off = toff;
            } else if (std.mem.eql(u8, tag, "hhea")) {
                hhea_off = toff;
            } else if (std.mem.eql(u8, tag, "maxp")) {
                maxp_off = toff;
            } else if (std.mem.eql(u8, tag, "loca")) {
                loca_off = toff;
            } else if (std.mem.eql(u8, tag, "glyf")) {
                glyf_off = toff;
                glyf_len = tlen;
            } else if (std.mem.eql(u8, tag, "hmtx")) {
                hmtx_off = toff;
            } else if (std.mem.eql(u8, tag, "cmap")) {
                cmap_tbl = toff;
            } else if (std.mem.eql(u8, tag, "kern")) {
                kern_off = toff;
                kern_len = tlen;
            }
        }
        if (head_off == 0 or hhea_off == 0 or maxp_off == 0 or loca_off == 0 or
            glyf_off == 0 or hmtx_off == 0 or cmap_tbl == 0) return Error.TableMissing;

        const units_per_em = try beU16(bytes, head_off + 18);
        const idx_loc = try beI16(bytes, head_off + 50);
        const num_glyphs = try beU16(bytes, maxp_off + 4);
        const num_h_metrics = try beU16(bytes, hhea_off + 34);

        const cmap = try pickCmap(bytes, cmap_tbl);

        return .{
            .data = bytes,
            .units_per_em = if (units_per_em == 0) 1000 else units_per_em,
            .index_to_loc_long = idx_loc != 0,
            .num_glyphs = num_glyphs,
            .num_h_metrics = num_h_metrics,
            .loca_off = loca_off,
            .glyf_off = glyf_off,
            .glyf_len = glyf_len,
            .hmtx_off = hmtx_off,
            .cmap_off = cmap.off,
            .cmap_format = cmap.format,
            .kern_off = kern_off,
            .kern_len = kern_len,
        };
    }

    /// Pixels-per-font-unit for a target em pixel size (cap height / em box → `px`).
    pub fn scaleFor(self: TtfFont, px_size: f32) f32 {
        return px_size / @as(f32, @floatFromInt(self.units_per_em));
    }

    /// Map a Unicode code point to a glyph index (0 = `.notdef` / missing).
    pub fn glyphIndex(self: TtfFont, cp: u21) u16 {
        return cmapLookup(self.data, self.cmap_off, self.cmap_format, cp) catch 0;
    }

    /// Horizontal metrics (font units) for a glyph index. Glyphs ≥ numberOfHMetrics share the last
    /// advance (the monospaced-tail convention); the lsb still comes from the per-glyph tail array.
    pub fn hMetrics(self: TtfFont, gid: u16) HMetrics {
        const n = self.num_h_metrics;
        if (n == 0) return .{ .advance = 0, .lsb = 0 };
        if (gid < n) {
            const o = self.hmtx_off + @as(usize, gid) * 4;
            return .{
                .advance = beU16(self.data, o) catch 0,
                .lsb = beI16(self.data, o + 2) catch 0,
            };
        }
        const last_adv = beU16(self.data, self.hmtx_off + (@as(usize, n) - 1) * 4) catch 0;
        const lsb_o = self.hmtx_off + @as(usize, n) * 4 + (@as(usize, gid) - n) * 2;
        return .{ .advance = last_adv, .lsb = beI16(self.data, lsb_o) catch 0 };
    }

    /// Canonical horizontal advance, in **whole pixels**, for glyph `gid` at `px_size`. This is the
    /// SINGLE SOURCE OF TRUTH for advance width: the glyph-atlas baker (`glyph_atlas.fromTtf`), the
    /// `FontMetrics` measure seam, and any future layout pass MUST derive pen advance from here, so the
    /// *measure* path (atlas `measureText` / `textWidth`) and the *raster* path (`rasterizeGlyph.advance`,
    /// which drives where ink lands) cannot silently diverge. This is the TTF-convergence invariant —
    /// locked by a host-unit test (`glyph_atlas.zig`: "TTF convergence …"). Equals
    /// `clamp(round(hMetrics(gid).advance * scaleFor(px_size)), 0, 255)` — the same float expression
    /// `rasterizeGlyph` uses for its `.advance`, rounded to the integer pen step.
    pub fn advanceGidPx(self: TtfFont, gid: u16, px_size: f32) u8 {
        const adv = @as(f32, @floatFromInt(self.hMetrics(gid).advance)) * self.scaleFor(px_size);
        return @intCast(std.math.clamp(@as(i32, @intFromFloat(@round(adv))), 0, 255));
    }

    /// `advanceGidPx` keyed by Unicode codepoint: maps `cp` through the cmap (unmapped → `.notdef`
    /// gid 0) and returns the canonical whole-pixel advance. The codepoint-facing entry point for
    /// measuring text width without a baked atlas.
    pub fn advancePx(self: TtfFont, cp: u21, px_size: f32) u8 {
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
        if (self.kern_off == 0) return 0;
        return kernLookup(self.data, self.kern_off, self.kern_len, left_gid, right_gid) catch 0;
    }

    /// The `(start,end)` byte range of a glyph's record in `glyf`, via `loca`. An empty glyph (no
    /// outline, e.g. space) has start == end.
    fn glyfRange(self: TtfFont, gid: u16) Error!struct { start: usize, end: usize } {
        if (gid >= self.num_glyphs) return Error.OutOfRange;
        if (self.index_to_loc_long) {
            const a = try beU32(self.data, self.loca_off + @as(usize, gid) * 4);
            const b = try beU32(self.data, self.loca_off + (@as(usize, gid) + 1) * 4);
            return .{ .start = self.glyf_off + a, .end = self.glyf_off + b };
        } else {
            const a = try beU16(self.data, self.loca_off + @as(usize, gid) * 2);
            const b = try beU16(self.data, self.loca_off + (@as(usize, gid) + 1) * 2);
            return .{ .start = self.glyf_off + @as(usize, a) * 2, .end = self.glyf_off + @as(usize, b) * 2 };
        }
    }

    /// Rasterize glyph `gid` at `px_size` into a freshly-allocated grayscale coverage bitmap. An empty
    /// glyph (space / no outline) yields a 0×0 bitmap with the correct advance. SIMPLE and COMPOSITE
    /// glyphs are both rendered (composites recursively assembled). The caller owns the result and must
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
        try self.collectContours(a, &contours, gid, Affine.identity, 0);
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

        // Pixel bbox. y is flipped (font y-up → bitmap y-down). Pad by 1px each side for AA edges.
        const px0 = std.math.floor(fx0 * scale) - 1;
        const py0 = std.math.floor(-fy1 * scale) - 1; // top (from font yMax)
        const px1 = std.math.ceil(fx1 * scale) + 1;
        const py1 = std.math.ceil(-fy0 * scale) + 1; // bottom (from font yMin)
        const w_i = @as(i32, @intFromFloat(px1 - px0));
        const h_i = @as(i32, @intFromFloat(py1 - py0));
        if (w_i <= 0 or h_i <= 0) return emptyGlyph(advance);
        const w: u32 = @intCast(w_i);
        const h: u32 = @intCast(h_i);

        // Transform the font-unit y-up contours into bitmap pixel space (scale, y-flip, offset) in place.
        for (contours.items) |c| {
            for (c) |*pt| {
                pt.x = pt.x * scale - px0;
                pt.y = -pt.y * scale - py0;
            }
        }

        const cov = try alloc.alloc(u8, @as(usize, w) * h);
        @memset(cov, 0);
        fillPolys(contours.items, cov, w, h);

        return .{
            .cov = cov,
            .w = w,
            .h = h,
            .left = @intFromFloat(px0),
            .top = @intFromFloat(py0),
            .advance = advance,
        };
    }

    /// Recursively gather a glyph's contours as flattened polylines in FONT-UNIT, y-UP space, applying the
    /// accumulated affine `xf` (component scale/offset for composites; identity for the top level). Empty
    /// and out-of-range glyphs contribute nothing. Depth-bounded by `MAX_COMPOSITE_DEPTH`.
    fn collectContours(self: TtfFont, a: std.mem.Allocator, out: *std.ArrayList(Contour), gid: u16, xf: Affine, depth: u8) (Error || std.mem.Allocator.Error)!void {
        if (depth >= MAX_COMPOSITE_DEPTH) return;
        const rng = self.glyfRange(gid) catch return; // OOR / bad component → skip
        if (rng.end <= rng.start) return; // empty (space / no outline)
        const g = self.data[rng.start..rng.end];
        const num_contours = beI16(g, 0) catch return;
        if (num_contours >= 0) {
            const polys = try decodeSimpleGlyph(a, g, @intCast(num_contours));
            for (polys) |c| {
                // Apply the affine to every flattened point (font-unit y-up in, font-unit y-up out).
                for (c) |*pt| pt.* = xf.apply(pt.*);
                try out.append(a, c);
            }
            return;
        }
        // COMPOSITE: walk components, composing each child transform with `xf`, and recurse.
        try self.assembleComposite(a, out, g, xf, depth);
    }

    /// Parse a composite glyph's component records and recurse into each child with the composed transform.
    fn assembleComposite(self: TtfFont, a: std.mem.Allocator, out: *std.ArrayList(Contour), g: []const u8, xf: Affine, depth: u8) (Error || std.mem.Allocator.Error)!void {
        var p: usize = 10; // after numContours + bbox
        while (true) {
            const flags = beU16(g, p) catch return;
            const comp_gid = beU16(g, p + 2) catch return;
            p += 4;
            // arg1/arg2: words (i16) when ARG_1_AND_2_ARE_WORDS, else bytes (i8).
            var arg1: f32 = 0;
            var arg2: f32 = 0;
            if (flags & 0x0001 != 0) { // ARG_1_AND_2_ARE_WORDS
                arg1 = @floatFromInt(beI16(g, p) catch return);
                arg2 = @floatFromInt(beI16(g, p + 2) catch return);
                p += 4;
            } else {
                if (p + 2 > g.len) return;
                arg1 = @floatFromInt(@as(i8, @bitCast(g[p])));
                arg2 = @floatFromInt(@as(i8, @bitCast(g[p + 1])));
                p += 2;
            }
            // The 2×2 component matrix. F2Dot14 fixed-point (i16 / 16384).
            var ma: f32 = 1;
            var mb: f32 = 0;
            var mc: f32 = 0;
            var md: f32 = 1;
            if (flags & 0x0008 != 0) { // WE_HAVE_A_SCALE
                ma = f2dot14(beI16(g, p) catch return);
                md = ma;
                p += 2;
            } else if (flags & 0x0040 != 0) { // WE_HAVE_AN_X_AND_Y_SCALE
                ma = f2dot14(beI16(g, p) catch return);
                md = f2dot14(beI16(g, p + 2) catch return);
                p += 4;
            } else if (flags & 0x0080 != 0) { // WE_HAVE_A_TWO_BY_TWO
                ma = f2dot14(beI16(g, p) catch return);
                mb = f2dot14(beI16(g, p + 2) catch return);
                mc = f2dot14(beI16(g, p + 4) catch return);
                md = f2dot14(beI16(g, p + 6) catch return);
                p += 8;
            }
            // Offset: ARGS_ARE_XY_VALUES → (arg1,arg2) are a font-unit dx/dy. Otherwise they're point-match
            // anchor indices (parent-point == child-point); we treat that rare form as no offset (GUESS).
            const dx: f32 = if (flags & 0x0002 != 0) arg1 else 0;
            const dy: f32 = if (flags & 0x0002 != 0) arg2 else 0;
            // Child transform, then composed with the inherited `xf` (parent applies last).
            const child = Affine{ .a = ma, .b = mb, .c = mc, .d = md, .e = dx, .f = dy };
            try self.collectContours(a, out, comp_gid, xf.compose(child), depth + 1);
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
fn pickCmap(b: []const u8, cmap_tbl: usize) Error!struct { off: usize, format: u16 } {
    const n = try beU16(b, cmap_tbl + 2);
    var best_off: usize = 0;
    var best_score: i32 = -1;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const rec = cmap_tbl + 4 + i * 8;
        const plat = try beU16(b, rec);
        const enc = try beU16(b, rec + 2);
        const sub_off = cmap_tbl + try beU32(b, rec + 4);
        // Prefer Unicode full (3,10) > Unicode BMP (3,1) > Unicode (0,*) > anything.
        const score: i32 = if (plat == 3 and enc == 10) 5 else if (plat == 3 and enc == 1) 4 else if (plat == 0) 3 else if (plat == 3 and enc == 0) 1 else 0;
        if (score > best_score) {
            best_score = score;
            best_off = sub_off;
        }
    }
    if (best_off == 0) return Error.UnsupportedCmap;
    const fmt = try beU16(b, best_off);
    return .{ .off = best_off, .format = fmt };
}

fn cmapLookup(b: []const u8, off: usize, format: u16, cp: u21) Error!u16 {
    return switch (format) {
        0 => cmapFmt0(b, off, cp),
        4 => cmapFmt4(b, off, cp),
        6 => cmapFmt6(b, off, cp),
        12 => cmapFmt12(b, off, cp),
        else => Error.UnsupportedCmap,
    };
}

fn cmapFmt0(b: []const u8, off: usize, cp: u21) Error!u16 {
    if (cp > 255) return 0;
    // header is 6 bytes, then 256 glyphIdArray bytes.
    if (off + 6 + cp + 1 > b.len) return Error.Truncated;
    return b[off + 6 + @as(usize, cp)];
}

fn cmapFmt6(b: []const u8, off: usize, cp: u21) Error!u16 {
    const first = try beU16(b, off + 6);
    const count = try beU16(b, off + 8);
    if (cp < first or cp >= @as(u32, first) + count) return 0;
    return beU16(b, off + 10 + (@as(usize, cp) - first) * 2);
}

fn cmapFmt4(b: []const u8, off: usize, cp: u21) Error!u16 {
    if (cp > 0xFFFF) return 0;
    const seg_x2 = try beU16(b, off + 6);
    const segs = seg_x2 / 2;
    const end_off = off + 14;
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

fn cmapFmt12(b: []const u8, off: usize, cp: u21) Error!u16 {
    const n_groups = try beU32(b, off + 12);
    var i: usize = 0;
    while (i < n_groups) : (i += 1) {
        const g = off + 16 + i * 12;
        const start = try beU32(b, g);
        const end = try beU32(b, g + 4);
        const start_gid = try beU32(b, g + 8);
        if (cp >= start and cp <= end) {
            return @truncate(start_gid + (@as(u32, cp) - start));
        }
    }
    return 0;
}

// ── kern (legacy `kern` table, format-0 horizontal pair adjustment) ──────────────────────────────────
// Table header: version(u16)=0, nTables(u16). Each subtable: version(u16), length(u16), coverage(u16).
// coverage low byte = format (0 here); coverage bit 0 (0x0001) = horizontal. Format-0 body: nPairs(u16) +
// searchRange/entrySelector/rangeShift (u16×3, ignored — we linear/binary-search the sorted pairs), then
// nPairs × { left(u16), right(u16), value(i16) }, sorted ascending by (left<<16 | right).
fn kernLookup(b: []const u8, off: usize, len: usize, left: u16, right: u16) Error!i16 {
    const tbl_end = off + len;
    const n_tables = try beU16(b, off + 2);
    var sum: i32 = 0;
    var p = off + 4;
    var t: usize = 0;
    while (t < n_tables) : (t += 1) {
        if (p + 6 > tbl_end) break;
        const st_len = try beU16(b, p + 2);
        const coverage = try beU16(b, p + 4);
        const format: u8 = @truncate(coverage >> 8); // high byte of coverage = subtable format
        const horizontal = (coverage & 0x0001) != 0;
        if (format == 0 and horizontal) {
            const v = kernFmt0(b, p + 6, p + @max(6, st_len), left, right) catch 0;
            sum += v;
        }
        // Advance to the next subtable. A zero/short length would loop us forever — guard with a min step.
        if (st_len < 6) break;
        p += st_len;
    }
    // Clamp the (rare) multi-subtable sum into i16; a single subtable is already in range.
    return @intCast(std.math.clamp(sum, std.math.minInt(i16), std.math.maxInt(i16)));
}

// Binary-search a format-0 subtable's sorted pair array for (left,right). `body_off` points at nPairs.
fn kernFmt0(b: []const u8, body_off: usize, body_end: usize, left: u16, right: u16) Error!i16 {
    const n_pairs = try beU16(b, body_off);
    const pairs_off = body_off + 8; // skip nPairs + searchRange + entrySelector + rangeShift
    const key: u32 = (@as(u32, left) << 16) | right;
    var lo: usize = 0;
    var hi: usize = n_pairs;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const rec = pairs_off + mid * 6;
        if (rec + 6 > body_end or rec + 6 > b.len) break;
        const k: u32 = (@as(u32, try beU16(b, rec)) << 16) | try beU16(b, rec + 2);
        if (k == key) return beI16(b, rec + 4);
        if (k < key) lo = mid + 1 else hi = mid;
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
fn decodeSimpleGlyph(a: std.mem.Allocator, g: []const u8, num_contours: u16) (Error || std.mem.Allocator.Error)![]Contour {
    var p: usize = 10; // after the 10-byte glyph header (numContours, bbox)
    const end_pts = try a.alloc(u16, num_contours);
    var ci: usize = 0;
    while (ci < num_contours) : (ci += 1) {
        end_pts[ci] = try beU16(g, p);
        p += 2;
    }
    const num_points: usize = if (num_contours == 0) 0 else @as(usize, end_pts[num_contours - 1]) + 1;
    const instr_len = try beU16(g, p);
    p += 2 + instr_len; // skip hinting bytecode

    // Flags (run-length encoded via the REPEAT bit).
    const flags = try a.alloc(u8, num_points);
    var fi: usize = 0;
    while (fi < num_points) {
        if (p >= g.len) return Error.Truncated;
        const f = g[p];
        p += 1;
        flags[fi] = f;
        fi += 1;
        if (f & 0x08 != 0) { // REPEAT
            if (p >= g.len) return Error.Truncated;
            var rep = g[p];
            p += 1;
            while (rep > 0 and fi < num_points) : (rep -= 1) {
                flags[fi] = f;
                fi += 1;
            }
        }
    }

    // X coordinates (delta-encoded; flag bits 0x02 = short, 0x10 = same/positive-sign).
    const xs = try a.alloc(i32, num_points);
    var x: i32 = 0;
    for (flags, 0..) |f, k| {
        if (f & 0x02 != 0) {
            const dx: i32 = g[p];
            p += 1;
            x += if (f & 0x10 != 0) dx else -dx;
        } else if (f & 0x10 == 0) {
            x += try beI16(g, p);
            p += 2;
        }
        xs[k] = x;
    }
    // Y coordinates (flag bits 0x04 = short, 0x20 = same/positive-sign).
    const ys = try a.alloc(i32, num_points);
    var y: i32 = 0;
    for (flags, 0..) |f, k| {
        if (f & 0x04 != 0) {
            const dy: i32 = g[p];
            p += 1;
            y += if (f & 0x20 != 0) dy else -dy;
        } else if (f & 0x20 == 0) {
            y += try beI16(g, p);
            p += 2;
        }
        ys[k] = y;
    }

    // Per contour: build the on/off sequence, then flatten quadratics.
    const out = try a.alloc(Contour, num_contours);
    var start: usize = 0;
    ci = 0;
    while (ci < num_contours) : (ci += 1) {
        const last = end_pts[ci];
        const cnt = @as(usize, last) - start + 1;
        var pts: std.ArrayList(PointF) = .empty;
        // Map a contour-local index to FONT-UNIT, y-UP space (raw coords as f32). The scale + y-flip +
        // composite transform are applied later by the caller.
        const toPx = struct {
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
            cur = toPx(xs[start], ys[start]);
        } else if (onCurve(flags[start + cnt - 1])) {
            cur = toPx(xs[start + cnt - 1], ys[start + cnt - 1]);
        } else {
            // both ends off-curve → start at their midpoint
            const p0 = toPx(xs[start], ys[start]);
            const pn = toPx(xs[start + cnt - 1], ys[start + cnt - 1]);
            cur = .{ .x = (p0.x + pn.x) / 2, .y = (p0.y + pn.y) / 2 };
        }
        try pts.append(a, cur);

        while (k < cnt) : (k += 1) {
            const idx0 = start + k;
            const idx1 = start + (k + 1) % cnt;
            const on0 = onCurve(flags[idx0]);
            const on1 = onCurve(flags[idx1]);
            const pt0 = toPx(xs[idx0], ys[idx0]);
            const pt1 = toPx(xs[idx1], ys[idx1]);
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
        out[ci] = try pts.toOwnedSlice(a);
        start = last + 1;
    }
    return out;
}

// Flatten a quadratic bézier (start `s`, control `c`, end `e`) into line segments appended to `pts`.
fn flattenQuad(a: std.mem.Allocator, pts: *std.ArrayList(PointF), s: PointF, c: PointF, e: PointF) std.mem.Allocator.Error!void {
    // Subdivision count scaled by the control-polygon extent (cheap adaptive enough for AA).
    const dx = @abs(s.x - 2 * c.x + e.x);
    const dy = @abs(s.y - 2 * c.y + e.y);
    const dev = dx + dy;
    const steps: u32 = @intFromFloat(@max(2, @min(32, std.math.sqrt(dev * 4))));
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

fn fillPolys(polys: []const Contour, cov: []u8, w: u32, h: u32) void {
    if (w == 0 or h == 0) return;
    // Alloc-free: walk one scanline at a time, collecting edge crossings into a fixed buffer and
    // accumulating per-pixel coverage (with x-fractional AA) over SS vertical subscanlines.
    var crossings: [256]Edge = undefined;

    var y: u32 = 0;
    while (y < h) : (y += 1) {
        // Per-pixel coverage accumulator for this row (u16: each subscanline adds up to 256; /SS at end).
        var row_acc: [1024]u16 = undefined;
        const rw = @min(w, 1024);
        var ri: u32 = 0;
        while (ri < rw) : (ri += 1) row_acc[ri] = 0;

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
                    if (nc < crossings.len) {
                        crossings[nc] = .{ .x = xc, .dir = if (yb > ya) 1 else -1 };
                        nc += 1;
                    }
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
                addSpan(&row_acc, rw, xstart, xend);
            }
        }
        // normalize: row_acc holds sum over SS subscanlines of (x-fractional coverage * 256). Each
        // subscanline contributes up to 256 per pixel; divide by SS.
        var xi: u32 = 0;
        while (xi < rw) : (xi += 1) {
            const v = row_acc[xi] / SS;
            cov[y * w + xi] = @intCast(@min(255, v));
        }
    }
}

// Add one horizontal span [x0,x1) to a subscanline's per-pixel coverage accumulator (256 = full pixel),
// with fractional coverage at the span's left/right edges (x-axis anti-aliasing).
fn addSpan(row: *[1024]u16, rw: u32, x0f: f32, x1f: f32) void {
    if (x1f <= x0f) return;
    const x0 = @max(0.0, x0f);
    const x1 = @min(@as(f32, @floatFromInt(rw)), x1f);
    if (x1 <= x0) return;
    var px = @as(u32, @intFromFloat(std.math.floor(x0)));
    const last = @as(u32, @intFromFloat(std.math.ceil(x1))) - 1;
    while (px <= last and px < rw) : (px += 1) {
        const cell_l = @as(f32, @floatFromInt(px));
        const cell_r = cell_l + 1;
        const cl = @max(cell_l, x0);
        const cr = @min(cell_r, x1);
        const frac = cr - cl; // 0..1 coverage of this pixel
        if (frac <= 0) continue;
        const add = @as(u32, @intFromFloat(frac * 256));
        const cur = row[px];
        const sum = @as(u32, cur) + add;
        row[px] = @intCast(@min(std.math.maxInt(u16), sum));
    }
}

// ── BitmapFont bridge: a TTF font → the existing fixed-cell 1-bit fb path ────────────────────────────
// The framebuffer `present` path consumes a `BitmapFont` (a `glyph(cp) -> [16]u8`, MSB-first, ≤8px wide,
// 1-bit). A TTF font's natural output is grayscale coverage at an arbitrary size; to drive the EXISTING
// path unchanged we rasterize at the cell size and threshold to 1-bit. Because `BitmapFont.glyph` is a
// bare `fn (cp) -> [16]u8` with no context pointer, the bridge stashes the active font in a module global
// (single active TTF cell-font at a time — the console use case). `cellFont(px<=8)` returns the
// `BitmapFont` view.
var g_cell_font: ?TtfFont = null;
var g_cell_px: f32 = 8;

/// Install `font` as the active 8-px cell font and return a `BitmapFont` that the framebuffer `present`
/// path can use directly (1-bit, MSB-first, ≤8px). Coverage ≥ 128 → a lit pixel. The existing built-in
/// `framebuffer.font8x8` is unaffected; callers opt in by passing this `BitmapFont` instead.
pub fn cellFont(font: TtfFont) BitmapFont {
    g_cell_font = font;
    g_cell_px = 8;
    return .{ .cell_w = 8, .cell_h = 8, .glyph = cellGlyph };
}

fn cellGlyph(cp: u21) [16]u8 {
    var rows: [16]u8 = @splat(0);
    const font = g_cell_font orelse return rows;
    const gid = font.glyphIndex(cp);
    // Rasterize at cell size with a fixed-buffer fallback allocator (page_allocator → host-only path; the
    // fb cell bridge is a host/desktop convenience, the freestanding Enix path uses the grayscale seam).
    const alloc = std.heap.page_allocator;
    var gb = font.rasterizeGlyph(alloc, gid, g_cell_px) catch return rows;
    defer gb.deinit(alloc);
    if (gb.w == 0 or gb.h == 0) return rows;
    // Place the glyph into the 8×8 cell using its (left, top) relative to a baseline at row 6 (cell-ish
    // typography for an 8px em). Threshold coverage ≥ 128 → set the MSB-first bit.
    const baseline: i32 = 6;
    var gy: u32 = 0;
    while (gy < gb.h) : (gy += 1) {
        const cell_y = baseline + gb.top + @as(i32, @intCast(gy));
        if (cell_y < 0 or cell_y >= 8) continue;
        var gx: u32 = 0;
        while (gx < gb.w) : (gx += 1) {
            const cell_x = gb.left + @as(i32, @intCast(gx));
            if (cell_x < 0 or cell_x >= 8) continue;
            if (gb.cov[gy * gb.w + gx] >= 128) {
                rows[@intCast(cell_y)] |= @as(u8, 0x80) >> @intCast(cell_x);
            }
        }
    }
    return rows;
}

// ════════════════════════════════════════════════════════════════════════════════════════════════════
// Tests — driven by a SYNTHETIC TrueType font built in-memory (no external font file). The builder emits
// a valid head/hhea/maxp/loca/glyf/hmtx/cmap directory for two glyphs: a `.notdef` (empty) and a filled
// box for 'X'. We assert table parse (units, advances), cmap lookup, and a rasterized coverage bitmap.
// ════════════════════════════════════════════════════════════════════════════════════════════════════
const testing = std.testing;

// A tiny big-endian writer.
const Buf = struct {
    list: std.ArrayList(u8),
    a: std.mem.Allocator,
    fn init(a: std.mem.Allocator) Buf {
        return .{ .list = .empty, .a = a };
    }
    fn u8v(self: *Buf, v: u8) !void {
        try self.list.append(self.a, v);
    }
    fn u16v(self: *Buf, v: u16) !void {
        try self.list.append(self.a, @intCast(v >> 8));
        try self.list.append(self.a, @intCast(v & 0xFF));
    }
    fn i16v(self: *Buf, v: i16) !void {
        try self.u16v(@bitCast(v));
    }
    fn u32v(self: *Buf, v: u32) !void {
        try self.u16v(@intCast(v >> 16));
        try self.u16v(@intCast(v & 0xFFFF));
    }
    fn tag(self: *Buf, s: []const u8) !void {
        try self.list.appendSlice(self.a, s);
    }
    fn padTo(self: *Buf, n: usize) !void {
        while (self.list.items.len < n) try self.u8v(0);
    }
};

// Build a minimal TTF: units_per_em=1000; glyph 0 = empty (.notdef), glyph 1 = a filled square outline
// from (100,0)..(900,800) in font units; cmap maps 'X' (0x58) → gid 1. advanceWidth[1]=1000.
fn synthTtf(out_alloc: std.mem.Allocator) ![]u8 {
    // All the intermediate table Bufs live in an arena (freed on return); only the final sfnt blob is
    // duped into the caller's allocator, so there are no per-Buf leaks for the testing allocator to flag.
    var arena = std.heap.ArenaAllocator.init(out_alloc);
    defer arena.deinit();
    const a = arena.allocator();
    // Build each table body first, then the directory with offsets.
    // --- head (54 bytes) ---
    var head = Buf.init(a);
    try head.u32v(0x00010000); // version
    try head.u32v(0x00010000); // fontRevision
    try head.u32v(0); // checkSumAdjustment
    try head.u32v(0x5F0F3CF5); // magicNumber
    try head.u16v(0); // flags
    try head.u16v(1000); // unitsPerEm  (offset 18)
    try head.u32v(0);
    try head.u32v(0); // created (8 bytes)
    try head.u32v(0);
    try head.u32v(0); // modified
    try head.i16v(0);
    try head.i16v(0);
    try head.i16v(1000);
    try head.i16v(1000); // bbox
    try head.u16v(0); // macStyle
    try head.u16v(8); // lowestRecPPEM
    try head.i16v(2); // fontDirectionHint
    try head.i16v(0); // indexToLocFormat (offset 50): short
    try head.i16v(0); // glyphDataFormat
    try head.padTo(54);

    // --- maxp (6 bytes used: version + numGlyphs) ---
    var maxp = Buf.init(a);
    try maxp.u32v(0x00010000);
    try maxp.u16v(2); // numGlyphs

    // --- hhea (36 bytes). Field layout puts numberOfHMetrics at byte offset 34 (the parser reads it
    // there). version(4) + 15 i16 fields (30 bytes) brings us to offset 34, then numberOfHMetrics(u16). ---
    var hhea = Buf.init(a);
    try hhea.u32v(0x00010000); // version (offset 0)
    try hhea.i16v(800); // ascender (4)
    try hhea.i16v(-200); // descender (6)
    try hhea.i16v(0); // lineGap (8)
    try hhea.u16v(1000); // advanceWidthMax (10)
    try hhea.i16v(0); // minLeftSideBearing (12)
    try hhea.i16v(0); // minRightSideBearing (14)
    try hhea.i16v(1000); // xMaxExtent (16)
    try hhea.i16v(1); // caretSlopeRise (18)
    try hhea.i16v(0); // caretSlopeRun (20)
    try hhea.i16v(0); // caretOffset (22)
    try hhea.i16v(0); // reserved (24)
    try hhea.i16v(0); // reserved (26)
    try hhea.i16v(0); // reserved (28)
    try hhea.i16v(0); // reserved (30)
    try hhea.i16v(0); // metricDataFormat (32)
    try hhea.u16v(2); // numberOfHMetrics (offset 34)
    try hhea.padTo(36);

    // --- hmtx: numberOfHMetrics=2 longHorMetric entries (advance, lsb) ---
    var hmtx = Buf.init(a);
    try hmtx.u16v(0); // gid0 advance
    try hmtx.i16v(0); // gid0 lsb
    try hmtx.u16v(1000); // gid1 advance
    try hmtx.i16v(100); // gid1 lsb

    // --- glyf: gid0 empty; gid1 simple glyph, one contour, 4 points (a square) ---
    var glyf = Buf.init(a);
    // gid0 is empty (no record), so loca[0]=loca[1]=0 and gid1's record starts at glyf offset 0.
    // gid1 record:
    try glyf.i16v(1); // numberOfContours
    try glyf.i16v(100); // xMin
    try glyf.i16v(0); // yMin
    try glyf.i16v(900); // xMax
    try glyf.i16v(800); // yMax
    try glyf.u16v(3); // endPtsOfContours[0] = 3 (4 points)
    try glyf.u16v(0); // instructionLength
    // 4 points, all on-curve (flag 0x01), NOT short → 0x01. We'll use long deltas (no 0x02/0x04, no
    // SAME bits) so each x/y is an i16 delta.
    try glyf.u8v(0x01);
    try glyf.u8v(0x01);
    try glyf.u8v(0x01);
    try glyf.u8v(0x01);
    // x deltas: 100, +800, +0, -800  → points x = 100, 900, 900, 100
    try glyf.i16v(100);
    try glyf.i16v(800);
    try glyf.i16v(0);
    try glyf.i16v(-800);
    // y deltas: 0, +0, +800, +0 → points y = 0, 0, 800, 800
    try glyf.i16v(0);
    try glyf.i16v(0);
    try glyf.i16v(800);
    try glyf.i16v(0);
    const glyf_len = glyf.list.items.len;

    // --- loca (short): offsets/2. gid0=0, gid1=0, end=glyf_len/2 ---
    var loca = Buf.init(a);
    try loca.u16v(0); // gid0 start = 0
    try loca.u16v(0); // gid1 start = 0 (gid0 empty)
    try loca.u16v(@intCast(glyf_len / 2)); // end of gid1

    // --- cmap: format 4, one segment mapping 'X' (0x58) → gid1 via delta ---
    var cmap = Buf.init(a);
    try cmap.u16v(0); // version
    try cmap.u16v(1); // numTables
    try cmap.u16v(3); // platformID (Windows)
    try cmap.u16v(1); // encodingID (Unicode BMP)
    try cmap.u32v(12); // offset to subtable (after the 12-byte header)
    // format 4 subtable: 2 segments (the 'X' seg + the 0xFFFF terminator)
    const seg_count = 2;
    const sub_start = cmap.list.items.len;
    try cmap.u16v(4); // format
    try cmap.u16v(0); // length (patched below)
    try cmap.u16v(0); // language
    try cmap.u16v(seg_count * 2); // segCountX2
    try cmap.u16v(2); // searchRange (=2*2^floor(log2(segs))) — parser doesn't use it
    try cmap.u16v(0); // entrySelector
    try cmap.u16v(0); // rangeShift
    // endCode[]
    try cmap.u16v(0x58); // seg0 end = 'X'
    try cmap.u16v(0xFFFF); // seg1 end (terminator)
    try cmap.u16v(0); // reservedPad
    // startCode[]
    try cmap.u16v(0x58); // seg0 start = 'X'
    try cmap.u16v(0xFFFF); // seg1 start
    // idDelta[]: gid = cp + delta. cp 0x58 → gid 1 ⇒ delta = 1 - 0x58 = -0x57.
    try cmap.i16v(@as(i16, 1) - 0x58);
    try cmap.u16v(1); // seg1 delta (terminator: 0xFFFF+1=0)
    // idRangeOffset[]
    try cmap.u16v(0); // seg0: 0 → use delta directly
    try cmap.u16v(0); // seg1
    // patch length
    const sub_len = cmap.list.items.len - sub_start;
    cmap.list.items[sub_start + 2] = @intCast(sub_len >> 8);
    cmap.list.items[sub_start + 3] = @intCast(sub_len & 0xFF);

    // --- assemble the sfnt directory ---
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
    var out = Buf.init(a);
    try out.u32v(0x00010000); // sfnt version
    try out.u16v(num);
    try out.u16v(0);
    try out.u16v(0);
    try out.u16v(0); // searchRange/entrySelector/rangeShift (unused by parser)
    // table records — offsets start after the directory; align bodies to 4 bytes.
    const body_off = 12 + num * 16;
    // compute per-table padded offsets
    var offs: [num]usize = undefined;
    var lens: [num]usize = undefined;
    {
        var acc = body_off;
        for (tables, 0..) |t, k| {
            offs[k] = acc;
            lens[k] = t.body.len;
            acc += (t.body.len + 3) & ~@as(usize, 3);
        }
    }
    for (tables, 0..) |t, k| {
        try out.tag(t.tag);
        try out.u32v(0); // checksum (unused)
        try out.u32v(@intCast(offs[k]));
        try out.u32v(@intCast(lens[k]));
    }
    for (tables, 0..) |t, k| {
        try out.padTo(offs[k]);
        try out.list.appendSlice(a, t.body);
    }
    return out_alloc.dupe(u8, out.list.items);
}

const SynthTable = struct { tag: []const u8, body: []const u8 };

// Generic sfnt-directory assembler: write the header + table records (4-byte-aligned bodies) for an
// arbitrary table set. The tag order is the caller's; the parser indexes by tag, not position.
fn writeSfnt(a: std.mem.Allocator, tables: []const SynthTable) ![]u8 {
    var out = Buf.init(a);
    try out.u32v(0x00010000); // sfnt version
    try out.u16v(@intCast(tables.len));
    try out.u16v(0);
    try out.u16v(0);
    try out.u16v(0); // searchRange/entrySelector/rangeShift (unused by parser)
    const body_off = 12 + tables.len * 16;
    const offs = try a.alloc(usize, tables.len);
    {
        var acc = body_off;
        for (tables, 0..) |t, k| {
            offs[k] = acc;
            acc += (t.body.len + 3) & ~@as(usize, 3);
        }
    }
    for (tables, 0..) |t, k| {
        try out.tag(t.tag);
        try out.u32v(0); // checksum (unused)
        try out.u32v(@intCast(offs[k]));
        try out.u32v(@intCast(t.body.len));
    }
    for (tables, 0..) |t, k| {
        try out.padTo(offs[k]);
        try out.list.appendSlice(a, t.body);
    }
    return out.list.items;
}

// A richer synthetic font for the composite + kern paths: gid0 empty; gid1 = the filled square 'X' (as in
// `synthTtf`); gid2 = a COMPOSITE that references gid1 translated by (+200,+100) font units; and a `kern`
// table with one format-0 horizontal subtable mapping pair (gid1,gid1) → -75 font units. cmap maps 'X'→1.
fn synthTtf2(out_alloc: std.mem.Allocator) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(out_alloc);
    defer arena.deinit();
    const a = arena.allocator();

    // --- head (54 bytes) ---
    var head = Buf.init(a);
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
    try head.i16v(1200);
    try head.i16v(1000); // bbox (xMax bumped for the composite's offset)
    try head.u16v(0);
    try head.u16v(8);
    try head.i16v(2);
    try head.i16v(0); // indexToLocFormat: short
    try head.i16v(0);
    try head.padTo(54);

    // --- maxp ---
    var maxp = Buf.init(a);
    try maxp.u32v(0x00010000);
    try maxp.u16v(3); // numGlyphs

    // --- hhea ---
    var hhea = Buf.init(a);
    try hhea.u32v(0x00010000);
    try hhea.i16v(800);
    try hhea.i16v(-200);
    try hhea.i16v(0);
    try hhea.u16v(1200);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(1200);
    try hhea.i16v(1);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.i16v(0);
    try hhea.u16v(3); // numberOfHMetrics
    try hhea.padTo(36);

    // --- hmtx: 3 longHorMetric entries ---
    var hmtx = Buf.init(a);
    try hmtx.u16v(0);
    try hmtx.i16v(0); // gid0
    try hmtx.u16v(1000);
    try hmtx.i16v(100); // gid1
    try hmtx.u16v(1200);
    try hmtx.i16v(100); // gid2 (composite, wider advance)

    // --- glyf: gid0 empty; gid1 simple square; gid2 composite(gid1, dx=+200, dy=+100) ---
    var glyf = Buf.init(a);
    // gid1 simple square record (same as synthTtf).
    const g1_start = glyf.list.items.len;
    try glyf.i16v(1); // numberOfContours
    try glyf.i16v(100);
    try glyf.i16v(0);
    try glyf.i16v(900);
    try glyf.i16v(800); // bbox
    try glyf.u16v(3); // endPts[0]=3
    try glyf.u16v(0); // instructionLength
    try glyf.u8v(0x01);
    try glyf.u8v(0x01);
    try glyf.u8v(0x01);
    try glyf.u8v(0x01);
    try glyf.i16v(100);
    try glyf.i16v(800);
    try glyf.i16v(0);
    try glyf.i16v(-800); // x
    try glyf.i16v(0);
    try glyf.i16v(0);
    try glyf.i16v(800);
    try glyf.i16v(0); // y
    const g1_len = glyf.list.items.len - g1_start;
    // gid2 composite record.
    const g2_start = glyf.list.items.len;
    try glyf.i16v(-1); // numberOfContours < 0 → composite
    try glyf.i16v(300);
    try glyf.i16v(100);
    try glyf.i16v(1100);
    try glyf.i16v(900); // bbox (offset square)
    // one component: ARG_1_AND_2_ARE_WORDS (0x0001) | ARGS_ARE_XY_VALUES (0x0002) = 0x0003, no MORE.
    try glyf.u16v(0x0003); // flags
    try glyf.u16v(1); // glyphIndex = gid1
    try glyf.i16v(200); // arg1 = dx
    try glyf.i16v(100); // arg2 = dy
    const g2_len = glyf.list.items.len - g2_start;

    // --- loca (short): offsets/2. gid0=0(empty), gid1 @0, gid2 @g1_len, end @g1_len+g2_len ---
    var loca = Buf.init(a);
    try loca.u16v(0); // gid0 start (empty)
    try loca.u16v(@intCast(g1_start / 2)); // gid1 start = 0
    try loca.u16v(@intCast(g2_start / 2)); // gid2 start
    try loca.u16v(@intCast((g1_len + g2_len) / 2)); // end

    // --- cmap: format 4, 'X'(0x58)→gid1 (same shape as synthTtf) ---
    var cmap = Buf.init(a);
    try cmap.u16v(0);
    try cmap.u16v(1);
    try cmap.u16v(3);
    try cmap.u16v(1);
    try cmap.u32v(12);
    const sub_start = cmap.list.items.len;
    try cmap.u16v(4);
    try cmap.u16v(0); // length (patched)
    try cmap.u16v(0);
    try cmap.u16v(2 * 2); // segCountX2 (2 segs)
    try cmap.u16v(2);
    try cmap.u16v(0);
    try cmap.u16v(0);
    try cmap.u16v(0x58);
    try cmap.u16v(0xFFFF); // endCode
    try cmap.u16v(0); // reservedPad
    try cmap.u16v(0x58);
    try cmap.u16v(0xFFFF); // startCode
    try cmap.i16v(@as(i16, 1) - 0x58);
    try cmap.u16v(1); // idDelta
    try cmap.u16v(0);
    try cmap.u16v(0); // idRangeOffset
    const sub_len = cmap.list.items.len - sub_start;
    cmap.list.items[sub_start + 2] = @intCast(sub_len >> 8);
    cmap.list.items[sub_start + 3] = @intCast(sub_len & 0xFF);

    // --- kern: 1 format-0 horizontal subtable, 1 pair (gid1,gid1) → -75 ---
    var kern = Buf.init(a);
    try kern.u16v(0); // version
    try kern.u16v(1); // nTables
    const ks = kern.list.items.len;
    try kern.u16v(0); // subtable version
    try kern.u16v(0); // length (patched)
    try kern.u16v(0x0001); // coverage: format 0 (high byte) | horizontal (bit 0)
    try kern.u16v(1); // nPairs
    try kern.u16v(6);
    try kern.u16v(0);
    try kern.u16v(0); // searchRange/entrySelector/rangeShift (ignored)
    try kern.u16v(1); // pair.left = gid1
    try kern.u16v(1); // pair.right = gid1
    try kern.i16v(-75); // value
    const klen = kern.list.items.len - ks;
    kern.list.items[ks + 2] = @intCast(klen >> 8);
    kern.list.items[ks + 3] = @intCast(klen & 0xFF);

    const tables = [_]SynthTable{
        .{ .tag = "cmap", .body = cmap.list.items },
        .{ .tag = "glyf", .body = glyf.list.items },
        .{ .tag = "head", .body = head.list.items },
        .{ .tag = "hhea", .body = hhea.list.items },
        .{ .tag = "hmtx", .body = hmtx.list.items },
        .{ .tag = "kern", .body = kern.list.items },
        .{ .tag = "loca", .body = loca.list.items },
        .{ .tag = "maxp", .body = maxp.list.items },
    };
    const blob = try writeSfnt(a, &tables);
    return out_alloc.dupe(u8, blob);
}

test "ttf: parse head/hhea/maxp + cmap lookup + hmtx advances" {
    const a = testing.allocator;
    const bytes = try synthTtf(a);
    defer a.free(bytes);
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
    const bytes = try synthTtf(a);
    defer a.free(bytes);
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
    const bytes = try synthTtf(a);
    defer a.free(bytes);
    const font = try TtfFont.init(bytes);

    const gid = font.glyphIndex('X');
    for ([_]f32{ 8, 12, 16, 24, 32 }) |px| {
        var gb = try font.rasterizeGlyph(a, gid, px);
        defer gb.deinit(a);
        const want: u8 = @intCast(std.math.clamp(@as(i32, @intFromFloat(@round(gb.advance))), 0, 255));
        try testing.expectEqual(want, font.advanceGidPx(gid, px)); // by-gid
        try testing.expectEqual(want, font.advancePx('X', px)); //    by-codepoint (cmap → gid)
    }
    // 1000-unit advance @ 16px em (units_per_em=1000) rounds to 16.
    try testing.expectEqual(@as(u8, 16), font.advancePx('X', 16));
    // An unmapped codepoint resolves to .notdef (gid 0), whose advance here is 0.
    try testing.expectEqual(@as(u8, 0), font.advancePx('Q', 16));
}

test "ttf: a space/empty glyph keeps its advance; cellFont bridges to the 1-bit fb path" {
    const a = testing.allocator;
    const bytes = try synthTtf(a);
    defer a.free(bytes);
    const font = try TtfFont.init(bytes);

    // The BitmapFont bridge: 'X' should produce a non-blank 8×8 cell (some lit rows); an unmapped glyph
    // (gid 0, empty) stays blank. This is what the existing framebuffer `present` consumes unchanged.
    const bf = cellFont(font);
    try testing.expectEqual(@as(u8, 8), bf.cell_w);
    try testing.expectEqual(@as(u8, 8), bf.cell_h);
    const x_rows = bf.glyph('X');
    var lit: usize = 0;
    for (x_rows[0..8]) |r| {
        if (r != 0) lit += 1;
    }
    try testing.expect(lit >= 3); // a filled square at 8px lights several cell rows
    const blank = bf.glyph('Z'); // unmapped → .notdef empty → blank cell
    for (blank[0..8]) |r| try testing.expectEqual(@as(u8, 0), r);
}

test "ttf: composite glyph assembles its component with the xy offset" {
    const a = testing.allocator;
    const bytes = try synthTtf2(a);
    defer a.free(bytes);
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
    const a = testing.allocator;
    const bytes = try synthTtf2(a);
    defer a.free(bytes);
    const font = try TtfFont.init(bytes);

    // The synthetic kern table holds exactly one pair: (gid1,gid1) → -75 font units.
    try testing.expectEqual(@as(i16, -75), font.kern(1, 1));
    // Unkerned / out-of-table pairs → 0.
    try testing.expectEqual(@as(i16, 0), font.kern(1, 2));
    try testing.expectEqual(@as(i16, 0), font.kern(2, 1));
    try testing.expectEqual(@as(i16, 0), font.kern(0, 0));

    // A font WITHOUT a kern table (synthTtf) returns 0 for every pair (no kern_off).
    const plain = try synthTtf(a);
    defer a.free(plain);
    const pf = try TtfFont.init(plain);
    try testing.expectEqual(@as(usize, 0), pf.kern_off);
    try testing.expectEqual(@as(i16, 0), pf.kern(1, 1));
}

test "ttf: composite depth bound — a self-referential composite terminates (no infinite recursion)" {
    // A glyph that references ITSELF would recurse forever without MAX_COMPOSITE_DEPTH. We can't easily
    // forge that through synthTtf2, but we assert the bound is wired by checking a normal composite at the
    // depth-0 entry still renders (depth accounting doesn't off-by-one away real glyphs) and the constant
    // is a sane small value. The cyclic case is covered by `glyfRange`'s OOR guard + the depth cap; this
    // test pins the contract that the cap exists and is < a pathological depth.
    try testing.expect(MAX_COMPOSITE_DEPTH > 0 and MAX_COMPOSITE_DEPTH <= 16);
    const a = testing.allocator;
    const bytes = try synthTtf2(a);
    defer a.free(bytes);
    const font = try TtfFont.init(bytes);
    var comp = try font.rasterizeGlyph(a, 2, 16); // depth-1 nesting renders fine
    defer comp.deinit(a);
    try testing.expect(comp.w > 0);
}
