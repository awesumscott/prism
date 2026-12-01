//! Positive probe (build step `probe-tick-time`): a program subtracts two instants.
const prism = @import("prism");

export fn probe() u64 {
    var tick: prism.Tick = undefined;
    var prev = prism.Instant.fromMicros(1);
    _ = &tick;
    _ = &prev;
    const d = tick.now.since(prev).us();
    return d;
}
