//! `ClampedIndex` — the position model Pagination (pages) and Stepper (steps) share: a zero-based index
//! into `[0, count)` that is either the control's own (`b.local`) or read through a bound `Signal(usize)`
//! (`b.sig`), always clamped on read so an out-of-range external write never reaches a reader.
//!
//! `count` is always >= 1 (0 counts as 1). `set` / `next` / `prev` / `setCount` run the invalidate-and-notify
//! tail once: a real change invalidates the control at the level the control names and fires `on_change`;
//! a no-op fires nothing. `on_change` stays on each control (its public field, what the C ABI points at).

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const reactivity = @import("../reactivity/reactivity.zig");
const Signal = reactivity.Signal;
const Bound = reactivity.Bound;

/// The `usize` change callback Pagination and Stepper carry.
pub const OnChange = ?*const fn (*Control, index: usize, ctx: ?*anyopaque) void;

pub const ClampedIndex = struct {
    /// Total number of positions, always >= 1. Read freely; written only by `init` and `setCount`, which
    /// keep the index inside it.
    count: usize,
    b: Bound(usize),

    /// `count` of 0 counts as 1; `current` is clamped into `[0, count - 1]`.
    pub fn init(count: usize, current: usize) ClampedIndex {
        const n = @max(count, 1);
        return .{ .count = n, .b = Bound(usize).init(@min(current, n - 1)) };
    }

    /// The effective index, always inside `[0, count)`.
    pub fn get(self: *const ClampedIndex) usize {
        return @min(self.b.get(null), self.count - 1);
    }

    /// Store `v` clamped (locally and, when bound, through the signal). Returns the new index when it
    /// differs from the one `get` returned before, else null.
    pub fn set(self: *ClampedIndex, v: usize) ?usize {
        const old = self.get();
        const nv = @min(v, self.count - 1);
        self.b.set(nv);
        return if (nv != old) nv else null;
    }

    /// `set`, then on a real change invalidate `c` at `level` and run `on_change`.
    pub fn setNotify(self: *ClampedIndex, c: *Control, level: core.Invalidation, on_change: OnChange, v: usize) void {
        const nv = self.set(v) orelse return;
        c.invalidate(level);
        if (on_change) |h| h(c, nv, c.ctx);
    }

    /// One position forward / back; at the end it does nothing.
    pub fn next(self: *ClampedIndex, c: *Control, level: core.Invalidation, on_change: OnChange) void {
        const cur = self.get();
        if (cur + 1 < self.count) self.setNotify(c, level, on_change, cur + 1);
    }
    pub fn prev(self: *ClampedIndex, c: *Control, level: core.Invalidation, on_change: OnChange) void {
        const cur = self.get();
        if (cur > 0) self.setNotify(c, level, on_change, cur - 1);
    }

    /// Change the count (0 counts as 1), clamping the index into the new range: invalidates `c` at
    /// `.measure`, and a clamped index fires `on_change` like any other change. An unchanged count is a no-op.
    pub fn setCount(self: *ClampedIndex, c: *Control, on_change: OnChange, n: usize) void {
        const count = @max(n, 1);
        if (count == self.count) return;
        const old = self.get();
        self.count = count;
        c.invalidate(.measure);
        const now = self.get();
        if (now != old) {
            self.b.set(now);
            if (on_change) |h| h(c, now, c.ctx);
        }
    }

    /// Bind `sig` (subscribing `c` at `level`); a prior binding is dropped only on success.
    pub fn bind(self: *ClampedIndex, c: *Control, sig: *Signal(usize), level: core.Invalidation) error{TooManySubscribers}!void {
        try self.b.bind(c, sig, level);
        self.b.local = @min(sig.get(), self.count - 1);
    }

    /// Drop the binding; the control keeps the (clamped) index it showed.
    pub fn unbind(self: *ClampedIndex, c: *Control) void {
        self.b.unbind(c);
        self.b.local = self.get();
    }
};

const testing = std.testing;
const nop_vtable = @import("../reactivity/nop_control.zig").nop_vtable;

const Probe = struct {
    var n: u32 = 0;
    var last: usize = 99;
    fn cb(_: *Control, v: usize, _: ?*anyopaque) void {
        n += 1;
        last = v;
    }
    fn reset() void {
        n = 0;
        last = 99;
    }
};

test "ClampedIndex: init normalises, set clamps and reports a change once, next/prev stop at the ends" {
    Probe.reset();
    var c = Control{ .vtable = &nop_vtable };
    var ix = ClampedIndex.init(0, 5);
    try testing.expectEqual(@as(usize, 1), ix.count);
    try testing.expectEqual(@as(usize, 0), ix.get());
    ix.setCount(&c, Probe.cb, 4);
    try testing.expectEqual(@as(?usize, 3), ix.set(99));
    try testing.expectEqual(@as(?usize, null), ix.set(3));
    ix.next(&c, .visual, Probe.cb);
    try testing.expectEqual(@as(u32, 0), Probe.n);
    ix.prev(&c, .visual, Probe.cb);
    try testing.expectEqual(@as(usize, 2), ix.get());
    try testing.expectEqual(@as(u32, 1), Probe.n);
}

test "ClampedIndex: a bound signal written past the end reads clamped; set writes through; unbind keeps the clamped index" {
    var c = Control{ .vtable = &nop_vtable };
    var ix = ClampedIndex.init(5, 1);
    var sig = Signal(usize).init(2);
    try ix.bind(&c, &sig, .visual);
    try testing.expectEqual(@as(usize, 2), ix.get());
    sig.set(1000);
    try testing.expectEqual(@as(usize, 4), ix.get());
    ix.setNotify(&c, .visual, null, 3);
    try testing.expectEqual(@as(usize, 3), sig.get());
    sig.set(1000);
    ix.unbind(&c);
    try testing.expectEqual(@as(usize, 4), ix.get());
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
}

test "ClampedIndex.setCount: shrinking past the index clamps it, writes the signal and fires on_change once" {
    Probe.reset();
    var c = Control{ .vtable = &nop_vtable };
    var ix = ClampedIndex.init(10, 8);
    var sig = Signal(usize).init(8);
    try ix.bind(&c, &sig, .visual);
    ix.setCount(&c, Probe.cb, 3);
    try testing.expectEqual(@as(usize, 2), ix.get());
    try testing.expectEqual(@as(usize, 2), sig.get());
    try testing.expectEqual(@as(u32, 1), Probe.n);
    ix.setCount(&c, Probe.cb, 3);
    try testing.expectEqual(@as(u32, 1), Probe.n);
}
