//! UTF-8 → NUL-terminated UTF-16 for the Win32 `W` APIs, sized before any write.
//!
//! `std.unicode.utf8ToUtf16Le` never checks the destination length (a safety panic in Debug and
//! ReleaseSafe, a memory overwrite in ReleaseFast), and `calcUtf16LeLen` slices past the end of a
//! truncated final sequence. So every conversion here counts first with `utf16Len`, which checks
//! bounds and validity, and never converts into a buffer that might be short:
//!   - `toWide` truncates at a code-point boundary to fit its buffer: for bounded strings (menu,
//!     tab, tree, list-cell and status text) where a cut-off label is acceptable.
//!   - `Wide.init` uses the caller's stack buffer when the text fits and allocates when it does not:
//!     for unbounded text (control window text, message boxes, GDI measurement).
//!
//! Pure (no externs), so `build.zig` runs these tests on any host, like `win32_coords.zig`.

const std = @import("std");

pub const Error = error{InvalidUtf8};

/// The UTF-16 length of `s`, and the byte length of its longest prefix (ending on a code-point
/// boundary) that fits `cap` units.
pub const Fit = struct { units: usize, bytes: usize };

pub fn fit(s: []const u8, cap: usize) Error!Fit {
    var i: usize = 0;
    var units: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return error.InvalidUtf8;
        if (i + n > s.len) return error.InvalidUtf8; // a sequence cut off by the end of the string
        var it = (std.unicode.Utf8View.init(s[i .. i + n]) catch return error.InvalidUtf8).iterator();
        const cp = it.nextCodepoint() orelse return error.InvalidUtf8;
        const u: usize = if (cp < 0x10000) 1 else 2;
        if (units + u > cap) break;
        units += u;
        i += n;
    }
    return .{ .units = units, .bytes = i };
}

/// UTF-16 length of the whole of `s`.
pub fn utf16Len(s: []const u8) Error!usize {
    return (try fit(s, std.math.maxInt(usize))).units;
}

/// Convert `s` into `buf`, truncated at a code-point boundary to fit (one unit is kept for the NUL).
pub fn toWide(buf: []u16, s: []const u8) Error![:0]u16 {
    std.debug.assert(buf.len > 0);
    const f = try fit(s, buf.len - 1);
    const n = std.unicode.utf8ToUtf16Le(buf[0..f.units], s[0..f.bytes]) catch return error.InvalidUtf8;
    buf[n] = 0;
    return buf[0..n :0];
}

/// `toWide`, but invalid UTF-8 yields the empty caption instead of an error. For row-indexed sites (list rows, tabs,
/// tree items, toolbar buttons): skipping a bad label would shift every later native item off its model index.
pub fn toWideOrEmpty(buf: []u16, s: []const u8) [:0]u16 {
    return toWide(buf, s) catch {
        buf[0] = 0;
        return buf[0..0 :0];
    };
}

/// The whole of `s` as UTF-16: in `stack` when it fits, else in an allocation `deinit` frees.
pub const Wide = struct {
    z: [:0]u16,
    heap: ?[]u16 = null,

    pub fn init(stack: []u16, s: []const u8, gpa: std.mem.Allocator) (Error || error{OutOfMemory})!Wide {
        const need = try utf16Len(s);
        const dst: []u16, const heap: ?[]u16 = if (need < stack.len) .{ stack, null } else blk: {
            const h = try gpa.alloc(u16, need + 1);
            break :blk .{ h, h };
        };
        const n = std.unicode.utf8ToUtf16Le(dst[0..need], s) catch unreachable; // validated by utf16Len
        dst[n] = 0;
        return .{ .z = dst[0..n :0], .heap = heap };
    }

    /// `init`, but invalid UTF-8 is the empty caption (as `toWideOrEmpty`), so only an allocation failure is an error. For a window's
    /// own text: a label the model got wrong is not a reason to abandon the whole realize.
    pub fn initOrEmpty(stack: []u16, s: []const u8, gpa: std.mem.Allocator) error{OutOfMemory}!Wide {
        return init(stack, s, gpa) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidUtf8 => {
                stack[0] = 0;
                return .{ .z = stack[0..0 :0] };
            },
        };
    }

    pub fn deinit(self: Wide, gpa: std.mem.Allocator) void {
        if (self.heap) |h| gpa.free(h);
    }
};

/// UTF-16 → UTF-8, the readback direction (an EDIT's text): the bytes live inside the value when they fit `stack_len` and in an
/// allocation `deinit` frees otherwise, so a caller declares no buffer. `text()` reads the inline bytes where the value lives, so call
/// it on the value you keep, not on a temporary or a copy that goes out of scope.
pub const Narrow = struct {
    /// Inline capacity: the 3-bytes-per-unit bound of 512 UTF-16 units.
    pub const stack_len = 1536;

    stack: [stack_len]u8 = undefined,
    len: usize = 0,
    heap: ?[]u8 = null,

    pub const NarrowError = error{ InvalidUtf16, OutOfMemory };

    pub fn init(wide: []const u16, gpa: std.mem.Allocator) NarrowError!Narrow {
        var self = Narrow{};
        // 3 UTF-8 bytes bound each UTF-16 unit (a surrogate pair is 4 bytes for 2 units).
        const need = wide.len * 3;
        const dst: []u8 = if (need <= stack_len) &self.stack else blk: {
            const h = try gpa.alloc(u8, need);
            self.heap = h;
            break :blk h;
        };
        errdefer if (self.heap) |h| gpa.free(h);
        self.len = std.unicode.utf16LeToUtf8(dst, wide) catch return error.InvalidUtf16;
        return self;
    }

    pub fn text(self: *const Narrow) []const u8 {
        return if (self.heap) |h| h[0..self.len] else self.stack[0..self.len];
    }

    pub fn deinit(self: Narrow, gpa: std.mem.Allocator) void {
        if (self.heap) |h| gpa.free(h);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "toWide: text longer than the buffer truncates at a code-point boundary, never overruns" {
    var buf: [4]u16 = undefined; // room for 3 units + NUL
    try testing.expectEqualSlices(u16, &.{ 'a', 'b', 'c' }, try toWide(&buf, "abcdef"));
    // a surrogate pair (2 units) that would straddle the end is dropped whole
    const z = try toWide(&buf, "ab\u{1F600}");
    try testing.expectEqualSlices(u16, &.{ 'a', 'b' }, z);
    try testing.expectEqual(@as(u16, 0), buf[2]);
    try testing.expectEqualSlices(u16, &.{ 'x', 0xD83D, 0xDE00 }, try toWide(&buf, "x\u{1F600}"));
    var one: [1]u16 = undefined;
    try testing.expectEqual(@as(usize, 0), (try toWide(&one, "abc")).len); // only the NUL fits
}

test "toWide: a 600-unit string into a 512 buffer keeps 511 units" {
    var buf: [512]u16 = undefined;
    const long: [600]u8 = @splat('x');
    try testing.expectEqual(@as(usize, 511), (try toWide(&buf, &long)).len);
}

test "invalid UTF-8 is an error, including a sequence cut off at the end" {
    var buf: [16]u16 = undefined;
    try testing.expectError(error.InvalidUtf8, toWide(&buf, "a\xff"));
    try testing.expectError(error.InvalidUtf8, toWide(&buf, "a\xe6\x97")); // 3-byte lead, 2 bytes left
    try testing.expectError(error.InvalidUtf8, utf16Len("\xe6"));
    try testing.expectError(error.InvalidUtf8, utf16Len("\xc1\x81")); // overlong 'A'
    try testing.expectError(error.InvalidUtf8, utf16Len("\xc3\x28")); // bad continuation
    try testing.expectError(error.InvalidUtf8, utf16Len("\xed\xa0\x80")); // surrogate half
    try testing.expectError(error.InvalidUtf8, utf16Len("\xf4\x90\x80\x80")); // above U+10FFFF
}

test "toWideOrEmpty: invalid UTF-8 is an empty caption, valid text round-trips" {
    var buf: [8]u16 = undefined;
    try testing.expectEqual(@as(usize, 0), toWideOrEmpty(&buf, "\xff").len);
    try testing.expectEqual(@as(u16, 0), buf[0]);
    try testing.expectEqualSlices(u16, &.{ 'o', 'k' }, toWideOrEmpty(&buf, "ok"));
}

test "Wide: fits on the stack, else allocates the whole text (no truncation)" {
    var stack: [8]u16 = undefined;
    const short = try Wide.init(&stack, "hi", testing.allocator);
    defer short.deinit(testing.allocator);
    try testing.expect(short.heap == null);
    try testing.expectEqualSlices(u16, &.{ 'h', 'i' }, short.z);

    // "日本" x 300: 600 units, past any stack buffer here
    const long = comptime blk: {
        const unit = "日本";
        var s: [300 * unit.len]u8 = undefined;
        for (0..300) |i| s[i * unit.len ..][0..unit.len].* = unit.*;
        break :blk s;
    };
    const w = try Wide.init(&stack, &long, testing.allocator);
    defer w.deinit(testing.allocator);
    try testing.expect(w.heap != null);
    try testing.expectEqual(@as(usize, 600), w.z.len);
    try testing.expectEqual(@as(u16, 0), w.z.ptr[600]);

    var exact: [3]u16 = undefined; // 3 units need 4 with the NUL: heap
    const e = try Wide.init(&exact, "abc", testing.allocator);
    defer e.deinit(testing.allocator);
    try testing.expect(e.heap != null);
}

test "Wide.initOrEmpty: invalid UTF-8 is an empty caption, valid text and a long text round-trip" {
    var stack: [8]u16 = undefined;
    const bad = try Wide.initOrEmpty(&stack, "a\xff", testing.allocator);
    defer bad.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), bad.z.len);
    try testing.expectEqual(@as(u16, 0), bad.z[0]);
    const ok = try Wide.initOrEmpty(&stack, "ok", testing.allocator);
    defer ok.deinit(testing.allocator);
    try testing.expectEqualSlices(u16, &.{ 'o', 'k' }, ok.z);
    const long = try Wide.initOrEmpty(&stack, "0123456789", testing.allocator); // does not fit the stack buffer
    defer long.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 10), long.z.len);
}

test "Narrow: text longer than the inline bytes is read whole, shorter stays inline" {
    var wide: [800]u16 = undefined;
    for (&wide) |*u| u.* = 0x00E9; // 2 UTF-8 bytes each
    const n = try Narrow.init(&wide, testing.allocator);
    defer n.deinit(testing.allocator);
    try testing.expect(n.heap != null);
    try testing.expectEqual(@as(usize, 1600), n.text().len);
    const m = try Narrow.init(wide[0..4], testing.allocator);
    defer m.deinit(testing.allocator);
    try testing.expect(m.heap == null);
    try testing.expectEqualStrings("\u{e9}\u{e9}\u{e9}\u{e9}", m.text());
}

test "Narrow: a lone surrogate is an error, not a crash, and a too-long invalid text frees its allocation" {
    try testing.expectError(error.InvalidUtf16, Narrow.init(&.{0xD800}, testing.allocator));
    var wide: [600]u16 = @splat('x');
    wide[599] = 0xD800;
    try testing.expectError(error.InvalidUtf16, Narrow.init(&wide, testing.allocator)); // the testing allocator reports a leak if errdefer is missing
}

test "Narrow and Wide: an allocation failure is OutOfMemory, and text that fits never allocates" {
    const wide: [600]u16 = @splat('x');
    var fa = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    try testing.expectError(error.OutOfMemory, Narrow.init(&wide, fa.allocator()));
    var stack: [4]u16 = undefined;
    const long: [64]u8 = @splat('y');
    try testing.expectError(error.OutOfMemory, Wide.init(&stack, &long, fa.allocator()));
    try testing.expectError(error.OutOfMemory, Wide.initOrEmpty(&stack, &long, fa.allocator()));
    const w = try Wide.init(&stack, "ab", fa.allocator());
    try testing.expectEqual(@as(usize, 2), w.z.len);
    const n = try Narrow.init(wide[0..4], fa.allocator());
    try testing.expectEqualStrings("xxxx", n.text());
}
