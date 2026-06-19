const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The library module, importable by other annex projects / the eventual Enix adoption.
    const prism = b.addModule("prism", .{
        .root_source_file = b.path("src/prism.zig"),
        .target = target,
        .optimize = optimize,
    });

    // `-Dlive` selects the interactive raw-mode loop over the headless demo.
    const options = b.addOptions();
    options.addOption(bool, "live", b.option(bool, "live", "Run the interactive raw-mode loop (a real TTY) instead of the headless demo") orelse false);

    const demo = b.addExecutable(.{
        .name = "prism-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "prism", .module = prism },
                .{ .name = "build_options", .module = options.createModule() },
            },
        }),
    });
    b.installArtifact(demo);

    const run = b.addRunArtifact(demo);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the prism demo").dependOn(&run.step);

    const unit = b.addTest(.{ .root_module = prism });
    b.step("test", "Run prism unit tests").dependOn(&b.addRunArtifact(unit).step);
}
