//! CP437 (the IBM-PC / VGA-text character set) encoder: map a Unicode code point to its CP437 byte.
//!
//! prism's cells hold Unicode semantically; a terminal/UTF-8 backend emits that UTF-8 directly, but a
//! VGA-text backend (writing char+attribute bytes to video memory — plausible for Enix on old iron)
//! needs the single *byte* CP437 uses for each glyph. This is that mapping, for the glyphs prism's
//! controls emit on the `.cp437` tier: printable ASCII (identity), the single and double box-drawing sets
//! (frames, tees, crosses), the shade/block characters, and the pointer/arrow glyphs. CP437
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
        // tees + crosses (single, then double)
        0x251C => 0xC3, // ├
        0x2524 => 0xB4, // ┤
        0x252C => 0xC2, // ┬
        0x2534 => 0xC1, // ┴
        0x253C => 0xC5, // ┼
        0x2560 => 0xCC, // ╠
        0x2563 => 0xB9, // ╣
        0x2566 => 0xCB, // ╦
        0x2569 => 0xCA, // ╩
        0x256C => 0xCE, // ╬
        // shades + blocks
        0x2591 => 0xB0, // ░
        0x2592 => 0xB1, // ▒
        0x2593 => 0xB2, // ▓
        0x2588 => 0xDB, // █
        0x2584 => 0xDC, // ▄
        0x258C => 0xDD, // ▌
        0x2590 => 0xDE, // ▐
        0x2580 => 0xDF, // ▀
        0x25A0 => 0xFE, // ■
        // pointers + arrows (CP437's low control range doubles as glyphs)
        0x25BA => 0x10, // ►
        0x25C4 => 0x11, // ◄
        0x25B2 => 0x1E, // ▲
        0x25BC => 0x1F, // ▼
        0x2191 => 0x18, // ↑
        0x2193 => 0x19, // ↓
        0x2192 => 0x1A, // →
        0x2190 => 0x1B, // ←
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

test "cp437: every glyph the .cp437 tier relies on encodes to its CP437 byte, not '?'" {
    const cases = [_]struct { cp: u21, byte: u8 }{
        .{ .cp = '▲', .byte = 0x1E },
        .{ .cp = '▼', .byte = 0x1F },
        .{ .cp = '►', .byte = 0x10 },
        .{ .cp = '◄', .byte = 0x11 },
        .{ .cp = '░', .byte = 0xB0 },
        .{ .cp = '▒', .byte = 0xB1 },
        .{ .cp = '▓', .byte = 0xB2 },
        .{ .cp = '█', .byte = 0xDB },
        .{ .cp = '├', .byte = 0xC3 },
        .{ .cp = '┤', .byte = 0xB4 },
        .{ .cp = '┬', .byte = 0xC2 },
        .{ .cp = '┴', .byte = 0xC1 },
        .{ .cp = '┼', .byte = 0xC5 },
        .{ .cp = '╠', .byte = 0xCC },
        .{ .cp = '╣', .byte = 0xB9 },
        .{ .cp = '╦', .byte = 0xCB },
        .{ .cp = '╩', .byte = 0xCA },
        .{ .cp = '╬', .byte = 0xCE },
        .{ .cp = '↑', .byte = 0x18 },
        .{ .cp = '↓', .byte = 0x19 },
        .{ .cp = '→', .byte = 0x1A },
        .{ .cp = '←', .byte = 0x1B },
        .{ .cp = '■', .byte = 0xFE },
    };
    for (cases) |c| try testing.expectEqual(c.byte, encode(c.cp));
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
