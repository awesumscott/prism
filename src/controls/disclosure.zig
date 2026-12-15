//! The disclosure header Accordion sections and Expander share: a tier glyph (▾/▸, ▼/►, v/>), a space, the
//! title, and in a pixel look a `+` / `-` marker square. One place so the two cannot drift.

const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const Surface = core.Surface;
const Color = core.Color;
const Rect = core.Rect;
const glyphs = core.glyphs;

/// The tier's glyph for an open / closed disclosure.
pub fn arrowGlyph(expanded: bool) []const u8 {
    return glyphs.set(if (expanded) .disclosure_open else .disclosure_closed);
}

/// Draw the cell header on the first row of `r`: arrow, space, `title`, all in `col`, clipped at `r`'s right edge.
pub fn drawHeader(s: *Surface, r: Rect, expanded: bool, title: []const u8, marked: bool, col: Color) void {
    const end = r.x +| r.w;
    var x = render.drawText(s, r.x, r.y, end, arrowGlyph(expanded), col);
    x = render.drawText(s, x, r.y, end, " ", col);
    _ = render.drawLabel(s, x, r.y, end, title, marked, col);
}

/// Paint the `+` (collapsed) / `-` (expanded) marker in the `size` x `size` square at `(x, y)`: a horizontal bar,
/// plus a vertical one when collapsed, each `max(size / 4, 1)` thick.
pub fn paintMarker(painter: *PixelPainter, x: u32, y: u32, size: u32, expanded: bool, rgba: pixel_surface.Rgba) void {
    if (size == 0) return;
    const bar: u32 = @max(size / 4, 1);
    painter.fillRect(.{ .x = x, .y = y +| size / 2 -| bar / 2, .w = size, .h = bar }, rgba);
    if (!expanded) painter.fillRect(.{ .x = x +| size / 2 -| bar / 2, .y = y, .w = bar, .h = size }, rgba);
}

const testing = @import("std").testing;

test "disclosure: arrowGlyph follows the tier; drawHeader lays arrow, space, title" {
    const r = glyphs.force(.ascii7);
    defer r.restore();
    try testing.expectEqualStrings("v", arrowGlyph(true));
    try testing.expectEqualStrings(">", arrowGlyph(false));
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    drawHeader(&s, .{ .x = 1, .y = 0, .w = 6, .h = 1 }, false, "Hi", false, .green);
    try testing.expectEqualStrings(">", s.at(1, 0).glyph());
    try testing.expectEqualStrings("H", s.at(3, 0).glyph());
    try testing.expectEqual(Color.green, s.at(3, 0).fg);
}

test "disclosure: paintMarker draws a bar, plus a vertical bar only when collapsed" {
    var ps = try pixel_surface.PixelSurface.init(testing.allocator, 12, 12);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 12, .h = 12 });
    const ink: pixel_surface.Rgba = 0xFFFFFFFF;
    paintMarker(&painter, 2, 2, 8, true, ink);
    try testing.expectEqual(ink, ps.get(2, 5)); // horizontal bar (size 8, bar 2: rows 5..6)
    try testing.expect(ps.get(5, 2) != ink); // no vertical bar when expanded
    paintMarker(&painter, 2, 2, 8, false, ink);
    try testing.expectEqual(ink, ps.get(5, 2)); // vertical bar added when collapsed
}
