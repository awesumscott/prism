//! `Signal(T)` with EXPLICIT bind-time dependencies (the ruled model: deterministic, allocation-light,
//! no auto-tracking magic). A binding registers its sources via `subscribe`; a `set` that actually
//! changes the value invalidates every subscriber at the level the binding chose. Grows here: computed
//! signals, effects, observable collections.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;
const sub_list = @import("subscriber_list.zig");
const SubscriberList = sub_list.SubscriberList;
const contentEql = sub_list.contentEql;

pub fn Signal(comptime T: type) type {
    return struct {
        const Self = @This();
        const MAX_SUBS = 16; // UI signals have a handful of bindings; fixed set ⇒ no allocation.

        value: T,
        list: SubscriberList(MAX_SUBS) = .{},

        pub fn init(v: T) Self {
            return .{ .value = v };
        }
        pub fn get(self: *const Self) T {
            return self.value;
        }
        /// Register an explicit dependency: when this signal changes, invalidate `c` at `level`.
        /// Idempotent — re-subscribing the same `(control, level)` is a no-op (so a re-wire can't grow
        /// duplicate entries).
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) void {
            self.list.subscribe(c, level);
        }
        /// Drop every subscription for `c` (swap-remove). Called on View teardown so a freed control is
        /// never invalidated through a dangling pointer — the prerequisite for swapping a live View.
        pub fn unsubscribe(self: *Self, c: *Control) void {
            self.list.unsubscribe(c);
        }
        /// Write a new value; if it actually changed, invalidate every subscriber (a no-op write does
        /// NOT invalidate — the fine-grained "one field → one node" property).
        pub fn set(self: *Self, v: T) void {
            if (contentEql(T, self.value, v)) return;
            self.value = v;
            self.list.notify();
        }
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Signal: a real change notifies subscribers; a no-op set is silent; get returns the value" {
    // a bare control to receive invalidations (no concrete control needed to test the Signal itself)
    const Stub = struct {
        fn measure(_: *Control, _: core.Size, _: core.LayoutContext) core.Size {
            return .{};
        }
        fn arrange(_: *Control, _: core.Rect) void {}
        fn render(_: *const Control, _: *core.Surface) void {}
        fn children(_: *const Control) []const *Control {
            return &.{};
        }
        const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children };
    };
    var c = Control{ .vtable = &Stub.vt };
    var sig = Signal(u32).init(1);
    sig.subscribe(&c, .visual);
    c.needs_render = false;
    sig.set(1); // unchanged ⇒ no invalidation
    try testing.expect(!c.needs_render);
    sig.set(2); // changed ⇒ subscriber invalidated
    try testing.expect(c.needs_render);
    try testing.expectEqual(@as(u32, 2), sig.get());
}

test "Signal: subscribe is idempotent; unsubscribe stops invalidation" {
    const Stub = struct {
        fn measure(_: *Control, _: core.Size, _: core.LayoutContext) core.Size {
            return .{};
        }
        fn arrange(_: *Control, _: core.Rect) void {}
        fn render(_: *const Control, _: *core.Surface) void {}
        fn children(_: *const Control) []const *Control {
            return &.{};
        }
        const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children };
    };
    var c = Control{ .vtable = &Stub.vt };
    var sig = Signal(u32).init(0);
    sig.subscribe(&c, .visual);
    sig.subscribe(&c, .visual); // idempotent ⇒ still one entry
    try testing.expectEqual(@as(usize, 1), sig.list.n_subs);
    sig.unsubscribe(&c);
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
    c.needs_render = false;
    sig.set(9); // no subscribers ⇒ no invalidation through the (now dangling-safe) old pointer
    try testing.expect(!c.needs_render);
}
