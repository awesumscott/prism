//! Misuse probe (build step `probe-tick-time`): `Tick.now` is opaque, not an integer.
const prism = @import("prism");

export fn probe() void {
    var tick: prism.Tick = undefined;
    _ = &tick;
    const t: u64 = tick.now;
    _ = t;
}
