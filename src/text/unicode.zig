//! Unicode width + grapheme segmentation — THE SEAM. Everything downstream (Measure, render, the
//! ANSI diff) consumes grapheme *clusters* via `GraphemeIterator` and their column width via
//! `clusterWidth`/`charWidth`, never raw codepoints. That is the whole point of slice 5's text-measure
//! floor (Enix's `semantic-ui.md`): the *representation* (a cell holds a cluster — see prism.zig)
//! is the expensive-to-retrofit decision; the *algorithm + data* behind this interface is swappable, so
//! we can grow it to full UAX-#29 / drop in a Unicode lib later WITHOUT touching the cell grid.
//!
//! ── UNICODE DATA: PROVENANCE + HOW TO RESYNC ─────────────────────────────────────────────────────
//! Every range table lives in `unicode_data.zig`, GENERATED from the Unicode Character Database
//! (`ud.unicode_version`, currently 15.1.0) by `tools/gen-unicode.py`; none is written by hand:
//!     EastAsianWidth.txt        → Wide (W) + Fullwidth (F)                 → `wide`  (width 2)
//!     emoji-data.txt            → Emoji_Presentation                       → `wide`
//!                               → Extended_Pictographic                    → `ext_pic`
//!     DerivedCoreProperties.txt → Grapheme_Extend ∪ Default_Ignorable      → `zero`  (width 0; keeps ZWSP/ZWJ/LRM/RLM/BOM zero)
//!                               → InCB=Consonant/Linker/Extend             → `incb_*`
//!   `zero` leaves out U+115F (HANGUL CHOSEONG FILLER: East Asian Wide, and it starts a syllable, so the syllable
//!   is 2 columns); U+1160 stays 0. U+3164 and U+FFA0 (the other Hangul fillers) stay in `zero`: they stand alone
//!   and draw nothing.
//!     GraphemeBreakProperty.txt → Control/Prepend/SpacingMark/Extend/L/V/T → the GCB tables
//! To resync: `python3 tools/gen-unicode.py <ucd-dir>` (a missing UCD file is a hard error). The GCB tables
//! are checked disjoint at compile time, and the test at the bottom runs the vendored GraphemeBreakTest.txt
//! (`testdata/`, vendor the matching version) through `GraphemeIterator`.
//!
//! ── GRAPHEME SEGMENTATION: UAX-#29 (Unicode 15.1) ───────────────────────────────────────────────
//! `GraphemeIterator.next()` implements UAX-#29 §3.1.1 grapheme cluster boundary rules:
//!   GB1  sot ÷ Any                        (implicit: first cluster starts at pos 0)
//!   GB2  Any ÷ eot                        (implicit: no cluster past end-of-text)
//!   GB3  CR × LF                          (keep CRLF together)
//!   GB4  (Control|CR|LF) ÷               (break after controls)
//!   GB5  ÷ (Control|CR|LF)               (break before controls)
//!   GB6  L × (L|V|LV|LVT)               (Hangul syllable rules)
//!   GB7  (LV|V) × (V|T)
//!   GB8  (LVT|T) × T
//!   GB9  × (Extend|ZWJ)                 (absorb extends)
//!   GB9a × SpacingMark
//!   GB9b Prepend × (non-Control)        (prepend joins next)
//!   GB9c InCB=Consonant [InCB=Extend|Linker]* InCB=Linker … × InCB=Consonant
//!   GB11 ExtPic Extend* ZWJ × ExtPic
//!   GB12/GB13 RI × RI (one pair only)
//!   GB999 Any ÷ Any                     (default: break)

const std = @import("std");
const ud = @import("unicode_data.zig");

pub const Cluster = struct {
    /// The cluster's UTF-8 bytes, sliced out of the source text (no allocation; valid for the
    /// source's lifetime). Callers that must outlive the source (the cell grid) copy inline.
    bytes: []const u8,
    /// Display columns: 0 (lone combining mark), 1 (normal), or 2 (wide/emoji/flag).
    width: u2,
};

// ── well-known code points ─────────────────────────────────────────────────────────────────────────
const ZWJ_CP: u21 = 0x200D;
const RI_LO: u21 = 0x1F1E6; // regional indicator A
const RI_HI: u21 = 0x1F1FF; // regional indicator Z

/// Display width of a single code point (0/1/2 columns). Table-driven half.
pub fn charWidth(cp: u21) u2 {
    if (cp == 0) return 0;
    if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0)) return 0; // C0/C1 controls
    if (inRanges(cp, &ud.zero)) return 0;
    if (inRanges(cp, &ud.wide)) return 2;
    return 1;
}

fn isZeroWidth(cp: u21) bool {
    return cp != 0 and (cp < 0x20 or (cp >= 0x7f and cp < 0xa0) or inRanges(cp, &ud.zero));
}
fn isRegionalIndicator(cp: u21) bool {
    return cp >= RI_LO and cp <= RI_HI;
}

// ── Hangul syllable type via arithmetic ────────────────────────────────────────────────────────────
// AC00..D7A3: each page of 28 codepoints starts with LV, rest are LVT.
fn hangulLvOrLvt(cp: u21) ?GcbProp {
    if (cp < 0xAC00 or cp > 0xD7A3) return null;
    return if ((cp - 0xAC00) % 28 == 0) .LV else .LVT;
}

// ── GCB property ──────────────────────────────────────────────────────────────────────────────────
const GcbProp = enum {
    CR,
    LF,
    Control,
    Extend,
    ZWJ,
    RegionalIndicator,
    Prepend,
    SpacingMark,
    L,
    V,
    T,
    LV,
    LVT,
    Other,
};

fn gcbProp(cp: u21) GcbProp {
    // CR / LF
    if (cp == 0x000D) return .CR;
    if (cp == 0x000A) return .LF;
    if (inRanges(cp, &ud.control)) return .Control;
    // ZWJ (checked before Extend because ZWJ is in the Extend table too)
    if (cp == ZWJ_CP) return .ZWJ;
    // Hangul jamo
    if (inRanges(cp, &ud.hangul_l)) return .L;
    if (inRanges(cp, &ud.hangul_v)) return .V;
    if (inRanges(cp, &ud.hangul_t)) return .T;
    if (hangulLvOrLvt(cp)) |lv| return lv; // arithmetic for AC00..D7A3
    // Regional indicator
    if (isRegionalIndicator(cp)) return .RegionalIndicator;
    // Prepend
    if (inRanges(cp, &ud.prepend)) return .Prepend;
    // SpacingMark
    if (inRanges(cp, &ud.spacing_mark)) return .SpacingMark;
    // Extend
    if (inRanges(cp, &ud.extend)) return .Extend;
    return .Other;
}

// InCB property (Indic_Conjunct_Break, Unicode 15.0+) — used for GB9c.
const InCbProp = enum { Consonant, Extend, Linker, None };

fn incbProp(cp: u21) InCbProp {
    if (inRanges(cp, &ud.incb_consonant)) return .Consonant;
    if (inRanges(cp, &ud.incb_linker)) return .Linker;
    if (inRanges(cp, &ud.incb_extend)) return .Extend;
    return .None;
}

fn isExtendedPictographic(cp: u21) bool {
    return inRanges(cp, &ud.ext_pic);
}

/// The code point of one complete UTF-8 sequence `seq` (non-empty); null if it is not exactly one valid
/// code point (bad continuation, overlong, surrogate, too large, or a sequence cut short).
pub fn decodeSeq(seq: []const u8) ?u21 {
    var it = (std.unicode.Utf8View.init(seq) catch return null).iterator();
    return it.nextCodepoint();
}

/// One code point of a lossy walk and the bytes it spans.
pub const LossyCodepoint = struct { cp: u21, len: usize };

/// Walk UTF-8 `bytes` one code point at a time, never failing: an invalid, overlong, surrogate or cut-short
/// sequence yields '?'. The advance rule is the lead byte's sequence length clamped to the bytes left (a
/// lead byte that is not a valid start advances 1), so every text-measuring and text-drawing walk
/// agrees on how many glyphs a run holds.
pub const LossyCodepoints = struct {
    bytes: []const u8,
    i: usize = 0,

    pub fn init(bytes: []const u8) LossyCodepoints {
        return .{ .bytes = bytes };
    }

    pub fn next(self: *LossyCodepoints) ?LossyCodepoint {
        if (self.i >= self.bytes.len) return null;
        const want = std.unicode.utf8ByteSequenceLength(self.bytes[self.i]) catch 1;
        const len = @min(want, self.bytes.len - self.i);
        const cp = decodeSeq(self.bytes[self.i..][0..len]) orelse '?';
        self.i += len;
        return .{ .cp = cp, .len = len };
    }
};

/// The first code point of `bytes` (a cell's cluster): ' ' for an empty slice, '?' if it is not valid UTF-8.
pub fn firstCodepoint(bytes: []const u8) u21 {
    var it = LossyCodepoints.init(bytes);
    return if (it.next()) |c| c.cp else ' ';
}

/// Iterate the grapheme clusters of a UTF-8 string. Implements full UAX-#29 (Unicode 15.1)
/// grapheme cluster boundary rules GB1–GB13 + GB999.
///
/// Red-team notes:
/// - GB9c (Indic conjunct) requires tracking "saw a Linker since last Consonant" across Extend*.
///   `incb_linker_seen` carries this; reset on each new Consonant absorbed.
/// - GB11 (ZWJ emoji): ZWJ must be preceded by ExtPic (possibly through Extend*) to absorb the
///   next ExtPic. `extpic_active` tracks whether the tail-end of the cluster so far is ExtPic or
///   Extend-after-ExtPic.
/// - GB12/GB13 (RI pair): exactly one additional RI is absorbed; a third RI starts a new cluster.
/// - GB4 (break after Control/CR/LF): if the first cp is Control/CR/LF, no tail is absorbed.
///   GB3 is the sole exception: CR followed by LF is kept together.
/// - GB9b (Prepend): a Prepend absorbs the immediately following non-Control cp (recursively for
///   chains of Prepends). If the next cp is Control/CR/LF or there is no next cp, the Prepend
///   stands alone (GB5 / GB4 / end-of-text).
pub const GraphemeIterator = struct {
    text: []const u8,
    i: usize = 0,

    pub fn init(text: []const u8) GraphemeIterator {
        return .{ .text = text };
    }

    fn decodeAt(self: *const GraphemeIterator, at: usize) struct { cp: u21, len: u8 } {
        const b = self.text[at];
        const seq_len = std.unicode.utf8ByteSequenceLength(b) catch return .{ .cp = 0xFFFD, .len = 1 };
        if (at + seq_len > self.text.len) return .{ .cp = 0xFFFD, .len = 1 };
        var it = (std.unicode.Utf8View.init(self.text[at..][0..seq_len]) catch return .{ .cp = 0xFFFD, .len = 1 }).iterator();
        const cp = it.nextCodepoint() orelse return .{ .cp = 0xFFFD, .len = 1 };
        return .{ .cp = cp, .len = @intCast(seq_len) };
    }

    pub fn next(self: *GraphemeIterator) ?Cluster {
        if (self.i >= self.text.len) return null;
        const start = self.i;
        const first = self.decodeAt(self.i);
        self.i += first.len;
        var width: u2 = charWidth(first.cp);
        const prop0 = gcbProp(first.cp);

        // GB3: CR × LF — keep CRLF together, then stop (no further tail).
        if (prop0 == .CR and self.i < self.text.len) {
            const peek = self.decodeAt(self.i);
            if (peek.cp == 0x000A) {
                self.i += peek.len;
                return .{ .bytes = self.text[start..self.i], .width = 0 };
            }
        }

        // GB4: break after (Control|CR|LF) — single-cp cluster, no tail.
        if (prop0 == .Control or prop0 == .CR or prop0 == .LF) {
            return .{ .bytes = self.text[start..self.i], .width = 0 };
        }

        // GB9b: Prepend — absorb chain of Prepends then the base + its tail.
        if (prop0 == .Prepend) {
            // Consume chain of Prepends; stop if we hit Control/CR/LF or end-of-text.
            while (self.i < self.text.len) {
                const peek = self.decodeAt(self.i);
                const pp = gcbProp(peek.cp);
                if (pp == .Control or pp == .CR or pp == .LF) break; // GB5 — stops chain
                self.i += peek.len;
                width = @max(width, charWidth(peek.cp));
                if (pp != .Prepend) {
                    // Consumed a non-Prepend base; now absorb its tail.
                    self.absorbTail(peek.cp, &width);
                    break;
                }
                // Another Prepend — keep looping.
            }
            return .{ .bytes = self.text[start..self.i], .width = width };
        }

        // GB12/GB13: RI × RI — one pair only.
        if (prop0 == .RegionalIndicator) {
            if (self.i < self.text.len) {
                const peek = self.decodeAt(self.i);
                if (gcbProp(peek.cp) == .RegionalIndicator) {
                    self.i += peek.len;
                    var pair_width: u2 = 2;
                    self.absorbExtendOnly(&pair_width); // GB9: the pair takes its Extend/ZWJ/SpacingMark tail
                    return .{ .bytes = self.text[start..self.i], .width = pair_width };
                }
            }
            // Single RI — absorb any trailing Extend/ZWJ (GB9) then done.
            self.absorbExtendOnly(&width);
            return .{ .bytes = self.text[start..self.i], .width = width };
        }

        // General case: absorb the tail (Hangul, Extend, ZWJ, SpacingMark, InCB, GB11).
        self.absorbTail(first.cp, &width);
        return .{ .bytes = self.text[start..self.i], .width = width };
    }

    /// Absorb the tail of a cluster whose (logical) base is `base_cp`.
    /// Handles GB5–GB9c and GB11. Mutates self.i and width in place.
    fn absorbTail(self: *GraphemeIterator, base_cp: u21, width: *u2) void {
        // State for GB9c: are we in an InCB consonant sequence, and did we see a Linker?
        var incb_active: bool = (incbProp(base_cp) == .Consonant);
        var incb_linker: bool = false;

        // State for GB11: is the current tail-end an ExtPic (or Extend after one)?
        var extpic_active: bool = isExtendedPictographic(base_cp);

        // Hangul tail category for GB6/GB7/GB8.
        var hangul_tail: GcbProp = gcbProp(base_cp);

        while (self.i < self.text.len) {
            const peek = self.decodeAt(self.i);
            const pp = gcbProp(peek.cp);

            // GB5: ÷ before (Control|CR|LF)
            if (pp == .Control or pp == .CR or pp == .LF) break;

            // GB6: L × (L|V|LV|LVT)
            if (hangul_tail == .L and (pp == .L or pp == .V or pp == .LV or pp == .LVT)) {
                self.i += peek.len;
                hangul_tail = pp;
                extpic_active = false;
                incb_active = false;
                continue;
            }
            // GB7: (LV|V) × (V|T)
            if ((hangul_tail == .LV or hangul_tail == .V) and (pp == .V or pp == .T)) {
                self.i += peek.len;
                hangul_tail = pp;
                extpic_active = false;
                incb_active = false;
                continue;
            }
            // GB8: (LVT|T) × T
            if ((hangul_tail == .LVT or hangul_tail == .T) and pp == .T) {
                self.i += peek.len;
                hangul_tail = .T;
                extpic_active = false;
                incb_active = false;
                continue;
            }

            // GB9: × Extend
            if (pp == .Extend) {
                self.i += peek.len;
                // GB9c: track InCB state through Extend*
                if (incb_active) {
                    const ib = incbProp(peek.cp);
                    if (ib == .Linker) incb_linker = true;
                    // InCB=Extend or InCB=Linker keeps sequence alive; other Extend breaks it
                    if (ib == .None) incb_active = false;
                }
                // GB11: extpic_active stays (Extend* after ExtPic is still in the chain)
                hangul_tail = .Other;
                continue;
            }

            // GB9: × ZWJ  (+ GB11 peek)
            if (pp == .ZWJ) {
                // Peek ahead to see if this is a GB11 join (ExtPic ZWJ × ExtPic).
                // We consume the ZWJ unconditionally (GB9), then conditionally absorb
                // the following ExtPic (GB11).
                self.i += peek.len;
                const zwj_leads_extpic = blk: {
                    if (self.i < self.text.len) {
                        const after = self.decodeAt(self.i);
                        if (extpic_active and isExtendedPictographic(after.cp)) {
                            self.i += after.len;
                            width.* = @max(width.*, charWidth(after.cp));
                            extpic_active = true;
                            hangul_tail = .Other;
                            incb_active = false;
                            break :blk true;
                        }
                    }
                    break :blk false;
                };
                if (!zwj_leads_extpic) {
                    // ZWJ absorbed but no ExtPic follow: extpic chain broken. ZWJ is InCB=Extend, so a
                    // live GB9c sequence survives it.
                    extpic_active = false;
                    hangul_tail = .Other;
                }
                continue;
            }

            // GB9a: × SpacingMark
            if (pp == .SpacingMark) {
                self.i += peek.len;
                width.* = @max(width.*, charWidth(peek.cp));
                hangul_tail = .Other;
                extpic_active = false;
                // GB9c: SpacingMark with InCB=Extend keeps sequence alive
                if (incb_active) {
                    const ib = incbProp(peek.cp);
                    if (ib == .Linker) incb_linker = true;
                    if (ib == .None) incb_active = false;
                }
                continue;
            }

            // GB9c: absorb a following InCB=Consonant if we're in a live conjunct sequence
            // with at least one Linker seen.
            if (incb_active and incb_linker and incbProp(peek.cp) == .Consonant) {
                self.i += peek.len;
                width.* = @max(width.*, charWidth(peek.cp));
                // New consonant — reset linker flag; sequence stays active for chained conjuncts.
                incb_linker = false;
                extpic_active = isExtendedPictographic(peek.cp);
                hangul_tail = .Other;
                continue;
            }

            // GB999: break
            break;
        }
    }

    /// Absorb trailing Extend/ZWJ/SpacingMark only (used after a single RI, no Hangul/GB11).
    fn absorbExtendOnly(self: *GraphemeIterator, width: *u2) void {
        while (self.i < self.text.len) {
            const peek = self.decodeAt(self.i);
            const pp = gcbProp(peek.cp);
            if (pp == .Extend or pp == .ZWJ or pp == .SpacingMark) {
                self.i += peek.len;
                width.* = @max(width.*, charWidth(peek.cp));
            } else break;
        }
    }
};

/// Total display width (columns) of a UTF-8 string.
pub fn displayWidth(text: []const u8) u16 {
    var it = GraphemeIterator.init(text);
    var w: u16 = 0;
    while (it.next()) |cl| w +|= cl.width;
    return w;
}

// ── byte-level scalar stepping (caret/cursor math) ─────────────────────────────────────────────────
// `nextScalar`/`prevScalar` step by one UTF-8 SCALAR (a single code point's leading + continuation
// bytes), decoded off the leading byte alone — NOT grapheme-cluster-aware (a combining mark or an
// emoji ZWJ sequence steps as several scalars, not one visual unit; see `GraphemeIterator` above for
// that). Extracted 2026-08-11 (reuse-sweep followups, Enix's prism-core-render.md finding 7) from three
// byte-identical-modulo-field-names copies (`text_area.zig`, `console.zig`) plus a 3×-inlined copy in
// `text_input.zig` — every one of the four callers is doing simple caret/cursor arithmetic over a raw
// byte buffer, where the cheaper leading-byte-only decode (vs. `GraphemeIterator`'s full UAX-#29 walk)
// is the right primitive: a text-EDITING caret moving by scalar (not by cluster) matches how every
// other control here has behaved since before this extraction, so this is a location change only, not
// a behavior change.

/// Advance `pos` past one UTF-8 scalar in `buf[0..len]`, clamped to `len`. Returns `pos` unchanged if
/// already at or past `len`.
pub fn nextScalar(buf: []const u8, pos: usize, len: usize) usize {
    if (pos >= len) return pos;
    const first = buf[pos];
    const seq: usize = if (first < 0xC0) 1 else if (first < 0xE0) 2 else if (first < 0xF0) 3 else if (first < 0xF8) 4 else 1;
    return @min(pos + seq, len);
}

/// Step one UTF-8 scalar left from `pos` in `buf`, skipping continuation bytes (`10xxxxxx`). Returns
/// 0 if already at 0.
pub fn prevScalar(buf: []const u8, pos: usize) usize {
    if (pos == 0) return 0;
    var p = pos - 1;
    while (p > 0 and (buf[p] & 0xC0) == 0x80) p -= 1;
    return p;
}

/// The largest scalar boundary of `s` at or before `n`: `n` itself when it is already on one (or past the
/// end, which gives `s.len`). A byte clamp that lands mid-sequence backs off over the continuation bytes.
pub fn floorScalar(s: []const u8, n: usize) usize {
    if (n >= s.len) return s.len;
    var p = n;
    while (p > 0 and (s[p] & 0xC0) == 0x80) p -= 1;
    return p;
}

/// `s` cut to at most `max` bytes without splitting a scalar.
pub fn cutScalar(s: []const u8, max: usize) []const u8 {
    return s[0..floorScalar(s, max)];
}

// Tables MUST be sorted + disjoint, and the GCB tables disjoint from each other: a code point has one
// Grapheme_Cluster_Break value, so `gcbProp`'s lookup order can never matter. Enforced at compile time.
comptime {
    @setEvalBranchQuota(200_000);
    const sorted = [_][]const u8{ "zero", "wide", "control", "hangul_l", "hangul_v", "hangul_t", "prepend", "spacing_mark", "extend", "ext_pic", "incb_consonant", "incb_linker", "incb_extend" };
    for (sorted) |name| assertSortedDisjoint(&@field(ud, name));
    const gcb = [_][]const u8{ "control", "hangul_l", "hangul_v", "hangul_t", "prepend", "spacing_mark", "extend" };
    for (gcb, 0..) |a, i| {
        for (gcb[i + 1 ..]) |b| assertTablesDisjoint(&@field(ud, a), &@field(ud, b));
    }
}
fn assertTablesDisjoint(a: []const [2]u21, b: []const [2]u21) void {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (a[i][1] < b[j][0]) i += 1 else if (b[j][1] < a[i][0]) j += 1 else @compileError("unicode GCB tables overlap");
    }
}
fn assertSortedDisjoint(ranges: []const [2]u21) void {
    var prev_hi: u21 = 0;
    for (ranges, 0..) |r, idx| {
        if (r[0] > r[1]) @compileError("unicode range table: lo > hi");
        if (idx > 0 and r[0] <= prev_hi) @compileError("unicode range table: not sorted/disjoint");
        prev_hi = r[1];
    }
}

fn inRanges(cp: u21, ranges: []const [2]u21) bool {
    var lo: usize = 0;
    var hi: usize = ranges.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (cp < ranges[mid][0]) hi = mid else if (cp > ranges[mid][1]) lo = mid + 1 else return true;
    }
    return false;
}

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

test "nextScalar: steps over ascii, 2/3/4-byte sequences, and clamps at len" {
    const s = "a\u{e9}\u{4e2d}\u{1f600}"; // 'a' (1B), 'é' (2B), '中' (3B), '😀' (4B)
    try testing.expectEqual(@as(usize, 1), nextScalar(s, 0, s.len));
    try testing.expectEqual(@as(usize, 3), nextScalar(s, 1, s.len));
    try testing.expectEqual(@as(usize, 6), nextScalar(s, 3, s.len));
    try testing.expectEqual(@as(usize, s.len), nextScalar(s, 6, s.len));
    try testing.expectEqual(@as(usize, s.len), nextScalar(s, s.len, s.len)); // already at end
}

test "prevScalar: steps back over a multi-byte sequence, skipping continuation bytes; floors at 0" {
    const s = "a\u{4e2d}b"; // 'a' (1B), '中' (3B), 'b' (1B)
    try testing.expectEqual(@as(usize, 4), prevScalar(s, 5)); // from end of 'b' → start of 'b'
    try testing.expectEqual(@as(usize, 1), prevScalar(s, 4)); // from start of 'b' → start of '中'
    try testing.expectEqual(@as(usize, 0), prevScalar(s, 1)); // from start of '中' → start of 'a'
    try testing.expectEqual(@as(usize, 0), prevScalar(s, 0)); // already at 0
}

test "displayWidth: counts columns, not bytes" {
    try testing.expectEqual(@as(u16, 5), displayWidth("hello"));
    try testing.expectEqual(@as(u16, 4), displayWidth("café")); // NFC é (U+00E9), 5 bytes / 4 cols
    try testing.expectEqual(@as(u16, 4), displayWidth("日本")); // two wide glyphs, 6 bytes / 4 cols
    try testing.expectEqual(@as(u16, 0), displayWidth(""));
}

test "GraphemeIterator: combining mark joins its base into one width-1 cluster" {
    var it = GraphemeIterator.init("e\u{0301}x");
    const c0 = it.next().?;
    try testing.expectEqual(@as(u2, 1), c0.width);
    try testing.expect(std.mem.eql(u8, c0.bytes, "e\u{0301}"));
    const c1 = it.next().?;
    try testing.expect(std.mem.eql(u8, c1.bytes, "x"));
    try testing.expect(it.next() == null);
}

test "GraphemeIterator: regional-indicator pair = one width-2 flag cluster" {
    var it = GraphemeIterator.init("\u{1F1FA}\u{1F1F8}");
    const flag = it.next().?;
    try testing.expectEqual(@as(u2, 2), flag.width);
    try testing.expect(it.next() == null);
}

test "GraphemeIterator: ZWJ sequence collapses to one width-2 cluster" {
    // 👨‍👩 (man + ZWJ + woman)
    var it = GraphemeIterator.init("\u{1F468}\u{200D}\u{1F469}");
    const c = it.next().?;
    try testing.expectEqual(@as(u2, 2), c.width);
    try testing.expect(it.next() == null);
}

test "GraphemeIterator: invalid UTF-8 advances one byte as a single cluster" {
    var it = GraphemeIterator.init("a\xffb");
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "a"));
    const bad = it.next().?;
    try testing.expectEqual(@as(usize, 1), bad.bytes.len);
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "b"));
    try testing.expect(it.next() == null);
}

// ── UAX-#29 GraphemeBreakTest representative vectors ─────────────────────────────────────────────
// Source: https://www.unicode.org/Public/15.1.0/ucd/auxiliary/GraphemeBreakTest.txt (Unicode 15.1)
// Convention: × = no break, ÷ = break. Codepoints are VERBATIM from the test file unless the test
// is flagged [INTERPOLATED] — meaning the codepoint sequence was constructed from the spec's rule
// description rather than copy-pasted from a specific line.

test "UAX29 GB3: CR × LF" {
    // ÷ 000D × 000A ÷  (line 6 of GraphemeBreakTest.txt)
    var it = GraphemeIterator.init("\r\n");
    const c = it.next().?;
    try testing.expectEqual(@as(usize, 2), c.bytes.len); // both bytes in one cluster
    try testing.expect(it.next() == null);
}

test "UAX29 GB4: break after Control" {
    // ÷ 0001 ÷ 0300 ÷  (line 2 — control then combining mark: each is its own cluster)
    var it = GraphemeIterator.init("\x01\u{0300}");
    const c0 = it.next().?;
    try testing.expectEqual(@as(usize, 1), c0.bytes.len); // 0001 alone
    const c1 = it.next().?;
    try testing.expectEqual(@as(usize, 2), c1.bytes.len); // 0300 (2 UTF-8 bytes) alone
    try testing.expect(it.next() == null);
}

test "UAX29 GB5: break before Control" {
    // ÷ 0300 ÷ 0001 ÷  (line 3)
    var it = GraphemeIterator.init("\u{0300}\x01");
    const c0 = it.next().?;
    try testing.expectEqual(@as(usize, 2), c0.bytes.len); // lone combining mark
    const c1 = it.next().?;
    try testing.expectEqual(@as(usize, 1), c1.bytes.len); // control alone
    try testing.expect(it.next() == null);
}

test "UAX29 GB6: L × V" {
    // ÷ 1100 × 1160 ÷  (line 44)
    const text = "\u{1100}\u{1160}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB6: L × LV" {
    // ÷ 1100 × AC00 ÷  (line 46)
    const text = "\u{1100}\u{AC00}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB6: L × LVT" {
    // ÷ 1100 × AC01 ÷  (line 48; AC01 = LVT)
    const text = "\u{1100}\u{AC01}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB7: LV × V" {
    // ÷ AC00 × 1160 ÷  (line 52; AC00 = LV)
    const text = "\u{AC00}\u{1160}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB7: LV × T" {
    // ÷ AC00 × 11A8 ÷  (line 54)
    const text = "\u{AC00}\u{11A8}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB8: LVT × T" {
    // ÷ AC01 × 11A8 ÷  (line 58; AC01 = LVT)
    const text = "\u{AC01}\u{11A8}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB8: T × T" {
    // ÷ 11A8 × 11A8 ÷  (line 60)
    const text = "\u{11A8}\u{11A8}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB9: base × Extend" {
    // ÷ 0061 × 0300 ÷  (line 23 — 'a' × combining grave)
    const text = "a\u{0300}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expectEqual(@as(u2, 1), c.width);
    try testing.expect(it.next() == null);
}

test "UAX29 GB9: base × ZWJ" {
    // ÷ 0061 × 200D ÷  (line 25)
    const text = "a\u{200D}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB9a: base × SpacingMark" {
    // ÷ 0061 × 0903 ÷  (line 29 — 'a' × Devanagari visarga/SpacingMark)
    const text = "a\u{0903}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB9b: Prepend × base" {
    // ÷ 0600 × 0061 ÷  (line 33 — Arabic number sign × 'a')
    const text = "\u{0600}a";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB9b: Prepend ÷ Control" {
    // ÷ 0600 ÷ 0001 ÷  (line 35 — prepend before control breaks)
    var it = GraphemeIterator.init("\u{0600}\x01");
    const c0 = it.next().?;
    try testing.expectEqual(@as(usize, 2), c0.bytes.len); // 0600 alone (2 UTF-8 bytes)
    const c1 = it.next().?;
    try testing.expectEqual(@as(usize, 1), c1.bytes.len); // 0001 alone
    try testing.expect(it.next() == null);
}

test "UAX29 GB11: ExtPic × Extend × ZWJ × ExtPic" {
    // ÷ 1F600 × FE0F × 200D × 1F600 ÷  [INTERPOLATED from GB11 rule: emoji + VS16 + ZWJ + emoji]
    const text = "\u{1F600}\u{FE0F}\u{200D}\u{1F600}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expectEqual(@as(u2, 2), c.width);
    try testing.expect(it.next() == null);
}

test "UAX29 GB11: non-ExtPic + ZWJ + ExtPic = two clusters" {
    // ÷ 0061 × 200D ÷ 1F600 ÷  ('a' ZWJ emoji: ZWJ absorbed into 'a' cluster; emoji is new cluster)
    // [INTERPOLATED: 'a' is not ExtPic so GB11 does not fire; ZWJ absorbed by GB9 into 'a' cluster]
    const text = "a\u{200D}\u{1F600}";
    var it = GraphemeIterator.init(text);
    const c0 = it.next().?;
    try testing.expect(std.mem.eql(u8, c0.bytes, "a\u{200D}"));
    const c1 = it.next().?;
    try testing.expect(std.mem.eql(u8, c1.bytes, "\u{1F600}"));
    try testing.expect(it.next() == null);
}

test "UAX29 GB12/GB13: RI pair = one cluster; third RI starts new cluster" {
    // ÷ 1F1E6 × 1F1E7 ÷ 1F1E8 ÷  (line ~140 — A×B then C alone)
    const text = "\u{1F1E6}\u{1F1E7}\u{1F1E8}";
    var it = GraphemeIterator.init(text);
    const flag = it.next().?;
    try testing.expect(std.mem.eql(u8, flag.bytes, "\u{1F1E6}\u{1F1E7}"));
    const lone = it.next().?;
    try testing.expect(std.mem.eql(u8, lone.bytes, "\u{1F1E8}"));
    try testing.expect(it.next() == null);
}

test "UAX29 GB12: lone RI = one cluster" {
    // ÷ 1F1E6 ÷  (line ~138)
    var it = GraphemeIterator.init("\u{1F1E6}");
    const c = it.next().?;
    try testing.expectEqual(@as(usize, 4), c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB999: two ordinary letters = two clusters" {
    // ÷ 0061 ÷ 0062 ÷  (line 1)
    var it = GraphemeIterator.init("ab");
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "a"));
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "b"));
    try testing.expect(it.next() == null);
}

test "UAX29 multi-extend: base + multiple combining marks = one cluster" {
    // ÷ 0061 × 0300 × 0301 ÷  [INTERPOLATED]
    const text = "a\u{0300}\u{0301}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 Hangul L+V+T = one cluster" {
    // ÷ 1100 × 1161 × 11A8 ÷  (line 50 — Choseong Kiyeok + Jungseong A + Jongseong Kiyeok)
    const text = "\u{1100}\u{1161}\u{11A8}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 precomposed Hangul LV × T" {
    // 가 (U+AC00, LV) + ㄱ (U+11A8, T) → one cluster
    const text = "\u{AC00}\u{11A8}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 LVT + non-T = two clusters" {
    // 각 (U+AC01, LVT) + 'a' → two clusters (LVT followed by Other)
    const text = "\u{AC01}a";
    var it = GraphemeIterator.init(text);
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "\u{AC01}"));
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "a"));
    try testing.expect(it.next() == null);
}

test "UAX29 CR/LF alone = one cluster each" {
    {
        var it = GraphemeIterator.init("\r");
        try testing.expectEqual(@as(usize, 1), it.next().?.bytes.len);
        try testing.expect(it.next() == null);
    }
    {
        var it = GraphemeIterator.init("\n");
        try testing.expectEqual(@as(usize, 1), it.next().?.bytes.len);
        try testing.expect(it.next() == null);
    }
}

test "UAX29 CRLF in context: a CRLF b = three clusters" {
    var it = GraphemeIterator.init("a\r\nb");
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "a"));
    const crlf = it.next().?;
    try testing.expectEqual(@as(usize, 2), crlf.bytes.len);
    try testing.expect(std.mem.eql(u8, it.next().?.bytes, "b"));
    try testing.expect(it.next() == null);
}

test "UAX29 GB9c: Devanagari conjunct ka + virama + ka = one cluster" {
    // क (U+0915) + ् (U+094D virama/linker) + क (U+0915) = क्क (one grapheme)
    // [INTERPOLATED from GB9c rule: Consonant × Linker × Consonant]
    const text = "\u{0915}\u{094D}\u{0915}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "UAX29 GB9c: consonant + virama alone (no following consonant) = one cluster" {
    // क (U+0915) + ् (U+094D) alone: the virama is absorbed (GB9: × Extend? No — virama is InCB=Linker
    // and GCB=Extend, so GB9 absorbs it). No second consonant → no GB9c fire.
    // Result: two clusters would be wrong; virama IS Extend (GCB), so one cluster.
    const text = "\u{0915}\u{094D}";
    var it = GraphemeIterator.init(text);
    const c = it.next().?;
    try testing.expectEqual(text.len, c.bytes.len);
    try testing.expect(it.next() == null);
}

test "GraphemeIterator: an overlong or malformed sequence is one byte per cluster, not its decoded value" {
    var it = GraphemeIterator.init("\xc1\x81"); // overlong U+0041
    try testing.expectEqual(@as(usize, 1), it.next().?.bytes.len);
    try testing.expectEqual(@as(usize, 1), it.next().?.bytes.len); // the 0x81 byte: not a start byte
    try testing.expect(it.next() == null);

    var it2 = GraphemeIterator.init("\xed\xa0\x80"); // surrogate half
    try testing.expectEqual(@as(usize, 1), it2.next().?.bytes.len);
}

test "floorScalar/cutScalar: back off to a scalar boundary, never split" {
    const s = "a\u{20AC}b"; // a, E2 82 AC, b
    try testing.expectEqual(@as(usize, 0), floorScalar(s, 0));
    try testing.expectEqual(@as(usize, 1), floorScalar(s, 1));
    try testing.expectEqual(@as(usize, 1), floorScalar(s, 2)); // mid-euro
    try testing.expectEqual(@as(usize, 1), floorScalar(s, 3)); // mid-euro
    try testing.expectEqual(@as(usize, 4), floorScalar(s, 4));
    try testing.expectEqual(@as(usize, 5), floorScalar(s, 99));
    try testing.expectEqualStrings("a", cutScalar(s, 3));
    try testing.expectEqualStrings("a\u{20AC}", cutScalar(s, 4));
    try testing.expectEqualStrings("", cutScalar("\u{20AC}", 2));
}

// ── conformance: GraphemeBreakTest.txt (the Unicode version `unicode_data.zig` is generated from) ──
const grapheme_break_test = @embedFile("testdata/GraphemeBreakTest.txt");

test "GraphemeBreakTest.txt: every line segments exactly as the UCD says" {
    var lines = std.mem.splitScalar(u8, grapheme_break_test, '\n');
    var checked: usize = 0;
    var failed: usize = 0;
    var lineno: usize = 0;
    while (lines.next()) |raw| {
        lineno += 1;
        const body = std.mem.trim(u8, raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len], " \t\r");
        if (body.len == 0) continue;
        var text: [128]u8 = undefined;
        var tlen: usize = 0;
        var expect: [32]usize = undefined; // cluster end offsets
        var nexp: usize = 0;
        var toks = std.mem.tokenizeAny(u8, body, " \t");
        while (toks.next()) |tok| {
            if (std.mem.eql(u8, tok, "\u{00F7}")) { // ÷ break
                if (tlen > 0) {
                    expect[nexp] = tlen;
                    nexp += 1;
                }
            } else if (!std.mem.eql(u8, tok, "\u{00D7}")) { // × no break
                const cp = try std.fmt.parseInt(u21, tok, 16);
                tlen += try std.unicode.utf8Encode(cp, text[tlen..]);
            }
        }
        var it = GraphemeIterator.init(text[0..tlen]);
        var pos: usize = 0;
        var ok = true;
        for (expect[0..nexp]) |end| {
            const c = it.next() orelse {
                ok = false;
                break;
            };
            pos += c.bytes.len;
            if (pos != end) ok = false;
        }
        if (it.next() != null) ok = false;
        checked += 1;
        if (!ok) {
            failed += 1;
            if (failed <= 20) std.debug.print("GraphemeBreakTest line {d}: {s}\n", .{ lineno, body });
        }
    }
    try testing.expect(checked > 1000);
    try testing.expectEqual(@as(usize, 0), failed);
}

test "charWidth: generated sentinels (zero-width Cf kept at 0, Emoji_Presentation at 2)" {
    try testing.expectEqual(@as(u2, 0), charWidth(0x200D));
    try testing.expectEqual(@as(u2, 0), charWidth(0x200B));
    try testing.expectEqual(@as(u2, 0), charWidth(0x200E));
    try testing.expectEqual(@as(u2, 0), charWidth(0xFEFF));
    try testing.expectEqual(@as(u2, 2), charWidth(0x2705));
    try testing.expectEqual(@as(u2, 2), charWidth(0x2757));
    try testing.expectEqual(@as(u2, 2), charWidth(0x23F0));
    try testing.expectEqual(@as(u2, 2), charWidth(0x26D4));
    try testing.expectEqual(@as(u2, 2), charWidth(0x1F7E0));
    try testing.expectEqual(@as(u2, 1), charWidth('a'));
}

test "charWidth: the Hangul choseong filler U+115F is wide (a syllable it starts is 2 columns), the jungseong filler U+1160 is 0" {
    try testing.expectEqual(@as(u2, 2), charWidth(0x115F));
    try testing.expectEqual(@as(u2, 0), charWidth(0x1160));
    try testing.expectEqual(@as(u2, 0), charWidth(0x3164)); // the lone fillers draw nothing
    try testing.expectEqual(@as(u2, 0), charWidth(0xFFA0));
    var it = GraphemeIterator.init("\u{115F}\u{1161}\u{11A8}"); // L filler + V + T: one syllable cluster
    const cl = it.next().?;
    try testing.expectEqual(@as(u2, 2), cl.width);
    try testing.expect(it.next() == null);
}

test "nextScalar: a stray continuation byte or 0xF8+ is one byte, like GraphemeIterator" {
    try testing.expectEqual(@as(usize, 1), nextScalar("\x80\x80\x80", 0, 3));
    try testing.expectEqual(@as(usize, 1), nextScalar("\xF8\x80\x80\x80", 0, 4));
    try testing.expectEqual(@as(usize, 1), nextScalar("\xFF\x80", 0, 2));
}

test "GraphemeIterator: Regional Indicators are not Extended_Pictographic" {
    try testing.expect(!isExtendedPictographic(0x1F1E6));
    try testing.expect(isExtendedPictographic(0x1F600));
}

test "firstCodepoint / LossyCodepoints: invalid UTF-8 is '?' (an overlong 'A' is not 'A')" {
    try testing.expectEqual(@as(u21, '?'), firstCodepoint("\xc1\x81"));
    try testing.expectEqual(@as(u21, '?'), firstCodepoint("\xed\xa0\x80"));
    try testing.expectEqual(@as(u21, '?'), firstCodepoint("\xe6\x97")); // cut short
    try testing.expectEqual(@as(u21, '?'), firstCodepoint("\xc3\x28"));
    try testing.expectEqual(@as(u21, 0x65E5), firstCodepoint("日"));
    try testing.expectEqual(@as(u21, ' '), firstCodepoint(""));
    try testing.expect(decodeSeq("\xc3\x28") == null);
    try testing.expectEqual(@as(?u21, 'A'), decodeSeq("A"));

    // The shared advance rule: a bad continuation swallows its lead's whole length, a stray continuation
    // byte advances 1, a cut-short tail takes what is left.
    var it = LossyCodepoints.init("a\xc1\x81\x80b\xe6\x97");
    const want = [_]LossyCodepoint{
        .{ .cp = 'a', .len = 1 }, .{ .cp = '?', .len = 2 }, .{ .cp = '?', .len = 1 },
        .{ .cp = 'b', .len = 1 }, .{ .cp = '?', .len = 2 },
    };
    for (want) |w| try testing.expectEqualDeep(w, it.next().?);
    try testing.expect(it.next() == null);
}
