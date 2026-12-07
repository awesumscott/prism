//! Unicode width + grapheme segmentation — THE SEAM. Everything downstream (Measure, render, the
//! ANSI diff) consumes grapheme *clusters* via `GraphemeIterator` and their column width via
//! `clusterWidth`/`charWidth`, never raw codepoints. That is the whole point of slice 5's text-measure
//! floor (Enix's `semantic-ui.md`): the *representation* (a cell holds a cluster — see prism.zig)
//! is the expensive-to-retrofit decision; the *algorithm + data* behind this interface is swappable, so
//! we can grow it to full UAX-#29 / drop in a Unicode lib later WITHOUT touching the cell grid.
//!
//! ── UNICODE DATA: PROVENANCE + HOW TO RESYNC ─────────────────────────────────────────────────────
//! Range tables target **Unicode 15.1** and are derived from the UCD files:
//!     EastAsianWidth.txt        → Wide (W) + Fullwidth (F) ranges          → width 2  (`wide`)
//!     emoji-data.txt            → Emoji_Presentation=Yes                   → width 2  (folded into `wide`)
//!     DerivedCoreProperties.txt → Grapheme_Extend=Yes                      → width 0  (`zero`)
//!     GraphemeBreakProperty.txt → GCB values (CR/LF/Control/Extend/Prepend/SpacingMark/L/V/T/LV/LVT/ZWJ)
//!     emoji-data.txt            → Extended_Pictographic property
//!     DerivedCoreProperties.txt → InCB=Consonant/Extend/Linker (Unicode 15.0+)
//! v1 tables are **hand-seeded for the common cases**. To resync, run:
//!     tools/gen-unicode.py <path-to-UCD-dir>
//! The generator is the sync path; this file's public interface does not change when tables regenerate.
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
    // Control: C0 (excl CR/LF), C1, Zl (2028), Zp (2029)
    if (cp < 0x000A or (cp > 0x000A and cp < 0x000D) or (cp > 0x000D and cp < 0x0020)) return .Control;
    if (cp >= 0x007F and cp <= 0x009F) return .Control;
    if (cp == 0x2028 or cp == 0x2029) return .Control;
    // ZWJ (checked before Extend because ZWJ is in the Extend table too)
    if (cp == ZWJ_CP) return .ZWJ;
    // Hangul jamo
    if (inRanges(cp, &gcb_data.hangul_l)) return .L;
    if (inRanges(cp, &gcb_data.hangul_v)) return .V;
    if (inRanges(cp, &gcb_data.hangul_t)) return .T;
    if (hangulLvOrLvt(cp)) |lv| return lv; // arithmetic for AC00..D7A3
    // Regional indicator
    if (isRegionalIndicator(cp)) return .RegionalIndicator;
    // Prepend
    if (inRanges(cp, &gcb_data.prepend)) return .Prepend;
    // SpacingMark (checked before Extend; some codepoints are both, SM wins per UAX#29)
    if (inRanges(cp, &gcb_data.spacing_mark)) return .SpacingMark;
    // Extend
    if (inRanges(cp, &gcb_data.extend)) return .Extend;
    return .Other;
}

// InCB property (Indic_Conjunct_Break, Unicode 15.0+) — used for GB9c.
const InCbProp = enum { Consonant, Extend, Linker, None };

fn incbProp(cp: u21) InCbProp {
    if (inRanges(cp, &gcb_data.incb_consonant)) return .Consonant;
    if (inRanges(cp, &gcb_data.incb_linker)) return .Linker;
    if (inRanges(cp, &gcb_data.incb_extend)) return .Extend;
    return .None;
}

fn isExtendedPictographic(cp: u21) bool {
    return inRanges(cp, &gcb_data.ext_pic);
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
                    return .{ .bytes = self.text[start..self.i], .width = 2 };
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
                    // ZWJ absorbed but no ExtPic follow: extpic chain broken
                    extpic_active = false;
                    incb_active = false;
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
    const seq: usize = if (first < 0x80) 1 else if (first < 0xE0) 2 else if (first < 0xF0) 3 else 4;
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

// Tables MUST be sorted + disjoint — enforced at compile time.
comptime {
    assertSortedDisjoint(&data.zero);
    assertSortedDisjoint(&data.wide);
    assertSortedDisjoint(&gcb_data.hangul_l);
    assertSortedDisjoint(&gcb_data.hangul_v);
    assertSortedDisjoint(&gcb_data.hangul_t);
    assertSortedDisjoint(&gcb_data.prepend);
    assertSortedDisjoint(&gcb_data.spacing_mark);
    assertSortedDisjoint(&gcb_data.extend);
    assertSortedDisjoint(&gcb_data.ext_pic);
    assertSortedDisjoint(&gcb_data.incb_consonant);
    assertSortedDisjoint(&gcb_data.incb_extend);
    assertSortedDisjoint(&gcb_data.incb_linker);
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
// WIDTH DATA — Unicode 15.1 (EastAsianWidth.txt + emoji-data.txt + DerivedCoreProperties.txt)
// Hand-seeded for the common cases. Regenerate with tools/gen-unicode.py.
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
        .{ 0x231A, 0x231B }, // watch / hourglass
        .{ 0x2329, 0x232A }, // angle brackets
        .{ 0x23E9, 0x23EC }, // emoji media controls
        .{ 0x25FD, 0x25FE }, // small squares
        .{ 0x2614, 0x2615 }, // umbrella / hot beverage
        .{ 0x2648, 0x2653 }, // zodiac
        .{ 0x267F, 0x267F }, // wheelchair
        .{ 0x2693, 0x2693 }, // anchor
        .{ 0x26A1, 0x26A1 }, // high voltage
        .{ 0x26AA, 0x26AB }, // circles
        .{ 0x26BD, 0x26BE }, // soccer / baseball
        .{ 0x26C4, 0x26C5 }, // snowman / sun
        .{ 0x2728, 0x2728 }, // sparkles
        .{ 0x274C, 0x274C }, // cross mark
        .{ 0x2753, 0x2755 }, // question/exclamation marks
        .{ 0x2795, 0x2797 }, // plus/minus/divide
        .{ 0x27B0, 0x27B0 }, // curly loop
        .{ 0x2B1B, 0x2B1C }, // large squares
        .{ 0x2B50, 0x2B50 }, // star
        .{ 0x2B55, 0x2B55 }, // heavy circle
        .{ 0x2E80, 0x303E }, // CJK radicals, Kangxi, CJK symbols/punctuation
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
// GCB + InCB + ExtPic PROPERTY TABLES — Unicode 15.1
// Source: GraphemeBreakProperty.txt, emoji-data.txt, DerivedCoreProperties.txt (all Unicode 15.1).
// Hand-encoded from the authoritative UCD files. Sorted, disjoint [lo, hi] inclusive ranges.
// Regenerate: extend tools/gen-unicode.py to emit these tables alongside the width tables.
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
const gcb_data = struct {

    // ── Hangul Jamo ─────────────────────────────────────────────────────────────────────────────
    // GraphemeBreakProperty.txt, GCB=L/V/T. LV/LVT handled arithmetically via hangulLvOrLvt().
    const hangul_l = [_][2]u21{
        .{ 0x1100, 0x115F }, // Hangul Choseong
        .{ 0xA960, 0xA97C }, // Hangul Choseong Extended-A
    };
    const hangul_v = [_][2]u21{
        .{ 0x1160, 0x11A7 }, // Hangul Jungseong
        .{ 0xD7B0, 0xD7C6 }, // Hangul Jungseong Extended-B
    };
    const hangul_t = [_][2]u21{
        .{ 0x11A8, 0x11FF }, // Hangul Jongseong
        .{ 0xD7CB, 0xD7FB }, // Hangul Jongseong Extended-B
    };

    // ── Prepend (GCB=Prepend) ────────────────────────────────────────────────────────────────────
    // GraphemeBreakProperty.txt, Unicode 15.1. These codepoints absorb the immediately following
    // non-Control codepoint (GB9b). Key: Arabic number signs, Indic viramas acting as prefixes.
    const prepend = [_][2]u21{
        .{ 0x0600, 0x0605 }, // Arabic number sign, extended
        .{ 0x06DD, 0x06DD }, // Arabic end of ayah
        .{ 0x070F, 0x070F }, // Syriac abbreviation mark
        .{ 0x0890, 0x0891 }, // Arabic pound/piastre marks
        .{ 0x08E2, 0x08E2 }, // Arabic disputed end of ayah
        .{ 0x0D4E, 0x0D4E }, // Malayalam letter dot reph
        .{ 0x110BD, 0x110BD }, // Kaithi number sign
        .{ 0x110CD, 0x110CD }, // Kaithi number sign above
        .{ 0x111C2, 0x111C3 }, // Sharada sign jihvamuliya / upadhmaniya
        .{ 0x1193F, 0x1193F }, // Dives Akuru prefixed nasal sign
        .{ 0x11941, 0x11941 }, // Dives Akuru initial ra
        .{ 0x11A3A, 0x11A3A }, // Zanabazar Square cluster-initial letter ra
        .{ 0x11A84, 0x11A89 }, // Syloti Nagri poetry marks
        .{ 0x11D46, 0x11D46 }, // Masaram Gondi repha
        .{ 0x11D8A, 0x11D8E }, // Gunjala Gondi vowel signs (prepend class)
        .{ 0x11D93, 0x11D94 }, // Gunjala Gondi vowels
        .{ 0x11D96, 0x11D96 }, // Gunjala Gondi virama
        .{ 0x11F41, 0x11F41 }, // Kawi sign killer
        .{ 0x11F43, 0x11F4F }, // Kawi punctuation
        .{ 0x13430, 0x1343F }, // Egyptian hieroglyph vertical joiner etc.
    };

    // ── SpacingMark (GCB=SpacingMark) ───────────────────────────────────────────────────────────
    // GraphemeBreakProperty.txt, Unicode 15.1. General_Category=Mc that are GCB=SpacingMark.
    // These are absorbed by GB9a (× SpacingMark).
    const spacing_mark = [_][2]u21{
        .{ 0x0903, 0x0903 }, // Devanagari sign visarga
        .{ 0x093B, 0x093B }, // Devanagari vowel sign OE
        .{ 0x093E, 0x0940 }, // Devanagari vowel signs AA, I, II
        .{ 0x0949, 0x094C }, // Devanagari vowel signs CANDRA O..AU
        .{ 0x094E, 0x094F }, // Devanagari vowel signs OE, OOE
        .{ 0x0982, 0x0983 }, // Bengali sign anusvara/visarga
        .{ 0x09BE, 0x09C0 }, // Bengali vowel signs AA, I, II
        .{ 0x09C7, 0x09C8 }, // Bengali vowel signs E, AI
        .{ 0x09CB, 0x09CC }, // Bengali vowel signs O, AU
        .{ 0x0A03, 0x0A03 }, // Gurmukhi visarga
        .{ 0x0A3E, 0x0A40 }, // Gurmukhi vowel signs
        .{ 0x0A83, 0x0A83 }, // Gujarati visarga
        .{ 0x0ABE, 0x0AC0 }, // Gujarati vowel signs
        .{ 0x0AC9, 0x0AC9 },
        .{ 0x0ACB, 0x0ACC },
        .{ 0x0B02, 0x0B03 }, // Oriya
        .{ 0x0B3E, 0x0B3E },
        .{ 0x0B40, 0x0B40 },
        .{ 0x0B47, 0x0B48 },
        .{ 0x0B4B, 0x0B4C },
        .{ 0x0BBE, 0x0BBF }, // Tamil
        .{ 0x0BC1, 0x0BC2 },
        .{ 0x0BC6, 0x0BC8 },
        .{ 0x0BCA, 0x0BCC },
        .{ 0x0C01, 0x0C03 }, // Telugu
        .{ 0x0C41, 0x0C44 },
        .{ 0x0C82, 0x0C83 }, // Kannada
        .{ 0x0CBE, 0x0CBE },
        .{ 0x0CC0, 0x0CC4 },
        .{ 0x0CC7, 0x0CC8 },
        .{ 0x0CCA, 0x0CCB },
        .{ 0x0D02, 0x0D03 }, // Malayalam
        .{ 0x0D3E, 0x0D40 },
        .{ 0x0D46, 0x0D48 },
        .{ 0x0D4A, 0x0D4C },
        .{ 0x0D82, 0x0D83 }, // Sinhala
        .{ 0x0DCF, 0x0DD1 },
        .{ 0x0DD8, 0x0DDF },
        .{ 0x0DF2, 0x0DF3 },
        .{ 0x0E33, 0x0E33 }, // Thai SARA AM (SpacingMark per UAX#29)
        .{ 0x0EB3, 0x0EB3 }, // Lao SARA AM
        .{ 0x0F3E, 0x0F3F }, // Tibetan
        .{ 0x0F7F, 0x0F7F },
        .{ 0x1031, 0x1031 }, // Myanmar
        .{ 0x103B, 0x103C },
        .{ 0x1056, 0x1057 },
        .{ 0x1084, 0x1084 },
        .{ 0x1715, 0x1715 }, // Tagalog
        .{ 0x1734, 0x1734 }, // Hanunoo
        .{ 0x17B6, 0x17B6 }, // Khmer
        .{ 0x17BE, 0x17C5 },
        .{ 0x17C7, 0x17C8 },
        .{ 0x1923, 0x1926 }, // Limbu
        .{ 0x1929, 0x192B },
        .{ 0x1930, 0x1931 },
        .{ 0x1933, 0x1938 },
        .{ 0x1A19, 0x1A1A }, // Buginese
        .{ 0x1A55, 0x1A55 }, // Tai Tham
        .{ 0x1A57, 0x1A57 },
        .{ 0x1A61, 0x1A61 },
        .{ 0x1A63, 0x1A64 },
        .{ 0x1A6D, 0x1A72 },
        .{ 0x1B04, 0x1B04 }, // Balinese
        .{ 0x1B35, 0x1B35 },
        .{ 0x1B3B, 0x1B3B },
        .{ 0x1B3D, 0x1B41 },
        .{ 0x1B43, 0x1B44 },
        .{ 0x1B82, 0x1B82 }, // Sundanese
        .{ 0x1BA1, 0x1BA1 },
        .{ 0x1BA6, 0x1BA7 },
        .{ 0x1BAA, 0x1BAA },
        .{ 0x1BE7, 0x1BE7 }, // Batak
        .{ 0x1BEA, 0x1BEC },
        .{ 0x1BEE, 0x1BEE },
        .{ 0x1BF2, 0x1BF3 },
        .{ 0x1C24, 0x1C2B }, // Lepcha
        .{ 0x1C34, 0x1C35 },
        .{ 0x1CE1, 0x1CE1 }, // Vedic
        .{ 0x1CF7, 0x1CF7 },
        .{ 0x302E, 0x302F }, // CJK tone marks (SpacingMark)
        .{ 0xA823, 0xA824 }, // Syloti Nagri
        .{ 0xA827, 0xA827 },
        .{ 0xA880, 0xA881 }, // Saurashtra
        .{ 0xA8B4, 0xA8C3 },
        .{ 0xA952, 0xA953 }, // Rejang
        .{ 0xA983, 0xA983 }, // Javanese
        .{ 0xA9B4, 0xA9B5 },
        .{ 0xA9BA, 0xA9BB },
        .{ 0xA9BE, 0xA9C0 },
        .{ 0xAA29, 0xAA2E }, // Cham
        .{ 0xAA31, 0xAA32 },
        .{ 0xAA35, 0xAA36 },
        .{ 0xAA43, 0xAA43 },
        .{ 0xAA4C, 0xAA4D },
        .{ 0xAA7B, 0xAA7D }, // Myanmar Extended-B
        .{ 0xAAB0, 0xAAB0 }, // Tai Viet
        .{ 0xAAB2, 0xAAB4 },
        .{ 0xAAB7, 0xAAB8 },
        .{ 0xAABE, 0xAABF },
        .{ 0xAAC1, 0xAAC1 },
        .{ 0xAAEB, 0xAAEF }, // Meetei Mayek Extended
        .{ 0xAAF5, 0xAAF5 },
        .{ 0xABE3, 0xABE4 }, // Meetei Mayek
        .{ 0xABE6, 0xABE7 },
        .{ 0xABE9, 0xABEA },
        .{ 0xABEC, 0xABEC },
        .{ 0x11000, 0x11000 }, // Brahmi
        .{ 0x11002, 0x11002 },
        .{ 0x11082, 0x11082 }, // Kaithi
        .{ 0x110B0, 0x110B2 },
        .{ 0x110B7, 0x110B8 },
        .{ 0x1112C, 0x1112C }, // Chakma
        .{ 0x11145, 0x11146 }, // Chorasmian
        .{ 0x11182, 0x11182 }, // Dogra
        .{ 0x111B3, 0x111B5 }, // Sharada
        .{ 0x111BF, 0x111C0 },
        .{ 0x111CE, 0x111CE },
        .{ 0x1122C, 0x1122E }, // Khojki
        .{ 0x11232, 0x11233 },
        .{ 0x11235, 0x11235 },
        .{ 0x112E0, 0x112E2 }, // Khudawadi
        .{ 0x11302, 0x11303 }, // Grantha
        .{ 0x1133E, 0x1133F },
        .{ 0x11341, 0x11344 },
        .{ 0x11347, 0x11348 },
        .{ 0x1134B, 0x1134D },
        .{ 0x11362, 0x11363 },
        .{ 0x11435, 0x11437 }, // Newa
        .{ 0x11440, 0x11441 },
        .{ 0x11445, 0x11445 },
        .{ 0x114B1, 0x114B2 }, // Tirhuta
        .{ 0x114B9, 0x114B9 },
        .{ 0x114BB, 0x114BC },
        .{ 0x114BE, 0x114BE },
        .{ 0x114C1, 0x114C1 },
        .{ 0x115B0, 0x115B1 }, // Siddham
        .{ 0x115B8, 0x115BB },
        .{ 0x115BE, 0x115BE },
        .{ 0x11630, 0x11632 }, // Modi
        .{ 0x1163B, 0x1163C },
        .{ 0x1163E, 0x1163E },
        .{ 0x116AC, 0x116AC }, // Takri
        .{ 0x116AE, 0x116AF },
        .{ 0x116B6, 0x116B6 },
        .{ 0x11720, 0x11721 }, // Ahom
        .{ 0x11726, 0x11726 },
        .{ 0x1182C, 0x1182E }, // Dogra (more)
        .{ 0x11838, 0x11838 },
        .{ 0x11931, 0x11935 }, // Dives Akuru
        .{ 0x11937, 0x11938 },
        .{ 0x1193D, 0x1193D },
        .{ 0x11940, 0x11940 },
        .{ 0x11942, 0x11942 },
        .{ 0x119D1, 0x119D3 }, // Nandinagari
        .{ 0x119DC, 0x119DF },
        .{ 0x119E4, 0x119E4 },
        .{ 0x11A39, 0x11A39 }, // Zanabazar Square
        .{ 0x11A57, 0x11A58 }, // Soyombo
        .{ 0x11A97, 0x11A97 },
        .{ 0x11C2F, 0x11C2F }, // Bhaiksuki
        .{ 0x11C3E, 0x11C3E },
        .{ 0x11CA9, 0x11CA9 }, // Marchen
        .{ 0x11CB1, 0x11CB1 },
        .{ 0x11CB4, 0x11CB4 },
        .{ 0x11D8A, 0x11D8E }, // Gunjala Gondi
        .{ 0x11D93, 0x11D94 },
        .{ 0x11D96, 0x11D96 },
        .{ 0x11EF5, 0x11EF6 }, // Makasar
        .{ 0x11F03, 0x11F03 }, // Kawi
        .{ 0x11F34, 0x11F35 },
        .{ 0x11F3E, 0x11F3F },
        .{ 0x16F51, 0x16F87 }, // Miao
        .{ 0x16FF0, 0x16FF1 }, // Vietnamese supplement
        .{ 0x1D166, 0x1D166 }, // Musical symbols
        .{ 0x1D16D, 0x1D172 },
    };

    // ── Extend (GCB=Extend) ──────────────────────────────────────────────────────────────────────
    // GraphemeBreakProperty.txt, Unicode 15.1. Includes all Mn/Me + some Mc that are GCB=Extend
    // (not SpacingMark). Note: ZWJ (0x200D) is listed here but gcbProp() returns .ZWJ first.
    // This table drives GB9 (× Extend).
    const extend = [_][2]u21{
        .{ 0x0300, 0x036F }, // combining diacritical marks (Mn)
        .{ 0x0483, 0x0489 }, // Cyrillic combining (Mn/Me)
        .{ 0x0591, 0x05BD }, // Hebrew accents (Mn)
        .{ 0x05BF, 0x05BF },
        .{ 0x05C1, 0x05C2 },
        .{ 0x05C4, 0x05C5 },
        .{ 0x05C7, 0x05C7 },
        .{ 0x0610, 0x061A }, // Arabic (Mn)
        .{ 0x064B, 0x065F },
        .{ 0x0670, 0x0670 },
        .{ 0x06D6, 0x06DC },
        .{ 0x06DF, 0x06E4 },
        .{ 0x06E7, 0x06E8 },
        .{ 0x06EA, 0x06ED },
        .{ 0x0711, 0x0711 }, // Syriac
        .{ 0x0730, 0x074A },
        .{ 0x07A6, 0x07B0 }, // Thaana
        .{ 0x07EB, 0x07F3 }, // NKo
        .{ 0x07FD, 0x07FD },
        .{ 0x0816, 0x0819 }, // Samaritan
        .{ 0x081B, 0x0823 },
        .{ 0x0825, 0x0827 },
        .{ 0x0829, 0x082D },
        .{ 0x0859, 0x085B }, // Mandaic
        .{ 0x0898, 0x089F }, // Arabic Extended-B
        .{ 0x08CA, 0x08E1 }, // Arabic Extended-A
        .{ 0x08E3, 0x0902 }, // Arabic etc.→Devanagari anusvara
        .{ 0x093A, 0x093A }, // Devanagari (Mn)
        .{ 0x093C, 0x093C },
        .{ 0x0941, 0x0948 }, // Devanagari vowels (Mn)
        .{ 0x094D, 0x094D }, // Devanagari virama
        .{ 0x0951, 0x0957 },
        .{ 0x0962, 0x0963 },
        .{ 0x0981, 0x0981 }, // Bengali anusvara (Mn)
        .{ 0x09BC, 0x09BC }, // Bengali nukta
        .{ 0x09C1, 0x09C4 }, // Bengali vowels (Mn)
        .{ 0x09CD, 0x09CD }, // Bengali virama
        .{ 0x09E2, 0x09E3 },
        .{ 0x09FE, 0x09FE },
        .{ 0x0A01, 0x0A02 }, // Gurmukhi
        .{ 0x0A3C, 0x0A3C },
        .{ 0x0A41, 0x0A42 },
        .{ 0x0A47, 0x0A48 },
        .{ 0x0A4B, 0x0A4D },
        .{ 0x0A51, 0x0A51 },
        .{ 0x0A70, 0x0A71 },
        .{ 0x0A75, 0x0A75 },
        .{ 0x0A81, 0x0A82 }, // Gujarati
        .{ 0x0ABC, 0x0ABC },
        .{ 0x0AC1, 0x0AC5 },
        .{ 0x0AC7, 0x0AC8 },
        .{ 0x0ACD, 0x0ACD },
        .{ 0x0AE2, 0x0AE3 },
        .{ 0x0AFA, 0x0AFF },
        .{ 0x0B01, 0x0B01 }, // Oriya (Mn)
        .{ 0x0B3C, 0x0B3C },
        .{ 0x0B3F, 0x0B3F },
        .{ 0x0B41, 0x0B44 },
        .{ 0x0B4D, 0x0B4D },
        .{ 0x0B55, 0x0B56 },
        .{ 0x0B62, 0x0B63 },
        .{ 0x0B82, 0x0B82 }, // Tamil
        .{ 0x0BC0, 0x0BC0 },
        .{ 0x0BCD, 0x0BCD },
        .{ 0x0C00, 0x0C00 }, // Telugu
        .{ 0x0C04, 0x0C04 },
        .{ 0x0C3C, 0x0C3C },
        .{ 0x0C3E, 0x0C40 },
        .{ 0x0C46, 0x0C48 },
        .{ 0x0C4A, 0x0C4D },
        .{ 0x0C55, 0x0C56 },
        .{ 0x0C62, 0x0C63 },
        .{ 0x0C81, 0x0C81 }, // Kannada
        .{ 0x0CBC, 0x0CBC },
        .{ 0x0CBF, 0x0CBF },
        .{ 0x0CC6, 0x0CC6 },
        .{ 0x0CCC, 0x0CCD },
        .{ 0x0CE2, 0x0CE3 },
        .{ 0x0D00, 0x0D01 }, // Malayalam
        .{ 0x0D3B, 0x0D3C },
        .{ 0x0D41, 0x0D44 },
        .{ 0x0D4D, 0x0D4D },
        .{ 0x0D62, 0x0D63 },
        .{ 0x0D81, 0x0D81 }, // Sinhala
        .{ 0x0DCA, 0x0DCA },
        .{ 0x0DD2, 0x0DD4 },
        .{ 0x0DD6, 0x0DD6 },
        .{ 0x0E31, 0x0E31 }, // Thai (Mn)
        .{ 0x0E34, 0x0E3A },
        .{ 0x0E47, 0x0E4E },
        .{ 0x0EB1, 0x0EB1 }, // Lao
        .{ 0x0EB4, 0x0EBC },
        .{ 0x0EC8, 0x0ECE },
        .{ 0x0F18, 0x0F19 }, // Tibetan
        .{ 0x0F35, 0x0F35 },
        .{ 0x0F37, 0x0F37 },
        .{ 0x0F39, 0x0F39 },
        .{ 0x0F71, 0x0F7E },
        .{ 0x0F80, 0x0F84 },
        .{ 0x0F86, 0x0F87 },
        .{ 0x0F8D, 0x0F97 },
        .{ 0x0F99, 0x0FBC },
        .{ 0x0FC6, 0x0FC6 },
        .{ 0x102D, 0x1030 }, // Myanmar
        .{ 0x1032, 0x1037 },
        .{ 0x1039, 0x103A },
        .{ 0x103D, 0x103E },
        .{ 0x1058, 0x1059 },
        .{ 0x105E, 0x1060 },
        .{ 0x1071, 0x1074 },
        .{ 0x1082, 0x1082 },
        .{ 0x1085, 0x1086 },
        .{ 0x108D, 0x108D },
        .{ 0x109D, 0x109D },
        .{ 0x135D, 0x135F }, // Ethiopic
        .{ 0x1712, 0x1714 }, // Tagalog
        .{ 0x1732, 0x1733 }, // Hanunoo
        .{ 0x1752, 0x1753 }, // Buhid
        .{ 0x1772, 0x1773 }, // Tagbanwa
        .{ 0x17B4, 0x17B5 }, // Khmer
        .{ 0x17B7, 0x17BD },
        .{ 0x17C6, 0x17C6 },
        .{ 0x17C9, 0x17D3 },
        .{ 0x17DD, 0x17DD },
        .{ 0x180B, 0x180D }, // Mongolian FVS
        .{ 0x180F, 0x180F },
        .{ 0x1885, 0x1886 }, // Mongolian
        .{ 0x18A9, 0x18A9 },
        .{ 0x1920, 0x1922 }, // Limbu
        .{ 0x1927, 0x1928 },
        .{ 0x1932, 0x1932 },
        .{ 0x1939, 0x193B },
        .{ 0x1A17, 0x1A18 }, // Buginese
        .{ 0x1A1B, 0x1A1B },
        .{ 0x1A56, 0x1A56 }, // Tai Tham
        .{ 0x1A58, 0x1A5E },
        .{ 0x1A60, 0x1A60 },
        .{ 0x1A62, 0x1A62 },
        .{ 0x1A65, 0x1A6C },
        .{ 0x1A73, 0x1A7C },
        .{ 0x1A7F, 0x1A7F },
        .{ 0x1AB0, 0x1ACE }, // Combining diacritical marks extended
        .{ 0x1B00, 0x1B03 }, // Balinese
        .{ 0x1B34, 0x1B34 },
        .{ 0x1B36, 0x1B3A },
        .{ 0x1B3C, 0x1B3C },
        .{ 0x1B42, 0x1B42 },
        .{ 0x1B6B, 0x1B73 },
        .{ 0x1B80, 0x1B81 }, // Sundanese
        .{ 0x1BA2, 0x1BA5 },
        .{ 0x1BA8, 0x1BA9 },
        .{ 0x1BAB, 0x1BAD },
        .{ 0x1BE6, 0x1BE6 }, // Batak
        .{ 0x1BE8, 0x1BE9 },
        .{ 0x1BED, 0x1BED },
        .{ 0x1BEF, 0x1BF1 },
        .{ 0x1C2C, 0x1C33 }, // Lepcha
        .{ 0x1C36, 0x1C37 },
        .{ 0x1CD0, 0x1CD2 }, // Vedic
        .{ 0x1CD4, 0x1CE0 },
        .{ 0x1CE2, 0x1CE8 },
        .{ 0x1CED, 0x1CED },
        .{ 0x1CF4, 0x1CF4 },
        .{ 0x1CF8, 0x1CF9 },
        .{ 0x1DC0, 0x1DFF }, // Combining diacritical marks supplement
        .{ 0x200D, 0x200D }, // ZWJ (gcbProp → .ZWJ before this is checked)
        .{ 0x20D0, 0x20F0 }, // Combining marks for symbols
        .{ 0x2CEF, 0x2CF1 }, // Coptic
        .{ 0x2D7F, 0x2D7F }, // Tifinagh
        .{ 0x2DE0, 0x2DFF }, // Cyrillic extended
        .{ 0x302A, 0x302D }, // CJK tone marks (Mn)
        .{ 0x3099, 0x309A }, // Katakana voiced/semi-voiced marks
        .{ 0xA66F, 0xA672 }, // Combining Cyrillic
        .{ 0xA674, 0xA67D },
        .{ 0xA69E, 0xA69F },
        .{ 0xA6F0, 0xA6F1 }, // Bamum
        .{ 0xA802, 0xA802 }, // Syloti Nagri
        .{ 0xA806, 0xA806 },
        .{ 0xA80B, 0xA80B },
        .{ 0xA825, 0xA826 },
        .{ 0xA82C, 0xA82C },
        .{ 0xA8C4, 0xA8C5 }, // Saurashtra
        .{ 0xA8E0, 0xA8F1 }, // Devanagari extended
        .{ 0xA8FF, 0xA8FF },
        .{ 0xA926, 0xA92D }, // Kayah Li
        .{ 0xA947, 0xA951 }, // Rejang
        .{ 0xA980, 0xA982 }, // Javanese (Mn)
        .{ 0xA9B3, 0xA9B3 },
        .{ 0xA9B6, 0xA9B9 },
        .{ 0xA9BC, 0xA9BD },
        .{ 0xA9E5, 0xA9E5 }, // Myanmar Extended-B
        .{ 0xAA29, 0xAA2E }, // Cham (Mn)
        .{ 0xAA31, 0xAA32 },
        .{ 0xAA35, 0xAA36 },
        .{ 0xAA43, 0xAA43 },
        .{ 0xAA4C, 0xAA4C },
        .{ 0xAA7C, 0xAA7C }, // Myanmar Extended-B
        .{ 0xAAB0, 0xAAB0 }, // Tai Viet
        .{ 0xAAB2, 0xAAB4 },
        .{ 0xAAB7, 0xAAB8 },
        .{ 0xAABE, 0xAABF },
        .{ 0xAAC1, 0xAAC1 },
        .{ 0xAAEC, 0xAAED }, // Meetei Mayek Extended
        .{ 0xAAF6, 0xAAF6 },
        .{ 0xABE5, 0xABE5 }, // Meetei Mayek
        .{ 0xABE8, 0xABE8 },
        .{ 0xABED, 0xABED },
        .{ 0xFB1E, 0xFB1E }, // Hebrew point
        .{ 0xFE00, 0xFE0F }, // Variation selectors
        .{ 0xFE20, 0xFE2F }, // Combining half marks
        .{ 0xFF9E, 0xFF9F }, // Halfwidth katakana voiced marks
        .{ 0x101FD, 0x101FD }, // Phaistos disc
        .{ 0x102E0, 0x102E0 }, // Coptic Epact
        .{ 0x10376, 0x1037A }, // Old Permic
        .{ 0x10A01, 0x10A03 }, // Kharoshthi
        .{ 0x10A05, 0x10A06 },
        .{ 0x10A0C, 0x10A0F },
        .{ 0x10A38, 0x10A3A },
        .{ 0x10A3F, 0x10A3F },
        .{ 0x10AE5, 0x10AE6 }, // Manichaean
        .{ 0x10D24, 0x10D27 }, // Hanifi Rohingya
        .{ 0x10EAB, 0x10EAC }, // Yezidi
        .{ 0x10EFD, 0x10EFF }, // Arabic Extended-C
        .{ 0x10F46, 0x10F50 }, // Sogdian
        .{ 0x10F82, 0x10F85 }, // Old Uyghur
        .{ 0x11001, 0x11001 }, // Brahmi
        .{ 0x11038, 0x11046 },
        .{ 0x11070, 0x11070 },
        .{ 0x11073, 0x11074 },
        .{ 0x1107F, 0x11081 }, // Kaithi
        .{ 0x110B3, 0x110B6 },
        .{ 0x110B9, 0x110BA },
        .{ 0x110C2, 0x110C2 },
        .{ 0x11100, 0x11102 }, // Chakma
        .{ 0x11127, 0x1112B },
        .{ 0x1112D, 0x11134 },
        .{ 0x11173, 0x11173 }, // Mahajani
        .{ 0x11180, 0x11181 }, // Sharada
        .{ 0x111B6, 0x111BE },
        .{ 0x111C9, 0x111CC },
        .{ 0x111CF, 0x111CF },
        .{ 0x1122F, 0x11231 }, // Khojki
        .{ 0x11234, 0x11234 },
        .{ 0x11236, 0x11237 },
        .{ 0x1123E, 0x1123E },
        .{ 0x11241, 0x11241 },
        .{ 0x112DF, 0x112DF }, // Khudawadi
        .{ 0x112E3, 0x112EA },
        .{ 0x11300, 0x11301 }, // Grantha
        .{ 0x1133B, 0x1133C },
        .{ 0x11340, 0x11340 },
        .{ 0x11366, 0x1136C },
        .{ 0x11370, 0x11374 },
        .{ 0x11438, 0x1143F }, // Newa
        .{ 0x11442, 0x11444 },
        .{ 0x11446, 0x11446 },
        .{ 0x1145E, 0x1145E },
        .{ 0x114B3, 0x114B8 }, // Tirhuta
        .{ 0x114BA, 0x114BA },
        .{ 0x114BF, 0x114C0 },
        .{ 0x114C2, 0x114C3 },
        .{ 0x115B2, 0x115B5 }, // Siddham
        .{ 0x115BC, 0x115BD },
        .{ 0x115BF, 0x115C0 },
        .{ 0x115DC, 0x115DD },
        .{ 0x11633, 0x1163A }, // Modi
        .{ 0x1163D, 0x1163D },
        .{ 0x1163F, 0x11640 },
        .{ 0x116AB, 0x116AB }, // Takri
        .{ 0x116AD, 0x116AD },
        .{ 0x116B0, 0x116B5 },
        .{ 0x116B7, 0x116B7 },
        .{ 0x1171D, 0x1171F }, // Ahom
        .{ 0x11722, 0x11725 },
        .{ 0x11727, 0x1172B },
        .{ 0x1182F, 0x11837 }, // Dogra
        .{ 0x11839, 0x1183A },
        .{ 0x1193B, 0x1193C }, // Dives Akuru
        .{ 0x1193E, 0x1193E },
        .{ 0x11943, 0x11943 },
        .{ 0x119D4, 0x119D7 }, // Nandinagari
        .{ 0x119DA, 0x119DB },
        .{ 0x119E0, 0x119E0 },
        .{ 0x11A01, 0x11A0A }, // Zanabazar Square
        .{ 0x11A33, 0x11A38 },
        .{ 0x11A3B, 0x11A3E },
        .{ 0x11A47, 0x11A47 },
        .{ 0x11A51, 0x11A56 }, // Soyombo
        .{ 0x11A59, 0x11A5B },
        .{ 0x11A8A, 0x11A96 },
        .{ 0x11A98, 0x11A99 },
        .{ 0x11C30, 0x11C36 }, // Bhaiksuki
        .{ 0x11C38, 0x11C3D },
        .{ 0x11C3F, 0x11C3F },
        .{ 0x11C92, 0x11CA7 }, // Marchen
        .{ 0x11CAA, 0x11CB0 },
        .{ 0x11CB2, 0x11CB3 },
        .{ 0x11CB5, 0x11CB6 },
        .{ 0x11D31, 0x11D36 }, // Masaram Gondi
        .{ 0x11D3A, 0x11D3A },
        .{ 0x11D3C, 0x11D3D },
        .{ 0x11D3F, 0x11D45 },
        .{ 0x11D47, 0x11D47 },
        .{ 0x11D90, 0x11D91 }, // Gunjala Gondi
        .{ 0x11D95, 0x11D95 },
        .{ 0x11D97, 0x11D97 },
        .{ 0x11EF3, 0x11EF4 }, // Makasar
        .{ 0x11F00, 0x11F01 }, // Kawi
        .{ 0x11F36, 0x11F3A },
        .{ 0x11F40, 0x11F40 },
        .{ 0x11F42, 0x11F42 },
        .{ 0x13440, 0x13440 }, // Egyptian hieroglyphs
        .{ 0x13447, 0x13455 },
        .{ 0x16AF0, 0x16AF4 }, // Bassa Vah
        .{ 0x16B30, 0x16B36 }, // Pahawh Hmong
        .{ 0x16F4F, 0x16F4F }, // Miao
        .{ 0x16F8F, 0x16F92 },
        .{ 0x16FE4, 0x16FE4 }, // Khitan small script
        .{ 0x1BC9D, 0x1BC9E }, // Duployan
        .{ 0x1CF00, 0x1CF2D }, // Znamenny musical notation
        .{ 0x1CF30, 0x1CF46 },
        .{ 0x1D167, 0x1D169 }, // Musical symbols
        .{ 0x1D17B, 0x1D182 },
        .{ 0x1D185, 0x1D18B },
        .{ 0x1D1AA, 0x1D1AD },
        .{ 0x1D242, 0x1D244 }, // Ancient Greek
        .{ 0x1DA00, 0x1DA36 }, // Sutton SignWriting
        .{ 0x1DA3B, 0x1DA6C },
        .{ 0x1DA75, 0x1DA75 },
        .{ 0x1DA84, 0x1DA84 },
        .{ 0x1DA9B, 0x1DA9F },
        .{ 0x1DAA1, 0x1DAAF },
        .{ 0x1E000, 0x1E006 }, // Glagolitic supplement
        .{ 0x1E008, 0x1E018 },
        .{ 0x1E01B, 0x1E021 },
        .{ 0x1E023, 0x1E024 },
        .{ 0x1E026, 0x1E02A },
        .{ 0x1E08F, 0x1E08F }, // Cyrillic Extended-C
        .{ 0x1E130, 0x1E136 }, // Nyiakeng Puachue Hmong
        .{ 0x1E2AE, 0x1E2AE }, // Toto
        .{ 0x1E2EC, 0x1E2EF }, // Wancho
        .{ 0x1E4EC, 0x1E4EF }, // Nag Mundari
        .{ 0x1E8D0, 0x1E8D6 }, // Mende Kikakui
        .{ 0x1E944, 0x1E94A }, // Adlam
        .{ 0xE0020, 0xE007F }, // Tags (language tags in emoji sequences)
        .{ 0xE0100, 0xE01EF }, // Variation selectors supplement
    };

    // ── Extended_Pictographic ─────────────────────────────────────────────────────────────────────
    // Source: emoji-data.txt (Unicode 15.1), Extended_Pictographic property.
    // Used for GB11: ExtPic Extend* ZWJ × ExtPic.
    // Coverage note: This is a representative set covering the main emoji blocks and key symbols.
    // The full set is ~2200 codepoints; tool resync will fill remaining gaps.
    const ext_pic = [_][2]u21{
        .{ 0x00A9, 0x00A9 }, // copyright
        .{ 0x00AE, 0x00AE }, // registered
        .{ 0x203C, 0x203C }, // double exclamation
        .{ 0x2049, 0x2049 }, // exclamation question
        .{ 0x2122, 0x2122 }, // trade mark
        .{ 0x2139, 0x2139 }, // info
        .{ 0x2194, 0x2199 }, // arrows
        .{ 0x21A9, 0x21AA },
        .{ 0x231A, 0x231B }, // watch, hourglass
        .{ 0x2328, 0x2328 }, // keyboard
        .{ 0x23CF, 0x23CF },
        .{ 0x23E9, 0x23F3 },
        .{ 0x23F8, 0x23FA },
        .{ 0x24C2, 0x24C2 },
        .{ 0x25AA, 0x25AB },
        .{ 0x25B6, 0x25B6 },
        .{ 0x25C0, 0x25C0 },
        .{ 0x25FB, 0x25FE },
        .{ 0x2600, 0x2604 },
        .{ 0x260E, 0x260E },
        .{ 0x2611, 0x2611 },
        .{ 0x2614, 0x2615 },
        .{ 0x2618, 0x2618 },
        .{ 0x261D, 0x261D },
        .{ 0x2620, 0x2620 },
        .{ 0x2622, 0x2623 },
        .{ 0x2626, 0x2626 },
        .{ 0x262A, 0x262A },
        .{ 0x262E, 0x262F },
        .{ 0x2638, 0x263A },
        .{ 0x2640, 0x2640 },
        .{ 0x2642, 0x2642 },
        .{ 0x2648, 0x2653 },
        .{ 0x265F, 0x2660 },
        .{ 0x2663, 0x2663 },
        .{ 0x2665, 0x2666 },
        .{ 0x2668, 0x2668 },
        .{ 0x267B, 0x267B },
        .{ 0x267E, 0x267F },
        .{ 0x2692, 0x2697 },
        .{ 0x2699, 0x2699 },
        .{ 0x269B, 0x269C },
        .{ 0x26A0, 0x26A1 },
        .{ 0x26A7, 0x26A7 },
        .{ 0x26AA, 0x26AB },
        .{ 0x26B0, 0x26B1 },
        .{ 0x26BD, 0x26BE },
        .{ 0x26C4, 0x26C5 },
        .{ 0x26CE, 0x26CF },
        .{ 0x26D1, 0x26D1 },
        .{ 0x26D3, 0x26D4 },
        .{ 0x26E9, 0x26EA },
        .{ 0x26F0, 0x26F5 },
        .{ 0x26F7, 0x26FA },
        .{ 0x26FD, 0x26FD },
        .{ 0x2702, 0x2702 },
        .{ 0x2705, 0x2705 },
        .{ 0x2708, 0x270D },
        .{ 0x270F, 0x270F },
        .{ 0x2712, 0x2712 },
        .{ 0x2714, 0x2714 },
        .{ 0x2716, 0x2716 },
        .{ 0x271D, 0x271D },
        .{ 0x2721, 0x2721 },
        .{ 0x2728, 0x2728 },
        .{ 0x2733, 0x2734 },
        .{ 0x2744, 0x2744 },
        .{ 0x2747, 0x2747 },
        .{ 0x274C, 0x274C },
        .{ 0x274E, 0x274E },
        .{ 0x2753, 0x2755 },
        .{ 0x2757, 0x2757 },
        .{ 0x2763, 0x2764 },
        .{ 0x2795, 0x2797 },
        .{ 0x27A1, 0x27A1 },
        .{ 0x27B0, 0x27B0 },
        .{ 0x27BF, 0x27BF },
        .{ 0x2934, 0x2935 },
        .{ 0x2B05, 0x2B07 },
        .{ 0x2B1B, 0x2B1C },
        .{ 0x2B50, 0x2B50 },
        .{ 0x2B55, 0x2B55 },
        .{ 0x3030, 0x3030 },
        .{ 0x303D, 0x303D },
        .{ 0x3297, 0x3297 },
        .{ 0x3299, 0x3299 },
        .{ 0x1F000, 0x1F02F }, // Mahjong tiles
        .{ 0x1F0A0, 0x1F0FF }, // Playing cards
        .{ 0x1F100, 0x1F1FF }, // Enclosed alphanumeric supplement (incl. RI)
        .{ 0x1F200, 0x1F2FF }, // Enclosed ideographic supplement
        .{ 0x1F300, 0x1F9FF }, // Main emoji range
        .{ 0x1FA00, 0x1FA6F }, // Chess symbols
        .{ 0x1FA70, 0x1FAFF }, // Symbols extended-A
    };

    // ── InCB=Consonant (Indic_Conjunct_Break, Unicode 15.0+) ─────────────────────────────────────
    // Source: DerivedCoreProperties.txt (Unicode 15.1), InCB=Consonant.
    // These are Indic consonants that can form conjuncts via a virama (InCB=Linker).
    // GB9c: Consonant [Extend|Linker]* Linker [Extend|Linker]* × Consonant
    const incb_consonant = [_][2]u21{
        .{ 0x0915, 0x0939 }, // Devanagari consonants KA..HA
        .{ 0x0958, 0x095F }, // Devanagari extended consonants
        .{ 0x0978, 0x097F }, // Devanagari newer consonants
        .{ 0x0985, 0x098C }, // Bengali consonants
        .{ 0x098F, 0x0990 },
        .{ 0x0993, 0x09A8 },
        .{ 0x09AA, 0x09B0 },
        .{ 0x09B2, 0x09B2 },
        .{ 0x09B6, 0x09B9 },
        .{ 0x09DC, 0x09DD },
        .{ 0x09DF, 0x09E1 },
        .{ 0x0A05, 0x0A0A }, // Gurmukhi consonants
        .{ 0x0A0F, 0x0A10 },
        .{ 0x0A13, 0x0A28 },
        .{ 0x0A2A, 0x0A30 },
        .{ 0x0A32, 0x0A33 },
        .{ 0x0A35, 0x0A36 },
        .{ 0x0A38, 0x0A39 },
        .{ 0x0A59, 0x0A5C },
        .{ 0x0A5E, 0x0A5E },
        .{ 0x0A85, 0x0A8D }, // Gujarati consonants
        .{ 0x0A8F, 0x0A91 },
        .{ 0x0A93, 0x0AA8 },
        .{ 0x0AAA, 0x0AB0 },
        .{ 0x0AB2, 0x0AB3 },
        .{ 0x0AB5, 0x0AB9 },
        .{ 0x0AE0, 0x0AE1 },
        .{ 0x0B05, 0x0B0C }, // Oriya consonants
        .{ 0x0B0F, 0x0B10 },
        .{ 0x0B13, 0x0B28 },
        .{ 0x0B2A, 0x0B30 },
        .{ 0x0B32, 0x0B33 },
        .{ 0x0B35, 0x0B39 },
        .{ 0x0B5C, 0x0B5D },
        .{ 0x0B5F, 0x0B61 },
        .{ 0x0B71, 0x0B71 },
        .{ 0x0B83, 0x0B83 }, // Tamil
        .{ 0x0B85, 0x0B8A },
        .{ 0x0B8E, 0x0B90 },
        .{ 0x0B92, 0x0B95 },
        .{ 0x0B99, 0x0B9A },
        .{ 0x0B9C, 0x0B9C },
        .{ 0x0B9E, 0x0B9F },
        .{ 0x0BA3, 0x0BA4 },
        .{ 0x0BA8, 0x0BAA },
        .{ 0x0BAE, 0x0BB9 },
        .{ 0x0C05, 0x0C0C }, // Telugu consonants
        .{ 0x0C0E, 0x0C10 },
        .{ 0x0C12, 0x0C28 },
        .{ 0x0C2A, 0x0C39 },
        .{ 0x0C3D, 0x0C3D },
        .{ 0x0C58, 0x0C5A },
        .{ 0x0C5D, 0x0C5D },
        .{ 0x0C60, 0x0C61 },
        .{ 0x0C80, 0x0C80 }, // Kannada
        .{ 0x0C85, 0x0C8C },
        .{ 0x0C8E, 0x0C90 },
        .{ 0x0C92, 0x0CA8 },
        .{ 0x0CAA, 0x0CB3 },
        .{ 0x0CB5, 0x0CB9 },
        .{ 0x0CBD, 0x0CBD },
        .{ 0x0CDD, 0x0CDE },
        .{ 0x0CE0, 0x0CE1 },
        .{ 0x0D04, 0x0D0C }, // Malayalam consonants
        .{ 0x0D0E, 0x0D10 },
        .{ 0x0D12, 0x0D3A },
        .{ 0x0D3D, 0x0D3D },
        .{ 0x0D54, 0x0D56 },
        .{ 0x0D60, 0x0D61 },
        .{ 0x0D7A, 0x0D7F },
    };

    // InCB=Linker: viramas that form conjuncts between consonants.
    const incb_linker = [_][2]u21{
        .{ 0x094D, 0x094D }, // Devanagari virama
        .{ 0x09CD, 0x09CD }, // Bengali virama
        .{ 0x0A4D, 0x0A4D }, // Gurmukhi virama
        .{ 0x0ACD, 0x0ACD }, // Gujarati virama
        .{ 0x0B4D, 0x0B4D }, // Oriya virama
        .{ 0x0BCD, 0x0BCD }, // Tamil virama
        .{ 0x0C4D, 0x0C4D }, // Telugu virama
        .{ 0x0CCD, 0x0CCD }, // Kannada virama
        .{ 0x0D3B, 0x0D3C }, // Malayalam vowel signs (function as viramas)
        .{ 0x0D4D, 0x0D4D }, // Malayalam virama
    };

    // InCB=Extend: combining marks that can appear between consonant and linker in a conjunct.
    const incb_extend = [_][2]u21{
        .{ 0x0300, 0x036F }, // generic combining diacritics
        .{ 0x0981, 0x0981 }, // Bengali anusvara
        .{ 0x0A01, 0x0A02 }, // Gurmukhi
        .{ 0x0A70, 0x0A71 },
        .{ 0x0A81, 0x0A82 }, // Gujarati
        .{ 0x0B01, 0x0B01 }, // Oriya
        .{ 0x0B82, 0x0B82 }, // Tamil
        .{ 0x0C00, 0x0C00 }, // Telugu
        .{ 0x0C04, 0x0C04 },
        .{ 0x0C81, 0x0C81 }, // Kannada
        .{ 0x0D00, 0x0D01 }, // Malayalam
        .{ 0x0D81, 0x0D81 }, // Sinhala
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
