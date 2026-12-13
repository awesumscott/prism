//! The one editing core: a byte buffer the caller owns, a caret and an optional selection anchor, and the
//! operations over them. Free functions over caller storage, so nothing is instantiated per capacity and no
//! struct points into its parent. `replace` is the single function that writes the buffer; every other edit is
//! a call to it. It decides, before any byte moves, whether the edit fits and whether it changes anything, so a
//! caller never keeps a shadow copy to know whether to notify.
//!
//! Users: TextInput, TextArea and Console's input row (offsets are bytes; every step is by UTF-8 scalar).

const std = @import("std");
const unicode = @import("unicode.zig");

pub const State = struct { len: usize = 0, caret: usize = 0, anchor: ?usize = null };
pub const Range = struct { lo: usize, hi: usize };
pub const Outcome = enum { rejected, unchanged, changed };

/// The most bytes of IME composition a control keeps.
pub const max_preedit: usize = 256;
/// A byte range into the preedit text: `start == end` is a caret, wider is the clause being converted.
pub const PreeditCursor = struct { start: u16, end: u16 };

/// The IME composition in progress: drawn at the caret, never in the buffer. Fixed storage, no allocation.
pub const Preedit = struct {
    bytes: [max_preedit]u8 = undefined,
    len: u16 = 0,
    cur: PreeditCursor = .{ .start = 0, .end = 0 },

    /// Take `txt` (cut at a scalar boundary to `max_preedit`) and its cursor: null puts both ends at the end;
    /// else the pair is ordered, clamped to the text, and each end moved down to a scalar boundary.
    pub fn set(self: *Preedit, txt: []const u8, cursor: ?PreeditCursor) void {
        const cut = unicode.cutScalar(txt, max_preedit);
        @memcpy(self.bytes[0..cut.len], cut);
        self.len = @intCast(cut.len);
        const c = cursor orelse {
            self.cur = .{ .start = self.len, .end = self.len };
            return;
        };
        const lo = @min(@min(c.start, c.end), self.len);
        const hi = @min(@max(c.start, c.end), self.len);
        self.cur = .{
            .start = @intCast(unicode.floorScalar(cut, lo)),
            .end = @intCast(unicode.floorScalar(cut, hi)),
        };
    }

    pub fn clear(self: *Preedit) void {
        self.len = 0;
        self.cur = .{ .start = 0, .end = 0 };
    }

    pub fn slice(self: *const Preedit) []const u8 {
        return self.bytes[0..self.len];
    }

    pub fn active(self: *const Preedit) bool {
        return self.len > 0;
    }
};

pub fn text(buf: []const u8, st: State) []const u8 {
    return buf[0..st.len];
}

/// The selected span, or null when there is no anchor or it equals the caret.
pub fn selection(st: State) ?Range {
    const a = st.anchor orelse return null;
    if (a == st.caret) return null;
    return .{ .lo = @min(a, st.caret), .hi = @max(a, st.caret) };
}

/// Replace `buf[lo..hi]` with `bytes`. `.rejected`: it does not fit, nothing touched. `.unchanged`: `bytes` equals
/// what is there (caret to `hi`, anchor cleared). `.changed`: written, caret after `bytes`, anchor cleared.
/// `bytes` may be a slice of the live text `buf[0..st.len]` (a paste or reinsert from the field's own text,
/// overlapping `[lo, len)` in any way): the result is the same as if it were a separate copy.
pub fn replace(buf: []u8, st: *State, lo: usize, hi: usize, bytes: []const u8) Outcome {
    std.debug.assert(lo <= hi and hi <= st.len);
    if (st.len - (hi - lo) + bytes.len > buf.len) return .rejected;
    if (std.mem.eql(u8, buf[lo..hi], bytes)) {
        st.caret = hi;
        st.anchor = null;
        return .unchanged;
    }
    const n = bytes.len;
    const tail = st.len - hi;
    const base = @intFromPtr(buf.ptr);
    const at = @intFromPtr(bytes.ptr);
    if (n != 0 and at >= base and at < base + buf.len) {
        // `bytes` lives in `buf`: name it by offset and order the moves so none reads what another wrote.
        const b = at - base;
        std.debug.assert(b + n <= st.len);
        if (n <= hi - lo) {
            // Shrinking or equal: the copy lands below `hi`, so it cannot touch the tail; the source is still whole.
            @memmove(buf[lo..][0..n], buf[b..][0..n]);
            @memmove(buf[lo + n ..][0..tail], buf[hi..st.len]);
        } else {
            // Growing: move the tail up first. What lay below `hi` is untouched (the tail lands at `lo + n > hi`),
            // what lay at or above `hi` is now `n - (hi - lo)` higher; the source is those two runs, in order.
            const delta = n - (hi - lo);
            @memmove(buf[lo + n ..][0..tail], buf[hi..st.len]);
            const len1 = if (b >= hi) 0 else @min(n, hi - b);
            if (len1 != 0) @memmove(buf[lo..][0..len1], buf[b..][0..len1]);
            if (len1 < n) {
                const src2 = (if (b >= hi) b else hi) + delta;
                @memmove(buf[lo + len1 ..][0 .. n - len1], buf[src2..][0 .. n - len1]);
            }
        }
    } else {
        @memmove(buf[lo + n ..][0..tail], buf[hi..st.len]);
        @memcpy(buf[lo..][0..n], bytes);
    }
    st.len = lo + n + tail;
    st.caret = lo + n;
    st.anchor = null;
    return .changed;
}

/// Over the selection, else at the caret.
pub fn insert(buf: []u8, st: *State, bytes: []const u8) Outcome {
    const r = selection(st.*) orelse Range{ .lo = st.caret, .hi = st.caret };
    return replace(buf, st, r.lo, r.hi, bytes);
}

pub fn deleteLeft(buf: []u8, st: *State) Outcome {
    if (selection(st.*)) |r| return replace(buf, st, r.lo, r.hi, "");
    if (st.caret == 0) return .unchanged;
    return replace(buf, st, unicode.prevScalar(buf, st.caret), st.caret, "");
}

pub fn deleteRight(buf: []u8, st: *State) Outcome {
    if (selection(st.*)) |r| return replace(buf, st, r.lo, r.hi, "");
    if (st.caret == st.len) return .unchanged;
    return replace(buf, st, st.caret, unicode.nextScalar(buf, st.caret, st.len), "");
}

/// Whole text, cut to the buffer at a scalar boundary; the caret ends at the end.
pub fn load(buf: []u8, st: *State, txt: []const u8) Outcome {
    const cut = unicode.cutScalar(txt, buf.len);
    st.anchor = null;
    return replace(buf, st, 0, st.len, cut);
}

/// Move the caret to `pos`; `extend` keeps (or starts) a selection, otherwise it is cleared. True when the caret
/// or the anchor changed.
pub fn moveTo(st: *State, pos: usize, extend: bool) bool {
    std.debug.assert(pos <= st.len);
    const old_caret = st.caret;
    const old_anchor = st.anchor;
    if (extend) {
        if (st.anchor == null) st.anchor = st.caret;
    } else st.anchor = null;
    st.caret = pos;
    return st.caret != old_caret or st.anchor != old_anchor;
}

pub fn left(buf: []const u8, st: State) usize {
    return unicode.prevScalar(buf, st.caret);
}

pub fn right(buf: []const u8, st: State) usize {
    return unicode.nextScalar(buf, st.caret, st.len);
}

/// The byte after the last `\n` before `pos`, else 0.
pub fn lineStart(txt: []const u8, pos: usize) usize {
    return if (std.mem.findScalarLast(u8, txt[0..pos], '\n')) |i| i + 1 else 0;
}

/// The index of the first `\n` at or after `pos`, else `txt.len`.
pub fn lineEnd(txt: []const u8, pos: usize) usize {
    return std.mem.findScalarPos(u8, txt, pos, '\n') orelse txt.len;
}

pub fn encode(cp: u21, out: *[4]u8) []const u8 {
    const n = std.unicode.utf8Encode(cp, out) catch return "";
    return out[0..n];
}

fn loaded(buf: []u8, st: *State, s: []const u8) void {
    _ = load(buf, st, s);
}

test "replace refuses what does not fit and changes nothing" {
    var buf: [4]u8 = undefined;
    var st: State = .{};
    loaded(&buf, &st, "abcd");
    _ = moveTo(&st, 1, false);
    _ = moveTo(&st, 2, true);
    try std.testing.expectEqual(Outcome.rejected, insert(&buf, &st, "€"));
    try std.testing.expectEqualStrings("abcd", text(&buf, st));
    const r = selection(st).?;
    try std.testing.expectEqual(@as(usize, 1), r.lo);
    try std.testing.expectEqual(@as(usize, 2), r.hi);
}

test "replace reports unchanged for identical bytes" {
    var buf: [8]u8 = undefined;
    var st: State = .{};
    loaded(&buf, &st, "abc");
    _ = moveTo(&st, 1, false);
    _ = moveTo(&st, 2, true);
    try std.testing.expectEqual(Outcome.unchanged, insert(&buf, &st, "b"));
    try std.testing.expectEqualStrings("abc", text(&buf, st));
    try std.testing.expectEqual(@as(usize, 2), st.caret);
    try std.testing.expect(selection(st) == null);
}

test "insert, deleteLeft, deleteRight step by scalar" {
    var buf: [16]u8 = undefined;
    var st: State = .{};
    loaded(&buf, &st, "a€b");
    _ = moveTo(&st, 4, false);
    try std.testing.expectEqual(Outcome.changed, deleteLeft(&buf, &st));
    try std.testing.expectEqualStrings("ab", text(&buf, st));
    try std.testing.expectEqual(@as(usize, 1), st.caret);

    loaded(&buf, &st, "a€b");
    _ = moveTo(&st, 1, false);
    try std.testing.expectEqual(Outcome.changed, deleteRight(&buf, &st));
    try std.testing.expectEqualStrings("ab", text(&buf, st));
    try std.testing.expectEqual(@as(usize, 1), st.caret);

    try std.testing.expectEqual(Outcome.changed, insert(&buf, &st, "€"));
    try std.testing.expectEqualStrings("a€b", text(&buf, st));
    try std.testing.expectEqual(@as(usize, 4), st.caret);
    _ = moveTo(&st, 0, false);
    try std.testing.expectEqual(Outcome.unchanged, deleteLeft(&buf, &st));
    _ = moveTo(&st, st.len, false);
    try std.testing.expectEqual(Outcome.unchanged, deleteRight(&buf, &st));
}

test "load cuts at a scalar boundary" {
    var buf: [4]u8 = undefined;
    var st: State = .{};
    try std.testing.expectEqual(Outcome.changed, load(&buf, &st, "abc€"));
    try std.testing.expectEqualStrings("abc", text(&buf, st));
    try std.testing.expectEqual(@as(usize, 3), st.caret);
}

test "moveTo extends from the first anchor and collapses" {
    var buf: [8]u8 = undefined;
    var st: State = .{};
    loaded(&buf, &st, "abcd");
    _ = moveTo(&st, 3, false);
    try std.testing.expect(moveTo(&st, 1, true));
    try std.testing.expectEqual(Range{ .lo = 1, .hi = 3 }, selection(st).?);
    try std.testing.expect(moveTo(&st, 0, true));
    try std.testing.expectEqual(Range{ .lo = 0, .hi = 3 }, selection(st).?);
    try std.testing.expect(moveTo(&st, 2, false));
    try std.testing.expect(selection(st) == null);
    try std.testing.expect(!moveTo(&st, 2, false));
}

test "lineStart/lineEnd" {
    const t = "ab\ncd\n";
    try std.testing.expectEqual(@as(usize, 3), lineStart(t, 4));
    try std.testing.expectEqual(@as(usize, 5), lineEnd(t, 4));
    try std.testing.expectEqual(@as(usize, 6), lineStart(t, 6));
    try std.testing.expectEqual(@as(usize, 6), lineEnd(t, 6));
    try std.testing.expectEqual(@as(usize, 0), lineStart(t, 2));
}

test "replace with bytes that alias the buffer" {
    var buf: [8]u8 = undefined;
    var st: State = .{};
    loaded(&buf, &st, "abcd");
    try std.testing.expectEqual(Outcome.changed, replace(&buf, &st, 4, 4, buf[0..2]));
    try std.testing.expectEqualStrings("abcdab", text(&buf, st));
}

test "replace with bytes that overlap the moved tail or the replaced span" {
    var buf: [8]u8 = undefined;
    var st: State = .{};
    loaded(&buf, &st, "abcd");
    try std.testing.expectEqual(Outcome.changed, replace(&buf, &st, 0, 1, buf[2..4]));
    try std.testing.expectEqualStrings("cdbcd", text(&buf, st));
    loaded(&buf, &st, "abcd");
    try std.testing.expectEqual(Outcome.changed, replace(&buf, &st, 0, 3, buf[1..2]));
    try std.testing.expectEqualStrings("bd", text(&buf, st));
}

test "replace: every aliased source against a separate-copy model" {
    const src = "abcdefg";
    var lo: usize = 0;
    while (lo <= src.len) : (lo += 1) {
        var hi = lo;
        while (hi <= src.len) : (hi += 1) {
            var b: usize = 0;
            while (b <= src.len) : (b += 1) {
                var n: usize = 0;
                while (b + n <= src.len) : (n += 1) {
                    var buf: [16]u8 = undefined;
                    var st: State = .{};
                    loaded(&buf, &st, src);
                    var want: [16]u8 = undefined;
                    @memcpy(want[0..lo], src[0..lo]);
                    @memcpy(want[lo..][0..n], src[b..][0..n]);
                    @memcpy(want[lo + n ..][0 .. src.len - hi], src[hi..]);
                    _ = replace(&buf, &st, lo, hi, buf[b..][0..n]);
                    try std.testing.expectEqualStrings(want[0 .. lo + n + src.len - hi], text(&buf, st));
                    try std.testing.expectEqual(lo + n, st.caret);
                }
            }
        }
    }
}

test "encode" {
    var out: [4]u8 = undefined;
    try std.testing.expectEqualStrings("€", encode(0x20AC, &out));
    try std.testing.expectEqualStrings("", encode(0xD800, &out));
}

test "Preedit.set cuts at a scalar boundary and snaps the cursor" {
    var p: Preedit = .{};
    var big: [257]u8 = undefined;
    @memset(big[0..255], 'a');
    big[255] = 0xC3;
    big[256] = 0xA9; // é straddles the cap
    p.set(&big, null);
    try std.testing.expectEqual(@as(u16, 255), p.len);
    try std.testing.expectEqual(PreeditCursor{ .start = 255, .end = 255 }, p.cur);
    p.set("a\u{e9}", .{ .start = 2, .end = 1 }); // é at 1..3; 2 is inside it
    try std.testing.expectEqual(PreeditCursor{ .start = 1, .end = 1 }, p.cur);
    p.set("a\u{e9}", .{ .start = 9, .end = 0 });
    try std.testing.expectEqual(PreeditCursor{ .start = 0, .end = 3 }, p.cur);
    p.set("ab", null);
    try std.testing.expectEqual(PreeditCursor{ .start = 2, .end = 2 }, p.cur);
    try std.testing.expect(p.active());
    p.clear();
    try std.testing.expect(!p.active());
    try std.testing.expectEqualStrings("", p.slice());
}
