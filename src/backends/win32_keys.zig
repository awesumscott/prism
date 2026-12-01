//! The native projection's key-edge decisions — the platform-free half of WM_KEYDOWN/WM_KEYUP delivery
//! ("rendering-projections.md" "Pixel hosts" item 4; 01M8QEP4D).
//!
//! Same split as `win32_activation.zig`: what a key message MEANS is pure and host-tested here; the
//! USER32 calls (GetKeyState, the message pump) stay in `win32.zig`, whose only gate is the cross-build.
//!
//! A key message carries a hardware scancode in `lParam` bits 16-23 and an "extended" flag in bit 24
//! (the `E0` prefix of PC scancode set 1). Together they are the physical key, independent of layout
//! and of the VK a layout produced, which is exactly `prism.Key`'s vocabulary.

const std = @import("std");
const prism = @import("prism");

const Key = prism.Key;
const KeyEdge = prism.KeyEdge;

/// A scancode with its extended flag as bit 8: `0x1C` is Enter, `0x11C` the numpad's Enter.
pub const Scancode = u9;

const Entry = struct { sc: Scancode, key: Key };

const ext: Scancode = 0x100;

/// PC scancode set 1, as Windows reports it. Anything absent maps to null (Pause, PrintScreen, media
/// keys, and the fake `E0 2A` / `E0 36` shifts the OS wraps around Shift+navigation).
const table = [_]Entry{
    .{ .sc = 0x01, .key = .escape },
    .{ .sc = 0x02, .key = .digit1 }, .{ .sc = 0x03, .key = .digit2 }, .{ .sc = 0x04, .key = .digit3 },
    .{ .sc = 0x05, .key = .digit4 }, .{ .sc = 0x06, .key = .digit5 }, .{ .sc = 0x07, .key = .digit6 },
    .{ .sc = 0x08, .key = .digit7 }, .{ .sc = 0x09, .key = .digit8 }, .{ .sc = 0x0A, .key = .digit9 },
    .{ .sc = 0x0B, .key = .digit0 }, .{ .sc = 0x0C, .key = .minus }, .{ .sc = 0x0D, .key = .equal },
    .{ .sc = 0x0E, .key = .backspace }, .{ .sc = 0x0F, .key = .tab },
    .{ .sc = 0x10, .key = .q }, .{ .sc = 0x11, .key = .w }, .{ .sc = 0x12, .key = .e }, .{ .sc = 0x13, .key = .r },
    .{ .sc = 0x14, .key = .t }, .{ .sc = 0x15, .key = .y }, .{ .sc = 0x16, .key = .u }, .{ .sc = 0x17, .key = .i },
    .{ .sc = 0x18, .key = .o }, .{ .sc = 0x19, .key = .p }, .{ .sc = 0x1A, .key = .bracket_left },
    .{ .sc = 0x1B, .key = .bracket_right }, .{ .sc = 0x1C, .key = .enter }, .{ .sc = 0x1D, .key = .control_left },
    .{ .sc = 0x1E, .key = .a }, .{ .sc = 0x1F, .key = .s }, .{ .sc = 0x20, .key = .d }, .{ .sc = 0x21, .key = .f },
    .{ .sc = 0x22, .key = .g }, .{ .sc = 0x23, .key = .h }, .{ .sc = 0x24, .key = .j }, .{ .sc = 0x25, .key = .k },
    .{ .sc = 0x26, .key = .l }, .{ .sc = 0x27, .key = .semicolon }, .{ .sc = 0x28, .key = .quote },
    .{ .sc = 0x29, .key = .backquote }, .{ .sc = 0x2A, .key = .shift_left }, .{ .sc = 0x2B, .key = .backslash },
    .{ .sc = 0x2C, .key = .z }, .{ .sc = 0x2D, .key = .x }, .{ .sc = 0x2E, .key = .c }, .{ .sc = 0x2F, .key = .v },
    .{ .sc = 0x30, .key = .b }, .{ .sc = 0x31, .key = .n }, .{ .sc = 0x32, .key = .m }, .{ .sc = 0x33, .key = .comma },
    .{ .sc = 0x34, .key = .period }, .{ .sc = 0x35, .key = .slash }, .{ .sc = 0x36, .key = .shift_right },
    .{ .sc = 0x37, .key = .numpad_multiply }, .{ .sc = 0x38, .key = .alt_left }, .{ .sc = 0x39, .key = .space },
    .{ .sc = 0x3A, .key = .caps_lock },
    .{ .sc = 0x3B, .key = .f1 }, .{ .sc = 0x3C, .key = .f2 }, .{ .sc = 0x3D, .key = .f3 }, .{ .sc = 0x3E, .key = .f4 },
    .{ .sc = 0x3F, .key = .f5 }, .{ .sc = 0x40, .key = .f6 }, .{ .sc = 0x41, .key = .f7 }, .{ .sc = 0x42, .key = .f8 },
    .{ .sc = 0x43, .key = .f9 }, .{ .sc = 0x44, .key = .f10 },
    .{ .sc = 0x47, .key = .numpad7 }, .{ .sc = 0x48, .key = .numpad8 }, .{ .sc = 0x49, .key = .numpad9 },
    .{ .sc = 0x4A, .key = .numpad_subtract }, .{ .sc = 0x4B, .key = .numpad4 }, .{ .sc = 0x4C, .key = .numpad5 },
    .{ .sc = 0x4D, .key = .numpad6 }, .{ .sc = 0x4E, .key = .numpad_add }, .{ .sc = 0x4F, .key = .numpad1 },
    .{ .sc = 0x50, .key = .numpad2 }, .{ .sc = 0x51, .key = .numpad3 }, .{ .sc = 0x52, .key = .numpad0 },
    .{ .sc = 0x53, .key = .numpad_decimal }, .{ .sc = 0x56, .key = .intl_backslash },
    .{ .sc = 0x57, .key = .f11 }, .{ .sc = 0x58, .key = .f12 }, .{ .sc = 0x59, .key = .numpad_equal },
    .{ .sc = 0x73, .key = .intl_ro },
    // extended (E0-prefixed)
    .{ .sc = ext | 0x1C, .key = .numpad_enter }, .{ .sc = ext | 0x1D, .key = .control_right },
    .{ .sc = ext | 0x35, .key = .numpad_divide }, .{ .sc = ext | 0x38, .key = .alt_right },
    .{ .sc = ext | 0x47, .key = .home }, .{ .sc = ext | 0x48, .key = .arrow_up },
    .{ .sc = ext | 0x49, .key = .page_up }, .{ .sc = ext | 0x4B, .key = .arrow_left },
    .{ .sc = ext | 0x4D, .key = .arrow_right }, .{ .sc = ext | 0x4F, .key = .end },
    .{ .sc = ext | 0x50, .key = .arrow_down }, .{ .sc = ext | 0x51, .key = .page_down },
    .{ .sc = ext | 0x52, .key = .insert }, .{ .sc = ext | 0x53, .key = .delete },
    .{ .sc = ext | 0x5B, .key = .meta_left }, .{ .sc = ext | 0x5C, .key = .meta_right },
};

const lookup: [512]?Key = blk: {
    var t: [512]?Key = .{null} ** 512;
    for (table) |e| {
        if (t[e.sc] != null) @compileError("win32_keys: a scancode is listed twice");
        t[e.sc] = e.key;
    }
    break :blk t;
};

/// The physical key at a scancode, or null for one `prism.Key` does not name.
pub fn keyFromScancode(sc: Scancode) ?Key {
    return lookup[sc];
}

/// The scancode (low byte) and extended flag (bit 8) of a WM_KEYDOWN/WM_KEYUP `lParam`.
pub fn scancodeFromLParam(lparam: isize) Scancode {
    const bits: usize = @bitCast(lparam);
    const code: Scancode = @intCast((bits >> 16) & 0xFF);
    return if ((bits >> 24) & 1 != 0) code | ext else code;
}

/// What a WM_KEYDOWN/WM_KEYUP became.
pub const Decoded = struct { key: Key, action: prism.KeyAction };

/// A key message as an edge, before modifiers: null when its key is unnamed. A WM_KEYDOWN whose
/// "previous key state" bit (30) is set is an auto-repeat; a WM_KEYUP is an up whatever its bits say.
pub fn decode(is_down: bool, lparam: isize) ?Decoded {
    const key = keyFromScancode(scancodeFromLParam(lparam)) orelse return null;
    const bits: usize = @bitCast(lparam);
    const action: prism.KeyAction = if (!is_down) .up else if ((bits >> 30) & 1 != 0) .repeat else .down;
    return .{ .key = key, .action = action };
}

/// Whether the pump hands a key message on to `TranslateMessage` (which would post its WM_CHAR) and
/// `DispatchMessage`. A consumed edge is swallowed whole: the control took the key as a key, so no
/// character is typed for it, and a consumed `up` has nothing left to deliver.
pub fn passesToTranslate(consumed: bool) bool {
    return !consumed;
}

pub fn edge(d: Decoded, mods: prism.Mods) KeyEdge {
    return .{ .key = d.key, .action = d.action, .mods = mods };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "keyFromScancode: known scancodes map to their keys, plain and extended apart" {
    try testing.expectEqual(@as(?Key, .a), keyFromScancode(0x1E));
    try testing.expectEqual(@as(?Key, .escape), keyFromScancode(0x01));
    try testing.expectEqual(@as(?Key, .digit0), keyFromScancode(0x0B));
    try testing.expectEqual(@as(?Key, .enter), keyFromScancode(0x1C));
    try testing.expectEqual(@as(?Key, .numpad_enter), keyFromScancode(ext | 0x1C));
    try testing.expectEqual(@as(?Key, .numpad8), keyFromScancode(0x48));
    try testing.expectEqual(@as(?Key, .arrow_up), keyFromScancode(ext | 0x48));
    try testing.expectEqual(@as(?Key, .control_left), keyFromScancode(0x1D));
    try testing.expectEqual(@as(?Key, .control_right), keyFromScancode(ext | 0x1D));
}

test "keyFromScancode: an unassigned scancode, or the wrong extended flag, is null" {
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x00));
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x5F)); // unassigned
    try testing.expectEqual(@as(?Key, null), keyFromScancode(ext | 0x2A)); // the fake shift around Shift+Home
    try testing.expectEqual(@as(?Key, null), keyFromScancode(ext | 0x1E)); // 'A' has no E0 form
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x1D | ext | 0x80)); // out of the used range
}

test "keyFromScancode: every Key is reachable from exactly one scancode" {
    var seen = [_]u8{0} ** Key.count;
    for (lookup) |k| if (k) |key| {
        seen[@intFromEnum(key)] += 1;
    };
    for (seen) |n| try testing.expectEqual(@as(u8, 1), n);
}

test "scancodeFromLParam: bits 16-23 are the code, bit 24 the extended flag" {
    try testing.expectEqual(@as(Scancode, 0x1E), scancodeFromLParam(0x001E_0001));
    try testing.expectEqual(@as(Scancode, ext | 0x48), scancodeFromLParam(0x0148_0001));
    // Repeat count, previous-state and transition bits do not leak into the code.
    try testing.expectEqual(@as(Scancode, 0x1E), scancodeFromLParam(@as(isize, @bitCast(@as(usize, 0xC01E_FFFF)))));
}

test "decode: down, repeat from the previous-state bit, up from the message kind; unnamed key is null" {
    const a_down: isize = 0x001E_0001;
    const a_rep: isize = 0x401E_0001;
    const a_up: isize = @bitCast(@as(usize, 0xC01E_0001));
    try testing.expectEqual(Decoded{ .key = .a, .action = .down }, decode(true, a_down).?);
    try testing.expectEqual(Decoded{ .key = .a, .action = .repeat }, decode(true, a_rep).?);
    try testing.expectEqual(Decoded{ .key = .a, .action = .up }, decode(false, a_up).?);
    try testing.expectEqual(Decoded{ .key = .a, .action = .up }, decode(false, a_down).?);
    try testing.expectEqual(@as(?Decoded, null), decode(true, 0x0000_0001)); // scancode 0
}

test "a consumed down is not translated (no WM_CHAR for it); an unconsumed one is" {
    try testing.expect(!passesToTranslate(true));
    try testing.expect(passesToTranslate(false));
}

test "edge: the decoded key and action carry the modifiers through" {
    const e = edge(.{ .key = .tab, .action = .down }, .{ .shift = true });
    try testing.expectEqual(prism.Key.tab, e.key);
    try testing.expect(e.mods.shift and !e.mods.ctrl);
    try testing.expect(!e.synthetic);
}
