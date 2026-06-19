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

// ── the built-in 8×8 font ───────────────────────────────────────────────────────────────────────────
// Printable ASCII (0x20–0x7E) is a REAL legible bitmap font + the box-drawing frames Border/chrome use
// + a recognizable "tofu" box for anything else. Each glyph is 8 rows, **bit 7 = leftmost pixel** (the
// `BitmapFont` MSB-first convention; `present` reads `row >> (7-gx)`).
//
// SOURCE of the ASCII glyphs: the classic 8×8 PC/VGA ROM font, via Daniel Hepper's `font8x8` project's
// `font8x8_basic` table (https://github.com/dhepper/font8x8) — PUBLIC DOMAIN (derived from Marcel
// Sondaar's public-domain VGA ROM font / the IBM PC BIOS font). The bytes are transcribed VERBATIM, with
// one mechanical transform: font8x8 stores each row LSB-first (bit 0 = leftmost pixel); this `BitmapFont`
// is MSB-first (bit 7 = leftmost), so every byte is bit-reversed (done once, offline; the table below is
// the post-reversal data). No letterform was invented — bit-reverse any row and you recover font8x8's.
fn pad(rows: [8]u8) [16]u8 {
    return rows ++ [_]u8{0} ** 8;
}

/// font8x8_basic, bit-reversed to MSB-first, indexed by `cp - 0x20` (0x20 ' ' .. 0x7E '~').
const ascii8x8 = [_][8]u8{
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // 0x20 ' '
    .{ 0x18, 0x3C, 0x3C, 0x18, 0x18, 0x00, 0x18, 0x00 }, // 0x21 '!'
    .{ 0x6C, 0x6C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // 0x22 '"'
    .{ 0x6C, 0x6C, 0xFE, 0x6C, 0xFE, 0x6C, 0x6C, 0x00 }, // 0x23 '#'
    .{ 0x30, 0x7C, 0xC0, 0x78, 0x0C, 0xF8, 0x30, 0x00 }, // 0x24 '$'
    .{ 0x00, 0xC6, 0xCC, 0x18, 0x30, 0x66, 0xC6, 0x00 }, // 0x25 '%'
    .{ 0x38, 0x6C, 0x38, 0x76, 0xDC, 0xCC, 0x76, 0x00 }, // 0x26 '&'
    .{ 0x60, 0x60, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00 }, // 0x27 '\''
    .{ 0x18, 0x30, 0x60, 0x60, 0x60, 0x30, 0x18, 0x00 }, // 0x28 '('
    .{ 0x60, 0x30, 0x18, 0x18, 0x18, 0x30, 0x60, 0x00 }, // 0x29 ')'
    .{ 0x00, 0x66, 0x3C, 0xFF, 0x3C, 0x66, 0x00, 0x00 }, // 0x2A '*'
    .{ 0x00, 0x30, 0x30, 0xFC, 0x30, 0x30, 0x00, 0x00 }, // 0x2B '+'
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x30, 0x30, 0x60 }, // 0x2C ','
    .{ 0x00, 0x00, 0x00, 0xFC, 0x00, 0x00, 0x00, 0x00 }, // 0x2D '-'
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x30, 0x30, 0x00 }, // 0x2E '.'
    .{ 0x06, 0x0C, 0x18, 0x30, 0x60, 0xC0, 0x80, 0x00 }, // 0x2F '/'
    .{ 0x7C, 0xC6, 0xCE, 0xDE, 0xF6, 0xE6, 0x7C, 0x00 }, // 0x30 '0'
    .{ 0x30, 0x70, 0x30, 0x30, 0x30, 0x30, 0xFC, 0x00 }, // 0x31 '1'
    .{ 0x78, 0xCC, 0x0C, 0x38, 0x60, 0xCC, 0xFC, 0x00 }, // 0x32 '2'
    .{ 0x78, 0xCC, 0x0C, 0x38, 0x0C, 0xCC, 0x78, 0x00 }, // 0x33 '3'
    .{ 0x1C, 0x3C, 0x6C, 0xCC, 0xFE, 0x0C, 0x1E, 0x00 }, // 0x34 '4'
    .{ 0xFC, 0xC0, 0xF8, 0x0C, 0x0C, 0xCC, 0x78, 0x00 }, // 0x35 '5'
    .{ 0x38, 0x60, 0xC0, 0xF8, 0xCC, 0xCC, 0x78, 0x00 }, // 0x36 '6'
    .{ 0xFC, 0xCC, 0x0C, 0x18, 0x30, 0x30, 0x30, 0x00 }, // 0x37 '7'
    .{ 0x78, 0xCC, 0xCC, 0x78, 0xCC, 0xCC, 0x78, 0x00 }, // 0x38 '8'
    .{ 0x78, 0xCC, 0xCC, 0x7C, 0x0C, 0x18, 0x70, 0x00 }, // 0x39 '9'
    .{ 0x00, 0x30, 0x30, 0x00, 0x00, 0x30, 0x30, 0x00 }, // 0x3A ':'
    .{ 0x00, 0x30, 0x30, 0x00, 0x00, 0x30, 0x30, 0x60 }, // 0x3B ';'
    .{ 0x18, 0x30, 0x60, 0xC0, 0x60, 0x30, 0x18, 0x00 }, // 0x3C '<'
    .{ 0x00, 0x00, 0xFC, 0x00, 0x00, 0xFC, 0x00, 0x00 }, // 0x3D '='
    .{ 0x60, 0x30, 0x18, 0x0C, 0x18, 0x30, 0x60, 0x00 }, // 0x3E '>'
    .{ 0x78, 0xCC, 0x0C, 0x18, 0x30, 0x00, 0x30, 0x00 }, // 0x3F '?'
    .{ 0x7C, 0xC6, 0xDE, 0xDE, 0xDE, 0xC0, 0x78, 0x00 }, // 0x40 '@'
    .{ 0x30, 0x78, 0xCC, 0xCC, 0xFC, 0xCC, 0xCC, 0x00 }, // 0x41 'A'
    .{ 0xFC, 0x66, 0x66, 0x7C, 0x66, 0x66, 0xFC, 0x00 }, // 0x42 'B'
    .{ 0x3C, 0x66, 0xC0, 0xC0, 0xC0, 0x66, 0x3C, 0x00 }, // 0x43 'C'
    .{ 0xF8, 0x6C, 0x66, 0x66, 0x66, 0x6C, 0xF8, 0x00 }, // 0x44 'D'
    .{ 0xFE, 0x62, 0x68, 0x78, 0x68, 0x62, 0xFE, 0x00 }, // 0x45 'E'
    .{ 0xFE, 0x62, 0x68, 0x78, 0x68, 0x60, 0xF0, 0x00 }, // 0x46 'F'
    .{ 0x3C, 0x66, 0xC0, 0xC0, 0xCE, 0x66, 0x3E, 0x00 }, // 0x47 'G'
    .{ 0xCC, 0xCC, 0xCC, 0xFC, 0xCC, 0xCC, 0xCC, 0x00 }, // 0x48 'H'
    .{ 0x78, 0x30, 0x30, 0x30, 0x30, 0x30, 0x78, 0x00 }, // 0x49 'I'
    .{ 0x1E, 0x0C, 0x0C, 0x0C, 0xCC, 0xCC, 0x78, 0x00 }, // 0x4A 'J'
    .{ 0xE6, 0x66, 0x6C, 0x78, 0x6C, 0x66, 0xE6, 0x00 }, // 0x4B 'K'
    .{ 0xF0, 0x60, 0x60, 0x60, 0x62, 0x66, 0xFE, 0x00 }, // 0x4C 'L'
    .{ 0xC6, 0xEE, 0xFE, 0xFE, 0xD6, 0xC6, 0xC6, 0x00 }, // 0x4D 'M'
    .{ 0xC6, 0xE6, 0xF6, 0xDE, 0xCE, 0xC6, 0xC6, 0x00 }, // 0x4E 'N'
    .{ 0x38, 0x6C, 0xC6, 0xC6, 0xC6, 0x6C, 0x38, 0x00 }, // 0x4F 'O'
    .{ 0xFC, 0x66, 0x66, 0x7C, 0x60, 0x60, 0xF0, 0x00 }, // 0x50 'P'
    .{ 0x78, 0xCC, 0xCC, 0xCC, 0xDC, 0x78, 0x1C, 0x00 }, // 0x51 'Q'
    .{ 0xFC, 0x66, 0x66, 0x7C, 0x6C, 0x66, 0xE6, 0x00 }, // 0x52 'R'
    .{ 0x78, 0xCC, 0xE0, 0x70, 0x1C, 0xCC, 0x78, 0x00 }, // 0x53 'S'
    .{ 0xFC, 0xB4, 0x30, 0x30, 0x30, 0x30, 0x78, 0x00 }, // 0x54 'T'
    .{ 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xFC, 0x00 }, // 0x55 'U'
    .{ 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0x78, 0x30, 0x00 }, // 0x56 'V'
    .{ 0xC6, 0xC6, 0xC6, 0xD6, 0xFE, 0xEE, 0xC6, 0x00 }, // 0x57 'W'
    .{ 0xC6, 0xC6, 0x6C, 0x38, 0x38, 0x6C, 0xC6, 0x00 }, // 0x58 'X'
    .{ 0xCC, 0xCC, 0xCC, 0x78, 0x30, 0x30, 0x78, 0x00 }, // 0x59 'Y'
    .{ 0xFE, 0xC6, 0x8C, 0x18, 0x32, 0x66, 0xFE, 0x00 }, // 0x5A 'Z'
    .{ 0x78, 0x60, 0x60, 0x60, 0x60, 0x60, 0x78, 0x00 }, // 0x5B '['
    .{ 0xC0, 0x60, 0x30, 0x18, 0x0C, 0x06, 0x02, 0x00 }, // 0x5C '\\'
    .{ 0x78, 0x18, 0x18, 0x18, 0x18, 0x18, 0x78, 0x00 }, // 0x5D ']'
    .{ 0x10, 0x38, 0x6C, 0xC6, 0x00, 0x00, 0x00, 0x00 }, // 0x5E '^'
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF }, // 0x5F '_'
    .{ 0x30, 0x30, 0x18, 0x00, 0x00, 0x00, 0x00, 0x00 }, // 0x60 '`'
    .{ 0x00, 0x00, 0x78, 0x0C, 0x7C, 0xCC, 0x76, 0x00 }, // 0x61 'a'
    .{ 0xE0, 0x60, 0x60, 0x7C, 0x66, 0x66, 0xDC, 0x00 }, // 0x62 'b'
    .{ 0x00, 0x00, 0x78, 0xCC, 0xC0, 0xCC, 0x78, 0x00 }, // 0x63 'c'
    .{ 0x1C, 0x0C, 0x0C, 0x7C, 0xCC, 0xCC, 0x76, 0x00 }, // 0x64 'd'
    .{ 0x00, 0x00, 0x78, 0xCC, 0xFC, 0xC0, 0x78, 0x00 }, // 0x65 'e'
    .{ 0x38, 0x6C, 0x60, 0xF0, 0x60, 0x60, 0xF0, 0x00 }, // 0x66 'f'
    .{ 0x00, 0x00, 0x76, 0xCC, 0xCC, 0x7C, 0x0C, 0xF8 }, // 0x67 'g'
    .{ 0xE0, 0x60, 0x6C, 0x76, 0x66, 0x66, 0xE6, 0x00 }, // 0x68 'h'
    .{ 0x30, 0x00, 0x70, 0x30, 0x30, 0x30, 0x78, 0x00 }, // 0x69 'i'
    .{ 0x0C, 0x00, 0x0C, 0x0C, 0x0C, 0xCC, 0xCC, 0x78 }, // 0x6A 'j'
    .{ 0xE0, 0x60, 0x66, 0x6C, 0x78, 0x6C, 0xE6, 0x00 }, // 0x6B 'k'
    .{ 0x70, 0x30, 0x30, 0x30, 0x30, 0x30, 0x78, 0x00 }, // 0x6C 'l'
    .{ 0x00, 0x00, 0xCC, 0xFE, 0xFE, 0xD6, 0xC6, 0x00 }, // 0x6D 'm'
    .{ 0x00, 0x00, 0xF8, 0xCC, 0xCC, 0xCC, 0xCC, 0x00 }, // 0x6E 'n'
    .{ 0x00, 0x00, 0x78, 0xCC, 0xCC, 0xCC, 0x78, 0x00 }, // 0x6F 'o'
    .{ 0x00, 0x00, 0xDC, 0x66, 0x66, 0x7C, 0x60, 0xF0 }, // 0x70 'p'
    .{ 0x00, 0x00, 0x76, 0xCC, 0xCC, 0x7C, 0x0C, 0x1E }, // 0x71 'q'
    .{ 0x00, 0x00, 0xDC, 0x76, 0x66, 0x60, 0xF0, 0x00 }, // 0x72 'r'
    .{ 0x00, 0x00, 0x7C, 0xC0, 0x78, 0x0C, 0xF8, 0x00 }, // 0x73 's'
    .{ 0x10, 0x30, 0x7C, 0x30, 0x30, 0x34, 0x18, 0x00 }, // 0x74 't'
    .{ 0x00, 0x00, 0xCC, 0xCC, 0xCC, 0xCC, 0x76, 0x00 }, // 0x75 'u'
    .{ 0x00, 0x00, 0xCC, 0xCC, 0xCC, 0x78, 0x30, 0x00 }, // 0x76 'v'
    .{ 0x00, 0x00, 0xC6, 0xD6, 0xFE, 0xFE, 0x6C, 0x00 }, // 0x77 'w'
    .{ 0x00, 0x00, 0xC6, 0x6C, 0x38, 0x6C, 0xC6, 0x00 }, // 0x78 'x'
    .{ 0x00, 0x00, 0xCC, 0xCC, 0xCC, 0x7C, 0x0C, 0xF8 }, // 0x79 'y'
    .{ 0x00, 0x00, 0xFC, 0x98, 0x30, 0x64, 0xFC, 0x00 }, // 0x7A 'z'
    .{ 0x1C, 0x30, 0x30, 0xE0, 0x30, 0x30, 0x1C, 0x00 }, // 0x7B '{'
    .{ 0x18, 0x18, 0x18, 0x00, 0x18, 0x18, 0x18, 0x00 }, // 0x7C '|'
    .{ 0xE0, 0x30, 0x30, 0x1C, 0x30, 0x30, 0xE0, 0x00 }, // 0x7D '}'
    .{ 0x76, 0xDC, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // 0x7E '~'
};

fn glyph8x8(cp: u21) [16]u8 {
    // Box-drawing frames (Border/chrome) — kept hand-tuned for clean joins at the 8×8 cell edges.
    switch (cp) {
        '─' => return pad(.{ 0, 0, 0, 0xFF, 0, 0, 0, 0 }),
        '│' => return pad(.{ 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10 }),
        '┌' => return pad(.{ 0, 0, 0, 0x1F, 0x10, 0x10, 0x10, 0x10 }),
        '┐' => return pad(.{ 0, 0, 0, 0xF0, 0x10, 0x10, 0x10, 0x10 }),
        '└' => return pad(.{ 0x10, 0x10, 0x10, 0x1F, 0, 0, 0, 0 }),
        '┘' => return pad(.{ 0x10, 0x10, 0x10, 0xF0, 0, 0, 0, 0 }),
        // Block + shade glyphs (ProgressBar fill/track, generic fills).
        '█' => return pad(.{ 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF }), // U+2588 FULL BLOCK
        '░' => return pad(.{ 0x88, 0x00, 0x22, 0x00, 0x88, 0x00, 0x22, 0x00 }), // U+2591 LIGHT SHADE (~25%)
        '▒' => return pad(.{ 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55 }), // U+2592 MEDIUM SHADE (50%)
        '▓' => return pad(.{ 0x77, 0xFF, 0xDD, 0xFF, 0x77, 0xFF, 0xDD, 0xFF }), // U+2593 DARK SHADE (~75%)
        // Ballot boxes (Checkbox on the .unicode tier).
        '☐' => return pad(.{ 0x00, 0x7E, 0x42, 0x42, 0x42, 0x42, 0x7E, 0x00 }), // U+2610 BALLOT BOX (empty)
        '☑' => return pad(.{ 0x00, 0x7E, 0x66, 0x5A, 0x5A, 0x66, 0x7E, 0x00 }), // U+2611 …WITH CHECK (box + X)
        else => {},
    }
    // Printable ASCII from the transcribed font8x8_basic table.
    if (cp >= 0x20 and cp <= 0x7E) return pad(ascii8x8[cp - 0x20]);
    // NUL / control bytes paint blank; any other (non-ASCII, non-box) glyph gets a tofu box so a
    // not-yet-fonted codepoint is visibly distinct rather than silently invisible.
    if (cp == 0 or cp < 0x20 or cp == 0x7f) return pad(.{ 0, 0, 0, 0, 0, 0, 0, 0 });
    return pad(.{ 0xFF, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0xFF }); // tofu for not-yet-fonted glyphs
}

/// The built-in stub font (box-drawing + a tofu fallback). A real backend replaces it with a full font.
pub const font8x8 = BitmapFont{ .cell_w = 8, .cell_h = 8, .glyph = glyph8x8 };

// ── owner-draw bridge: a cell Surface → a 32-bit DIB pixel buffer ──────────────────────────────────
// The native (USER32) backend owner-draws a composite control — one with NO native widget mapping but its
// own cell render — by rasterizing its cell `Surface` to pixels and blitting that into a child window. The
// rasterization is THIS file's `present` (a fixed-cell font → linear pixels), so the only owner-draw-
// specific logic is *sizing the cell grid to a pixel rect* + *the DIB pixel format contract*. Both are pure
// (no USER32), so they live here, host-tested; win32.zig wraps them with GDI/HWND plumbing.
//
// DIB FORMAT CONTRACT. `present` writes each pixel as a `u32` `0x00RRGGBB`. On little-endian x86/x64 that
// stores in memory as bytes [BB, GG, RR, 00] — which is EXACTLY a 32-bit `BI_RGB` DIB scanline (the OS reads
// blue, green, red, unused). So a `Framebuffer.pixels` buffer is byte-identical to a 32bpp top-down DIB; the
// win32 side passes it to `SetDIBitsToDevice` with `biBitCount=32`, `biCompression=BI_RGB`, and a NEGATIVE
// `biHeight` (top-down, so row 0 of our buffer is the top of the window — matching cell row 0). No per-pixel
// swizzle is needed. (A big-endian host would need a byte swap; Enix's native target is x86, win32 is x86/
// x64 only — asserted by the backend's `comptime` os-tag guard.)

/// The cell-grid dimensions that tile a `w_px × h_px` pixel rect with `font` cells (rounded UP so the
/// last partial cell still has a row/column to paint into; the pixel blit clips the overhang). Returned as
/// `{ cols, rows }`. A zero pixel extent ⇒ zero cells.
pub fn cellGridFor(w_px: u32, h_px: u32, font: BitmapFont) struct { cols: u16, rows: u16 } {
    const cw = @max(@as(u32, 1), font.cell_w);
    const ch = @max(@as(u32, 1), font.cell_h);
    const cols = (w_px + cw - 1) / cw;
    const rows = (h_px + ch - 1) / ch;
    return .{
        .cols = @intCast(@min(cols, std.math.maxInt(u16))),
        .rows = @intCast(@min(rows, std.math.maxInt(u16))),
    };
}

/// Rasterize `surface` into a caller-owned `pixels` buffer as a top-down 32bpp `BI_RGB` DIB of `w_px ×
/// h_px` (the buffer is exactly `w_px*h_px` long, pitch = `w_px`). Cells tile the buffer at the font's
/// cell size; cells past the surface's extent (or the buffer's edge) are simply not written, so the caller
/// should pre-clear `pixels` to its window background first if the surface is smaller than the rect. This is
/// the pure half of the owner-draw blit — win32.zig owns the DIB header + `SetDIBitsToDevice`. Returns the
/// number of pixels the DIB occupies (`w_px*h_px`), for the caller's `biSizeImage`/bounds asserts.
pub fn rasterizeToDib(surface: *const Surface, pixels: []u32, w_px: u32, h_px: u32, font: BitmapFont, palette: *const [8]u32) usize {
    const n = @as(usize, w_px) * @as(usize, h_px);
    if (pixels.len < n or n == 0) return 0;
    const fb = Framebuffer{ .pixels = pixels[0..n], .width = w_px, .height = h_px, .pitch = w_px };
    present(surface, fb, font, palette);
    return n;
}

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

test "cellGridFor: rounds the cell grid UP to cover a partial last cell" {
    // 17×9 px with an 8×8 font ⇒ 3 cols (24px ≥ 17), 2 rows (16px ≥ 9) so the overhang still has a cell
    const g = cellGridFor(17, 9, font8x8);
    try testing.expectEqual(@as(u16, 3), g.cols);
    try testing.expectEqual(@as(u16, 2), g.rows);
    // exact multiples don't over-allocate a spare row/col
    const exact = cellGridFor(16, 8, font8x8);
    try testing.expectEqual(@as(u16, 2), exact.cols);
    try testing.expectEqual(@as(u16, 1), exact.rows);
    // a zero extent ⇒ zero cells
    const zero = cellGridFor(0, 0, font8x8);
    try testing.expectEqual(@as(u16, 0), zero.cols);
    try testing.expectEqual(@as(u16, 0), zero.rows);
}

test "rasterizeToDib: fills a caller buffer as a 0x00RRGGBB DIB (the owner-draw blit source)" {
    // one red ─ cell over a 8×8 px DIB; the DIB pixel is the same 0x00RRGGBB present() writes (the BI_RGB
    // little-endian contract: stored bytes B,G,R,0). We assert the value, since the win32 side blits it raw.
    var s = try Surface.init(testing.allocator, 1, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(0, 0, "─", 1, .red, .default);

    var pixels: [8 * 8]u32 = undefined;
    const n = rasterizeToDib(&s, &pixels, 8, 8, font8x8, &default_palette);
    try testing.expectEqual(@as(usize, 64), n);

    const red = default_palette[paletteIndex(.red, false)];
    const black = default_palette[paletteIndex(.default, true)];
    // ─ draws on row 3 across all 8 columns ⇒ red; row 0 is background (black)
    var x: u32 = 0;
    while (x < 8) : (x += 1) try testing.expectEqual(red, pixels[3 * 8 + x]);
    x = 0;
    while (x < 8) : (x += 1) try testing.expectEqual(black, pixels[0 * 8 + x]);
    // 0x00RRGGBB has a zero high byte (the DIB's unused/reserved byte) — the format the OS reads as BGRX
    try testing.expectEqual(@as(u32, 0), red >> 24);
}

test "rasterizeToDib: refuses an undersized buffer (no OOB write)" {
    var s = try Surface.init(testing.allocator, 1, 1);
    defer s.deinit(testing.allocator);
    var tiny: [4]u32 = .{ 0xDEAD, 0xDEAD, 0xDEAD, 0xDEAD };
    const n = rasterizeToDib(&s, &tiny, 8, 8, font8x8, &default_palette); // needs 64, has 4
    try testing.expectEqual(@as(usize, 0), n);
    try testing.expectEqual(@as(u32, 0xDEAD), tiny[0]); // untouched (guarded)
}

// Count the lit (bit-set) rows of a glyph — a non-blank font glyph has several.
fn litRows(g: [16]u8) usize {
    var n: usize = 0;
    for (g[0..8]) |row| {
        if (row != 0) n += 1;
    }
    return n;
}

test "glyph8x8: printable ASCII renders REAL legible letterforms (not tofu, not blank)" {
    // 'A' (0x41): font8x8_basic row 0 = 0x30 (MSB-first) — the two-pixel apex centered in the cell. The
    // glyph is multi-row and is NOT the tofu box (0xFF top/bottom, 0x81 sides). Revert-proof: drop the
    // ascii8x8 table (letters fall back to tofu) → row 0 becomes 0xFF and the tofu assert below fires.
    const a = glyph8x8('A');
    try testing.expectEqual(@as(u8, 0x30), a[0]); // the apex bits — the exact transcribed row
    try testing.expect(litRows(a) >= 6); // a real 'A' lights most rows
    const tofu = pad(.{ 0xFF, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0xFF });
    try testing.expect(!std.mem.eql(u8, &a, &tofu)); // a real letter, not the fallback box

    // A digit: '0' (0x30) row 0 = 0x7C — the rounded top of the zero.
    try testing.expectEqual(@as(u8, 0x7C), glyph8x8('0')[0]);

    // 'i' (0x69): the dot-then-stem shape — row 0 is the dot (0x30), row 1 blank (the gap), then the stem.
    const i = glyph8x8('i');
    try testing.expectEqual(@as(u8, 0x30), i[0]); // the dot
    try testing.expectEqual(@as(u8, 0x00), i[1]); // the gap under the dot
    try testing.expect(i[2] != 0); // the stem resumes

    // A space is blank; a non-fonted high codepoint is the tofu box (visibly distinct, not invisible).
    try testing.expectEqual(@as(usize, 0), litRows(glyph8x8(' ')));
    try testing.expect(std.mem.eql(u8, &glyph8x8(0x2603), &tofu)); // ☃ → tofu
}

test "glyph8x8: box-drawing glyphs still render (Border/chrome frames unchanged)" {
    // The horizontal rule keeps its single mid-cell row; the vertical keeps its single column — the
    // hand-tuned frames survive the ASCII-table addition (they're matched before the table lookup).
    try testing.expectEqual(@as(u8, 0xFF), glyph8x8('─')[3]); // ─ : full row 3
    const vbar = glyph8x8('│');
    for (vbar[0..8]) |row| try testing.expectEqual(@as(u8, 0x10), row); // │ : column bit on every row
    try testing.expectEqual(@as(u8, 0x1F), glyph8x8('┌')[3]); // ┌ : corner join row
}
