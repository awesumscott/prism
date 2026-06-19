//! scheduling — the dirty-flag frame scheduler (sub-barrel). Grows here: animation ticks, timers.

pub const Scheduler = @import("scheduler.zig").Scheduler;

test {
    _ = @import("scheduler.zig");
}
