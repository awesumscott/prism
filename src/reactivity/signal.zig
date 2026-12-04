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
        /// Bool-returning twin of `subscribe` (the C ABI's bind path — c-abi.md §6): `false` at
        /// `MAX_SUBS` distinct subscribers instead of the assert `subscribe` uses. See
        /// `SubscriberList.trySubscribe` for the idempotence contract.
        pub fn trySubscribe(self: *Self, c: *Control, level: Invalidation) bool {
            return self.list.trySubscribe(c, level);
        }
        /// Drop every subscription for `c` (swap-remove). Called on View teardown so a freed control is
        /// never invalidated through a dangling pointer — the prerequisite for swapping a live View.
        pub fn unsubscribe(self: *Self, c: *Control) void {
            self.list.unsubscribe(c);
        }
        /// Write a new value; if it actually changed, invalidate every subscriber (a no-op write does
        /// NOT invalidate — the fine-grained "one field → one node" property). A slice value is compared by
        /// content and held by reference: the caller's buffer must outlive it and must NOT be rewritten in
        /// place for the next `set` (the stored slice would then equal the new one, no subscriber would be
        /// told, and the control would keep showing the old text); alternate two buffers, or `set` a copy.
        pub fn set(self: *Self, v: T) void {
            if (contentEql(T, self.value, v)) return;
            self.value = v;
            self.list.notify();
        }
    };
}

/// Shared body for a control's `bindX(self, sig)`: re-point an optional `?*Signal(T)` FIELD (passed
/// by pointer, e.g. `&self.value_sig`) at `sig`, unsubscribing any prior binding first so a re-bind
/// can never leave a stale subscriber. Extracted 2026-08-11 (reuse-sweep followups, Enix's prism-controls.md
/// finding 5c) from the byte-identical unsubscribe-then-resubscribe prefix in `calendar.zig`,
/// `combo_box.zig`, `list.zig`, `numeric_up_down.zig`, `pagination.zig`, `progress_bar.zig`,
/// `radio_button.zig`, `scroll_bar.zig`, `slider.zig`, `stepper.zig`, `tab_control.zig`,
/// `text_block.zig`, `time_picker.zig` (13 bind/unbind pairs). A control whose `bindX` does more than
/// this (e.g. `TimePicker` also clamps an initial value off the new signal) calls this FIRST, then
/// does its own extra step — that part is genuinely control-specific and does not converge.
pub fn bindOptional(comptime T: type, sig_field: *?*Signal(T), c: *Control, sig: *Signal(T), level: Invalidation) void {
    if (sig_field.*) |old| old.unsubscribe(c);
    sig_field.* = sig;
    sig.subscribe(c, level);
}

/// Shared body for a control's `unbindX(self)`: drop the binding held in an optional `?*Signal(T)`
/// FIELD (passed by pointer) if one is set, unsubscribing `c` and nulling the field so the control
/// falls back to its own local value. See `bindOptional` above for the extraction note.
pub fn unbindOptional(comptime T: type, sig_field: *?*Signal(T), c: *Control) void {
    if (sig_field.*) |s| {
        s.unsubscribe(c);
        sig_field.* = null;
    }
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

const StubForBind = struct {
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

test "bindOptional: subscribes the control and stores the signal in the field" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(1);
    var field: ?*Signal(u32) = null;
    bindOptional(u32, &field, &c, &sig, .visual);
    try testing.expectEqual(@as(usize, 1), sig.list.n_subs);
    try testing.expect(field == &sig);
}

test "bindOptional: re-binding unsubscribes the OLD signal first (no stale subscriber)" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig_a = Signal(u32).init(1);
    var sig_b = Signal(u32).init(2);
    var field: ?*Signal(u32) = null;
    bindOptional(u32, &field, &c, &sig_a, .visual);
    bindOptional(u32, &field, &c, &sig_b, .visual);
    try testing.expectEqual(@as(usize, 0), sig_a.list.n_subs); // old binding dropped
    try testing.expectEqual(@as(usize, 1), sig_b.list.n_subs);
    try testing.expect(field == &sig_b);
}

test "unbindOptional: unsubscribes and nulls the field; a no-op on an already-null field" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(1);
    var field: ?*Signal(u32) = null;
    bindOptional(u32, &field, &c, &sig, .visual);
    unbindOptional(u32, &field, &c);
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
    try testing.expect(field == null);
    unbindOptional(u32, &field, &c); // already null ⇒ no crash, no-op
    try testing.expect(field == null);
}
