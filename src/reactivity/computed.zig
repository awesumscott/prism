//! `Computed(T)` — a memoised derived signal following the EXPLICIT-deps model.
//!
//! Built from a compute function plus an opaque context pointer (typically the struct that owns the
//! source `Signal`s); sources are declared by the caller, never auto-tracked. Attach each source with
//! `subscribeComputed(&source, &computed)` and detach with `unsubscribeComputed` on teardown. When a
//! source changes, the cached value is recomputed immediately; if it differs, every Control subscriber
//! is invalidated — the same notification semantics as `Signal.set`. `get` computes lazily the first
//! time (the Computed starts dirty).
//!
//! Design decisions:
//! • `Computed` is a separate type (not a `Signal.derived` factory) so the type is inspectable and the
//!   two lifetimes (the Computed struct + the source subscriptions) are explicit.
//! • An embedded synthetic `Control` (the "stub") is what source Signals subscribe to. Its
//!   `on_invalidate` callback is the bridge: `Signal.set` calls `stub.invalidate`, which calls
//!   `on_invalidate`, which recomputes + fans out to Computed's own subscribers.
//! • A source that fires WHILE the compute function runs (an impure compute) marks the Computed dirty;
//!   the recompute loop re-runs it (bounded by `MAX_RECOMPUTE`) so the cached value never goes stale
//!   and subscribers hear about the settled result.
//! • Subscriber capacity is `subscriber_list.MAX_SUBS` (shared with Signal); the next `subscribe`
//!   returns `error.TooManySubscribers`.
//! • No allocator: all storage is inline in the struct, matching Signal.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;
const LayoutContext = core.LayoutContext;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Signal = @import("signal.zig").Signal;
const sub_list = @import("subscriber_list.zig");
const SubscriberList = sub_list.SubscriberList;
const contentEql = sub_list.contentEql;
const nop_vtable = @import("nop_control.zig").nop_vtable;

/// Bound on re-runs of the compute function when a source fires during it (an impure compute).
const MAX_RECOMPUTE = 4;

pub fn Computed(comptime T: type) type {
    return struct {
        const Self = @This();

        // ── state ────────────────────────────────────────────────────────────────────────────────
        cached: T,
        dirty: bool = true, // start dirty so the first get() always computes
        computing: bool = false, // re-entrancy guard (source changes while computing)
        /// How many times a compute fn kept firing its own source past `MAX_RECOMPUTE` re-runs (a
        /// counter, not a log: `std.log` pulls `std.Io` into the freestanding wasm build).
        exhausted: u32 = 0,

        // ── subscribers (Controls that bind to this Computed, same as Signal) ────────────────────
        list: SubscriberList(sub_list.MAX_SUBS) = .{},

        // ── source binding ───────────────────────────────────────────────────────────────────────
        // Sources are stored as type-erased pointers to avoid a comptime tuple of varying Signal
        // types.  The compute fn receives a pointer to Self and calls get() on whatever sources
        // it captured by pointer in its own closure — this is the same capture pattern used
        // throughout prism (fn + opaque ctx pointer).
        compute_fn: *const fn (ctx: ?*anyopaque) T,
        compute_ctx: ?*anyopaque,

        // Stub Control embedded in Self.  Source Signals subscribe to this; its on_invalidate
        // hook calls _on_source_changed which recomputes + fans out. The stub is never rendered/
        // measured/arranged, so it carries the shared no-op vtable (`nop_control.zig`).
        _stub: Control = .{ .vtable = &nop_vtable },

        // ── init ─────────────────────────────────────────────────────────────────────────────────

        /// Create a Computed.  `compute_fn` should be a pure function that reads source values and
        /// returns a derived T.  `compute_ctx` is threaded into it as an opaque context pointer
        /// (typically a pointer to the owning struct that holds the source Signals).
        ///
        /// Attach sources afterwards with `subscribeComputed`.
        pub fn init(initial: T, compute_fn: *const fn (ctx: ?*anyopaque) T, compute_ctx: ?*anyopaque) Self {
            return .{
                .cached = initial,
                .dirty = true,
                .compute_fn = compute_fn,
                .compute_ctx = compute_ctx,
                ._stub = .{
                    .vtable = &nop_vtable,
                    .on_invalidate = _on_source_changed,
                },
            };
        }

        // ── reactive interface ───────────────────────────────────────────────────────────────────

        /// Return the current derived value, recomputing if dirty.
        pub fn get(self: *Self) T {
            if (self.dirty) {
                self.cached = self.compute_fn(self.compute_ctx);
                self.dirty = false;
            }
            return self.cached;
        }

        /// Subscribe a Control to this Computed.  When the derived value changes (a source fired),
        /// `c` is invalidated at `level`.  Idempotent (same pair → no duplicate).
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) sub_list.SubscribeError!void {
            return self.list.subscribe(c, level);
        }

        /// Drop all subscriptions for `c` (swap-remove).  Call on View teardown.
        pub fn unsubscribe(self: *Self, c: *Control) void {
            self.list.unsubscribe(c);
        }

        // ── internal: the stub's on_invalidate callback ──────────────────────────────────────────

        fn _on_source_changed(stub: *Control) void {
            // Recover the Computed from the embedded stub field.
            const self: *Self = @fieldParentPtr("_stub", stub);

            // Re-entrancy guard: a source firing while we're computing (an impure compute fn) only marks
            // dirty; the loop below picks it up once the running compute returns.
            if (self.computing) {
                self.dirty = true;
                return;
            }

            self.computing = true;
            self.dirty = false;
            var new_val = self.compute_fn(self.compute_ctx);
            var rounds: usize = 0;
            while (self.dirty and rounds < MAX_RECOMPUTE) : (rounds += 1) {
                self.dirty = false;
                new_val = self.compute_fn(self.compute_ctx);
            }
            if (self.dirty) self.exhausted += 1; // kept firing its own source: settle on the last value
            self.computing = false;

            // Memoization: only fan out if the value actually changed.
            if (contentEql(T, self.cached, new_val)) {
                self.dirty = false;
                return;
            }
            self.cached = new_val;
            self.dirty = false;

            // Fan out to Control subscribers — same as Signal.set.
            self.list.notify();
        }
    };
}

/// Convenience methods that let a `Signal(T)` subscribe a `Computed` stub without the caller
/// having to access `._stub` directly.  Attached to Signal via comptime extension would require
/// signal.zig to import computed.zig (circular).  We provide free functions instead; callers use:
///
///   subscribeComputed(&my_sig, &my_computed);
///   unsubscribeComputed(&my_sig, &my_computed);
///
pub fn subscribeComputed(sig: anytype, comp: anytype) sub_list.SubscribeError!void {
    return sig.subscribe(&comp._stub, .visual);
}
pub fn unsubscribeComputed(sig: anytype, comp: anytype) void {
    sig.unsubscribe(&comp._stub);
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

// Helper: a stub Control for test assertions.
const TestStub = struct {
    fn measure(_: *Control, _: Size, _: LayoutContext) Size {
        return .{};
    }
    fn arrange(_: *Control, _: Rect) void {}
    fn render(_: *const Control, _: *Surface) void {}
    fn children(_: *const Control) []const *Control {
        return &.{};
    }
    const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children };
    fn ctrl() Control {
        return .{ .vtable = &vt };
    }
};

test "Computed: a source fired by an impure compute fn is recomputed, not left stale" {
    var src = Signal(u32).init(0);
    var fired = false;
    const Ctx = struct { src: *Signal(u32), fired: *bool };
    var ctx = Ctx{ .src = &src, .fired = &fired };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            const v = cx.src.get();
            if (!cx.fired.* and v == 1) {
                cx.fired.* = true;
                cx.src.set(v + 1); // impure: writes its own source once
            }
            return v * 2;
        }
    }.f;
    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&src, &comp);
    var c = TestStub.ctrl();
    try comp.subscribe(&c, .visual);
    _ = comp.get();
    c.needs_render = false;
    src.set(1);
    try testing.expect(c.needs_render);
    try testing.expectEqual(@as(u32, 4), comp.get()); // settled on the post-write source, not the stale 2
    unsubscribeComputed(&src, &comp);
}

test "Computed: derives value from a single source; recomputes on change" {
    var src = Signal(u32).init(10);

    const Ctx = struct { src: *Signal(u32) };
    var ctx = Ctx{ .src = &src };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            return cx.src.get() * 2;
        }
    }.f;

    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&src, &comp);

    // First get recomputes (dirty on init).
    try testing.expectEqual(@as(u32, 20), comp.get());

    // Source changes → derived changes.
    src.set(5);
    try testing.expectEqual(@as(u32, 10), comp.get());

    // Source unchanged (same value) → no recompute — still 10.
    src.set(5);
    try testing.expectEqual(@as(u32, 10), comp.get());

    unsubscribeComputed(&src, &comp);
}

test "Computed: memoisation — no recompute when source value is unchanged" {
    var src = Signal(u32).init(7);

    var recompute_count: u32 = 0;
    const Ctx = struct { src: *Signal(u32), count: *u32 };
    var ctx = Ctx{ .src = &src, .count = &recompute_count };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            cx.count.* += 1;
            return cx.src.get();
        }
    }.f;

    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&src, &comp);

    _ = comp.get(); // recomputes once (dirty on init)
    const after_first = recompute_count;

    // No-op set: value unchanged → no recompute.
    src.set(7);
    _ = comp.get();
    try testing.expectEqual(after_first, recompute_count);

    // Real change → exactly one recompute.
    src.set(99);
    _ = comp.get();
    try testing.expectEqual(after_first + 1, recompute_count);

    unsubscribeComputed(&src, &comp);
}

test "Computed: multi-source derive" {
    var a = Signal(u32).init(3);
    var b = Signal(u32).init(4);

    const Ctx = struct { a: *Signal(u32), b: *Signal(u32) };
    var ctx = Ctx{ .a = &a, .b = &b };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            return cx.a.get() + cx.b.get();
        }
    }.f;

    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&a, &comp);
    try subscribeComputed(&b, &comp);

    try testing.expectEqual(@as(u32, 7), comp.get()); // 3+4

    a.set(10);
    try testing.expectEqual(@as(u32, 14), comp.get()); // 10+4

    b.set(1);
    try testing.expectEqual(@as(u32, 11), comp.get()); // 10+1

    unsubscribeComputed(&a, &comp);
    unsubscribeComputed(&b, &comp);
}

test "Computed: Control subscriber is invalidated when value changes; silent when unchanged" {
    var src = Signal(u32).init(1);

    const Ctx = struct { src: *Signal(u32) };
    var ctx = Ctx{ .src = &src };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            return cx.src.get();
        }
    }.f;

    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&src, &comp);

    var c = TestStub.ctrl();
    try comp.subscribe(&c, .visual);

    c.needs_render = false;

    // Source unchanged → no invalidation through Computed.
    src.set(1);
    try testing.expect(!c.needs_render);

    // Source changed → Computed recomputes, fans out, Control invalidated.
    src.set(2);
    try testing.expect(c.needs_render);

    unsubscribeComputed(&src, &comp);
    comp.unsubscribe(&c);
}

test "Computed: teardown — unsubscribe from source stops invalidation" {
    var src = Signal(u32).init(0);

    const Ctx = struct { src: *Signal(u32) };
    var ctx = Ctx{ .src = &src };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            return cx.src.get();
        }
    }.f;

    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&src, &comp);

    var c = TestStub.ctrl();
    try comp.subscribe(&c, .visual);

    // Wire + verify it works.
    src.set(5);
    try testing.expect(c.needs_render);

    // Unwire from source.
    unsubscribeComputed(&src, &comp);
    c.needs_render = false;

    // Source fires, but Computed is no longer subscribed → Control not invalidated.
    src.set(99);
    try testing.expect(!c.needs_render);
}

test "Computed: unrelated source change does not invalidate subscriber" {
    var used = Signal(u32).init(1);
    var unrelated = Signal(u32).init(0);

    const Ctx = struct { src: *Signal(u32) };
    var ctx = Ctx{ .src = &used };
    const compute = struct {
        fn f(c: ?*anyopaque) u32 {
            const cx: *Ctx = @ptrCast(@alignCast(c));
            return cx.src.get() * 10;
        }
    }.f;

    var comp = Computed(u32).init(0, compute, &ctx);
    try subscribeComputed(&used, &comp); // only subscribed to `used`, not `unrelated`

    var c = TestStub.ctrl();
    try comp.subscribe(&c, .visual);

    c.needs_render = false;
    _ = comp.get(); // prime the cache: 10

    // Changing the unrelated signal has no path to Computed.
    unrelated.set(999);
    try testing.expect(!c.needs_render);
    try testing.expectEqual(@as(u32, 10), comp.get());

    // Changing the used signal does fire.
    used.set(3);
    try testing.expect(c.needs_render);

    unsubscribeComputed(&used, &comp);
}
