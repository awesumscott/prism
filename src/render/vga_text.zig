//! VGA text-mode present strategy — the sibling of the ANSI compositor: instead of diffing a `Surface`
//! into escape bytes for a terminal, encode it into IBM-PC text-mode words (one 16-bit char+attribute
//! cell) for a bare-metal console. This is what the Enix VGA backend writes to video memory; it's pure
//! (no syscalls), so it lives here in `render/` and is host-tested. Uses the CP437 encoder (`text`),
//! since VGA text is CP437 + single-byte/width-1 — pair it with the `.cp437` glyph tier so controls
//! emit box-drawing (mapped to CP437 bytes) and avoid glyphs CP437 lacks (ballot boxes, wide CJK).

const std = @import("std");
const core = @import("../core/core.zig");
const cp437 = @import("../text/text.zig").cp437;
const Surface = core.Surface;
const Color = core.Color;

/// VGA text-mode colour order (≠ prism's `Color` order): 0=black 1=blue 2=green 3=cyan 4=red 5=magenta
/// 6=brown 7=light-grey. `.default` foreground reads as light-grey, default background as black.
fn vgaColor(c: Color, comptime is_bg: bool) u4 {
    return switch (c) {
        .default => if (is_bg) 0 else 7,
        .black => 0,
        .blue => 1,
        .green => 2,
        .cyan => 3,
        .red => 4,
        .magenta => 5,
        .yellow => 6,
        .white => 7,
    };
}

/// Encode `surface` into a VGA text-mode word buffer: `vram[y*w + x] = (attribute << 8) | cp437_byte`.
/// `vram` must hold ≥ `surface.w * surface.h` words. Wide-glyph continuation cells and code points CP437
/// can't represent become spaces / `'?'`. A VGA backend points `vram` at video memory and calls this.
pub fn presentVgaText(surface: *const Surface, vram: []u16) void {
    var y: u16 = 0;
    while (y < surface.h) : (y += 1) {
        var x: u16 = 0;
        while (x < surface.w) : (x += 1) {
            const idx = @as(usize, y) * surface.w + x;
            if (idx >= vram.len) return;
            const cell = surface.at(x, y);
            const ch: u8 = if (cell.cont) ' ' else cp437.encodeCluster(cell.glyph());
            const attr: u8 = (@as(u8, vgaColor(cell.bg, true)) << 4) | vgaColor(cell.fg, false);
            vram[idx] = (@as(u16, attr) << 8) | ch;
        }
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const Border = @import("../controls/controls.zig").Border;
const TextBlock = @import("../controls/controls.zig").TextBlock;

test "presentVgaText: cells become CP437 char + VGA attribute words" {
    const restore = core.glyphs.force(.cp437); // box-drawing available, no ballot box (a VGA-text console)
    defer restore.restore();
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    bd.fg = .cyan;
    _ = bd.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    bd.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 3 });
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    bd.control.render(&s);

    var vram: [4 * 3]u16 = undefined;
    presentVgaText(&s, &vram);
    // top-left corner ┌ → CP437 0xDA, attribute = cyan-on-black = 0x03
    try testing.expectEqual(@as(u8, 0xDA), @as(u8, @truncate(vram[0])));
    try testing.expectEqual(@as(u8, 0x03), @as(u8, @truncate(vram[0] >> 8)));
    try testing.expectEqual(@as(u8, 0xC4), @as(u8, @truncate(vram[1]))); // a horizontal run ─ → 0xC4
    try testing.expectEqual(@as(u8, 'h'), @as(u8, @truncate(vram[4 + 1]))); // interior 'h' stays ASCII
}
