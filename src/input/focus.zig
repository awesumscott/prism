//! Focus + routed input — an explicit tab-order ring (the app declares the order, matching prism's
//! explicit-deps grain). The ring owns the `focused` semantic state (so the visual + the projection
//! agree) and routes a keypress to the focused control's `on_key` handler. Grows here: mouse
//! hit-testing, keyboard maps, gestures.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;

pub const FocusRing = struct {
    items: []const *Control,
    idx: usize = 0,

    pub fn init(items: []const *Control) FocusRing {
        if (items.len > 0) {
            items[0].focused = true;
            items[0].invalidate(.visual);
        }
        return .{ .items = items };
    }
    pub fn focused(self: *const FocusRing) ?*Control {
        return if (self.items.len == 0) null else self.items[self.idx];
    }
    /// Move focus by `delta` (+1 next, -1 prev), wrapping; repaint the controls losing/gaining focus.
    pub fn move(self: *FocusRing, delta: isize) void {
        if (self.items.len == 0) return;
        self.items[self.idx].focused = false;
        self.items[self.idx].invalidate(.visual);
        const n: isize = @intCast(self.items.len);
        var ni: isize = @as(isize, @intCast(self.idx)) + delta;
        ni = @mod(ni, n);
        self.idx = @intCast(ni);
        self.items[self.idx].focused = true;
        self.items[self.idx].invalidate(.visual);
    }
    /// Focus `c` if it is a ring member (repainting the control losing and the one gaining the cue).
    /// False, and nothing changed, when it is not a member.
    pub fn focus(self: *FocusRing, c: *Control) bool {
        for (self.items, 0..) |it, i| {
            if (it != c) continue;
            if (i != self.idx) {
                if (self.idx < self.items.len) {
                    self.items[self.idx].focused = false;
                    self.items[self.idx].invalidate(.visual);
                }
                self.idx = i;
            }
            c.focused = true;
            c.invalidate(.visual);
            return true;
        }
        return false;
    }
    /// Clear the focus cue on the current item — the step BEFORE an external rebuild replaces the
    /// ring's controls (a page switch, a scene rebuild). Without it the old item keeps a stale
    /// `focused` flag into the next projection/paint. (The unlight/relight pair replaces the
    /// hand-rolled ritual every host re-derived around control re-inits.)
    pub fn unlight(self: *const FocusRing) void {
        if (self.focused()) |f| {
            f.focused = false;
            f.invalidate(.visual);
        }
    }
    /// Re-assert the focus cue on the current item — the step AFTER an external control re-init
    /// cleared `sem_state.focused` (a rebuild re-initializes controls with default state; the ring's
    /// index survives, the flag does not).
    pub fn relight(self: *const FocusRing) void {
        if (self.focused()) |f| {
            f.focused = true;
            f.invalidate(.visual);
        }
    }
    /// Route a keypress: Tab / Shift-Tab (encoded as the back-tab 0x19) cycle focus; anything else goes
    /// to the focused control's handler. A focused control that `wants_tab` is offered Tab first and
    /// keeps it iff its handler consumes it (a Repl's completion — otherwise unreachable in any run loop,
    /// 01M28T85G RISK 14). Returns true if the key was consumed.
    pub fn handleKey(self: *FocusRing, key: u21) bool {
        if (key == '\t') {
            if (self.focused()) |f| {
                if (f.wants_tab) if (f.on_key) |h| if (h(f, key)) return true;
            }
            if (self.items.len == 0) return false; // nothing to move focus TO ⇒ not consumed
            self.move(1);
            return true;
        }
        if (key == 0x19) { // shift-tab (our back-tab code)
            if (self.items.len == 0) return false;
            self.move(-1);
            return true;
        }
        if (self.focused()) |f| {
            if (f.on_key) |h| return h(f, key);
        }
        return false;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../controls/controls.zig").TextBlock;

var test_key_hits: u32 = 0;
fn testKeyHandler(_: *Control, _: u21) bool {
    test_key_hits += 1;
    return true;
}

test "FocusRing: tab cycles focus + routes other keys to the focused control" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_key = testKeyHandler;
    b.control.on_key = testKeyHandler;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
    test_key_hits = 0;
    try testing.expect(ring.handleKey('x')); // routed to the focused control (a)
    try testing.expectEqual(@as(u32, 1), test_key_hits);
    try testing.expect(ring.handleKey('\t')); // Tab → focus moves to b
    try testing.expect(!a.control.focused);
    try testing.expect(b.control.focused);
    try testing.expect(ring.handleKey(0x19)); // Shift-Tab → back to a (wraps)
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
    try testing.expect(!ring.handleKey('\t'));
    try testing.expect(!ring.handleKey(0x19));
    try testing.expect(!ring.handleKey('x')); // no focused control either
}

var tab_takes: bool = false;
fn tabHandler(_: *Control, key: u21) bool {
    return key == '\t' and tab_takes;
}

test "FocusRing: a focused control that wants_tab gets Tab first; declining it lets focus move" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_key = tabHandler;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    tab_takes = true;
    try testing.expect(ring.handleKey('\t')); // not opted in: the ring cycles regardless
    try testing.expect(b.control.focused);
    ring.move(-1);
    a.control.wants_tab = true;
    try testing.expect(ring.handleKey('\t')); // opted in and consumed: focus stays
    try testing.expect(a.control.focused);
    tab_takes = false;
    try testing.expect(ring.handleKey('\t')); // opted in but declined: focus moves on
    try testing.expect(b.control.focused);
}

test "FocusRing: unlight clears the cue; relight re-asserts it after an external re-init" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(a.control.focused);
    ring.unlight(); // before a rebuild replaces the controls
    try testing.expect(!a.control.focused);
    a.control.sem_state = .{}; // an external rebuild re-inits the control (default state)
    ring.relight(); // after the rebuild: the ring's index survives, the flag is re-asserted
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
}
