//! Focus + routed input — an explicit tab-order ring (the app declares the order, matching prism's
//! explicit-deps grain). The ring owns the `focused` semantic state (so the visual + the projection
//! agree) and routes a keypress to the focused control's `on_keystroke` handler.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Keystroke = @import("key.zig").Keystroke;
const mnemonic_text = @import("../core/mnemonic.zig");

/// Write `c.focused` and tell the control, on a real transition only.
fn setFocus(c: *Control, on: bool) void {
    const was = c.focused;
    c.focused = on;
    c.invalidate(.visual);
    if (on) noteRoving(c);
    notifyFocus(c, was);
}

/// Tell `c` its focus changed from `was`, if it did. Called only once every flag of a transfer is written,
/// so a handler that moves focus itself (a commit that refocuses) sees a consistent ring.
fn notifyFocus(c: *Control, was: bool) void {
    var p = gain_pending;
    while (p) |g| : (p = g.prev) if (g.c == c) return; // its gain has not been told yet: a loss now would have no gain before it
    if (c.focused != was) if (c.on_focus) |f| f(c, c.focused);
}

/// The controls whose gain a running `transfer` (innermost first) has written but not yet told: a loss handler that refocuses
/// re-enters `transfer`, which must not tell such a control a loss (the outer call then sees its flag back at `was`: nothing).
var gain_pending: ?*const Pending = null;
const Pending = struct { c: *const Control, prev: ?*const Pending };

/// Move the cue from `old` (null: nothing to clear) to `new`: both flags are written before either
/// control is notified (old's loss first, then new's gain).
fn transfer(old: ?*Control, new: *Control) void {
    const was_old = if (old) |o| o.focused else false;
    const was_new = new.focused;
    if (old) |o| {
        o.focused = false;
        o.invalidate(.visual);
    }
    new.focused = true;
    new.invalidate(.visual);
    noteRoving(new);
    var pending = Pending{ .c = new, .prev = gain_pending };
    gain_pending = &pending;
    if (old) |o| notifyFocus(o, was_old);
    gain_pending = pending.prev;
    notifyFocus(new, was_new);
}

pub const FocusRing = struct {
    items: []const *Control,
    idx: usize = 0,

    pub fn init(items: []const *Control) FocusRing {
        if (items.len > 0) setFocus(items[0], true);
        return .{ .items = items };
    }
    /// Re-point the ring at `items`, item 0 focused: the current target (which may be a member of the new
    /// list or not) loses the cue, item 0 gains it, so exactly one control is lit. `init` over controls a
    /// previous ring lit would leave the old cue standing; a host that rebuilds its ring calls this on the
    /// ring it already has.
    pub fn replace(self: *FocusRing, items: []const *Control) void {
        const old = self.focused();
        self.* = .{ .items = items };
        if (items.len > 0) {
            if (old) |o| transfer(o, items[0]) else setFocus(items[0], true);
        } else if (old) |o| setFocus(o, false);
    }
    pub fn focused(self: *const FocusRing) ?*Control {
        return if (self.items.len == 0) null else self.items[self.idx];
    }
    /// Whether the member at `i` is a Tab stop: every control is, except a member of a group (see `Member`) that is
    /// not the group's one stop. A group's stop is its preferred eligible member (the checked radio, the toolbar's
    /// last-focused child), else its first eligible one; an ineligible member (disabled, no key handler) is never one.
    /// Public: a host mirroring the ring (the web projection) reads the same answer the ring's Tab uses.
    pub fn isTabStop(self: *const FocusRing, i: usize) bool {
        const c = self.items[i];
        const m = memberOf(c) orelse return true;
        if (!m.eligible) return false;
        return c == self.stopFor(m).?;
    }
    /// The one stop of `m`'s group: its preferred eligible member, else its first eligible one; null with none eligible.
    fn stopFor(self: *const FocusRing, m: Member) ?*Control {
        var first: ?*Control = null;
        for (self.items) |o| {
            const om = memberOf(o) orelse continue;
            if (om.key != m.key or !om.eligible) continue;
            if (first == null) first = o;
            if (m.isPreferred(o)) return o;
        }
        return first;
    }
    /// The identity of the "one Tab stop, arrows inside" group `c` belongs to (a radio group's shared signal, a roving
    /// container's address), or null for a control in none. Public for the same reason as `isTabStop`.
    pub fn groupKey(c: *const Control) ?*const anyopaque {
        const m = memberOf(c) orelse return null;
        return m.key;
    }
    /// The 1-based position of a radio among the ring members sharing its group key (ring order, the order arrows move;
    /// a disabled member counts) and the size of that set.
    pub const RadioPos = struct { pos: u32, size: u32 };

    /// `items[i]`'s `RadioPos`, or null when it is not a radio group member (a toolbar child is not a radio).
    pub fn radioPosition(self: *const FocusRing, i: usize) ?RadioPos {
        const key = radioKey(self.items[i]) orelse return null;
        var pos: u32 = 0;
        var size: u32 = 0;
        for (self.items, 0..) |o, j| {
            if (radioKey(o) != key) continue;
            size += 1;
            if (j <= i) pos += 1;
        }
        return .{ .pos = pos, .size = size };
    }

    /// The ring member `isTabStop` answers true for in `c`'s group; `c` itself when it is in none. Null when `c` is not a
    /// ring member or its group has no eligible member. What Tab would land on, so an access key can land there too.
    pub fn stopOf(self: *const FocusRing, c: *Control) ?*Control {
        var member = false;
        for (self.items) |o| if (o == c) {
            member = true;
            break;
        };
        if (!member) return null;
        const m = memberOf(c) orelse return c;
        return self.stopFor(m);
    }

    /// The control that names radio group `key` and stands for it: the host of the group.
    /// Members are the ring's radios sharing `key`; the anchor is their lowest common ancestor (a lone member's parent). From
    /// the anchor up, inclusive, the first node with a non-empty projected name decides (name read as the projection adapter
    /// reads it: `vtable.semanticName` else `name`, `&`-stripped when the control is marked). It is the host iff it is a plain
    /// grouping (role `.group`, no actions, not a disclosure, not roving, no native mapping other than a GroupBox's) and
    /// exclusive (every ring member in its subtree belongs to this group). Null otherwise, and for a key that is no radio group.
    pub fn groupHost(self: *const FocusRing, key: *const anyopaque) ?*const Control {
        var anchor: ?*const Control = null;
        var members: usize = 0;
        for (self.items) |o| {
            if (radioKey(o) != key) continue;
            members += 1;
            anchor = if (anchor) |a| commonAncestor(a, o) else o;
        }
        if (members == 0) return null;
        // One member: the anchor is that member (its own ancestor chain starts at the parent). Several: the LCA is a
        // proper ancestor of every member, a member being a leaf.
        var n: ?*const Control = if (members == 1) anchor.?.parent else anchor;
        while (n) |c| : (n = c.parent) {
            if (projectedNameEmpty(c)) continue;
            if (!isPlainGrouping(c)) return null;
            for (self.items) |o| {
                if (!isWithin(o, c)) continue;
                if (radioKey(o) != key) return null;
            }
            return c;
        }
        return null;
    }

    /// The eligible ring member of `m`'s group after (`forward`) or before the focused one, wrapping; or the
    /// first/last when `edge`. Null when there is none other than the focused one.
    fn groupNeighbour(self: *const FocusRing, m: Member, forward: bool, edge: bool) ?usize {
        const n = self.items.len;
        var best: ?usize = null;
        if (edge) {
            for (self.items, 0..) |o, i| {
                const om = memberOf(o) orelse continue;
                if (om.key != m.key or !om.eligible) continue;
                if (forward) best = i else if (best == null) best = i;
            }
            return best;
        }
        const step: usize = if (forward) 1 else n - 1;
        var i = (self.idx + step) % n;
        while (i != self.idx) : (i = (i + step) % n) {
            const om = memberOf(self.items[i]) orelse continue;
            if (om.key == m.key and om.eligible) return i;
        }
        return null;
    }
    /// Move focus by `delta` (+1 next, -1 prev), wrapping, past the members that are not a Tab stop; repaint the
    /// controls losing/gaining focus.
    pub fn move(self: *FocusRing, delta: isize) void {
        if (self.items.len == 0) return;
        const old = self.items[self.idx];
        const n: isize = @intCast(self.items.len);
        const step: isize = if (delta < 0) -1 else 1;
        var ni: isize = @as(isize, @intCast(self.idx)) + delta;
        ni = @mod(ni, n);
        var tries: isize = 0;
        while (tries < n and !self.isTabStop(@intCast(ni))) : (tries += 1) ni = @mod(ni + step, n);
        self.idx = @intCast(ni);
        transfer(old, self.items[self.idx]);
    }
    /// Focus `c` if it is a ring member (repainting the control losing and the one gaining the cue).
    /// False, and nothing changed, when it is not a member.
    pub fn focus(self: *FocusRing, c: *Control) bool {
        for (self.items, 0..) |it, i| {
            if (it != c) continue;
            const old: ?*Control = if (i != self.idx and self.idx < self.items.len) self.items[self.idx] else null;
            self.idx = i;
            transfer(old, c);
            return true;
        }
        return false;
    }
    /// Clear the focus cue on the current item — the step BEFORE an external rebuild replaces the
    /// ring's controls (a page switch, a scene rebuild). Without it the old item keeps a stale
    /// `focused` flag into the next projection/paint. (The unlight/relight pair replaces the
    /// hand-rolled ritual every host re-derived around control re-inits.)
    pub fn unlight(self: *const FocusRing) void {
        if (self.focused()) |f| setFocus(f, false);
    }
    /// Re-assert the focus cue on the current item — the step AFTER an external control re-init
    /// cleared `focused` (a rebuild re-initializes controls with default state; the ring's
    /// index survives, the flag does not).
    pub fn relight(self: *const FocusRing) void {
        if (self.focused()) |f| setFocus(f, true);
    }
    /// Route a keystroke: Tab and
    /// Shift+Tab cycle focus; anything else goes to the focused control's handler. A focused control that
    /// `wants_tab` is offered Tab first and keeps it iff its handler consumes it (a Repl's completion:
    /// otherwise unreachable in any run loop, 01M28T85G RISK 14). Text is never routing. Returns true if
    /// the keystroke was consumed.
    pub fn handleKey(self: *FocusRing, ks: Keystroke) bool {
        if (ks == .chord and ks.chord.key == .tab) {
            if (ks.chord.mods.shift) {
                if (self.items.len == 0) return false;
                self.move(-1);
                return true;
            }
            if (self.focused()) |f| {
                if (f.wants_tab and f.keystroke(ks)) return true;
            }
            if (self.items.len == 0) return false; // nothing to move focus TO => not consumed
            self.move(1);
            return true;
        }
        const f = self.focused() orelse return false;
        if (f.keystroke(ks)) return true;
        // Home / End inside a roving group (a toolbar): its first / last eligible child, when the child declined them.
        if (ks == .chord and (ks.chord.key == .home or ks.chord.key == .end) and @as(u8, @bitCast(ks.chord.mods)) == 0) {
            if (memberOf(f)) |m| if (m.home_end) if (self.groupNeighbour(m, ks.chord.key == .end, true)) |i| {
                _ = self.focus(self.items[i]);
                return true;
            };
        }
        return false;
    }

    /// Route an arrow (a chord whose key is Up, Down, Left or Right). An arrow NEVER moves focus between
    /// controls (Tab and Shift+Tab do): it is for interaction inside the focused control. The focused control is
    /// offered it first and what it returns is the claim; a text control that accepts text keeps it when
    /// declined (Left/Right always, Up/Down when `text_multiline` answers true: a caret at its edge stays in its
    /// field); a radio of a group the ring holds moves to the previous (Up/Left) or next (Down/Right) radio of the
    /// group, wrapping, and selects it. Otherwise it is NOT consumed (false): the host may use it (a browser
    /// scrolls, a terminal app's own hook sees it). Anything else is not an arrow and is not consumed.
    pub fn handleArrow(self: *FocusRing, ks: Keystroke) bool {
        if (!ks.isArrow()) return false;
        const k = ks.chord.key;
        const horizontal = k == .arrow_left or k == .arrow_right;
        const f = self.focused() orelse return false;
        if (f.keystroke(ks)) return true;
        if (f.acceptsText()) {
            const multiline = if (f.vtable.text_multiline) |m| m(f) else false;
            if (horizontal or multiline) return true;
        }
        if (memberOf(f)) |m| if (horizontal or !m.horizontal_only) {
            if (self.groupNeighbour(m, k == .arrow_down or k == .arrow_right, false)) |i| {
                _ = self.focus(self.items[i]);
                if (m.select_on_move) m.select(self.items[i]);
                return true;
            }
        };
        return false;
    }
};

/// The roving container (a ToolBar) `c` is a direct child of, if any.
fn rovingOf(c: *const Control) ?*Control {
    const p = c.parent orelse return null;
    return if (p.vtable.roving != null) p else null;
}

fn noteRoving(c: *Control) void {
    if (rovingOf(c)) |p| _ = p.vtable.roving.?(p, c);
}

/// What a ring member answers when it belongs to a "one Tab stop, arrows inside" group: a radio group
/// (`VTable.radioGroup`) or a roving container's children (`VTable.roving`). The ring's `isTabStop`, `move` and
/// `handleArrow` read only this, so both group kinds share one code path.
const Member = struct {
    /// Identity of the group (the shared signal, the container).
    key: *const anyopaque,
    /// How the group picks its one stop: the checked member, or the last-focused one.
    policy: enum { checked, last_focused },
    /// The group's own state for the `last_focused` policy (the container's current child).
    current: ?*const Control = null,
    /// Arrows move on both axes (radios) or only Left/Right (toolbar).
    horizontal_only: bool,
    /// Moving by arrow also selects the new member.
    select_on_move: bool,
    /// Home/End jump to the first/last eligible member.
    home_end: bool,
    /// Takes keys and is not disabled.
    eligible: bool,

    fn isPreferred(m: Member, o: *const Control) bool {
        return switch (m.policy) {
            .checked => if (o.vtable.semChecked) |f| f(o) else false,
            .last_focused => o == m.current,
        };
    }

    /// Select `o` through its own `VTable.radioSelect` (a radio's cap-checked toggle), if it has one.
    fn select(_: Member, o: *Control) void {
        if (o.vtable.radioSelect) |f| f(o);
    }
};

fn memberOf(c: *const Control) ?Member {
    const eligible = c.takesKeys() and !c.sem_state.disabled;
    if (c.vtable.radioGroup) |f| {
        if (f(c)) |g| return .{ .key = g, .policy = .checked, .horizontal_only = false, .select_on_move = true, .home_end = false, .eligible = eligible };
    }
    if (rovingOf(c)) |p| return .{
        .key = p,
        .policy = .last_focused,
        .current = p.vtable.roving.?(p, null),
        .horizontal_only = true,
        .select_on_move = false,
        .home_end = true,
        .eligible = eligible,
    };
    return null;
}

/// The shared signal of a radio group `c` is a member of, or null (a toolbar child and a non-member answer null).
fn radioKey(c: *const Control) ?*const anyopaque {
    const m = memberOf(c) orelse return null;
    return if (m.policy == .checked) m.key else null;
}

fn depthOf(c: *const Control) usize {
    var d: usize = 0;
    var n = c;
    while (n.parent) |p| : (n = p) d += 1;
    return d;
}

/// The lowest control that is `a` or `b` or an ancestor of both (a tree's root when they share none: `a`'s root).
fn commonAncestor(a: *const Control, b: *const Control) *const Control {
    var x = a;
    var y = b;
    var dx = depthOf(x);
    var dy = depthOf(y);
    while (dx > dy) : (dx -= 1) x = x.parent.?;
    while (dy > dx) : (dy -= 1) y = y.parent.?;
    while (x != y) {
        x = x.parent orelse return a;
        y = y.parent orelse return a;
    }
    return x;
}

/// `c` is `root` or lies beneath it (`parent` chain).
fn isWithin(c: *const Control, root: *const Control) bool {
    var n: ?*const Control = c;
    while (n) |x| : (n = x.parent) if (x == root) return true;
    return false;
}

/// Whether the control's projected name is empty, read as the projection adapter reads it.
fn projectedNameEmpty(c: *const Control) bool {
    const raw: []const u8 = if (c.vtable.semanticName) |sn| sn(c) else c.name;
    if (mnemonic_text.Spans.applies(raw, c.mnemonics)) return mnemonic_text.strippedLen(raw) == 0;
    return raw.len == 0;
}

/// A plain grouping may stand for a radio group: a `.group` with no actions, not a disclosure, not a roving container, and
/// either no native mapping (a layout panel) or the GroupBox's own `.group` widget kind.
fn isPlainGrouping(c: *const Control) bool {
    if (c.role != .group or c.actions.len != 0 or c.sem_state.expanded != null or c.vtable.roving != null) return false;
    return switch (c.vtable.native) {
        .none => true,
        .owner_draw => false,
        .widget => c.nativeWidget().?.kind() == .group,
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../controls/controls.zig").TextBlock;

var test_key_hits: u32 = 0;
fn testKeyHandler(_: *Control, _: Keystroke) bool {
    test_key_hits += 1;
    return true;
}

test "FocusRing: tab cycles focus + routes other keys to the focused control" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_keystroke = testKeyHandler;
    b.control.on_keystroke = testKeyHandler;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
    test_key_hits = 0;
    try testing.expect(ring.handleKey(Keystroke.char('x'))); // routed to the focused control (a)
    try testing.expectEqual(@as(u32, 1), test_key_hits);
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // Tab → focus moves to b
    try testing.expect(!a.control.focused);
    try testing.expect(b.control.focused);
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .shift = true }))); // Shift-Tab → back to a (wraps)
    try testing.expect(a.control.focused);
}

test "FocusRing.focus: a member takes focus, a non-member changes nothing" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var out = TextBlock.init("out");
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(ring.focus(&b.control));
    try testing.expect(b.control.focused and !a.control.focused);
    try testing.expect(ring.focused().? == &b.control);
    try testing.expect(!ring.focus(&out.control));
    try testing.expect(ring.focused().? == &b.control and b.control.focused and !out.control.focused);
}

test "FocusRing: Tab/Shift-Tab on an EMPTY ring is NOT consumed (nothing to move focus to)" {
    var ring = FocusRing.init(&.{});
    try testing.expect(!ring.handleKey(Keystroke.key(.tab)));
    try testing.expect(!ring.handleKey(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expect(!ring.handleKey(Keystroke.char('x'))); // no focused control either
}

var tab_takes: bool = false;
fn tabHandler(_: *Control, ks: Keystroke) bool {
    return ks == .chord and ks.chord.key == .tab and tab_takes;
}

test "FocusRing: a focused control that wants_tab gets Tab first; declining it lets focus move" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_keystroke = tabHandler;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    tab_takes = true;
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // not opted in: the ring cycles regardless
    try testing.expect(b.control.focused);
    ring.move(-1);
    a.control.wants_tab = true;
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // opted in and consumed: focus stays
    try testing.expect(a.control.focused);
    tab_takes = false;
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // opted in but declined: focus moves on
    try testing.expect(b.control.focused);
}

test "FocusRing.replace: the old target is unlit and item 0 lit, over reused or new controls, exactly one lit" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    const first = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&first);
    ring.move(1); // b is the target
    try testing.expect(b.control.focused);
    // A ring over reused controls: b (the target) is not in the list, a is.
    const second = [_]*Control{ &c.control, &a.control };
    ring.replace(&second);
    try testing.expect(c.control.focused);
    try testing.expect(!a.control.focused);
    try testing.expect(!b.control.focused); // the stale cue is gone
    // The same controls again: the target is item 0 again, one lit.
    ring.move(1);
    try testing.expect(a.control.focused and !c.control.focused);
    ring.replace(&second);
    try testing.expect(c.control.focused and !a.control.focused);
    // An empty ring clears the cue.
    ring.replace(&.{});
    try testing.expect(!c.control.focused);
    try testing.expect(ring.focused() == null);
}

test "FocusRing: Shift+Tab is the ring's even for a wants_tab control that takes every Tab" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    tab_takes = true;
    a.control.on_keystroke = tabHandler;
    a.control.wants_tab = true;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expect(b.control.focused and !a.control.focused);
}

test "FocusRing: unlight clears the cue; relight re-asserts it after an external re-init" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(a.control.focused);
    ring.unlight(); // before a rebuild replaces the controls
    try testing.expect(!a.control.focused);
    a.control.focused = false; // an external rebuild re-inits the control (default state)
    ring.relight(); // after the rebuild: the ring's index survives, the flag is re-asserted
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
}

fn arrowHandlerCount(_: *Control, _: Keystroke) bool {
    test_key_hits += 1;
    return false;
}

const controls_mod = @import("../controls/controls.zig");

test "FocusRing.handleArrow: Button, List, Button: the List keeps Up/Down and its edges; Left/Right and Buttons decline, and focus never moves" {
    var fba_buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
    const rows = [_][]const u8{ "a", "b" };
    var b1 = controls_mod.Button.init("1", &.{});
    var list = try controls_mod.List.init(fba.allocator(), &rows);
    var b2 = controls_mod.Button.init("2", &.{});
    const items = [_]*Control{ &b1.control, &list.control, &b2.control };
    var ring = FocusRing.init(&items);
    try testing.expect(ring.focus(&list.control));
    // Down on the List moves the selection, not the ring.
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &list.control);
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    // Down at the last row moves neither (consumed).
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &list.control);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    // Right on the List is declined: not consumed, focus stays.
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_right)));
    try testing.expect(ring.focused().? == &list.control);
    // An arrow on a Button is declined too, in every direction.
    try testing.expect(ring.focus(&b2.control));
    for ([_]Keystroke{ Keystroke.key(.arrow_up), Keystroke.key(.arrow_down), Keystroke.key(.arrow_left), Keystroke.key(.arrow_right) }) |k| {
        try testing.expect(!ring.handleArrow(k));
        try testing.expect(ring.focused().? == &b2.control and b2.control.focused and !b1.control.focused);
    }
    try testing.expect(!ring.handleArrow(Keystroke.char('x'))); // not an arrow
}

test "FocusRing.handleArrow: an empty List's Down is declined and focus stays" {
    var list = try controls_mod.List.init(std.testing.allocator, &.{});
    var b2 = controls_mod.Button.init("2", &.{});
    const items = [_]*Control{ &list.control, &b2.control };
    var ring = FocusRing.init(&items);
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &list.control);
}

test "FocusRing.handleArrow: the focused control is offered the arrow; a decline is not consumed and moves nothing" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_keystroke = arrowHandlerCount;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    test_key_hits = 0;
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down))); // declined: not consumed
    try testing.expectEqual(@as(u32, 1), test_key_hits);
    try testing.expect(a.control.focused and !b.control.focused);
}

test "FocusRing.handleArrow: a text field keeps Left/Right; Up/Down only when multi-line" {
    var single = controls_mod.TextInput.init();
    var multi = controls_mod.TextArea.init();
    var btn = controls_mod.Button.init("b", &.{});
    const items = [_]*Control{ &single.control, &multi.control, &btn.control };
    var ring = FocusRing.init(&items);
    // single line: Left/Right are kept (even at the caret's edge), Up/Down declined
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_left)));
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_right)));
    try testing.expect(ring.focused().? == &single.control);
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &single.control);
    try testing.expect(ring.focus(&multi.control));
    // multi-line: all four stay, at the first and last line too
    for ([_]Keystroke{ Keystroke.key(.arrow_up), Keystroke.key(.arrow_down), Keystroke.key(.arrow_left), Keystroke.key(.arrow_right) }) |k| {
        try testing.expect(ring.handleArrow(k));
        try testing.expect(ring.focused().? == &multi.control);
    }
}

test "FocusRing.handleArrow: an empty ring is not consumed" {
    var ring = FocusRing.init(&.{});
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_left)));
}

test "FocusRing.handleArrow: a TableView and a TreeView keep all four while they have rows; empty, each arrow is declined and focus stays" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]controls_mod.Column{.{ .title = "N", .width = 4 }};
    const rows = [_][]const []const u8{ &.{"x"}, &.{"y"} };
    var tbl = try controls_mod.TableView.init(a, &cols, &rows);
    var empty_tbl = try controls_mod.TableView.init(a, &cols, &.{});
    var roots = [_]controls_mod.TreeNode{ .{ .label = "one" }, .{ .label = "two" } };
    var tree = try controls_mod.TreeView.init(a, &roots);
    var empty_tree = try controls_mod.TreeView.init(a, &.{});
    var btn = controls_mod.Button.init("b", &.{});
    const items = [_]*Control{ &tbl.control, &tree.control, &btn.control, &empty_tbl.control, &empty_tree.control };
    var ring = FocusRing.init(&items);
    for ([_]*Control{ &tbl.control, &tree.control }) |c| {
        try testing.expect(ring.focus(c));
        for ([_]Keystroke{ Keystroke.key(.arrow_up), Keystroke.key(.arrow_down), Keystroke.key(.arrow_left), Keystroke.key(.arrow_right), Keystroke.key(.arrow_down), Keystroke.key(.arrow_down) }) |k| {
            try testing.expect(ring.handleArrow(k));
            try testing.expect(ring.focused().? == c); // edges included
        }
    }
    for ([_]*Control{ &empty_tbl.control, &empty_tree.control }) |c| {
        for ([_]Keystroke{ Keystroke.key(.arrow_up), Keystroke.key(.arrow_down), Keystroke.key(.arrow_left), Keystroke.key(.arrow_right) }) |k| {
            try testing.expect(ring.focus(c));
            try testing.expect(!ring.handleArrow(k));
            try testing.expect(ring.focused().? == c);
        }
    }
}

test "FocusRing.handleArrow: a PropertyGrid editing a value keeps Left/Right at the caret's edge, as a text field does" {
    const rows = [_]controls_mod.PropertyRow{.{ .name = "Width", .value = "100" }};
    var pg = controls_mod.PropertyGrid.init(&rows);
    var btn = controls_mod.Button.init("b", &.{});
    const items = [_]*Control{ &pg.control, &btn.control };
    var ring = FocusRing.init(&items);
    try pg.setSelected(0);
    try testing.expect(ring.handleKey(Keystroke.key(.enter))); // edit, the caret at the end of "100"
    try testing.expect(pg.isEditing());
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_right))); // at the end: kept
    try testing.expect(ring.focused().? == &pg.control);
    for (0..3) |_| try testing.expect(ring.handleArrow(Keystroke.key(.arrow_left)));
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_left))); // at the start: kept
    try testing.expect(ring.focused().? == &pg.control);
    try testing.expect(pg.isEditing());
    // Up and Down are a single-line field's to decline: not consumed, focus stays (the positive twin: Tab moves).
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &pg.control);
}

var seen_text: ?Keystroke = null;
fn recordDecline(_: *Control, ks: Keystroke) bool {
    seen_text = ks;
    return false;
}

test "FocusRing: text is never routing" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_keystroke = recordDecline;
    b.control.on_keystroke = recordDecline;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    seen_text = null;
    try testing.expect(!ring.handleArrow(Keystroke.char(0xF003)));
    try testing.expect(a.control.focused);
    try testing.expect(!ring.handleKey(Keystroke.char(0xF003)));
    try testing.expectEqual(@as(u21, 0xF003), seen_text.?.text);
    try testing.expect(a.control.focused);
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .ctrl = true })));
    try testing.expect(b.control.focused);
}

const RadioButton = controls_mod.RadioButton;
const Signal = @import("../reactivity/reactivity.zig").Signal;

test "FocusRing: a radio group is ONE Tab stop; arrows select within it, wrap, and Tab leaves" {
    var sig = Signal(usize).init(1);
    var other = Signal(usize).init(0);
    var before = controls_mod.Button.init("before", &.{});
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var r2 = RadioButton.init("c", 2, &sig);
    var o0 = RadioButton.init("x", 0, &other); // a second group
    var o1 = RadioButton.init("y", 1, &other);
    var after = controls_mod.Button.init("after", &.{});
    const items = [_]*Control{ &before.control, &r0.control, &r1.control, &r2.control, &o0.control, &o1.control, &after.control };
    var ring = FocusRing.init(&items);
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // enters group 1 on the CHECKED radio
    try testing.expect(ring.focused().? == &r1.control);
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // leaves it: the next group's checked radio
    try testing.expect(ring.focused().? == &o0.control);
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expect(ring.focused().? == &after.control);
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expect(ring.focused().? == &o0.control);
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expect(ring.focused().? == &r1.control); // Shift+Tab lands on the checked one too
    // Down selects and focuses the next radio, wrapping at the end of the group (never into the other group).
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &r2.control and sig.get() == 2);
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_right)));
    try testing.expect(ring.focused().? == &r0.control and sig.get() == 0);
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_up)));
    try testing.expect(ring.focused().? == &r2.control and sig.get() == 2);
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_left)));
    try testing.expect(ring.focused().? == &r1.control and sig.get() == 1);
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expect(ring.focused().? == &o0.control);
}

test "FocusRing: a group with nothing checked is entered at its first radio; a lone radio declines arrows" {
    var sig = Signal(usize).init(99);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var lone_sig = Signal(usize).init(5);
    var lone = RadioButton.init("l", 0, &lone_sig);
    var btn = controls_mod.Button.init("b", &.{});
    const items = [_]*Control{ &btn.control, &r0.control, &r1.control, &lone.control };
    var ring = FocusRing.init(&items);
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expect(ring.focused().? == &r0.control);
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // r1 is not a stop
    try testing.expect(ring.focused().? == &lone.control);
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &lone.control);
}

var enter_hits: u32 = 0;
fn countEnter(_: *Control, ks: Keystroke) bool {
    if (ks == .chord and ks.chord.key == .enter) enter_hits += 1;
    return false;
}

test "FocusRing radio: a disabled radio is skipped by arrows and is never the group's Tab stop" {
    var sig = Signal(usize).init(0);
    var before = controls_mod.Button.init("before", &.{});
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var r2 = RadioButton.init("c", 2, &sig);
    var after = controls_mod.Button.init("after", &.{});
    r0.control.sem_state.disabled = true; // checked AND disabled: not the stop
    r1.control.sem_state.disabled = true;
    const items = [_]*Control{ &before.control, &r0.control, &r1.control, &r2.control, &after.control };
    var ring = FocusRing.init(&items);
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expect(ring.focused().? == &r2.control); // the only eligible radio
    try testing.expect(!ring.handleArrow(Keystroke.key(.arrow_down))); // nothing else eligible to move to
    r1.control.sem_state.disabled = false;
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_up)));
    try testing.expect(ring.focused().? == &r1.control and sig.get() == 1); // r0 never entered
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_up)));
    try testing.expect(ring.focused().? == &r2.control and sig.get() == 2); // wraps past disabled r0
}

test "FocusRing radio: selecting by arrow does not send the radio an Enter keystroke" {
    var sig = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    r0.control.on_keystroke = countEnter;
    r1.control.on_keystroke = countEnter;
    const items = [_]*Control{ &r0.control, &r1.control };
    var ring = FocusRing.init(&items);
    enter_hits = 0;
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_down)));
    try testing.expect(ring.focused().? == &r1.control);
    try testing.expectEqual(@as(usize, 1), sig.get()); // selected through the toggle action
    try testing.expectEqual(@as(u32, 0), enter_hits);
}

var gated_hits: u32 = 0;
fn gatedSelect(c: *Control, _: ?*anyopaque) void {
    _ = c;
    gated_hits += 1;
}

test "FocusRing radio: arrow selection uses the radio's invoke_caps against a cap-gated toggle" {
    const held = [_]core.Cap{@fromBackingInt(@intCast(7))};
    const gated = [_]core.Action{.{ .verb = .toggle, .cap = @fromBackingInt(@intCast(7)), .handler = gatedSelect }};
    var sig = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    r0.control.actions = &gated;
    r1.control.actions = &gated;
    const items = [_]*Control{ &r0.control, &r1.control };
    var ring = FocusRing.init(&items);
    gated_hits = 0;
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_down))); // no cap held: moved, not selected
    try testing.expectEqual(@as(u32, 0), gated_hits);
    r0.invoke_caps = .{ .held = &held };
    r1.invoke_caps = .{ .held = &held };
    try testing.expect(ring.handleArrow(Keystroke.key(.arrow_up)));
    try testing.expectEqual(@as(u32, 1), gated_hits);
}

test "FocusRing group resolver: radio group and toolbar roving share one behaviour table" {
    const Kind = enum { radio, toolbar };
    for ([_]Kind{ .radio, .toolbar }) |kind| {
        var sig = Signal(usize).init(0);
        var before = controls_mod.Button.init("before", &.{});
        var after = controls_mod.Button.init("after", &.{});
        var r: [3]RadioButton = .{ RadioButton.init("a", 0, &sig), RadioButton.init("b", 1, &sig), RadioButton.init("c", 2, &sig) };
        var b: [3]controls_mod.Button = .{ controls_mod.Button.init("a", &.{}), controls_mod.Button.init("b", &.{}), controls_mod.Button.init("c", &.{}) };
        const m: [3]*Control = if (kind == .radio) .{ &r[0].control, &r[1].control, &r[2].control } else .{ &b[0].control, &b[1].control, &b[2].control };
        var tb = controls_mod.ToolBar.init(&m);
        if (kind == .toolbar) _ = tb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell); // wires parents
        const items = [_]*Control{ &before.control, m[0], m[1], m[2], &after.control };
        var ring = FocusRing.init(&items);
        m[1].sem_state.disabled = true;
        // One Tab stop: Tab enters at the first member, the next Tab leaves.
        try testing.expect(ring.handleKey(Keystroke.key(.tab)));
        try testing.expect(ring.focused().? == m[0]);
        try testing.expect(ring.isTabStop(1) and !ring.isTabStop(2) and !ring.isTabStop(3));
        // Right skips the disabled member, wraps back.
        try testing.expect(ring.handleArrow(Keystroke.key(.arrow_right)));
        try testing.expect(ring.focused().? == m[2]);
        try testing.expect(ring.handleArrow(Keystroke.key(.arrow_right)));
        try testing.expect(ring.focused().? == m[0]);
        // Only a radio group moves on the vertical axis.
        try testing.expectEqual(kind == .radio, ring.handleArrow(Keystroke.key(.arrow_down)));
        // Only a radio group selects on move.
        try testing.expectEqual(kind == .radio, sig.get() == 2);
        if (kind == .toolbar) {
            try testing.expect(ring.handleKey(Keystroke.key(.end)));
            try testing.expect(ring.focused().? == m[2]);
        }
        try testing.expect(ring.handleKey(Keystroke.key(.tab)));
        try testing.expect(ring.focused().? == &after.control);
    }
}

test "the routing functions take a Keystroke" {
    try testing.expect(@typeInfo(@TypeOf(FocusRing.handleKey)).@"fn".param_types[1].? == Keystroke);
    try testing.expect(@typeInfo(@TypeOf(FocusRing.handleArrow)).@"fn".param_types[1].? == Keystroke);
}

var refocus_ring: ?*FocusRing = null;
var refocus_target: ?*Control = null;
fn refocusOnLoss(_: *Control, gained: bool) void {
    if (!gained) _ = refocus_ring.?.focus(refocus_target.?);
}

test "FocusRing.move: a loss handler that refocuses sees both flags written and leaves exactly one control lit" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_focus = refocusOnLoss;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    refocus_ring = &ring;
    refocus_target = &a.control;
    ring.move(1); // a loses, b gains; a's handler sends focus back to a
    refocus_ring = null;
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused); // not two lit
    try testing.expect(ring.focused().? == &a.control);
}

var tally_gain: u32 = 0;
var tally_loss: u32 = 0;
fn tallyFocus(_: *Control, gained: bool) void {
    if (gained) tally_gain += 1 else tally_loss += 1;
}

test "FocusRing.move: a control whose gain was overtaken by a refocusing loss handler is told neither a loss nor a gain (b8 F1)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_focus = refocusOnLoss;
    b.control.on_focus = tallyFocus;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    refocus_ring = &ring;
    refocus_target = &a.control;
    tally_gain = 0;
    tally_loss = 0;
    ring.move(1);
    refocus_ring = null;
    try testing.expectEqual(@as(u32, 0), tally_loss); // a loss with no gain before it
    try testing.expectEqual(@as(u32, 0), tally_gain);
}

const GroupBox = controls_mod.GroupBox;
const StackPanel = controls_mod.StackPanel;

fn link(p: *Control, kids: []const *Control) void {
    for (kids) |k| k.parent = p;
}

test "FocusRing.groupHost: the named StackPanel holding exactly the group's radios" {
    var sig = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var r2 = RadioButton.init("c", 2, &sig);
    const kids = [_]*Control{ &r0.control, &r1.control, &r2.control };
    var sp = StackPanel.init(&kids);
    link(&sp.control, &kids);
    const ring = FocusRing.init(&kids);
    const key = FocusRing.groupKey(&r0.control).?;
    try testing.expect(ring.groupHost(key) == null); // unnamed
    sp.control.name = "Size";
    try testing.expect(ring.groupHost(key).? == &sp.control);
    sp.control.name = "&"; // a name that strips to nothing is no name
    sp.control.mnemonics = true;
    try testing.expect(ring.groupHost(key) == null);
}

test "FocusRing.groupHost: a GroupBox framing the radios is the host, its caption the name" {
    var sig = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    const kids = [_]*Control{ &r0.control, &r1.control };
    var sp = StackPanel.init(&kids);
    link(&sp.control, &kids);
    var gb = GroupBox.init("Size", &sp.control);
    link(&gb.control, &.{&sp.control});
    const ring = FocusRing.init(&kids);
    try testing.expect(ring.groupHost(FocusRing.groupKey(&r0.control).?).? == &gb.control);
}

test "FocusRing.groupHost: no host when the named container also holds a ring Button or a second group" {
    var sig = Signal(usize).init(0);
    var other = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var o0 = RadioButton.init("x", 0, &other);
    var btn = controls_mod.Button.init("go", &.{});
    const with_btn = [_]*Control{ &r0.control, &r1.control, &btn.control };
    var sp = StackPanel.init(&with_btn);
    sp.control.name = "Size";
    link(&sp.control, &with_btn);
    const ring = FocusRing.init(&with_btn);
    const key = FocusRing.groupKey(&r0.control).?;
    try testing.expect(ring.groupHost(key) == null);
    const two = [_]*Control{ &r0.control, &r1.control, &o0.control };
    var sp2 = StackPanel.init(&two);
    sp2.control.name = "Both";
    link(&sp2.control, &two);
    const ring2 = FocusRing.init(&two);
    try testing.expect(ring2.groupHost(key) == null);
    try testing.expect(ring2.groupHost(FocusRing.groupKey(&o0.control).?) == null);
}

test "FocusRing.groupHost: a named ToolBar or a container with an action is not a host" {
    var sig = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    const kids = [_]*Control{ &r0.control, &r1.control };
    var sp = StackPanel.init(&kids);
    link(&sp.control, &kids);
    const ring = FocusRing.init(&kids);
    const key = FocusRing.groupKey(&r0.control).?;
    var tb = controls_mod.ToolBar.init(&.{&sp.control});
    link(&tb.control, &.{&sp.control});
    tb.control.name = "Tools";
    try testing.expect(ring.groupHost(key) == null); // sp is unnamed; the first named ancestor decides, and is no grouping
    sp.control.parent = null;
    sp.control.name = "Size";
    sp.control.actions = &.{.{ .verb = .invoke }};
    try testing.expect(ring.groupHost(key) == null);
}

test "FocusRing.groupHost: radios in two unnamed columns under one named row: the row" {
    var sig = Signal(usize).init(0);
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var r2 = RadioButton.init("c", 2, &sig);
    const c1k = [_]*Control{ &r0.control, &r1.control };
    const c2k = [_]*Control{&r2.control};
    var col1 = StackPanel.init(&c1k);
    var col2 = StackPanel.init(&c2k);
    link(&col1.control, &c1k);
    link(&col2.control, &c2k);
    const rowk = [_]*Control{ &col1.control, &col2.control };
    var row = StackPanel.init(&rowk);
    link(&row.control, &rowk);
    row.control.name = "Size";
    const items = [_]*Control{ &r0.control, &r1.control, &r2.control };
    const ring = FocusRing.init(&items);
    try testing.expect(ring.groupHost(FocusRing.groupKey(&r0.control).?).? == &row.control);
}

test "FocusRing.radioPosition: 1..n in ring order, a disabled member counted, null for a non-radio" {
    var sig = Signal(usize).init(0);
    var other = Signal(usize).init(0);
    var btn = controls_mod.Button.init("go", &.{});
    var r0 = RadioButton.init("a", 0, &sig);
    var o0 = RadioButton.init("x", 0, &other);
    var r1 = RadioButton.init("b", 1, &sig);
    var r2 = RadioButton.init("c", 2, &sig);
    r1.control.sem_state.disabled = true;
    const items = [_]*Control{ &btn.control, &r0.control, &o0.control, &r1.control, &r2.control };
    const ring = FocusRing.init(&items);
    try testing.expect(ring.radioPosition(0) == null);
    try testing.expectEqual(FocusRing.RadioPos{ .pos = 1, .size = 3 }, ring.radioPosition(1).?);
    try testing.expectEqual(FocusRing.RadioPos{ .pos = 1, .size = 1 }, ring.radioPosition(2).?);
    try testing.expectEqual(FocusRing.RadioPos{ .pos = 2, .size = 3 }, ring.radioPosition(3).?);
    try testing.expectEqual(FocusRing.RadioPos{ .pos = 3, .size = 3 }, ring.radioPosition(4).?);
}

test "FocusRing.stopOf: the checked radio, else the first; the control itself when ungrouped; null for a non-member" {
    var sig = Signal(usize).init(1);
    var none = Signal(usize).init(99);
    var btn = controls_mod.Button.init("go", &.{});
    var out = controls_mod.Button.init("out", &.{});
    var r0 = RadioButton.init("a", 0, &sig);
    var r1 = RadioButton.init("b", 1, &sig);
    var n0 = RadioButton.init("x", 0, &none);
    var n1 = RadioButton.init("y", 1, &none);
    const items = [_]*Control{ &btn.control, &r0.control, &r1.control, &n0.control, &n1.control };
    const ring = FocusRing.init(&items);
    try testing.expect(ring.stopOf(&btn.control).? == &btn.control);
    try testing.expect(ring.stopOf(&r0.control).? == &r1.control);
    try testing.expect(ring.stopOf(&r1.control).? == &r1.control);
    try testing.expect(ring.stopOf(&n1.control).? == &n0.control);
    try testing.expect(ring.stopOf(&out.control) == null);
    n0.control.sem_state.disabled = true;
    n1.control.sem_state.disabled = true;
    try testing.expect(ring.stopOf(&n0.control) == null); // no eligible member
}
