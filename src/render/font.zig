//! prism.font — the embedded default proportional TTF + a size-keyed glyph-atlas cache.
//!
//! This is the drop-in asset half of the TTF-convergence (rendering-projections.md §2 "the TTF
//! convergence"): the `ttf` parser and `glyph_atlas` baker were host-tested against synthetic
//! fixtures with **no font on disk**; this module supplies the real asset (`prism.ttf`, embedded via
//! `@embedFile`) and the runtime entry points that turn it into a per-codepoint atlas the pixel
//! present path draws through (`PixelSurface.atlas` → `drawTextAtlas`).
//!
//! The embedded font is **Lato Regular** (SIL Open Font License 1.1 — see `prism.ttf.LICENSE.txt`),
//! a proportional, kerned sanserif covering ASCII + Latin-1 + part of Latin-Extended-A. Proportional
//! (i=8px, W=33px @32) with real kern pairs (A/V = −136 font units) — so the baked atlas exercises
//! the variable-advance + kern path end-to-end, not just uniform monospace advances.
//!
//! `AtlasCache` memoizes one `OwnedAtlas` per pixel size (a UI at 12/16/20px builds each once), with a
//! bounded capacity + LRU eviction. Keyed by `px_size` because a `GlyphAtlas` is baked at one size;
//! the per-codepoint mapping is internal to each atlas (`GlyphAtlas.lookup`, a binary search).

const std = @import("std");
const ttf = @import("ttf.zig");
const ga = @import("glyph_atlas.zig");

/// The embedded default font: Lato Regular, SIL OFL 1.1. See `prism.ttf.LICENSE.txt` (the license +
/// attribution travel with the bytes, per the OFL). Bundling/embedding is permitted; the font is not
/// sold by itself and "Lato" is a Reserved Font Name (a modified build must rename).
pub const embedded_ttf: []const u8 = @embedFile("prism.ttf");

/// The default rasterization size (pixels/em) for `defaultAtlas` / `AtlasCache` when unspecified.
pub const default_px_size: f32 = 16;

/// Parse the embedded font into a `TtfFont` (a lightweight table-offset view — no allocation, no
/// glyph rasterization; cheap enough to call per atlas build). Errors only if the embedded asset is
/// somehow malformed (a build-time invariant — the asset is fixed), which a host test guards.
pub fn embeddedFont() ttf.Error!ttf.TtfFont {
    return ttf.TtfFont.init(embedded_ttf);
}

/// Bake a per-codepoint glyph atlas from the embedded font at `px_size`, covering the default
/// codepoint set (ASCII + Latin-1 + Latin-Extended-A; glyphs the font lacks are skipped and fall back
/// at draw time). The returned `OwnedAtlas` owns its sheet/entries/kern-pairs — the caller must
/// `deinit` it. Prefer `AtlasCache` when more than one size (or repeated builds) are in play.
pub fn defaultAtlas(alloc: std.mem.Allocator, px_size: f32) (ttf.Error || std.mem.Allocator.Error)!ga.OwnedAtlas {
    const font = try embeddedFont();
    return ga.fromTtf(alloc, font, px_size, null);
}

/// A size-keyed cache of `OwnedAtlas` built from a single `TtfFont` (the embedded font by default).
/// `get(px_size)` returns a cached atlas on a hit, or builds + inserts one on a miss; when the cache is
/// full a miss evicts the least-recently-used atlas first. Keyed by the rounded integer pixel size —
/// the granularity a UI actually renders at. Single-threaded (the pixel present path is); a
/// multi-window renderer holds one cache per surface stack, not a shared global.
pub const AtlasCache = struct {
    const Entry = struct {
        /// Rounded pixel size — the cache key.
        size_key: u16,
        atlas: ga.OwnedAtlas,
        /// Monotonic clock stamp of the last `get` that touched this entry (LRU ordering).
        last_used: u64,
    };

    alloc: std.mem.Allocator,
    /// The source font every atlas is baked from. Defaults to the embedded font; `initWithFont`
    /// injects another (e.g. a test fixture). The bytes it views must outlive the cache.
    font: ttf.TtfFont,
    entries: std.ArrayList(Entry) = .empty,
    /// Max resident atlases; a miss past this evicts the LRU. Must be ≥ 1.
    capacity: usize,
    clock: u64 = 0,
    /// Observability counters (host-testable; free of any global registry — this is the prism library).
    hits: u64 = 0,
    misses: u64 = 0,
    evictions: u64 = 0,

    /// A cache over the embedded font with room for `capacity` distinct sizes (≥ 1).
    pub fn init(alloc: std.mem.Allocator, capacity: usize) ttf.Error!AtlasCache {
        return .{ .alloc = alloc, .font = try embeddedFont(), .capacity = @max(capacity, 1) };
    }

    /// A cache over an injected font (the `bytes` it views must outlive the cache).
    pub fn initWithFont(alloc: std.mem.Allocator, font: ttf.TtfFont, capacity: usize) AtlasCache {
        return .{ .alloc = alloc, .font = font, .capacity = @max(capacity, 1) };
    }

    pub fn deinit(self: *AtlasCache) void {
        for (self.entries.items) |*e| e.atlas.deinit();
        self.entries.deinit(self.alloc);
        self.* = undefined;
    }

    fn keyFor(px_size: f32) u16 {
        return @intCast(std.math.clamp(@as(i32, @intFromFloat(@round(px_size))), 1, std.math.maxInt(u16)));
    }

    /// Get the atlas for `px_size` (rounded to an integer key). Returns a stable pointer to the cached
    /// `GlyphAtlas` — valid until the entry is evicted or the cache is deinited. A hit updates the
    /// entry's LRU stamp; a miss builds it (evicting the LRU first if the cache is full).
    pub fn get(self: *AtlasCache, px_size: f32) (ttf.Error || std.mem.Allocator.Error)!*const ga.GlyphAtlas {
        const key = keyFor(px_size);
        self.clock += 1;
        for (self.entries.items) |*e| {
            if (e.size_key == key) {
                e.last_used = self.clock;
                self.hits += 1;
                return &e.atlas.atlas;
            }
        }
        // Miss: build a fresh atlas at this size.
        self.misses += 1;
        var owned = try ga.fromTtf(self.alloc, self.font, @floatFromInt(key), null);
        errdefer owned.deinit();
        if (self.entries.items.len >= self.capacity) self.evictLru();
        try self.entries.append(self.alloc, .{ .size_key = key, .atlas = owned, .last_used = self.clock });
        return &self.entries.items[self.entries.items.len - 1].atlas.atlas;
    }

    /// Evict the least-recently-used entry (the smallest `last_used`). Caller ensures non-empty.
    fn evictLru(self: *AtlasCache) void {
        var lru_idx: usize = 0;
        for (self.entries.items, 0..) |e, i| {
            if (e.last_used < self.entries.items[lru_idx].last_used) lru_idx = i;
        }
        self.entries.items[lru_idx].atlas.deinit();
        _ = self.entries.swapRemove(lru_idx);
        self.evictions += 1;
    }

    /// True iff an atlas for `px_size` is currently resident (does not touch LRU / counters).
    pub fn contains(self: *const AtlasCache, px_size: f32) bool {
        const key = keyFor(px_size);
        for (self.entries.items) |e| if (e.size_key == key) return true;
        return false;
    }
};

// ── Tests ───────────────────────────────────────────────────────────────────────────────────────

test "embeddedFont: the embedded prism.ttf parses and covers ASCII" {
    const font = try embeddedFont();
    // A real cmap: 'A' and 'W' map to non-.notdef glyphs.
    try std.testing.expect(font.glyphIndex('A') != 0);
    try std.testing.expect(font.glyphIndex('W') != 0);
    // Lato is proportional: 'W' advances strictly wider than 'i' at a legible size.
    try std.testing.expect(font.advancePx('W', 32) > font.advancePx('i', 32));
}

test "defaultAtlas: builds a per-codepoint atlas with proportional advances + real kern pairs" {
    const alloc = std.testing.allocator;
    var owned = try defaultAtlas(alloc, 16);
    defer owned.deinit();
    const atlas = &owned.atlas;
    // Codepoint→glyph mapping: known ASCII letters resolve to their own (non-fallback) entries.
    const eA = atlas.lookup('A');
    const eW = atlas.lookup('W');
    try std.testing.expectEqual(@as(u21, 'A'), eA.codepoint);
    try std.testing.expectEqual(@as(u21, 'W'), eW.codepoint);
    // Proportional: 'W' wider than 'i'; and a run of 'W' measures wider than a run of 'i'.
    try std.testing.expect(atlas.lookup('W').advance > atlas.lookup('i').advance);
    try std.testing.expect(atlas.measureText("WWWWW") > atlas.measureText("iiiii"));
    // The atlas baked real kern pairs (Lato has a kern table): at least one pair, and the classic
    // "AV" pair tightens (negative adjust) — proving the kern-bake wired the font's table through.
    try std.testing.expect(atlas.kern_pairs.len > 0);
    try std.testing.expect(atlas.kernAdjust('A', 'V') < 0);
    // measureText applies kerning: "AV" is narrower than the pure advance sum by the tightening.
    const av_kerned = atlas.measureText("AV");
    const av_sum = @as(u16, atlas.lookup('A').advance) + @as(u16, atlas.lookup('V').advance);
    try std.testing.expect(av_kerned < av_sum);
}

test "defaultAtlas: an uncovered codepoint falls back; codepoint lookup is exact for covered ones" {
    const alloc = std.testing.allocator;
    var owned = try defaultAtlas(alloc, 16);
    defer owned.deinit();
    const atlas = &owned.atlas;
    // A CJK codepoint Lato does not cover → the fallback entry (not an 'a' or a crash).
    const miss = atlas.lookup(0x4E2D); // '中'
    try std.testing.expect(miss.codepoint != 0x4E2D);
    // Exact hits for a spread of covered codepoints.
    for ("azAZ09!?~") |c| {
        const e = atlas.lookup(c);
        try std.testing.expectEqual(@as(u21, c), e.codepoint);
    }
}

test "AtlasCache: hit vs miss — same size is a hit, new size is a miss" {
    const alloc = std.testing.allocator;
    var cache = try AtlasCache.init(alloc, 4);
    defer cache.deinit();

    const a16 = try cache.get(16);
    try std.testing.expectEqual(@as(u64, 0), cache.hits);
    try std.testing.expectEqual(@as(u64, 1), cache.misses);

    const a16b = try cache.get(16); // same size → hit, same pointer (stable)
    try std.testing.expectEqual(@as(u64, 1), cache.hits);
    try std.testing.expectEqual(@as(u64, 1), cache.misses);
    try std.testing.expectEqual(a16, a16b);

    _ = try cache.get(20); // new size → miss
    try std.testing.expectEqual(@as(u64, 1), cache.hits);
    try std.testing.expectEqual(@as(u64, 2), cache.misses);
    try std.testing.expectEqual(@as(usize, 2), cache.entries.items.len);

    // Rounding: 15.6 and 16.0 share key 16 → a hit, not a third entry.
    _ = try cache.get(15.6);
    try std.testing.expectEqual(@as(u64, 2), cache.hits);
    try std.testing.expectEqual(@as(usize, 2), cache.entries.items.len);
}

test "AtlasCache: eviction is LRU and bounded by capacity" {
    const alloc = std.testing.allocator;
    var cache = try AtlasCache.init(alloc, 2);
    defer cache.deinit();

    _ = try cache.get(12); // [12]
    _ = try cache.get(16); // [12,16]
    _ = try cache.get(12); // touch 12 → 12 is now MRU, 16 is LRU
    try std.testing.expectEqual(@as(u64, 0), cache.evictions);

    _ = try cache.get(20); // full → evict LRU (16), insert 20 → [12,20]
    try std.testing.expectEqual(@as(u64, 1), cache.evictions);
    try std.testing.expectEqual(@as(usize, 2), cache.entries.items.len);
    try std.testing.expect(cache.contains(12)); // survived (was touched)
    try std.testing.expect(cache.contains(20));
    try std.testing.expect(!cache.contains(16)); // evicted

    // Re-fetching the evicted size is a fresh miss (and evicts the new LRU).
    const before = cache.misses;
    _ = try cache.get(16);
    try std.testing.expectEqual(before + 1, cache.misses);
    try std.testing.expectEqual(@as(u64, 2), cache.evictions);
}

// ── Golden rasterization tests (real embedded font, not the synthetic square fixture) ──────────────
//
// `ttf.zig`'s own rasterizer tests use a *synthetic* single-contour filled square — it proves the
// scanline fill paints SOMETHING, but a square has no inner counter-contour, so it never exercises
// the non-zero-winding cancellation a real letterform constantly needs (an 'o'/'e'/'a' is an outer
// contour + an inner hole wound the opposite way). These tests rasterize actual glyphs from the
// embedded Lato font at a fixed size (24px) and pin exact bitmap geometry + specific pixel spans —
// a real regression gate on the from-scratch parser + fill, not just "it produced some ink."
// Values below were captured by executing `rasterizeGlyph` against the real asset (not hand-derived
// geometry) — see the coverage/advance numbers; the rasterizer is unhinted + deterministic (no OS
// text stack, no font-hinting bytecode), so these are stable across runs on the same asset.

test "rasterizeGlyph (real font): 'i' is two DISJOINT contours — the dot and the stem, with an empty gap row between" {
    const a = std.testing.allocator;
    const font = try embeddedFont();
    const gid = font.glyphIndex('i');
    var gb = try font.rasterizeGlyph(a, gid, 24);
    defer gb.deinit(a);

    try std.testing.expectEqual(@as(u32, 6), gb.w);
    try std.testing.expectEqual(@as(u32, 20), gb.h);
    try std.testing.expectEqual(@as(i32, 0), gb.left);
    try std.testing.expectApproxEqAbs(@as(f32, 6.144), gb.advance, 0.01);

    // The dot (row y=2) is solid ink at its two center columns.
    try std.testing.expect(gb.cov[2 * gb.w + 2] >= 200);
    try std.testing.expect(gb.cov[2 * gb.w + 3] >= 200);
    // Row y=5 is the gap between dot and stem: entirely empty across the glyph's width.
    for (0..gb.w) |x| try std.testing.expectEqual(@as(u8, 0), gb.cov[5 * gb.w + x]);
    // The stem (row y=8, well below the gap) is solid ink at the SAME columns as the dot.
    try std.testing.expect(gb.cov[8 * gb.w + 2] >= 200);
    try std.testing.expect(gb.cov[8 * gb.w + 3] >= 200);
}

test "rasterizeGlyph (real font): 'l' is ONE contour — no gap row where 'i' has one" {
    const a = std.testing.allocator;
    const font = try embeddedFont();
    const gid = font.glyphIndex('l');
    var gb = try font.rasterizeGlyph(a, gid, 24);
    defer gb.deinit(a);

    try std.testing.expectEqual(@as(u32, 6), gb.w);
    try std.testing.expectEqual(@as(u32, 20), gb.h);
    try std.testing.expectApproxEqAbs(@as(f32, 6.144), gb.advance, 0.01);

    // Unlike 'i', row y=5 is INK, not a gap — 'l' is a single unbroken stem.
    try std.testing.expect(gb.cov[5 * gb.w + 2] >= 200);
    try std.testing.expect(gb.cov[5 * gb.w + 3] >= 200);
}

test "rasterizeGlyph (real font): 'H' crossbar is contiguous full-width ink; a row above it has a gap between the two stems" {
    const a = std.testing.allocator;
    const font = try embeddedFont();
    const gid = font.glyphIndex('H');
    var gb = try font.rasterizeGlyph(a, gid, 24);
    defer gb.deinit(a);

    try std.testing.expectEqual(@as(u32, 17), gb.w);
    try std.testing.expectEqual(@as(u32, 20), gb.h);
    try std.testing.expectApproxEqAbs(@as(f32, 18.144), gb.advance, 0.01);

    // Crossbar row (y=10): contiguous solid ink from the left stem to the right stem.
    for (1..15) |x| try std.testing.expect(gb.cov[10 * gb.w + x] >= 200);
    // Two rows above the crossbar (y=2): the two stems are still disjoint — the middle is empty.
    for (6..10) |x| try std.testing.expectEqual(@as(u8, 0), gb.cov[2 * gb.w + x]);
    try std.testing.expect(gb.cov[2 * gb.w + 1] >= 200); // left stem
    try std.testing.expect(gb.cov[2 * gb.w + 13] >= 200); // right stem
}

test "rasterizeGlyph (real font): 'o' has a HOLE at its center — non-zero winding cancels the inner counter-contour" {
    // The synthetic square fixture (ttf.zig) has no inner contour, so it can never catch a winding-
    // rule regression that fills counters solid. 'o' is a real two-contour glyph (outer ring +
    // inner counter, wound opposite) — its center pixel MUST be empty despite being surrounded by ink.
    const a = std.testing.allocator;
    const font = try embeddedFont();
    const gid = font.glyphIndex('o');
    var gb = try font.rasterizeGlyph(a, gid, 24);
    defer gb.deinit(a);

    try std.testing.expectEqual(@as(u32, 15), gb.w);
    try std.testing.expectEqual(@as(u32, 16), gb.h);
    try std.testing.expectApproxEqAbs(@as(f32, 13.344), gb.advance, 0.01);

    // Center of the bounding box: the counter (hole) — must be empty.
    try std.testing.expectEqual(@as(u8, 0), gb.cov[8 * gb.w + 7]);
    // The ring itself, left and right of the hole at the same row, is solid ink.
    try std.testing.expect(gb.cov[8 * gb.w + 2] >= 200);
    try std.testing.expect(gb.cov[8 * gb.w + 12] >= 200);
}

test "AtlasCache: capacity floored at 1; a single slot evicts on every distinct size" {
    const alloc = std.testing.allocator;
    var cache = try AtlasCache.init(alloc, 0); // floored to 1
    defer cache.deinit();
    _ = try cache.get(14);
    _ = try cache.get(18); // evicts 14
    try std.testing.expectEqual(@as(usize, 1), cache.entries.items.len);
    try std.testing.expectEqual(@as(u64, 1), cache.evictions);
    try std.testing.expect(cache.contains(18));
    try std.testing.expect(!cache.contains(14));
}
