//! The `&` mnemonic scanner: `&x` marks x (the first alphanumeric one wins), `&&` is a literal `&`, a trailing
//! lone `&` is dropped. Shared by menus (`controls/menu.zig` re-exports it) and every labelled control whose
//! `Control.mnemonics` is set. `display` is the label as drawn; `toNative` the text a USER32 class parses.

const std = @import("std");
const unicode = @import("../text/unicode.zig");

/// The display text + mnemonic char parsed out of a raw `&`-marked label. `text` is the label with the
/// marker `&` removed (`&&` collapsed to a single literal `&`); `mnemonic` is the char that followed a
/// lone `&` (lowercased for case-insensitive Alt-matching), or null if the label had none.
pub const Mnemonic = struct {
    text: []const u8, // display text, marker stripped: a slice into the caller buffer
    mnemonic: ?u8 = null, // the accelerator char (ASCII-lowercased), or null
    /// Byte offset in `text` of the mnemonic character (always one ASCII byte), for the underline.
    at: ?usize = null,
};

/// Parse `&`-mnemonics out of `raw` into `buf` (the display text is written there). `error.NoSpace` if `buf`
/// is too small for the display text.
pub fn parseMnemonic(buf: []u8, raw: []const u8) error{NoSpace}!Mnemonic {
    return scanMnemonic(buf, raw);
}

/// The mnemonic char of `raw` without needing a display buffer (for binding an accelerator table). The same scan as
/// `parseMnemonic` with no output, so the two always agree: the ASCII-lowercased alphanumeric after the first lone
/// `&` that has one (an `&-` is passed through as text and does not end the search), or null.
pub fn mnemonicOf(raw: []const u8) ?u8 {
    const m = scanMnemonic(null, raw) catch unreachable; // no buffer, no NoSpace
    return m.mnemonic;
}

/// The one scanner behind `parseMnemonic` (output into `buf`) and `mnemonicOf` (`buf` null: nothing written).
fn scanMnemonic(buf: ?[]u8, raw: []const u8) error{NoSpace}!Mnemonic {
    var n: usize = 0;
    var mnem: ?u8 = null;
    var at: ?usize = null;
    var i: usize = 0;
    while (i < raw.len) {
        const c = raw[i];
        if (c == '&') {
            if (i + 1 < raw.len and raw[i + 1] == '&') {
                try put(buf, &n, '&');
                i += 2;
                continue;
            }
            if (i + 1 < raw.len) {
                const x = raw[i + 1];
                if (mnem == null and std.ascii.isAlphanumeric(x)) {
                    mnem = std.ascii.toLower(x);
                    at = n;
                }
                try put(buf, &n, x);
                i += 2;
                continue;
            }
            i += 1; // trailing lone '&' is dropped
            continue;
        }
        try put(buf, &n, c);
        i += 1;
    }
    return .{ .text = if (buf) |b| b[0..n] else "", .mnemonic = mnem, .at = at };
}

fn put(buf: ?[]u8, n: *usize, c: u8) error{NoSpace}!void {
    if (buf) |b| {
        if (n.* >= b.len) return error.NoSpace;
        b[n.*] = c;
    }
    n.* += 1;
}

/// The label as drawn, as a sequence of slices of `raw` (no buffer, so no length cap): the marker `&` removed, `&&`
/// collapsed (the second `&` is the span). The same scan as `parseMnemonic`: `mark` is true on the one-byte span that
/// is the mnemonic character. A trailing lone `&` yields nothing. Copying the iterator restarts it, so it also serves
/// as a `text.wrap` segment source.
pub const Spans = struct {
    raw: []const u8,
    i: usize = 0,
    seen: bool = false,

    pub const Span = struct { text: []const u8, mark: bool = false };

    pub fn init(raw: []const u8) Spans {
        return .{ .raw = raw };
    }

    pub fn next(self: *Spans) ?Span {
        while (self.i < self.raw.len) {
            const i = self.i;
            if (self.raw[i] != '&') {
                const end = std.mem.findScalarPos(u8, self.raw, i, '&') orelse self.raw.len;
                self.i = end;
                return .{ .text = self.raw[i..end] };
            }
            if (i + 1 >= self.raw.len) {
                self.i = i + 1; // trailing lone '&' is dropped
                return null;
            }
            const x = self.raw[i + 1];
            if (x == '&') {
                self.i = i + 2;
                return .{ .text = self.raw[i + 1 .. i + 2] };
            }
            if (!self.seen and std.ascii.isAlphanumeric(x)) {
                self.seen = true;
                self.i = i + 2;
                return .{ .text = self.raw[i + 1 .. i + 2], .mark = true };
            }
            // a marker before a non-mnemonic character: dropped; the character stays with the run after it
            const end = std.mem.findScalarPos(u8, self.raw, i + 2, '&') orelse self.raw.len;
            self.i = end;
            return .{ .text = self.raw[i + 1 .. end] };
        }
        return null;
    }

    /// Whether `raw` is read as `&`-marked text at all (`marked` and it holds an `&`); otherwise draw it as is.
    pub fn applies(raw: []const u8, marked: bool) bool {
        return marked and std.mem.findScalar(u8, raw, '&') != null;
    }
};

/// Width of the label as drawn through `measurer.textWidth(bytes) u16`, without a buffer: the sum over its spans.
pub fn labelWidth(measurer: anytype, raw: []const u8, marked: bool) u16 {
    if (!Spans.applies(raw, marked)) return measurer.textWidth(raw);
    var w: u16 = 0;
    var it = Spans.init(raw);
    while (it.next()) |sp| w +|= measurer.textWidth(sp.text);
    return w;
}

/// Length of the label as drawn (the sum of its spans).
pub fn strippedLen(raw: []const u8) usize {
    var n: usize = 0;
    var it = Spans.init(raw);
    while (it.next()) |sp| n += sp.text.len;
    return n;
}

/// The stripped label copied into `buf`, cut at a scalar boundary when it does not fit.
pub fn stripInto(buf: []u8, raw: []const u8) []const u8 {
    var n: usize = 0;
    var it = Spans.init(raw);
    while (it.next()) |sp| {
        const k = @min(sp.text.len, buf.len - n);
        if (k < sp.text.len) {
            // Cut the span itself (not the copy) so a scalar straddling the capacity is dropped whole.
            const fit = unicode.cutScalar(sp.text, k);
            @memcpy(buf[n..][0..fit.len], fit);
            return buf[0 .. n + fit.len];
        }
        @memcpy(buf[n..][0..k], sp.text[0..k]);
        n += k;
    }
    return buf[0..n];
}

pub const display_cap = 256;

/// The label as drawn. `marked` false, or no '&' in `raw`: `raw` itself, uncopied, any length. Otherwise parsed into
/// `buf`; a raw label over `display_cap` bytes is cut at a scalar boundary first.
pub fn display(buf: *[display_cap]u8, raw: []const u8, marked: bool) Mnemonic {
    if (!marked or std.mem.findScalar(u8, raw, '&') == null) return .{ .text = raw };
    if (parseMnemonic(buf, raw)) |m| return m else |_| {}
    // Stripping only ever shortens, so the cut label (<= display_cap bytes) always fits.
    return parseMnemonic(buf, unicode.cutScalar(raw, display_cap)) catch unreachable;
}

pub const native_cap = 2 * display_cap;

/// The text for a USER32 class that parses prefixes. `marked`: the canonical form (one '&' before the mnemonic
/// character, every literal '&' doubled), so USER32 underlines the character prism matched. Not `marked`: every '&'
/// doubled, so the class shows the label literally. Output is cut at `native_cap` (at a scalar boundary).
pub fn toNative(buf: *[native_cap]u8, raw: []const u8, marked: bool) []const u8 {
    var tmp: [display_cap]u8 = undefined;
    const m: Mnemonic = if (marked) display(&tmp, raw, true) else .{ .text = unicode.cutScalar(raw, display_cap) };
    var n: usize = 0;
    for (m.text, 0..) |c, i| {
        if (marked and m.at != null and m.at.? == i) {
            buf[n] = '&';
            n += 1;
        }
        if (c == '&') {
            buf[n] = '&';
            n += 1;
        }
        buf[n] = c;
        n += 1;
    }
    return buf[0..n];
}

/// `toNative` without the cap: the whole label, in memory `gpa` owns (free the returned slice). For a label over `display_cap` bytes that a native
/// control must show and name whole, as the projections do (`strippedLen` sizes it).
pub fn toNativeAlloc(gpa: std.mem.Allocator, raw: []const u8, marked: bool) error{OutOfMemory}![]u8 {
    const text_buf = try gpa.alloc(u8, raw.len); // the stripped text is never longer than `raw`
    defer gpa.free(text_buf);
    const m: Mnemonic = if (marked) parseMnemonic(text_buf, raw) catch unreachable else .{ .text = raw };
    var need: usize = if (marked and m.at != null) 1 else 0;
    for (m.text) |c| need += if (c == '&') @as(usize, 2) else 1;
    const out = try gpa.alloc(u8, need);
    var n: usize = 0;
    for (m.text, 0..) |c, i| {
        if (marked and m.at != null and m.at.? == i) {
            out[n] = '&';
            n += 1;
        }
        if (c == '&') {
            out[n] = '&';
            n += 1;
        }
        out[n] = c;
        n += 1;
    }
    return out;
}

test "toNativeAlloc: a label over the display cap is canonical whole, marked and unmarked; short ones equal toNative" {
    const a = testing.allocator;
    const xs: [600]u8 = @splat('x');
    const long = "&Save " ++ xs ++ " && more";
    const marked = try toNativeAlloc(a, long, true);
    defer a.free(marked);
    try testing.expectEqual(@as(usize, 1 + 5 + 600 + 1 + 2 + 5), marked.len);
    try testing.expect(std.mem.startsWith(u8, marked, "&Save xxx") and std.mem.endsWith(u8, marked, "x && more"));
    const unmarked = try toNativeAlloc(a, long, false);
    defer a.free(unmarked);
    try testing.expectEqual(@as(usize, 2 + 5 + 600 + 1 + 4 + 5), unmarked.len);
    try testing.expect(std.mem.startsWith(u8, unmarked, "&&Save xxx") and std.mem.endsWith(u8, unmarked, "x &&&& more"));
    var nb: [native_cap]u8 = undefined;
    for ([_]bool{ true, false }) |mk| {
        const w = try toNativeAlloc(a, "E&xit && go", mk);
        defer a.free(w);
        try testing.expectEqualStrings(toNative(&nb, "E&xit && go", mk), w);
    }
}

test "parseMnemonic: &x strips the marker and yields the lowercased accelerator" {
    var buf: [32]u8 = undefined;
    const m = try parseMnemonic(&buf, "&File");
    try testing.expectEqualStrings("File", m.text);
    try testing.expectEqual(@as(?u8, 'f'), m.mnemonic);
    const m2 = try parseMnemonic(&buf, "E&xit");
    try testing.expectEqualStrings("Exit", m2.text);
    try testing.expectEqual(@as(?u8, 'x'), m2.mnemonic);
}

test "parseMnemonic: && is a literal ampersand, not a mnemonic" {
    var buf: [32]u8 = undefined;
    const m = try parseMnemonic(&buf, "Save && Exit");
    try testing.expectEqualStrings("Save & Exit", m.text);
    try testing.expectEqual(@as(?u8, null), m.mnemonic);
}

test "parseMnemonic: no marker => text unchanged, no mnemonic; first lone & wins" {
    var buf: [32]u8 = undefined;
    const m = try parseMnemonic(&buf, "Plain");
    try testing.expectEqualStrings("Plain", m.text);
    try testing.expectEqual(@as(?u8, null), m.mnemonic);
    const m2 = try parseMnemonic(&buf, "&Save &As");
    try testing.expectEqualStrings("Save As", m2.text);
    try testing.expectEqual(@as(?u8, 's'), m2.mnemonic);
}

test "mnemonicOf: matches parseMnemonic without a buffer" {
    try testing.expectEqual(@as(?u8, 'f'), mnemonicOf("&File"));
    try testing.expectEqual(@as(?u8, 'x'), mnemonicOf("E&xit"));
    try testing.expectEqual(@as(?u8, null), mnemonicOf("&& literal"));
    try testing.expectEqual(@as(?u8, null), mnemonicOf("Plain"));
}

test "mnemonicOf agrees with parseMnemonic on every case, including a non-alphanumeric '&-' before the real one (01M970B92)" {
    var buf: [64]u8 = undefined;
    for ([_][]const u8{ "&File", "E&xit", "&& literal", "Plain", "&-mode &File", "a && &b", "trail &", "&", "& x", "&&&F", "" }) |raw| {
        const m = try parseMnemonic(&buf, raw);
        try testing.expectEqual(m.mnemonic, mnemonicOf(raw));
        try testing.expectEqual(m.mnemonic == null, m.at == null);
    }
    try testing.expectEqual(@as(?u8, 'f'), mnemonicOf("&-mode &File"));
}

test "Mnemonic.at: byte offset of the mnemonic character in the display text" {
    var buf: [64]u8 = undefined;
    try testing.expectEqual(@as(?usize, 1), (try parseMnemonic(&buf, "E&xit")).at);
    try testing.expectEqual(@as(?usize, 1), (try parseMnemonic(&buf, "&&&F")).at); // "&F": the F is after one literal &
    const m = try parseMnemonic(&buf, "&-mode &File");
    try testing.expectEqualStrings("-mode File", m.text);
    try testing.expectEqual(@as(?usize, 6), m.at);
    try testing.expectEqual(@as(?usize, null), (try parseMnemonic(&buf, "Save && Exit")).at);
}

test "display: raw uncopied without '&' or unmarked; cut over the cap" {
    var buf: [display_cap]u8 = undefined;
    const plain = "Plain";
    try testing.expect(display(&buf, plain, true).text.ptr == plain.ptr);
    const amp = "&Save";
    try testing.expect(display(&buf, amp, false).text.ptr == amp.ptr);
    try testing.expectEqualStrings("Save", display(&buf, amp, true).text);
    try testing.expectEqual(@as(?usize, 0), display(&buf, amp, true).at);
    var huge: [601]u8 = undefined;
    huge[0] = '&';
    for (0..200) |i| @memcpy(huge[1 + 3 * i ..][0..3], "\u{20AC}");
    const cut = display(&buf, &huge, true).text;
    try testing.expect(cut.len <= display_cap);
    try testing.expect(std.mem.findScalar(u8, cut, '&') == null);
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
    const long_plain: [400]u8 = @splat('x'); // no '&': any length, uncopied
    try testing.expectEqual(@as(usize, 400), display(&buf, &long_plain, true).text.len);
}

test "toNative: marked is canonical and round-trips; unmarked doubles every ampersand" {
    var nb: [native_cap]u8 = undefined;
    var pb: [64]u8 = undefined;
    for ([_][]const u8{ "&File", "E&xit", "Save && &Exit", "&-mode &File", "Plain", "a & b" }) |raw| {
        const want = try parseMnemonic(&pb, raw);
        const want_text = try testing.allocator.dupe(u8, want.text);
        defer testing.allocator.free(want_text);
        const native = toNative(&nb, raw, true);
        const back = try parseMnemonic(&pb, native);
        try testing.expectEqualStrings(want_text, back.text);
        try testing.expectEqual(want.mnemonic, back.mnemonic);
        try testing.expectEqual(want.at, back.at);
    }
    try testing.expectEqualStrings("Save && &Exit", toNative(&nb, "Save && &Exit", true));
    // unmarked: literal, so parsing it back yields the raw text and no mnemonic
    for ([_][]const u8{ "&File", "Save && Exit", "a & b", "Plain" }) |raw| {
        const back = try parseMnemonic(&pb, toNative(&nb, raw, false));
        try testing.expectEqualStrings(raw, back.text);
        try testing.expectEqual(@as(?u8, null), back.mnemonic);
    }
}

const testing = std.testing;

test "Spans: the stripped label as slices of raw, agreeing with parseMnemonic" {
    var pb: [64]u8 = undefined;
    for ([_][]const u8{ "&File", "E&xit", "Save && &Exit", "&-mode &File", "Plain", "a & b", "a&", "&&", "&\u{e9}t\u{e9} &x" }) |raw| {
        const want = try parseMnemonic(&pb, raw);
        var out: [64]u8 = undefined;
        var n: usize = 0;
        var at: ?usize = null;
        var it = Spans.init(raw);
        while (it.next()) |sp| {
            if (sp.mark) at = n;
            @memcpy(out[n..][0..sp.text.len], sp.text);
            n += sp.text.len;
        }
        try testing.expectEqualStrings(want.text, out[0..n]);
        try testing.expectEqual(want.at, at);
        try testing.expectEqual(want.text.len, strippedLen(raw));
    }
}

test "stripInto: a label over the buffer is cut at the buffer's capacity, not three bytes short" {
    var buf: [8]u8 = undefined;
    try testing.expectEqualStrings("abcdefgh", stripInto(&buf, "&abcdefghij"));
    try testing.expectEqualStrings("abcdefgh", stripInto(&buf, "abcd&efghij"));
    try testing.expectEqualStrings("abcdefg", stripInto(&buf, "abcdefg\u{e9}&x")); // a scalar is never split
    try testing.expectEqualStrings("abcdefgh", stripInto(&buf, "abcdefgh")); // exact fit
}
