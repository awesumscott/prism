const std = @import("std");

// Each example program in `examples/` is built as its own executable + a `run-<name>` step. Add one by
// appending here (set `.terminal` if it drives an interactive TTY via the `prism_terminal` runtime).
// Examples may share code via a plain relative `@import("foo.zig")` — the imported file joins the
// example's module and inherits its `prism`/`prism_terminal` imports.
const examples = [_]struct { name: []const u8, terminal: bool = false, win32: bool = false }{
    .{ .name = "projections" }, // headless projections tour (default `run`)
    .{ .name = "dashboard", .terminal = true }, // interactive dashboard (needs a real TTY)
    .{ .name = "win32_window", .win32 = true }, // native USER32 window baseline (Windows targets only)
    .{ .name = "gallery" }, // headless control gallery — all controls in one tree (`zig build run-gallery`)
    .{ .name = "live_gallery", .terminal = true }, // interactive gallery — full control breadth in a real TTY
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The platform-free library, importable by other annex projects / the eventual Enix adoption.
    const prism = b.addModule("prism", .{
        .root_source_file = b.path("src/prism.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The hosted-terminal app runtime (Terminal dispatcher + the frame loop). Depends on `prism`; kept
    // separate so the library stays platform-free + host-tested.
    const prism_terminal = b.addModule("prism_terminal", .{
        .root_source_file = b.path("src/backends/terminal.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });

    // The Win32 native-widget backend (Windows-only). Depends on `prism` (it projects a Control tree).
    const prism_win32 = b.addModule("prism_win32", .{
        .root_source_file = b.path("src/backends/win32.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });

    inline for (examples) |ex| {
        // The Win32 example links USER32, so build it only for Windows targets (runtime os check ⇒
        // guard the body, not `continue`, which would be comptime control flow in an inline for).
        if (!ex.win32 or target.result.os.tag == .windows) {
            var imports: []const std.Build.Module.Import = &.{.{ .name = "prism", .module = prism }};
            if (ex.terminal) imports = &.{
                .{ .name = "prism", .module = prism },
                .{ .name = "prism_terminal", .module = prism_terminal },
            };
            if (ex.win32) imports = &.{
                .{ .name = "prism", .module = prism },
                .{ .name = "prism_win32", .module = prism_win32 },
            };
            const mod = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}.zig", .{ex.name})),
                .target = target,
                .optimize = optimize,
                .imports = imports,
            });
            if (ex.win32) {
                mod.linkSystemLibrary("user32", .{}); // CreateWindowExW, messages, …
                mod.linkSystemLibrary("gdi32", .{}); // GetStockObject, the DIB blit (SetDIBitsToDevice)
                mod.linkSystemLibrary("comctl32", .{}); // InitCommonControlsEx + the tab/tree/list/status classes
            }
            const exe = b.addExecutable(.{ .name = b.fmt("prism-{s}", .{ex.name}), .root_module = mod });
            b.installArtifact(exe);
            const run = b.addRunArtifact(exe);
            if (b.args) |args| run.addArgs(args);
            b.step(b.fmt("run-{s}", .{ex.name}), b.fmt("Run the {s} example", .{ex.name})).dependOn(&run.step);
            // `zig build run` ⇒ the first (headless) example, which runs anywhere.
            if (std.mem.eql(u8, ex.name, examples[0].name)) {
                b.step("run", "Run the default (headless) example").dependOn(&run.step);
            }
        }
    }

    const unit = b.addTest(.{ .root_module = prism });
    b.step("test", "Run prism unit tests").dependOn(&b.addRunArtifact(unit).step);
}
