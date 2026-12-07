#!/bin/sh
# package-check.sh -- prism as its consumers get it: the working tree's tracked and new files, packed and fetched by
# URL (file://) into a throwaway consumer under .zig-cache, whose `zig build` then (1) configures prism's build.zig as a fetched
# package, which keeps only `.paths` (trk-gui's shape: `prism` and `prism_app` from the dependency), and (2) compiles
# `src/backends/run_app.zig` for a freestanding target in a module of the consumer's own with `prism` as its one import
# (Enix's shape, the entry's `runRoot`/`runApp` analyzed); and (3) configures the whole checkout unpacked where no sibling ../wgz exists, the
# shape of a standalone clone; and (4) builds the consumer's hosted exe for x86_64-windows-gnu with an empty package directory, where the win32
# backend takes wgz's `wgz_input` through an `input_only` dependency: wgz is fetched by URL and nothing GPU-related is. and (3b) that a native and freestanding consumer on an empty global cache fetches no wgz. Exit 0 when all pass. The package lands in the global cache under its own content hash, so the
# fetch touches nothing another checkout uses. (5) An A2-shaped consumer: prism (.desktop = .wgz) and wgz itself at prism's pin, sharing one wgz instance through wgz's `depArgs`.
set -u
ZIG=${ZIG:-zig}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.zig-cache" && WORK=$(mktemp -d "$ROOT/.zig-cache/package-check.XXXXXX") || exit 2 # not /tmp: the consumer compiles (README)
trap 'rm -rf "$WORK"' EXIT

# The pack uses GNU tar only. A bsdtar variant (macOS / Windows tar: `--null -T -` and `--transform` differ) was considered and
# dropped unreproduced: bsdtar is not installed on the hosts this runs on, so no claim is made that the script runs under it.
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard) |
    tar -C "$ROOT" --null -T - --ignore-failed-read --transform 's,^,prism/,' -czf "$WORK/prism.tar.gz" || exit 2

mkdir -p "$WORK/consumer" || exit 2
cd "$WORK/consumer" || exit 2
cat >build.zig.zon <<'EOF'
.{
    .name = .prism_package_check,
    .version = "0.0.0",
    .fingerprint = 0xe3d6e658180e5fd8,
    .minimum_zig_version = "0.17.1",
    .dependencies = .{},
    .paths = .{""},
}
EOF
cat >build.zig <<'EOF'
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("prism", .{ .target = target, .optimize = optimize });

    // trk-gui: the dependency's own modules.
    const hosted = b.addExecutable(.{ .name = "hosted", .root_module = b.createModule(.{
        .root_source_file = b.path("hosted.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "prism", .module = dep.module("prism") },
            .{ .name = "prism_app", .module = dep.module("prism_app") },
        },
    }) });
    b.getInstallStep().dependOn(&hosted.step);

    // Enix: its own modules over the package's files, for a freestanding target.
    const free = b.resolveTargetQuery(.{ .cpu_arch = .x86, .os_tag = .freestanding });
    const canary = b.addOptions();
    canary.addOption(bool, "assert_no_prism", false);
    const prism = b.createModule(.{ .root_source_file = dep.path("src/prism.zig"), .target = free, .optimize = optimize });
    prism.addImport("prism_canary", canary.createModule());
    const app = b.createModule(.{ .root_source_file = dep.path("src/backends/run_app.zig"), .target = free, .optimize = optimize });
    app.addImport("prism", prism);
    const obj = b.addObject(.{ .name = "freestanding", .root_module = b.createModule(.{
        .root_source_file = b.path("freestanding.zig"),
        .target = free,
        .optimize = optimize,
        .imports = &.{.{ .name = "prism_app", .module = app }},
    }) });
    b.getInstallStep().dependOn(&obj.step);
}
EOF
cat >hosted.zig <<'EOF'
const prism = @import("prism");
const app = @import("prism_app");
pub fn main() void {
    _ = prism;
    _ = &app.runApp;
}
EOF
cat >freestanding.zig <<'EOF'
const app = @import("prism_app");
// Analyze the entry's freestanding arm, not just a type: taking the functions' addresses compiles runRoot/runApp and
// so runEnixTerminal, which a hosted-only call there (std.posix.getenv, a file read) would fail.
comptime {
    _ = &app.runRoot;
    _ = &app.runApp;
}
export fn prism_package_check() usize {
    return @sizeOf(app.Mode);
}
EOF

# (3) a standalone clone: its build.zig must configure with no ../wgz beside it and no wgz fetched (a lazy URL dependency
# is asked for only by a Windows target or -Ddesktop=wgz).
mkdir -p "$WORK/clone" && tar -C "$WORK/clone" -xzf "$WORK/prism.tar.gz" || exit 2
if ! (cd "$WORK/clone/prism" && "$ZIG" build --help >"$WORK/clone.log" 2>&1); then
    echo "package-check: a standalone clone (no sibling ../wgz) does not configure:"
    cat "$WORK/clone.log"
    exit 1
fi

if ! "$ZIG" fetch --save=prism "file://$WORK/prism.tar.gz" >"$WORK/fetch.log" 2>&1; then
    cat "$WORK/fetch.log"
    exit 1
fi
"$ZIG" build >"$WORK/build.log" 2>&1
rc=$?
cat "$WORK/build.log"
[ "$rc" -eq 0 ] || exit "$rc"

# (3b) Non-Windows consumers fetch no wgz (Enix's rule): the same consumer, hosted and freestanding, on an empty global cache. prism's own
# `zig build test` roots, which need wgz_input, must not exist when prism is a dependency.
rm -rf "$WORK/consumer/zig-pkg"
if ! ZIG_GLOBAL_CACHE_DIR="$WORK/global-cache-native" "$ZIG" build -p "$WORK/native" >"$WORK/native.log" 2>&1; then
    echo "package-check: the fetched prism does not build natively on an empty cache:"
    cat "$WORK/native.log"
    exit 1
fi
if ls "$WORK/consumer/zig-pkg" "$WORK/global-cache-native/p" 2>/dev/null | grep -q '^wgz-'; then
    echo "package-check: a non-Windows consumer fetched wgz (the host-test roots that need it must be root-build only):"
    ls "$WORK/consumer/zig-pkg" "$WORK/global-cache-native/p"
    exit 1
fi

# (4) The Windows target: the one build that needs wgz without asking for the desktop host. It runs on a global cache of its
# own, empty: Zig 0.17 unpacks into the consumer's zig-pkg every package whose archive the global cache already holds, so only
# an empty cache shows what this build fetches. (It also recompiles the Windows libc support: the leg is slow.)
rm -rf "$WORK/consumer/zig-pkg"
if ! ZIG_GLOBAL_CACHE_DIR="$WORK/global-cache" "$ZIG" build -Dtarget=x86_64-windows-gnu -p "$WORK/win" >"$WORK/win.log" 2>&1; then
    echo "package-check: the fetched prism does not build for x86_64-windows-gnu:"
    cat "$WORK/win.log"
    exit 1
fi
if ! ls "$WORK/consumer/zig-pkg" | grep -q '^wgz-'; then
    echo "package-check: the Windows build fetched no wgz (wgz_input comes from it):"
    ls "$WORK/consumer/zig-pkg"
    exit 1
fi
# Only prism and wgz: wgpu-native, webgpu_headers and the Vulkan headers are what a GPU build adds. (The `input_only` build
# configures none of wgz's other dependencies, so none is fetched.)
if ls "$WORK/consumer/zig-pkg" | grep -Evq '^(prism|wgz)-'; then
    echo "package-check: the Windows build fetched a package besides prism and wgz (the GPU dependencies are not for an input-only wgz):"
    ls "$WORK/consumer/zig-pkg"
    exit 1
fi

# (5) A consumer that uses wgz itself (A2's shape): prism with .desktop = .wgz AND a wgz dependency at prism's pin, whose
# build passes wgz's `depArgs` as wgz documents, so both resolve one wgz instance (hand-built arguments are a second instance
# of the same files: "file exists in modules 'wgz' and 'wgz0'"). prism_app and wgz's `wgz` module in one exe, native.
mkdir -p "$WORK/consumer2" || exit 2
cd "$WORK/consumer2" || exit 2
WGZ_URL=$(sed -n 's/^ *\.url = "\(git+https:[^"]*wgz[^"]*\)".*/\1/p' "$ROOT/build.zig.zon")
WGZ_HASH=$(sed -n 's/^ *\.hash = "\(wgz-[^"]*\)".*/\1/p' "$ROOT/build.zig.zon")
if [ -z "$WGZ_URL" ] || [ -z "$WGZ_HASH" ]; then
    echo "package-check: no wgz url/hash found in build.zig.zon"
    exit 1
fi
cat >build.zig.zon <<EOF2
.{
    .name = .prism_package_check_wgz,
    .version = "0.0.0",
    .fingerprint = 0x344f817b6aedd089,
    .minimum_zig_version = "0.17.1",
    .dependencies = .{
        .wgz = .{ .url = "$WGZ_URL", .hash = "$WGZ_HASH" },
    },
    .paths = .{""},
}
EOF2
cat >build.zig <<'EOF2'
const std = @import("std");
const wgz_build = @import("wgz");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const prism = b.dependency("prism", .{ .target = target, .optimize = optimize, .desktop = .wgz });
    const wgz = b.dependency("wgz", wgz_build.depArgs(b, target, optimize));
    const exe = b.addExecutable(.{ .name = "uses_wgz", .root_module = b.createModule(.{
        .root_source_file = b.path("uses_wgz.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "prism_app", .module = prism.module("prism_app") },
            .{ .name = "wgz", .module = wgz.module("wgz") },
        },
    }) });
    b.getInstallStep().dependOn(&exe.step);
}
EOF2
cat >uses_wgz.zig <<'EOF2'
const std = @import("std");
const app = @import("prism_app");
const wgz = @import("wgz");
pub fn main() void {
    std.mem.doNotOptimizeAway(&app);
    std.mem.doNotOptimizeAway(&wgz);
}
comptime {
    _ = app;
    _ = wgz;
}
EOF2
if ! "$ZIG" fetch --save=prism "file://$WORK/prism.tar.gz" >"$WORK/fetch2.log" 2>&1; then
    cat "$WORK/fetch2.log"
    exit 1
fi
if ! ZIG_GLOBAL_CACHE_DIR="$WORK/global-cache" "$ZIG" build -p "$WORK/uses-wgz" >"$WORK/uses-wgz.log" 2>&1; then
    echo "package-check: a consumer that uses wgz itself (prism's pin, wgz's depArgs) does not build:"
    cat "$WORK/uses-wgz.log"
    exit 1
fi
exit 0
