//! The native projection's key-edge decisions — the platform-free half of WM_KEYDOWN/WM_KEYUP delivery
//! ("rendering-projections.md" "Pixel hosts" item 4; 01M8QEP4D).
//!
//! Same split as `win32_activation.zig`: what a key message MEANS is pure and host-tested here; the
//! USER32 calls (GetKeyState, the message pump) stay in `win32.zig`, whose only gate is the cross-build.
//!
//! A key message carries a hardware scancode in `lParam` bits 16-23 and an "extended" flag in bit 24
//! (the `E0` prefix of PC scancode set 1). Together they are the physical key, independent of layout
//! and of the VK a layout produced, which is exactly `prism.Key`'s vocabulary. wgz decodes them.

const std = @import("std");
const w32 = @import("win32_consts.zig");
const prism = @import("prism");

const Key = prism.Key;
const KeyEdge = prism.KeyEdge;

/// The scancode decoder is wgz's (`wgz_input`: set-1 table, the lParam fields, the fake Shift, repeat); prism keeps only the
/// map from wgz's `Key` to its own, the `wgz_key_map` module `desktop_wgz.zig` shares.
const input = @import("wgz_input");
const key_map = @import("wgz_key_map");

/// The physical key at a scancode and its extended (`E0`) flag, or null for one `prism.Key` does not name (including the
/// fake `E0 2A` / `E0 36` shifts the OS wraps around Shift+navigation, which wgz's table leaves unidentified).
pub fn keyFromScancode(scan: u8, extended: bool) ?Key {
    return key_map.key(input.keyFromScan(scan, extended));
}

/// What a WM_KEYDOWN/WM_KEYUP became.
pub const Decoded = struct { key: Key, action: prism.KeyAction };

/// A key message as an edge, before modifiers: null when its key is unnamed. A WM_KEYDOWN whose
/// "previous key state" bit (30) is set is an auto-repeat; a WM_KEYUP is an up whatever its bits say.
pub fn decode(is_down: bool, lparam: isize) ?Decoded {
    const key = keyFromScancode(input.scanFromLParam(lparam), input.extendedFromLParam(lparam)) orelse return null;
    const phase: input.KeyPhase = if (is_down) .down else .up;
    const action: prism.KeyAction = if (!is_down) .up else if (input.isRepeat(phase, lparam)) .repeat else .down;
    return .{ .key = key, .action = action };
}

/// Whether the pump hands a key message on to `TranslateMessage` (which would post its WM_CHAR) and
/// `DispatchMessage`. A consumed edge is swallowed whole: the control took the key as a key, so no
/// character is typed for it, and a consumed `up` has nothing left to deliver.
pub fn passesToTranslate(consumed: bool) bool {
    return !consumed;
}

/// Whether a key message is a physical-key EDGE the top-level window routes, and which: true = a down, false = an up,
/// null = not routed. A key released while Alt is held arrives as `WM_SYSKEYUP`, not `WM_KEYUP`, so the up must be routed
/// too or a consumer whose key was consumed on its down (before Alt) is never told it ended. An up is safe to route
/// blindly: the pairing table drops an up it never recorded (so the Alt key's own up is unconsumed and the system's menu
/// activation on Alt release still runs). `WM_SYSKEYDOWN` is NOT routed: an Alt chord belongs to the system (menu
/// mnemonics, Alt-F4), and routing it would let a control swallow those.
pub fn edgeOf(msg: u32) ?bool {
    return switch (msg) {
        w32.WM_KEYDOWN => true,
        w32.WM_KEYUP, w32.WM_SYSKEYUP => false,
        else => null,
    };
}

pub const Outcome = enum { swallow, pass };

/// What the message pump does with one key message, in ORDER: first the physical-key edge for a message aimed at the
/// top-level window itself (`to_top_level`), then the PgUp/PgDn log-paging fallback. The edge goes first so a focused
/// edge consumer (a cell composite, an owner-draw island) sees PgUp/PgDn and its consumed edge wins; an unconsumed one
/// falls through to the follow-tail textarea paging. `ctx` supplies `edge(is_down, lparam) bool` (consumed) and
/// `pageLog(up: bool) bool` (a log was paged). Anything swallowed is neither translated nor dispatched.
pub fn dispatch(ctx: anytype, msg: u32, wparam: usize, lparam: isize, to_top_level: bool) Outcome {
    if (to_top_level) {
        if (edgeOf(msg)) |is_down| {
            if (!passesToTranslate(ctx.edge(is_down, lparam))) return .swallow;
        }
    }
    if (msg == w32.WM_KEYDOWN and (wparam == w32.VK_PRIOR or wparam == w32.VK_NEXT)) {
        if (ctx.pageLog(wparam == w32.VK_PRIOR)) return .swallow;
    }
    return .pass;
}

/// The keystroke a native list's copy chord reaches the control's `on_keystroke` as: the chord Ctrl+C or Ctrl+Insert, the
/// ones a terminal delivers, so one handler serves both projections. Only an unmodified Ctrl+C / Ctrl+Insert (no Shift, Alt)
/// on a key DOWN; null for anything else. The OS controls do nothing with these themselves, and Ctrl+A / Ctrl+X stay the OS's.
pub fn listCopyChord(msg: u32, wparam: usize, mods: prism.Mods) ?prism.Keystroke {
    if (msg != w32.WM_KEYDOWN) return null;
    if (!mods.ctrl or mods.shift or mods.alt) return null;
    return switch (wparam) {
        w32.VK_C => prism.Keystroke.with(.c, .{ .ctrl = true }),
        w32.VK_INSERT => prism.Keystroke.with(.insert, .{ .ctrl = true }),
        else => null,
    };
}

/// The arrow a virtual-key code names, or null. Arrows generate no WM_CHAR, so every window procedure maps the VK itself.
pub fn arrowKey(vk: usize) ?Key {
    return switch (vk) {
        w32.VK_UP => .arrow_up,
        w32.VK_DOWN => .arrow_down,
        w32.VK_LEFT => .arrow_left,
        w32.VK_RIGHT => .arrow_right,
        else => null,
    };
}

/// The keystroke a WM_KEYDOWN of a navigation key (an arrow, Home, End, Delete: none produces a WM_CHAR that carries it)
/// reaches an owner-draw composite as, with the live modifiers (named keys carry theirs, so Shift+Left selects); null for any other VK.
pub fn navKeystroke(vk: usize, mods: prism.Mods) ?prism.Keystroke {
    const k: Key = arrowKey(vk) orelse switch (vk) {
        w32.VK_HOME => .home,
        w32.VK_END => .end,
        w32.VK_DELETE => .delete,
        else => return null,
    };
    return prism.Keystroke.fromKey(k, mods);
}

/// A folded WM_CHAR scalar as a `Keystroke`: a control code is its chord (Enter, Tab, Ctrl+C), anything else text; null for
/// a scalar that is neither (a C1 code).
pub fn charKeystroke(cp: u21) ?prism.Keystroke {
    return prism.Keystroke.fromTyped(cp);
}

/// What the pump does with a key message aimed at a focused native child: a Ctrl+C is offered to the child's
/// control through `ctx.listKey(ks) bool` (false when the child is not a list or its `on_keystroke` declines); a
/// taken chord is swallowed whole, so the OS control never sees it. Everything else passes.
pub fn dispatchChildChord(ctx: anytype, msg: u32, wparam: usize, mods: prism.Mods) Outcome {
    const ks = listCopyChord(msg, wparam, mods) orelse return .pass;
    return if (ctx.listKey(ks)) .swallow else .pass;
}

/// The access key a `WM_SYSKEYDOWN` virtual-key code names: 'a'..'z' for VK_A..VK_Z, '0'..'9' for the top-row digits; null for
/// any other key. The VK is the layout's character (Windows maps it), so AZERTY's A is `a`; numpad digits are not access keys.
pub fn mnemonicChar(vk: usize) ?u8 {
    return switch (vk) {
        0x41...0x5A => @as(u8, @intCast(vk)) - 'A' + 'a',
        0x30...0x39 => @intCast(vk),
        else => null,
    };
}

/// The Alt chord an access key `ch` ('a'..'z', '0'..'9') is, as the ring's focused control sees it first (router step 2a).
pub fn mnemonicChord(ch: u8) ?prism.Keystroke {
    const base: Key = switch (ch) {
        'a'...'z' => .a,
        '0'...'9' => .digit0,
        else => return null,
    };
    const first: u8 = if (ch >= 'a') 'a' else '0';
    const key: Key = @fromBackingInt(@intCast(@backingInt(base) + (ch - first)));
    return prism.Keystroke.with(key, .{ .alt = true });
}

/// What the pump does with an Alt+letter/digit: offered through `ctx.mnemonic(ch) bool` BEFORE the
/// system's own handling. Only a `WM_SYSKEYDOWN` of an access-key VK with Alt and no Ctrl (Ctrl+Alt is AltGr on many layouts, which types
/// text); a chord the context declines (the menu bar owns the letter, nothing matches) passes to the system untouched.
pub fn dispatchMnemonic(ctx: anytype, msg: u32, wparam: usize, mods: prism.Mods) Outcome {
    if (msg != w32.WM_SYSKEYDOWN or !mods.alt or mods.ctrl) return .pass;
    const ch = mnemonicChar(wparam) orelse return .pass;
    return if (ctx.mnemonic(ch)) .swallow else .pass;
}

/// The 36 access keys (a-z, 0-9) the menu bar owns: filled when a bar is set from its top-level labels only, so the bar wins a letter
/// a control also marks. A leaf's letter is the menu loop's while its popup is open (native Windows) and claims nothing window-wide.
pub const MenuMnemonics = struct {
    bits: u64 = 0,

    fn bit(ch: u8) ?u6 {
        return switch (ch) {
            'a'...'z' => @intCast(ch - 'a'),
            '0'...'9' => @intCast(26 + ch - '0'),
            else => null,
        };
    }
    pub fn add(self: *MenuMnemonics, label: []const u8) void {
        const ch = prism.mnemonic.mnemonicOf(label) orelse return;
        if (bit(ch)) |b| self.bits |= @as(u64, 1) << b;
    }
    pub fn has(self: MenuMnemonics, ch: u8) bool {
        const b = bit(ch) orelse return false;
        return self.bits & (@as(u64, 1) << b) != 0;
    }
    pub fn clear(self: *MenuMnemonics) void {
        self.bits = 0;
    }
};

pub fn edge(d: Decoded, mods: prism.Mods) KeyEdge {
    return .{ .key = d.key, .action = d.action, .mods = mods };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "keyFromScancode: known scancodes map to their keys, plain and extended apart" {
    try testing.expectEqual(@as(?Key, .a), keyFromScancode(0x1E, false));
    try testing.expectEqual(@as(?Key, .escape), keyFromScancode(0x01, false));
    try testing.expectEqual(@as(?Key, .digit0), keyFromScancode(0x0B, false));
    try testing.expectEqual(@as(?Key, .enter), keyFromScancode(0x1C, false));
    try testing.expectEqual(@as(?Key, .numpad_enter), keyFromScancode(0x1C, true));
    try testing.expectEqual(@as(?Key, .numpad8), keyFromScancode(0x48, false));
    try testing.expectEqual(@as(?Key, .arrow_up), keyFromScancode(0x48, true));
    try testing.expectEqual(@as(?Key, .arrow_left), keyFromScancode(0x4B, true));
    try testing.expectEqual(@as(?Key, .arrow_right), keyFromScancode(0x4D, true));
    try testing.expectEqual(@as(?Key, .arrow_down), keyFromScancode(0x50, true));
    try testing.expectEqual(@as(?Key, .control_left), keyFromScancode(0x1D, false));
    try testing.expectEqual(@as(?Key, .control_right), keyFromScancode(0x1D, true));
    try testing.expectEqual(@as(?Key, .context_menu), keyFromScancode(0x5D, true));
    try testing.expectEqual(@as(?Key, .intl_ro), keyFromScancode(0x73, false)); // the JIS / ABNT2 key left of right Shift
}

test "keyFromScancode: an unassigned scancode, a fake Shift, or a key prism has none for is null" {
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x00, false));
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x5F, false)); // unassigned
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x2A, true)); // the fake shift around Shift+Home
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x36, true));
    try testing.expect(input.isFakeShift(0x2A, true) and !input.isFakeShift(0x2A, false));
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x1E, true)); // 'A' has no E0 form
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x45, false)); // Pause: wgz names it, prism does not
    try testing.expectEqual(@as(?Key, null), keyFromScancode(0x7D, false)); // the JIS yen key
}

test "keyFromScancode: every Key is reachable from exactly one scancode" {
    var seen: [Key.count]u8 = @splat(0);
    for ([2]bool{ false, true }) |extended| for (0..256) |sc| {
        if (keyFromScancode(@intCast(sc), extended)) |key| seen[@backingInt(key)] += 1;
    };
    for (seen) |n| try testing.expectEqual(@as(u8, 1), n);
}

test "lParam fields come from wgz: bits 16-23 the code, bit 24 the extended flag, bit 30 the repeat" {
    try testing.expectEqual(@as(u8, 0x1E), input.scanFromLParam(0x001E_0001));
    try testing.expect(!input.extendedFromLParam(0x001E_0001));
    try testing.expectEqual(@as(u8, 0x48), input.scanFromLParam(0x0148_0001));
    try testing.expect(input.extendedFromLParam(0x0148_0001));
    // Repeat count, previous-state and transition bits do not leak into the code.
    try testing.expectEqual(@as(u8, 0x1E), input.scanFromLParam(@as(isize, @bitCast(@as(usize, 0xC01E_FFFF)))));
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
    // Numpad Enter vs Enter, an extended arrow, IntlRo, and the fake Shift (E0 2A) all through the lParam.
    try testing.expectEqual(Decoded{ .key = .enter, .action = .down }, decode(true, 0x001C_0001).?);
    try testing.expectEqual(Decoded{ .key = .numpad_enter, .action = .down }, decode(true, 0x011C_0001).?);
    try testing.expectEqual(Decoded{ .key = .arrow_up, .action = .repeat }, decode(true, 0x4148_0001).?);
    try testing.expectEqual(Decoded{ .key = .intl_ro, .action = .down }, decode(true, 0x0073_0001).?);
    try testing.expectEqual(@as(?Decoded, null), decode(true, 0x012A_0001));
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

const FakeCtx = struct {
    consume_edge: bool = false,
    page_ok: bool = true,
    edges: u32 = 0,
    ups: u32 = 0,
    pages: u32 = 0,
    order: [4]u8 = .{ 0, 0, 0, 0 },
    n: usize = 0,

    fn edge(self: *FakeCtx, is_down: bool, _: isize) bool {
        self.edges += 1;
        if (!is_down) self.ups += 1;
        self.order[self.n] = 'e';
        self.n += 1;
        return self.consume_edge;
    }

    fn pageLog(self: *FakeCtx, _: bool) bool {
        self.pages += 1;
        self.order[self.n] = 'p';
        self.n += 1;
        return self.page_ok;
    }
};

test "edgeOf: WM_SYSKEYUP is an up edge (a key released under Alt); WM_SYSKEYDOWN is the system's, not routed" {
    try testing.expectEqual(@as(?bool, true), edgeOf(w32.WM_KEYDOWN));
    try testing.expectEqual(@as(?bool, false), edgeOf(w32.WM_KEYUP));
    try testing.expectEqual(@as(?bool, false), edgeOf(w32.WM_SYSKEYUP));
    try testing.expectEqual(@as(?bool, null), edgeOf(w32.WM_SYSKEYDOWN));
    try testing.expectEqual(@as(?bool, null), edgeOf(0x0102)); // WM_CHAR
}

test "dispatch: a WM_SYSKEYUP reaches the edge router as an up, and is swallowed only when a consumer took it" {
    var c = FakeCtx{};
    try testing.expectEqual(Outcome.pass, dispatch(&c, w32.WM_SYSKEYUP, 0x41, 0x001E_0001, true));
    try testing.expectEqual(@as(u32, 1), c.ups); // delivered as an up
    c.consume_edge = true;
    try testing.expectEqual(Outcome.swallow, dispatch(&c, w32.WM_SYSKEYUP, 0x41, 0x001E_0001, true));
    // The opposite: an Alt chord's DOWN never reaches the router, so the system keeps it.
    var d = FakeCtx{ .consume_edge = true };
    try testing.expectEqual(Outcome.pass, dispatch(&d, w32.WM_SYSKEYDOWN, 0x41, 0x001E_0001, true));
    try testing.expectEqual(@as(u32, 0), d.edges);
    // A key aimed at a native child (not the top-level window) is not routed either.
    try testing.expectEqual(Outcome.pass, dispatch(&d, w32.WM_KEYUP, 0x41, 0x001E_0001, false));
    try testing.expectEqual(@as(u32, 0), d.edges);
}

test "dispatch: PgUp/PgDn go to the key-edge consumer FIRST; only an unconsumed one pages the log" {
    var taken = FakeCtx{ .consume_edge = true };
    try testing.expectEqual(Outcome.swallow, dispatch(&taken, w32.WM_KEYDOWN, w32.VK_NEXT, 0x0151_0001, true));
    try testing.expectEqual(@as(u32, 1), taken.edges);
    try testing.expectEqual(@as(u32, 0), taken.pages); // the consumed edge won; the log did not page
    var free = FakeCtx{};
    try testing.expectEqual(Outcome.swallow, dispatch(&free, w32.WM_KEYDOWN, w32.VK_PRIOR, 0x0149_0001, true));
    try testing.expectEqualSlices(u8, "ep", free.order[0..2]); // edge asked first, then the log
    try testing.expectEqual(@as(u32, 1), free.pages);
    // No log to page: the key passes on (translated, dispatched) as before.
    var nolog = FakeCtx{ .page_ok = false };
    try testing.expectEqual(Outcome.pass, dispatch(&nolog, w32.WM_KEYDOWN, w32.VK_NEXT, 0x0151_0001, true));
    // Aimed at a focused textarea (not the top level): no edge, just the log paging.
    var ta = FakeCtx{};
    try testing.expectEqual(Outcome.swallow, dispatch(&ta, w32.WM_KEYDOWN, w32.VK_NEXT, 0x0151_0001, false));
    try testing.expectEqual(@as(u32, 0), ta.edges);
    try testing.expectEqual(@as(u32, 1), ta.pages);
}

test "listCopyChord: an unmodified Ctrl+C key-down is the chord Ctrl+C; every other chord and message is not" {
    const ctrl = prism.Mods{ .ctrl = true };
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.c, .{ .ctrl = true })), listCopyChord(w32.WM_KEYDOWN, w32.VK_C, ctrl));
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYDOWN, w32.VK_C, .{})); // plain C types a letter
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYDOWN, w32.VK_C, .{ .ctrl = true, .shift = true }));
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYDOWN, w32.VK_C, .{ .ctrl = true, .alt = true })); // AltGr reads as Ctrl+Alt
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYDOWN, 0x41, ctrl)); // Ctrl+A stays the OS's
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYUP, w32.VK_C, ctrl));
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_SYSKEYDOWN, w32.VK_C, ctrl));
    // Ctrl+Insert is the same copy.
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.insert, .{ .ctrl = true })), listCopyChord(w32.WM_KEYDOWN, w32.VK_INSERT, ctrl));
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYDOWN, w32.VK_INSERT, .{})); // plain Insert is the OS's
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYDOWN, w32.VK_INSERT, .{ .ctrl = true, .shift = true })); // Shift+Ctrl+Insert
    try testing.expectEqual(@as(?prism.Keystroke, null), listCopyChord(w32.WM_KEYUP, w32.VK_INSERT, ctrl));
}

const ListFake = struct {
    takes: bool,
    got: ?prism.Keystroke = null,
    fn listKey(self: *ListFake, ks: prism.Keystroke) bool {
        self.got = ks;
        return self.takes;
    }
};

test "dispatchChildChord: Ctrl+C taken by the list is swallowed; declined, or any other key, passes untouched" {
    const ctrl = prism.Mods{ .ctrl = true };
    var taken = ListFake{ .takes = true };
    try testing.expectEqual(Outcome.swallow, dispatchChildChord(&taken, w32.WM_KEYDOWN, w32.VK_C, ctrl));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.c, .{ .ctrl = true })), taken.got);
    var declined = ListFake{ .takes = false };
    try testing.expectEqual(Outcome.pass, dispatchChildChord(&declined, w32.WM_KEYDOWN, w32.VK_C, ctrl));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.c, .{ .ctrl = true })), declined.got); // it was offered
    var other = ListFake{ .takes = true };
    try testing.expectEqual(Outcome.pass, dispatchChildChord(&other, w32.WM_KEYDOWN, w32.VK_C, .{}));
    try testing.expectEqual(Outcome.pass, dispatchChildChord(&other, w32.WM_KEYUP, w32.VK_C, ctrl));
    try testing.expectEqual(@as(?prism.Keystroke, null), other.got); // never offered
}

test "WM_CHAR code points become keystrokes: a control code is its chord, text is text, a Private Use scalar is never an arrow" {
    const K = prism.Keystroke;
    try testing.expectEqual(@as(?K, K.key(.enter)), charKeystroke(0x0D));
    try testing.expectEqual(@as(?K, K.key(.tab)), charKeystroke(0x09));
    try testing.expectEqual(@as(?K, K.key(.backspace)), charKeystroke(0x08));
    try testing.expectEqual(@as(?K, K.key(.escape)), charKeystroke(0x1B));
    try testing.expectEqual(@as(?K, K.with(.c, .{ .ctrl = true })), charKeystroke(0x03));
    try testing.expectEqual(@as(?K, K.char('a')), charKeystroke('a'));
    try testing.expectEqual(@as(?K, K.char(0xF003)), charKeystroke(0xF003));
    try testing.expect(!charKeystroke(0xF003).?.isArrow());
    try testing.expectEqual(@as(?K, null), charKeystroke(0x85));
}

test "arrowKey: the four arrow VKs, nothing else" {
    try testing.expectEqual(@as(?Key, .arrow_up), arrowKey(w32.VK_UP));
    try testing.expectEqual(@as(?Key, .arrow_down), arrowKey(w32.VK_DOWN));
    try testing.expectEqual(@as(?Key, .arrow_left), arrowKey(w32.VK_LEFT));
    try testing.expectEqual(@as(?Key, .arrow_right), arrowKey(w32.VK_RIGHT));
    try testing.expectEqual(@as(?Key, null), arrowKey(w32.VK_HOME));
    try testing.expectEqual(@as(?Key, null), arrowKey(0x41));
}

test "navKeystroke: arrows, Home, End and Delete carry the live modifiers; other VKs are none" {
    const shift: prism.Mods = .{ .shift = true };
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.arrow_left, shift)), navKeystroke(w32.VK_LEFT, shift));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.home, .{ .ctrl = true, .shift = true })), navKeystroke(w32.VK_HOME, .{ .ctrl = true, .shift = true }));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.key(.end)), navKeystroke(w32.VK_END, .{}));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.key(.delete)), navKeystroke(w32.VK_DELETE, .{}));
    try testing.expectEqual(@as(?prism.Keystroke, null), navKeystroke(w32.VK_RETURN, .{}));
}

test "mnemonicChar: letters and top-row digits are access keys, lowercased; everything else is not" {
    try testing.expectEqual(@as(?u8, 'a'), mnemonicChar(0x41));
    try testing.expectEqual(@as(?u8, 'z'), mnemonicChar(0x5A));
    try testing.expectEqual(@as(?u8, '0'), mnemonicChar(0x30));
    try testing.expectEqual(@as(?u8, '9'), mnemonicChar(0x39));
    try testing.expectEqual(@as(?u8, null), mnemonicChar(0x40)); // '@' sits below A
    try testing.expectEqual(@as(?u8, null), mnemonicChar(0x5B)); // VK_LWIN above Z
    try testing.expectEqual(@as(?u8, null), mnemonicChar(0x60)); // VK_NUMPAD0
    try testing.expectEqual(@as(?u8, null), mnemonicChar(w32.VK_MENU));
    try testing.expectEqual(@as(?u8, null), mnemonicChar(w32.VK_RETURN));
}

const MnemonicProbe = struct {
    takes: bool,
    got: ?u8 = null,
    pub fn mnemonic(p: *MnemonicProbe, ch: u8) bool {
        p.got = ch;
        return p.takes;
    }
};

test "dispatchMnemonic: an Alt+letter the context takes is swallowed; one it declines passes" {
    var yes = MnemonicProbe{ .takes = true };
    try testing.expectEqual(Outcome.swallow, dispatchMnemonic(&yes, w32.WM_SYSKEYDOWN, 0x53, .{ .alt = true }));
    try testing.expectEqual(@as(?u8, 's'), yes.got);
    var no = MnemonicProbe{ .takes = false };
    try testing.expectEqual(Outcome.pass, dispatchMnemonic(&no, w32.WM_SYSKEYDOWN, 0x53, .{ .alt = true }));
    try testing.expectEqual(@as(?u8, 's'), no.got); // it was offered
}

test "dispatchMnemonic: only WM_SYSKEYDOWN of an access key with Alt and no Ctrl is offered" {
    var p = MnemonicProbe{ .takes = true };
    try testing.expectEqual(Outcome.pass, dispatchMnemonic(&p, w32.WM_KEYDOWN, 0x53, .{ .alt = true }));
    try testing.expectEqual(Outcome.pass, dispatchMnemonic(&p, w32.WM_SYSKEYUP, 0x53, .{ .alt = true }));
    try testing.expectEqual(Outcome.pass, dispatchMnemonic(&p, w32.WM_SYSKEYDOWN, 0x53, .{}));
    try testing.expectEqual(Outcome.pass, dispatchMnemonic(&p, w32.WM_SYSKEYDOWN, 0x53, .{ .alt = true, .ctrl = true })); // AltGr
    try testing.expectEqual(Outcome.pass, dispatchMnemonic(&p, w32.WM_SYSKEYDOWN, w32.VK_RETURN, .{ .alt = true })); // Alt+Enter
    try testing.expectEqual(@as(?u8, null), p.got); // none of them reached the context
    try testing.expectEqual(Outcome.swallow, dispatchMnemonic(&p, w32.WM_SYSKEYDOWN, 0x53, .{ .alt = true, .shift = true }));
}

test "MenuMnemonics: the bar's top-level letters are the menu's; the rest are not" {
    var set = MenuMnemonics{};
    try testing.expect(!set.has('f'));
    set.add("&File");
    set.add("E&xit");
    set.add("No mnemonic");
    set.add("a && b");
    set.add("&9 lives");
    try testing.expect(set.has('f') and set.has('x') and set.has('9'));
    try testing.expect(!set.has('n') and !set.has('a') and !set.has('b'));
    set.clear();
    try testing.expect(!set.has('f'));
    try testing.expect(!set.has('?'));
}

test "mnemonicChord: every access key round-trips through the router's chordChar; others have none" {
    var ch: u8 = 'a';
    while (ch <= 'z') : (ch += 1) try testing.expectEqual(@as(?u8, ch), prism.mnemonic_router.chordChar(mnemonicChord(ch).?));
    ch = '0';
    while (ch <= '9') : (ch += 1) try testing.expectEqual(@as(?u8, ch), prism.mnemonic_router.chordChar(mnemonicChord(ch).?));
    try testing.expectEqual(@as(?prism.Keystroke, null), mnemonicChord('-'));
}
