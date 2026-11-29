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
    const ds = switch (@typeInfo(T)) {
        .@"struct" => |i| i.decls,
        .@"enum" => |i| i.decls,
        .@"union" => |i| i.decls,
        .@"opaque" => |i| i.decls,
        else => &.{},
    };
    var names: [ds.len][]const u8 = undefined;
    for (ds, 0..) |d, i| names[i] = d.name;
    const out = names;
    return &out;
}

comptime {
    @setEvalBranchQuota(10_000_000);
    refAll(prism, 6);
}
