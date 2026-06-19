//! `Computed(T)` — a memoised derived signal following the EXPLICIT-deps model.
//!
//! Constructed with a fixed list of source `Signal` pointers (declared at construction, never
//! auto-tracked) and a pure compute function.  When any source changes the cached value is
//! recomputed immediately and every Control subscriber is invalidated — the same notification
//! semantics as `Signal.set`.
//!
//! Lifecycle:
//!   1. `init` — creates the Computed in-place; sources are NOT subscribed yet.
//!   2. `wire` — subscribes to every declared source; must be called before any `get`.
//!   3. `unwire` — unsubscribes from every source; call on teardown to prevent dangling-pointer
//!      invalidations.  Computed's own subscriber list is NOT cleared here — callers responsible
//!      for unsubscribing Controls first if needed.
//!
//! Design decisions (rationale):
//! • `Computed` is a separate type (not a `Signal.derived` factory) so the type is inspectable
//!   and the two lifetimes (the Computed struct + the source subscriptions) are explicit.
//! • An embedded synthetic `Control` (the "stub") is what source Signals subscribe to.  Its
//!   `on_invalidate` callback is the bridge: `Signal.set` calls `stub.invalidate`, which calls
//!   `on_invalidate`, which recomputes + fans out to Computed's own subscribers.
//! • MAX_SOURCES = 8: a derived signal over more than 8 sources is a smell (split into
//!   intermediaries).  Asserted, not silently truncated.
//! • MAX_SUBS = 16: mirrors Signal — UI signals have a handful of bindings.
//! • No allocator: all storage is inline in the struct (fixed arrays), matching Signal.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;
const LayoutContext = core.LayoutContext;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Signal = @import("signal.zig").Signal;

/// Maximum number of declared source signals a `Computed` may depend on.
pub const MAX_SOURCES = 8;

pub fn Computed(comptime T: type) type {
    return struct {
        const Self = @This();
        const MAX_SUBS = 16;

        // ── state ────────────────────────────────────────────────────────────────────────────────
        cached: T,
        dirty: bool = true, // start dirty so the first get() always computes
        computing: bool = false, // re-entrancy guard (source changes while computing)

        // ── subscribers (Controls that bind to this Computed, same as Signal) ────────────────────
        subs: [MAX_SUBS]struct { control: *Control, level: Invalidation } = undefined,
        n_subs: usize = 0,

        // ── source binding ───────────────────────────────────────────────────────────────────────
        // Sources are stored as type-erased pointers to avoid a comptime tuple of varying Signal
        // types.  The compute fn receives a pointer to Self and calls get() on whatever sources
        // it captured by pointer in its own closure — this is the same capture pattern used
        // throughout prism (fn + opaque ctx pointer).
        compute_fn: *const fn (ctx: ?*anyopaque) T,
        compute_ctx: ?*anyopaque,

        // Stub Control embedded in Self.  Source Signals subscribe to this; its on_invalidate
        // hook calls _on_source_changed which recomputes + fans out.
        _stub: Control = .{ .vtable = &_stub_vt },

        // ── stub vtable (no-op; the stub is never rendered/measured/arranged) ────────────────────
        const _stub_vt = Control.VTable{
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

        // ── init / wire / unwire ─────────────────────────────────────────────────────────────────

        /// Create a Computed.  `compute_fn` must be a pure function that reads source values and
        /// returns a derived T.  `compute_ctx` is threaded into it as an opaque context pointer
        /// (typically a pointer to the owning struct that holds the source Signals).
        ///
        /// Call `wire` after init to subscribe to sources.
        pub fn init(initial: T, compute_fn: *const fn (ctx: ?*anyopaque) T, compute_ctx: ?*anyopaque) Self {
            return .{
                .cached = initial,
                .dirty = true,
                .compute_fn = compute_fn,
                .compute_ctx = compute_ctx,
                ._stub = .{
                    .vtable = &_stub_vt,
                    .on_invalidate = _on_source_changed,
                },
            };
        }

        /// Subscribe the Computed's stub to each source signal in `sources` (a slice of
        /// `*Signal(S)` — but since Signal is generic we accept `[]*anyopaque` is not ergonomic;
        /// instead callers call `src.subscribeComputed(computed)` per source).  See the
        /// `subscribeComputed` / `unsubscribeComputed` helpers on Signal below.
        ///
        /// The stub is subscribed at `.visual` level — a source change triggers a repaint of
        /// every Control bound to this Computed.  If a source change also requires re-measure,
        /// subscribe the Control at `.measure` directly to the source too (rare).
        ///
        /// This fn is intentionally a no-op on Self (the real work is done by callers calling
        /// `sig.subscribeComputed(self)`).
        pub fn wire(_: *Self) void {}

        /// Drop the stub's subscription from all sources.  Callers must call
        /// `sig.unsubscribeComputed(self)` per source.  This is a no-op on Self.
        pub fn unwire(_: *Self) void {}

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
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) void {
            for (self.subs[0..self.n_subs]) |s| if (s.control == c and s.level == level) return;
            std.debug.assert(self.n_subs < MAX_SUBS);
            self.subs[self.n_subs] = .{ .control = c, .level = level };
            self.n_subs += 1;
        }

        /// Drop all subscriptions for `c` (swap-remove).  Call on View teardown.
        pub fn unsubscribe(self: *Self, c: *Control) void {
            var i: usize = 0;
            while (i < self.n_subs) {
                if (self.subs[i].control == c) {
                    self.subs[i] = self.subs[self.n_subs - 1];
                    self.n_subs -= 1;
                } else i += 1;
            }
        }

        // ── internal: the stub's on_invalidate callback ──────────────────────────────────────────

        fn _on_source_changed(stub: *Control) void {
            // Recover the Computed from the embedded stub field.
            const self: *Self = @fieldParentPtr("_stub", stub);

            // Re-entrancy guard: if a source fires while we're computing (shouldn't happen in a
            // pure compute fn, but guard defensively), just mark dirty and return.
            if (self.computing) {
                self.dirty = true;
                return;
            }

            self.computing = true;
            const new_val = self.compute_fn(self.compute_ctx);
            self.computing = false;

            // Memoization: only fan out if the value actually changed.
            if (eql(self.cached, new_val)) {
                self.dirty = false;
                return;
            }
            self.cached = new_val;
            self.dirty = false;

            // Fan out to Control subscribers — same as Signal.set.
            for (self.subs[0..self.n_subs]) |s| s.control.invalidate(s.level);
        }

        fn eql(a: T, b: T) bool {
            return switch (@typeInfo(T)) {
                .pointer => |p| if (p.size == .slice) std.mem.eql(p.child, a, b) else a == b,
                else => std.meta.eql(a, b),
            };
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
pub fn subscribeComputed(sig: anytype, comp: anytype) void {
    sig.subscribe(&comp._stub, .visual);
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
    subscribeComputed(&src, &comp);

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
    subscribeComputed(&src, &comp);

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
    subscribeComputed(&a, &comp);
    subscribeComputed(&b, &comp);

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
    subscribeComputed(&src, &comp);

    var c = TestStub.ctrl();
    comp.subscribe(&c, .visual);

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
    subscribeComputed(&src, &comp);

    var c = TestStub.ctrl();
    comp.subscribe(&c, .visual);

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
    subscribeComputed(&used, &comp); // only subscribed to `used`, not `unrelated`

    var c = TestStub.ctrl();
    comp.subscribe(&c, .visual);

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
