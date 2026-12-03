//! Surface-painting primitives. `drawText` lays a string's grapheme clusters into a row (the shared
//! text-render primitive used by the controls). Grows here: fills, lines, clipped sub-regions.

const core = @import("../core/core.zig");
const text = @import("../text/text.zig");
const Surface = core.Surface;
const Color = core.Color;

/// Lay `str`'s grapheme clusters into row `y` starting at `x0`, clipped at column `end` (never
/// half-drawing a wide glyph). Returns the next free column.
pub fn drawText(s: *Surface, x0: u16, y: u16, end: u16, str: []const u8, fg: Color) u16 {
    var it = text.GraphemeIterator.init(str);
    var x = x0;
    while (it.next()) |cl| {
        if (x + cl.width > end) break;
        s.putCluster(x, y, cl.bytes, cl.width, fg, .default);
        x +|= cl.width;
    }
    return x;
}

/// Recolour the already-drawn cells of row `y`, columns `[x0, x1)`, to `fg` over `bg` — the cell look's
/// row highlight (a focused cursor row: the theme's bg ink over an accent fill). Glyphs are kept; blank
/// cells in the span take the fill too, so the band reads as one bar.
pub fn tintSpan(s: *Surface, x0: u16, x1: u16, y: u16, fg: Color, bg: Color) void {
    var x = x0;
    while (x < x1) : (x += 1) {
        var c = s.at(x, y);
        c.fg = fg;
        c.bg = bg;
        s.set(x, y, c);
    }
}
