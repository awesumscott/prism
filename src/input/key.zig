//! Physical keys and their edges ("rendering-projections.md" "Pixel hosts" item 4).
//!
//! `Key` names a key by the US-layout legend at its position: the W3C UI Events `code` set, which is the
//! USB HID keyboard page respelled. It says WHICH key moved, never what character it types: text is the
//! `Keystroke` stream's `.text` (`routeLoopKey`) or the platform's committed text. Ordinals are append-only
//! (they cross the web ABI): add new keys at the end, never reorder or remove.

const std = @import("std");

pub const Key = enum(u8) {
    // letters
    a,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
    i,
    j,
    k,
    l,
    m,
    n,
    o,
    p,
    q,
    r,
    s,
    t,
    u,
    v,
    w,
    x,
    y,
    z,
    // digit row
    digit0,
    digit1,
    digit2,
    digit3,
    digit4,
    digit5,
    digit6,
    digit7,
    digit8,
    digit9,
    // punctuation
    backquote,
    minus,
    equal,
    bracket_left,
    bracket_right,
    backslash,
    semicolon,
    quote,
    comma,
    period,
    slash,
    // editing and whitespace
    space,
    enter,
    tab,
    backspace,
    escape,
    // function row
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    // arrows and the navigation cluster
    arrow_up,
    arrow_down,
    arrow_left,
    arrow_right,
    insert,
    delete,
    home,
    end,
    page_up,
    page_down,
    // modifiers and locks
    shift_left,
    shift_right,
    control_left,
    control_right,
    alt_left,
    alt_right,
    meta_left,
    meta_right,
    caps_lock,
    // numpad
    numpad0,
    numpad1,
    numpad2,
    numpad3,
    numpad4,
    numpad5,
    numpad6,
    numpad7,
    numpad8,
    numpad9,
    numpad_add,
    numpad_subtract,
    numpad_multiply,
    numpad_divide,
    numpad_decimal,
    numpad_enter,
    numpad_equal,
    // the two international keys
    intl_backslash,
    intl_ro,
    // the Menu key (the keyboard's context-menu request; `Keystroke.isContextRequest`)
    context_menu,

    pub const count = @typeInfo(Key).@"enum".field_names.len;
};

/// The mask of a `packed struct(uN)` of flags: every field whose name does not start with `_` (the padding), at its
/// bit offset. The one derivation of "which bits are named" the ABIs share (`Mods.known_mask`, `Buttons.known_mask`).
pub fn knownMask(comptime T: type) @typeInfo(T).@"struct".backing_integer.? {
    const Int = @typeInfo(T).@"struct".backing_integer.?;
    var m: Int = 0;
    inline for (@typeInfo(T).@"struct".field_names) |name| {
        if (name[0] == '_') continue;
        m |= @as(Int, 1) << @bitOffsetOf(T, name);
    }
    return m;
}

/// Modifier state at the edge.
pub const Mods = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    meta: bool = false,
    _pad: u4 = 0,

    /// The named bits (shift 0x01, ctrl 0x02, alt 0x04, meta 0x08); every other bit is reserved zero.
    pub const known_mask: u8 = knownMask(Mods);

    pub fn isNone(m: Mods) bool {
        return @as(u8, @bitCast(m)) == 0;
    }
    pub fn eql(a: Mods, b: Mods) bool {
        return @as(u8, @bitCast(a)) == @as(u8, @bitCast(b));
    }
};

/// A key with the modifiers held. `KeyEdge` is a `Chord` plus an action.
pub const Chord = struct { key: Key, mods: Mods = .{} };

/// True for a scalar that is text: not a C0 or C1 control, not a surrogate, at most U+10FFFF. Private Use
/// code points are text.
pub fn isTextScalar(cp: u21) bool {
    if (cp < 0x20) return false;
    if (cp >= 0x7F and cp <= 0x9F) return false;
    if (cp >= 0xD800 and cp <= 0xDFFF) return false;
    return cp <= 0x10FFFF;
}

/// One unit of the translated key stream (the channel beside the `KeyEdge` edges).
pub const Keystroke = union(enum) {
    /// One Unicode scalar of text. Never a command, whatever its value (PUA included).
    text: u21,
    /// A key that is not text: a named key or a character key held with Ctrl, Alt or Meta.
    chord: Chord,

    /// A text literal; asserts `isTextScalar`.
    pub fn char(cp: u21) Keystroke {
        std.debug.assert(isTextScalar(cp));
        return .{ .text = cp };
    }
    /// A named key, no modifiers. Does not canonicalize.
    pub fn key(k: Key) Keystroke {
        return .{ .chord = .{ .key = k } };
    }
    /// A named key with modifiers. Does not canonicalize.
    pub fn with(k: Key, mods: Mods) Keystroke {
        return .{ .chord = .{ .key = k, .mods = mods } };
    }
    /// Text when `cp` is a text scalar, else null.
    pub fn fromScalar(cp: u21) ?Keystroke {
        return if (isTextScalar(cp)) .{ .text = cp } else null;
    }
    /// A producer's canonical chord: the modifier and lock keys make none, `numpad_enter` is `enter`.
    pub fn fromKey(k: Key, mods: Mods) ?Keystroke {
        return switch (k) {
            .shift_left, .shift_right, .control_left, .control_right, .alt_left, .alt_right, .meta_left, .meta_right, .caps_lock => null,
            .numpad_enter => with(.enter, mods),
            else => with(k, mods),
        };
    }
    /// A terminal byte or WM_CHAR control code as the chord it stands for.
    pub fn fromC0(b: u8) ?Keystroke {
        const ctrl: Mods = .{ .ctrl = true };
        return switch (b) {
            0x08, 0x7F => key(.backspace),
            0x09 => key(.tab),
            0x0A, 0x0D => key(.enter),
            0x1B => key(.escape),
            0x00 => with(.space, ctrl),
            0x01...0x07, 0x0B...0x0C, 0x0E...0x1A => blk: {
                const letter: Key = @fromBackingInt(@backingInt(Key.a) + (b - 1));
                break :blk with(letter, ctrl);
            },
            0x1C => with(.backslash, ctrl),
            0x1D => with(.bracket_right, ctrl),
            0x1E => with(.digit6, .{ .ctrl = true, .shift = true }),
            0x1F => with(.minus, .{ .ctrl = true, .shift = true }),
            else => null,
        };
    }
    /// `fromC0` for a control code, `fromScalar` otherwise.
    pub fn fromTyped(cp: u21) ?Keystroke {
        if (cp < 0x20 or cp == 0x7F) return fromC0(@intCast(cp));
        return fromScalar(cp);
    }
    pub fn isArrow(self: Keystroke) bool {
        return switch (self) {
            .text => false,
            .chord => |c| switch (c.key) {
                .arrow_up, .arrow_down, .arrow_left, .arrow_right => true,
                else => false,
            },
        };
    }
    /// Space or Enter (no modifier test, as the activator controls always did).
    pub fn isActivate(self: Keystroke) bool {
        return switch (self) {
            .text => |cp| cp == ' ',
            .chord => |ch| ch.key == .enter,
        };
    }
    /// The Menu key, or Shift+F10.
    pub fn isContextRequest(self: Keystroke) bool {
        return switch (self) {
            .text => false,
            .chord => |c| c.key == .context_menu or (c.key == .f10 and c.mods.shift and !c.mods.ctrl and !c.mods.alt and !c.mods.meta),
        };
    }
    /// The one integer form across the C and web ABIs: bit 31 clear is a text scalar; bit 31 set is a chord,
    /// bits 0..7 the `Key` ordinal, bits 8..11 the `Mods` bits.
    pub fn toWire(self: Keystroke) u32 {
        return switch (self) {
            .text => |cp| cp,
            .chord => |c| 0x8000_0000 | (@as(u32, @as(u8, @bitCast(c.mods)) & Mods.known_mask) << 8) | @backingInt(c.key),
        };
    }
    pub fn fromWire(w: u32) ?Keystroke {
        if (w & 0x8000_0000 == 0) {
            if (w > 0x10FFFF) return null;
            return fromScalar(@intCast(w));
        }
        if (w & 0x7FFF_F000 != 0) return null; // bits 12..30
        const k = std.enums.fromInt(Key, w & 0xFF) orelse return null;
        const mods: Mods = @bitCast(@as(u8, @intCast((w >> 8) & Mods.known_mask)));
        return fromKey(k, mods);
    }
};

pub const KeyAction = enum { down, repeat, up };

/// One key transition. `synthetic` marks an `up` the pairing table made (blur, replacement, re-down)
/// rather than one the keyboard produced.
pub const KeyEdge = struct {
    key: Key,
    action: KeyAction,
    mods: Mods = .{},
    synthetic: bool = false,
};

/// Every `Key`, by ordinal. The ordinals cross the C and web ABIs (`enum prism_key`, `prism_web_key`), so an insertion or a
/// reorder silently renumbers every host: this table pins all of them. Adding a key is two edits: append it to the enum, and
/// append its name here.
const frozen_keys = [_][]const u8{
    "a",             "b",              "c",            "d",            "e",               "f",
    "g",             "h",              "i",            "j",            "k",               "l",
    "m",             "n",              "o",            "p",            "q",               "r",
    "s",             "t",              "u",            "v",            "w",               "x",
    "y",             "z",              "digit0",       "digit1",       "digit2",          "digit3",
    "digit4",        "digit5",         "digit6",       "digit7",       "digit8",          "digit9",
    "backquote",     "minus",          "equal",        "bracket_left", "bracket_right",   "backslash",
    "semicolon",     "quote",          "comma",        "period",       "slash",           "space",
    "enter",         "tab",            "backspace",    "escape",       "f1",              "f2",
    "f3",            "f4",             "f5",           "f6",           "f7",              "f8",
    "f9",            "f10",            "f11",          "f12",          "arrow_up",        "arrow_down",
    "arrow_left",    "arrow_right",    "insert",       "delete",       "home",            "end",
    "page_up",       "page_down",      "shift_left",   "shift_right",  "control_left",    "control_right",
    "alt_left",      "alt_right",      "meta_left",    "meta_right",   "caps_lock",       "numpad0",
    "numpad1",       "numpad2",        "numpad3",      "numpad4",      "numpad5",         "numpad6",
    "numpad7",       "numpad8",        "numpad9",      "numpad_add",   "numpad_subtract", "numpad_multiply",
    "numpad_divide", "numpad_decimal", "numpad_enter", "numpad_equal", "intl_backslash",  "intl_ro",
    "context_menu",
};

test "Key: every ordinal is pinned (append-only): an insertion or a reorder fails here, not in a host" {
    try std.testing.expectEqual(frozen_keys.len, Key.count);
    try std.testing.expect(Key.count <= 256);
    inline for (frozen_keys, 0..) |name, i| {
        try std.testing.expectEqualStrings(name, @tagName(@as(Key, @fromBackingInt(i))));
    }
}

test "KeyAction and Mods: ordinals and bits are pinned" {
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, &.{ @backingInt(KeyAction.down), @backingInt(KeyAction.repeat), @backingInt(KeyAction.up) });
    try std.testing.expectEqual(@as(u8, 0x01), @as(u8, @bitCast(Mods{ .shift = true })));
    try std.testing.expectEqual(@as(u8, 0x02), @as(u8, @bitCast(Mods{ .ctrl = true })));
    try std.testing.expectEqual(@as(u8, 0x04), @as(u8, @bitCast(Mods{ .alt = true })));
    try std.testing.expectEqual(@as(u8, 0x08), @as(u8, @bitCast(Mods{ .meta = true })));
    try std.testing.expectEqual(@as(u8, 0x0F), Mods.known_mask);
}

test "isTextScalar" {
    for ([_]u21{ 0x00, 0x1F, 0x7F, 0x9F, 0xD800, 0xDFFF }) |cp| try std.testing.expect(!isTextScalar(cp));
    try std.testing.expect(!isTextScalar(@as(u21, 0x110000)));
    for ([_]u21{ 0x20, 0xA0, 0xE0A0, 0xF002, 0xF00E, 0x10FFFF }) |cp| try std.testing.expect(isTextScalar(cp));
}

test "fromKey" {
    const t = std.testing;
    for ([_]Key{ .shift_left, .shift_right, .control_left, .control_right, .alt_left, .alt_right, .meta_left, .meta_right, .caps_lock }) |k| {
        try t.expectEqual(@as(?Keystroke, null), Keystroke.fromKey(k, .{}));
    }
    const ne = Keystroke.fromKey(.numpad_enter, .{ .ctrl = true }).?;
    try t.expectEqual(Key.enter, ne.chord.key);
    try t.expect(ne.chord.mods.eql(.{ .ctrl = true }));
    try t.expectEqual(Key.arrow_up, Keystroke.fromKey(.arrow_up, .{}).?.chord.key);
}

test "isContextRequest: Shift+F10 alone, never with Ctrl, Alt or Meta" {
    const t = std.testing;
    try t.expect(Keystroke.with(.f10, .{ .shift = true }).isContextRequest());
    try t.expect(Keystroke.key(.context_menu).isContextRequest());
    for ([_]Mods{ .{ .shift = true, .ctrl = true }, .{ .shift = true, .alt = true }, .{ .shift = true, .meta = true } }) |m| {
        try t.expect(!Keystroke.with(.f10, m).isContextRequest());
    }
}

test "fromC0" {
    const t = std.testing;
    const K = Keystroke;
    try t.expectEqualDeep(K.key(.backspace), K.fromC0(0x08).?);
    try t.expectEqualDeep(K.key(.backspace), K.fromC0(0x7F).?);
    try t.expectEqualDeep(K.key(.tab), K.fromC0(0x09).?);
    try t.expectEqualDeep(K.key(.enter), K.fromC0(0x0A).?);
    try t.expectEqualDeep(K.key(.enter), K.fromC0(0x0D).?);
    try t.expectEqualDeep(K.key(.escape), K.fromC0(0x1B).?);
    try t.expectEqualDeep(K.with(.space, .{ .ctrl = true }), K.fromC0(0x00).?);
    var b: u8 = 1;
    while (b <= 0x1A) : (b += 1) {
        if (b == 0x08 or b == 0x09 or b == 0x0A or b == 0x0D) continue;
        const letter: Key = @fromBackingInt(@backingInt(Key.a) + (b - 1));
        try t.expectEqualDeep(K.with(letter, .{ .ctrl = true }), K.fromC0(b).?);
    }
    try t.expectEqualDeep(K.with(.backslash, .{ .ctrl = true }), K.fromC0(0x1C).?);
    try t.expectEqualDeep(K.with(.bracket_right, .{ .ctrl = true }), K.fromC0(0x1D).?);
    try t.expectEqualDeep(K.with(.digit6, .{ .ctrl = true, .shift = true }), K.fromC0(0x1E).?);
    try t.expectEqualDeep(K.with(.minus, .{ .ctrl = true, .shift = true }), K.fromC0(0x1F).?);
    try t.expectEqual(@as(?Keystroke, null), K.fromC0(0x20));
    try t.expectEqual(@as(?Keystroke, null), K.fromC0(0x41));
}

test "wire" {
    const t = std.testing;
    const K = Keystroke;
    for ([_]K{ K.char('a'), K.char(0xF002), K.char(0x10FFFF) }) |x| {
        try t.expectEqualDeep(x, K.fromWire(x.toWire()).?);
    }
    const all: Mods = .{ .shift = true, .ctrl = true, .alt = true, .meta = true };
    for (std.enums.values(Key)) |k| {
        for ([_]Mods{ .{}, .{ .shift = true }, all }) |m| {
            const x = K.fromKey(k, m) orelse continue;
            try t.expectEqualDeep(x, K.fromWire(x.toWire()).?);
        }
    }
    try t.expectEqual(@as(u32, 0xF002), K.char(0xF002).toWire());
    for ([_]u32{ 0x0D, 0x7F, 0xD800, 0x110000, 0x8000_1000, 0x8000_00FF, 0x8000_0000 | @as(u32, @backingInt(Key.shift_left)) }) |w| {
        try t.expectEqual(@as(?Keystroke, null), K.fromWire(w));
    }
}

test "Keystroke.isActivate: Space and Enter only" {
    try std.testing.expect(Keystroke.char(' ').isActivate());
    try std.testing.expect(Keystroke.key(.enter).isActivate());
    try std.testing.expect(!Keystroke.char('a').isActivate());
    try std.testing.expect(!Keystroke.key(.tab).isActivate());
}
