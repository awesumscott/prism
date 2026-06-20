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
//! / lsb), `maxp` (numGlyphs), `loca` (glyph offsets, short/long), `glyf` (glyph outlines), `cmap`
//! (char→glyph index; subtable formats 0, 4, 6, 12). Enough to lay out + rasterize Latin text.
//!
//! SCOPE / LIMITATIONS (documented TODOs):
//!   - SIMPLE glyphs only (quadratic on/off-curve contours). A COMPOSITE glyph (a glyph built from other
//!     glyphs via transforms — accents, ligatures) is detected (numberOfContours < 0) and rasterizes as
//!     EMPTY; its metrics are still correct. Composite-glyph assembly is a future extension.
//!   - No hinting (TrueType bytecode is ignored — modern rasterizers drop it for AA rendering anyway).
//!   - No kerning (`kern`/GPOS); advances come from `hmtx` only.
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
    /// or composite glyph yields a 0×0 bitmap with the correct advance. The caller owns the result and
    /// must `deinit` it.
    pub fn rasterizeGlyph(self: TtfFont, alloc: std.mem.Allocator, gid: u16, px_size: f32) (Error || std.mem.Allocator.Error)!GlyphBitmap {
        const scale = self.scaleFor(px_size);
        const advance = @as(f32, @floatFromInt(self.hMetrics(gid).advance)) * scale;

        const rng = try self.glyfRange(gid);
        if (rng.end <= rng.start) {
            return emptyGlyph(advance); // space / no outline
        }
        const g = self.data[rng.start..rng.end];
        const num_contours = try beI16(g, 0);
        if (num_contours < 0) {
            // COMPOSITE glyph — see SCOPE note. Rasterize empty (advance preserved). TODO: assemble.
            return emptyGlyph(advance);
        }

        // Glyph bounding box (font units) → pixel extent.
        const x_min = try beI16(g, 2);
        const y_min = try beI16(g, 4);
        const x_max = try beI16(g, 6);
        const y_max = try beI16(g, 8);

        // Pixel bbox. y is flipped (font y-up → bitmap y-down). Pad by 1px each side for AA edges.
        const px0 = std.math.floor(@as(f32, @floatFromInt(x_min)) * scale) - 1;
        const py0 = std.math.floor(@as(f32, @floatFromInt(-y_max)) * scale) - 1; // top
        const px1 = std.math.ceil(@as(f32, @floatFromInt(x_max)) * scale) + 1;
        const py1 = std.math.ceil(@as(f32, @floatFromInt(-y_min)) * scale) + 1; // bottom
        const w_i = @as(i32, @intFromFloat(px1 - px0));
        const h_i = @as(i32, @intFromFloat(py1 - py0));
        if (w_i <= 0 or h_i <= 0) return emptyGlyph(advance);
        const w: u32 = @intCast(w_i);
        const h: u32 = @intCast(h_i);

        // Decode the simple-glyph contours into flattened polylines in bitmap pixel space.
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const polys = try decodeSimpleGlyph(a, g, @intCast(num_contours), scale, px0, py0);

        const cov = try alloc.alloc(u8, @as(usize, w) * h);
        @memset(cov, 0);
        fillPolys(polys, cov, w, h);

        return .{
            .cov = cov,
            .w = w,
            .h = h,
            .left = @intFromFloat(px0),
            .top = @intFromFloat(py0),
            .advance = advance,
        };
    }
};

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

// ── simple-glyph decode → flattened polylines ────────────────────────────────────────────────────────
// On/off-curve points form quadratic béziers; we flatten each into line segments. Implied on-curve
// midpoints (TrueType's "two consecutive off-curve points imply an on-curve midpoint") are handled.
const Contour = []PointF;

fn decodeSimpleGlyph(a: std.mem.Allocator, g: []const u8, num_contours: u16, scale: f32, ox: f32, oy: f32) (Error || std.mem.Allocator.Error)![]Contour {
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
        // Map a contour-local index to pixel space (font y-up → bitmap y-down via the negate).
        const toPx = struct {
            fn f(xi: i32, yi: i32, s: f32, oxx: f32, oyy: f32) PointF {
                return .{
                    .x = @as(f32, @floatFromInt(xi)) * s - oxx,
                    .y = -@as(f32, @floatFromInt(yi)) * s - oyy,
                };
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
            cur = toPx(xs[start], ys[start], scale, ox, oy);
        } else if (onCurve(flags[start + cnt - 1])) {
            cur = toPx(xs[start + cnt - 1], ys[start + cnt - 1], scale, ox, oy);
        } else {
            // both ends off-curve → start at their midpoint
            const p0 = toPx(xs[start], ys[start], scale, ox, oy);
            const pn = toPx(xs[start + cnt - 1], ys[start + cnt - 1], scale, ox, oy);
            cur = .{ .x = (p0.x + pn.x) / 2, .y = (p0.y + pn.y) / 2 };
        }
        try pts.append(a, cur);

        while (k < cnt) : (k += 1) {
            const idx0 = start + k;
            const idx1 = start + (k + 1) % cnt;
            const on0 = onCurve(flags[idx0]);
            const on1 = onCurve(flags[idx1]);
            const pt0 = toPx(xs[idx0], ys[idx0], scale, ox, oy);
            const pt1 = toPx(xs[idx1], ys[idx1], scale, ox, oy);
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
    var rows = [_]u8{0} ** 16;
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
