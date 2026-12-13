//! The win32 clipboard write (`prism.clipboard.setText`), the platform-free half (01M8X8EN5).
//!
//! `CF_UNICODETEXT` is a NUL-terminated UTF-16 buffer in a movable global block (`GlobalAlloc(GMEM_MOVEABLE)`)
//! that the clipboard OWNS once `SetClipboardData` succeeds and that we must free ourselves when it does not.
//! The sequence and its failure paths are decided here against an `Api` the real USER32/KERNEL32 calls (in
//! `win32.zig`) and a recording fake both implement, so what is host-tested is the order, the sizing, the
//! line-ending rule and who frees the block. Not exercised here: that the OS accepts the block, or that
//! another program can paste it.
//!
//! Line endings: a bare LF becomes CRLF, the convention a `CF_UNICODETEXT` consumer expects (Notepad before
//! Windows 10 1809, most Win32 edit controls). An LF already after a CR is kept as is.
//!
//! Pure (no externs): `zig build test` runs it on any host, like `win32_wide.zig`.

const std = @import("std");
const prism = @import("prism");
const wide = @import("win32_wide.zig");

pub const Result = prism.clipboard.Result;

/// UTF-16 units `text` becomes (LF -> CRLF), without the NUL. Invalid UTF-8 is an error.
pub fn clipboardUnits(text: []const u8) wide.Error!usize {
    const base = try wide.utf16Len(text);
    return base + bareLfCount(text);
}

fn bareLfCount(text: []const u8) usize {
    var n: usize = 0;
    for (text, 0..) |c, i| {
        if (c == '\n' and (i == 0 or text[i - 1] != '\r')) n += 1;
    }
    return n;
}

/// Bytes of the global block `text` needs: its units and the NUL, two bytes each.
pub fn blockBytes(text: []const u8) wide.Error!usize {
    return (try clipboardUnits(text) + 1) * @sizeOf(u16);
}

/// Convert `text` into `dst` (at least `clipboardUnits + 1` long) as NUL-terminated UTF-16 with CRLF line
/// endings. Returns the units written, not counting the NUL.
pub fn fillWide(dst: []u16, text: []const u8) wide.Error!usize {
    const need = try clipboardUnits(text);
    std.debug.assert(dst.len > need);
    var out: usize = 0;
    var start: usize = 0;
    for (text, 0..) |c, i| {
        if (c != '\n' or (i > 0 and text[i - 1] == '\r')) continue;
        out += std.unicode.utf8ToUtf16Le(dst[out..], text[start..i]) catch return error.InvalidUtf8;
        dst[out] = '\r';
        dst[out + 1] = '\n';
        out += 2;
        start = i + 1;
    }
    out += std.unicode.utf8ToUtf16Le(dst[out..], text[start..]) catch return error.InvalidUtf8;
    std.debug.assert(out == need);
    dst[out] = 0;
    return out;
}

/// What `setText` needs of its `api` (a pointer to one): each name is a declaration, and its type is exactly the one `apiSpec` gives
/// for `Api` (`H` is the api's own `Handle`). A fake or the real one that drifts is a compile error naming the member, not a runtime surprise.
fn apiSpec(comptime Api: type) struct { open: type, close: type, alloc: type, free: type, lock: type, unlock: type, empty: type, setData: type } {
    const H = Api.Handle;
    return .{
        .open = fn (*Api) bool,
        .close = fn (*Api) void,
        .alloc = fn (*Api, usize) ?H,
        .free = fn (*Api, H) void,
        .lock = fn (*Api, H) ?*anyopaque,
        .unlock = fn (*Api, H) void,
        .empty = fn (*Api) bool,
        .setData = fn (*Api, H) bool,
    };
}

fn checkApi(comptime Api: type) void {
    if (!@hasDecl(Api, "Handle")) @compileError("clipboard api " ++ @typeName(Api) ++ " has no `Handle`");
    const spec = apiSpec(Api);
    inline for (comptime std.meta.fieldNames(@TypeOf(spec))) |name| {
        if (!@hasDecl(Api, name)) @compileError("clipboard api " ++ @typeName(Api) ++ " has no `" ++ name ++ "`");
        const want = @field(spec, name);
        if (@TypeOf(@field(Api, name)) != want)
            @compileError("clipboard api " ++ @typeName(Api) ++ "." ++ name ++ " is `" ++ @typeName(@TypeOf(@field(Api, name))) ++ "`, wants `" ++ @typeName(want) ++ "`");
    }
}

/// Write `text` through `api` (a pointer to a value with `open`, `close`, `alloc`, `free`, `lock`, `unlock`,
/// `empty`, `setData` and a `Handle` type; `apiSpec` has the exact signatures). The block is built BEFORE the clipboard
/// is emptied, so a failed allocation leaves the user's clipboard as it was. The clipboard is closed on every
/// path past a successful open, and the block is freed on every path where the clipboard did not take it.
pub fn setText(api: anytype, text: []const u8) Result {
    comptime checkApi(@typeInfo(@TypeOf(api)).pointer.child);
    const bytes = blockBytes(text) catch return .failed;
    if (!api.open()) return .failed;
    defer api.close();
    const h = api.alloc(bytes) orelse return .failed;
    const mem = api.lock(h) orelse {
        api.free(h);
        return .failed;
    };
    const units: []u16 = @as([*]u16, @ptrCast(@alignCast(mem)))[0 .. bytes / @sizeOf(u16)];
    _ = fillWide(units, text) catch {
        api.unlock(h);
        api.free(h);
        return .failed;
    };
    api.unlock(h);
    if (!api.empty()) {
        api.free(h);
        return .failed;
    }
    if (!api.setData(h)) {
        api.free(h);
        return .failed;
    }
    return .ok; // the clipboard owns `h` now
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

const Fake = struct {
    pub const Handle = usize;
    open_ok: bool = true,
    alloc_ok: bool = true,
    lock_ok: bool = true,
    empty_ok: bool = true,
    set_ok: bool = true,
    closed: u32 = 0,
    emptied: u32 = 0,
    freed: u32 = 0,
    set_calls: u32 = 0,
    asked_bytes: usize = 0,
    block: [128]u16 align(8) = @splat(0xAAAA),
    /// The calls in order, one letter each: o open, a alloc, l lock, u unlock, e empty, s setData, c close, f free.
    order: [16]u8 = undefined,
    n: usize = 0,

    fn log(self: *Fake, c: u8) void {
        self.order[self.n] = c;
        self.n += 1;
    }
    pub fn open(self: *Fake) bool {
        self.log('o');
        return self.open_ok;
    }
    pub fn close(self: *Fake) void {
        self.log('c');
        self.closed += 1;
    }
    pub fn alloc(self: *Fake, bytes: usize) ?Handle {
        self.log('a');
        self.asked_bytes = bytes;
        return if (self.alloc_ok) 1 else null;
    }
    pub fn free(self: *Fake, _: Handle) void {
        self.log('f');
        self.freed += 1;
    }
    pub fn lock(self: *Fake, _: Handle) ?*anyopaque {
        self.log('l');
        return if (self.lock_ok) @ptrCast(&self.block) else null;
    }
    pub fn unlock(self: *Fake, _: Handle) void {
        self.log('u');
    }
    pub fn empty(self: *Fake) bool {
        self.log('e');
        self.emptied += 1;
        return self.empty_ok;
    }
    pub fn setData(self: *Fake, _: Handle) bool {
        self.log('s');
        self.set_calls += 1;
        return self.set_ok;
    }
    fn seq(self: *const Fake) []const u8 {
        return self.order[0..self.n];
    }
};

test "units and block size: ASCII, a BMP scalar, a surrogate pair, and LF -> CRLF" {
    try testing.expectEqual(@as(usize, 3), try clipboardUnits("abc"));
    try testing.expectEqual(@as(usize, 1), try clipboardUnits("\u{2713}"));
    try testing.expectEqual(@as(usize, 2), try clipboardUnits("\u{1F600}"));
    try testing.expectEqual(@as(usize, 6), try clipboardUnits("a\nb\n")); // 4 + one CR per bare LF
    try testing.expectEqual(@as(usize, 4), try clipboardUnits("a\r\nb")); // already CRLF: not doubled
    try testing.expectEqual(@as(usize, 2), try clipboardUnits("\n")); // LF at index 0
    try testing.expectEqual(@as(usize, 8), try blockBytes("abc")); // (3 + NUL) * 2
    try testing.expectError(error.InvalidUtf8, clipboardUnits("a\xff"));
}

test "fillWide: UTF-16 with CRLF and a NUL terminator, exactly as sized" {
    var buf: [16]u16 = @splat(0xAAAA);
    const n = try fillWide(&buf, "a\nb\r\nc\u{1F600}");
    try testing.expectEqualSlices(u16, &.{ 'a', '\r', '\n', 'b', '\r', '\n', 'c', 0xD83D, 0xDE00 }, buf[0..n]);
    try testing.expectEqual(@as(u16, 0), buf[n]);
    try testing.expectEqual(@as(u16, 0xAAAA), buf[n + 1]); // nothing past the NUL
    const m = try fillWide(&buf, "");
    try testing.expectEqual(@as(usize, 0), m);
    try testing.expectEqual(@as(u16, 0), buf[0]);
}

test "setText: the whole sequence in order; the clipboard owns the block (no free)" {
    var f = Fake{};
    try testing.expectEqual(Result.ok, setText(&f, "ID-1"));
    try testing.expectEqualStrings("oaluesc", f.seq());
    try testing.expectEqual(@as(usize, 10), f.asked_bytes); // (4 + NUL) * 2
    try testing.expectEqualSlices(u16, &.{ 'I', 'D', '-', '1', 0 }, f.block[0..5]);
    try testing.expectEqual(@as(u32, 0), f.freed);
}

test "setText: the block is built before the clipboard is emptied, so a failed allocation keeps the user's clipboard" {
    var f = Fake{ .alloc_ok = false };
    try testing.expectEqual(Result.failed, setText(&f, "x"));
    try testing.expectEqual(@as(u32, 0), f.emptied);
    try testing.expectEqual(@as(u32, 1), f.closed);
    try testing.expectEqual(@as(u32, 0), f.freed); // nothing was allocated
}

test "setText: a clipboard another program holds open is .failed and is not closed" {
    var f = Fake{ .open_ok = false };
    try testing.expectEqual(Result.failed, setText(&f, "x"));
    try testing.expectEqual(@as(u32, 0), f.closed);
    try testing.expectEqual(@as(u32, 0), f.emptied);
}

test "setText: every failure after the allocation frees the block exactly once and still closes" {
    var lock = Fake{ .lock_ok = false };
    try testing.expectEqual(Result.failed, setText(&lock, "x"));
    try testing.expectEqual(@as(u32, 1), lock.freed);
    try testing.expectEqual(@as(u32, 1), lock.closed);
    var emp = Fake{ .empty_ok = false };
    try testing.expectEqual(Result.failed, setText(&emp, "x"));
    try testing.expectEqual(@as(u32, 1), emp.freed);
    try testing.expectEqual(@as(u32, 1), emp.closed);
    try testing.expectEqual(@as(u32, 0), emp.set_calls);
    var set = Fake{ .set_ok = false };
    try testing.expectEqual(Result.failed, setText(&set, "x"));
    try testing.expectEqual(@as(u32, 1), set.freed); // SetClipboardData failed: the block is still ours
    try testing.expectEqual(@as(u32, 1), set.closed);
}

test "setText: invalid UTF-8 never opens the clipboard" {
    var f = Fake{};
    try testing.expectEqual(Result.failed, setText(&f, "a\xffb"));
    try testing.expectEqual(@as(usize, 0), f.n);
}
