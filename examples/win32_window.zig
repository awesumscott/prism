//! Example (Windows only): the win32 baseline — open a native top-level window with the OS title bar
//! (caption + system menu + min/max/close + resizable frame) and pump messages until it's closed. No
//! body controls yet; this is the window/chrome wrapper the native-widget projection will grow on.
//! Build/run on Windows: `zig build run-win32_window` (cross-compile: `zig build -Dtarget=…-windows-gnu`).

const win32 = @import("prism_win32");

pub fn main() !void {
    var w = try win32.Window.open("the enix annex · prism — win32 baseline", 720, 480);
    w.pumpUntilClosed();
}
