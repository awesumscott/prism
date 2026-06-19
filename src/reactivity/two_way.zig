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
//! • `wire` / `unwire` follow the same pattern as `Computed` — explicit lifecycle.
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

pub fn TwoWay(comptime T: type) type {
    return struct {
        const Self = @This();

        a: *Signal(T),
        b: *Signal(T),
        syncing: bool = false, // re-entrancy guard

        // Two stubs: stub_a subscribes to `a` and propagates changes to `b`;
        //            stub_b subscribes to `b` and propagates changes to `a`.
        _stub_a: Control = .{ .vtable = &_nop_vt },
        _stub_b: Control = .{ .vtable = &_nop_vt },

        const _nop_vt = Control.VTable{
            .measure = _nop_measure,
            .arrange = _nop_arrange,
            .render = _nop_render,
            .children = _nop_children,
        };
        fn _nop_measure(_: *Control, _: Size, _: LayoutContext) Size {
            return .{};
        }
        fn _nop_arrange(_: *Control, _: Rect) void {}
        fn _nop_render(_: *const Control, _: *Surface) void {}
        fn _nop_children(_: *const Control) []const *Control {
            return &.{};
        }

        /// Create the binding.  Call `wire()` afterwards to activate it.
        pub fn init(a: *Signal(T), b: *Signal(T)) Self {
            return .{
                .a = a,
                .b = b,
                ._stub_a = .{ .vtable = &_nop_vt, .on_invalidate = _a_changed },
                ._stub_b = .{ .vtable = &_nop_vt, .on_invalidate = _b_changed },
            };
        }

        /// Activate the binding by subscribing both stubs.  After this call a write to either
        /// signal will propagate to the other.
        pub fn wire(self: *Self) void {
            self.a.subscribe(&self._stub_a, .visual);
            self.b.subscribe(&self._stub_b, .visual);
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

test "TwoWay: write to a propagates to b" {
    var a = Signal(u32).init(0);
    var b = Signal(u32).init(0);
    var binding = TwoWay(u32).init(&a, &b);
    binding.wire();

    a.set(42);
    try testing.expectEqual(@as(u32, 42), b.get());

    binding.unwire();
}

test "TwoWay: write to b propagates to a" {
    var a = Signal(u32).init(0);
    var b = Signal(u32).init(0);
    var binding = TwoWay(u32).init(&a, &b);
    binding.wire();

    b.set(7);
    try testing.expectEqual(@as(u32, 7), a.get());

    binding.unwire();
}

test "TwoWay: no infinite loop — a write does not cycle back" {
    var a = Signal(u32).init(1);
    var b = Signal(u32).init(1);
    var binding = TwoWay(u32).init(&a, &b);
    binding.wire();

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
    binding.wire();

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
    b.subscribe(&c, .visual);

    var binding = TwoWay(u32).init(&a, &b);
    binding.wire();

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
