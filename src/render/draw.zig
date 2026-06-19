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
