//! Cell → framebuffer present strategy: rasterize a cell `Surface` into a pixel framebuffer with a
//! bitmap font. The third present sibling (ANSI compositor → terminal; `vga_text` → text-mode words;
//! this → linear pixels). It's the **cheap Enix console path**: it reuses the entire cell render path
//! and needs no proportional metrics / shaping — just a fixed-cell font. Pure (no syscalls), host-tested;
//! the Enix backend points `Framebuffer.pixels` at the mapped GOP/VESA framebuffer and supplies a fuller
//! font. See docs/rendering-projections.md.

const std = @import("std");
const core = @import("../core/core.zig");
const Surface = core.Surface;
const Color = core.Color;

/// A linear 32-bit framebuffer (`0x00RRGGBB`), `pitch` pixels per row (stride, ≥ width).
pub const Framebuffer = struct {
    pixels: []u32,
    width: u32,
    height: u32,
    pitch: u32,
};

/// A fixed-cell bitmap font. `glyph(cp)` returns up to 16 row bitmaps (bit 7 = leftmost pixel); the
/// first `cell_h` are used, the first `cell_w` bits of each. `cell_w` ≤ 8 (one byte per row).
pub const BitmapFont = struct {
    cell_w: u8,
    cell_h: u8,
    glyph: *const fn (cp: u21) [16]u8,
};

/// Map a `Color` to a palette index 0..7 (ANSI order). `default` ⇒ black background / light-grey text.
pub fn paletteIndex(c: Color, is_bg: bool) u3 {
    return switch (c) {
        .default => if (is_bg) 0 else 7,
        .black => 0,
        .red => 1,
        .green => 2,
        .yellow => 3,
        .blue => 4,
        .magenta => 5,
        .cyan => 6,
        .white => 7,
    };
}

/// The classic dim 8-colour VGA/ANSI palette as `0x00RRGGBB`, indexed by `paletteIndex`.
pub const default_palette = [8]u32{
    0x000000, 0xAA0000, 0x00AA00, 0xAA5500, 0x0000AA, 0xAA00AA, 0x00AAAA, 0xAAAAAA,
};

fn firstCp(bytes: []const u8) u21 {
    if (bytes.len == 0) return ' ';
    const n = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return '?';
    if (n > bytes.len) return '?';
    return std.unicode.utf8Decode(bytes[0..n]) catch '?';
}

/// Blit `surface` into `fb` using `font` and `palette`. Each cell becomes a `cell_w × cell_h` block at
/// `(x·cell_w, y·cell_h)`: glyph bits → foreground, the rest → background. A continuation cell (the right
/// half of a wide glyph) paints background; the wide glyph is drawn in its own (left) cell, clipped —
/// width-1 console fonts (the cell-on-framebuffer case) don't hit that.
pub fn present(surface: *const Surface, fb: Framebuffer, font: BitmapFont, palette: *const [8]u32) void {
    var y: u16 = 0;
    while (y < surface.h) : (y += 1) {
        var x: u16 = 0;
        while (x < surface.w) : (x += 1) {
            const cell = surface.at(x, y);
            const rows = if (cell.cont) [_]u8{0} ** 16 else font.glyph(firstCp(cell.glyph()));
            const fg = palette[paletteIndex(cell.fg, false)];
            const bg = palette[paletteIndex(cell.bg, true)];
            const base_x = @as(u32, x) * font.cell_w;
            const base_y = @as(u32, y) * font.cell_h;
            var gy: u8 = 0;
            while (gy < font.cell_h) : (gy += 1) {
                const py = base_y + gy;
                if (py >= fb.height) break;
                const row = rows[gy];
                var gx: u8 = 0;
                while (gx < font.cell_w) : (gx += 1) {
                    const px = base_x + gx;
                    if (px >= fb.width) break;
                    const on = (row >> @intCast(7 - gx)) & 1 != 0;
                    fb.pixels[py * fb.pitch + px] = if (on) fg else bg;
                }
            }
        }
    }
}

// ── a minimal built-in 8×8 font ─────────────────────────────────────────────────────────────────────
// Enough to render the box-drawing frames legibly + a recognizable "tofu" box for anything else; the
// Enix backend supplies a full console font. Each glyph is 8 rows, bit 7 = leftmost pixel.
fn pad(rows: [8]u8) [16]u8 {
    return rows ++ [_]u8{0} ** 8;
}
fn glyph8x8(cp: u21) [16]u8 {
    return switch (cp) {
        ' ', 0 => pad(.{ 0, 0, 0, 0, 0, 0, 0, 0 }),
        '─' => pad(.{ 0, 0, 0, 0xFF, 0, 0, 0, 0 }),
        '│' => pad(.{ 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10 }),
        '┌' => pad(.{ 0, 0, 0, 0x1F, 0x10, 0x10, 0x10, 0x10 }),
        '┐' => pad(.{ 0, 0, 0, 0xF0, 0x10, 0x10, 0x10, 0x10 }),
        '└' => pad(.{ 0x10, 0x10, 0x10, 0x1F, 0, 0, 0, 0 }),
        '┘' => pad(.{ 0x10, 0x10, 0x10, 0xF0, 0, 0, 0, 0 }),
        else => if (cp >= 0x20 and cp != 0x7f)
            pad(.{ 0xFF, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0xFF }) // tofu box for not-yet-fonted glyphs
        else
            pad(.{ 0, 0, 0, 0, 0, 0, 0, 0 }),
    };
}

/// The built-in stub font (box-drawing + a tofu fallback). A real backend replaces it with a full font.
pub const font8x8 = BitmapFont{ .cell_w = 8, .cell_h = 8, .glyph = glyph8x8 };

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "present: blits a cell's glyph into the framebuffer with fg/bg colours" {
    var s = try Surface.init(testing.allocator, 2, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(0, 0, "─", 1, .red, .default); // a horizontal line, red on default(black); cell 1 = blank

    var pixels = [_]u32{0} ** (16 * 8); // 2 cells × 8px wide, 8px tall
    const fb = Framebuffer{ .pixels = &pixels, .width = 16, .height = 8, .pitch = 16 };
    present(&s, fb, font8x8, &default_palette);

    const red = default_palette[paletteIndex(.red, false)];
    const black = default_palette[paletteIndex(.default, true)];
    // ─ has its line on row 3 spanning all 8 columns of cell 0 ⇒ red
    var x: u32 = 0;
    while (x < 8) : (x += 1) try testing.expectEqual(red, pixels[3 * 16 + x]);
    // row 0 of cell 0 is background (black)
    x = 0;
    while (x < 8) : (x += 1) try testing.expectEqual(black, pixels[0 * 16 + x]);
    // cell 1 is a blank space ⇒ all background, including on the line row
    try testing.expectEqual(black, pixels[3 * 16 + 8]);
}
