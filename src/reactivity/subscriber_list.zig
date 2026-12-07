//! `SubscriberList(MAX)` — the Control-subscriber bookkeeping every reactive primitive shares: a
//! fixed array of `(Control, Invalidation-level)` pairs, idempotent `subscribe`, swap-remove
//! `unsubscribe`, and a `notify` fan-out. `Signal(T)` and `Computed(T)` each embed one instead of
//! open-coding the array + three functions themselves (extracted 2026-08-03, reuse sweep — the two
//! copies were byte-identical). `contentEql` is the paired value-equality helper both primitives
//! use to decide whether a write actually changed (and so whether to `notify`).

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;

/// Default per-signal subscriber capacity: UI signals have a handful of bindings; a fixed set means no
/// allocation. The one declaration `Signal` and `Computed` (and, via the C header, `PRISM_MAX_SUBS`) mirror.
pub const MAX_SUBS = 16;

/// Returned by `subscribe` (and every `bindX` / `bindOptional` built on it) when a subscriber list
/// already holds `MAX` distinct `(control, level)` pairs.
pub const SubscribeError = error{TooManySubscribers};

pub fn SubscriberList(comptime MAX: usize) type {
    return struct {
        const Self = @This();

        subs: [MAX]struct { control: *Control, level: Invalidation } = undefined,
        n_subs: usize = 0,

        /// Register an explicit dependency: `c` will be invalidated at `level` on the next `notify`.
        /// Idempotent — re-subscribing the same `(control, level)` pair is a no-op (and succeeds even
        /// when the list is full). A genuinely new subscriber past `MAX` returns
        /// `error.TooManySubscribers` and leaves the list untouched: the 17th `bindX` on one shared
        /// signal is reachable from ordinary app code, so it is an error, never an assert or an
        /// out-of-bounds write.
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) SubscribeError!void {
            for (self.subs[0..self.n_subs]) |s| if (s.control == c and s.level == level) return;
            if (self.n_subs >= MAX) return error.TooManySubscribers;
            self.subs[self.n_subs] = .{ .control = c, .level = level };
            self.n_subs += 1;
        }

        /// Bool-returning form of `subscribe` for the C ABI (a foreign caller drives an arbitrary number
        /// of binds, so overflow is a status code — c-abi.md §6, `PRISM_ERR_FULL` at `PRISM_MAX_SUBS`).
        /// Same idempotence contract as `subscribe`: re-subscribing an existing pair succeeds at `MAX`.
        pub fn trySubscribe(self: *Self, c: *Control, level: Invalidation) bool {
            self.subscribe(c, level) catch return false;
            return true;
        }

        /// Drop every subscription for `c` (swap-remove). Called on teardown so a freed control is
        /// never invalidated through a dangling pointer.
        pub fn unsubscribe(self: *Self, c: *Control) void {
            var i: usize = 0;
            while (i < self.n_subs) {
                if (self.subs[i].control == c) {
                    self.subs[i] = self.subs[self.n_subs - 1];
                    self.n_subs -= 1;
                } else i += 1;
            }
        }

        /// Invalidate every subscriber at its registered level — the fan-out a real value change
        /// performs.
        pub fn notify(self: *const Self) void {
            for (self.subs[0..self.n_subs]) |s| s.control.invalidate(s.level);
        }
    };
}

/// Content-aware equality for a reactive value: a slice (`[]const u8` etc.) compares its BYTES so a
/// same-text rebuild doesn't spuriously invalidate subscribers; every other type uses `std.meta.eql`.
pub fn contentEql(comptime T: type, a: T, b: T) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| if (p.size == .slice) std.mem.eql(p.child, a, b) else a == b,
        else => std.meta.eql(a, b),
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

const TestStub = struct {
    fn measure(_: *Control, _: core.Size, _: core.LayoutContext) core.Size {
        return .{};
    }
    fn arrange(_: *Control, _: core.Rect) void {}
    fn render(_: *const Control, _: *core.Surface) void {}
    fn children(_: *const Control) []const *Control {
        return &.{};
    }
    const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children };
    fn ctrl() Control {
        return .{ .vtable = &vt };
    }
};

test "SubscriberList: subscribe is idempotent; unsubscribe swap-removes" {
    var list = SubscriberList(4){};
    var c = TestStub.ctrl();
    try list.subscribe(&c, .visual);
    try list.subscribe(&c, .visual); // idempotent ⇒ still one entry
    try testing.expectEqual(@as(usize, 1), list.n_subs);
    list.unsubscribe(&c);
    try testing.expectEqual(@as(usize, 0), list.n_subs);
}

test "SubscriberList: trySubscribe succeeds up to MAX, is idempotent at MAX, then fails" {
    var list = SubscriberList(2){};
    var a = TestStub.ctrl();
    var b = TestStub.ctrl();
    var c = TestStub.ctrl();
    try testing.expect(list.trySubscribe(&a, .visual));
    try testing.expect(list.trySubscribe(&b, .visual));
    try testing.expectEqual(@as(usize, 2), list.n_subs);
    try testing.expect(list.trySubscribe(&a, .visual)); // idempotent re-bind at MAX ⇒ still succeeds
    try testing.expectEqual(@as(usize, 2), list.n_subs);
    try testing.expect(!list.trySubscribe(&c, .visual)); // a genuinely NEW subscriber past MAX ⇒ false
    try testing.expectEqual(@as(usize, 2), list.n_subs); // rejected, not partially applied
}

test "SubscriberList: subscribe past MAX returns TooManySubscribers and leaves the list unchanged" {
    var list = SubscriberList(MAX_SUBS){};
    var ctrls: [MAX_SUBS + 1]Control = undefined;
    for (&ctrls) |*c| c.* = TestStub.ctrl();
    for (ctrls[0..MAX_SUBS]) |*c| try list.subscribe(c, .visual);
    try testing.expectEqual(@as(usize, MAX_SUBS), list.n_subs);
    try testing.expectError(error.TooManySubscribers, list.subscribe(&ctrls[MAX_SUBS], .visual));
    try testing.expectEqual(@as(usize, MAX_SUBS), list.n_subs);
    try list.subscribe(&ctrls[0], .visual); // idempotent re-subscribe at MAX still succeeds
    try testing.expectEqual(@as(usize, MAX_SUBS), list.n_subs);
    for (&ctrls) |*c| c.needs_render = false;
    list.notify();
    for (ctrls[0..MAX_SUBS]) |c| try testing.expect(c.needs_render);
    try testing.expect(!ctrls[MAX_SUBS].needs_render);
}

test "SubscriberList: notify invalidates every registered subscriber at its own level" {
    var list = SubscriberList(4){};
    var a = TestStub.ctrl();
    var b = TestStub.ctrl();
    try list.subscribe(&a, .visual);
    try list.subscribe(&b, .measure);
    a.needs_render = false;
    b.needs_measure = false;
    list.notify();
    try testing.expect(a.needs_render);
    try testing.expect(b.needs_measure);
}

test "contentEql: slices compare content, not pointer identity; other types use meta.eql" {
    const s1: []const u8 = "hi";
    var buf = [_]u8{ 'h', 'i' };
    const s2: []const u8 = buf[0..];
    try testing.expect(contentEql([]const u8, s1, s2)); // same bytes, different backing memory
    try testing.expect(contentEql(u32, 7, 7));
    try testing.expect(!contentEql(u32, 7, 8));
}
