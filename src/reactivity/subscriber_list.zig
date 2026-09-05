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

pub fn SubscriberList(comptime MAX: usize) type {
    return struct {
        const Self = @This();

        subs: [MAX]struct { control: *Control, level: Invalidation } = undefined,
        n_subs: usize = 0,

        /// Register an explicit dependency: `c` will be invalidated at `level` on the next `notify`.
        /// Idempotent — re-subscribing the same `(control, level)` pair is a no-op. A genuine overflow
        /// past `MAX` distinct subscribers is a bug, asserted (loud in Debug/ReleaseSafe) rather than
        /// silently dropped.
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) void {
            for (self.subs[0..self.n_subs]) |s| if (s.control == c and s.level == level) return;
            std.debug.assert(self.n_subs < MAX);
            self.subs[self.n_subs] = .{ .control = c, .level = level };
            self.n_subs += 1;
        }

        /// Bool-returning twin of `subscribe`, for a caller that cannot tolerate the assert (the C ABI:
        /// a foreign caller can drive an arbitrary number of binds, so overflow must be a status code,
        /// never a process abort — c-abi.md §6, `PRISM_ERR_FULL` at `PRISM_MAX_SUBS`). Idempotent
        /// identically to `subscribe`: re-subscribing an existing `(control, level)` pair succeeds
        /// without consuming a new slot even when `n_subs == MAX` already (so the idempotent re-bind of
        /// an already-subscribed control at exactly `MAX` is never wrongly rejected). `subscribe` itself
        /// is UNCHANGED for Zig callers, which treat overflow as a bug, not a runtime condition.
        pub fn trySubscribe(self: *Self, c: *Control, level: Invalidation) bool {
            for (self.subs[0..self.n_subs]) |s| if (s.control == c and s.level == level) return true;
            if (self.n_subs >= MAX) return false;
            self.subs[self.n_subs] = .{ .control = c, .level = level };
            self.n_subs += 1;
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
    list.subscribe(&c, .visual);
    list.subscribe(&c, .visual); // idempotent ⇒ still one entry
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

test "SubscriberList: notify invalidates every registered subscriber at its own level" {
    var list = SubscriberList(4){};
    var a = TestStub.ctrl();
    var b = TestStub.ctrl();
    list.subscribe(&a, .visual);
    list.subscribe(&b, .measure);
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
