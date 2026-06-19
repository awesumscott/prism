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

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
test "FixedBuf: appends bytes + numbers, then clamps at capacity" {
    const testing = std.testing;
    var b = FixedBuf(8){};
    b.put("ab");
    b.putNum(34);
    try testing.expect(std.mem.eql(u8, b.slice(), "ab34"));
    b.put("XXXXXXXX"); // only 4 bytes of room left ⇒ clamps, no overflow
    try testing.expectEqual(@as(usize, 8), b.slice().len);
}
