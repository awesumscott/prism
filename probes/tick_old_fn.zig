//! Misuse probe (build step `probe-tick-time`): the pre-Tick `fn (?*anyopaque) void` no longer fits `on_tick`.
const app = @import("prism_app");

fn old(_: ?*anyopaque) void {}

export fn probe() void {
    var o = app.Options{};
    o.on_tick = old;
}
