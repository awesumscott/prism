//! box_chrome — the bordered-box "chrome" shared by every overlay-layer control: `Popup`, `Tooltip`,
//! `CompletionPopup`, `ContextMenu`, `MessageBox`. Interior filled with `bg` blanks (so the chrome is
//! opaque over whatever is beneath it in the overlay stack), frame drawn in `border`, glyphs picked per
//! the active tier (`box`: unicode box-drawing vs. the ascii7 `+`/`-`/`|` fallback).
//!
//! Extracted during the 2026-08-03 reuse sweep: all 5 call sites carried a byte-identical copy of this
//! pair (modulo the border-color parameter's local name — `border` in three, `fg` in two — and, in
//! `Popup`'s copy only, a 5th `fg` parameter that was never read, `_ = fg;`, folded away here since no
//! caller needs it).

const core = @import("../core/core.zig");
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

/// Pick the unicode or ascii7 glyph form for the active tier.
pub fn box(unicode_form: []const u8, ascii_form: []const u8) []const u8 {
    return switch (glyphs.current()) {
        .ascii7 => ascii_form,
        .cp437, .unicode => unicode_form,
    };
}

/// Draw a bordered box: interior filled with `bg` blanks, frame (corners + edges) in `border`.
pub fn drawBox(s: *Surface, r: Rect, border: Color, bg: Color) void {
    if (r.w < 2 or r.h < 2) return;
    const tl = box("┌", "+");
    const tr = box("┐", "+");
    const bl = box("└", "+");
    const br = box("┘", "+");
    const hh = box("─", "-");
    const vv = box("│", "|");
    const x1 = r.x + r.w - 1;
    const y1 = r.y + r.h - 1;
    var yy: u16 = r.y + 1;
    while (yy < y1) : (yy += 1) {
        var xx: u16 = r.x + 1;
        while (xx < x1) : (xx += 1) s.putCluster(xx, yy, " ", 1, border, bg);
    }
    s.putCluster(r.x, r.y, tl, 1, border, bg);
    s.putCluster(x1, r.y, tr, 1, border, bg);
    s.putCluster(r.x, y1, bl, 1, border, bg);
    s.putCluster(x1, y1, br, 1, border, bg);
    var x: u16 = r.x + 1;
    while (x < x1) : (x += 1) {
        s.putCluster(x, r.y, hh, 1, border, bg);
        s.putCluster(x, y1, hh, 1, border, bg);
    }
    var y: u16 = r.y + 1;
    while (y < y1) : (y += 1) {
        s.putCluster(r.x, y, vv, 1, border, bg);
        s.putCluster(x1, y, vv, 1, border, bg);
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
const testing = std.testing;

test "box: picks the ascii7 form when the tier is forced ascii7, unicode otherwise" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;
    try testing.expectEqualStrings("+", box("┌", "+"));
    glyphs.mode = saved;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;
    try testing.expectEqualStrings("┌", box("┌", "+"));
}

test "drawBox: a too-small rect (w<2 or h<2) is a no-op" {
    var s = try Surface.init(testing.allocator, 4, 4);
    defer s.deinit(testing.allocator);
    drawBox(&s, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .white, .black);
    try testing.expectEqualStrings(" ", s.at(0, 0).glyph()); // untouched default blank
}

test "drawBox: paints all four corners, the frame, and blanks the interior (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var s = try Surface.init(testing.allocator, 4, 4);
    defer s.deinit(testing.allocator);
    const r = Rect{ .x = 0, .y = 0, .w = 4, .h = 3 };
    drawBox(&s, r, .white, .black);

    try testing.expectEqualStrings("+", s.at(0, 0).glyph()); // top-left
    try testing.expectEqualStrings("+", s.at(3, 0).glyph()); // top-right
    try testing.expectEqualStrings("+", s.at(0, 2).glyph()); // bottom-left
    try testing.expectEqualStrings("+", s.at(3, 2).glyph()); // bottom-right
    try testing.expectEqualStrings("-", s.at(1, 0).glyph()); // top edge
    try testing.expectEqualStrings("|", s.at(0, 1).glyph()); // left edge
    try testing.expectEqualStrings(" ", s.at(1, 1).glyph()); // interior fill
}
