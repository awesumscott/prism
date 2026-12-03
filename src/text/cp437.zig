//! CP437 (the IBM-PC / VGA-text character set) encoder: map a Unicode code point to its CP437 byte.
//!
//! prism's cells hold Unicode semantically; a terminal/UTF-8 backend emits that UTF-8 directly, but a
//! VGA-text backend (writing char+attribute bytes to video memory — plausible for Enix on old iron)
//! needs the single *byte* CP437 uses for each glyph. This is that mapping, for the glyphs prism's
//! controls actually emit: printable ASCII (identity) + the single and double box-drawing sets. CP437
//! is single-byte / width-1, so anything it can't represent (wide CJK, emoji, ballot boxes) → '?'.
//! (Controls already avoid those on the `.cp437` tier — see `core/glyphs.zig` — so a Border's `─`/`═`
//! cells map cleanly while a Checkbox is already using `[ ]`/`[x]`.)
//!
//! This is the reusable encoder; the VGA backend that calls it (setting `glyphs` to `.cp437` and writing
//! these bytes to video memory) is separate. The mapping is the load-bearing, host-testable part.

const std = @import("std");

/// CP437 byte for `cp`, or `'?'` if CP437 can't represent it.
pub fn encode(cp: u21) u8 {
    if (cp >= 0x20 and cp < 0x7f) return @intCast(cp); // printable ASCII is identity in CP437
    return switch (cp) {
        // single box-drawing (U+2500 block) → CP437 0xB3..0xDA
        0x2500 => 0xC4, // ─
        0x2502 => 0xB3, // │
        0x250C => 0xDA, // ┌
        0x2510 => 0xBF, // ┐
        0x2514 => 0xC0, // └
        0x2518 => 0xD9, // ┘
        // double box-drawing (U+2550 block) → CP437 0xBA..0xCD
        0x2550 => 0xCD, // ═
        0x2551 => 0xBA, // ║
        0x2554 => 0xC9, // ╔
        0x2557 => 0xBB, // ╗
        0x255A => 0xC8, // ╚
        0x255D => 0xBC, // ╝
        else => '?',
    };
}

/// CP437 byte for the first code point of a UTF-8 grapheme cluster (a cell's `glyph()`); invalid UTF-8
/// or an empty cluster → '?'.
pub fn encodeCluster(bytes: []const u8) u8 {
    if (bytes.len == 0) return '?';
    const n = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return '?';
    if (n > bytes.len) return '?';
    var it = (std.unicode.Utf8View.init(bytes[0..n]) catch return '?').iterator();
    const cp = it.nextCodepoint() orelse return '?';
    return encode(cp);
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "cp437: ASCII is identity; the box-drawing glyphs map to their CP437 bytes; rest → '?'" {
    try testing.expectEqual(@as(u8, 'A'), encode('A'));
    try testing.expectEqual(@as(u8, 0xC4), encode('─'));
    try testing.expectEqual(@as(u8, 0xB3), encode('│'));
    try testing.expectEqual(@as(u8, 0xDA), encode('┌'));
    try testing.expectEqual(@as(u8, 0xCD), encode('═'));
    try testing.expectEqual(@as(u8, 0xC9), encode('╔'));
    try testing.expectEqual(@as(u8, 0xBA), encode('║'));
    try testing.expectEqual(@as(u8, '?'), encode('☑')); // ballot box: not in CP437
    try testing.expectEqual(@as(u8, '?'), encode('日')); // wide: not in CP437
}

test "cp437: encodeCluster decodes the cluster's first code point" {
    try testing.expectEqual(@as(u8, 0xC4), encodeCluster("─"));
    try testing.expectEqual(@as(u8, 'x'), encodeCluster("x"));
    try testing.expectEqual(@as(u8, '?'), encodeCluster("")); // empty (e.g. a continuation cell)
}

test "cp437: encodeCluster maps an invalid UTF-8 sequence to '?' (an overlong 'A' is not 'A')" {
    try testing.expectEqual(@as(u8, '?'), encodeCluster("\xc1\x81")); // overlong U+0041
    try testing.expectEqual(@as(u8, '?'), encodeCluster("\xc3\x28")); // bad continuation
    try testing.expectEqual(@as(u8, '?'), encodeCluster("\xed\xa0\x80")); // surrogate half
    try testing.expectEqual(@as(u8, '?'), encodeCluster("\xe6\x97")); // cut short
}
