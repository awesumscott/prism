//! Unicode width + grapheme segmentation — THE SEAM. Everything downstream (Measure, render, the
//! ANSI diff) consumes grapheme *clusters* via `GraphemeIterator` and their column width via
//! `clusterWidth`/`charWidth`, never raw codepoints. That is the whole point of slice 5's text-measure
//! floor (`docs/design/semantic-ui.md`): the *representation* (a cell holds a cluster — see prism.zig)
//! is the expensive-to-retrofit decision; the *algorithm + data* behind this interface is swappable, so
//! we can grow it to full UAX-#29 / drop in a Unicode lib later WITHOUT touching the cell grid.
//!
//! ── UNICODE DATA: PROVENANCE + HOW TO RESYNC ─────────────────────────────────────────────────────
//! The range tables in the `data` block target **Unicode 15.1** and are derived from the UCD files:
//!     EastAsianWidth.txt        → Wide (W) + Fullwidth (F) ranges          → width 2  (`wide`)
//!     emoji-data.txt            → Emoji_Presentation=Yes                   → width 2  (folded into `wide`)
//!     DerivedCoreProperties.txt → Grapheme_Extend=Yes (Mn/Me + a few more) → width 0  (`zero`)
//! v1 is **hand-seeded for the common cases** (CJK/Kana/Hangul, fullwidth forms, emoji blocks, and the
//! Latin/Greek/Cyrillic/Hebrew/Arabic/Thai combining marks). To resync to a newer Unicode release, run
//!     tools/gen-unicode.py <path-to-UCD-dir>
//! which parses the three UCD files above and **regenerates the `data` block below** (it emits the same
//! sorted `[2]u21{lo,hi}` range arrays). The generator is the sync path; this file's public interface
//! (`charWidth`/`GraphemeIterator`/`displayWidth`) does not change when the tables are regenerated.

const std = @import("std");

pub const Cluster = struct {
    /// The cluster's UTF-8 bytes, sliced out of the source text (no allocation; valid for the source's
    /// lifetime). Callers that must outlive the source (the cell grid) copy these bytes inline.
    bytes: []const u8,
    /// Display columns the cluster occupies: 0 (lone combining mark), 1 (normal), or 2 (wide/emoji/flag).
    width: u2,
};

// ── ZWJ / regional-indicator / variation-selector code points referenced by the segmenter ──────────
const ZWJ: u21 = 0x200D;
const RI_LO: u21 = 0x1F1E6; // regional indicator A
const RI_HI: u21 = 0x1F1FF; // regional indicator Z

/// Display width of a single code point in cells (the wcwidth shape: 0 / 1 / 2). This is the
/// table-driven half; `clusterWidth` composes it over a whole grapheme.
pub fn charWidth(cp: u21) u2 {
    if (cp == 0) return 0;
    if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0)) return 0; // C0/C1 controls don't advance columns
    if (inRanges(cp, &data.zero)) return 0;
    if (inRanges(cp, &data.wide)) return 2;
    return 1;
}

fn isZeroWidth(cp: u21) bool {
    return cp != 0 and (cp < 0x20 or (cp >= 0x7f and cp < 0xa0) or inRanges(cp, &data.zero));
}
fn isRegionalIndicator(cp: u21) bool {
    return cp >= RI_LO and cp <= RI_HI;
}

/// Iterate the grapheme clusters of a UTF-8 string. v1 segmentation is UAX-#29-*flavoured*, not the
/// full state machine: a base code point absorbs (a) following Grapheme_Extend marks + variation
/// selectors (width 0), (b) ZWJ + the code point it joins (emoji ZWJ sequences → one cluster), and (c)
/// a regional-indicator *pair* (a flag → one width-2 cluster). The complete UAX-#29 break table is the
/// generator/lib upgrade behind this same `next()` interface.
pub const GraphemeIterator = struct {
    text: []const u8,
    i: usize = 0,

    pub fn init(text: []const u8) GraphemeIterator {
        return .{ .text = text };
    }

    /// Decode one code point at `at`; return it and its byte length. Invalid UTF-8 ⇒ a single
    /// replacement byte (length 1) so a bad string still advances and renders as one '?' per byte.
    fn decodeAt(self: *const GraphemeIterator, at: usize) struct { cp: u21, len: u8 } {
        const len = std.unicode.utf8ByteSequenceLength(self.text[at]) catch return .{ .cp = 0xFFFD, .len = 1 };
        if (at + len > self.text.len) return .{ .cp = 0xFFFD, .len = 1 };
        const cp = std.unicode.utf8Decode(self.text[at..][0..len]) catch return .{ .cp = 0xFFFD, .len = 1 };
        return .{ .cp = cp, .len = @intCast(len) };
    }

    pub fn next(self: *GraphemeIterator) ?Cluster {
        if (self.i >= self.text.len) return null;
        const start = self.i;
        const first = self.decodeAt(self.i);
        self.i += first.len;
        var width: u2 = charWidth(first.cp);

        // (c) a regional-indicator pair = one flag (width 2).
        if (isRegionalIndicator(first.cp) and self.i < self.text.len) {
            const peek = self.decodeAt(self.i);
            if (isRegionalIndicator(peek.cp)) {
                self.i += peek.len;
                return .{ .bytes = self.text[start..self.i], .width = 2 };
            }
        }

        // (a)/(b) absorb trailing extend marks + ZWJ-joined code points; the cluster keeps the base's
        // width (a joined emoji sequence is still one width-2 grapheme, not the sum of its parts).
        while (self.i < self.text.len) {
            const peek = self.decodeAt(self.i);
            if (peek.cp == ZWJ) { // check ZWJ before isZeroWidth (ZWJ is zero-width but joins the NEXT cp)
                self.i += peek.len; // the ZWJ itself
                if (self.i < self.text.len) {
                    const joined = self.decodeAt(self.i);
                    self.i += joined.len; // and the code point it joins
                    width = @max(width, charWidth(joined.cp));
                }
                continue;
            }
            if (isZeroWidth(peek.cp)) {
                self.i += peek.len; // combining mark / variation selector — joins, adds no width
                continue;
            }
            break;
        }
        return .{ .bytes = self.text[start..self.i], .width = width };
    }
};

/// Total display width (columns) of a UTF-8 string — the `DesiredSize` floor TextBlock measures by.
pub fn displayWidth(text: []const u8) u16 {
    var it = GraphemeIterator.init(text);
    var w: u16 = 0;
    while (it.next()) |cl| w +|= cl.width;
    return w;
}

// `inRanges` binary-searches, so the tables MUST be sorted + disjoint. Enforce it at build time — a
// hand-edit or a regenerated table that violates it fails to compile instead of silently mis-searching.
comptime {
    assertSortedDisjoint(&data.zero);
    assertSortedDisjoint(&data.wide);
}
fn assertSortedDisjoint(ranges: []const [2]u21) void {
    var prev_hi: u21 = 0;
    for (ranges, 0..) |r, idx| {
        if (r[0] > r[1]) @compileError("unicode range table: lo > hi");
        if (idx > 0 and r[0] <= prev_hi) @compileError("unicode range table: not sorted/disjoint");
        prev_hi = r[1];
    }
}

// ── range-table helpers ────────────────────────────────────────────────────────────────────────────
fn inRanges(cp: u21, ranges: []const [2]u21) bool {
    var lo: usize = 0;
    var hi: usize = ranges.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (cp < ranges[mid][0]) {
            hi = mid;
        } else if (cp > ranges[mid][1]) {
            lo = mid + 1;
        } else return true;
    }
    return false;
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// GENERATED-SHAPE DATA BLOCK — regenerate with tools/gen-unicode.py (see the header). Sorted, disjoint
// inclusive [lo, hi] ranges; binary-searched by `inRanges`. v1 = the common-case subset of Unicode 15.1.
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
const data = struct {
    /// Grapheme_Extend / zero-width (width 0): combining marks + variation selectors + joiners.
    const zero = [_][2]u21{
        .{ 0x0300, 0x036F }, // combining diacritical marks
        .{ 0x0483, 0x0489 }, // Cyrillic combining
        .{ 0x0591, 0x05BD }, // Hebrew accents
        .{ 0x05BF, 0x05BF },
        .{ 0x05C1, 0x05C2 },
        .{ 0x0610, 0x061A }, // Arabic
        .{ 0x064B, 0x065F },
        .{ 0x0670, 0x0670 },
        .{ 0x06D6, 0x06DC },
        .{ 0x06DF, 0x06E4 },
        .{ 0x0711, 0x0711 },
        .{ 0x0730, 0x074A }, // Syriac
        .{ 0x07A6, 0x07B0 }, // Thaana
        .{ 0x0900, 0x0903 }, // Devanagari (incl. some spacing, approximated as extend for v1)
        .{ 0x093A, 0x094F },
        .{ 0x0951, 0x0957 },
        .{ 0x0E31, 0x0E31 }, // Thai
        .{ 0x0E34, 0x0E3A },
        .{ 0x0E47, 0x0E4E },
        .{ 0x0EB1, 0x0EB1 }, // Lao
        .{ 0x0EB4, 0x0EBC },
        .{ 0x1AB0, 0x1AFF }, // combining diacritical marks extended
        .{ 0x1DC0, 0x1DFF }, // combining diacritical marks supplement
        .{ 0x200B, 0x200F }, // zero-width space/joiners/marks (ZWJ 0x200D handled specially too)
        .{ 0x20D0, 0x20FF }, // combining marks for symbols
        .{ 0xFE00, 0xFE0F }, // variation selectors
        .{ 0xFE20, 0xFE2F }, // combining half marks
        .{ 0xFEFF, 0xFEFF }, // zero-width no-break space (BOM)
        .{ 0xE0100, 0xE01EF }, // variation selectors supplement
    };

    /// East-Asian Wide/Fullwidth + emoji presentation (width 2).
    const wide = [_][2]u21{
        .{ 0x1100, 0x115F }, // Hangul Jamo (leading)
        .{ 0x231A, 0x231B }, // watch / hourglass (emoji)
        .{ 0x2329, 0x232A }, // angle brackets
        .{ 0x23E9, 0x23EC }, // emoji media controls
        .{ 0x25FD, 0x25FE }, // small squares (emoji)
        .{ 0x2614, 0x2615 }, // umbrella / hot beverage
        .{ 0x2648, 0x2653 }, // zodiac
        .{ 0x267F, 0x267F }, // wheelchair
        .{ 0x2693, 0x2693 }, // anchor
        .{ 0x26A1, 0x26A1 }, // high voltage
        .{ 0x26AA, 0x26AB }, // circles
        .{ 0x26BD, 0x26BE }, // soccer / baseball
        .{ 0x26C4, 0x26C5 }, // snowman / sun behind cloud
        .{ 0x2728, 0x2728 }, // sparkles
        .{ 0x274C, 0x274C }, // cross mark
        .{ 0x2753, 0x2755 }, // question/exclamation marks
        .{ 0x2795, 0x2797 }, // plus/minus/divide
        .{ 0x27B0, 0x27B0 }, // curly loop
        .{ 0x2B1B, 0x2B1C }, // large squares
        .{ 0x2B50, 0x2B50 }, // star
        .{ 0x2B55, 0x2B55 }, // heavy circle
        .{ 0x2E80, 0x303E }, // CJK radicals, Kangxi, CJK symbols/punctuation (minus 0x303F)
        .{ 0x3041, 0x33FF }, // Hiragana, Katakana, CJK symbols, enclosed
        .{ 0x3400, 0x4DBF }, // CJK Extension A
        .{ 0x4E00, 0x9FFF }, // CJK Unified Ideographs
        .{ 0xA000, 0xA4CF }, // Yi
        .{ 0xAC00, 0xD7A3 }, // Hangul Syllables
        .{ 0xF900, 0xFAFF }, // CJK Compatibility Ideographs
        .{ 0xFE10, 0xFE19 }, // vertical forms
        .{ 0xFE30, 0xFE6F }, // CJK compatibility / small form variants
        .{ 0xFF00, 0xFF60 }, // Fullwidth forms
        .{ 0xFFE0, 0xFFE6 }, // Fullwidth signs
        .{ 0x1F300, 0x1F64F }, // Misc symbols & pictographs, emoticons
        .{ 0x1F680, 0x1F6FF }, // transport & map
        .{ 0x1F900, 0x1F9FF }, // supplemental symbols & pictographs
        .{ 0x1FA70, 0x1FAFF }, // symbols & pictographs extended-A
        .{ 0x20000, 0x3FFFD }, // CJK Extension B and beyond
    };
};

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// HOST UNIT TESTS — `zig build test` (referenced from prism.zig).
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
const testing = std.testing;

test "charWidth: ascii=1, CJK/fullwidth/emoji=2, combining/control=0" {
    try testing.expectEqual(@as(u2, 1), charWidth('A'));
    try testing.expectEqual(@as(u2, 2), charWidth('日'));
    try testing.expectEqual(@as(u2, 2), charWidth('Ａ')); // fullwidth A (U+FF21)
    try testing.expectEqual(@as(u2, 2), charWidth(0x1F600)); // 😀
    try testing.expectEqual(@as(u2, 0), charWidth(0x0301)); // combining acute accent
    try testing.expectEqual(@as(u2, 0), charWidth(0x200D)); // ZWJ
    try testing.expectEqual(@as(u2, 0), charWidth(0x09)); // tab (control)
}

test "displayWidth: counts columns, not bytes" {
    try testing.expectEqual(@as(u16, 5), displayWidth("hello"));
    try testing.expectEqual(@as(u16, 4), displayWidth("café")); // NFC é (U+00E9), 5 bytes / 4 cols
    try testing.expectEqual(@as(u16, 4), displayWidth("日本")); // two wide glyphs, 6 bytes / 4 cols
    try testing.expectEqual(@as(u16, 0), displayWidth(""));
}

test "GraphemeIterator: combining mark joins its base into one width-1 cluster" {
    // "e" + combining acute (U+0301) = one grapheme, one column.
    var it = GraphemeIterator.init("e\u{0301}x");
    const c0 = it.next().?;
    try testing.expectEqual(@as(u2, 1), c0.width);
    try testing.expect(std.mem.eql(u8, c0.bytes, "e\u{0301}")); // base + mark in one cluster
    const c1 = it.next().?;
    try testing.expect(std.mem.eql(u8, c1.bytes, "x"));
    try testing.expect(it.next() == null);
}

test "GraphemeIterator: regional-indicator pair = one width-2 flag cluster" {
    // U+1F1FA U+1F1F8 = 🇺🇸
    var it = GraphemeIterator.init("\u{1F1FA}\u{1F1F8}");
    const flag = it.next().?;
    try testing.expectEqual(@as(u2, 2), flag.width);
    try testing.expect(it.next() == null); // both RIs consumed into one cluster
}

test "GraphemeIterator: ZWJ sequence collapses to one width-2 cluster" {
    // 👨‍👩 (man + ZWJ + woman) — one grapheme on a conforming terminal.
    var it = GraphemeIterator.init("\u{1F468}\u{200D}\u{1F469}");
    const c = it.next().?;
    try testing.expectEqual(@as(u2, 2), c.width);
    try testing.expect(it.next() == null);
}

test "GraphemeIterator: invalid UTF-8 advances one byte as a single cluster" {
    var it = GraphemeIterator.init("a\xffb");
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "a"));
    const bad = it.next().?;
    try testing.expectEqual(@as(usize, 1), bad.bytes.len); // the lone 0xff byte
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "b"));
    try testing.expect(it.next() == null);
}
