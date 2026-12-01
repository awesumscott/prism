//! Misuse probe (build step `probe-tick-time`): no arithmetic on an `Instant`.
const prism = @import("prism");

export fn probe() void {
    var tick: prism.Tick = undefined;
    _ = &tick;
    _ = tick.now + 1;
}
