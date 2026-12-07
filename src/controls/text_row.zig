//! One row of editable text drawn with a caret, a selection and an optional mask, on both faces: `renderRow`
//! onto a cell `Surface`, `paintRow` onto the pixel painter. `caretAdvance` is the width before the caret, which
//! is where the host puts the input-method candidate window. TextInput draws its one row through these; a
//! multi-row editor calls them once per row.
//!
//! `bytes` is the row's text and `off` its offset in the control's buffer; `Deco.caret` and `Deco.sel` are buffer
//! offsets, so a row the caret is not in draws no caret. A caret inside a grapheme cluster is drawn before the
//! cluster. Mask mode draws one `*` per cluster; the offsets still key on bytes.

const std = @import("std");
const core = @import("../core/core.zig");
const Surface = core.Surface;
const Color = core.Color;
const text_mod = @import("../text/text.zig");
const edit = text_mod.edit;
const pixel_surface = @import("../render/pixel_surface.zig");
const PixelPainter = pixel_surface.PixelPainter;

pub const Deco = struct { caret: ?usize = null, sel: ?edit.Range = null, mask: bool = false };

pub const Ink = struct { text: u32, bg: u32, sel_fg: u32, sel_bg: u32, caret: u32 };

/// The star pool mask mode slices its display text from, drawn in chunks of this many.
const STARS: [256]u8 = @splat('*');

/// Grapheme-cluster count of `txt`: the masked display width (one `*` per cluster).
pub fn clusterCount(txt: []const u8) usize {
    var it = text_mod.GraphemeIterator.init(txt);
    var n: usize = 0;
    while (it.next()) |_| n += 1;
    return n;
}

/// The caret's offset within `bytes`, snapped down to the start of the cluster it is in; null when the caret is
/// not in this row (`[off, off + bytes.len]`).
fn caretRel(bytes: []const u8, off: usize, d: Deco) ?usize {
    const c = d.caret orelse return null;
    if (c < off or c > off + bytes.len) return null;
    const rel = c - off;
    var it = text_mod.GraphemeIterator.init(bytes);
    var at: usize = 0;
    while (it.next()) |cl| {
        if (rel < at + cl.bytes.len) return at;
        at += cl.bytes.len;
    }
    return rel;
}

/// The selection clipped to this row, in row offsets; null when it covers nothing of the row.
fn selRel(bytes: []const u8, off: usize, d: Deco) ?edit.Range {
    const sel = d.sel orelse return null;
    const lo = if (sel.lo > off) @min(sel.lo - off, bytes.len) else 0;
    const hi = if (sel.hi > off) @min(sel.hi - off, bytes.len) else 0;
    if (lo >= hi) return null;
    return .{ .lo = lo, .hi = hi };
}

/// Draw one row into the cell surface: `bytes` from column `x0` on line `y`, stopping before `end`. Selected
/// clusters are inverted; with no selection the caret is a `|` before the cluster it sits in (or after the last).
/// No caret is drawn while a selection exists.
pub fn renderRow(s: *Surface, x0: u16, y: u16, end: u16, fg: Color, bytes: []const u8, off: usize, d: Deco) void {
    const accent = s.theme.color(.accent);
    const bg_col = s.theme.color(.bg);
    var it = text_mod.GraphemeIterator.init(bytes);
    var rel_pos: usize = 0;
    var x: u16 = x0;
    var caret_drawn = false;

    while (it.next()) |cl| {
        const abs_pos = off + rel_pos;
        if (d.sel == null and !caret_drawn) {
            if (d.caret) |c| if (abs_pos <= c and c < abs_pos + cl.bytes.len) {
                if (x < end) {
                    s.putCluster(x, y, "|", 1, accent, .default);
                    x +|= 1;
                    caret_drawn = true;
                }
            };
        }
        // Mask mode: every cluster displays as one width-1 `*`.
        const disp_bytes: []const u8 = if (d.mask) "*" else cl.bytes;
        const disp_width: u8 = if (d.mask) 1 else cl.width;
        if (x + disp_width > end) break;
        if (d.sel) |rng| {
            if (abs_pos >= rng.lo and abs_pos < rng.hi) {
                s.putCluster(x, y, disp_bytes, disp_width, bg_col, accent);
            } else {
                s.putCluster(x, y, disp_bytes, disp_width, fg, .default);
            }
        } else {
            s.putCluster(x, y, disp_bytes, disp_width, fg, .default);
        }
        x +|= disp_width;
        rel_pos += cl.bytes.len;
    }

    // Caret after the last cluster.
    if (d.sel == null and !caret_drawn and x < end) {
        if (d.caret) |c| if (c == off + bytes.len) s.putCluster(x, y, "|", 1, accent, .default);
    }
}

/// The width of `piece` as drawn: itself, or one `*` per cluster when masked.
fn pieceWidth(m: anytype, piece: []const u8, mask: bool) u32 {
    if (!mask) return m.textWidth(piece);
    var w: u32 = 0;
    var left = clusterCount(piece);
    while (left > 0) {
        const k = @min(left, STARS.len);
        w += m.textWidth(STARS[0..k]);
        left -= k;
    }
    return w;
}

/// Draw `piece` at `x`; returns its width.
fn drawPiece(p: *PixelPainter, x: u32, y: u32, piece: []const u8, mask: bool, fg: u32, bg: ?u32) u32 {
    if (piece.len == 0) return 0;
    if (!mask) {
        p.drawText(x, y, piece, fg, bg);
        return p.ps.metrics.textWidth(piece);
    }
    var at = x;
    var left = clusterCount(piece);
    while (left > 0) {
        const k = @min(left, STARS.len);
        p.drawText(at, y, STARS[0..k], fg, bg);
        at +|= p.ps.metrics.textWidth(STARS[0..k]);
        left -= k;
    }
    return at - x;
}

/// Draw one row onto the pixel painter at (`x`, `y`): the text before the selection, the selection filled in
/// `ink.sel_bg` with `ink.sel_fg` text, the text after; or, with no selection and the caret in this row, the text
/// before the caret, a `|` in `ink.caret`, and the rest shifted right by its width; else the plain text.
pub fn paintRow(p: *PixelPainter, x: u32, y: u32, bytes: []const u8, off: usize, d: Deco, ink: Ink) void {
    if (d.sel != null) {
        if (selRel(bytes, off, d)) |r| {
            const lh = @as(u32, p.ps.metrics.line_height);
            var at = x;
            at +|= drawPiece(p, at, y, bytes[0..r.lo], d.mask, ink.text, ink.bg);
            const sel = bytes[r.lo..r.hi];
            const sel_w = pieceWidth(p.ps.metrics, sel, d.mask);
            // Fill first so the gaps a line box leaves around atlas glyphs are covered.
            p.fillRect(.{ .x = at, .y = y, .w = sel_w, .h = lh }, ink.sel_bg);
            at +|= drawPiece(p, at, y, sel, d.mask, ink.sel_fg, ink.sel_bg);
            _ = drawPiece(p, at, y, bytes[r.hi..], d.mask, ink.text, ink.bg);
            return;
        }
        _ = drawPiece(p, x, y, bytes, d.mask, ink.text, ink.bg);
        return;
    }
    if (caretRel(bytes, off, d)) |rel| {
        var at = x;
        at +|= drawPiece(p, at, y, bytes[0..rel], d.mask, ink.text, ink.bg);
        p.drawText(at, y, "|", ink.caret, ink.bg);
        at +|= p.ps.metrics.textWidth("|");
        _ = drawPiece(p, at, y, bytes[rel..], d.mask, ink.text, ink.bg);
        return;
    }
    _ = drawPiece(p, x, y, bytes, d.mask, ink.text, ink.bg);
}

/// The width of this row's text before the caret (masked when `d.mask`); 0 when the caret is not in the row.
/// `m` is anything with `textWidth([]const u8) u16` (a `LayoutContext`, or a `PixelMetrics`).
pub fn caretAdvance(m: anytype, bytes: []const u8, off: usize, d: Deco) u16 {
    const rel = caretRel(bytes, off, d) orelse return 0;
    return @intCast(@min(pieceWidth(m, bytes[0..rel], d.mask), std.math.maxInt(u16)));
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "the caret inside a cluster is drawn before the cluster" {
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    const row = "e\u{301}"; // one cluster of two scalars; byte 1 is inside it
    renderRow(&s, 0, 0, 8, .green, row, 0, .{ .caret = 1 });
    try testing.expectEqualStrings("|", s.at(0, 0).glyph());
    try testing.expectEqualStrings(row, s.at(1, 0).glyph());
}

test "renderRow: caret at the end, in another row (none), and a selection hides it" {
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    renderRow(&s, 0, 0, 8, .green, "ab", 10, .{ .caret = 12 });
    try testing.expectEqualStrings("|", s.at(2, 0).glyph());
    @memset(s.cells, .{});
    renderRow(&s, 0, 0, 8, .green, "ab", 10, .{ .caret = 3 });
    for (0..8) |x| try testing.expect(!std.mem.eql(u8, "|", s.at(@intCast(x), 0).glyph()));
    renderRow(&s, 0, 0, 8, .green, "ab", 10, .{ .caret = 11, .sel = .{ .lo = 10, .hi = 11 } });
    for (0..8) |x| try testing.expect(!std.mem.eql(u8, "|", s.at(@intCast(x), 0).glyph()));
    try testing.expectEqual(s.theme.color(.accent), s.at(0, 0).bg);
}

test "renderRow: mask draws one star per cluster" {
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    renderRow(&s, 0, 0, 8, .green, "日本", 0, .{ .mask = true });
    try testing.expectEqualStrings("*", s.at(0, 0).glyph());
    try testing.expectEqualStrings("*", s.at(1, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(2, 0).glyph());
}

const PixelSurface = pixel_surface.PixelSurface;

const test_ink = Ink{ .text = 0xFF0000, .bg = 0x000000, .sel_fg = 0x000000, .sel_bg = 0x00FF00, .caret = 0x0000FF };

test "paintRow: caret x equals the advance of the text before it; a selection fills its span" {
    var ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer ps.deinit(testing.allocator);
    var p = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    const m = ps.metrics;

    // The caret: its glyph starts where `caretAdvance` says (and the text after it is shifted by its width).
    const d = Deco{ .caret = 2 };
    const adv = caretAdvance(m, "abcd", 0, d);
    try testing.expectEqual(m.textWidth("ab"), adv);
    paintRow(&p, 4, 4, "abcd", 0, d, test_ink);
    var found = false;
    var py: u32 = 4;
    while (py < 4 + @as(u32, m.line_height)) : (py += 1) {
        var px: u32 = 4 + adv;
        while (px < 4 + adv + m.textWidth("|")) : (px += 1) {
            if (ps.get(px, py) == test_ink.caret) found = true;
        }
    }
    try testing.expect(found);
    // No caret ink anywhere left of the caret's cell.
    var left_clean = true;
    py = 4;
    while (py < 4 + @as(u32, m.line_height)) : (py += 1) {
        var px: u32 = 4;
        while (px < 4 + adv) : (px += 1) if (ps.get(px, py) == test_ink.caret) {
            left_clean = false;
        };
    }
    try testing.expect(left_clean);

    // A row the caret is not in: no advance, no caret ink.
    try testing.expectEqual(@as(u16, 0), caretAdvance(m, "abcd", 0, .{ .caret = 9 }));

    // The selection: its span is filled in sel_bg, and the rest is not.
    @memset(ps.pixels, 0);
    paintRow(&p, 4, 4, "abcd", 0, .{ .sel = .{ .lo = 1, .hi = 3 } }, test_ink);
    const sx = 4 + @as(u32, m.textWidth("a"));
    const sw = @as(u32, m.textWidth("bc"));
    const probe_y = 4 + @as(u32, m.line_height) - 1;
    try testing.expectEqual(@as(u32, test_ink.sel_bg), ps.get(sx, probe_y));
    try testing.expectEqual(@as(u32, test_ink.sel_bg), ps.get(sx + sw - 1, probe_y));
    try testing.expect(ps.get(sx + sw, probe_y) != test_ink.sel_bg);
    try testing.expect(ps.get(sx -| 1, probe_y) != test_ink.sel_bg);
}

test "paintRow: the caret inside a cluster is drawn before the cluster" {
    var ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer ps.deinit(testing.allocator);
    var p = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    const m = ps.metrics;
    const row = "ae\u{301}b"; // 'e' + combining acute is one cluster at bytes 1..4; byte 2 is inside it
    const adv = caretAdvance(m, row, 0, .{ .caret = 2 });
    try testing.expectEqual(m.textWidth("a"), adv);
    paintRow(&p, 4, 4, row, 0, .{ .caret = 2 }, test_ink);
    var found = false;
    var py: u32 = 4;
    while (py < 4 + @as(u32, m.line_height)) : (py += 1) {
        var px: u32 = 4 + adv;
        while (px < 4 + adv + m.textWidth("|")) : (px += 1) {
            if (ps.get(px, py) == test_ink.caret) found = true;
        }
    }
    try testing.expect(found);
}

test "paintRow: a masked row advances by stars, and a long masked piece draws in chunks" {
    var ps = try PixelSurface.init(testing.allocator, 8, 8);
    defer ps.deinit(testing.allocator);
    const m = ps.metrics;
    const adv = caretAdvance(m, "日本x", 0, .{ .caret = 6, .mask = true });
    try testing.expectEqual(m.textWidth("**"), adv);
    var big: [700]u8 = undefined;
    @memset(&big, 'a');
    const full: u32 = m.textWidth(STARS[0..256]);
    const rest: u32 = m.textWidth(STARS[0..188]);
    try testing.expectEqual(full * 2 + rest, pieceWidth(m, &big, true));
}
