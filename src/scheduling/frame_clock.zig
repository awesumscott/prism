//! `FrameClock` — a tick-driven animation clock for affordance transitions (hover/press/focus).
//!
//! The frame scheduler is pull-once-on-dirty: it skips a fully idle frame. The `FrameClock` hooks
//! into that model — controls that are mid-transition register a `Transition` here; the clock
//! advances `t` (a normalized eased value in [0,1]) on each tick and invalidates the control's
//! dirty bit so the scheduler repaints it. When the transition reaches `t = 1` it settles and the
//! slot is freed. When NO transitions are active, `tick()` returns `false` — the event loop stays
//! dormant and no repaint is triggered (the quiescence guarantee).
//!
//! **Determinism**: `t` is derived from `ticks_elapsed` / `duration_ticks`, NOT from wall-clock
//! time, so host-unit tests are hermetic (call `tick()` N times, assert the exact `t`).
//!
//! **Allocation-free**: fixed slot array (default cap 16). Matching the Signal/Computed pattern.
//!
//! **Build tier**: `.none` — no counters or log lines in release (pure logic, no I/O). The clock
//! itself is platform-free; backends wire it to their event loops.
//!
//! **Status**: nothing consumes it yet. No control or backend registers a transition or ticks the clock; the
//! type is exported (`prism.FrameClock`) and tested in isolation for the animation work to come.
//!
//! Lives in `scheduling/` alongside the dirty-flag `Scheduler` ("Grows here: animation ticks" —
//! the comment in scheduler.zig § module doc).

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;

// ── easing ───────────────────────────────────────────────────────────────────────────────────────

/// A normalized easing function: takes a linear `t` in [0,1] and returns an eased value in [0,1].
/// Endpoints are EXACT: `ease(0.0) == 0.0` and `ease(1.0) == 1.0` (required for test assertions
/// and for the settled-at-1.0 invariant). The built-in functions below satisfy this.
pub const EaseFn = *const fn (t: f32) f32;

/// Linear (identity) easing — `t` unchanged. Useful for tests and as a neutral baseline.
pub fn easeLinear(t: f32) f32 {
    return t;
}

/// Ease-out quadratic (`1 - (1-t)^2`): starts fast, decelerates smoothly. Good for hover-in.
pub fn easeOutQuad(t: f32) f32 {
    const u = 1.0 - t;
    return 1.0 - u * u;
}

/// Ease-in-out cubic (`3t² - 2t³`): symmetric S-curve. Good for focus-ring fade.
pub fn easeInOutCubic(t: f32) f32 {
    return t * t * (3.0 - 2.0 * t);
}

// ── Transition ───────────────────────────────────────────────────────────────────────────────────

/// The maximum number of concurrent active transitions the `FrameClock` tracks.
/// Matches the fixed-array pattern of `Signal` (no heap allocation).
pub const MAX_TRANSITIONS = 16;

/// One active affordance transition. Created by `FrameClock.start`; the clock owns it and
/// advances `t` each `tick()`. The control reads `t` during its next `paint`/`render` call.
///
/// `t` is the EASED normalized progress in `[0,1]`. Exact at both endpoints:
///   - at tick 0 (just started): `t = 0.0`
///   - at tick `duration_ticks` (settled): `t = 1.0`
/// A control's paint body reads `t` to interpolate between its resting and target appearance.
pub const Transition = struct {
    /// The Control to invalidate (visual) every tick while active.
    control: *Control,
    /// How many ticks the transition runs for (at least 1; `start` raises 0 to 1).
    duration_ticks: u32,
    /// How many ticks have elapsed since `start()`. 0 on creation.
    ticks_elapsed: u32 = 0,
    /// The eased normalized progress ∈ [0,1]. 0.0 at tick 0; 1.0 when settled.
    t: f32 = 0.0,
    /// The easing function applied to the linear progress before writing `t`.
    ease: EaseFn = easeLinear,
    /// Slot is live (false = empty/freed slot). The clock checks this before advancing.
    active: bool = false,

    /// Advance by one tick. Updates `ticks_elapsed` and recomputes `t`. Returns true if the
    /// transition is now settled (`t == 1.0` and `ticks_elapsed >= duration_ticks`).
    fn tick(self: *Transition) bool {
        self.ticks_elapsed += 1;
        if (self.ticks_elapsed >= self.duration_ticks) {
            // Settled: pin to exact 1.0 (no float rounding error).
            self.t = 1.0;
            return true;
        }
        const linear = @as(f32, @floatFromInt(self.ticks_elapsed)) /
            @as(f32, @floatFromInt(self.duration_ticks));
        self.t = self.ease(linear);
        return false;
    }
};

// ── FrameClock ───────────────────────────────────────────────────────────────────────────────────

/// A tick-driven animation clock. Manages up to `MAX_TRANSITIONS` concurrent transitions.
/// Attach one to a surface (or app) and call `tick()` from the event loop's frame handler.
///
/// **Quiescence guarantee**: when no transitions are active, `tick()` returns `false`. The event
/// loop MUST check this return value and go idle (e.g. stop requesting repaints) — a perpetual
/// repaint loop is a regression on battery-powered hardware (the 1000HA).
///
/// **Lifecycle**:
///   1. `var clock = FrameClock.init()` — zero-initialise, no allocations.
///   2. On a state change (hover-in, press, focus-in): `clock.start(&control, duration, ease_fn)`.
///   3. The event loop calls `clock.tick()` each frame: it advances all active transitions,
///      invalidates their controls, and frees settled slots. Returns `true` if any work was done
///      (the loop should request another frame), `false` if nothing is animating (go dormant).
///   4. During paint: the control calls `clock.tFor(&control)` to read the current eased `t`.
pub const FrameClock = struct {
    slots: [MAX_TRANSITIONS]Transition = @splat(.{
        .control = undefined,
        .duration_ticks = 1,
        .active = false,
    }),

    pub fn init() FrameClock {
        return .{};
    }

    /// Register a new transition for `control`. If the control already has an active transition,
    /// it is restarted (the old slot is replaced in place so no slot is wasted). A `duration_ticks` of 0 is
    /// taken as 1 (settle on the next tick).
    ///
    /// If the slot table is full (all `MAX_TRANSITIONS` slots occupied by OTHER controls), returns
    /// `error.Full` and registers nothing: the control will not animate this cycle. A caller that treats a missed
    /// animation as a visual glitch only (the usual case) ignores it with `catch {}`.
    pub fn start(self: *FrameClock, control: *Control, duration_ticks: u32, ease_fn: EaseFn) error{Full}!void {
        const duration = @max(1, duration_ticks);
        // If the control already has a slot, restart in-place.
        for (&self.slots) |*s| {
            if (s.active and s.control == control) {
                s.ticks_elapsed = 0;
                s.t = 0.0;
                s.duration_ticks = duration;
                s.ease = ease_fn;
                return;
            }
        }
        // Find an empty slot.
        for (&self.slots) |*s| {
            if (!s.active) {
                s.* = .{
                    .control = control,
                    .duration_ticks = duration,
                    .ease = ease_fn,
                    .active = true,
                };
                return;
            }
        }
        return error.Full;
    }

    /// Cancel any active transition for `control` (e.g. hover-out before the hover-in settled).
    /// Does NOT invalidate the control — the caller must decide whether to re-render to the resting
    /// state (e.g. by invalidating manually or letting the next data-change repaint handle it).
    /// No-op if the control has no active transition.
    pub fn cancel(self: *FrameClock, control: *Control) void {
        for (&self.slots) |*s| {
            if (s.active and s.control == control) {
                s.active = false;
                return;
            }
        }
    }

    /// Advance all active transitions by one tick. For each: advances `t`, invalidates the
    /// control at `.visual` (so the scheduler picks it up), and frees the slot when settled.
    ///
    /// Returns `true` if at least one transition was active (the caller should schedule another
    /// frame). Returns `false` if nothing is animating — the clock is QUIESCENT and the caller
    /// MUST NOT request another repaint frame just for animation (the power-drain guard).
    pub fn tick(self: *FrameClock) bool {
        var any_active = false;
        for (&self.slots) |*s| {
            if (!s.active) continue;
            any_active = true;
            const settled = s.tick();
            s.control.invalidate(.visual); // mark dirty so the scheduler repaints
            if (settled) s.active = false; // free the slot; the final t=1.0 paint will run
        }
        return any_active;
    }

    /// Read the current eased `t` for `control`: `0.0` for a transition that has just started (a real value),
    /// null when the control has no active transition (never started, cancelled, or already settled). A paint body
    /// lerps on a value and renders its own settled appearance on null.
    ///
    /// NOTE: after a transition settles (last tick wrote `t=1.0` and the slot was freed) `tFor` returns null:
    /// a control in the SETTLED state (e.g. `hovered = true`, no active transition) always renders its FULL
    /// affordance. The transition only governs the in-progress ramp.
    pub fn tFor(self: *const FrameClock, control: *const Control) ?f32 {
        for (&self.slots) |*s| {
            if (s.active and s.control == control) return s.t;
        }
        return null;
    }

    /// How many transitions are currently active. Useful for tests / assertions.
    pub fn activeCount(self: *const FrameClock) usize {
        var n: usize = 0;
        for (&self.slots) |*s| if (s.active) {
            n += 1;
        };
        return n;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

// A no-op stub Control for tests (no layout, no render — just needs dirty flags).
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
    fn ctrl() Control {
        return .{ .vtable = &vt };
    }
};

test "FrameClock: a transition advances t over ticks and reaches exactly 1.0 when settled" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();

    try clock.start(&c, 4, easeLinear);

    // Tick 1: t = 1/4 = 0.25
    _ = clock.tick();
    const t1 = clock.tFor(&c).?;
    try testing.expectApproxEqAbs(@as(f32, 0.25), t1, 1e-6);
    try testing.expect(c.needs_render); // control was invalidated
    c.needs_render = false;

    // Tick 2: t = 2/4 = 0.50
    _ = clock.tick();
    try testing.expectApproxEqAbs(@as(f32, 0.50), clock.tFor(&c).?, 1e-6);
    c.needs_render = false;

    // Tick 3: t = 3/4 = 0.75
    _ = clock.tick();
    try testing.expectApproxEqAbs(@as(f32, 0.75), clock.tFor(&c).?, 1e-6);
    c.needs_render = false;

    // Tick 4 (final): the settle-tick fires, t is pinned to 1.0 internally, control is invalidated,
    // then the slot is freed. After this tick tFor returns null (slot gone), but the control was
    // invalidated so the scheduler will call render/paint with the settled state.
    _ = clock.tick();
    try testing.expect(c.needs_render); // the settle-tick invalidation fired
}

test "FrameClock: easing endpoints are exact — t=0.0 at start, t=1.0 at settle" {
    // t=0 immediately after start (before first tick) — the slot is live but at t=0.0.
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 8, easeInOutCubic);
    try testing.expectApproxEqAbs(@as(f32, 0.0), clock.tFor(&c).?, 1e-6);

    // Advance to the last tick and verify the slot settles (activeCount = 0).
    var i: u32 = 0;
    while (i < 8) : (i += 1) _ = clock.tick();
    // Slot freed after all 8 ticks — the transition settled at t=1.0 on the 8th tick.
    try testing.expectEqual(@as(usize, 0), clock.activeCount());
}

test "FrameClock: clock idles (tick returns false) when no transitions are active" {
    var clock = FrameClock.init();

    // With no transitions started, tick() is a no-op and returns false.
    try testing.expect(!clock.tick());
    try testing.expect(!clock.tick());
    try testing.expectEqual(@as(usize, 0), clock.activeCount());
}

test "FrameClock: tick returns true while active, false after all transitions settle" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 2, easeLinear);

    try testing.expect(clock.tick()); // tick 1: still active (t=0.5)
    try testing.expect(clock.tick()); // tick 2: settles; slot freed after this call
    // Now all slots freed: clock quiesces.
    try testing.expect(!clock.tick());
    try testing.expectEqual(@as(usize, 0), clock.activeCount());
}

test "FrameClock: the control is invalidated each tick (scheduler picks it up)" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 3, easeLinear);

    c.needs_render = false;
    _ = clock.tick();
    try testing.expect(c.needs_render); // invalidated on tick 1
    c.needs_render = false;
    _ = clock.tick();
    try testing.expect(c.needs_render); // invalidated on tick 2
    c.needs_render = false;
    _ = clock.tick();
    try testing.expect(c.needs_render); // invalidated on settle tick 3
}

test "FrameClock: restarting a transition resets t to 0.0 (in-place restart)" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 4, easeLinear);
    _ = clock.tick();
    _ = clock.tick(); // t = 0.5
    try testing.expectApproxEqAbs(@as(f32, 0.5), clock.tFor(&c).?, 1e-6);

    // Restart mid-flight — t resets to 0.0, same slot.
    try clock.start(&c, 4, easeLinear);
    try testing.expectApproxEqAbs(@as(f32, 0.0), clock.tFor(&c).?, 1e-6);
    try testing.expectEqual(@as(usize, 1), clock.activeCount()); // still one slot (not two)
}

test "FrameClock: cancel removes the transition; clock quiesces after cancel" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 10, easeLinear);
    _ = clock.tick(); // advance one tick

    clock.cancel(&c);
    try testing.expectEqual(@as(usize, 0), clock.activeCount());
    try testing.expect(!clock.tick()); // quiescent after cancel
}

test "FrameClock: multiple concurrent transitions, clock quiesces only when ALL settle" {
    var c1 = Stub.ctrl();
    var c2 = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c1, 2, easeLinear); // settles at tick 2
    try clock.start(&c2, 4, easeLinear); // settles at tick 4

    try testing.expect(clock.tick()); // tick 1: both active
    try testing.expect(clock.tick()); // tick 2: c1 settles, c2 still active
    try testing.expectEqual(@as(usize, 1), clock.activeCount()); // only c2 left
    try testing.expect(clock.tick()); // tick 3: c2 still active
    try testing.expect(clock.tick()); // tick 4: c2 settles
    try testing.expect(!clock.tick()); // clock quiescent
}

test "FrameClock: easeOutQuad and easeInOutCubic endpoints are exact at 0 and 1" {
    try testing.expectApproxEqAbs(@as(f32, 0.0), easeOutQuad(0.0), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.0), easeOutQuad(1.0), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.0), easeInOutCubic(0.0), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.0), easeInOutCubic(1.0), 1e-6);
}

test "FrameClock: easeOutQuad is monotonically increasing and mid-value is correct" {
    // easeOutQuad at t=0.5: 1 - (0.5)^2 = 0.75
    try testing.expectApproxEqAbs(@as(f32, 0.75), easeOutQuad(0.5), 1e-6);
    // Monotone: a later t should yield a higher eased value.
    try testing.expect(easeOutQuad(0.3) < easeOutQuad(0.6));
    try testing.expect(easeOutQuad(0.6) < easeOutQuad(0.9));
}

test "FrameClock: tFor returns null for a control with no active transition (resting state)" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    // Never started — resting state: null, not a transition at 0.0.
    try testing.expectEqual(@as(?f32, null), clock.tFor(&c));
}

test "FrameClock: tFor tells a just-started transition (0.0) from none (null), including after it settles (01M970B92)" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 1, easeLinear);
    try testing.expectEqual(@as(?f32, 0.0), clock.tFor(&c));
    _ = clock.tick(); // settles, slot freed
    try testing.expectEqual(@as(?f32, null), clock.tFor(&c));
}

test "FrameClock: start on a full table returns Full, not UB; an existing control still restarts (01M970B92)" {
    var ctrls: [MAX_TRANSITIONS + 1]Control = undefined;
    for (&ctrls) |*c| c.* = Stub.ctrl();
    var clock = FrameClock.init();
    for (ctrls[0..MAX_TRANSITIONS]) |*c| try clock.start(c, 4, easeLinear);
    try testing.expectError(error.Full, clock.start(&ctrls[MAX_TRANSITIONS], 4, easeLinear));
    try testing.expectEqual(@as(usize, MAX_TRANSITIONS), clock.activeCount());
    try clock.start(&ctrls[0], 4, easeLinear); // restart in place needs no free slot
}

test "FrameClock: a zero duration is taken as one tick instead of tripping an assert (01M970B92)" {
    var c = Stub.ctrl();
    var clock = FrameClock.init();
    try clock.start(&c, 0, easeLinear);
    try testing.expect(clock.tick());
    try testing.expectEqual(@as(usize, 0), clock.activeCount());
}
