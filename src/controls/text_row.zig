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
const unicode = @import("../text/unicode.zig");
const pixel_surface = @import("../render/pixel_surface.zig");
const PixelPainter = pixel_surface.PixelPainter;

/// `preedit` is the IME composition drawn at the caret (underlined, never in `bytes`); `pre_cur` is the cursor in it:
/// a caret (`start == end`) or the clause being converted (drawn inverted); null draws neither (a row the cursor is not in). With a preedit in this row no buffer
/// caret or selection is drawn.
pub const Deco = struct {
    caret: ?usize = null,
    sel: ?edit.Range = null,
    mask: bool = false,
    preedit: []const u8 = "",
    pre_cur: ?PreeditCursor = null,
};

const PreeditCursor = core.PreeditCursor;

/// The preedit split at its cursor, in bytes: `[0, a)`, `[a, b)`, `[b, len)`; both ends clamped to a scalar boundary.
fn preSplit(d: Deco) [2]usize {
    const n = d.preedit.len;
    const c = d.pre_cur orelse return .{ n, n };
    const a = unicode.floorScalar(d.preedit, @min(@min(c.start, c.end), n));
    const b = unicode.floorScalar(d.preedit, @min(@max(c.start, c.end), n));
    return .{ a, b };
}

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

/// Put `run` at `x` (one `*` per cluster when `mask`), stopping before `end`; every cell carries `underline`, and
/// `inverted` swaps the colours to the selection's. Returns the next column.
fn putRun(s: *Surface, x0: u16, y: u16, end: u16, fg: Color, run: []const u8, mask: bool, underline: bool, inverted: bool) u16 {
    const accent = s.theme.color(.accent);
    const bg_col = s.theme.color(.bg);
    var it = text_mod.GraphemeIterator.init(run);
    var x = x0;
    while (it.next()) |cl| {
        const glyph: []const u8 = if (mask) "*" else cl.bytes;
        const w: u8 = if (mask) 1 else cl.width;
        if (x + w > end) break;
        if (inverted) {
            if (underline) s.putUnderlined(x, y, glyph, w, bg_col, accent) else s.putCluster(x, y, glyph, w, bg_col, accent);
        } else {
            if (underline) s.putUnderlined(x, y, glyph, w, fg, .default) else s.putCluster(x, y, glyph, w, fg, .default);
        }
        x +|= w;
    }
    return x;
}

/// The preedit into the cell surface at `x0`: underlined, with a `|` at a caret cursor or the clause inverted.
fn putPreedit(s: *Surface, x0: u16, y: u16, end: u16, fg: Color, d: Deco) u16 {
    const a, const b = preSplit(d);
    var x = putRun(s, x0, y, end, fg, d.preedit[0..a], d.mask, true, false);
    if (d.pre_cur == null) {} else if (a == b) {
        if (x < end) {
            s.putCluster(x, y, "|", 1, s.theme.color(.accent), .default);
            x +|= 1;
        }
    } else {
        x = putRun(s, x, y, end, fg, d.preedit[a..b], d.mask, true, true);
    }
    return putRun(s, x, y, end, fg, d.preedit[b..], d.mask, true, false);
}

/// Draw one row into the cell surface: `bytes` from column `x0` on line `y`, stopping before `end`. Selected
/// clusters are inverted; with no selection the caret is a `|` before the cluster it sits in (or after the last).
/// No caret is drawn while a selection exists.
pub fn renderRow(s: *Surface, x0: u16, y: u16, end: u16, fg: Color, bytes: []const u8, off: usize, d: Deco) void {
    if (d.preedit.len > 0) if (caretRel(bytes, off, d)) |rel| {
        var x = putRun(s, x0, y, end, fg, bytes[0..rel], d.mask, false, false);
        x = putPreedit(s, x, y, end, fg, d);
        _ = putRun(s, x, y, end, fg, bytes[rel..], d.mask, false, false);
        return;
    };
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

/// One preedit piece at `x`, underlined with a 1 px line in the text colour along the bottom of the line box;
/// `inverted` fills the selection colours first. Returns its advance.
fn paintPreRun(p: *PixelPainter, x: u32, y: u32, piece: []const u8, d: Deco, ink: Ink, inverted: bool) u32 {
    if (piece.len == 0) return 0;
    const lh = @as(u32, p.ps.metrics.line_height);
    const w = pieceWidth(p.ps.metrics, piece, d.mask);
    if (inverted) {
        p.fillRect(.{ .x = x, .y = y, .w = w, .h = lh }, ink.sel_bg);
        _ = drawPiece(p, x, y, piece, d.mask, ink.sel_fg, ink.sel_bg);
    } else {
        _ = drawPiece(p, x, y, piece, d.mask, ink.text, ink.bg);
    }
    p.fillRect(.{ .x = x, .y = y +| (lh -| 1), .w = w, .h = 1 }, ink.text);
    return w;
}

/// The preedit onto the pixel painter at `x`; returns the x after it (and its caret, when it has one).
fn paintPreedit(p: *PixelPainter, x0: u32, y: u32, d: Deco, ink: Ink) u32 {
    const a, const b = preSplit(d);
    var x = x0;
    x +|= paintPreRun(p, x, y, d.preedit[0..a], d, ink, false);
    if (d.pre_cur == null) {} else if (a == b) {
        p.drawText(x, y, "|", ink.caret, ink.bg);
        x +|= p.ps.metrics.textWidth("|");
    } else {
        x +|= paintPreRun(p, x, y, d.preedit[a..b], d, ink, true);
    }
    x +|= paintPreRun(p, x, y, d.preedit[b..], d, ink, false);
    return x;
}

/// Draw one row onto the pixel painter at (`x`, `y`): the text before the selection, the selection filled in
/// `ink.sel_bg` with `ink.sel_fg` text, the text after; or, with no selection and the caret in this row, the text
/// before the caret, a `|` in `ink.caret`, and the rest shifted right by its width; else the plain text.
pub fn paintRow(p: *PixelPainter, x: u32, y: u32, bytes: []const u8, off: usize, d: Deco, ink: Ink) void {
    if (d.preedit.len > 0) if (caretRel(bytes, off, d)) |rel| {
        var at = x;
        at +|= drawPiece(p, at, y, bytes[0..rel], d.mask, ink.text, ink.bg);
        at = paintPreedit(p, at, y, d, ink);
        _ = drawPiece(p, at, y, bytes[rel..], d.mask, ink.text, ink.bg);
        return;
    };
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
    var w = pieceWidth(m, bytes[0..rel], d.mask);
    if (d.preedit.len > 0 and d.pre_cur != null) w += pieceWidth(m, d.preedit[0..preSplit(d)[0]], d.mask);
    return @intCast(@min(w, std.math.maxInt(u16)));
}

// ── horizontal view ───────────────────────────────────────────────────────────────────────────────

/// The start of the cluster of `bytes` that holds `p` (`bytes.len` for `p` at or past the end).
pub fn floorCluster(bytes: []const u8, p: usize) usize {
    if (p >= bytes.len) return bytes.len;
    var it = text_mod.GraphemeIterator.init(bytes);
    var at: usize = 0;
    while (it.next()) |cl| {
        if (p < at + cl.bytes.len) return at;
        at += cl.bytes.len;
    }
    return bytes.len;
}

/// The smallest cluster start at or after `p` (`bytes.len` past the end).
fn ceilCluster(bytes: []const u8, p: usize) usize {
    if (p >= bytes.len) return bytes.len;
    var it = text_mod.GraphemeIterator.init(bytes);
    var at: usize = 0;
    while (it.next()) |cl| {
        if (p <= at) return at;
        at += cl.bytes.len;
    }
    return bytes.len;
}

/// Where a one-row field's drawing starts. `first` is a cluster start of the text; `pre_first` is a scalar start of the composition when
/// the composition is longer than the room: the text before the caret is then off the left edge too (`first` is the caret) and the
/// composition is drawn from `pre_first`.
pub const View = struct { first: usize = 0, pre_first: usize = 0 };

/// How `fitView` places the view. `follow`: the caret (and the composition's cursor or clause) is in the room with its own cell free at
/// the right and a margin of text around it where there is text. `tight`: the same with no margin (a pointer placed the caret where it
/// was drawn, so the text must not move under it). `hold`: the view stays where a client or an earlier fit put it, except that it never
/// starts later than the point from which the rest fits.
pub const Fit = enum { follow, tight, hold };

/// `d` with its composition drawn from `pre_first`: the cursor range moves with it.
pub fn clipDeco(d: Deco, pre_first: usize) Deco {
    if (pre_first == 0 or d.preedit.len == 0) return d;
    const f = @min(pre_first, d.preedit.len);
    var o = d;
    o.preedit = d.preedit[f..];
    if (d.pre_cur) |c| o.pre_cur = .{ .start = @intCast(@as(usize, c.start) -| f), .end = @intCast(@as(usize, c.end) -| f) };
    return o;
}

/// The width of what the composition adds to a row: itself, plus the cell of its `|` when it has a caret cursor.
pub fn preeditDrawn(m: anytype, d: Deco) u32 {
    if (d.preedit.len == 0) return 0;
    const a, const b = preSplit(d);
    const glyph: u32 = if (d.pre_cur != null and a == b) pieceWidth(m, "|", false) else 0;
    return pieceWidth(m, d.preedit, d.mask) + glyph;
}

/// The width of `bytes[a..b]` as one run: a face that kerns does not add up per cluster, and measure and paint draw whole runs, so
/// every search below measures the candidate run itself.
fn runW(m: anytype, bytes: []const u8, a: usize, b: usize, mask: bool) u32 {
    return pieceWidth(m, bytes[a..b], mask);
}

/// The smallest cluster start `s` in `[0, top]` with `ok(s)`, else `top`; `ok` is false up to a point and true from it.
fn firstTrue(bytes: []const u8, top: usize, ctx: anytype, comptime ok: anytype) usize {
    var lo: usize = 0;
    var hi: usize = top;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const s = ceilCluster(bytes, mid);
        if (s <= top and ok(ctx, s)) hi = mid else lo = mid + 1;
    }
    return @min(ceilCluster(bytes, lo), top);
}

/// The largest cluster start `s` in `[0, top]` with `ok(s)`, else 0; `ok` is true up to a point and false from it.
fn lastTrue(bytes: []const u8, top: usize, ctx: anytype, comptime ok: anytype) usize {
    var lo: usize = 0;
    var hi: usize = top;
    while (lo < hi) {
        const mid = lo + (hi - lo + 1) / 2;
        if (ok(ctx, floorCluster(bytes, mid))) lo = mid else hi = mid - 1;
    }
    return floorCluster(bytes, lo);
}

/// Where a one-row field's text starts being drawn so the caret stays in `avail` units of room (`m` measures: cells or pixels), moved
/// only as far as needed from `prev` (see `Fit`). A view never starts later than the point from which everything after it fits, so a
/// delete pulls the text back from the left rather than leave room empty. `d` is the row's whole decoration (`d.caret`, `d.preedit`).
pub fn fitView(m: anytype, bytes: []const u8, d: Deco, prev: View, avail: u32, mode: Fit) View {
    const rel = caretRel(bytes, 0, d) orelse bytes.len;
    const cw: u32 = pieceWidth(m, "|", false);
    const has_pre = d.preedit.len > 0;
    var pre_a: usize = 0;
    var pre_b: usize = 0;
    if (has_pre and d.pre_cur != null) pre_a, pre_b = preSplit(d);
    // what the composition's cursor needs: a caret's own cell, or the clause (which can be wider than the room)
    const cur_w: u32 = if (has_pre and pre_a != pre_b) pieceWidth(m, d.preedit[pre_a..pre_b], d.mask) else cw;
    const prev_s = floorCluster(bytes, @min(prev.first, bytes.len));
    if (mode == .hold) {
        var v = View{ .first = prev_s };
        if (has_pre and prev.pre_first > 0) {
            v.pre_first = unicode.floorScalar(d.preedit, @min(prev.pre_first, d.preedit.len));
            if (v.pre_first > 0) {
                v.first = rel;
                return v;
            }
        }
        v.first = holdFirst(m, bytes, d, prev_s, avail);
        return v;
    }
    // the composition alone can be longer than the room: the view starts inside it, at the point that shows its cursor or clause
    if (has_pre) {
        const before: u32 = pieceWidth(m, d.preedit[0..pre_a], d.mask);
        if (before + cur_w > avail) {
            var pf: usize = pre_a;
            var at: usize = 0;
            while (at < pre_a) {
                if (pieceWidth(m, d.preedit[at..pre_a], d.mask) + cur_w <= avail) {
                    pf = at;
                    break;
                }
                at = unicode.nextScalar(d.preedit, at, d.preedit.len);
            }
            return .{ .first = rel, .pre_first = pf };
        }
    }
    const pre_before: u32 = if (has_pre and d.pre_cur != null) pieceWidth(m, d.preedit[0..pre_a], d.mask) else 0;
    const margin: u32 = if (mode == .tight) 0 else @min(2 * pieceWidth(m, "0", false), (avail -| cw) / 4);
    const m_right: u32 = @min(margin, runW(m, bytes, rel, bytes.len, d.mask));
    const Ctx = struct {
        m: @TypeOf(m),
        bytes: []const u8,
        d: Deco,
        rel: usize,
        pre_before: u32,
        cur_w: u32,
        m_right: u32,
        margin: u32,
        avail: u32,
        tail_extra: u32,
        fn right(c: @This(), s: usize) bool {
            return runW(c.m, c.bytes, s, c.rel, c.d.mask) + c.pre_before + c.cur_w + c.m_right <= c.avail;
        }
        fn left(c: @This(), s: usize) bool {
            return runW(c.m, c.bytes, s, c.rel, c.d.mask) >= c.margin;
        }
        fn all(c: @This(), s: usize) bool {
            return runW(c.m, c.bytes, s, c.bytes.len, c.d.mask) + c.tail_extra <= c.avail;
        }
    };
    const c = Ctx{ .m = m, .bytes = bytes, .d = d, .rel = rel, .pre_before = pre_before, .cur_w = cur_w, .m_right = m_right, .margin = margin, .avail = avail, .tail_extra = preeditDrawn(m, d) + (if (has_pre) 0 else cw) };
    const lo = firstTrue(bytes, rel, c, Ctx.right);
    const hi_left = lastTrue(bytes, rel, c, Ctx.left);
    const p_fit = firstTrue(bytes, bytes.len, c, Ctx.all);
    const hi = @min(rel, @min(hi_left, p_fit));
    return .{ .first = @max(lo, @min(prev_s, hi)) };
}

/// A held view: `prev`, or the point from which everything after it fits when that is earlier.
fn holdFirst(m: anytype, bytes: []const u8, d: Deco, prev_s: usize, avail: u32) usize {
    const cw: u32 = pieceWidth(m, "|", false);
    const extra: u32 = preeditDrawn(m, d) + (if (d.preedit.len > 0) 0 else cw);
    const Ctx = struct {
        m: @TypeOf(m),
        bytes: []const u8,
        mask: bool,
        avail: u32,
        extra: u32,
        fn all(c: @This(), s: usize) bool {
            return runW(c.m, c.bytes, s, c.bytes.len, c.mask) + c.extra <= c.avail;
        }
    };
    const c = Ctx{ .m = m, .bytes = bytes, .mask = d.mask, .avail = avail, .extra = extra };
    return @min(prev_s, firstTrue(bytes, bytes.len, c, Ctx.all));
}

/// The first start of `bytes` from which the cluster ending at `end` (a cluster boundary) is inside `avail`: a view whose last shown
/// cluster is that one. The caret's `|` is counted when `glyph_at` (the cluster it is drawn before) is in the run. 0 when all of it fits.
pub fn firstEndingAt(m: anytype, bytes: []const u8, mask: bool, end: usize, avail: u32, glyph_at: ?usize) usize {
    const cw: u32 = pieceWidth(m, "|", false);
    const Ctx = struct {
        m: @TypeOf(m),
        bytes: []const u8,
        mask: bool,
        end: usize,
        avail: u32,
        glyph_at: ?usize,
        cw: u32,
        fn ok(c: @This(), s: usize) bool {
            const g: u32 = if (c.glyph_at) |at| (if (at >= s and at < c.end) c.cw else 0) else 0;
            return runW(c.m, c.bytes, s, c.end, c.mask) + g <= c.avail;
        }
    };
    const e = @min(end, bytes.len);
    return firstTrue(bytes, e, Ctx{ .m = m, .bytes = bytes, .mask = mask, .end = e, .avail = avail, .glyph_at = glyph_at, .cw = cw }, Ctx.ok);
}

/// The offset of the cluster boundary nearest the point `x` (`m` units from the left of the drawn text, which starts at `first`) in a
/// row drawn with `d`: from the caret on, the row is a caret glyph (or the composition) to the right of where its text would be, so a
/// point on that gap is the caret. `first` for a point left of the row, the end for one past the text.
pub fn offsetAtX(m: anytype, bytes: []const u8, first: usize, d: Deco, x: i32) usize {
    const crel = caretRel(bytes, 0, d);
    const shift: i64 = if (crel == null) 0 else if (d.preedit.len > 0) preeditDrawn(m, d) else if (d.sel == null) pieceWidth(m, "|", false) else 0;
    var it = text_mod.GraphemeIterator.init(bytes[@min(first, bytes.len)..]);
    var at: usize = @min(first, bytes.len);
    while (it.next()) |cl| {
        const sh: i64 = if (crel != null and at >= crel.?) shift else 0;
        const start: i64 = @as(i64, runW(m, bytes, first, at, d.mask)) + sh;
        const stop: i64 = @as(i64, runW(m, bytes, first, at + cl.bytes.len, d.mask)) + sh;
        if (2 * @as(i64, x) < start + stop) return at;
        at += cl.bytes.len;
    }
    return bytes.len;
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
