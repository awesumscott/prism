//! Probe root for the `check-web` step: importing `prism_web` and naming one of its declarations. It must
//! compile for wasm32-freestanding and for wasm32-wasi with the reactor exec model, and must be refused
//! for any non-wasm target and for wasm32-wasi as a command (the messages are what the step matches).
const web = @import("prism_web");

comptime {
    _ = web.register;
}
