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
const SubscribeError = sub_list.SubscribeError;

pub fn Signal(comptime T: type) type {
    return struct {
        const Self = @This();

        value: T,
        list: SubscriberList(sub_list.MAX_SUBS) = .{},

        pub fn init(v: T) Self {
            return .{ .value = v };
        }
        pub fn get(self: *const Self) T {
            return self.value;
        }
        /// Register an explicit dependency: when this signal changes, invalidate `c` at `level`.
        /// Idempotent — re-subscribing the same `(control, level)` is a no-op (so a re-wire can't grow
        /// duplicate entries). A new subscriber past `MAX_SUBS` returns `error.TooManySubscribers`.
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) SubscribeError!void {
            return self.list.subscribe(c, level);
        }
        /// Bool-returning twin of `subscribe` (the C ABI's bind path — c-abi.md §6): `false` at
        /// `MAX_SUBS` distinct subscribers instead of the error `subscribe` returns. See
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
        /// told, and the control would keep showing the old text); alternate two buffers, `set` a copy, or
        /// let the signal do the in-place write itself with `setOwned`.
        pub fn set(self: *Self, v: T) void {
            if (contentEql(T, self.value, v)) return;
            self.value = v;
            self.list.notify();
        }

        /// Assign and notify unconditionally, with no compare. For a caller that has already proved the
        /// value changed (or whose storage the compare in `set` would read after an overwrite): the
        /// caller, not the signal, vouches for the change. Everything else uses `set`.
        pub fn replace(self: *Self, v: T) void {
            self.value = v;
            self.list.notify();
        }

        /// Slice signals only: the in-place write of `new_bytes` into the caller-owned `buf` (valid prefix
        /// `buf[0..len.*]`), the one place that does it right. `new_bytes` is compared with BOTH the bytes
        /// currently in `buf` and `self.get()` BEFORE anything is overwritten (writing into `buf` first
        /// would make a same-length rewrite read equal to itself and never notify); on a real change it
        /// copies into `buf` (clamped to `buf.len`), sets `len.*`, points the value at `buf[0..n]`, and
        /// notifies. An identical write is silent. `new_bytes` may alias `buf`.
        /// Declared only for a `[]const u8` signal: on any other `T` this is `void`, so calling it is a compile
        /// error while a mere reference (the wasm32 check's `refAll`) still compiles.
        pub const setOwned = if (T == []const u8) setOwnedImpl else {};

        fn setOwnedImpl(self: *Self, buf: []u8, len: *usize, new_bytes: []const u8) void {
            const n = @min(new_bytes.len, buf.len);
            const nb = new_bytes[0..n];
            const same_value = std.mem.eql(u8, self.value, nb);
            const same_buf = std.mem.eql(u8, buf[0..@min(len.*, buf.len)], nb);
            if (same_buf and same_value) return;
            @memmove(buf[0..n], nb);
            len.* = n;
            // The value's content is unchanged (only its storage moved): re-point it silently.
            if (same_value) self.value = buf[0..n] else self.replace(buf[0..n]);
        }
    };
}

/// A control's value-or-signal field pair: `local` is the control's own value, `sig` the optional bound
/// source that wins while set. Owns the read-through (`get`), the write-through (`set`), and the
/// bind/unbind discipline once, so a control no longer open-codes `if (self.x_sig) |s| s.get() else self.x`.
pub fn Bound(comptime T: type) type {
    return struct {
        const Self = @This();

        local: T,
        sig: ?*Signal(T) = null,

        pub fn init(v: T) Self {
            return .{ .local = v };
        }

        /// The effective value: the bound signal's when bound, else `local`; passed through `clampFn`
        /// (clamp-at-read) when one is given, so an out-of-range external write never reaches a reader.
        pub fn get(self: *const Self, comptime clampFn: ?*const fn (T) T) T {
            const raw = if (self.sig) |s| s.get() else self.local;
            return if (clampFn) |f| f(raw) else raw;
        }

        /// Write `local` and, when bound, the signal (which notifies its subscribers on a real change).
        pub fn set(self: *Self, v: T) void {
            self.local = v;
            if (self.sig) |s| s.set(v);
        }

        /// Point at `sig` and subscribe `c` at `level`; a prior binding is dropped only on success.
        pub fn bind(self: *Self, c: *Control, sig: *Signal(T), level: Invalidation) SubscribeError!void {
            return bindOptional(T, &self.sig, c, sig, level);
        }

        /// Drop the binding, first copying the signal's current value into `local` so the control keeps
        /// showing what it showed (not a stale mirror from before an external write).
        pub fn unbind(self: *Self, c: *Control) void {
            unbindOptional(T, &self.sig, &self.local, c);
        }

        /// `unbind` for a control that holds several `Bound`s which may share one signal (TimePicker's
        /// hour/minute): `c`'s one subscriber entry is dropped only when no `sibling` is still bound to
        /// the same signal.
        pub fn unbindShared(self: *Self, c: *Control, siblings: []const *const Self) void {
            const s = self.sig orelse return;
            self.local = s.get();
            self.sig = null;
            for (siblings) |sib| if (sib.sig == s) return;
            s.unsubscribe(c);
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
///
/// Returns `error.TooManySubscribers` when `sig` already has `MAX_SUBS` other subscribers; the
/// control's PRIOR binding is then left fully intact (the new signal is subscribed first, and the old
/// one dropped only on success).
pub fn bindOptional(comptime T: type, sig_field: *?*Signal(T), c: *Control, sig: *Signal(T), level: Invalidation) SubscribeError!void {
    if (sig_field.* == sig) {
        // Re-bind of the same signal: drop and re-add (so a level change is honoured); the freed slot
        // guarantees the re-add cannot overflow.
        sig.unsubscribe(c);
        return sig.subscribe(c, level);
    }
    try sig.subscribe(c, level);
    if (sig_field.*) |old| old.unsubscribe(c);
    sig_field.* = sig;
}

/// `bindOptional`'s twin for the C ABI's bind path (c-abi.md §6), which reports a full subscriber list as a status
/// code instead of an error to propagate and keeps the idempotent `trySubscribe` contract: the NEW signal is
/// subscribed first (`error.Full` at `MAX_SUBS` leaves the prior binding fully intact), re-binding the SAME signal
/// must not unsubscribe it (a dead binding), and only then is the prior signal dropped and `sig_field` re-pointed.
/// The caller still invalidates `c` at `level` by hand.
pub fn tryBindOptional(comptime T: type, sig_field: *?*Signal(T), c: *Control, sig: *Signal(T), level: Invalidation) error{Full}!void {
    if (!sig.trySubscribe(c, level)) return error.Full;
    if (sig_field.*) |old| {
        if (old != sig) old.unsubscribe(c);
    }
    sig_field.* = sig;
}

/// Shared body for a control's `unbindX(self)`: drop the binding held in an optional `?*Signal(T)`
/// FIELD (passed by pointer) if one is set, unsubscribing `c`, copying the signal's current value into
/// the control's `local` field (so the control keeps showing it, not a stale mirror from before an
/// external write), and nulling the field. `local` may be a wider type the value coerces into (e.g. a
/// `?usize` selection for a `usize` signal). Pass `null` to skip the copy-back where the value borrows the
/// signal's own storage (TextBlock's text slice would dangle once the signal's owner frees it). See `bindOptional` above for the extraction note.
pub fn unbindOptional(comptime T: type, sig_field: *?*Signal(T), local: anytype, c: *Control) void {
    if (sig_field.*) |s| {
        if (comptime @TypeOf(local) != @TypeOf(null)) local.* = s.get();
        s.unsubscribe(c);
        sig_field.* = null;
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "tryBindOptional: first subscribes the new signal, same-signal rebind keeps it, a switch drops the old, a full list changes nothing" {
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
    var a = Signal(u32).init(0);
    var b = Signal(u32).init(0);
    var field: ?*Signal(u32) = null;
    try tryBindOptional(u32, &field, &c, &a, .visual);
    try testing.expect(field == &a);
    try tryBindOptional(u32, &field, &c, &a, .visual); // same signal: still subscribed
    c.needs_render = false;
    a.set(1);
    try testing.expect(c.needs_render);
    try tryBindOptional(u32, &field, &c, &b, .visual); // switch: `a` dropped
    try testing.expect(field == &b);
    c.needs_render = false;
    a.set(2);
    try testing.expect(!c.needs_render);
    b.set(3);
    try testing.expect(c.needs_render);
    // a full signal refuses and leaves the binding on `b` intact
    var full = Signal(u32).init(0);
    var others: [sub_list.MAX_SUBS]Control = undefined;
    for (&others) |*o| {
        o.* = .{ .vtable = &Stub.vt };
        try full.subscribe(o, .visual);
    }
    try testing.expectError(error.Full, tryBindOptional(u32, &field, &c, &full, .visual));
    try testing.expect(field == &b);
}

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
    try sig.subscribe(&c, .visual);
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
    try sig.subscribe(&c, .visual);
    try sig.subscribe(&c, .visual); // idempotent ⇒ still one entry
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
    try bindOptional(u32, &field, &c, &sig, .visual);
    try testing.expectEqual(@as(usize, 1), sig.list.n_subs);
    try testing.expect(field == &sig);
}

test "bindOptional: re-binding unsubscribes the OLD signal first (no stale subscriber)" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig_a = Signal(u32).init(1);
    var sig_b = Signal(u32).init(2);
    var field: ?*Signal(u32) = null;
    try bindOptional(u32, &field, &c, &sig_a, .visual);
    try bindOptional(u32, &field, &c, &sig_b, .visual);
    try testing.expectEqual(@as(usize, 0), sig_a.list.n_subs); // old binding dropped
    try testing.expectEqual(@as(usize, 1), sig_b.list.n_subs);
    try testing.expect(field == &sig_b);
}

test "bindOptional: a full new signal errors and the control's prior binding survives" {
    var c = Control{ .vtable = &@import("nop_control.zig").nop_vtable };
    var old = Signal(u32).init(0);
    var full = Signal(u32).init(0);
    var others: [sub_list.MAX_SUBS]Control = undefined;
    for (&others) |*o| {
        o.* = Control{ .vtable = &@import("nop_control.zig").nop_vtable };
        try full.subscribe(o, .visual);
    }
    var field: ?*Signal(u32) = null;
    try bindOptional(u32, &field, &c, &old, .visual);
    try testing.expectError(error.TooManySubscribers, bindOptional(u32, &field, &c, &full, .visual));
    try testing.expect(field.? == &old);
    c.needs_render = false;
    old.set(1);
    try testing.expect(c.needs_render); // still subscribed to the old signal
}

test "unbindOptional: unsubscribes and nulls the field; a no-op on an already-null field" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(1);
    var field: ?*Signal(u32) = null;
    var local: u32 = 0;
    try bindOptional(u32, &field, &c, &sig, .visual);
    unbindOptional(u32, &field, &local, &c);
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
    try testing.expect(field == null);
    unbindOptional(u32, &field, &local, &c); // already null ⇒ no crash, no-op
    try testing.expect(field == null);
}

test "unbindOptional: copies the signal's current value into the local field before nulling" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(1);
    var field: ?*Signal(u32) = null;
    var local: u32 = 1;
    try bindOptional(u32, &field, &c, &sig, .visual);
    sig.set(7); // external write; the control's own mirror is still 1
    unbindOptional(u32, &field, &local, &c);
    try testing.expectEqual(@as(u32, 7), local);
}

test "Signal.setOwned: a value already equal to the write notifies nothing, even when buf differs" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal([]const u8).init("cd");
    try sig.subscribe(&c, .visual);
    var buf: [8]u8 = undefined;
    var len: usize = 0;
    c.needs_render = false;
    sig.setOwned(&buf, &len, "cd");
    try testing.expect(!c.needs_render);
    try testing.expectEqualStrings("cd", sig.get());
    try testing.expectEqualStrings("cd", buf[0..len]); // buf and len follow, silently
}

test "Signal.setOwned: a same-length different write notifies; an identical write does not" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal([]const u8).init("");
    try sig.subscribe(&c, .visual);
    var buf: [16]u8 = undefined;
    var len: usize = 0;
    c.needs_render = false;
    sig.setOwned(&buf, &len, "ls");
    try testing.expect(c.needs_render);
    try testing.expectEqualStrings("ls", sig.get());
    c.needs_render = false;
    sig.setOwned(&buf, &len, "cd"); // same length, signal value aliases buf
    try testing.expect(c.needs_render);
    try testing.expectEqualStrings("cd", sig.get());
    c.needs_render = false;
    sig.setOwned(&buf, &len, "cd"); // identical
    try testing.expect(!c.needs_render);
    sig.setOwned(&buf, &len, "a-much-longer-line-than-the-buffer"); // clamped to buf.len
    try testing.expectEqual(@as(usize, 16), sig.get().len);
}

test "Signal.replace: assigns and notifies without comparing" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(3);
    try sig.subscribe(&c, .visual);
    c.needs_render = false;
    sig.replace(3);
    try testing.expect(c.needs_render);
}

fn clampTo10(v: u32) u32 {
    return @min(v, 10);
}

test "Bound: get reads through the signal (clamped on request); set writes both; unbind keeps the value" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(50);
    var b = Bound(u32).init(1);
    try testing.expectEqual(@as(u32, 1), b.get(null));
    try b.bind(&c, &sig, .visual);
    try testing.expectEqual(@as(u32, 50), b.get(null));
    try testing.expectEqual(@as(u32, 10), b.get(&clampTo10));
    c.needs_render = false;
    b.set(4);
    try testing.expect(c.needs_render);
    try testing.expectEqual(@as(u32, 4), sig.get());
    sig.set(9);
    b.unbind(&c);
    try testing.expectEqual(@as(u32, 9), b.local);
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
}

test "Bound.unbindShared: two Bounds on one control and one signal; unbinding one keeps the other subscribed" {
    var c = Control{ .vtable = &StubForBind.vt };
    var sig = Signal(u32).init(0);
    var hour = Bound(u32).init(0);
    var minute = Bound(u32).init(0);
    try hour.bind(&c, &sig, .visual);
    try minute.bind(&c, &sig, .visual);
    try testing.expectEqual(@as(usize, 1), sig.list.n_subs); // one entry keyed by the control
    hour.unbindShared(&c, &.{&minute});
    try testing.expectEqual(@as(usize, 1), sig.list.n_subs);
    c.needs_render = false;
    sig.set(5);
    try testing.expect(c.needs_render); // minute still invalidates
    minute.unbindShared(&c, &.{&hour});
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
}
