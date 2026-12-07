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
/// control has no typed-edit hook, or the hook declined it. A masked field compares against its real text (its
/// EDIT is ES_PASSWORD and holds the secret), never the star display string.
pub fn applyEnChange(echo_active: bool, ctl: *prism.Control, native: []const u8) bool {
    if (echo_active) return false;
    const hook = ctl.native_edit orelse return false;
    const w = ctl.vtable.widget orelse return false;
    const wgt = w(ctl);
    if (wgt.kind == .textarea) {
        // until 08d: TextArea still sends CRLF; `native` is LF, so compare through an LF view of the model's text
        var stack: [4096]u8 = undefined;
        const mt = wgt.editText();
        const differs = if (mt.len > stack.len) true else blk: {
            @memcpy(stack[0..mt.len], mt);
            break :blk needsPush(native, crlfToLf(stack[0..mt.len]));
        };
        if (!differs) return false;
        return hook(ctl, native);
    }
    if (!needsPush(native, wgt.editText())) return false;
    return hook(ctl, native);
}

/// A NumericUpDown's buddy EDIT text (what the user typed) as a value, or null when it is not one to take: not a number, not
/// finite, or outside `[min, max]`. Null means "ignore, the user is mid-typing" (a "4" under a minimum of 10 is the first key of
/// "42"): taking it clamped would push "10" back into the field and fight the next keystroke.
pub fn nudValueFromText(text: []const u8, min: f32, max: f32) ?f32 {
    const v = parseNumber(text) orelse return null;
    if (v < min or v > max) return null;
    return v;
}

/// Does the sync push of the model's `value` into the buddy EDIT have anything to do? Not when the EDIT already shows that very
/// number: re-setting its text would move the caret in the middle of typing.
pub fn nudNeedsPush(native: []const u8, value: f32) bool {
    const shown = parseNumber(native) orelse return true;
    return shown != value;
}

fn parseNumber(text: []const u8) ?f32 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (t.len == 0) return null;
    const v = std.fmt.parseFloat(f32, t) catch return null;
    if (!std.math.isFinite(v)) return null;
    return v;
}

/// The mask glyph the OS draws for a created-ES_PASSWORD EDIT in this process, from the `EM_GETPASSWORDCHAR` reply of a
/// probe EDIT (0 if the probe could not be made): v6 comctl32 (manifest) draws U+25CF, v5 draws '*', so it is read, not
/// assumed. '*' is only the last-resort fallback for a failed probe.
pub fn defaultMaskChar(probe_reply: usize) u16 {
    const c: u16 = @truncate(probe_reply);
    return if (c == 0) '*' else c;
}

/// EM_SETPASSWORDCHAR wParam to send so an EDIT whose ES_PASSWORD state is `has` matches the descriptor's `want`
/// (`password`), or null when it already does. `mask_char` (the process's `defaultMaskChar`) turns the mask on, 0 clears it,
/// so a toggled field draws the same glyph as one created masked; the caller follows a change with InvalidateRect.
pub fn passwordCharChange(has: bool, want: bool, mask_char: u16) ?u16 {
    if (has == want) return null;
    return if (want) mask_char else 0;
}

/// `buf` with every `\r` that is directly followed by `\n` dropped, in place; returns the shortened prefix. A lone `\r` stays.
pub fn crlfToLf(buf: []u8) []u8 {
    var w: usize = 0;
    for (buf, 0..) |ch, i| {
        if (ch == '\r' and i + 1 < buf.len and buf[i + 1] == '\n') continue;
        buf[w] = ch;
        w += 1;
    }
    return buf[0..w];
}

/// The LF text `lf` as CRLF (a `\n` whose previous byte is not `\r` gets one), in `stack` when it fits and in an allocation
/// otherwise. Text with no bare `\n` is returned as itself, uncopied.
pub const Crlf = struct {
    s: []const u8,
    heap: ?[]u8 = null,

    pub fn init(stack: []u8, lf: []const u8, gpa: std.mem.Allocator) error{OutOfMemory}!Crlf {
        var extra: usize = 0;
        for (lf, 0..) |ch, i| {
            if (ch == '\n' and (i == 0 or lf[i - 1] != '\r')) extra += 1;
        }
        if (extra == 0) return .{ .s = lf };
        const need = lf.len + extra;
        const dst: []u8, const heap: ?[]u8 = if (need <= stack.len) .{ stack, null } else blk: {
            const h = try gpa.alloc(u8, need);
            break :blk .{ h, h };
        };
        var w: usize = 0;
        for (lf, 0..) |ch, i| {
            if (ch == '\n' and (i == 0 or lf[i - 1] != '\r')) {
                dst[w] = '\r';
                w += 1;
            }
            dst[w] = ch;
            w += 1;
        }
        return .{ .s = dst[0..w], .heap = heap };
    }

    pub fn deinit(self: Crlf, gpa: std.mem.Allocator) void {
        if (self.heap) |h| gpa.free(h);
    }
};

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
    try testing.expectEqual(@as(usize, 4), ti.ed.caret); // caret and selection stay valid for the new text
    try testing.expect(ti.ed.anchor == null);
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

test "a masked TextInput reads its real typed text back (ES_PASSWORD EDIT holds the secret)" {
    var n = Counter{};
    var ti = prism.TextInput.init();
    ti.mask = true;
    ti.on_change = Counter.onChange;
    ti.control.ctx = &n;
    ti.setText("hunter2");
    const w = ti.control.vtable.widget.?(&ti.control);
    try testing.expect(w.password);
    try testing.expectEqualStrings("hunter2", w.editText());
    try testing.expect(!applyEnChange(false, &ti.control, "hunter2")); // the EDIT already holds the secret
    try testing.expect(applyEnChange(false, &ti.control, "hunter2x"));
    try testing.expectEqualStrings("hunter2x", ti.slice());
    try testing.expectEqual(@as(usize, 1), n.calls);
    // the model's push now equals the EDIT: no caret reset
    try testing.expect(!needsPush("hunter2x", ti.control.vtable.widget.?(&ti.control).editText()));
}

test "a masked widget descriptor carries the secret only in native_text; text stays the stars" {
    var ti = prism.TextInput.init();
    ti.mask = true;
    ti.setText("hunter2");
    const w = ti.control.vtable.widget.?(&ti.control);
    try testing.expectEqualStrings("*******", w.text);
    try testing.expect(std.mem.find(u8, w.text, "hunter2") == null);
    try testing.expectEqualStrings("hunter2", w.native_text);
    ti.mask = false;
    const plain = ti.control.vtable.widget.?(&ti.control);
    try testing.expect(!plain.password);
    try testing.expectEqualStrings("hunter2", plain.editText());
    try testing.expectEqualStrings("", plain.native_text);
}

test "passwordCharChange: a runtime mask toggle sends EM_SETPASSWORDCHAR only on a change, with the control's own glyph" {
    try testing.expectEqual(@as(?u16, 0x25CF), passwordCharChange(false, true, 0x25CF));
    try testing.expectEqual(@as(?u16, '*'), passwordCharChange(false, true, '*'));
    try testing.expectEqual(@as(?u16, 0), passwordCharChange(true, false, 0x25CF));
    try testing.expectEqual(@as(?u16, null), passwordCharChange(true, true, 0x25CF));
    try testing.expectEqual(@as(?u16, null), passwordCharChange(false, false, 0x25CF));
}

test "defaultMaskChar: the probe's glyph (v6 bullet or v5 star) is used, '*' only when the probe read nothing" {
    try testing.expectEqual(@as(u16, 0x25CF), defaultMaskChar(0x25CF));
    try testing.expectEqual(@as(u16, '*'), defaultMaskChar('*'));
    try testing.expectEqual(@as(u16, '*'), defaultMaskChar(0));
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
    // the model's own push (CRLF until 08d) equals the EDIT's text, which the readback hands over as LF
    try testing.expect(!applyEnChange(false, &ta.control, "one\ntwo\nthree"));
}

test "EN_CHANGE on a textarea whose EDIT holds what the model holds is an echo" {
    var n = Counter{};
    var ta = prism.TextArea.init();
    ta.on_change = Counter.onAreaChange;
    ta.control.ctx = &n;
    try ta.setText("one\ntwo");
    n.calls = 0;
    try testing.expect(!applyEnChange(false, &ta.control, "one\ntwo"));
    try testing.expectEqual(@as(usize, 0), n.calls);
}

test "crlfToLf" {
    var a = "a\r\nb\r\n\r\nc".*;
    try testing.expectEqualStrings("a\nb\n\nc", crlfToLf(&a));
    var b = "a\rb".*;
    try testing.expectEqualStrings("a\rb", crlfToLf(&b));
    var e: [0]u8 = .{};
    try testing.expectEqualStrings("", crlfToLf(&e));
}

test "Crlf" {
    var stack: [64]u8 = undefined;
    const a = try Crlf.init(&stack, "a\nb", testing.allocator);
    defer a.deinit(testing.allocator);
    try testing.expectEqualStrings("a\r\nb", a.s);
    const in = "a\r\nb";
    const b = try Crlf.init(&stack, in, testing.allocator);
    defer b.deinit(testing.allocator);
    try testing.expectEqualStrings("a\r\nb", b.s);
    try testing.expect(b.s.ptr == in.ptr);
    const c = try Crlf.init(&stack, "\n\n", testing.allocator);
    defer c.deinit(testing.allocator);
    try testing.expectEqualStrings("\r\n\r\n", c.s);
    var tiny: [3]u8 = undefined;
    const d = try Crlf.init(&tiny, "a\nb\nc", testing.allocator);
    defer d.deinit(testing.allocator);
    try testing.expect(d.heap != null);
    try testing.expectEqualStrings("a\r\nb\r\nc", d.s);
}

test "a textarea round trip compares equal" {
    var stack: [16]u8 = undefined;
    const x = try Crlf.init(&stack, "x\ny", testing.allocator);
    defer x.deinit(testing.allocator);
    var copy: [16]u8 = undefined;
    @memcpy(copy[0..x.s.len], x.s);
    try testing.expect(!needsPush(crlfToLf(copy[0..x.s.len]), "x\ny"));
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

test "nudValueFromText: a number in range is taken, anything else is left to the user" {
    try testing.expectEqual(@as(?f32, 42), nudValueFromText("42", 0, 100));
    try testing.expectEqual(@as(?f32, -3), nudValueFromText(" -3 ", -10, 10));
    try testing.expectEqual(@as(?f32, 1.5), nudValueFromText("1.5", 0, 10));
    try testing.expectEqual(@as(?f32, null), nudValueFromText("", 0, 100)); // cleared to retype
    try testing.expectEqual(@as(?f32, null), nudValueFromText("-", -10, 10)); // a sign alone
    try testing.expectEqual(@as(?f32, null), nudValueFromText("4a", 0, 100));
    try testing.expectEqual(@as(?f32, null), nudValueFromText("nan", 0, 100));
    try testing.expectEqual(@as(?f32, null), nudValueFromText("inf", 0, 100));
    try testing.expectEqual(@as(?f32, null), nudValueFromText("4", 10, 100)); // below the minimum: the first key of "42"
    try testing.expectEqual(@as(?f32, null), nudValueFromText("101", 0, 100));
}

test "nudNeedsPush: the EDIT already showing the model's number is left alone, the caret with it" {
    try testing.expect(!nudNeedsPush("42", 42));
    try testing.expect(!nudNeedsPush(" 42", 42));
    try testing.expect(nudNeedsPush("41", 42)); // the model moved on (or the arrows stepped it)
    try testing.expect(nudNeedsPush("", 42));
    try testing.expect(nudNeedsPush("x", 42));
}
