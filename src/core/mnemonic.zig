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
