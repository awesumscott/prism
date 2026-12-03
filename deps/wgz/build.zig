//! Hands prism the `wgz` module of the sibling checkout (see build.zig.zon). Built only when prism's build asks for
//! its lazy `wgz_shim` dependency, which is only under `-Ddesktop=wgz`.
const std = @import("std");
const wgz_build = @import("wgz");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // wgz's own option, declared here so prism's `-Dgpu-impl` reaches wgz unchanged.
    const impl = wgz_build.gpuImplOption(b);
    const wgz = b.dependency("wgz", .{ .target = target, .optimize = optimize, .@"gpu-impl" = impl });
    b.modules.put(b.allocator, b.graph.dupeString("wgz"), wgz.module("wgz")) catch @panic("OOM");
}
