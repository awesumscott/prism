//! `FixedBuf(cap)` — a fixed-capacity byte appender (no allocation). The shared substrate for the
//! library's byte emitters: the ANSI delta buffer and the semantic-tree text sink both build on it.

const std = @import("std");

pub fn FixedBuf(comptime cap: usize) type {
    return struct {
        const Self = @This();
        bytes: [cap]u8 = undefined,
        len: usize = 0,

        pub fn put(self: *Self, s: []const u8) void {
            const n = @min(s.len, cap - self.len);
            @memcpy(self.bytes[self.len..][0..n], s[0..n]);
            self.len += n;
        }
        /// Append the decimal form of `v` (best-effort; a formatting failure appends nothing).
        pub fn putNum(self: *Self, v: u16) void {
            var t: [6]u8 = undefined;
            self.put(std.fmt.bufPrint(&t, "{d}", .{v}) catch return);
        }
        pub fn slice(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }
    };
}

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
