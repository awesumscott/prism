//! Two-way binding between two `Signal(T)` values.
//!
//! `TwoWay(T)` keeps `a` and `b` in sync: a write to either propagates to the other.
//! A `syncing` flag prevents the obvious infinite loop (a→b fires b→a fires a→b...).
//!
//! Design decisions:
//! • Each side gets its own synthetic stub Control with an `on_invalidate` hook.  The hook
//!   writes the other signal via `set`, which is idempotent on equal values — so even without
//!   the guard, a same-value write would be silent.  The guard (`syncing`) handles the case
//!   where `eql` would report different values mid-propagation (e.g. float rounding cycles).
//! • The two stubs are embedded in the `TwoWay` struct (no heap).
//! • `wire` / `unwire` are the explicit lifecycle; `wire` makes `b` equal `a` (a is authoritative).
//! • `TwoWay` does not itself expose a `subscribe` — downstream Controls should subscribe to
//!   whichever of `a` or `b` they care about directly.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;
const LayoutContext = core.LayoutContext;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Signal = @import("signal.zig").Signal;
const nop_vtable = @import("nop_control.zig").nop_vtable;
const SubscribeError = @import("subscriber_list.zig").SubscribeError;

pub fn TwoWay(comptime T: type) type {
    return struct {
        const Self = @This();

        a: *Signal(T),
        b: *Signal(T),
        syncing: bool = false, // re-entrancy guard

        // Two stubs: stub_a subscribes to `a` and propagates changes to `b`;
        //            stub_b subscribes to `b` and propagates changes to `a`. Neither is ever
        //            rendered/measured/arranged, so both carry the shared no-op vtable.
        _stub_a: Control = .{ .vtable = &nop_vtable },
        _stub_b: Control = .{ .vtable = &nop_vtable },

        /// Create the binding.  Call `wire()` afterwards to activate it.
        pub fn init(a: *Signal(T), b: *Signal(T)) Self {
            return .{
                .a = a,
                .b = b,
                ._stub_a = .{ .vtable = &nop_vtable, .on_invalidate = _a_changed },
                ._stub_b = .{ .vtable = &nop_vtable, .on_invalidate = _b_changed },
            };
        }

        /// Activate the binding by subscribing both stubs.  `a` is authoritative: if the two differ,
        /// `b` is set from `a` here (b's other subscribers are notified).  After this call a write to
        /// either signal will propagate to the other.
        /// Returns `error.TooManySubscribers` if either signal is full; nothing stays subscribed then.
        pub fn wire(self: *Self) SubscribeError!void {
            try self.a.subscribe(&self._stub_a, .visual);
            errdefer self.a.unsubscribe(&self._stub_a);
            try self.b.subscribe(&self._stub_b, .visual);
            self.syncing = true;
            self.b.set(self.a.get());
            self.syncing = false;
        }

        /// Deactivate the binding.  Neither signal will propagate to the other after this.
        pub fn unwire(self: *Self) void {
            self.a.unsubscribe(&self._stub_a);
            self.b.unsubscribe(&self._stub_b);
        }

        // ── internal callbacks ────────────────────────────────────────────────────────────────────

        fn _a_changed(stub: *Control) void {
            const self: *Self = @fieldParentPtr("_stub_a", stub);
            if (self.syncing) return;
            self.syncing = true;
            self.b.set(self.a.get());
            self.syncing = false;
        }

        fn _b_changed(stub: *Control) void {
            const self: *Self = @fieldParentPtr("_stub_b", stub);
            if (self.syncing) return;
            self.syncing = true;
            self.a.set(self.b.get());
            self.syncing = false;
        }
    };
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TwoWay: wire sets b from a when the initial values differ" {
    var a = Signal(u32).init(1);
    var b = Signal(u32).init(2);
    var binding = TwoWay(u32).init(&a, &b);
    try binding.wire();
    try testing.expectEqual(@as(u32, 1), b.get());
    try testing.expectEqual(@as(u32, 1), a.get());
    binding.unwire();
}

test "TwoWay: write to a propagates to b" {
    var a = Signal(u32).init(0);
    var b = Signal(u32).init(0);
    var binding = TwoWay(u32).init(&a, &b);
    try binding.wire();

    a.set(42);
    try testing.expectEqual(@as(u32, 42), b.get());

    binding.unwire();
}

test "TwoWay: write to b propagates to a" {
    var a = Signal(u32).init(0);
    var b = Signal(u32).init(0);
    var binding = TwoWay(u32).init(&a, &b);
    try binding.wire();

    b.set(7);
    try testing.expectEqual(@as(u32, 7), a.get());

    binding.unwire();
}

test "TwoWay: no infinite loop — a write does not cycle back" {
    var a = Signal(u32).init(1);
    var b = Signal(u32).init(1);
    var binding = TwoWay(u32).init(&a, &b);
    try binding.wire();

    // Setting a should set b, but must NOT trigger _b_changed to set a again
    // (which would cause infinite recursion or a double-set).
    // We verify by checking both sides are equal and no stack overflow occurs.
    a.set(99);
    try testing.expectEqual(@as(u32, 99), a.get());
    try testing.expectEqual(@as(u32, 99), b.get());

    b.set(5);
    try testing.expectEqual(@as(u32, 5), a.get());
    try testing.expectEqual(@as(u32, 5), b.get());

    binding.unwire();
}

test "TwoWay: unwire stops propagation" {
    var a = Signal(u32).init(0);
    var b = Signal(u32).init(0);
    var binding = TwoWay(u32).init(&a, &b);
    try binding.wire();

    a.set(10);
    try testing.expectEqual(@as(u32, 10), b.get());

    binding.unwire();

    a.set(99);
    // b should NOT be updated (binding is gone)
    try testing.expectEqual(@as(u32, 10), b.get());
}

test "TwoWay: same-value write does not propagate (Signal.set is idempotent)" {
    var a = Signal(u32).init(5);
    var b = Signal(u32).init(5);

    // Subscribe a control to b to observe if it gets invalidated.
    const Stub = struct {
        fn measure(_: *Control, _: Size, _: LayoutContext) Size {
            return .{};
        }
        fn arrange(_: *Control, _: Rect) void {}
        fn render(_: *const Control, _: *Surface) void {}
        fn children(_: *const Control) []const *Control {
            return &.{};
        }
        const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children };
    };
    var c = Control{ .vtable = &Stub.vt };
    try b.subscribe(&c, .visual);

    var binding = TwoWay(u32).init(&a, &b);
    try binding.wire();

    c.needs_render = false;
    // Writing the same value to a → b.set(5) is a no-op → c not invalidated.
    a.set(5);
    try testing.expect(!c.needs_render);

    // Writing a new value works.
    a.set(6);
    try testing.expect(c.needs_render);

    binding.unwire();
    b.unsubscribe(&c);
}
