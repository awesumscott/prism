//! `FixedBuf(cap)` — a fixed-capacity byte appender (no allocation). The shared substrate for the
//! library's byte emitters: the ANSI delta buffer and the semantic-tree text sink both build on it.

const std = @import("std");
const unicode = @import("../text/unicode.zig");

pub fn FixedBuf(comptime cap: usize) type {
    return struct {
        const Self = @This();
        bytes: [cap]u8 = undefined,
        len: usize = 0,
        /// Set once a `put`/`push` clamped (some bytes did not fit). Sticky: it is how a consumer tells a
        /// whole buffer from a cut one.
        truncated: bool = false,

        /// Append `s`, clamped to the room left and to a UTF-8 scalar boundary (a clamp never splits a
        /// scalar); a clamp sets `truncated`.
        pub fn put(self: *Self, s: []const u8) void {
            _ = self.push(s);
        }
        /// `put`, returning the slice of `bytes` that now holds the stored part of `s` (shorter than `s`
        /// when it clamped, empty when nothing fit). Valid until the buffer is reset or moved.
        pub fn push(self: *Self, s: []const u8) []const u8 {
            var sb = SliceBuf{ .bytes = &self.bytes, .len = self.len, .truncated = self.truncated };
            const stored = sb.push(s);
            self.len = sb.len;
            self.truncated = sb.truncated;
            return stored;
        }
        /// Append the decimal form of `v` (best-effort; a formatting failure appends nothing).
        pub fn putNum(self: *Self, v: u16) void {
            var t: [6]u8 = undefined;
            self.put(std.mem.print(&t, "{d}", .{v}) catch return);
        }
        pub fn slice(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }
    };
}

/// `FixedBuf` over a caller's slice: the same clamp-to-a-scalar-boundary `put`/`push`, with the capacity a
/// run-time fact. For an emitter whose destination is the caller's buffer (a serializer, a narration).
pub const SliceBuf = struct {
    bytes: []u8,
    len: usize = 0,
    truncated: bool = false,

    pub fn init(bytes: []u8) SliceBuf {
        return .{ .bytes = bytes };
    }
    pub fn put(self: *SliceBuf, s: []const u8) void {
        _ = self.push(s);
    }
    pub fn push(self: *SliceBuf, s: []const u8) []const u8 {
        const room = self.bytes.len - self.len;
        const n = if (s.len <= room) s.len else unicode.floorScalar(s, room);
        if (n < s.len) self.truncated = true;
        const start = self.len;
        @memcpy(self.bytes[start..][0..n], s[0..n]);
        self.len += n;
        return self.bytes[start..self.len];
    }
    pub fn slice(self: *const SliceBuf) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// Room for any `u64` in decimal (maxInt is 20 digits).
pub const DEC_MAX = 20;

/// `v` in decimal, left-padded with '0' to at least `min_width` digits (a width past `DEC_MAX` is
/// clamped to it). Infallible by construction — the buffer holds every `u64` — so a diagnostic path
/// formatting a number through it has no format error to swallow (Enix's debugging.md §Diagnostic
/// integrity: no fixed buffer + swallowed error on a diagnostic path).
pub fn decimalPadded(out: *[DEC_MAX]u8, v: u64, min_width: usize) []const u8 {
    var i: usize = DEC_MAX;
    var x = v;
    while (true) {
        i -= 1;
        out[i] = '0' + @as(u8, @intCast(x % 10));
        x /= 10;
        if (x == 0) break;
    }
    const want = @min(min_width, DEC_MAX);
    while (DEC_MAX - i < want) {
        i -= 1;
        out[i] = '0';
    }
    return out[i..];
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
test "decimalPadded: pads, never truncates, and holds maxInt(u64)" {
    const testing = std.testing;
    var b: [DEC_MAX]u8 = undefined;
    try testing.expectEqualStrings("0007", decimalPadded(&b, 7, 4));
    try testing.expectEqualStrings("2026", decimalPadded(&b, 2026, 4));
    try testing.expectEqualStrings("12345", decimalPadded(&b, 12345, 2)); // wider than the pad: whole
    try testing.expectEqualStrings("0", decimalPadded(&b, 0, 0));
    try testing.expectEqualStrings("18446744073709551615", decimalPadded(&b, std.math.maxInt(u64), 0));
}

test "FixedBuf: appends bytes + numbers, then clamps at capacity" {
    const testing = std.testing;
    var b = FixedBuf(8){};
    b.put("ab");
    b.putNum(34);
    try testing.expect(std.mem.eql(u8, b.slice(), "ab34"));
    b.put("XXXXXXXX"); // only 4 bytes of room left ⇒ clamps, no overflow
    try testing.expectEqual(@as(usize, 8), b.slice().len);
}

test "FixedBuf: a clamp lands on a scalar boundary, sets truncated, and push returns the stored slice" {
    const testing = std.testing;
    var b = FixedBuf(5){};
    try testing.expectEqualStrings("ab", b.push("ab"));
    try testing.expect(!b.truncated);
    // U+20AC is 3 bytes; 3 bytes of room remain after "ab" but only 3 - so it fits whole.
    try testing.expectEqualStrings("\u{20AC}", b.push("\u{20AC}x"));
    try testing.expect(b.truncated); // the "x" did not fit
    try testing.expectEqualStrings("ab\u{20AC}", b.slice());

    var c = FixedBuf(4){};
    c.put("ab");
    try testing.expectEqualStrings("", c.push("\u{20AC}")); // 2 bytes of room, 3-byte scalar: nothing stored
    try testing.expect(c.truncated);
    try testing.expectEqualStrings("ab", c.slice()); // no stray lead byte
}
