//! Hands prism the `wgz` module of the sibling checkout (see build.zig.zon). Built only when prism's build asks for
//! its lazy `wgz_shim` dependency, which is only under `-Ddesktop=wgz`.
//!
//! This file must compile WITHOUT the sibling checkout: Zig compiles every present path dependency's build.zig into
//! prism's build runner, so any comptime reference to wgz's build.zig (`@import("wgz")`, or `lazyImport`, which is a
//! compile error for a path dependency that is absent) would fail every prism build on a machine with no ../wgz,
//! `-Ddesktop=wgz` or not. So wgz is a lazy dependency reached only through `lazyDependency` at run time, and
//! `-Dgpu-impl` is forwarded as the string the user gave, for wgz's own option to parse.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const impl = b.option([]const u8, "gpu-impl", "forwarded unchanged to wgz's -Dgpu-impl");
    const wgz = (if (impl) |i|
        b.lazyDependency("wgz", .{ .target = target, .optimize = optimize, .@"gpu-impl" = i })
    else
        b.lazyDependency("wgz", .{ .target = target, .optimize = optimize })) orelse return;
    b.modules.put(b.allocator, b.graph.dupeString("wgz"), wgz.module("wgz")) catch @panic("OOM");
}
