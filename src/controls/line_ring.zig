//! `LineRing(cap, line_cap)` — a fixed-capacity FIFO of byte lines, all inline storage. Console's
//! scrollback and Repl's command history are both one: the newest `cap` lines stay, the oldest is evicted
//! by the push that needs its slot.
//!
//! Every line is written into a slot that was cleared first, so a line that is shorter (or empty) never
//! shows the evicted line's bytes. Console also builds a line in place (`append` into the head slot before
//! it is committed): `clearHead`, `headLen`, `headWrite`, `headTrim` and `commit` are that partial-line
//! face. The ring has `cap + 1` slots: the extra one is the reserved head, so a full ring still holds `cap`
//! committed lines while the partial one is built, and `get` never shows partial text. A line longer than `line_cap` is cut at a scalar boundary.

const std = @import("std");
const unicode = @import("../text/unicode.zig");

pub fn LineRing(comptime cap: usize, comptime line_cap: usize) type {
    comptime std.debug.assert(cap >= 1);
    comptime std.debug.assert(line_cap >= 1);
    return struct {
        const Self = @This();

        const slots = cap + 1;

        lines: [slots][line_cap]u8 = undefined,
        lens: [slots]usize = @splat(0),
        /// Lines ever committed (monotonic); the head (next write target) is `total % slots`.
        total: usize = 0,

        /// Commit `bytes` as a whole line (cut to `line_cap` at a scalar boundary), clearing the slot first.
        pub fn push(self: *Self, bytes: []const u8) void {
            self.clearHead();
            self.headWrite(unicode.cutScalar(bytes, line_cap));
            self.commit();
        }

        /// Live line `i`, oldest = 0; null when out of range.
        pub fn get(self: *const Self, i: usize) ?[]const u8 {
            if (i >= self.count()) return null;
            const slot = (self.oldestSeq() + i) % slots;
            return self.lines[slot][0..self.lens[slot]];
        }

        /// Live lines (at most `cap`).
        pub fn count(self: *const Self) usize {
            return @min(self.total, cap);
        }

        /// The sequence number of the oldest live line (how many have been evicted).
        pub fn oldestSeq(self: *const Self) usize {
            return self.total -| cap;
        }

        fn headSlot(self: *const Self) usize {
            return self.total % slots;
        }

        /// Empty the head slot (zeroing its bytes): the start of a fresh line.
        pub fn clearHead(self: *Self) void {
            const slot = self.headSlot();
            self.lines[slot] = @splat(0);
            self.lens[slot] = 0;
        }

        /// Bytes in the head (uncommitted) line.
        pub fn headLen(self: *const Self) usize {
            return self.lens[self.headSlot()];
        }

        /// The head line so far.
        pub fn head(self: *const Self) []const u8 {
            const slot = self.headSlot();
            return self.lines[slot][0..self.lens[slot]];
        }

        /// Append to the head line; the caller has checked it fits (`headLen() + bytes.len <= line_cap`).
        pub fn headWrite(self: *Self, bytes: []const u8) void {
            const slot = self.headSlot();
            @memcpy(self.lines[slot][self.lens[slot]..][0..bytes.len], bytes);
            self.lens[slot] += bytes.len;
        }

        /// Drop the last `n` bytes of the head line.
        pub fn headTrim(self: *Self, n: usize) void {
            self.lens[self.headSlot()] -= n;
        }

        /// Commit the head line; the next slot becomes the head (the oldest line is evicted when full).
        pub fn commit(self: *Self) void {
            self.total += 1;
        }
    };
}

const testing = std.testing;

test "LineRing: FIFO order, eviction, get out of range is null" {
    var r = LineRing(3, 8){};
    try testing.expect(r.get(0) == null);
    r.push("A");
    r.push("B");
    r.push("C");
    r.push("D");
    try testing.expectEqual(@as(usize, 3), r.count());
    try testing.expectEqual(@as(usize, 1), r.oldestSeq());
    try testing.expectEqualStrings("B", r.get(0).?);
    try testing.expectEqualStrings("D", r.get(2).?);
    try testing.expect(r.get(3) == null);
}

test "LineRing: a partial head line on a full ring is not a live line" {
    var r = LineRing(3, 8){};
    for ([_][]const u8{ "A", "B", "C" }) |l| r.push(l);
    r.clearHead();
    r.headWrite("par");
    try testing.expectEqual(@as(usize, 3), r.count());
    try testing.expectEqualStrings("A", r.get(0).?);
    try testing.expectEqualStrings("par", r.head());
    r.commit();
    try testing.expectEqualStrings("B", r.get(0).?);
    try testing.expectEqualStrings("par", r.get(2).?);
}

test "LineRing: an empty push after a wrap is empty, not the evicted line" {
    var r = LineRing(3, 8){};
    for ([_][]const u8{ "A", "B", "C", "" }) |l| r.push(l);
    try testing.expectEqualStrings("", r.get(2).?);
    try testing.expectEqualStrings("B", r.get(0).?);
}

test "LineRing: a long line is cut at a scalar boundary" {
    var r = LineRing(2, 4){};
    r.push("ab\u{20AC}"); // 5 bytes into 4: the euro does not fit whole
    try testing.expectEqualStrings("ab", r.get(0).?);
}
