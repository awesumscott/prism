//! Root of the `check-wasm32` build step: forces semantic analysis of every non-generic declaration reachable
//! from the library root, plus the generic ones named in `instances` below, so a target-dependent compile error
//! (e.g. `@fieldParentPtr` alignment on 4-byte-pointer targets) fails the cross-build instead of hiding in an
//! unreferenced method. A function that returns a `type` (`Signal`, `TextInputTyped`, ...) has no body to analyze
//! until it is called, so only the instances listed here are covered; a new generic needs a line in `instances`.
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

/// One call of the generic `semanticView` per sink type: its body is analyzed per `anytype` sink.
fn viewInto(comptime Sink: type) *const fn (*prism.Control, prism.ViewCtx, *Sink) void {
    return &struct {
        fn f(node: *prism.Control, view: prism.ViewCtx, sink: *Sink) void {
            prism.semanticView(node, view, sink);
        }
    }.f;
}

comptime {
    @setEvalBranchQuota(10_000_000);
    refAll(prism, 6);
    // The type-returning generics, instantiated with representative arguments (their decls then walk like any type).
    const instances = .{
        prism.Signal(u32),
        prism.Computed(u32),
        prism.TwoWay(u32),
        prism.FixedBuf(8),
        prism.Bound(u32),
        prism.TextInputTyped(16),
        prism.TextAreaTyped(64),
        prism.ConsoleTyped(8, 32, 16),
        prism.ReplTyped(8, 32, 16, 4, 32),
        prism.ContextMenu.Cascade(2),
    };
    for (instances) |T| refAll(T, 2);
    for ([_]type{ prism.SemanticText, prism.SemanticWire, prism.SemanticMirror }) |Sink| _ = viewInto(Sink);
}
