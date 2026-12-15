const std = @import("std");

// Each example program in `examples/` is built as its own executable + a `run-<name>` step. Add one by
// appending here (set `.terminal` if it drives an interactive TTY via the `prism_terminal` runtime).
// Examples may share code via a plain relative `@import("foo.zig")` — the imported file joins the
// example's module and inherits its `prism`/`prism_terminal` imports.
// `headless_args` non-null: the program runs to completion with no TTY or window, and `zig build run-headless-examples`
// (a gate leg) runs it with those arguments and checks its exit code.
const examples = [_]struct { name: []const u8, terminal: bool = false, win32: bool = false, app: bool = false, headless_args: ?[]const []const u8 = null }{
    .{ .name = "projections", .headless_args = &.{} }, // headless projections tour (default `run`)
    .{ .name = "dashboard", .terminal = true }, // interactive dashboard (needs a real TTY)
    .{ .name = "win32_window", .win32 = true }, // native USER32 window baseline (Windows targets only)
    .{ .name = "win32_gallery", .win32 = true }, // the full control gallery as native widgets (Windows only)
    .{ .name = "win32_popup_demo", .win32 = true }, // popup-family native mapping: ContextMenu/Popup/CompletionPopup (Windows only)
    .{ .name = "live_gallery", .terminal = true }, // interactive gallery — full control breadth in a real TTY
    .{ .name = "runapp_demo", .app = true, .headless_args = &.{ "--mode", "semantic" } }, // multi-projection entry point: one tree, `--mode {terminal,window,native,semantic}`
    .{ .name = "web_demo", .app = true }, // the browser host's program; also runs under `--mode terminal` on a hosted target
    .{ .name = "a11y_reader", .headless_args = &.{} }, // AT-style accessibility consumer — A11yReader over the shared app tree
    .{ .name = "cell_gallery", .headless_args = &.{} }, // GalleryView via the cell projection (headless, runs anywhere)
    .{ .name = "fb_gallery", .headless_args = &.{} }, // GalleryView via the framebuffer projection (headless, renders to heap buffer)
};

/// Embed prism's comctl32-v6 + Per-Monitor-V2 application manifest (`examples/win32.rc` -> `win32.manifest`, RT_MANIFEST id 1)
/// into a Windows executable built by a Zig consumer: `@import("prism").addWin32Manifest(prism_dep, exe)` from the consumer's
/// build.zig, where `prism_dep = b.dependency("prism", .{ .target = target, .optimize = optimize })`. Call it on EXEs only, and
/// only for Windows targets; the manifest must be the process's own (README "Manifest", c-abi.md).
pub fn addWin32Manifest(dep: *std.Build.Dependency, compile: *std.Build.Step.Compile) void {
    addManifest(dep.builder, compile.root_module);
}

// The one place the .rc is attached: `owner` is prism's own `std.Build`, so the paths resolve in prism's package root even when
// a consumer calls through `addWin32Manifest`. `include_paths` makes the .rc's `"win32.manifest"` resolve independent of how the
// resource compiler anchors relative includes.
fn addManifest(owner: *std.Build, mod: *std.Build.Module) void {
    mod.addWin32ResourceFile(.{
        .file = owner.path("examples/win32.rc"),
        .include_paths = &.{owner.path("examples")},
    });
}

const Desktop = enum { none, wgz };
/// `run_app.zig`'s `prism_build_options`: every module rooted there carries it.
/// `gpu_impl` is what the full `wgz` dependency is built with; `gpu_impl_explicit` is whether `-Dgpu-impl` named it.
fn desktopOptions(b: *std.Build, desktop_wgz: bool, gpu_impl: []const u8, gpu_impl_explicit: bool) *std.Build.Module {
    const o = b.addOptions();
    o.addOption(bool, "desktop_wgz", desktop_wgz);
    o.addOption([]const u8, "gpu_impl", gpu_impl);
    o.addOption(bool, "gpu_impl_explicit", gpu_impl_explicit);
    return o.createModule();
}

/// The one wgz `Key` to prism `Key` map (`backends/wgz_key_map.zig`) for one configuration: over that configuration's `prism` and
/// its `wgz_input`. Created once per configuration and imported by name by `win32_keys.zig` and `desktop_wgz.zig`, never
/// by path (the same file in two modules is an error on Windows under `-Ddesktop=wgz`).
fn wgzKeyMapModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, prism: *std.Build.Module, wgz_input: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/backends/wgz_key_map.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "prism", .module = prism },
            .{ .name = "wgz_input", .module = wgz_input },
        },
    });
}

/// The wgz shell (`backends/desktop_shell_wgz.zig`) over the core, the adapters and wgz, for one target.
fn desktopShellModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    prism: *std.Build.Module,
    core: *std.Build.Module,
    adapters: *std.Build.Module,
    wgz: *std.Build.Module,
) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/backends/desktop_shell_wgz.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "prism", .module = prism },
            .{ .name = "prism_desktop", .module = core },
            .{ .name = "desktop_wgz", .module = adapters },
            .{ .name = "wgz", .module = wgz },
        },
    });
}

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Win32 GUI executables default to the WINDOWS subsystem (no console window beside the GUI).
    // Pass `-Dwin32console=true` to switch them to CONSOLE — useful when you want stdout/stderr or
    // `std.debug.print` output during development.  Non-win32 exes (cell, fb, terminal, test) are
    // unaffected; they stay console-subsystem unconditionally.
    const win32console = b.option(bool, "win32console", "Win32 GUI exes: use CONSOLE subsystem (default: false = WINDOWS)") orelse false;

    // The platform-free library, importable by other annex projects / the eventual Enix adoption.
    // (`prismModule` adds the disarmed `prism_canary` src/prism.zig's root imports; see it.)
    const prism = prismModule(b, target, optimize);
    b.modules.put(b.graph.arena, "prism", prism) catch @panic("OOM"); // the public name, as `addModule` registers it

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
        // `prism_terminal` for its `hostNow`, the one OS-clock read both hosted backends use.
        .imports = &.{ .{ .name = "prism", .module = prism }, .{ .name = "prism_terminal", .module = prism_terminal } },
    });

    // The multi-projection entry point (`runApp(buildTree, .{ .mode = … })`). Lives in the backend layer,
    // NOT the platform-free core — it references the backends, so the core stays freestanding-safe. It
    // imports `prism_win32` only on Windows targets (the win32 module body `@compileError`s elsewhere; the
    // `@import` inside `run_app.zig` is comptime-gated to match, so a non-Windows build never reaches it).
    const is_windows = target.result.os.tag == .windows;
    // wasm has no host TTY: `prism_terminal` (hence `prism_app`, which imports it) `@compileError`s there,
    // and `prism_c` needs libc. Skip installing everything that reaches either; the prism-only examples
    // (headless projections) still build.
    const is_wasm = target.result.cpu.arch.isWasm();
    const app_imports: []const std.Build.Module.Import = if (is_windows) &.{
        .{ .name = "prism", .module = prism },
        .{ .name = "prism_terminal", .module = prism_terminal },
        .{ .name = "prism_win32", .module = prism_win32 },
    } else &.{
        .{ .name = "prism", .module = prism },
        .{ .name = "prism_terminal", .module = prism_terminal },
    };
    // The desktop window host (desktop-host.md). `-Ddesktop=wgz` is the only way the build asks for
    // wgz: the `.wgz` dependency (a URL, lazy) is fetched only by a build that names it (`wgzFullDep`). `prism_app`
    // imports `prism_desktop` only under the option, and `run_app.zig` gates its `@import` on the same
    // `prism_build_options`, so no default module gains a dependency.
    const desktop = b.option(Desktop, "desktop", "Interactive window host for Mode.window on hosted targets: none (default) or wgz (fetches wgz; Zig 0.17.1's --fork cannot load wgz, so test an unpushed wgz by pointing build.zig.zon at it with .path)") orelse .none;
    // wgz's own options (`-Dgpu-impl` and the rest) are declared on this builder by wgz's `options`, inside `wgzFullDep`, and
    // reach wgz through its `depArgs`: the same arguments any consumer of wgz passes, so one wgz instance serves both.
    const desktop_wgz = desktop == .wgz and !is_wasm;
    const gpu = if (desktop_wgz) gpuImplInfo(b, target) else GpuImplInfo{ .name = "port", .explicit = false };
    const build_options = desktopOptions(b, desktop_wgz, gpu.name, gpu.explicit);
    const prism_desktop = b.addModule("prism_desktop", .{
        .root_source_file = b.path("src/backends/desktop_core.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    var desktop_wgz_mod: ?*std.Build.Module = null;
    var desktop_shell_mod: ?*std.Build.Module = null;
    var desktop_wgz_root: ?*std.Build.Module = null;
    if (desktop_wgz) {
        // The one wgz instance of this configuration (see `wgzFullDep`): `wgz` and `wgz_input` both come from it.
        const wgz_dep = wgzFullDep(b, target, optimize);
        if (wgz_dep) |d| {
            const key_map = wgzKeyMapModule(b, target, optimize, prism, d.module("wgz_input"));
            if (is_windows) {
                prism_win32.addImport("wgz_input", d.module("wgz_input"));
                prism_win32.addImport("wgz_key_map", key_map);
            }
            desktop_wgz_root = d.module("wgz");
            // The adapters from wgz's events to the core's `ShellEvent`s (`desktop_wgz.zig`), tested here and later
            // imported by the shell; pure functions, so it is a test target before it is anything else.
            desktop_wgz_mod = b.createModule(.{
                .root_source_file = b.path("src/backends/desktop_wgz.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "prism", .module = prism },
                    .{ .name = "prism_desktop", .module = prism_desktop },
                    .{ .name = "wgz", .module = d.module("wgz") },
                    .{ .name = "wgz_key_map", .module = key_map },
                    .{ .name = "prism_build_options", .module = build_options },
                },
            });
            desktop_shell_mod = desktopShellModule(b, target, optimize, prism, prism_desktop, desktop_wgz_mod.?, d.module("wgz"));
        }
    }
    // No desktop option on a Windows target: the win32 backend takes wgz's input package alone, from an `input_only`
    // dependency that fetches nothing GPU-related. (Under the option the block above already gave it the full instance's.)
    if (is_windows and !desktop_wgz) {
        if (wgzInputDep(b)) |d| {
            prism_win32.addImport("wgz_input", d.module("wgz_input"));
            prism_win32.addImport("wgz_key_map", wgzKeyMapModule(b, target, optimize, prism, d.module("wgz_input")));
        }
    }
    const app_imports_all = std.mem.concat(b.allocator, std.Build.Module.Import, &.{
        app_imports,
        &.{.{ .name = "prism_build_options", .module = build_options }},
        if (desktop_wgz) &.{.{ .name = "prism_desktop", .module = prism_desktop }} else &.{},
        if (desktop_shell_mod) |m| &.{.{ .name = "desktop_shell", .module = m }} else &.{},
    }) catch @panic("OOM");
    const prism_app = b.addModule("prism_app", .{
        .root_source_file = b.path("src/backends/run_app.zig"),
        .target = target,
        .optimize = optimize,
        .imports = app_imports_all,
    });
    if (is_windows) {
        prism_app.linkSystemLibrary("user32", .{}); // the native arm delegates to USER32 widgets
        prism_app.linkSystemLibrary("gdi32", .{});
    }

    // `examples/app_tree.zig` as a NAMED module (not a relative `@import` from `src/cabi/` — Zig refuses
    // a relative import that walks outside the importing file's module-root directory, same reason
    // `spec_mod` below is named rather than relatively imported from `tools/`). Only `cabi_test.zig`'s
    // Grid row-equality test (01M1ST0DX, c-abi.md §12) references it — a test-only import that costs the
    // shipped `libprism_c.so` nothing (Zig's lazy analysis never compiles an unreferenced import), so it
    // is fine to carry on the same `prism_c` module the library itself builds from.
    const app_tree_mod = b.createModule(.{
        .root_source_file = b.path("examples/app_tree.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });

    // The C ABI (c-abi.md; the contract is include/prism_c.h) — a peer of `backends/`, imported by
    // nothing else. Same import set as `prism_app` (+ prism_app itself), gated on Windows the identical
    // way, since it drives `prism_app.runRoot` for `prism_tree_run`.
    const cabi_imports: []const std.Build.Module.Import = if (is_windows) &.{
        .{ .name = "prism", .module = prism },
        .{ .name = "prism_terminal", .module = prism_terminal },
        .{ .name = "prism_app", .module = prism_app },
        .{ .name = "prism_win32", .module = prism_win32 },
        .{ .name = "app_tree", .module = app_tree_mod },
    } else &.{
        .{ .name = "prism", .module = prism },
        .{ .name = "prism_terminal", .module = prism_terminal },
        .{ .name = "prism_app", .module = prism_app },
        .{ .name = "app_tree", .module = app_tree_mod },
    };
    const prism_c = b.addModule("prism_c", .{
        .root_source_file = b.path("src/cabi/cabi.zig"),
        .target = target,
        .optimize = optimize,
        .imports = cabi_imports,
    });
    const prism_c_lib = b.addLibrary(.{
        .name = "prism_c",
        .root_module = prism_c,
        .linkage = .dynamic,
    });
    if (is_windows) {
        prism_c.linkSystemLibrary("user32", .{});
        prism_c.linkSystemLibrary("gdi32", .{});
        prism_c.linkSystemLibrary("comctl32", .{});
        prism_c.linkSystemLibrary("ole32", .{}); // CoInitializeEx: the island thread is a COM STA (U2)
        prism_c.linkSystemLibrary("oleaut32", .{}); // BSTR / SAFEARRAY for the UI Automation providers (U2)
        prism_c.linkSystemLibrary("uiautomationcore", .{}); // UiaReturnRawElementProvider and the host provider (U2)
        // No manifest here on purpose (01M8SGNB3): Windows reads RT_MANIFEST id 1 only to create the PROCESS default
        // activation context, and only from the EXE; a DLL's id-1 resource is merely a dependency declaration for the
        // loader, and its id-2 resource applies only to an isolation-aware activation. Neither makes a window that
        // prism_c.dll creates under comctl32 v6, so embedding one here promised themed controls it could not deliver.
        // A C ABI host carries its own manifest (c-abi.md); combos work without it (win32_combo.zig).
    }
    if (!is_wasm) b.installArtifact(prism_c_lib); // installed by default (libprism_c.so / prism_c.dll)
    const cabi_step = b.step("cabi", "Build the prism C ABI shared library (libprism_c.so / prism_c.dll)");
    if (!is_wasm) cabi_step.dependOn(&b.addInstallArtifact(prism_c_lib, .{}).step);

    // ── the one-table generator (c-abi.md §12, tracker 01M1SKSW98) — ALWAYS built for the HOST (it runs
    // during the build, never on the target), regardless of `-Dtarget` ─────────────────────────────────
    // `spec.zig` is its own named module (not a relative `@import` from tools/) because Zig refuses a
    // relative import that walks outside the importing file's module-root directory.
    const spec_host_prism = prismModule(b, b.graph.host, .debug);
    const spec_mod = b.createModule(.{
        .root_source_file = b.path("src/cabi/spec.zig"),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{.{ .name = "prism", .module = spec_host_prism }},
    });
    // `abi.zig` (the status codes, tag sets, bit sets and capacities the header is formatted from) is named for the
    // same reason; `cabi.zig` imports it relatively, which is a different compilation.
    const abi_mod = b.createModule(.{
        .root_source_file = b.path("src/cabi/abi.zig"),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{.{ .name = "prism", .module = spec_host_prism }},
    });
    const gen_cabi_mod = b.createModule(.{
        .root_source_file = b.path("tools/gen-cabi.zig"),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{ .{ .name = "spec", .module = spec_mod }, .{ .name = "abi", .module = abi_mod }, .{ .name = "prism", .module = spec_host_prism } },
    });
    const gen_cabi_exe = b.addExecutable(.{ .name = "gen-cabi", .root_module = gen_cabi_mod });

    const gen_zig_path = "src/cabi/generated.zig";
    const header_path = "include/prism_c.h";
    const native_methods_path = "bindings/csharp/Prism/Generated/NativeMethods.Generated.cs";
    const gen_test_zig_path = "src/cabi/generated_test.zig";
    const cs_controls_dir_path = "bindings/csharp/Prism/Generated/Controls";

    // The five artifacts are source-tree paths the generator OVERWRITES in place, passed as make-phase path args (the
    // maker renders them relative to the child's cwd). In place rather than an output directory copied back by
    // `UpdateSourceFiles`: `write` also deletes Generated/Controls files for controls removed from spec.zig, which a
    // copy-to-source step cannot express. It always runs (side effects: it writes the source tree).
    const cabi_gen_run = b.addRunArtifact(gen_cabi_exe);
    cabi_gen_run.has_side_effects = true;
    cabi_gen_run.addArg("write");
    cabi_gen_run.addFileArg2(b.path(gen_zig_path), .{});
    cabi_gen_run.addFileArg2(b.path(header_path), .{});
    cabi_gen_run.addFileArg2(b.path(native_methods_path), .{});
    cabi_gen_run.addFileArg2(b.path(gen_test_zig_path), .{});
    cabi_gen_run.addDirectoryArg2(b.path(cs_controls_dir_path), .{});
    b.step("cabi-gen", "Regenerate generated.zig / prism_c.h / NativeMethods.Generated.cs / generated_test.zig / Generated/Controls/*.cs from spec.zig — run after editing spec.zig, then `zig build test` + bindings/csharp/test.sh, then commit").dependOn(&cabi_gen_run.step);

    // `check` regenerates into a fresh build-system output directory (never /tmp — Enix's CLAUDE.md) and diffs
    // byte-for-byte against the five committed artifacts above (the 5th, Generated/Controls, is a whole DIRECTORY
    // diffed file-by-file, catching a missing OR an extra file too); fails the build on any drift (same shape as
    // scenarios/generated.mk's own selftest in the Enix repo). It is cached: it re-runs exactly when the generator
    // (spec.zig and the embedded templates are compiled into it) or a committed artifact changes. A directory arg is
    // hashed by its path only, so each Generated/Controls file is also a file input, listed at configure time, and
    // the configuration depends on that directory's listing (a file added or removed reconfigures). It prints
    // nothing on success: a 0.17 Run step reports any stderr as a diagnostic, with the `failed command:` line.
    const cabi_check_run = b.addRunArtifact(gen_cabi_exe);
    cabi_check_run.addArg("check");
    _ = cabi_check_run.addOutputDirectoryArg2("cabi-check", .{});
    cabi_check_run.addFileArg2(b.path(gen_zig_path), .{});
    cabi_check_run.addFileArg2(b.path(header_path), .{});
    cabi_check_run.addFileArg2(b.path(native_methods_path), .{});
    cabi_check_run.addFileArg2(b.path(gen_test_zig_path), .{});
    cabi_check_run.addDirectoryArg2(b.path(cs_controls_dir_path), .{});
    try addDirectoryFileInputs(b, cabi_check_run, cs_controls_dir_path);
    const cabi_check_step = b.step("cabi-check", "Fail if generated.zig / prism_c.h / NativeMethods.Generated.cs / generated_test.zig / Generated/Controls/*.cs differ from a fresh `gen-cabi` run");
    cabi_check_step.dependOn(&cabi_check_run.step);

    const headless_step = b.step("run-headless-examples", "Run every headless example (no TTY, no window) and fail on a nonzero exit");
    inline for (examples) |ex| {
        // The Win32 example links USER32, so build it only for Windows targets (runtime os check ⇒
        // guard the body, not `continue`, which would be comptime control flow in an inline for).
        // Terminal-runtime examples (`terminal`, and `app` via prism_app) do not build for wasm.
        const wasm_skip = is_wasm and (ex.terminal or ex.app);
        if ((!ex.win32 or is_windows) and !wasm_skip) {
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
                mod.linkSystemLibrary("ole32", .{}); // CoInitializeEx: the island thread is a COM STA (U2)
                mod.linkSystemLibrary("oleaut32", .{}); // BSTR / SAFEARRAY for the UI Automation providers (U2)
                mod.linkSystemLibrary("uiautomationcore", .{}); // UiaReturnRawElementProvider and the host provider (U2)
            }
            const exe = b.addExecutable(.{ .name = b.fmt("prism-{s}", .{ex.name}), .root_module = mod });
            // Win32 GUI exes: suppress the console window by default (WINDOWS subsystem).
            // -Dwin32console=true restores CONSOLE so stdout/debug output flows in the terminal.
            if (ex.win32 and is_windows) {
                exe.subsystem = if (win32console) .console else .windows;
            }
            // Embed the comctl32-v6 manifest so the native controls use the modern themed implementations
            // (floating combo dropdown — no overlap with siblings). Windows targets that link USER32 only.
            if (is_windows and (ex.win32 or ex.app)) {
                addManifest(b, mod);
            }
            b.installArtifact(exe);
            const run = b.addRunArtifact(exe);
            run.addPassthruArgs();
            b.step(b.fmt("run-{s}", .{ex.name}), b.fmt("Run the {s} example", .{ex.name})).dependOn(&run.step);
            if (ex.headless_args) |args| {
                const hrun = b.addRunArtifact(exe);
                hrun.addArgs(args);
                hrun.has_side_effects = true; // checked by the gate every time, never a cached pass
                headless_step.dependOn(&hrun.step);
            }
            // `zig build run` ⇒ the first (headless) example, which runs anywhere.
            if (std.mem.eql(u8, ex.name, examples[0].name)) {
                b.step("run", "Run the default (headless) example").dependOn(&run.step);
            }
        }
    }

    // The gallery WITHOUT the comctl32-v6 manifest (checklist item 17 of 01M8QEP4K: native combos must open with and
    // without it): same root file, same links, no `addManifest`. Windows targets only.
    if (is_windows) {
        const nm_mod = b.createModule(.{
            .root_source_file = b.path("examples/win32_gallery.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "prism", .module = prism },
                .{ .name = "prism_win32", .module = prism_win32 },
            },
        });
        nm_mod.linkSystemLibrary("user32", .{});
        nm_mod.linkSystemLibrary("gdi32", .{});
        nm_mod.linkSystemLibrary("comctl32", .{});
        nm_mod.linkSystemLibrary("ole32", .{}); // CoInitializeEx: the island thread is a COM STA (U2)
        nm_mod.linkSystemLibrary("oleaut32", .{}); // BSTR / SAFEARRAY for the UI Automation providers (U2)
        nm_mod.linkSystemLibrary("uiautomationcore", .{}); // UiaReturnRawElementProvider and the host provider (U2)
        const nm_exe = b.addExecutable(.{ .name = "prism-win32_gallery_nomanifest", .root_module = nm_mod });
        nm_exe.subsystem = if (win32console) .console else .windows;
        b.installArtifact(nm_exe);
    }

    // Bisection aid (01M0TM9H8): filter test names by substring within a single `zig build test`
    // invocation, e.g. `zig build test -Dtest-filter=runEnixTerminal` to isolate one test binary's
    // hang without editing source. Applies to every test binary below (Zig's own `TestOptions.filters`,
    // OR'd substring match) — a plain `zig build test` (no filter) runs everything, unchanged.
    const test_filter = b.option([]const u8, "test-filter", "Filter test names by substring (all test binaries)");
    const test_filters: []const []const u8 = if (test_filter) |f| &.{f} else &.{};
    // 0.17 caches a passed test run: with no input change, `zig build test` executes nothing and its summary carries
    // no test count. `-Dtest-rerun` re-executes every test binary (nothing recompiles: the option reaches no module),
    // so the summary always reports the full "N/N tests passed" (scripts/gate.sh's host leg).
    const test_rerun = b.option(bool, "test-rerun", "Re-execute every test binary even when its passed run is cached (the count is always reported)") orelse false;

    const test_step = b.step("test", "Run prism unit tests");
    const unit = b.addTest(.{ .root_module = prism, .filters = test_filters });
    test_step.dependOn(testRun(b, unit, test_rerun));
    // Inviolability probe for `Image.bindPixels`: the two misuses must FAIL to compile with the named
    // text (`expect_errors`), the right-sized form must compile. Compiler diagnostics, never `nm`.
    const probe_step = b.step("probe-image-bind", "Image.bindPixels compile-fail probes (mis-sized buffer, zero extent) + positive probe");
    const probes = [_]struct { file: []const u8, expect: ?[]const u8 }{
        .{ .file = "probes/image_bind_short.zig", .expect = "expected type '*const [76800]u32', found '*[100]u32'" },
        .{ .file = "probes/image_bind_zero.zig", .expect = "Image.bindPixels: zero extent" },
        .{ .file = "probes/image_bind_ok.zig", .expect = null },
    };
    for (probes) |p| {
        const probe_mod = b.createModule(.{
            .root_source_file = b.path(p.file),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "prism", .module = prism }},
        });
        const probe_obj = b.addObject(.{ .name = "probe-image-bind", .root_module = probe_mod });
        if (p.expect) |text| probe_obj.expect_errors = .{ .contains = text };
        probe_step.dependOn(&probe_obj.step);
    }
    test_step.dependOn(probe_step);
    // Inviolability probes for the tick's frame time: `Instant` is not an integer, and the old
    // `fn (?*anyopaque) void` tick no longer fits `Options.on_tick`; the `since` form compiles.
    const tick_probe_step = b.step("probe-tick-time", "Tick/Instant compile-fail probes (no u64, no arithmetic, old on_tick signature) + positive probe");
    const tick_probes = [_]struct { file: []const u8, expect: ?[]const u8 }{
        .{ .file = "probes/tick_now_u64.zig", .expect = "expected type 'u64', found 'core.time.Instant'" },
        .{ .file = "probes/tick_now_arith.zig", .expect = "incompatible types: 'core.time.Instant' and 'comptime_int'" },
        .{ .file = "probes/tick_old_fn.zig", .expect = "expected type '*const fn (?*anyopaque, core.time.Tick) void', found '*const fn (?*anyopaque) void'" },
        .{ .file = "probes/tick_since_ok.zig", .expect = null },
    };
    for (tick_probes) |p| {
        const probe_mod = b.createModule(.{
            .root_source_file = b.path(p.file),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "prism", .module = prism }, .{ .name = "prism_app", .module = prism_app } },
        });
        const probe_obj = b.addObject(.{ .name = "probe-tick-time", .root_module = probe_mod });
        if (p.expect) |text| probe_obj.expect_errors = .{ .contains = text };
        tick_probe_step.dependOn(&probe_obj.step);
    }
    test_step.dependOn(tick_probe_step);
    test_step.dependOn(cabi_check_step); // c-abi.md §12: generated.zig/prism_c.h/NativeMethods.Generated.cs must match spec.zig
    // The platform-free halves of the win32 backend, extracted from win32.zig (which is @compileError-guarded Windows-only) so
    // their host-unit tests run on any host; win32.zig re-exports them. `prism` is whether the root imports the library (the
    // pure ones import nothing). Add one by appending here: a root left out of this table is a test file no leg reaches.
    const win32_host_roots = [_]struct { file: []const u8, prism: bool, wgz_input: bool = false }{
        .{ .file = "win32_com", .prism = false }, // COM by hand: GUIDs, VARIANT/BSTR/SAFEARRAY, the provider and client vtables, checked against the headers (U2, 01M9V871T)
        .{ .file = "win32_uia", .prism = true }, // the UI Automation providers: hit test, runtime ids (U2, 01M9V871T)
        .{ .file = "win32_uia_act", .prism = true }, // what a UI Automation pattern does to a control: cap-checked verbs, typed setters (U3, 01M9V871V)
        .{ .file = "win32_uia_text", .prism = true }, // UI Automation Text pattern: ranges over a node's text, units, moves, cell-grid boxes (01M9VPQDG)
        .{ .file = "win32_uia_map", .prism = true }, // UI Automation: role + kind to ControlType, patterns, properties, synthesized radio groups (U1, 01M9V871F)
        .{ .file = "win32_theme", .prism = true }, // what a native control is handed: WM_CTLCOLOR* answers, LVM_/TVM_ colours, the classic lever, the system colours (W1, W2)
        .{ .file = "win32_darkmode", .prism = false }, // the dark-mode ordinals behind one gate: build, kill switch, a partial set is none (W1, 01M9V871Q)
        .{ .file = "win32_tooltip", .prism = false }, // Tooltip TTM_*/TOOLINFOW helpers (01KXK2Q75)
        .{ .file = "win32_coords", .prism = true }, // host px / island px / island cells; click and owner-draw layout (01M28TC8H)
        .{ .file = "win32_tabpage", .prism = true }, // where a tab control's page sits, agreeing with TabControl's arrange (01M8X8EN3)
        .{ .file = "win32_wide", .prism = false }, // UTF-8 to UTF-16 for the W APIs, sized before any write (01M8SDAEJ)
        .{ .file = "win32_clipboard", .prism = true }, // CF_UNICODETEXT sizing, CRLF, call order, block ownership (01M8X8EN5)
        .{ .file = "win32_context", .prism = true }, // WM_CONTEXTMENU: origin, surface, ListView row and anchor (01M8XMBKEP)
        .{ .file = "win32_overlay", .prism = true }, // overlay reconcile decisions (rendering-projections.md 3a, 01M28MT3F)
        .{ .file = "win32_realize", .prism = true }, // whether Window.realize descends into a mapped control's children (01M8SGNB1)
        .{ .file = "win32_combo", .prism = false }, // the HWND height of a native combo (01M8SGNB3)
        .{ .file = "win32_statusbar", .prism = false }, // SB_GETBORDERS part chrome, which parts carry a tooltip (01M8W93NC)
        .{ .file = "win32_tree", .prism = false }, // TreeView expand/collapse routing, rebuild, echo suppression (01M8SVY7H)
        .{ .file = "win32_listscroll", .prism = true }, // a LISTBOX under a ScrollViewer host (01M8SX6ET)
        .{ .file = "win32_edit", .prism = true }, // EDIT typing readback: echo vs user edit, UTF-16 sizing (01M8SF096)
        .{ .file = "win32_list", .prism = false }, // LISTBOX/COMBOBOX refill and selection (01M8SSJT9)
        .{ .file = "win32_notify", .prism = false }, // which child notifications a ScrollViewer host forwards (01M8WBF7Z)
        .{ .file = "win32_sash", .prism = true, .wgz_input = true }, // the SplitView sash: point, cursor, arrow keys, grab, move test (01M8W93NCZ)
        .{ .file = "win32_scroll", .prism = false }, // scroll-code step arithmetic and the follow-tail bottom test (01M970B8V)
        .{ .file = "win32_textscroll", .prism = false }, // what a native TextArea keeps of scroll and selection when the model pushes text (01M970S55)
        .{ .file = "win32_activation", .prism = true }, // what caps a control presents on user activation (01M2EZYZ1S)
        .{ .file = "win32_keys", .prism = true, .wgz_input = true }, // WM_KEYDOWN/WM_KEYUP: wgz's scancode decode to Key, consumed edges (01M8QEP4D, 01M978DQN)
        .{ .file = "win32_consts", .prism = false }, // every WM_/VK_/LVM_/TV/TCN/UDN/TB constant and RECT, declared once; derived codes vs header literals (01M970B9K)
        .{ .file = "win32_pointer", .prism = true }, // mouse message to PointerInput, leave tracker, capture (01M8QSBE6)
        .{ .file = "wgz_key_map", .prism = true, .wgz_input = true }, // the one wgz Key to prism Key map both win32_keys and desktop_wgz import (01M98VCD2)
    };
    for (win32_host_roots) |r| {
        // A test root that needs wgz exists only in prism's own (root) build: as a dependency `b.pkg_hash` is not empty, and Enix
        // consumes prism without wgz, so a lazy `wgz` request from here would make every consumer fetch it (scripts/package-check.sh).
        if (r.wgz_input and b.pkg_hash.len != 0) continue;
        const m = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/backends/{s}.zig", .{r.file})),
            .target = target,
            .optimize = optimize,
            .imports = if (r.prism) &.{.{ .name = "prism", .module = prism }} else &.{},
        });
        // wgz's input package is pure (no dependencies, any target), so its `input_only` instance serves a host test of the root build.
        if (r.wgz_input) {
            if (wgzInputDep(b)) |d| {
                m.addImport("wgz_input", d.module("wgz_input"));
                // `win32_keys` (and so `win32_sash`) imports the key map by name: a module of this same configuration, not the file.
                if (!std.mem.eql(u8, r.file, "wgz_key_map")) m.addImport("wgz_key_map", wgzKeyMapModule(b, target, optimize, prism, d.module("wgz_input")));
            }
        }
        test_step.dependOn(testRun(b, b.addTest(.{ .root_module = m, .filters = test_filters }), test_rerun));
    }
    // The `runApp` dispatcher's host-testable half (mode parse + cell→framebuffer render-to-buffer +
    // the semantic projection smoke). A separate test root since it pulls the backend modules.
    const app_unit = b.addTest(.{ .root_module = prism_app, .filters = test_filters }); // inherits prism_app's user32/gdi32 link on Windows
    test_step.dependOn(testRun(b, app_unit, test_rerun));
    // The hosted-terminal loop's input half (`pumpInput`), over a scripted terminal.
    const terminal_unit = b.addTest(.{ .root_module = prism_terminal, .filters = test_filters });
    test_step.dependOn(testRun(b, terminal_unit, test_rerun));

    // The browser host's export bodies (`web_core.zig`): plain functions over a `PixelSession`, so their
    // tests run on the host. `web.zig` (the wasm shell over them) is built only for wasm, below.
    const web_core_mod = b.createModule(.{
        .root_source_file = b.path("src/backends/web_core.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const web_core_unit = b.addTest(.{ .root_module = web_core_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, web_core_unit, test_rerun));

    // The desktop host's core (`desktop_core.zig`): `DesktopApp` over a `PixelSession` behind a `Shell`, no
    // dependency but `prism`, so it is tested here against a recording shell on every platform.
    const desktop_core_mod = b.createModule(.{
        .root_source_file = b.path("src/backends/desktop_core.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const desktop_core_unit = b.addTest(.{ .root_module = desktop_core_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, desktop_core_unit, test_rerun));
    if (desktop_wgz_mod) |m| {
        const desktop_wgz_unit = b.addTest(.{ .root_module = m, .filters = test_filters });
        test_step.dependOn(testRun(b, desktop_wgz_unit, test_rerun));
    }
    if (desktop_shell_mod) |m| {
        const desktop_shell_unit = b.addTest(.{ .root_module = m, .filters = test_filters });
        test_step.dependOn(testRun(b, desktop_shell_unit, test_rerun));
    }

    // The C ABI's host-unit tests (cabi.zig calls its own `export fn`s directly as Zig functions over a
    // `std.testing.allocator`-backed tree — a leak fails the test).
    // Its module is the exported `prism_c` plus two file imports only the tests read, which therefore live here and not on the
    // exported module (a fetched package has no `bindings/`, and an exported module must not name files outside `.paths`):
    // the committed header, embedded for `cabi_test.zig`'s version-agreement check (01M28T85G BUG 8): the header is what a
    // caller compiles against and the library what it links, so a test fails the build when their PRISM_ABI_MAJOR/MINOR
    // disagree; and the C# binding's own hand-written copy of the same number (01M28J533): `NativeMethods.AbiMajor` is NOT
    // generated, and a major bump that misses it makes every `new PrismTree()` throw (the ABI-3 bump did exactly that, and
    // it surfaced only on a real Windows desktop, CHANGELOG 2026-09-14).
    const cabi_test_mod = b.createModule(.{
        .root_source_file = b.path("src/cabi/cabi.zig"),
        .target = target,
        .optimize = optimize,
        .imports = cabi_imports,
    });
    if (is_windows) {
        cabi_test_mod.linkSystemLibrary("user32", .{});
        cabi_test_mod.linkSystemLibrary("gdi32", .{});
        cabi_test_mod.linkSystemLibrary("comctl32", .{});
        cabi_test_mod.linkSystemLibrary("ole32", .{}); // CoInitializeEx: the island thread is a COM STA (U2)
        cabi_test_mod.linkSystemLibrary("oleaut32", .{}); // BSTR / SAFEARRAY for the UI Automation providers (U2)
        cabi_test_mod.linkSystemLibrary("uiautomationcore", .{}); // UiaReturnRawElementProvider and the host provider (U2)
    }
    cabi_test_mod.addAnonymousImport("prism_c_h", .{ .root_source_file = b.path("include/prism_c.h") });
    cabi_test_mod.addAnonymousImport("native_methods_generated_cs", .{ .root_source_file = b.path("bindings/csharp/Prism/Generated/NativeMethods.Generated.cs") });
    const cabi_unit = b.addTest(.{ .root_module = cabi_test_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, cabi_unit, test_rerun));

    // The generator's OWN mechanical-rendering tests (01M28T65K): gen-cabi.zig's `.usize`/`.signal`/
    // `.caps` ArgKind rendering has no MECHANICAL consumer in `spec.zig`'s `specs` today (RadioButton/
    // RemotePane/TableView's real uses are all frozen), so `cabi-check`'s own byte-diff never reaches
    // it — this test root calls the emitters directly against a synthetic `ControlSpec` (declared inside
    // gen-cabi.zig itself, never added to `specs`) so a regression in that rendering still fails a build
    // instead of reading as untested coverage.
    const gen_cabi_unit = b.addTest(.{ .root_module = gen_cabi_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, gen_cabi_unit, test_rerun));

    // The gallery's View+VM (`examples/gallery_view.zig`) is projection-agnostic (imports only `prism`),
    // so its View+VM unit tests run on the host — the win32 example is a thin host over it. A separate
    // test root because examples aren't part of the library module.
    const gallery_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/gallery_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const gallery_view_unit = b.addTest(.{ .root_module = gallery_view_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, gallery_view_unit, test_rerun));

    // `examples/live_gallery.zig`'s key policy over the input pump, host-tested with a byte script (no terminal).
    const live_gallery_mod = b.createModule(.{
        .root_source_file = b.path("examples/live_gallery.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "prism", .module = prism },
            .{ .name = "prism_terminal", .module = prism_terminal },
        },
    });
    const live_gallery_unit = b.addTest(.{ .root_module = live_gallery_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, live_gallery_unit, test_rerun));

    // The "Win32 checks" pages (`examples/win32_checks_view.zig`, tracker 01M8QEP4K): projection-agnostic like
    // gallery_view, so the page's handlers (menu fire counters, cap toggle, timer close, setItems swaps, cursor
    // moves, lazy tree) are host-tested here; `win32_gallery` adds the pages to its tab strip.
    const win32_checks_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/win32_checks_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const win32_checks_view_unit = b.addTest(.{ .root_module = win32_checks_view_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, win32_checks_view_unit, test_rerun));

    // The win32_window View+VM (`examples/win32_window_view.zig`) is also projection-agnostic, so its
    // host tests run anywhere. Separate test root for the same reason as gallery_view.
    const win32_window_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/win32_window_view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
    const win32_window_view_unit = b.addTest(.{ .root_module = win32_window_view_mod, .filters = test_filters });
    test_step.dependOn(testRun(b, win32_window_view_unit, test_rerun));

    // ── real-Windows GUESS-LIST verify probe (tracker 01KXK2Q7B) ────────────────────────────────────
    // A test binary FIXED to x86_64-windows-gnu regardless of `-Dtarget` (win32.zig is Windows-only, so
    // this can never build/run on the host — it's meant to be copied to / executed under real Windows).
    // `zig build build-win32-verify` cross-compiles it; run the emitted exe directly (WSL executes a
    // Windows PE transparently, confirmed 2026-07-16) to exercise the win32 backend's GUESS-LIST structs
    // and behavioral assumptions (hwndFrom forwarding, real WM_NOTIFY/WM_DRAWITEM payloads) against a
    // real OS. Not wired into `test_step` — it never runs on the host, only via an explicit invocation.
    const win32_verify_target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    const win32_verify_prism = prismModule(b, win32_verify_target, optimize);
    const win32_verify_terminal = b.createModule(.{
        .root_source_file = b.path("src/backends/terminal.zig"),
        .target = win32_verify_target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = win32_verify_prism }},
    });
    const win32_verify_mod = b.createModule(.{
        .root_source_file = b.path("src/backends/win32.zig"),
        .target = win32_verify_target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "prism", .module = win32_verify_prism }, .{ .name = "prism_terminal", .module = win32_verify_terminal } },
    });
    // `wgz_input` for the Windows test binary: the full instance's under the desktop option (the desktop-verify exe below
    // resolves that same instance), else an `input_only` one for a Windows target. Neither: `build-win32-verify` fails with a
    // message (a consumer on another target fetches no wgz; prism's own root build fetches the input-only one for its host tests).
    var win32_verify_has_wgz = true;
    if (desktop_wgz) {
        if (wgzFullDep(b, win32_verify_target, optimize)) |d| {
            win32_verify_mod.addImport("wgz_input", d.module("wgz_input"));
            win32_verify_mod.addImport("wgz_key_map", wgzKeyMapModule(b, win32_verify_target, optimize, win32_verify_prism, d.module("wgz_input")));
        }
    } else if (is_windows) {
        if (wgzInputDep(b)) |d| {
            win32_verify_mod.addImport("wgz_input", d.module("wgz_input"));
            win32_verify_mod.addImport("wgz_key_map", wgzKeyMapModule(b, win32_verify_target, optimize, win32_verify_prism, d.module("wgz_input")));
        }
    } else {
        win32_verify_has_wgz = false;
    }
    win32_verify_mod.linkSystemLibrary("user32", .{});
    win32_verify_mod.linkSystemLibrary("gdi32", .{});
    win32_verify_mod.linkSystemLibrary("comctl32", .{});
    win32_verify_mod.linkSystemLibrary("ole32", .{}); // CoInitializeEx: the island thread is a COM STA (U2)
    win32_verify_mod.linkSystemLibrary("oleaut32", .{}); // BSTR / SAFEARRAY for the UI Automation providers (U2)
    win32_verify_mod.linkSystemLibrary("uiautomationcore", .{}); // UiaReturnRawElementProvider and the host provider (U2)
    // Embed the SAME comctl32-v6 manifest the real examples use (win32.rc) — without it this test binary
    // runs against the legacy (v5) unthemed comctl32 codepath, which behaves differently enough that a
    // behavioral check (e.g. the header NM_CUSTOMDRAW forwarding) can validly pass/fail differently than
    // it would under the real app's actual (v6-manifested) runtime. Found 2026-07-16: the header-
    // forwarding probe never saw a header-sourced notification until this was added.
    addManifest(b, win32_verify_mod);
    const win32_verify_test = b.addTest(.{ .root_module = win32_verify_mod, .name = "win32-verify", .filters = test_filters });
    const win32_verify_install = b.addInstallArtifact(win32_verify_test, .{
        .dest_dir = .{ .override = .{ .custom = "win32-verify" } },
    });
    // win32_proc (tracker 01M970B8Z): what win32-drive and conpty-run share for starting a child. Its pure halves (MSVCRT
    // argument quoting, the bounded print) are host-tested here; the Windows calls cross-compile with the two tools.
    const win32_proc_test = b.addTest(.{
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/win32_proc.zig"), .target = target, .optimize = optimize }),
        .filters = test_filters,
    });
    test_step.dependOn(testRun(b, win32_proc_test, test_rerun));
    // ── win32-drive (tracker 01M8XMDMH): the out-of-process half of the real-Windows checklist ───────────
    // A Windows exe, fixed to x86_64-windows-gnu, that starts the gallery exes (and trk-gui --mode native), drives them
    // with SendMessage/PostMessage, reads the gallery's event log back, and saves a PrintWindow PNG per page.
    // `zig build win32-drive` installs it to `<prefix>/win32-drive/`; `scripts/win32-drive.sh` builds the gallery exes
    // and runs it through WSL interop. Not a gate leg: it needs a Windows desktop session.
    const win32_drive_mod = b.createModule(.{
        .root_source_file = b.path("tools/win32_drive.zig"),
        .target = win32_verify_target,
        .optimize = optimize,
    });
    win32_drive_mod.linkSystemLibrary("user32", .{});
    win32_drive_mod.linkSystemLibrary("gdi32", .{});
    win32_drive_mod.linkSystemLibrary("kernel32", .{});
    const win32_drive_exe = b.addExecutable(.{ .name = "win32-drive", .root_module = win32_drive_mod });
    const win32_drive_install = b.addInstallArtifact(win32_drive_exe, .{
        .dest_dir = .{ .override = .{ .custom = "win32-drive" } },
    });
    b.step("win32-drive", "Cross-build tools/win32_drive.zig (the real-Windows driver; run it with scripts/win32-drive.sh)").dependOn(&win32_drive_install.step);

    // ── desktop-verify (tracker 01M8XMCPMV): the wgz shell on a real Windows desktop ─────────────────────
    // A Windows test exe (fixed x86_64-windows-gnu) that opens the shell's window over a small tree, drives it with posted
    // messages and reads it back with PrintWindow (src/backends/desktop_verify.zig). `zig build desktop-verify
    // -Ddesktop=wgz` cross-builds it and runs it through WSL interop. Not a gate leg: it needs a Windows desktop session.
    // It needs the option because that option is the only thing that asks the build for wgz (a plain build never resolves it).
    const desktop_verify_step = b.step("desktop-verify", "Run the wgz shell on a real Windows desktop through WSL interop (needs -Ddesktop=wgz and a desktop session)");
    // The same exe built and not run, so the gate's desktop leg compiles it (nothing else in the build references it).
    const desktop_verify_build_step = b.step("desktop-verify-build", "Cross-build the desktop-verify exe without running it (needs -Ddesktop=wgz)");
    if (desktop_wgz) {
        const v_wgz_dep = wgzFullDep(b, win32_verify_target, optimize);
        if (v_wgz_dep) |d| {
            const v_core = b.createModule(.{
                .root_source_file = b.path("src/backends/desktop_core.zig"),
                .target = win32_verify_target,
                .optimize = optimize,
                .imports = &.{.{ .name = "prism", .module = win32_verify_prism }},
            });
            const v_wgz = d.module("wgz");
            v_core.addImport("wgz", v_wgz);
            const v_adapt = b.createModule(.{
                .root_source_file = b.path("src/backends/desktop_wgz.zig"),
                .target = win32_verify_target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "prism", .module = win32_verify_prism },
                    .{ .name = "prism_desktop", .module = v_core },
                    .{ .name = "wgz", .module = v_wgz },
                    .{ .name = "wgz_key_map", .module = wgzKeyMapModule(b, win32_verify_target, optimize, win32_verify_prism, d.module("wgz_input")) },
                    .{ .name = "prism_build_options", .module = build_options },
                },
            });
            const v_shell = desktopShellModule(b, win32_verify_target, optimize, win32_verify_prism, v_core, v_adapt, v_wgz);
            const v_test = b.createModule(.{
                .root_source_file = b.path("src/backends/desktop_verify.zig"),
                .target = win32_verify_target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "prism", .module = win32_verify_prism },
                    .{ .name = "prism_desktop", .module = v_core },
                    .{ .name = "desktop_shell", .module = v_shell },
                    .{ .name = "wgz", .module = v_wgz }, // the fake IME, `wgz.win32.testing.FakeIme`
                },
            });
            v_test.linkSystemLibrary("user32", .{});
            v_test.linkSystemLibrary("gdi32", .{});
            addManifest(b, v_test);
            const v_exe = b.addTest(.{ .root_module = v_test, .name = "desktop-verify" });
            const v_install = b.addInstallArtifact(v_exe, .{ .dest_dir = .{ .override = .{ .custom = "desktop-verify" } } });
            const v_run = b.addRunArtifact(v_exe);
            v_run.has_side_effects = true; // a real window: every invocation runs it
            desktop_verify_step.dependOn(&v_install.step);
            desktop_verify_step.dependOn(&v_run.step);
            desktop_verify_build_step.dependOn(&v_install.step);
        }
    } else {
        const no_option = b.addFail("desktop-verify needs -Ddesktop=wgz: that option is what makes the build fetch wgz");
        desktop_verify_step.dependOn(&no_option.step);
        desktop_verify_build_step.dependOn(&no_option.step);
    }

    // ── desktop-verify-x11 (tracker 01M8ZKGWN): the wgz shell on Linux, headless under an Xvfb of its own ──────────
    // The same driver (src/backends/desktop_verify.zig) built native: it starts Xvfb, points the Vulkan loader at lavapipe,
    // drives the window through XTEST from a second X connection and reads it back with GetImage. Needs Xvfb on PATH (or
    // WGZ_XVFB) and a Vulkan driver (lavapipe); scripts/gate.sh's desktop leg runs it when both exist. Not for another target.
    const desktop_verify_x11_step = b.step("desktop-verify-x11", "Run the wgz shell headless under Xvfb on Linux, driven by XTEST (needs -Ddesktop=wgz, Xvfb and lavapipe)");
    const desktop_verify_x11_build_step = b.step("desktop-verify-x11-build", "Build the Linux desktop-verify exe without running it (needs -Ddesktop=wgz)");
    const linux_desktop_target = target.result.os.tag == .linux and !target.result.abi.isAndroid();
    if (desktop_wgz and linux_desktop_target) {
        if (desktop_shell_mod) |shell_mod| {
            const x_test = b.createModule(.{
                .root_source_file = b.path("src/backends/desktop_verify.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .imports = &.{
                    .{ .name = "prism", .module = prism },
                    .{ .name = "prism_desktop", .module = prism_desktop },
                    .{ .name = "desktop_shell", .module = shell_mod },
                    .{ .name = "wgz", .module = desktop_wgz_root.? },
                },
            });
            const x_exe = b.addTest(.{ .root_module = x_test, .name = "desktop-verify-x11" });
            const x_install = b.addInstallArtifact(x_exe, .{ .dest_dir = .{ .override = .{ .custom = "desktop-verify-x11" } } });
            const x_run = b.addRunArtifact(x_exe);
            x_run.has_side_effects = true; // a real server and window: every invocation runs it
            desktop_verify_x11_step.dependOn(&x_install.step);
            desktop_verify_x11_step.dependOn(&x_run.step);
            desktop_verify_x11_build_step.dependOn(&x_install.step);
        }
    } else {
        const no_option = b.addFail("desktop-verify-x11 needs -Ddesktop=wgz and a Linux (not Android) target: that option is what makes the build fetch wgz");
        desktop_verify_x11_step.dependOn(&no_option.step);
        desktop_verify_x11_build_step.dependOn(&no_option.step);
    }

    // ── conpty-run (tracker 01M8XMDMP): a ConPTY runner so a `--mode terminal` program runs on a real console ──────
    // A Windows exe (fixed x86_64-windows-gnu) that attaches a child to a pseudo console and saves its output;
    // `scripts/conpty-check.sh` uses it to run the C# sample's terminal mode. Not a gate leg: it needs Windows.
    const conpty_run_mod = b.createModule(.{
        .root_source_file = b.path("tools/conpty_run.zig"),
        .target = win32_verify_target,
        .optimize = optimize,
    });
    conpty_run_mod.linkSystemLibrary("kernel32", .{});
    const conpty_run_exe = b.addExecutable(.{ .name = "conpty-run", .root_module = conpty_run_mod });
    const conpty_run_install = b.addInstallArtifact(conpty_run_exe, .{
        .dest_dir = .{ .override = .{ .custom = "conpty-run" } },
    });
    b.step("conpty-run", "Cross-build tools/conpty_run.zig (the ConPTY runner; run it with scripts/conpty-check.sh)").dependOn(&conpty_run_install.step);

    // ── wasm32 library cross-build check ─────────────────────────────────────────────────────────────
    // Compiles the prism LIBRARY module (never the examples/backends: std.Io.Threaded, reached by their
    // default log/panic paths, does not build for wasm) for wasm32-freestanding, where pointers are 4
    // bytes. Run by scripts/gate.sh beside the x86_64-windows-gnu cross-build.
    const wasm32_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm32_prism = prismModule(b, wasm32_target, optimize);
    const wasm32_root = b.createModule(.{
        .root_source_file = b.path("src/wasm32_check.zig"),
        .target = wasm32_target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = wasm32_prism }},
    });
    const wasm32_obj = b.addObject(.{ .name = "prism-wasm32-check", .root_module = wasm32_root });
    b.step(
        "check-wasm32",
        "Cross-compile the prism library module for wasm32-freestanding (regression check; no output installed)",
    ).dependOn(&wasm32_obj.step);

    // ── the browser host (prism_web; rendering-projections.md "Pixel hosts" item 8) ─────────────────
    // `web_demo` for wasm32-freestanding and wasm32-wasi (reactor), installed under `zig-out/web/`, and
    // the `check-web` step: both builds plus the probe roots that must compile (wasm) or must FAIL with the
    // named message (a native target; a wasi command). Always these fixed targets, whatever `-Dtarget` is.
    const web_install = b.step("web", "Build web_demo for wasm32-freestanding and wasm32-wasi (reactor) into zig-out/web/");
    const check_web = b.step("check-web", "Build web_demo for both wasm targets and run the prism_web compile-fail probes (and one web_bench variant)");
    const WebTarget = struct { name: []const u8, query: std.Target.Query, reactor: bool };
    const web_targets = [_]WebTarget{
        .{ .name = "freestanding", .query = .{ .cpu_arch = .wasm32, .os_tag = .freestanding }, .reactor = false },
        .{ .name = "wasi", .query = .{ .cpu_arch = .wasm32, .os_tag = .wasi }, .reactor = true },
    };
    for (web_targets) |wt| {
        const wtarget = b.resolveTargetQuery(wt.query);
        const w_prism = prismModule(b, wtarget, optimize);
        const w_web = webModule(b, wtarget, optimize, w_prism);
        const w_app = webAppModule(b, wtarget, optimize, w_prism, w_web);
        const w_demo = b.createModule(.{
            .root_source_file = b.path("examples/web_demo.zig"),
            .target = wtarget,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "prism", .module = w_prism },
                .{ .name = "prism_app", .module = w_app },
                .{ .name = "prism_web", .module = w_web },
            },
        });
        const demo = b.addExecutable(.{ .name = b.fmt("web_demo_{s}", .{wt.name}), .root_module = w_demo });
        // The page calls std's start export once and then the `prism_web_*` exports, so keep every export.
        demo.rdynamic = true;
        if (wt.reactor) demo.wasi_exec_model = .reactor;
        const inst = b.addInstallArtifact(demo, .{ .dest_dir = .{ .override = .{ .custom = "web" } } });
        web_install.dependOn(&inst.step);
        check_web.dependOn(&inst.step);

        // The positive probe: the same import compiles for this target.
        const ok_mod = b.createModule(.{
            .root_source_file = b.path("probes/web_host.zig"),
            .target = wtarget,
            .optimize = optimize,
            .imports = &.{.{ .name = "prism_web", .module = w_web }},
        });
        const ok_obj = b.addObject(.{ .name = b.fmt("probe-web-ok-{s}", .{wt.name}), .root_module = ok_mod });
        if (wt.reactor) ok_obj.wasi_exec_model = .reactor;
        check_web.dependOn(&ok_obj.step);
    }
    b.getInstallStep().dependOn(web_install);
    // `web-test`: the page half under Node. The harness loads the built `.wasm` of both OS tags through
    // `prism_web.js`'s DOM-free core and asserts on the real ABI (a recording canvas stub, a manual frame pump).
    const web_test = b.step("web-test", "Run tools/web-harness.mjs (Node) against the built web_demo wasm of both OS tags");
    const harness = b.addSystemCommand(&.{ "node", "--disable-warning=ExperimentalWarning" });
    harness.addFileArg2(b.path("tools/web-harness.mjs"), .{});
    harness.addDirectoryArg2(.{ .relative = .{ .base = .install_prefix, .sub_path = "web" } }, .{});
    harness.has_side_effects = true;
    harness.step.dependOn(web_install);
    web_test.dependOn(&harness.step);
    // `web-bench-build`: the per-frame cost measurement's builds (`tools/web-bench.mjs`; the gate builds one variant, in `check-web`).
    // `examples/web_bench.zig` for wasm32-freestanding at `.fast` and `.small`, with and without
    // the GalleryScene, with and without the RGBA conversion (`stub_rgba`), under `zig-out/web-bench/`.
    const web_bench_build = b.step("web-bench-build", "Build the web_bench variants (fast/small x demo/gallery x conversion/stubbed) into zig-out/web-bench/");
    for ([_]std.lang.Optimize{ .fast, .small }) |bo| {
        for ([_]bool{ false, true }) |gallery| {
            for ([_]bool{ false, true }) |stub| {
                const wtarget = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
                const opts = b.addOptions();
                opts.addOption(bool, "gallery", gallery);
                opts.addOption(bool, "stub_rgba", stub);
                const bp = prismModule(b, wtarget, bo);
                const bw = webModule(b, wtarget, bo, bp);
                const ba = webAppModule(b, wtarget, bo, bp, bw);
                const bm = b.createModule(.{
                    .root_source_file = b.path("examples/web_bench.zig"),
                    .target = wtarget,
                    .optimize = bo,
                    .imports = &.{
                        .{ .name = "prism", .module = bp },
                        .{ .name = "prism_app", .module = ba },
                        .{ .name = "prism_web", .module = bw },
                        .{ .name = "bench_options", .module = opts.createModule() },
                    },
                });
                const exe = b.addExecutable(.{
                    .name = b.fmt("web_bench_{s}_{s}_{s}", .{ @tagName(bo), if (gallery) "gallery" else "demo", if (stub) "stub" else "conv" }),
                    .root_module = bm,
                });
                exe.rdynamic = true;
                const bench_inst = b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = .{ .custom = "web-bench" } } });
                web_bench_build.dependOn(&bench_inst.step);
                // One variant (the heaviest: the gallery scene, the real RGBA conversion) in `check-web`, so web_bench cannot rot.
                if (bo == .small and gallery and !stub) check_web.dependOn(&bench_inst.step);
            }
        }
    }
    // The refusals. Each probe is a standalone root importing a `prism_web` built for the refused target. The
    // expected text is the END of the compiler's error line (`expect_errors` matches by line suffix).
    const web_refusals = [_]struct { name: []const u8, query: std.Target.Query, expect: []const u8 }{
        .{ .name = "native", .query = .{ .cpu_arch = .x86_64, .os_tag = .linux }, .expect = "prism_web is the wasm32 browser host; this target is x86_64-linux" },
        .{ .name = "wasi-command", .query = .{ .cpu_arch = .wasm32, .os_tag = .wasi }, .expect = "prism_web on wasm32-wasi needs the reactor exec model (exe.wasi_exec_model = .reactor): a command's _start exits the instance when main returns" },
    };
    for (web_refusals) |r| {
        const rtarget = b.resolveTargetQuery(r.query);
        const r_prism = prismModule(b, rtarget, optimize);
        const r_web = webModule(b, rtarget, optimize, r_prism);
        const r_mod = b.createModule(.{
            .root_source_file = b.path("probes/web_host.zig"),
            .target = rtarget,
            .optimize = optimize,
            .imports = &.{.{ .name = "prism_web", .module = r_web }},
        });
        const r_obj = b.addObject(.{ .name = b.fmt("probe-web-refuse-{s}", .{r.name}), .root_module = r_mod });
        r_obj.expect_errors = .{ .contains = r.expect };
        check_web.dependOn(&r_obj.step);
    }

    const win32_verify_step = b.step(
        "build-win32-verify",
        "Cross-compile the win32 GUESS-LIST verify probe (x86_64-windows-gnu test binary) to zig-out/win32-verify/ — run the emitted exe on real Windows to see PASS/FAIL",
    );
    if (win32_verify_has_wgz) {
        win32_verify_step.dependOn(&win32_verify_install.step);
    } else {
        win32_verify_step.dependOn(&b.addFail("build-win32-verify needs -Dtarget=x86_64-windows-gnu (or -Ddesktop=wgz): the win32 backend imports wgz's input package, which this build does not resolve").step);
    }
}

/// Every regular file directly in the build-root-relative directory `sub_path` becomes a file input of `run` (its
/// contents hashed into the step's cache key), and the configuration depends on the directory's listing, so adding
/// or removing a file there reconfigures and changes the input list.
/// A directory that is not there adds nothing: `bindings/` is outside `.paths`, so prism fetched as a package (Enix,
/// trk-gui) has none, and configuring that package must not fail on a dev-tree check it never runs.
fn addDirectoryFileInputs(b: *std.Build, run: *std.Build.Step.Run, sub_path: []const u8) !void {
    const io = b.graph.io;
    var dir = b.root.openDir(io, sub_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => |e| return e,
    };
    b.dependOnDirectoryMetadata(b.path(sub_path));
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        try names.append(b.graph.arena, b.graph.dupeString(entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, l: []const u8, r: []const u8) bool {
            return std.mem.lessThan(u8, l, r);
        }
    }.lessThan);
    for (names.items) |name| run.addFileInput(b.path(b.fmt("{s}/{s}", .{ sub_path, name })));
}

/// The run step of one test binary; `rerun` makes it execute on every invocation (see `-Dtest-rerun`).
fn testRun(b: *std.Build, unit: *std.Build.Step.Compile, rerun: bool) *std.Build.Step {
    const run = b.addRunArtifact(unit);
    run.has_side_effects = rerun;
    return &run.step;
}

/// A module rooted at src/prism.zig. Its root imports `prism_canary` unconditionally (the Enix no-prism-linked canary,
/// Enix one-off-verb.md): this library's own builds always supply it DISARMED, and only the Enix build's
/// `-Dassert_no_prism` ever arms it. Every prism.zig-rooted module of this build comes from here, so none misses the import.
fn prismModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const m = b.createModule(.{
        .root_source_file = b.path("src/prism.zig"),
        .target = target,
        .optimize = optimize,
    });
    m.addImport("prism_canary", disarmedCanary(b));
    return m;
}

/// The browser host (src/backends/web.zig) over a `prismModule`, for a wasm target (or a refused one: the probes).
fn webModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, prism: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/backends/web.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism", .module = prism }},
    });
}

/// `runApp` (src/backends/run_app.zig) as the browser build sees it: the library, `prism_web`, and no desktop host.
fn webAppModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, prism: *std.Build.Module, web: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/backends/run_app.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "prism", .module = prism }, .{ .name = "prism_web", .module = web }, .{ .name = "prism_build_options", .module = desktopOptions(b, false, "port", false) } },
    });
}

/// The lazy `wgz` dependency (build.zig.zon, a URL) built in full for one target: its build script's `depArgs`, which declares
/// wgz's options (`-Dgpu-impl` ...) on this builder and returns them with the target and mode. That is the contract every package
/// that depends on wgz follows, so a consumer that passes `depArgs` too (same pin) shares this instance; hand-built arguments
/// never match and give two instances in one compilation ("file exists in modules 'wgz' and 'wgz0'"). One configuration takes
/// `wgz` and `wgz_input` from the same call's result. Null until wgz is fetched (a lazy dependency); wgz's build script is
/// imported only here, so a build that asks for no wgz fetches none.
fn wgzFullDep(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) ?*std.Build.Dependency {
    const wgz_build = b.lazyImport(@This(), "wgz") orelse {
        wgzPlaceholderOptions(b);
        return null;
    };
    wgzCheckOptionNames(wgz_build);
    return b.lazyDependency("wgz", wgz_build.depArgs(b, target, optimize));
}

/// The `input_only` wgz: it publishes `wgz_input` alone and fetches no GPU package. Only `input_only` is passed: wgz declares
/// nothing else in this mode, and Zig rejects an option the dependency never declared.
fn wgzInputDep(b: *std.Build) ?*std.Build.Dependency {
    return b.lazyDependency("wgz", .{ .input_only = true });
}

/// wgz's option names as prism knows them for the cold-cache pass (`wgzBuildScript`). Checked against `wgz.Options` once wgz is
/// fetched, so a wgz that adds or renames an option fails the build here instead of drifting.
const wgz_option_names = [_][]const u8{ "gpu-impl", "gpu-backends", "port-validation", "shader-format", "android-ndk" };

/// While wgz is not fetched, the configure pass exists only to make Zig fetch it, and Zig rejects a user option nothing declared
/// before it does (`-Dgpu-impl=...` on a cold cache): so wgz's option names are declared as placeholders (any string). The pass
/// after the fetch declares the real ones through wgz's `options`, never both.
fn wgzPlaceholderOptions(b: *std.Build) void {
    for (wgz_option_names) |name| {
        if (!b.available_options_map.contains(name)) _ = b.option([]const u8, name, "a wgz option (declared by wgz once it is fetched)");
    }
}

/// Fails the build when `wgz_option_names` is not wgz's `Options` field list.
fn wgzCheckOptionNames(comptime wgz_build: type) void {
    const real = comptime std.meta.fieldNames(wgz_build.Options);
    var same = real.len == wgz_option_names.len;
    if (same) for (real, wgz_option_names) |n, m| {
        if (!std.mem.eql(u8, n, m)) same = false;
    };
    if (!same) @panic("build.zig's wgz_option_names differs from wgz's Options fields: update wgz_option_names (build.zig) to match wgz's build.zig");
}

const GpuImplInfo = struct { name: []const u8, explicit: bool };

/// What `-Dgpu-impl` resolves to for the full wgz: the named one, else wgz's default for `target`. "port" until wgz is fetched.
fn gpuImplInfo(b: *std.Build, target: std.Build.ResolvedTarget) GpuImplInfo {
    const wgz_build = b.lazyImport(@This(), "wgz") orelse {
        wgzPlaceholderOptions(b);
        return .{ .name = "port", .explicit = false };
    };
    wgzCheckOptionNames(wgz_build);
    if (wgz_build.options(b).@"gpu-impl") |i| return .{ .name = @tagName(i), .explicit = true };
    const d = wgz_build.GpuImpl.default(target.result);
    return .{ .name = if (d) |i| @tagName(i) else "none", .explicit = false };
}

/// The `prism_canary` options every src/prism.zig-rooted module needs, disarmed (see `prismModule`).
fn disarmedCanary(b: *std.Build) *std.Build.Module {
    const o = b.addOptions();
    o.addOption(bool, "assert_no_prism", false);
    return o.createModule();
}
