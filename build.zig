const std = @import("std");

// Each example program in `examples/` is built as its own executable + a `run-<name>` step. Add one by
// appending here (set `.terminal` if it drives an interactive TTY via the `prism_terminal` runtime).
// Examples may share code via a plain relative `@import("foo.zig")` — the imported file joins the
// example's module and inherits its `prism`/`prism_terminal` imports.
const examples = [_]struct { name: []const u8, terminal: bool = false, win32: bool = false, app: bool = false }{
    .{ .name = "projections" }, // headless projections tour (default `run`)
    .{ .name = "dashboard", .terminal = true }, // interactive dashboard (needs a real TTY)
    .{ .name = "win32_window", .win32 = true }, // native USER32 window baseline (Windows targets only)
    .{ .name = "win32_gallery", .win32 = true }, // the full control gallery as native widgets (Windows only)
    .{ .name = "win32_popup_demo", .win32 = true }, // popup-family native mapping: ContextMenu/Popup/CompletionPopup (Windows only)
    .{ .name = "gallery" }, // headless control gallery — all controls in one tree (`zig build run-gallery`)
    .{ .name = "live_gallery", .terminal = true }, // interactive gallery — full control breadth in a real TTY
    .{ .name = "runapp_demo", .app = true }, // multi-projection entry point: one tree, `--mode {terminal,window,native,semantic}`
    .{ .name = "a11y_reader" }, // AT-style accessibility consumer — A11yReader over the shared app tree
    .{ .name = "cell_gallery" },     // GalleryView via the cell projection (headless, runs anywhere)
    .{ .name = "fb_gallery" },       // GalleryView via the framebuffer projection (headless, renders to heap buffer)
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Win32 GUI executables default to the WINDOWS subsystem (no console window beside the GUI).
    // Pass `-Dwin32console=true` to switch them to CONSOLE — useful when you want stdout/stderr or
    // `std.debug.print` output during development.  Non-win32 exes (cell, fb, terminal, test) are
    // unaffected; they stay console-subsystem unconditionally.
    const win32console = b.option(bool, "win32console", "Win32 GUI exes: use CONSOLE subsystem (default: false = WINDOWS)") orelse false;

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

    // The multi-projection entry point (`runApp(buildTree, .{ .mode = … })`). Lives in the backend layer,
    // NOT the platform-free core — it references the backends, so the core stays freestanding-safe. It
    // imports `prism_win32` only on Windows targets (the win32 module body `@compileError`s elsewhere; the
    // `@import` inside `run_app.zig` is comptime-gated to match, so a non-Windows build never reaches it).
    const is_windows = target.result.os.tag == .windows;
    const app_imports: []const std.Build.Module.Import = if (is_windows) &.{
        .{ .name = "prism", .module = prism },
        .{ .name = "prism_terminal", .module = prism_terminal },
        .{ .name = "prism_win32", .module = prism_win32 },
    } else &.{
        .{ .name = "prism", .module = prism },
        .{ .name = "prism_terminal", .module = prism_terminal },
    };
    const prism_app = b.addModule("prism_app", .{
        .root_source_file = b.path("src/backends/run_app.zig"),
        .target = target,
        .optimize = optimize,
        .imports = app_imports,
    });
    if (is_windows) {
        prism_app.linkSystemLibrary("user32", .{}); // the native arm delegates to USER32 widgets
        prism_app.linkSystemLibrary("gdi32", .{});
    }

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
            // The multi-projection demo imports the `prism_app` dispatcher (+ prism for the shared tree).
            if (ex.app) imports = &.{
                .{ .name = "prism", .module = prism },
                .{ .name = "prism_app", .module = prism_app },
            };
            const mod = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}.zig", .{ex.name})),
                .target = target,
                .optimize = optimize,
                .imports = imports,
            });
            if (ex.win32 or (ex.app and is_windows)) {
                mod.linkSystemLibrary("user32", .{}); // CreateWindowExW, messages, …
                mod.linkSystemLibrary("gdi32", .{}); // GetStockObject, the DIB blit (SetDIBitsToDevice)
                mod.linkSystemLibrary("comctl32", .{}); // InitCommonControlsEx + the tab/tree/list/status classes
            }
            const exe = b.addExecutable(.{ .name = b.fmt("prism-{s}", .{ex.name}), .root_module = mod });
            // Win32 GUI exes: suppress the console window by default (WINDOWS subsystem).
            // -Dwin32console=true restores CONSOLE so stdout/debug output flows in the terminal.
            if (ex.win32 and target.result.os.tag == .windows) {
                exe.subsystem = if (win32console) .Console else .Windows;
            }
            // Embed the comctl32-v6 manifest so the native controls use the modern themed implementations
            // (floating combo dropdown — no overlap with siblings). Windows targets that link USER32 only.
            if (target.result.os.tag == .windows and (ex.win32 or ex.app)) {
                mod.addWin32ResourceFile(.{ .file = b.path("examples/win32.rc") });
            }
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

    const test_step = b.step("test", "Run prism unit tests");
    const unit = b.addTest(.{ .root_module = prism });
    test_step.dependOn(&b.addRunArtifact(unit).step);
    // The platform-free win32 theme helpers (colorToGdiRgb / themedButtonColors / themedItemColors).
    // Extracted from win32.zig (which is @compileError-guarded Windows-only) so their host-unit
    // tests run on any host. win32.zig re-exports everything here unchanged.
    const win32_theme_mod = b.createModule(.{
        .root_source_file = b.path("src/backends/win32_theme.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const win32_theme_unit = b.addTest(.{ .root_module = win32_theme_mod });
    test_step.dependOn(&b.addRunArtifact(win32_theme_unit).step);
    // The `runApp` dispatcher's host-testable half (mode parse + cell→framebuffer render-to-buffer +
    // the semantic projection smoke). A separate test root since it pulls the backend modules.
    const app_unit = b.addTest(.{ .root_module = prism_app }); // inherits prism_app's user32/gdi32 link on Windows
    test_step.dependOn(&b.addRunArtifact(app_unit).step);

    // The gallery's View+VM (`examples/gallery_view.zig`) is projection-agnostic (imports only `prism`),
    // so its View+VM unit tests run on the host — the win32 example is a thin host over it. A separate
    // test root because examples aren't part of the library module.
    const gallery_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/gallery_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const gallery_view_unit = b.addTest(.{ .root_module = gallery_view_mod });
    test_step.dependOn(&b.addRunArtifact(gallery_view_unit).step);

    // The win32_window View+VM (`examples/win32_window_view.zig`) is also projection-agnostic, so its
    // host tests run anywhere. Separate test root for the same reason as gallery_view.
    const win32_window_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/win32_window_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const win32_window_view_unit = b.addTest(.{ .root_module = win32_window_view_mod });
    test_step.dependOn(&b.addRunArtifact(win32_window_view_unit).step);
}
