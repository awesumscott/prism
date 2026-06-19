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
            items[0].sem_state.focused = true;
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
        self.items[self.idx].sem_state.focused = false;
        self.items[self.idx].invalidate(.visual);
        const n: isize = @intCast(self.items.len);
        var ni: isize = @as(isize, @intCast(self.idx)) + delta;
        ni = @mod(ni, n);
        self.idx = @intCast(ni);
        self.items[self.idx].sem_state.focused = true;
        self.items[self.idx].invalidate(.visual);
    }
    /// Route a keypress: Tab / Shift-Tab (encoded as the back-tab 0x19) cycle focus; anything else goes
    /// to the focused control's handler. Returns true if the key was consumed.
    pub fn handleKey(self: *FocusRing, key: u21) bool {
        if (key == '\t') {
            self.move(1);
            return true;
        }
        if (key == 0x19) { // shift-tab (our back-tab code)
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
    try testing.expect(a.control.sem_state.focused);
    try testing.expect(!b.control.sem_state.focused);
    test_key_hits = 0;
    try testing.expect(ring.handleKey('x')); // routed to the focused control (a)
    try testing.expectEqual(@as(u32, 1), test_key_hits);
    try testing.expect(ring.handleKey('\t')); // Tab → focus moves to b
    try testing.expect(!a.control.sem_state.focused);
    try testing.expect(b.control.sem_state.focused);
    try testing.expect(ring.handleKey(0x19)); // Shift-Tab → back to a (wraps)
    try testing.expect(a.control.sem_state.focused);
}
