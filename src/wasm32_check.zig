//! Root of the `check-wasm32` build step: forces semantic analysis of every declaration reachable
//! from the library root, so a target-dependent compile error (e.g. `@fieldParentPtr` alignment on
//! 4-byte-pointer targets) fails the cross-build instead of hiding in an unreferenced method.
const prism = @import("prism");

fn refAll(comptime T: type, comptime depth: usize) void {
    if (depth == 0) return;
    switch (@typeInfo(T)) {
        .@"struct", .@"enum", .@"union", .@"opaque" => {},
        else => return,
    }
    inline for (comptime declsOf(T)) |name| {
        // Not bound to a `const`: a `pub var` has no comptime value, but its address and type do.
        if (@TypeOf(@field(T, name)) == type) refAll(@field(T, name), depth - 1) else _ = &@field(T, name);
    }
}

fn declsOf(comptime T: type) []const []const u8 {
    return switch (@typeInfo(T)) {
        .@"struct" => |i| i.decl_names,
        .@"enum" => |i| i.decl_names,
        .@"union" => |i| i.decl_names,
        .@"opaque" => |i| i.decl_names,
        else => &.{},
    };
}

comptime {
    @setEvalBranchQuota(10_000_000);
    refAll(prism, 6);
}
