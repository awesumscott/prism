//! Greedy word wrap over grapheme clusters. Breaks prefer whitespace; a word longer than the width
//! hard-breaks at a cluster boundary; explicit newlines (`\n`, `\r`, `\r\n`) always break. A line holds
//! at least one cluster, so a glyph wider than the width sits alone on its line (and clips when drawn).
//!
//! The text is a sequence of SEGMENTS (one slice for `TextBlock`, its runs for `RichText`) addressed by
//! global byte offsets into their concatenation; clusters never span segments. Width comes from a
//! `measurer` with `textWidth(bytes) u16` (`Columns`, a `LayoutContext`, a pixel `FontMetrics`), applied
//! to each segment's piece of a span and summed: exactly how a painter advances piece by piece, so the
//! measured line agrees with the drawn one, kerning within a piece included.

const std = @import("std");
const unicode = @import("unicode.zig");

/// One wrapped line: global byte range `[start, end)` with trailing whitespace trimmed, and its width.
pub const Line = struct { start: usize, end: usize, width: u16 };

/// The cell measurer: display columns.
pub const Columns = struct {
    pub fn textWidth(_: Columns, bytes: []const u8) u16 {
        return unicode.displayWidth(bytes);
    }
};

/// `segments` is a slice (not a tuple literal). A segment is a byte slice, or anything with a `.text` byte slice (a `RichText` run).
fn bytesOf(item: anytype) []const u8 {
    return if (@TypeOf(item) == []const u8) item else item.text;
}

/// Walks `segments`: a slice (or pointer to an array) by index, or a restartable generator with `next()` (a copy
/// starts over; `mnemonic.Spans` is one), so a label of any length is wrapped without first being copied.
fn Walk(comptime T: type) type {
    return struct {
        segs: T,
        i: usize = 0,
        const gen = @typeInfo(T) == .@"struct" and @hasDecl(T, "next");
        fn next(self: *@This()) ?(if (gen) @typeInfo(@typeInfo(@TypeOf(T.next)).@"fn".return_type.?).optional.child else @TypeOf(self.segs[0])) {
            if (gen) return self.segs.next();
            if (self.i >= self.segs.len) return null;
            defer self.i += 1;
            return self.segs[self.i];
        }
    };
}
fn walk(segments: anytype) Walk(@TypeOf(segments)) {
    return .{ .segs = segments };
}

/// Width of the global span `[a, b)` across `segments`.
pub fn spanWidth(segments: anytype, a: usize, b: usize, measurer: anytype) u16 {
    var w: u16 = 0;
    var base: usize = 0;
    var w_it = walk(segments);
    while (w_it.next()) |item| {
        const seg = bytesOf(item);
        const lo = @max(a, base);
        const hi = @min(b, base + seg.len);
        if (lo < hi) w +|= measurer.textWidth(seg[lo - base .. hi - base]);
        base += seg.len;
        if (base >= b) break;
    }
    return w;
}

/// Call `sink.line(Line) bool` for each wrapped line, in order, until it returns false. Always emits
/// at least one line (empty text is one empty line). `max_w == 0` disables wrapping (newlines only).
pub fn forEachLine(segments: anytype, max_w: u16, measurer: anytype, sink: anytype) void {
    var line_start: usize = 0;
    var have_brk = false; // a whitespace run inside the current line
    var brk_end: usize = 0; // where that run starts (the line's end if we break there)
    var brk_next: usize = 0; // where it stops (the next line's start)
    var base: usize = 0;
    var w_it = walk(segments);
    while (w_it.next()) |item| {
        const seg = bytesOf(item);
        var it = unicode.GraphemeIterator.init(seg);
        var off: usize = 0;
        while (it.next()) |cl| {
            const g = base + off;
            const g_end = g + cl.bytes.len;
            off += cl.bytes.len;
            const c0 = cl.bytes[0];
            if (c0 == '\n' or c0 == '\r') {
                const end = if (have_brk and brk_next == g) brk_end else g;
                if (!emit(segments, line_start, end, measurer, sink)) return;
                line_start = g_end;
                have_brk = false;
                continue;
            }
            if (c0 == ' ' or c0 == '\t') {
                if (!(have_brk and brk_next == g)) brk_end = g; // a new whitespace run
                have_brk = true;
                brk_next = g_end;
                continue; // whitespace never forces a break; it is trimmed at one
            }
            if (max_w == 0 or g == line_start) continue;
            if (spanWidth(segments, line_start, g_end, measurer) <= max_w) continue;
            if (have_brk and brk_end > line_start) { // soft break at the last whitespace run
                if (!emit(segments, line_start, brk_end, measurer, sink)) return;
                line_start = brk_next;
                have_brk = false;
                // the carried word may still be too wide on its own line: hard-break before this cluster
                if (g == line_start or spanWidth(segments, line_start, g_end, measurer) <= max_w) continue;
            }
            if (!emit(segments, line_start, g, measurer, sink)) return; // hard break inside a word
            line_start = g;
            have_brk = false;
        }
        base += seg.len;
    }
    const end = if (have_brk and brk_next == base) brk_end else base;
    _ = emit(segments, line_start, end, measurer, sink);
}

fn emit(segments: anytype, start: usize, end: usize, measurer: anytype, sink: anytype) bool {
    return sink.line(.{ .start = start, .end = end, .width = spanWidth(segments, start, end, measurer) });
}

/// Line count and widest line: what a wrapping control's `measure` reports.
pub const Extent = struct {
    lines: u16 = 0,
    width: u16 = 0,
    pub fn line(e: *Extent, l: Line) bool {
        e.lines +|= 1;
        e.width = @max(e.width, l.width);
        return true;
    }
};

pub fn extent(segments: anytype, max_w: u16, measurer: anytype) Extent {
    var e: Extent = .{};
    forEachLine(segments, max_w, measurer, &e);
    return e;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

const Collect = struct {
    buf: [16]Line = undefined,
    n: usize = 0,
    fn line(self: *Collect, l: Line) bool {
        self.buf[self.n] = l;
        self.n += 1;
        return self.n < self.buf.len;
    }
    fn texts(self: *const Collect, src: []const u8, out: *[16][]const u8) []const []const u8 {
        for (self.buf[0..self.n], 0..) |l, i| out[i] = src[l.start..l.end];
        return out[0..self.n];
    }
};

fn expectLines(src: []const u8, max_w: u16, want: []const []const u8) !void {
    var c: Collect = .{};
    forEachLine(&[_][]const u8{src}, max_w, Columns{}, &c);
    var out: [16][]const u8 = undefined;
    const got = c.texts(src, &out);
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "wrap: breaks at whitespace, trims the break, keeps words whole" {
    try expectLines("the quick brown fox", 10, &.{ "the quick", "brown fox" });
    try expectLines("the quick brown fox", 9, &.{ "the quick", "brown fox" });
    try expectLines("the quick brown fox", 8, &.{ "the", "quick", "brown", "fox" });
    try expectLines("a  b", 1, &.{ "a", "b" }); // a whitespace run is one break
    try expectLines("fits", 10, &.{"fits"});
    try expectLines("", 10, &.{""});
}

test "wrap: a word longer than the width hard-breaks; so does one carried past a soft break" {
    try expectLines("abcdefghij", 4, &.{ "abcd", "efgh", "ij" });
    try expectLines("ab cdefghij", 4, &.{ "ab", "cdef", "ghij" });
}

test "wrap: explicit newlines break; trailing and leading whitespace" {
    try expectLines("one\ntwo", 80, &.{ "one", "two" });
    try expectLines("a\r\nb\n\nc", 80, &.{ "a", "b", "", "c" });
    try expectLines("end  ", 80, &.{"end"}); // trailing whitespace trimmed
    try expectLines("  lead", 80, &.{"  lead"}); // leading whitespace kept (indent)
    try expectLines("  leading word", 6, &.{ "  lead", "ing", "word" }); // no break at the indent itself
}

test "wrap: width 0 disables wrapping; display width counts wide clusters as two" {
    try expectLines("no wrap here", 0, &.{"no wrap here"});
    try expectLines("日本語", 4, &.{ "日本", "語" });
    try expectLines("日本", 1, &.{ "日", "本" }); // too wide for the line: alone on it, never split
    try expectLines("e\u{301}e\u{301}", 1, &.{ "e\u{301}", "e\u{301}" }); // a cluster is never split
}

test "wrap: lines span segments; widths are summed per segment piece" {
    const segs = [_][]const u8{ "red ", "blue gre", "en" };
    var c: Collect = .{};
    forEachLine(&segs, 6, Columns{}, &c);
    try testing.expectEqual(@as(usize, 3), c.n);
    try testing.expectEqual(Line{ .start = 0, .end = 3, .width = 3 }, c.buf[0]); // "red"
    try testing.expectEqual(Line{ .start = 4, .end = 8, .width = 4 }, c.buf[1]); // "blue"
    try testing.expectEqual(Line{ .start = 9, .end = 14, .width = 5 }, c.buf[2]); // "gre"+"en"
}

test "wrap: extent reports line count and widest line" {
    const e = extent(&[_][]const u8{"the quick brown fox"}, 10, Columns{});
    try testing.expectEqual(@as(u16, 2), e.lines);
    try testing.expectEqual(@as(u16, 9), e.width);
}

test "wrap: a proportional measurer decides by its own widths" {
    const Wide = struct { // 'm' is 3 units, everything else 1
        pub fn textWidth(_: @This(), b: []const u8) u16 {
            var w: u16 = 0;
            for (b) |ch| w += if (ch == 'm') 3 else 1;
            return w;
        }
    };
    var c: Collect = .{};
    forEachLine(&[_][]const u8{"mm ii mm"}, 6, Wide{}, &c);
    try testing.expectEqual(@as(usize, 3), c.n); // by columns this would be "mm ii" / "mm"
    try testing.expectEqual(@as(u16, 6), c.buf[0].width); // "mm"
    try testing.expectEqual(@as(u16, 2), c.buf[1].width); // "ii": "ii mm" would be 9
    try testing.expectEqual(@as(u16, 6), c.buf[2].width); // "mm"
}
