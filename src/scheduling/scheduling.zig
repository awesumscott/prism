//! scheduling — the dirty-flag frame scheduler + the animation frame clock (sub-barrel).
//! Grows here: animation ticks, timers.

pub const Scheduler = @import("scheduler.zig").Scheduler;
pub const Damage = @import("scheduler.zig").Damage;
pub const FrameGate = @import("frame_gate.zig").FrameGate; // the frame half every run loop shares
// ── animation frame clock ──────────────────────────────────────────────────────────────────────
const frame_clock = @import("frame_clock.zig");
pub const FrameClock = frame_clock.FrameClock;
pub const Transition = frame_clock.Transition;
pub const MAX_TRANSITIONS = frame_clock.MAX_TRANSITIONS;
pub const EaseFn = frame_clock.EaseFn;
pub const easeLinear = frame_clock.easeLinear;
pub const easeOutQuad = frame_clock.easeOutQuad;
pub const easeInOutCubic = frame_clock.easeInOutCubic;

test {
    _ = @import("scheduler.zig");
    _ = @import("frame_clock.zig");
    _ = @import("frame_gate.zig");
}
