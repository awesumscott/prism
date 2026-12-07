//! Example: the multi-projection entry point. ONE `buildTree` (the shared `app_tree.zig`) handed to
//! `runApp`, presented whichever way `--mode` picks — the founding thesis as a runtime flag:
//!
//!   zig build run-runapp_demo -- --mode terminal   # cell render → ANSI over the TTY (needs a real TTY)
//!   zig build run-runapp_demo -- --mode window      # cell render → pixels; a desktop-host build opens the window
//!   zig build run-runapp_demo -- --mode window --ppm 2> out.ppm  # …dump the pixels as a PPM image, no window
//!   zig build run-runapp_demo -- --mode semantic    # the cap-gated agent tree, to stdout
//!   zig build run-runapp_demo -- --mode native      # OS-drawn widgets (Windows targets only)
//!
//! The author never names a backend; the SAME tree drives every projection. `runApp` comptime-gates the
//! backends the target supports and picks among them at runtime. Default mode is `window` (it runs
//! anywhere headless, so it's the safe `zig build run-runapp_demo` with no args).

const std = @import("std");
const prism = @import("prism");
const app_module = @import("prism_app");
const tree = @import("app_tree.zig");

// Zig passes args/environ to `main` (capability-style) — take `Init.Minimal` and hand `init.args` to
// `runApp`, which owns the `--mode` parse.
pub fn main(init: std.process.Init.Minimal) !void {
    // No named sink: `--mode window` opens the desktop window when this build has the host (and prints the summary
    // when it has none). `--ppm` names the PPM dump, which renders to a buffer and opens nothing, so the mode is
    // observable from a shell.
    var window_sink: ?app_module.WindowSink = null;
    {
        var it = try init.args.iterateAllocator(std.heap.page_allocator);
        defer it.deinit();
        while (it.next()) |arg| {
            if (std.mem.eql(u8, arg, "--ppm")) window_sink = .ppm;
        }
    }

    try app_module.runApp(tree.buildTree, .{
        .mode = .window, // headless-safe default (no TTY / no compositor needed)
        .args = init.args, // parse `--mode {terminal,window,native,semantic}`
        .width = 60,
        .height = 12,
        .focus_from = tree.focusItems, // terminal mode reads Tab/arrow order off the built tree
        .caps = .{ .held = &.{ tree.ADMIN, tree.SECRET } }, // the owner cap-set for the semantic projection
        .window_sink = window_sink,
        .title = "the enix annex · prism",
    });
}
