//! Surface-painting primitives. `drawText` lays a string's grapheme clusters into a row (the shared
//! text-render primitive used by the controls). Grows here: fills, lines, clipped sub-regions.

const core = @import("../core/core.zig");
const text = @import("../text/text.zig");
const Surface = core.Surface;
const Color = core.Color;

/// Lay `str`'s grapheme clusters into row `y` starting at `x0`, clipped at column `end` (never
/// half-drawing a wide glyph; width-0 clusters such as control characters are skipped), in `fg` over the
/// default background. Returns the next free column.
pub fn drawText(s: *Surface, x0: u16, y: u16, end: u16, str: []const u8, fg: Color) u16 {
    return drawTextOn(s, x0, y, end, str, fg, .default);
}

/// `drawText` over an explicit background `bg` (a run with its own highlight).
pub fn drawTextOn(s: *Surface, x0: u16, y: u16, end: u16, str: []const u8, fg: Color, bg: Color) u16 {
    var it = text.GraphemeIterator.init(str);
    var x = x0;
    while (it.next()) |cl| {
        if (cl.width == 0) continue; // \n, \t, ESC, C1: nothing to lay out, and a write would hit the clip edge
        if (x +| cl.width > end) break;
        s.putCluster(x, y, cl.bytes, cl.width, fg, bg);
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

/// The cell look's keyboard-focus cue for an inner element of a focusable control (the selected tab, a
/// day, a page, a row): when `c` is focus-lit (`Control.focusLit`: focused AND the host owns focus), the
/// cells `[x0, x1)` of row `y` reverse to the theme's bg ink over an accent fill (the same band a focused
/// list row wears). Reverse, not accent ink, so it still reads on content already inked accent. A no-op
/// otherwise. Call after the element is drawn: it recolours, keeping the glyphs.
pub fn focusCue(s: *Surface, c: *const core.Control, x0: u16, x1: u16, y: u16) void {
    if (!c.focusLit(s.host_focused)) return;
    tintSpan(s, x0, x1, y, s.theme.color(.bg), s.theme.color(.accent));
}

/// The cell look's accent band for a `.selected_focused` row (columns `[x0, x1)` of row `y`: bg ink over an
/// accent fill); a no-op for the other cues, whose ink alone (`RowCue.ink`) carries the selection.
pub fn tintRow(s: *Surface, x0: u16, x1: u16, y: u16, cue: core.RowCue) void {
    if (cue == .selected_focused) tintSpan(s, x0, x1, y, s.theme.color(.bg), s.theme.color(.accent));
}

test "drawText: a trailing newline in an exactly filling span leaves the cell at the clip edge untouched" {
    const testing = @import("std").testing;
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(6, 0, "|", 1, .white, .default); // the border at column 6
    const next = drawText(&s, 0, 0, 6, "Saved.\n", .green);
    try testing.expectEqual(@as(u16, 6), next);
    try testing.expectEqualStrings("|", s.at(6, 0).glyph());
    try testing.expectEqual(Color.white, s.at(6, 0).fg);
    var t = try Surface.init(testing.allocator, 4, 1);
    defer t.deinit(testing.allocator);
    _ = drawText(&t, 0, 0, 4, "a\tb\x1bc", .green);
    try testing.expectEqualStrings("a", t.at(0, 0).glyph());
    try testing.expectEqualStrings("b", t.at(1, 0).glyph());
    try testing.expectEqualStrings("c", t.at(2, 0).glyph());
}
