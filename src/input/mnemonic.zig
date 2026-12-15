//! The access-key router: an Alt chord that matches a visible control's mnemonic acts on that control. Run by
//! `routeLoopKey` (step 2a) and `prism_tree_key` after the focused control has had its own chance at the chord.
//! A mnemonic moves focus through `FocusRing.focus` (via `Host.focus`), never by writing `focused`.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Keystroke = @import("key.zig").Keystroke;
const Key = @import("key.zig").Key;
const FocusRing = @import("focus.zig").FocusRing;

/// 'a'..'z' / '0'..'9' for a chord of that key with Alt (Shift allowed), no Ctrl, no Meta; else null.
pub fn chordChar(ks: Keystroke) ?u8 {
    if (ks != .chord) return null;
    const m = ks.chord.mods;
    if (!m.alt or m.ctrl or m.meta) return null;
    const k = @backingInt(ks.chord.key);
    const a = @backingInt(Key.a);
    const z = @backingInt(Key.z);
    const d0 = @backingInt(Key.digit0);
    const d9 = @backingInt(Key.digit9);
    if (k >= a and k <= z) return 'a' + @as(u8, @intCast(k - a));
    if (k >= d0 and k <= d9) return '0' + @as(u8, @intCast(k - d0));
    return null;
}

/// How a host moves and reads keyboard focus. The defaults use the ring.
pub const Host = struct {
    ctx: ?*anyopaque = null,
    /// Move keyboard focus to `c`; false when it cannot take it. null: `ring.focus(c)`.
    focus: ?*const fn (ctx: ?*anyopaque, c: *Control) bool = null,
    /// The control holding keyboard focus. null: `ring.focused()`.
    focused: ?*const fn (ctx: ?*anyopaque) ?*Control = null,
};

/// The topmost ancestor (`parent` chain) of the ring's focused control: the window or overlay tree the keyboard is in.
pub fn scopeRoot(ring: *const FocusRing) ?*Control {
    var c = ring.focused() orelse return null;
    while (c.parent) |p| c = p;
    return c;
}

pub const max_matches = 16;

const Walk = struct {
    ring: *FocusRing,
    host: Host,
    ch: u8,
    matches: [max_matches]*Control = undefined,
    n: usize = 0,

    fn focus(self: *Walk, c: *Control) bool {
        if (self.host.focus) |f| return f(self.host.ctx, c);
        return self.ring.focus(c);
    }
    fn collect(self: *Walk, c: *Control) void {
        if (c.mnemonicChar() == self.ch and self.n < max_matches) {
            self.matches[self.n] = c;
            self.n += 1;
        }
        for (c.vtable.children(c)) |k| self.collect(k);
    }
    /// The first control after `after` in the pre-order walk of `c` that takes focus (its group's stop, when it is in one).
    fn focusAfter(self: *Walk, c: *Control, after: *Control, seen: *bool) bool {
        if (seen.*) {
            // A radio group's caption lands where Tab would: the group's stop, not the first member.
            if (self.focus(self.ring.stopOf(c) orelse c)) return true;
        } else if (c == after) seen.* = true;
        for (c.vtable.children(c)) |k| if (self.focusAfter(k, after, seen)) return true;
        return false;
    }
    /// What `focusAfter` would land on, without moving focus (ring members only).
    fn targetAfter(self: *Walk, c: *Control, after: *Control, seen: *bool) ?*Control {
        if (seen.*) {
            if (self.ring.stopOf(c)) |t| return t;
        } else if (c == after) seen.* = true;
        for (c.vtable.children(c)) |k| if (self.targetAfter(k, after, seen)) |t| return t;
        return null;
    }
    /// The ring member a match stands for in the cycle: itself or its nearest ring-member ancestor (`.activate`), the
    /// stop `focusAfter` reaches (`.focus_next`).
    fn target(self: *Walk, root: *Control, m: *Control) ?*Control {
        switch (m.vtable.on_mnemonic) {
            .focus_next => {
                var seen = false;
                return self.targetAfter(root, m, &seen);
            },
            .activate => {
                var t: ?*Control = m;
                while (t) |x| : (t = x.parent) if (self.ring.stopOf(x)) |s| return s;
                return null;
            },
        }
    }
    /// Move focus as a match's single-match path does, without running its function.
    fn land(self: *Walk, root: *Control, m: *Control) bool {
        switch (m.vtable.on_mnemonic) {
            .focus_next => {
                var seen = false;
                return self.focusAfter(root, m, &seen);
            },
            .activate => {
                var t: ?*Control = m;
                while (t) |x| : (t = x.parent) if (self.focus(x)) return true;
                return false;
            },
        }
    }
};

/// Act on the control whose access key is `ch` (an ASCII-lowercase letter or digit) under `root`, walking
/// `children()` pre-order. One match acts: `.activate` focuses it (or its nearest focusable ancestor) then runs its
/// function, `.focus_next` focuses the next control that takes focus. Several matches cycle focus to the one
/// after the focused control (wrapping) and activate nothing; a `.focus_next` match stands for the control it would
/// focus, an `.activate` one for the nearest ancestor that takes focus, and one that cannot land is skipped. A control not reachable through `children()` (an
/// unselected tab page) does not match. True when the chord was used.
pub fn route(root: *Control, ring: *FocusRing, ch: u8, host: Host) bool {
    var w = Walk{ .ring = ring, .host = host, .ch = ch };
    w.collect(root);
    if (w.n == 0) return false;
    if (w.n == 1) {
        const c = w.matches[0];
        switch (c.vtable.on_mnemonic) {
            .focus_next => {
                var seen = false;
                return w.focusAfter(root, c, &seen);
            },
            .activate => |f| {
                var t: ?*Control = c;
                while (t) |x| : (t = x.parent) if (w.focus(x)) break;
                f(c);
                return true;
            },
        }
    }
    const cur: ?*Control = if (host.focused) |f| f(host.ctx) else ring.focused();
    var start: usize = 0;
    if (cur) |f| for (w.matches[0..w.n], 0..) |m, i| {
        if (m == f or w.target(root, m) == f) start = i + 1;
    };
    var i: usize = 0;
    while (i < w.n) : (i += 1) {
        if (w.land(root, w.matches[(start + i) % w.n])) return true;
    }
    return false;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const Size = core.Size;
const Rect = core.Rect;

/// A probe: a labelled leaf (or container, via `kids`) with a counted activation.
const Probe = struct {
    control: Control,
    text: []const u8,
    kids: []const *Control = &.{},
    acted: u32 = 0,

    const vt = Control.VTable{
        .measure = measure,
        .arrange = arrange,
        .render = render,
        .children = children,
        .label = label,
        .on_mnemonic = .{ .activate = act },
    };
    const cap_vt = Control.VTable{
        .measure = measure,
        .arrange = arrange,
        .render = render,
        .children = children,
        .label = label,
    };
    fn init(text: []const u8, on: bool) Probe {
        return .{ .control = .{ .vtable = &vt, .mnemonics = on, .on_keystroke = keep }, .text = text };
    }
    fn caption(text: []const u8) Probe {
        return .{ .control = .{ .vtable = &cap_vt, .mnemonics = true }, .text = text };
    }
    fn me(c: anytype) *Probe {
        return @fieldParentPtr("control", @constCast(c));
    }
    fn measure(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{};
    }
    fn arrange(_: *Control, _: Rect) void {}
    fn render(_: *const Control, _: *core.Surface) void {}
    fn children(c: *Control) []const *Control {
        return me(c).kids;
    }
    fn label(c: *const Control) []const u8 {
        return me(c).text;
    }
    fn act(c: *Control) void {
        me(c).acted += 1;
    }
    /// A probe's own key use: Alt+x is its, everything else declined.
    fn keep(_: *Control, ks: Keystroke) bool {
        return ks == .chord and ks.chord.mods.alt and ks.chord.key == .x;
    }
};

fn alt(k: Key) Keystroke {
    return Keystroke.with(k, .{ .alt = true });
}

fn wire(p: *Probe, kids: []const *Control) void {
    p.kids = kids;
    for (kids) |k| k.parent = &p.control;
}

test "mnemonic: chordChar reads Alt letters and digits only" {
    try testing.expectEqual(@as(?u8, 's'), chordChar(alt(.s)));
    try testing.expectEqual(@as(?u8, '7'), chordChar(alt(.digit7)));
    try testing.expectEqual(@as(?u8, 's'), chordChar(Keystroke.with(.s, .{ .alt = true, .shift = true })));
    try testing.expectEqual(@as(?u8, null), chordChar(Keystroke.with(.s, .{ .alt = true, .ctrl = true })));
    try testing.expectEqual(@as(?u8, null), chordChar(Keystroke.with(.s, .{ .alt = true, .meta = true })));
    try testing.expectEqual(@as(?u8, null), chordChar(Keystroke.with(.s, .{})));
    try testing.expectEqual(@as(?u8, null), chordChar(alt(.enter)));
    try testing.expectEqual(@as(?u8, null), chordChar(Keystroke.char('s')));
}

test "mnemonic: one match focuses and activates it" {
    var root = Probe.caption("");
    var a = Probe.init("&Save", true);
    var b = Probe.init("&Open", true);
    wire(&root, &.{ &a.control, &b.control });
    var ring = FocusRing.init(&.{ &a.control, &b.control });
    try testing.expect(route(&root.control, &ring, 'o', .{}));
    try testing.expectEqual(&b.control, ring.focused().?);
    try testing.expectEqual(@as(u32, 1), b.acted);
    try testing.expectEqual(@as(u32, 0), a.acted);
}

test "mnemonic: a caption focuses the next ring member, activating nothing" {
    var root = Probe.caption("");
    var cap = Probe.caption("&Name");
    var a = Probe.init("Plain", true);
    var b = Probe.init("Other", true);
    wire(&root, &.{ &a.control, &cap.control, &b.control });
    var ring = FocusRing.init(&.{ &a.control, &b.control });
    try testing.expect(route(&root.control, &ring, 'n', .{}));
    try testing.expectEqual(&b.control, ring.focused().?);
    try testing.expectEqual(@as(u32, 0), b.acted);
}

test "mnemonic: two matches cycle focus and activate neither" {
    var root = Probe.caption("");
    var a = Probe.init("&Save", true);
    var b = Probe.init("S&ave as", true);
    var c = Probe.init("&Save all", true);
    wire(&root, &.{ &a.control, &b.control, &c.control });
    var ring = FocusRing.init(&.{ &a.control, &b.control, &c.control });
    // `b` marks 'a', so 's' matches a and c.
    try testing.expect(route(&root.control, &ring, 's', .{}));
    try testing.expectEqual(&c.control, ring.focused().?);
    try testing.expect(route(&root.control, &ring, 's', .{}));
    try testing.expectEqual(&a.control, ring.focused().?);
    try testing.expectEqual(@as(u32, 0), a.acted + b.acted + c.acted);
}

test "mnemonic: a disabled control, and one with mnemonics off, are skipped" {
    var root = Probe.caption("");
    var a = Probe.init("&Save", true);
    var b = Probe.init("&Save too", true);
    var c = Probe.init("&Sync", false);
    a.control.sem_state.disabled = true;
    wire(&root, &.{ &a.control, &b.control, &c.control });
    var ring = FocusRing.init(&.{ &a.control, &b.control, &c.control });
    try testing.expect(route(&root.control, &ring, 's', .{}));
    try testing.expectEqual(@as(u32, 1), b.acted);
    try testing.expectEqual(@as(u32, 0), a.acted + c.acted);
}

test "mnemonic: no match is false" {
    var root = Probe.caption("");
    var a = Probe.init("&Save", true);
    wire(&root, &.{&a.control});
    var ring = FocusRing.init(&.{&a.control});
    try testing.expect(!route(&root.control, &ring, 'q', .{}));
}

test "mnemonic: a host's focus fn decides what takes focus" {
    var root = Probe.caption("");
    var a = Probe.init("&Save", true);
    wire(&root, &.{&a.control});
    var ring = FocusRing.init(&.{&a.control});
    const H = struct {
        var seen: ?*Control = null;
        fn focus(_: ?*anyopaque, c: *Control) bool {
            seen = c;
            return true;
        }
    };
    try testing.expect(route(&root.control, &ring, 's', .{ .focus = H.focus }));
    try testing.expectEqual(&a.control, H.seen.?);
}

test "routeLoopKey: the focused control's own Alt use wins; an unclaimed chord is declined" {
    const overlay_mod = @import("../render/overlay.zig");
    var root = Probe.caption("");
    var a = Probe.init("&Xray", true); // its own handler keeps Alt+X
    var b = Probe.init("&Save", true);
    wire(&root, &.{ &a.control, &b.control });
    var ring = FocusRing.init(&.{ &a.control, &b.control });
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &ring, alt(.x), false));
    try testing.expectEqual(@as(u32, 0), a.acted); // the focused control kept it
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &ring, alt(.s), false));
    try testing.expectEqual(@as(u32, 1), b.acted);
    try testing.expectEqual(&b.control, ring.focused().?);
    try testing.expectEqual(overlay_mod.LoopKey.declined, overlay_mod.routeLoopKey(null, null, &ring, alt(.q), false));
}

test "routeLoopKey: an open ContextMenu keeps the chord" {
    const overlay_mod = @import("../render/overlay.zig");
    const controls = @import("../controls/controls.zig");
    const ContextMenu = controls.ContextMenu;
    var root = Probe.caption("");
    var b = Probe.init("&Save", true);
    wire(&root, &.{&b.control});
    var ring = FocusRing.init(&.{&b.control});
    const items = [_]controls.context_menu.Item{.{ .menu_item = .{ .label = "Item" } }};
    var cm = ContextMenu.init(&items);
    var layer = overlay_mod.OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 10 };
    try cm.open(&layer, null, 0, 0);
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(&layer, null, &ring, alt(.s), false));
    try testing.expectEqual(@as(u32, 0), b.acted);
}

test "mnemonic: a caption's access key lands on the radio group's stop (the checked one) and selects nothing" {
    const controls = @import("../controls/controls.zig");
    const Signal = @import("../reactivity/reactivity.zig").Signal;
    var sig = Signal(usize).init(1);
    var root = Probe.caption("");
    var cap = controls.TextBlock.init("&Size");
    cap.control.mnemonics = true;
    var r0 = controls.RadioButton.init("S", 0, &sig);
    var r1 = controls.RadioButton.init("M", 1, &sig);
    var r2 = controls.RadioButton.init("L", 2, &sig);
    wire(&root, &.{ &cap.control, &r0.control, &r1.control, &r2.control });
    var ring = FocusRing.init(&.{ &r0.control, &r1.control, &r2.control });
    try testing.expect(route(&root.control, &ring, 's', .{}));
    try testing.expectEqual(&r1.control, ring.focused().?);
    try testing.expectEqual(@as(usize, 1), sig.get());
}

test "mnemonic: a GroupBox caption's Alt+letter over a radio group focuses the checked radio" {
    const controls = @import("../controls/controls.zig");
    const Signal = @import("../reactivity/reactivity.zig").Signal;
    var sig = Signal(usize).init(2);
    var r0 = controls.RadioButton.init("S", 0, &sig);
    var r1 = controls.RadioButton.init("M", 1, &sig);
    var r2 = controls.RadioButton.init("L", 2, &sig);
    const kids = [_]*Control{ &r0.control, &r1.control, &r2.control };
    var sp = controls.StackPanel.init(&kids);
    for (kids) |k| k.parent = &sp.control;
    var gb = controls.GroupBox.init("&Size", &sp.control);
    sp.control.parent = &gb.control;
    var ring = FocusRing.init(&.{ &r0.control, &r1.control, &r2.control });
    try testing.expect(route(&gb.control, &ring, 's', .{}));
    try testing.expectEqual(&r2.control, ring.focused().?);
    try testing.expectEqual(@as(usize, 2), sig.get());
}

test "mnemonic: a caption joins the cycle as its target (Alt+N: New, then the field, then New)" {
    var root = Probe.caption("");
    var cap = Probe.caption("&Name");
    var field = Probe.init("Field", true);
    var new = Probe.init("&New", true);
    wire(&root, &.{ &new.control, &cap.control, &field.control });
    var ring = FocusRing.init(&.{ &new.control, &field.control });
    try testing.expect(route(&root.control, &ring, 'n', .{}));
    try testing.expectEqual(&field.control, ring.focused().?);
    try testing.expect(route(&root.control, &ring, 'n', .{}));
    try testing.expectEqual(&new.control, ring.focused().?);
    try testing.expect(route(&root.control, &ring, 'n', .{}));
    try testing.expectEqual(&field.control, ring.focused().?);
    try testing.expectEqual(@as(u32, 0), new.acted + field.acted);
}

test "mnemonic: a cycle match that cannot take focus lands on its nearest focusable ancestor" {
    var root = Probe.caption("");
    var tabs = Probe.init("Tabs", true);
    var t1 = Probe.init("&Sales", true);
    var t2 = Probe.init("&Support", true);
    wire(&root, &.{&tabs.control});
    wire(&tabs, &.{ &t1.control, &t2.control });
    var ring = FocusRing.init(&.{&tabs.control});
    try testing.expect(route(&root.control, &ring, 's', .{}));
    try testing.expectEqual(&tabs.control, ring.focused().?);
    try testing.expect(route(&root.control, &ring, 's', .{}));
    try testing.expectEqual(&tabs.control, ring.focused().?);
}
