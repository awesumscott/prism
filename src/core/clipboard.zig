//! The host's OS clipboard, as a service an app calls without knowing its host: `setText(utf8)`.
//!
//! Same shape as `glyphs.zig`: the run loop that owns the platform records what it can do (`install`), and the
//! program asks (`setText`). A host with no clipboard installs nothing and the answer is `.unsupported`, never a
//! silent success. The in-toolkit slot the text controls cut, copy and paste through is `copy` / `pasteText` below; `copy` also offers the text to the host's clipboard.
//!
//! Who installs: the win32 pump (`CF_UNICODETEXT`, answers `.ok`), the hosted terminal loop (OSC 52, below, answers
//! `.sent`) and the browser host (`navigator.clipboard.writeText`, answers `.sent`). The pixel desktop host, the Enix console, the semantic projection and a
//! headless render have none.
//!
//! One thread: the one that runs the loop (c-abi.md §8). Set-only: reading the clipboard is a paste, which each
//! host already delivers as keys or text.

const std = @import("std");

pub const Result = enum {
    /// A native clipboard confirmed it: the host's own clipboard call returned success (Windows `SetClipboardData`).
    ok,
    /// An escape or request was emitted and nothing can confirm it landed: the terminal's OSC 52 (which legacy
    /// conhost and a tmux without `set-clipboard on` drop silently) and the browser's `navigator.clipboard.writeText`
    /// (issued, but a browser refuses outside a user gesture and the refusal comes back only to the page). An app that
    /// words its status ("copied") treats `.sent` as "sent to the clipboard", never as done.
    sent,
    /// No host in this process has a clipboard to give.
    unsupported,
    /// A host has one and the write did not happen (invalid UTF-8, too long for the channel, the OS refused).
    failed,
};

pub const Sink = struct {
    ctx: ?*anyopaque = null,
    set: *const fn (ctx: ?*anyopaque, utf8: []const u8) Result,
};

var current_sink: ?Sink = null;

/// Make `s` the process's clipboard. A later install replaces it.
pub fn install(s: Sink) void {
    current_sink = s;
}

/// Remove the sink `install`ed with `ctx`; a different host's sink stays.
pub fn uninstall(ctx: ?*anyopaque) void {
    if (current_sink) |s| if (s.ctx == ctx) {
        current_sink = null;
    };
}

pub fn supported() bool {
    return current_sink != null;
}

/// Put `utf8` on the OS clipboard. Text that is not valid UTF-8 is `.failed` before any host sees it.
pub fn setText(utf8: []const u8) Result {
    if (!std.unicode.utf8ValidateSlice(utf8)) return .failed;
    const s = current_sink orelse return .unsupported;
    return s.set(s.ctx, utf8);
}

// ── The in-toolkit slot ───────────────────────────────────────────────────────────────────────────

/// The longest text the slot holds.
pub const slot_cap: usize = 4096;
var slot_buf: [slot_cap]u8 = undefined;
var slot_len: usize = 0;

/// Copy `utf8` and report what the host answered: `.unsupported` with no sink installed, the sink's own answer
/// otherwise. The slot is filled whenever the text fits `slot_cap`, whatever the host said, so a copied row pastes
/// into a prism text field on a host with no OS clipboard. A text over `slot_cap` leaves the slot untouched.
pub fn copyReporting(utf8: []const u8) Result {
    const r = setText(utf8);
    if (utf8.len <= slot_cap) {
        @memmove(slot_buf[0..utf8.len], utf8);
        slot_len = utf8.len;
    }
    return r;
}

/// Cut/copy: offer `utf8` to the host clipboard when a sink is installed (any length), and keep it in the slot
/// when it fits. False, slot untouched, when it is longer than `slot_cap` (a cut must then not delete).
pub fn copy(utf8: []const u8) bool {
    _ = copyReporting(utf8);
    return utf8.len <= slot_cap;
}

/// The slot's text; valid until the next `copy`.
pub fn pasteText() []const u8 {
    return slot_buf[0..slot_len];
}

pub fn clearSlot() void {
    slot_len = 0;
}

// ── OSC 52 (the terminal's way) ───────────────────────────────────────────────────────────────────

/// `ESC ] 52 ; c ;`: write the `c` (clipboard) selection; the payload is base64 and the terminator a BEL.
pub const osc52_prefix = "\x1b]52;c;";
pub const osc52_suffix = "\x07";

/// The longest text sent: its base64 stays under 100000 bytes, xterm's cap on an OSC 52 payload (74997 / 3 * 4
/// = 99996). Past it a terminal drops the sequence without a word, so we refuse instead.
const xterm_osc52_cap = 100_000;
pub const osc52_max_text: usize = (xterm_osc52_cap - 1) / 4 * 3;

pub const Osc52Error = error{ TooLong, NoSpaceLeft };

/// Bytes `osc52` writes for `text_len` bytes of text.
pub fn osc52Len(text_len: usize) usize {
    return osc52_prefix.len + std.base64.standard.Encoder.calcSize(text_len) + osc52_suffix.len;
}

/// The exact escape bytes that set the terminal's clipboard to `text`, written into `out`.
pub fn osc52(out: []u8, text: []const u8) Osc52Error![]const u8 {
    if (text.len > osc52_max_text) return error.TooLong;
    const n = osc52Len(text.len);
    if (out.len < n) return error.NoSpaceLeft;
    @memcpy(out[0..osc52_prefix.len], osc52_prefix);
    const b64 = std.base64.standard.Encoder.encode(out[osc52_prefix.len..], text);
    const end = osc52_prefix.len + b64.len;
    @memcpy(out[end..][0..osc52_suffix.len], osc52_suffix);
    return out[0 .. end + osc52_suffix.len];
}

/// `setText` for a terminal: encode and hand the bytes to `term.present`. `term` is any value with
/// `present([]const u8) void` (the real `Terminal`, or a recording fake). `.sent`, never `.ok`: the bytes were
/// written and a terminal that ignores OSC 52 drops them without a word.
pub fn setViaOsc52(alloc: std.mem.Allocator, term: anytype, text: []const u8) Result {
    if (text.len > osc52_max_text) return .failed;
    const buf = alloc.alloc(u8, osc52Len(text.len)) catch return .failed;
    defer alloc.free(buf);
    const seq = osc52(buf, text) catch return .failed;
    term.present(seq);
    return .sent;
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

const Fake = struct {
    calls: u32 = 0,
    last: [64]u8 = undefined,
    last_len: usize = 0,
    answer: Result = .ok,
    fn set(ctx: ?*anyopaque, utf8: []const u8) Result {
        const self: *Fake = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        self.last_len = @min(utf8.len, self.last.len);
        @memcpy(self.last[0..self.last_len], utf8[0..self.last_len]);
        return self.answer;
    }
};

test "setText: no sink is .unsupported, not a silent success" {
    try testing.expect(!supported());
    try testing.expectEqual(Result.unsupported, setText("x"));
}

test "setText: an installed sink gets the text and its answer comes back; uninstall restores unsupported" {
    var f = Fake{};
    install(.{ .ctx = &f, .set = Fake.set });
    defer uninstall(&f);
    try testing.expect(supported());
    try testing.expectEqual(Result.ok, setText("abc"));
    try testing.expectEqualStrings("abc", f.last[0..f.last_len]);
    f.answer = .sent;
    try testing.expectEqual(Result.sent, setText("abc")); // an unconfirmed request is not .ok
    f.answer = .failed;
    try testing.expectEqual(Result.failed, setText("abc"));
    uninstall(&f);
    try testing.expectEqual(Result.unsupported, setText("abc"));
}

test "uninstall by a ctx that is not the installed one leaves the sink in place" {
    var f = Fake{};
    var other: u8 = 0;
    install(.{ .ctx = &f, .set = Fake.set });
    defer uninstall(&f);
    uninstall(&other);
    try testing.expectEqual(Result.ok, setText("a"));
}

test "setText: invalid UTF-8 is .failed and never reaches the host" {
    var f = Fake{};
    install(.{ .ctx = &f, .set = Fake.set });
    defer uninstall(&f);
    try testing.expectEqual(Result.failed, setText("a\xffb"));
    try testing.expectEqual(Result.failed, setText("\xe6\x97")); // cut-off sequence
    try testing.expectEqual(@as(u32, 0), f.calls);
}

test "osc52: the exact bytes for known strings (base64 padding 0, 1 and 2)" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("\x1b]52;c;\x07", try osc52(&buf, ""));
    try testing.expectEqualStrings("\x1b]52;c;YWJj\x07", try osc52(&buf, "abc")); // no pad
    try testing.expectEqualStrings("\x1b]52;c;YWI=\x07", try osc52(&buf, "ab")); // one pad
    try testing.expectEqualStrings("\x1b]52;c;YQ==\x07", try osc52(&buf, "a")); // two pad
    try testing.expectEqualStrings("\x1b]52;c;4pyT\x07", try osc52(&buf, "\u{2713}")); // multi-byte UTF-8 is encoded as bytes
}

test "osc52: osc52Len is exactly what is written, a short buffer is NoSpaceLeft, and an exact one fits" {
    var buf: [64]u8 = undefined;
    const s = try osc52(&buf, "hello");
    try testing.expectEqual(osc52Len(5), s.len);
    try testing.expectError(error.NoSpaceLeft, osc52(buf[0 .. s.len - 1], "hello"));
    try testing.expectEqualStrings(s, try osc52(buf[0..s.len], "hello"));
}

test "osc52: the longest text fits under xterm's 100000-byte payload; one more byte is refused" {
    const max = osc52_max_text;
    try testing.expect(std.base64.standard.Encoder.calcSize(max) < 100_000);
    // One more 3-byte group would reach the cap: the constant is exact, not merely safe.
    try testing.expect(std.base64.standard.Encoder.calcSize(max + 3) >= 100_000);
    const big = try testing.allocator.alloc(u8, max + 1);
    defer testing.allocator.free(big);
    @memset(big, 'x');
    const out = try testing.allocator.alloc(u8, osc52Len(max + 1));
    defer testing.allocator.free(out);
    try testing.expectError(error.TooLong, osc52(out, big));
    try testing.expect((try osc52(out, big[0..max])).len == osc52Len(max));
}

const FakeTerm = struct {
    bytes: [256]u8 = undefined,
    len: usize = 0,
    writes: u32 = 0,
    fn present(self: *FakeTerm, b: []const u8) void {
        self.writes += 1;
        @memcpy(self.bytes[self.len..][0..b.len], b);
        self.len += b.len;
    }
};

test "setViaOsc52: one write of the exact sequence; an over-long text writes nothing and is .failed" {
    var t = FakeTerm{};
    try testing.expectEqual(Result.sent, setViaOsc52(testing.allocator, &t, "abc"));
    try testing.expectEqual(@as(u32, 1), t.writes);
    try testing.expectEqualStrings("\x1b]52;c;YWJj\x07", t.bytes[0..t.len]);

    const big = try testing.allocator.alloc(u8, osc52_max_text + 1);
    defer testing.allocator.free(big);
    @memset(big, 'x');
    var t2 = FakeTerm{};
    try testing.expectEqual(Result.failed, setViaOsc52(testing.allocator, &t2, big));
    try testing.expectEqual(@as(u32, 0), t2.writes);
    var fa = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    try testing.expectEqual(Result.failed, setViaOsc52(fa.allocator(), &t2, "abc"));
    try testing.expectEqual(@as(u32, 0), t2.writes);
}

test "copy fills the slot; a text over slot_cap is refused and the slot keeps its content" {
    clearSlot();
    defer clearSlot();
    try testing.expect(copy("hi"));
    try testing.expectEqualStrings("hi", pasteText());
    const big: [slot_cap + 1]u8 = @splat('a');
    try testing.expect(!copy(&big));
    try testing.expectEqualStrings("hi", pasteText());
    try testing.expect(copy(pasteText())); // the source may be the slot itself
    try testing.expectEqualStrings("hi", pasteText());
}

test "copy offers the text to an installed sink" {
    clearSlot();
    defer clearSlot();
    var f = Fake{};
    install(.{ .ctx = &f, .set = Fake.set });
    defer uninstall(&f);
    try testing.expect(copy("x"));
    try testing.expectEqualStrings("x", f.last[0..f.last_len]);
}

test "copyReporting: no sink is .unsupported and still fills the slot; a sink's answer comes back" {
    clearSlot();
    defer clearSlot();
    try testing.expectEqual(Result.unsupported, copyReporting("row"));
    try testing.expectEqualStrings("row", pasteText());
    var f = Fake{ .answer = .sent };
    install(.{ .ctx = &f, .set = Fake.set });
    defer uninstall(&f);
    try testing.expectEqual(Result.sent, copyReporting("two"));
    try testing.expectEqualStrings("two", pasteText());
    const big: [slot_cap + 1]u8 = @splat('a');
    try testing.expectEqual(Result.sent, copyReporting(&big));
    try testing.expectEqualStrings("two", pasteText()); // too long: slot untouched
}
