//! Native EDIT typing readback (01M8SF096) — the platform-free half. A TextInput / TextArea EDIT owns its live
//! text once realized; the user's typing reaches the model on EN_CHANGE. Two decisions live here, host-tested:
//!   - `applyEnChange`: is this EN_CHANGE the user's edit (load it through `Control.native_edit`, so `on_change`
//!     fires) or an echo (our own `SetWindowTextW`, which sends EN_CHANGE synchronously, or text the EDIT already
//!     shows as the model's own)?
//!   - `needsPush`: does the sync push of the model's text have anything to do, or does the EDIT already hold it?
//!     Pushing text the user just typed would reset the native caret and selection.
//! `Narrow` is the UTF-16 → UTF-8 readback, sized from the EDIT's own length (no fixed buffer that truncates).
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_tree.zig.

const std = @import("std");
const prism = @import("prism");

/// True when the EDIT's text differs from `shown`, the text the model would push: only then does a push
/// change anything.
pub fn needsPush(native: []const u8, shown: []const u8) bool {
    return !std.mem.eql(u8, native, shown);
}

/// An EN_CHANGE arrived for `ctl`'s EDIT, now holding `native` (UTF-8). Returns true when it was the user's
/// edit and the control took it (`on_change` fired), the one case the caller syncs. False when it is an echo
/// (`echo_active`: a push of ours is on the stack), the EDIT already shows what the model would push, the
/// control has no typed-edit hook, or the hook declined it (a masked field: syncing then would push the stars
/// back over the user's keystroke and reset the caret, so the field could never be typed into).
pub fn applyEnChange(echo_active: bool, ctl: *prism.Control, native: []const u8) bool {
    if (echo_active) return false;
    const hook = ctl.native_edit orelse return false;
    const w = ctl.vtable.widget orelse return false;
    if (!needsPush(native, w(ctl).text)) return false;
    return hook(ctl, native);
}

/// The EDIT's UTF-16 text as UTF-8, in `stack` when it fits and in an allocation otherwise.
pub const Narrow = struct {
    s: []const u8,
    heap: ?[]u8 = null,

    pub const Error = error{ InvalidUtf16, OutOfMemory };

    pub fn init(stack: []u8, wide: []const u16, gpa: std.mem.Allocator) Error!Narrow {
        // 3 UTF-8 bytes bound each UTF-16 unit (a surrogate pair is 4 bytes for 2 units).
        const need = wide.len * 3;
        const dst: []u8, const heap: ?[]u8 = if (need <= stack.len) .{ stack, null } else blk: {
            const h = try gpa.alloc(u8, need);
            break :blk .{ h, h };
        };
        errdefer if (heap) |h| gpa.free(h);
        const n = std.unicode.utf16LeToUtf8(dst, wide) catch return error.InvalidUtf16;
        return .{ .s = dst[0..n], .heap = heap };
    }

    pub fn deinit(self: Narrow, gpa: std.mem.Allocator) void {
        if (self.heap) |h| gpa.free(h);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

const Counter = struct {
    calls: usize = 0,
    last: [64]u8 = undefined,
    last_len: usize = 0,

    fn onChange(c: *prism.Control, txt: []const u8, ctx: ?*anyopaque) void {
        _ = c;
        const self: *Counter = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        @memcpy(self.last[0..txt.len], txt);
        self.last_len = txt.len;
    }
    fn onAreaChange(c: *prism.Control, ctx: ?*anyopaque) void {
        _ = c;
        const self: *Counter = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
    }
};

test "EN_CHANGE with new text loads the control and fires on_change once" {
    var n = Counter{};
    var ti = prism.TextInput.init();
    ti.on_change = Counter.onChange;
    ti.control.ctx = &n;
    ti.setText("old");
    try testing.expect(applyEnChange(false, &ti.control, "olde"));
    try testing.expectEqualStrings("olde", ti.slice());
    try testing.expectEqual(@as(usize, 1), n.calls);
    try testing.expectEqualStrings("olde", n.last[0..n.last_len]);
    try testing.expectEqual(@as(usize, 4), ti.caret); // caret and selection stay valid for the new text
    try testing.expect(ti.sel_anchor == null);
}

test "an EN_CHANGE raised by our own push (echo guard up) never reaches the model" {
    var n = Counter{};
    var ti = prism.TextInput.init();
    ti.on_change = Counter.onChange;
    ti.control.ctx = &n;
    ti.setText("old");
    try testing.expect(!applyEnChange(true, &ti.control, "new"));
    try testing.expectEqualStrings("old", ti.slice());
    try testing.expectEqual(@as(usize, 0), n.calls);
}

test "an EN_CHANGE for text the model already shows is not an edit" {
    var n = Counter{};
    var ti = prism.TextInput.init();
    ti.on_change = Counter.onChange;
    ti.control.ctx = &n;
    ti.setText("same");
    try testing.expect(!applyEnChange(false, &ti.control, "same"));
    try testing.expectEqual(@as(usize, 0), n.calls);
}

test "after a readback the sync push has nothing to do, so the caret is not reset" {
    var ti = prism.TextInput.init();
    try testing.expect(applyEnChange(false, &ti.control, "abc"));
    const shown = ti.control.vtable.widget.?(&ti.control).text;
    try testing.expect(!needsPush("abc", shown));
    try testing.expect(needsPush("abx", shown)); // a model-side change still pushes
}

test "a masked TextInput never takes its star display text back as the secret" {
    var ti = prism.TextInput.init();
    ti.mask = true;
    ti.setText("hunter2");
    // the EDIT shows stars; an EN_CHANGE whose text differs from them must not overwrite the secret, and is
    // not reported as taken: a sync after it would push the stars back and erase the keystroke
    try testing.expect(!applyEnChange(false, &ti.control, "*******x"));
    try testing.expectEqualStrings("hunter2", ti.slice());
}

test "TextArea: CRLF text splits into lines and fires on_change once" {
    var n = Counter{};
    var ta = prism.TextArea.init();
    ta.on_change = Counter.onAreaChange;
    ta.control.ctx = &n;
    try testing.expect(applyEnChange(false, &ta.control, "one\r\ntwo\r\nthree"));
    try testing.expectEqual(@as(usize, 3), ta.num_lines);
    try testing.expectEqualStrings("two", ta.lineSlice(1));
    try testing.expectEqual(@as(usize, 1), n.calls);
    try testing.expectEqual(@as(usize, 2), ta.caret_row);
    try testing.expectEqual(@as(usize, 5), ta.caret_col);
    // the model's own push now equals the EDIT's text
    try testing.expect(!needsPush("one\r\ntwo\r\nthree", ta.control.vtable.widget.?(&ta.control).text));
    try testing.expect(!applyEnChange(false, &ta.control, "one\r\ntwo\r\nthree"));
}

test "Narrow: text longer than any fixed buffer is read whole" {
    var stack: [8]u8 = undefined;
    var wide: [300]u16 = undefined;
    for (&wide) |*u| u.* = 0x00E9; // 2 UTF-8 bytes each
    const n = try Narrow.init(&stack, &wide, testing.allocator);
    defer n.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 600), n.s.len);
    var small: [64]u8 = undefined;
    const m = try Narrow.init(&small, wide[0..4], testing.allocator);
    defer m.deinit(testing.allocator);
    try testing.expect(m.heap == null);
    try testing.expectEqual(@as(usize, 8), m.s.len);
}

test "Narrow: a lone surrogate is an error, not a crash" {
    var stack: [16]u8 = undefined;
    try testing.expectError(error.InvalidUtf16, Narrow.init(&stack, &.{0xD800}, testing.allocator));
}
