//! frame_glyphs — the single-line box-drawing frame glyph set shared by every bordered-container
//! control (`Border`, `GroupBox`, `Card`): the six corner/edge pieces of a 1-cell frame, plus the
//! tier-aware pick between the unicode/cp437 form and the ascii7 fallback.
//!
//! Extracted 2026-08-03 (reuse sweep): all three carried a byte-identical `Glyphs` struct type and
//! the same single-line constant VALUES under three different local names (`light`/`unicode_g`,
//! `ascii`/`ascii_g` — a naming drift that was itself a symptom of the copy). `Border` additionally
//! supports a DOUBLE-line frame (`thickness >= 2`), which only it needs — it reuses `single`/
//! `single_ascii` here for the single-line half of its own selection and keeps its own double-line
//! constants + the thickness-aware picker (its shape genuinely differs from the other two's plain
//! tier switch, so it is NOT folded into `current()` below).

const core = @import("../core/core.zig");
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

/// The six pieces of a 1-cell box frame.
pub const Glyphs = struct { tl: []const u8, tr: []const u8, bl: []const u8, br: []const u8, h: []const u8, v: []const u8 };

pub const single: Glyphs = .{ .tl = "┌", .tr = "┐", .bl = "└", .br = "┘", .h = "─", .v = "│" };
pub const single_ascii: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "-", .v = "|" };

/// The tier-aware pick `GroupBox`/`Card` (and any future plain-frame consumer) need directly:
/// unicode/cp437 ⇒ `single`, ascii7 ⇒ `single_ascii`.
pub fn current() Glyphs {
    return switch (core.glyphs.current()) {
        .unicode, .cp437 => single,
        .ascii7 => single_ascii,
    };
}

/// Stroke the 1-cell frame `g` around `r` in `fg` over `bg` (corners, then the four edges); the interior is
/// left alone. A rect under 2x2 has no frame and draws nothing. Every coordinate saturates, so a rect that
/// reaches past the u16 ceiling clips at the surface instead of overflowing.
pub fn drawFrame(s: *Surface, r: Rect, g: Glyphs, fg: Color, bg: Color) void {
    if (r.w < 2 or r.h < 2) return;
    const right = r.x +| (r.w - 1);
    const bottom = r.y +| (r.h - 1);
    s.putCluster(r.x, r.y, g.tl, 1, fg, bg);
    s.putCluster(right, r.y, g.tr, 1, fg, bg);
    s.putCluster(r.x, bottom, g.bl, 1, fg, bg);
    s.putCluster(right, bottom, g.br, 1, fg, bg);
    var x = r.x +| 1;
    while (x < right) : (x += 1) {
        s.putCluster(x, r.y, g.h, 1, fg, bg);
        s.putCluster(x, bottom, g.h, 1, fg, bg);
    }
    var y = r.y +| 1;
    while (y < bottom) : (y += 1) {
        s.putCluster(r.x, y, g.v, 1, fg, bg);
        s.putCluster(right, y, g.v, 1, fg, bg);
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
const testing = std.testing;

test "current: picks single on unicode/cp437, single_ascii on ascii7" {
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    try testing.expectEqualStrings("┌", current().tl);

    _ = core.glyphs.force(.ascii7);
    try testing.expectEqualStrings("+", current().tl);
}

test "drawFrame: strokes corners and edges, leaves the interior; under 2x2 is a no-op" {
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    drawFrame(&s, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, single_ascii, .red, .blue);
    try testing.expectEqualStrings("+", s.at(0, 0).glyph());
    try testing.expectEqualStrings("+", s.at(3, 2).glyph());
    try testing.expectEqualStrings("-", s.at(1, 0).glyph());
    try testing.expectEqualStrings("|", s.at(3, 1).glyph());
    try testing.expectEqualStrings(" ", s.at(1, 1).glyph());
    try testing.expectEqual(Color.red, s.at(2, 2).fg);
    try testing.expectEqual(Color.blue, s.at(2, 2).bg);
    var t = try Surface.init(testing.allocator, 2, 2);
    defer t.deinit(testing.allocator);
    drawFrame(&t, .{ .x = 0, .y = 0, .w = 1, .h = 2 }, single_ascii, .red, .blue);
    try testing.expectEqualStrings(" ", t.at(0, 0).glyph());
}

test "drawFrame: a rect reaching past the u16 ceiling clips instead of overflowing" {
    var s = try Surface.init(testing.allocator, 4, 4);
    defer s.deinit(testing.allocator);
    drawFrame(&s, .{ .x = 65534, .y = 65533, .w = 9, .h = 9 }, single_ascii, .red, .blue);
    drawFrame(&s, .{ .x = 2, .y = 1, .w = 65535, .h = 65535 }, single_ascii, .red, .blue);
    try testing.expectEqualStrings("+", s.at(2, 1).glyph()); // the top-left corner still lands
}
