//! The text model behind UI Automation's Text pattern (task 01M9VPQDG), platform-free so its host tests run on any host: ranges are
//! byte spans `[start, end)` over the UTF-8 text a snapshot node carries (`Node.value`), moved by character (a UTF-8 scalar), word,
//! line and document. `win32_uia.zig` holds the COM objects and asks this file; nothing here knows a control, a window or COM.
//!
//! Units. A character is one scalar. A line is a hard line: it runs from after one `\n` to after the next (the `\n` belongs to it), so
//! "a\nb\n" is "a\n", "b\n" and the empty line at the end that the caret sits on after the last break. A document that carries the
//! control's own screen rows (`Doc.rows`, from `VTable.semanticRows`) has those as its lines instead: a soft-wrapped paragraph is one line
//! per row it is drawn on, and the geometry (boxes, a point, the visible span) goes by row. A word is a run of letters,
//! digits and `_` (every non-ASCII scalar counts as a letter), or a run of other marks, together with the blanks that follow it and
//! one line break after those; a break with nothing before it on its line is a word of its own (an empty line). A document is the
//! whole text. UI Automation's Format and Paragraph substitute the next larger unit this model has (Word and Line), Page the document.
//!
//! A unit "start" is a position a unit begins at; an endpoint may sit on any start or at the end of the text. `Move` lands on starts
//! only (a range of one unit), `MoveEndpointByUnit` on starts and the end.

const std = @import("std");
const prism = @import("prism");

pub const Unit = enum { character, word, line, document };

/// UI Automation's `TextUnit` (UIAutomationClient.h: Character 0, Format 1, Word 2, Line 3, Paragraph 4, Page 5, Document 6) as one
/// of this model's units; null for a value outside the enum.
pub fn unitOf(id: i32) ?Unit {
    return switch (id) {
        0 => .character,
        1, 2 => .word,
        3, 4 => .line,
        5, 6 => .document,
        else => null,
    };
}

pub const Span = struct { start: usize, end: usize };

/// The text a range walks, with the control's screen rows when it wraps: `rows` are the byte offsets of the rows' first bytes (ascending,
/// the first 0). Empty ⇒ no rows are known and a line is a hard line.
pub const Doc = struct {
    t: []const u8,
    rows: []const u32 = &.{},
};

/// Does row start `p` begin a row of `d.rows`?
fn isRowStart(rows: []const u32, p: usize) bool {
    var lo: usize = 0;
    var hi: usize = rows.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (rows[mid] < p) lo = mid + 1 else hi = mid;
    }
    return lo < rows.len and rows[lo] == p;
}

/// The first row start after `p`.
fn rowAfter(rows: []const u32, p: usize) ?usize {
    var lo: usize = 0;
    var hi: usize = rows.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (rows[mid] <= p) lo = mid + 1 else hi = mid;
    }
    return if (lo < rows.len) rows[lo] else null;
}

const Class = enum { word, mark, blank, newline };

fn classAt(t: []const u8, p: usize) Class {
    return switch (t[p]) {
        '\n' => .newline,
        '\r' => if (p + 1 < t.len and t[p + 1] == '\n') .newline else .blank, // CRLF is one line break
        ' ', '\t' => .blank,
        'a'...'z', 'A'...'Z', '0'...'9', '_' => .word,
        0x80...0xff => .word,
        else => .mark,
    };
}

fn isCont(b: u8) bool {
    return (b & 0xC0) == 0x80;
}

/// The scalar before `p` (p > 0): its first byte's index.
fn prevScalarStart(t: []const u8, p: usize) usize {
    var q = p - 1;
    while (q > 0 and isCont(t[q])) q -= 1;
    return q;
}

/// Does a unit of kind `u` begin at `p` (0 <= p <= t.len)?
pub fn isStart(d: Doc, p: usize, u: Unit) bool {
    const t = d.t;
    if (p == 0) return true;
    if (p > t.len) return false;
    switch (u) {
        .document => return false,
        .character => return p < t.len and !isCont(t[p]) and !(t[p] == '\n' and t[p - 1] == '\r'), // CRLF is one character
        .line => return if (d.rows.len > 0) isRowStart(d.rows, p) else t[p - 1] == '\n',
        .word => {
            if (p >= t.len or isCont(t[p])) return false;
            const c = classAt(t, p);
            switch (c) {
                .blank => return false,
                .newline => return t[p - 1] == '\n',
                .word, .mark => return classAt(t, prevScalarStart(t, p)) != c,
            }
        },
    }
}

/// The largest start at or before `p` (clamped to the text).
pub fn startAtOrBefore(d: Doc, p_in: usize, u: Unit) usize {
    var p = @min(p_in, d.t.len);
    while (p > 0 and !isStart(d, p, u)) p -= 1;
    return p;
}

/// The smallest start after `p`, or null.
pub fn nextStart(d: Doc, p: usize, u: Unit) ?usize {
    const t = d.t;
    switch (u) {
        .document => return null,
        .line => {
            if (d.rows.len > 0) return rowAfter(d.rows, p);
            var q = p;
            while (q < t.len) : (q += 1) if (t[q] == '\n') return q + 1;
            return null;
        },
        else => {
            var q = p + 1;
            while (q <= t.len) : (q += 1) if (isStart(d, q, u)) return q;
            return null;
        },
    }
}

/// The largest start before `p`, or null (`p` is 0).
pub fn prevStart(d: Doc, p: usize, u: Unit) ?usize {
    if (p == 0) return null;
    var q = @min(p, d.t.len + 1) - 1;
    while (true) : (q -= 1) {
        if (isStart(d, q, u)) return q;
        if (q == 0) return 0;
    }
}

/// The span of the unit that starts at `s`: to the next start, or the end of the text.
fn unitFrom(d: Doc, s: usize, u: Unit) Span {
    return .{ .start = s, .end = nextStart(d, s, u) orelse d.t.len };
}

/// `ExpandToEnclosingUnit`: the unit the span starts in (a longer span shrinks to it, a shorter grows).
pub fn expand(d: Doc, sp: Span, u: Unit) Span {
    const t = d.t;
    // an insertion point at the end of the text has no character or word to grow to: the range stays empty (a reader says blank)
    if ((u == .character or u == .word) and sp.start >= t.len) return .{ .start = t.len, .end = t.len };
    return unitFrom(d, startAtOrBefore(d, sp.start, u), u);
}

pub const Moved = struct { span: Span, moved: i32 };

/// `Move`: a count of 0 changes nothing. A degenerate span is an insertion point and moves as one (UI Automation: "Move should simply
/// move the text insertion point by the specified number of text units"): over unit starts and the end of the text, staying
/// degenerate. Any other span becomes its first unit (as `expand`), then `count` units forward or back, as the one unit it lands on.
/// `moved` is how many it could (fewer at either end).
pub fn move(d: Doc, sp: Span, u: Unit, count: i32) Moved {
    const t = d.t;
    if (count == 0) return .{ .span = sp, .moved = 0 };
    if (sp.start == sp.end) {
        var p = @min(sp.start, t.len);
        var n: i32 = 0;
        if (count > 0) {
            while (n < count) {
                p = nextPos(d, p, u) orelse break;
                n += 1;
            }
        } else {
            while (n > count) {
                p = prevStart(d, p, u) orelse break;
                n -= 1;
            }
        }
        return .{ .span = .{ .start = p, .end = p }, .moved = n };
    }
    var s = startAtOrBefore(d, sp.start, u);
    var done: i32 = 0;
    if (count > 0) {
        while (done < count) {
            s = nextStart(d, s, u) orelse break;
            done += 1;
        }
    } else {
        while (done > count) {
            s = prevStart(d, s, u) orelse break;
            done -= 1;
        }
    }
    return .{ .span = unitFrom(d, s, u), .moved = done };
}

pub const Endpoint = enum { start, end };

/// The smallest position after `p` an endpoint can take: a start or the end of the text.
fn nextPos(d: Doc, p: usize, u: Unit) ?usize {
    if (p >= d.t.len) return null;
    return nextStart(d, p, u) orelse d.t.len;
}

/// `MoveEndpointByUnit`: one endpoint by `count` units (over starts and the end of the text); the other follows when the move would
/// cross it, so the span is never reversed.
pub fn moveEndpoint(d: Doc, sp: Span, which: Endpoint, u: Unit, count: i32) Moved {
    var p = if (which == .start) sp.start else sp.end;
    p = @min(p, d.t.len);
    var done: i32 = 0;
    if (count > 0) {
        while (done < count) {
            p = nextPos(d, p, u) orelse break;
            done += 1;
        }
    } else {
        while (done > count) {
            p = prevStart(d, p, u) orelse break;
            done -= 1;
        }
    }
    var out = sp;
    switch (which) {
        .start => {
            out.start = p;
            if (out.end < p) out.end = p;
        },
        .end => {
            out.end = p;
            if (out.start > p) out.start = p;
        },
    }
    return .{ .span = out, .moved = done };
}

/// Both ends at or before the end of the text, on scalar boundaries, in order: what a span held across a change to the text becomes.
pub fn clamp(t: []const u8, sp: Span) Span {
    const s = prism.unicode.floorScalar(t, sp.start);
    const e = prism.unicode.floorScalar(t, sp.end);
    return .{ .start = @min(s, e), .end = e };
}

// ── geometry on the cell grid ─────────────────────────────────────────────────────────────────────────────

/// Which row holds byte `p`: the number of row starts at or before it, less one (hard lines: the number of breaks before it).
pub fn lineIndex(d: Doc, p: usize) usize {
    if (d.rows.len == 0) return std.mem.count(u8, d.t[0..@min(p, d.t.len)], "\n");
    var lo: usize = 0;
    var hi: usize = d.rows.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (d.rows[mid] <= p) lo = mid + 1 else hi = mid;
    }
    return lo -| 1;
}

/// The first byte of row `i`, or null when the text has fewer rows.
pub fn lineStartOf(d: Doc, i: usize) ?usize {
    if (d.rows.len > 0) return if (i < d.rows.len) d.rows[i] else null;
    var s: usize = 0;
    var n: usize = 0;
    while (n < i) : (n += 1) s = (nextStart(d, s, .line)) orelse return null;
    return s;
}

/// The end of the hard line starting at `s`, before its break.
pub fn lineEnd(t: []const u8, s: usize) usize {
    const i = std.mem.indexOfScalarPos(u8, t, s, '\n') orelse return t.len;
    return if (i > s and t[i - 1] == '\r') i - 1 else i; // a CRLF break is not part of the line's text
}

/// The end of the break after the line ending at `le` (as `lineEnd`): one byte for LF, two for CRLF, none at the end of the text.
fn breakEnd(t: []const u8, le: usize) usize {
    if (le >= t.len) return t.len;
    return if (t[le] == '\r') le + 2 else le + 1;
}

/// The end of the text of the line (a row, with rows) starting at `s`, before a hard break it ends in.
fn textEndOf(d: Doc, s: usize) usize {
    if (d.rows.len == 0) return lineEnd(d.t, s);
    var e = rowAfter(d.rows, s) orelse d.t.len;
    if (e > s and d.t[e - 1] == '\n') {
        e -= 1;
        if (e > s and d.t[e - 1] == '\r') e -= 1;
    }
    return e;
}

/// The end of the line starting at `s`, its break included: where the next one starts.
fn fullEndOf(d: Doc, s: usize) usize {
    if (d.rows.len == 0) return breakEnd(d.t, lineEnd(d.t, s));
    return rowAfter(d.rows, s) orelse d.t.len;
}

/// Display columns of `t[a..b]` (a wide scalar is two).
pub fn columns(t: []const u8, a: usize, b: usize) u32 {
    return prism.unicode.displayWidth(t[a..b]);
}

/// The byte offset in the line `[ls, le)` whose cell column `col` falls in: a wide scalar answers for both its columns.
pub fn offsetAtColumn(t: []const u8, ls: usize, le: usize, col: u32) usize {
    var p = ls;
    var c: u32 = 0;
    while (p < le) {
        const n = prism.unicode.nextScalar(t, p, le);
        const w: u32 = prism.unicode.displayWidth(t[p..n]);
        if (col < c + @max(w, 1)) return p;
        c += w;
        p = n;
    }
    return le;
}

/// Where the text is drawn: the node's rect and the cell, and the first drawn line's offset. `shown` is how many lines (rows) are drawn
/// from `view`, one screen row each from the top (more than fit are cut at the rect's rows); `tail_row` is the screen row the LAST line is
/// drawn on besides (a Repl's input row at the bottom). A line neither among the shown ones nor the tail (a Console's partial line) is not
/// drawn and has no box.
pub const Frame = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    cell_w: u32,
    cell_h: u32,
    view: usize,
    shown: usize = std.math.maxInt(usize),
    tail_row: ?usize = null,
    /// A one-row field drawn from this byte sideways (`SemanticCaret.hview`): the text left of it is off the frame's left edge and column 0 is
    /// this byte's; null for text that is not scrolled that way.
    hview: ?usize = null,
    /// The drawn caret glyph's byte (`SemanticCaret.hcaret`): a one-cell `|` sits before it, so the text from it on is a column right of
    /// where its columns put it. Only with `hview`.
    caret_glyph: ?usize = null,
};

/// The column byte `p` of a line whose column 0 is `org` starts at, or (`end`) a span ends at: the glyph's cell pushes the text after it one right.
fn colAt(d: Doc, f: Frame, org: usize, p: usize, end: bool) u32 {
    const c = columns(d.t, org, @max(p, org));
    const g = f.caret_glyph orelse return c;
    return c + @intFromBool(if (end) p > g else p >= g);
}

/// Where column 0 of the line `[ls, le)` is: its start, or the horizontal view's byte when the frame scrolls sideways.
fn colOrigin(f: Frame, ls: usize, le: usize) usize {
    return if (f.hview) |h| @max(ls, @min(h, le)) else ls;
}

pub const Box = struct { x: i32, y: i32, w: u32, h: u32 };

fn rectRows(f: Frame) usize {
    return if (f.cell_h == 0) 1 else @max(1, f.h / f.cell_h); // a field is at least its one row
}

fn lastLine(d: Doc) usize {
    return lineIndex(d, d.t.len);
}

/// The screen row line `li` is drawn on, or null when it is not drawn.
fn screenRow(d: Doc, f: Frame, li: usize) ?usize {
    const rows = rectRows(f);
    if (f.tail_row) |tr| if (li == lastLine(d)) return if (tr < rows) tr else null;
    const first = lineIndex(d, f.view);
    if (li < first or li - first >= @min(f.shown, rows)) return null;
    return li - first;
}

/// The line drawn on screen row `row`, or null for a row with none.
fn lineAtRow(d: Doc, f: Frame, row: usize) ?usize {
    if (f.tail_row) |tr| if (row == tr) return lastLine(d);
    if (row >= @min(f.shown, rectRows(f))) return null;
    const li = lineIndex(d, f.view) + row;
    if (f.tail_row != null and li >= lastLine(d)) return null;
    return if (lineStartOf(d, li) != null) li else null;
}

/// The boxes (island pixels) a span covers, one per line (a screen row, with rows) it touches that is drawn, clipped to the frame; an
/// empty span is one box of no width where it sits. At most `out.len` are written; the count is returned.
pub fn boxes(d: Doc, f: Frame, sp: Span, out: []Box) usize {
    if (f.cell_w == 0 or f.cell_h == 0 or f.w == 0 or f.h == 0) return 0;
    var n: usize = 0;
    var li = lineIndex(d, sp.start);
    var ls = lineStartOf(d, li) orelse return 0;
    while (n < out.len) {
        const le = textEndOf(d, ls);
        const a = @max(sp.start, ls);
        const b = @min(sp.end, le);
        const org = colOrigin(f, ls, le);
        // a span wholly left of the horizontal view is not drawn (an empty one at its edge is)
        const seen = f.hview == null or b > org or (a == b and b == org);
        if (screenRow(d, f, li)) |row| if (a <= b and seen) {
            const empty = a == b;
            const x0 = colAt(d, f, org, @max(a, org), empty) * f.cell_w;
            const x1 = colAt(d, f, org, b, true) * f.cell_w;
            if (x0 < f.w) {
                out[n] = .{ .x = f.x + @as(i32, @intCast(x0)), .y = f.y + @as(i32, @intCast(row * f.cell_h)), .w = @min(x1, f.w) - x0, .h = f.cell_h };
                n += 1;
            }
        };
        if (sp.end <= fullEndOf(d, ls)) break; // the span ends on this line, break included; one reaching past it goes on to the next
        ls = (nextStart(d, ls, .line)) orelse break;
        li += 1;
    }
    return n;
}

/// The offset nearest the point (island pixels): the line (row) and column the cell under it holds; the ends of the text for a point
/// beyond. A point past the end of a soft-wrapped row is on that row's last scalar, not the next row's start.
pub fn offsetAtPoint(d: Doc, f: Frame, px: i32, py: i32) usize {
    if (f.cell_w == 0 or f.cell_h == 0) return 0;
    const row: i64 = @divFloor(@as(i64, py) - f.y, f.cell_h);
    const col: i64 = @divFloor(@as(i64, px) - f.x, f.cell_w);
    if (row < 0) return f.view;
    const li = lineAtRow(d, f, @intCast(row)) orelse return d.t.len;
    const ls = lineStartOf(d, li) orelse return d.t.len;
    const te = textEndOf(d, ls);
    var c: u32 = @intCast(@max(col, 0));
    const org = colOrigin(f, ls, te);
    if (f.caret_glyph) |g| if (g >= org and g <= te) {
        // the glyph's own cell is the caret; right of it the text is a column to the left of where the cells say
        const gc = columns(d.t, org, g);
        if (c == gc) return g;
        if (c > gc) c -= 1;
    };
    const at = offsetAtColumn(d.t, org, te, c);
    if (at == te and at > ls and d.rows.len > 0 and rowAfter(d.rows, ls) == te) return prevScalarStart(d.t, te); // soft break: stay on this row
    return at;
}

/// The spans `GetVisibleRanges` answers: the `shown` lines from `view`, and (with a `tail_row`) the last line, one span when they meet.
/// Returns how many of `out` (at least two) are set.
pub fn visibleSpans(d: Doc, f: Frame, out: []Span) usize {
    const rows = @min(f.shown, rectRows(f));
    const view = @min(f.view, d.t.len);
    var n: usize = 0;
    if (rows > 0) {
        out[0] = visible(d, view, rows);
        n = 1;
    }
    if (f.tail_row != null) {
        const ls = lineStartOf(d, lastLine(d)) orelse d.t.len;
        if (n == 1 and out[0].end >= ls) {
            out[0].end = d.t.len;
        } else if (n == 1 and ls < out[0].end) {
            // the tail row is inside the span already
        } else {
            out[n] = .{ .start = ls, .end = d.t.len };
            n += 1;
        }
    }
    if (n == 0) {
        out[0] = .{ .start = view, .end = view };
        n = 1;
    }
    if (f.hview != null and f.tail_row == null and f.cell_w > 0) {
        // a field scrolled sideways shows the text from its view to where the frame's right edge cuts it
        const ls = lineStartOf(d, lineIndex(d, view)) orelse 0;
        const te = textEndOf(d, ls);
        const org = colOrigin(f, ls, te);
        const room: u32 = @intCast(f.w / f.cell_w);
        out[0].start = @max(out[0].start, org);
        var e = org;
        while (e < te) {
            const nx = prism.unicode.nextScalar(d.t, e, te);
            if (colAt(d, f, org, nx, true) > room) break;
            e = nx;
        }
        out[0].end = @min(out[0].end, @max(e, out[0].start));
    }
    return n;
}

/// The span from the first drawn line (row) through `rows` of them.
pub fn visible(d: Doc, view: usize, rows: usize) Span {
    var e = @min(view, d.t.len);
    var n: usize = 0;
    while (n < rows) : (n += 1) e = nextStart(d, e, .line) orelse return .{ .start = @min(view, d.t.len), .end = d.t.len };
    return .{ .start = @min(view, d.t.len), .end = e };
}

/// Is the byte `p` drawn: on a drawn line, and for a line wider than the frame, in a column that fits.
pub fn isShown(d: Doc, f: Frame, p: usize) bool {
    const li = lineIndex(d, @min(p, d.t.len));
    if (screenRow(d, f, li) == null) return false;
    if (f.cell_w == 0 or f.w == 0) return true;
    const ls = lineStartOf(d, li) orelse return true;
    const te = textEndOf(d, ls);
    const org = colOrigin(f, ls, te);
    if (p < org) return false; // left of the horizontal view
    return colAt(d, f, org, @min(p, te), false) * f.cell_w < f.w or p == org;
}

/// UTF-16 units of `s` cut at `max` (a negative `max` is no limit), at a scalar: the length `GetText(max)` returns.
pub fn cutUtf16(s: []const u8, max: i32) []const u8 {
    if (max < 0) return s;
    var units: usize = 0;
    var p: usize = 0;
    while (p < s.len) {
        const n = prism.unicode.nextScalar(s, p, s.len);
        const k: usize = if (n - p == 4) 2 else 1;
        if (units + k > @as(usize, @intCast(max))) break;
        units += k;
        p = n;
    }
    return s[0..p];
}

/// The first (or, `backward`, last) place `needle` is in `hay`, case-folded over ASCII when `nocase`; null for none or an empty needle.
pub fn find(hay: []const u8, needle: []const u8, backward: bool, nocase: bool) ?usize {
    if (needle.len == 0 or needle.len > hay.len) return null;
    const last = hay.len - needle.len;
    var i: usize = if (backward) last + 1 else 0;
    while (true) {
        if (backward) {
            if (i == 0) return null;
            i -= 1;
        } else if (i > last) return null;
        const w = hay[i..][0..needle.len];
        if (if (nocase) std.ascii.eqlIgnoreCase(w, needle) else std.mem.eql(u8, w, needle)) return i;
        if (!backward) i += 1;
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

fn str(t: []const u8, sp: Span) []const u8 {
    return t[sp.start..sp.end];
}

test "text model: lines are hard lines, the break belongs to its line, and a trailing break leaves an empty line" {
    const t = "alpha\nbeta\n";
    var sp = expand(.{ .t = t }, .{ .start = 2, .end = 2 }, .line);
    try testing.expectEqualStrings("alpha\n", str(t, sp));
    var m = move(.{ .t = t }, sp, .line, 1);
    try testing.expectEqualStrings("beta\n", str(t, m.span));
    try testing.expectEqual(@as(i32, 1), m.moved);
    m = move(.{ .t = t }, m.span, .line, 1);
    try testing.expectEqualStrings("", str(t, m.span)); // the line the caret sits on after the last break
    try testing.expectEqual(t.len, m.span.start);
    try testing.expectEqual(@as(i32, 1), m.moved);
    m = move(.{ .t = t }, m.span, .line, 5);
    try testing.expectEqual(@as(i32, 0), m.moved); // nowhere further
    m = move(.{ .t = t }, m.span, .line, -9); // the empty last line is an insertion point: it moves back over the line starts, degenerate
    try testing.expectEqual(@as(i32, -2), m.moved);
    try testing.expectEqual(Span{ .start = 0, .end = 0 }, m.span);
    sp = expand(.{ .t = t }, .{ .start = t.len, .end = t.len }, .line);
    try testing.expectEqual(@as(usize, 0), sp.end - sp.start);
}

test "text model: words carry their trailing blanks and one break; punctuation is a word; an empty line is a word" {
    const t = "foo  bar, baz\n\nend";
    var sp = expand(.{ .t = t }, .{ .start = 0, .end = 0 }, .word);
    try testing.expectEqualStrings("foo  ", str(t, sp));
    sp = move(.{ .t = t }, sp, .word, 1).span;
    try testing.expectEqualStrings("bar", str(t, sp));
    sp = move(.{ .t = t }, sp, .word, 1).span;
    try testing.expectEqualStrings(", ", str(t, sp));
    sp = move(.{ .t = t }, sp, .word, 1).span;
    try testing.expectEqualStrings("baz\n", str(t, sp));
    sp = move(.{ .t = t }, sp, .word, 1).span;
    try testing.expectEqualStrings("\n", str(t, sp));
    sp = move(.{ .t = t }, sp, .word, 1).span;
    try testing.expectEqualStrings("end", str(t, sp));
    try testing.expectEqual(@as(i32, 0), move(.{ .t = t }, sp, .word, 1).moved);
    // an insertion point in the middle of a word goes back by one to that word's own start, and stays an insertion point
    const back = move(.{ .t = t }, .{ .start = 7, .end = 7 }, .word, -1);
    try testing.expectEqual(Span{ .start = 5, .end = 5 }, back.span);
}

test "text model: Move on a degenerate span moves the insertion point and stays degenerate; count 0 changes nothing" {
    const t = "one two";
    // a caret at the end of "one two": Word -1 goes to the start of "two", not onto "one"
    var m = move(.{ .t = t }, .{ .start = 7, .end = 7 }, .word, -1);
    try testing.expectEqual(Span{ .start = 4, .end = 4 }, m.span);
    try testing.expectEqual(@as(i32, -1), m.moved);
    m = move(.{ .t = t }, m.span, .word, -1);
    try testing.expectEqual(Span{ .start = 0, .end = 0 }, m.span);
    m = move(.{ .t = t }, m.span, .word, -1);
    try testing.expectEqual(@as(i32, 0), m.moved); // at the start already
    // Character -1 from the end is one scalar, not two
    m = move(.{ .t = t }, .{ .start = 7, .end = 7 }, .character, -1);
    try testing.expectEqual(Span{ .start = 6, .end = 6 }, m.span);
    try testing.expectEqual(@as(i32, -1), m.moved);
    // forward over starts and onto the end of the text, then nowhere
    m = move(.{ .t = t }, .{ .start = 4, .end = 4 }, .word, 1);
    try testing.expectEqual(Span{ .start = 7, .end = 7 }, m.span);
    try testing.expectEqual(@as(i32, 1), m.moved);
    m = move(.{ .t = t }, m.span, .character, 1);
    try testing.expectEqual(@as(i32, 0), m.moved);
    try testing.expectEqual(Span{ .start = 7, .end = 7 }, m.span);
    // mid-word: Character +2 is two scalars; Word -1 goes to the word's own start
    m = move(.{ .t = t }, .{ .start = 5, .end = 5 }, .character, 2);
    try testing.expectEqual(Span{ .start = 7, .end = 7 }, m.span);
    try testing.expectEqual(@as(i32, 2), m.moved);
    m = move(.{ .t = t }, .{ .start = 6, .end = 6 }, .word, -1);
    try testing.expectEqual(Span{ .start = 4, .end = 4 }, m.span);
    // a scalar of two bytes counts once
    m = move(.{ .t = "a\xc3\xa9b" }, .{ .start = 3, .end = 3 }, .character, -1);
    try testing.expectEqual(Span{ .start = 1, .end = 1 }, m.span);
    // count 0 has no effect, on either kind of span
    m = move(.{ .t = t }, .{ .start = 5, .end = 5 }, .word, 0);
    try testing.expectEqual(Span{ .start = 5, .end = 5 }, m.span);
    try testing.expectEqual(@as(i32, 0), m.moved);
    m = move(.{ .t = t }, .{ .start = 1, .end = 6 }, .word, 0);
    try testing.expectEqual(Span{ .start = 1, .end = 6 }, m.span);
    // a span that is not degenerate still becomes one unit
    m = move(.{ .t = t }, .{ .start = 0, .end = 3 }, .word, 1);
    try testing.expectEqualStrings("two", str(t, m.span));
}

test "text model: CRLF is one line break: one character, no stray word, not part of the line's text or its box" {
    const t = "ab\r\ncd\r\n\r\nef";
    // the caret cannot sit between the CR and the LF, and Character steps over the pair at once
    try testing.expect(!isStart(.{ .t = t }, 3, .character));
    var m = move(.{ .t = t }, .{ .start = 2, .end = 2 }, .character, 1);
    try testing.expectEqual(Span{ .start = 4, .end = 4 }, m.span);
    m = move(.{ .t = t }, .{ .start = 4, .end = 4 }, .character, -1);
    try testing.expectEqual(Span{ .start = 2, .end = 2 }, m.span);
    const c = expand(.{ .t = t }, .{ .start = 2, .end = 2 }, .character);
    try testing.expectEqualStrings("\r\n", str(t, c));
    // a word carries its one break, CRLF included; an empty CRLF line is a word of its own
    var w = expand(.{ .t = t }, .{ .start = 0, .end = 0 }, .word);
    try testing.expectEqualStrings("ab\r\n", str(t, w));
    w = move(.{ .t = t }, w, .word, 1).span;
    try testing.expectEqualStrings("cd\r\n", str(t, w));
    w = move(.{ .t = t }, w, .word, 1).span;
    try testing.expectEqualStrings("\r\n", str(t, w));
    w = move(.{ .t = t }, w, .word, 1).span;
    try testing.expectEqualStrings("ef", str(t, w));
    // the line's text stops before the CR, and a span over the whole first line, break included, is one box
    try testing.expectEqual(@as(usize, 2), lineEnd(t, 0));
    const f = Frame{ .x = 0, .y = 0, .w = 800, .h = 100, .cell_w = 10, .cell_h = 10, .view = 0 };
    var out: [4]Box = undefined;
    const n = boxes(.{ .t = t }, f, .{ .start = 0, .end = 4 }, &out);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqual(@as(u32, 20), out[0].w);
    // lines are the same as for LF
    const l = expand(.{ .t = t }, .{ .start = 5, .end = 5 }, .line);
    try testing.expectEqualStrings("cd\r\n", str(t, l));
}

test "text model: an insertion point at the end of the text stays empty when expanded by a character or a word" {
    const t = "one two";
    var e = expand(.{ .t = t }, .{ .start = 7, .end = 7 }, .character);
    try testing.expectEqual(Span{ .start = 7, .end = 7 }, e);
    e = expand(.{ .t = t }, .{ .start = 7, .end = 7 }, .word);
    try testing.expectEqual(Span{ .start = 7, .end = 7 }, e);
    e = expand(.{ .t = "" }, .{ .start = 0, .end = 0 }, .word);
    try testing.expectEqual(Span{ .start = 0, .end = 0 }, e);
    // elsewhere it still grows, and a line at the end of the text is the line the caret is on
    e = expand(.{ .t = t }, .{ .start = 5, .end = 5 }, .word);
    try testing.expectEqualStrings("two", str(t, e));
    e = expand(.{ .t = t }, .{ .start = 7, .end = 7 }, .line);
    try testing.expectEqualStrings("one two", str(t, e));
}

test "text model: a character is a scalar; the end is a position but no character starts there" {
    const t = "a\u{e9}\u{1f600}z";
    var sp = expand(.{ .t = t }, .{ .start = 0, .end = 0 }, .character);
    try testing.expectEqualStrings("a", str(t, sp));
    sp = move(.{ .t = t }, sp, .character, 1).span;
    try testing.expectEqualStrings("\u{e9}", str(t, sp));
    sp = move(.{ .t = t }, sp, .character, 1).span;
    try testing.expectEqualStrings("\u{1f600}", str(t, sp));
    sp = move(.{ .t = t }, sp, .character, 5).span;
    try testing.expectEqualStrings("z", str(t, sp));
    // a start inside a scalar snaps back to it
    try testing.expectEqualStrings("\u{1f600}", str(t, expand(.{ .t = t }, .{ .start = 5, .end = 5 }, .character)));
    // the end is a position an endpoint can take
    const e = moveEndpoint(.{ .t = t }, .{ .start = 0, .end = 3 }, .end, .character, 10);
    try testing.expectEqual(t.len, e.span.end);
}

test "text model: MoveEndpointByUnit moves one end and drags the other when they would cross" {
    const t = "one two three";
    var r = moveEndpoint(.{ .t = t }, .{ .start = 0, .end = 0 }, .end, .word, 2);
    try testing.expectEqualStrings("one two ", str(t, r.span));
    try testing.expectEqual(@as(i32, 2), r.moved);
    r = moveEndpoint(.{ .t = t }, r.span, .start, .word, 1);
    try testing.expectEqualStrings("two ", str(t, r.span));
    r = moveEndpoint(.{ .t = t }, r.span, .start, .word, 5); // runs out at the end of the text: the end follows
    try testing.expectEqual(@as(i32, 2), r.moved);
    try testing.expectEqual(t.len, r.span.start);
    try testing.expectEqual(t.len, r.span.end);
    r = moveEndpoint(.{ .t = t }, .{ .start = 4, .end = 7 }, .end, .word, -3);
    try testing.expectEqual(@as(usize, 0), r.span.end); // crossed the start: the start follows
    try testing.expectEqual(@as(usize, 0), r.span.start);
    r = moveEndpoint(.{ .t = t }, .{ .start = 0, .end = 3 }, .end, .document, 1);
    try testing.expectEqual(t.len, r.span.end);
}

test "text model: document, substituted units and an empty text" {
    const t = "x\ny";
    try testing.expectEqual(Unit.word, unitOf(1).?);
    try testing.expectEqual(Unit.line, unitOf(4).?);
    try testing.expectEqual(Unit.document, unitOf(5).?);
    try testing.expect(unitOf(7) == null);
    try testing.expectEqual(Span{ .start = 0, .end = 3 }, expand(.{ .t = t }, .{ .start = 2, .end = 2 }, .document));
    try testing.expectEqual(@as(i32, 0), move(.{ .t = t }, .{ .start = 0, .end = 3 }, .document, 1).moved);
    const e = move(.{ .t = "" }, .{ .start = 0, .end = 0 }, .line, 1);
    try testing.expectEqual(@as(i32, 0), e.moved);
    try testing.expectEqual(Span{ .start = 0, .end = 0 }, expand(.{ .t = "" }, .{ .start = 0, .end = 0 }, .word));
}

test "text model: a span held across a change snaps to the new text" {
    try testing.expectEqual(Span{ .start = 2, .end = 2 }, clamp("ab", .{ .start = 5, .end = 9 }));
    try testing.expectEqual(Span{ .start = 1, .end = 1 }, clamp("a\u{e9}", .{ .start = 2, .end = 1 }));
}

test "text model: boxes sit on the cell grid by line and column, clipped to the frame and the rows shown" {
    const t = "ab\ncde\nf";
    const f = Frame{ .x = 10, .y = 100, .w = 80, .h = 32, .cell_w = 8, .cell_h = 16, .view = 0 };
    var out: [4]Box = undefined;
    // "b\nc": the end of line 0 and the start of line 1
    var n = boxes(.{ .t = t }, f, .{ .start = 1, .end = 4 }, &out);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(Box{ .x = 18, .y = 100, .w = 8, .h = 16 }, out[0]);
    try testing.expectEqual(Box{ .x = 10, .y = 116, .w = 8, .h = 16 }, out[1]);
    // a caret: one box of no width
    n = boxes(.{ .t = t }, f, .{ .start = 5, .end = 5 }, &out);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqual(Box{ .x = 26, .y = 116, .w = 0, .h = 16 }, out[0]);
    // line 2 is below the two rows shown
    try testing.expectEqual(@as(usize, 0), boxes(.{ .t = t }, f, .{ .start = 7, .end = 8 }, &out));
    // a view that starts on line 1 shows line 2 on the second row
    var g = f;
    g.view = 3;
    n = boxes(.{ .t = t }, g, .{ .start = 7, .end = 8 }, &out);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqual(@as(i32, 116), out[0].y);
}

test "text model: a point finds its cell, and the ends of the text beyond it" {
    const t = "ab\ncde\nf";
    const f = Frame{ .x = 10, .y = 100, .w = 80, .h = 48, .cell_w = 8, .cell_h = 16, .view = 0 };
    try testing.expectEqual(@as(usize, 4), offsetAtPoint(.{ .t = t }, f, 20, 120)); // row 1, column 1
    try testing.expectEqual(@as(usize, 6), offsetAtPoint(.{ .t = t }, f, 80, 120)); // past the end of "cde"
    try testing.expectEqual(@as(usize, 7), offsetAtPoint(.{ .t = t }, f, 10, 140)); // row 2
    try testing.expectEqual(@as(usize, 8), offsetAtPoint(.{ .t = t }, f, 10, 400)); // below the text
    try testing.expectEqual(@as(usize, 0), offsetAtPoint(.{ .t = t }, f, 10, 50)); // above it
}

test "text model: the visible span and GetText's cut in UTF-16 units" {
    const t = "a\nb\nc\nd";
    try testing.expectEqual(Span{ .start = 2, .end = 6 }, visible(.{ .t = t }, 2, 2));
    try testing.expectEqual(Span{ .start = 4, .end = 7 }, visible(.{ .t = t }, 4, 5));
    try testing.expectEqualStrings("ab", cutUtf16("abc", 2));
    try testing.expectEqualStrings("abc", cutUtf16("abc", -1));
    try testing.expectEqualStrings("a", cutUtf16("a\u{1f600}", 2)); // the pair does not fit in one more unit
    try testing.expectEqualStrings("a\u{1f600}", cutUtf16("a\u{1f600}", 3));
}

test "text model: find goes forward or back, case-sensitive or not" {
    const t = "Foo foo FOO";
    try testing.expectEqual(@as(?usize, 4), find(t, "foo", false, false));
    try testing.expectEqual(@as(?usize, 0), find(t, "foo", false, true));
    try testing.expectEqual(@as(?usize, 8), find(t, "foo", true, true));
    try testing.expectEqual(@as(?usize, 4), find(t, "foo", true, false));
    try testing.expectEqual(@as(?usize, null), find(t, "bar", false, true));
    try testing.expectEqual(@as(?usize, null), find(t, "", false, true));
    try testing.expectEqual(@as(?usize, 8), find(t, "FOO", false, false));
}

test "text model: a span covering a whole line, break included, gets one box and no stray one on the next line" {
    const t = "ab\ncd\n";
    const f = Frame{ .x = 0, .y = 0, .w = 80, .h = 64, .cell_w = 8, .cell_h = 16, .view = 0 };
    var out: [4]Box = undefined;
    try testing.expectEqual(@as(usize, 1), boxes(.{ .t = t }, f, .{ .start = 0, .end = 3 }, &out));
    try testing.expectEqual(@as(u32, 16), out[0].w);
}

test "text model rows: a soft-wrapped paragraph is one line per screen row, and Move and expand go by row" {
    const t = "aaaa bbbb cccc\nxx\n";
    const d = Doc{ .t = t, .rows = &.{ 0, 5, 10, 15, 18 } };
    var sp = expand(d, .{ .start = 7, .end = 7 }, .line);
    try testing.expectEqualStrings("bbbb ", str(t, sp)); // the row, not the paragraph
    var m = move(d, sp, .line, 1);
    try testing.expectEqualStrings("cccc\n", str(t, m.span));
    m = move(d, m.span, .line, 1);
    try testing.expectEqualStrings("xx\n", str(t, m.span));
    m = move(d, m.span, .line, 1);
    try testing.expectEqualStrings("", str(t, m.span)); // the empty row after the last break
    try testing.expectEqual(@as(i32, 1), m.moved);
    m = move(d, m.span, .line, -9);
    try testing.expectEqual(@as(i32, -4), m.moved); // an insertion point: back over the four row starts
    try testing.expectEqual(Span{ .start = 0, .end = 0 }, m.span);
    // MoveEndpointByUnit by row
    const e = moveEndpoint(d, .{ .start = 5, .end = 5 }, .end, .line, 2);
    try testing.expectEqualStrings("bbbb cccc\n", str(t, e.span));
    // the same text with no rows is two hard lines and a final empty one
    sp = expand(.{ .t = t }, .{ .start = 7, .end = 7 }, .line);
    try testing.expectEqualStrings("aaaa bbbb cccc\n", str(t, sp));
}

test "text model rows: boxes are one per row, a point on a wrapped row finds its offset, and the visible span counts rows" {
    const t = "aaaa bbbb cccc\nxx\n";
    const d = Doc{ .t = t, .rows = &.{ 0, 5, 10, 15, 18 } };
    const f = Frame{ .x = 10, .y = 100, .w = 80, .h = 48, .cell_w = 8, .cell_h = 16, .view = 0 };
    var out: [8]Box = undefined;
    // "bb bbb cc": the end of row 1 through the start of row 2: two boxes, one per row
    var n = boxes(d, f, .{ .start = 7, .end = 12 }, &out);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(Box{ .x = 10 + 2 * 8, .y = 116, .w = 3 * 8, .h = 16 }, out[0]);
    try testing.expectEqual(Box{ .x = 10, .y = 132, .w = 2 * 8, .h = 16 }, out[1]);
    // the whole paragraph is three boxes (rows 0-2) plus the next paragraph's, clipped to the three rows shown
    n = boxes(d, f, .{ .start = 0, .end = t.len }, &out);
    try testing.expectEqual(@as(usize, 3), n);
    // a point on row 1, column 2
    try testing.expectEqual(@as(usize, 7), offsetAtPoint(d, f, 10 + 2 * 8 + 1, 100 + 16 + 2));
    // past the end of row 2's text
    try testing.expectEqual(@as(usize, 14), offsetAtPoint(d, f, 10 + 70, 100 + 32 + 2));
    // a view starting on row 2 shows rows 2, 3, 4
    var g = f;
    g.view = 10;
    try testing.expectEqual(@as(usize, 10), offsetAtPoint(d, g, 10, 100));
    try testing.expectEqual(@as(usize, 15), offsetAtPoint(d, g, 10, 116));
    // the visible span: two rows from row 1
    try testing.expectEqual(Span{ .start = 5, .end = 15 }, visible(d, 5, 2));
    var h2 = f;
    h2.view = 5;
    h2.shown = 2;
    try testing.expect(isShown(d, h2, 12));
    try testing.expect(!isShown(d, h2, 15));
    try testing.expect(!isShown(d, h2, 0));
    try testing.expect(!isShown(d, f, t.len)); // the fifth row of a three-row frame
    // a point past the end of a soft-wrapped row is on that row's last scalar, not the next row's start; the last row ends at the text's end
    try testing.expectEqual(@as(usize, 9), offsetAtPoint(d, f, 10 + 70, 100 + 16 + 2)); // row 1 "bbbb "
    try testing.expectEqual(@as(usize, 14), offsetAtPoint(d, f, 10 + 70, 100 + 32 + 2)); // row 2 ends in a hard break: before it
    const e2 = Doc{ .t = "aaaa bbbb", .rows = &.{ 0, 5 } };
    try testing.expectEqual(@as(usize, 9), offsetAtPoint(e2, f, 10 + 70, 100 + 16 + 2)); // the last row: the end of the text
}

// A Repl draws its committed scrollback lines from the top and always its input row on the bottom screen row; a partial line is not drawn.
const repl_text = "one\ntwo\nthree\npart\n> hi"; // lines: one two three, a partial "part", the input row "> hi"
const repl_frame = Frame{ .x = 0, .y = 0, .w = 400, .h = 80, .cell_w = 8, .cell_h = 16, .view = 0, .shown = 3, .tail_row = 4 };

test "text model repl geometry: at the bottom with a partial line open the input row has its box and the partial line none" {
    const d = Doc{ .t = repl_text };
    var out: [4]Box = undefined;
    const inp = repl_text.len - 4;
    try testing.expectEqual(@as(usize, 1), boxes(d, repl_frame, .{ .start = inp + 2, .end = inp + 2 }, &out)); // the caret
    try testing.expectEqual(@as(i32, 4 * 16), out[0].y); // the bottom row
    try testing.expectEqual(@as(i32, 2 * 8), out[0].x);
    const part = std.mem.indexOf(u8, repl_text, "part").?;
    try testing.expectEqual(@as(usize, 0), boxes(d, repl_frame, .{ .start = part, .end = part + 4 }, &out)); // never drawn
    try testing.expectEqual(@as(usize, inp + 2), offsetAtPoint(d, repl_frame, 2 * 8 + 1, 4 * 16 + 1)); // a point on the input row finds it
    try testing.expectEqual(@as(usize, repl_text.len), offsetAtPoint(d, repl_frame, 1, 3 * 16 + 1)); // the empty row between: no line
    var sp: [2]Span = undefined;
    try testing.expectEqual(@as(usize, 2), visibleSpans(d, repl_frame, &sp));
    try testing.expectEqual(Span{ .start = 0, .end = 14 }, sp[0]); // the three lines drawn: not the partial one
    try testing.expectEqual(Span{ .start = inp, .end = repl_text.len }, sp[1]);
    try testing.expect(isShown(d, repl_frame, inp));
    try testing.expect(!isShown(d, repl_frame, part));
}

test "text model repl geometry: a short scrollback leaves the input row on the bottom row, and a scrolled-up one still draws it" {
    const t = "one\n> hi";
    const d = Doc{ .t = t };
    var f = repl_frame;
    f.shown = 1;
    var out: [2]Box = undefined;
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 6, .end = 6 }, &out));
    try testing.expectEqual(@as(i32, 4 * 16), out[0].y); // not the row after the scrollback
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 0, .end = 3 }, &out));
    try testing.expectEqual(@as(i32, 0), out[0].y);
    var sp: [2]Span = undefined;
    try testing.expectEqual(@as(usize, 1), visibleSpans(d, f, &sp)); // the scrollback meets the input row: one run
    try testing.expectEqual(Span{ .start = 0, .end = t.len }, sp[0]);
    // scrolled up: lines two and three drawn, the input row (the last line) too, with the lines between and after not
    const up = Doc{ .t = "a\nb\nc\nd\ne\n> x" };
    var g = repl_frame;
    g.view = 2;
    g.shown = 2;
    try testing.expectEqual(@as(usize, 1), boxes(up, g, .{ .start = 10, .end = 10 }, &out));
    try testing.expectEqual(@as(i32, 4 * 16), out[0].y);
    try testing.expectEqual(@as(usize, 0), boxes(up, g, .{ .start = 6, .end = 7 }, &out)); // "d" is not drawn
    try testing.expectEqual(@as(usize, 1), boxes(up, g, .{ .start = 4, .end = 5 }, &out)); // "c" is the second row
    try testing.expectEqual(@as(i32, 16), out[0].y);
    try testing.expectEqual(@as(usize, 2), visibleSpans(up, g, &sp));
    try testing.expectEqual(Span{ .start = 2, .end = 6 }, sp[0]);
    try testing.expectEqual(Span{ .start = 10, .end = 13 }, sp[1]);
    // nothing drawn above the input row (an empty scrollback): the input row alone
    const none = Doc{ .t = "> " };
    var z = repl_frame;
    z.shown = 0;
    try testing.expectEqual(@as(usize, 1), visibleSpans(none, z, &sp));
    try testing.expectEqual(Span{ .start = 0, .end = 2 }, sp[0]);
}

test "text model: a Console draws only the lines it is told to, so its undrawn partial line has no box" {
    const d = Doc{ .t = "a\nb\npar" };
    var f = Frame{ .x = 0, .y = 0, .w = 400, .h = 80, .cell_w = 8, .cell_h = 16, .view = 0, .shown = 2 };
    var out: [2]Box = undefined;
    try testing.expectEqual(@as(usize, 0), boxes(d, f, .{ .start = 4, .end = 7 }, &out));
    f.shown = std.math.maxInt(usize);
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 4, .end = 7 }, &out));
}

test "text model rows: a CRLF break ends its row, belongs to it, and is no part of its box" {
    const t = "ab\r\ncd\r\nef cd";
    const d = Doc{ .t = t, .rows = &.{ 0, 4, 8, 11 } };
    try testing.expectEqualStrings("ab\r\n", str(t, expand(d, .{ .start = 1, .end = 1 }, .line)));
    try testing.expectEqualStrings("ef ", str(t, expand(d, .{ .start = 9, .end = 9 }, .line)));
    const f = Frame{ .x = 0, .y = 0, .w = 800, .h = 100, .cell_w = 10, .cell_h = 10, .view = 0 };
    var out: [4]Box = undefined;
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 0, .end = 4 }, &out));
    try testing.expectEqual(@as(u32, 20), out[0].w); // "ab", not the CR
    try testing.expectEqual(@as(usize, 2), boxes(d, f, .{ .start = 0, .end = 5 }, &out));
    // a point right of "ab" lands before the break
    try testing.expectEqual(@as(usize, 2), offsetAtPoint(d, f, 500, 2));
    // characters still step over the pair
    const m = move(d, .{ .start = 2, .end = 2 }, .character, 1);
    try testing.expectEqual(@as(usize, 4), m.span.start);
}

test "text model: a field scrolled sideways draws from its view: boxes, a point, shown and the visible range follow it" {
    const d = Doc{ .t = "abcdefghijklmno" };
    // ten columns of 8 px: the view starts at byte 6, so column 0 is 'g' and the text ends at column 9
    const f = Frame{ .x = 100, .y = 40, .w = 80, .h = 16, .cell_w = 8, .cell_h = 16, .view = 0, .hview = 6 };
    try testing.expect(!isShown(d, f, 5));
    try testing.expect(isShown(d, f, 6));
    try testing.expect(isShown(d, f, 15));
    var out: [4]Box = undefined;
    // "ij" is columns 2 and 3
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 8, .end = 10 }, &out));
    try testing.expectEqual(Box{ .x = 116, .y = 40, .w = 16, .h = 16 }, out[0]);
    // a span reaching in from the left is cut at the frame's edge; one wholly left of the view has no box
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 4, .end = 8 }, &out));
    try testing.expectEqual(Box{ .x = 100, .y = 40, .w = 16, .h = 16 }, out[0]);
    try testing.expectEqual(@as(usize, 0), boxes(d, f, .{ .start = 0, .end = 3 }, &out));
    try testing.expectEqual(@as(usize, 0), boxes(d, f, .{ .start = 3, .end = 6 }, &out));
    // the insertion point at the view's edge and at the end of the text
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 6, .end = 6 }, &out));
    try testing.expectEqual(@as(i32, 100), out[0].x);
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 15, .end = 15 }, &out));
    try testing.expectEqual(@as(i32, 172), out[0].x);
    // the point over column 3 is byte 9; left of the frame is the view's start
    try testing.expectEqual(@as(usize, 9), offsetAtPoint(d, f, 100 + 3 * 8 + 1, 48));
    try testing.expectEqual(@as(usize, 6), offsetAtPoint(d, f, 90, 48));
    // visible: the view to the end of the text, which fits
    var sp: [2]Span = undefined;
    try testing.expectEqual(@as(usize, 1), visibleSpans(d, f, &sp));
    try testing.expectEqual(Span{ .start = 6, .end = 15 }, sp[0]);
    // scrolled to the head of a text wider than the frame: the visible range stops where the frame does
    var h = f;
    h.hview = 0;
    try testing.expectEqual(@as(usize, 1), visibleSpans(d, h, &sp));
    try testing.expectEqual(Span{ .start = 0, .end = 10 }, sp[0]);
    try testing.expect(isShown(d, h, 9));
    try testing.expect(!isShown(d, h, 10));
    // no horizontal view: the whole line is visible, as before
    h.hview = null;
    _ = visibleSpans(d, h, &sp);
    try testing.expectEqual(Span{ .start = 0, .end = 15 }, sp[0]);
}

test "text model: the drawn caret glyph is a cell of its own: the text from it on is a column right of where its bytes put it" {
    const d = Doc{ .t = "abcdefghijklmno" };
    // at Home the row is "|abcdefghi": ten columns of 8 px, the glyph in column 0, 'a' in column 1 and 'i' in column 9
    var f = Frame{ .x = 100, .y = 40, .w = 80, .h = 16, .cell_w = 8, .cell_h = 16, .view = 0, .hview = 0, .caret_glyph = 0 };
    var sp: [2]Span = undefined;
    try testing.expectEqual(@as(usize, 1), visibleSpans(d, f, &sp));
    try testing.expectEqual(Span{ .start = 0, .end = 9 }, sp[0]);
    try testing.expect(isShown(d, f, 8)); // 'i'
    try testing.expect(!isShown(d, f, 9)); // 'j' is past the last column: ScrollIntoView has to scroll
    // 'b' is column 2; the insertion point at the caret is the glyph's own cell, the one after 'a' is column 2
    var out: [4]Box = undefined;
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 1, .end = 2 }, &out));
    try testing.expectEqual(@as(i32, 100 + 2 * 8), out[0].x);
    try testing.expectEqual(@as(u32, 8), out[0].w);
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 0, .end = 0 }, &out));
    try testing.expectEqual(@as(i32, 100), out[0].x);
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 1, .end = 1 }, &out));
    try testing.expectEqual(@as(i32, 100 + 2 * 8), out[0].x);
    // a span over "ab" runs from the 'a' (column 1) to the end of 'b' (column 3)
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 0, .end = 2 }, &out));
    try testing.expectEqual(@as(i32, 100 + 8), out[0].x);
    try testing.expectEqual(@as(u32, 16), out[0].w);
    // points: the glyph's cell is the caret, column 2 is 'b'
    try testing.expectEqual(@as(usize, 0), offsetAtPoint(d, f, 100 + 4, 48));
    try testing.expectEqual(@as(usize, 0), offsetAtPoint(d, f, 100 + 8 + 4, 48));
    try testing.expectEqual(@as(usize, 1), offsetAtPoint(d, f, 100 + 2 * 8 + 4, 48));
    // a caret mid-view: the glyph before byte 9 ('j') in a view from 6 ("ghi|jklmno"): 'j' is column 4, 'o' column 9
    f.hview = 6;
    f.caret_glyph = 9;
    try testing.expectEqual(@as(usize, 1), visibleSpans(d, f, &sp));
    try testing.expectEqual(Span{ .start = 6, .end = 15 }, sp[0]);
    try testing.expectEqual(@as(usize, 1), boxes(d, f, .{ .start = 9, .end = 10 }, &out));
    try testing.expectEqual(@as(i32, 100 + 4 * 8), out[0].x);
    try testing.expectEqual(@as(usize, 9), offsetAtPoint(d, f, 100 + 3 * 8 + 1, 48)); // the glyph cell
    try testing.expectEqual(@as(usize, 10), offsetAtPoint(d, f, 100 + 5 * 8 + 1, 48)); // 'k'
    // no glyph (an unlit field): columns are the bytes' own, as before
    f.caret_glyph = null;
    try testing.expectEqual(@as(usize, 9), offsetAtPoint(d, f, 100 + 3 * 8 + 1, 48));
}
