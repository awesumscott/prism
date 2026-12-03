//! Physical keys and their edges ("rendering-projections.md" "Pixel hosts" item 4).
//!
//! `Key` names a key by the US-layout legend at its position: the W3C UI Events `code` set, which is the
//! USB HID keyboard page respelled. It says WHICH key moved, never what character it types: text is the
//! translated `u21` stream (`routeLoopKey`) or the platform's committed text. Ordinals are append-only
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
    // the Menu key (the keyboard's context-menu request; the translated stream's `KeySentinel.context`)
    context_menu,

    pub const count = @typeInfo(Key).@"enum".field_names.len;
};

/// Modifier state at the edge.
pub const Mods = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    meta: bool = false,
    _pad: u4 = 0,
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

test "Key: ordinals fit the table and the first few are pinned (append-only)" {
    try std.testing.expect(Key.count <= 256);
    try std.testing.expectEqual(@as(u8, 0), @backingInt(Key.a));
    try std.testing.expectEqual(@as(u8, 25), @backingInt(Key.z));
    try std.testing.expectEqual(@as(u8, 26), @backingInt(Key.digit0));
}
