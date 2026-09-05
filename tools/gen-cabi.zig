//! gen-cabi — the one-table generator (c-abi.md §12, tracker 01M1SKSW98). Walks `src/cabi/spec.zig`'s
//! `specs` and emits three artifacts: `src/cabi/generated.zig` (the per-control Zig export shims,
//! INCLUDING slice 1 — regenerated from a stored verbatim template for each FROZEN entry, and derived
//! mechanically from `ctor`/`setters`/`binds`/`callbacks` for every other entry), `include/prism_c.h`
//! (the whole header), and `bindings/csharp/Prism/Generated/*.cs` (NativeMethods partial + one wrapper
//! class per control).
//!
//! Two modes (argv[1]):
//!   write <generated.zig path> <header path> <csharp dir path>
//!       Overwrites the three artifacts in place. This is how they get regenerated after a `spec.zig`
//!       edit — run it, then `zig build test` + the C# `test.sh` to confirm nothing broke, then commit.
//!   check <tmp dir> <generated.zig path> <header path> <csharp dir path>
//!       Regenerates into `<tmp dir>` (inside the worktree, never /tmp) and diffs each artifact against
//!       the committed one at the given real path, byte for byte. Exits 1 and prints every path that
//!       differs; exits 0 if all three match. This is `zig build cabi-check` (wired into `zig build
//!       test`) — the same "committed output + regenerate command + a selftest that fails on drift"
//!       shape as `scenarios/generated.mk` / `scripts/gen-udiag-budget.py --selftest` in the Enix repo.
//!
//! Comptime validation (before any text is emitted): every spec's `ctor`/`setters`/`binds`/`callbacks`
//! entry is checked against its `Type` via `@typeInfo`/`@hasField`/`@hasDecl` — a spec naming a field or
//! method the control doesn't actually have is a COMPILE ERROR in THIS generator, not a runtime surprise
//! in the emitted code (the task's own requirement). See `validateSpecs`.

const std = @import("std");
const spec = @import("spec");
const specs = spec.specs;

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── comptime validation — a spec naming a field/fn the control lacks is a COMPILE ERROR here ─────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
comptime {
    for (specs) |s| {
        if (!@hasField(s.Type, "control")) @compileError(s.name ++ ": Type has no `control` field");
        if (!@hasDecl(s.Type, s.ctor_fn)) @compileError(s.name ++ ": Type has no `" ++ s.ctor_fn ++ "` decl (ctor_fn)");
        for (s.ctor) |a| {
            if (a.kind == .u8_enum and a.enum_name == null) @compileError(s.name ++ ": a u8_enum ctor arg needs enum_name");
        }
        for (s.setters) |st| {
            if (!@hasDecl(s.Type, st.method)) @compileError(s.name ++ ": Type has no `" ++ st.method ++ "` decl (setter)");
        }
        for (s.binds) |b| {
            if (!@hasField(s.Type, b.field)) @compileError(s.name ++ ": Type has no `" ++ b.field ++ "` field (bind)");
        }
        for (s.callbacks) |cb| {
            if (!@hasField(s.Type, cb.field)) @compileError(s.name ++ ": Type has no `" ++ cb.field ++ "` field (callback)");
            if (cb.kind == .u8_enum and cb.enum_name == null) @compileError(s.name ++ ": a u8_enum callback needs enum_name");
        }
    }
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── tiny string-building helpers ──────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
const Buf = std.ArrayListUnmanaged(u8);

fn w(alloc: std.mem.Allocator, buf: *Buf, comptime fmt: []const u8, args: anytype) !void {
    const s = try std.fmt.allocPrint(alloc, fmt, args);
    defer alloc.free(s);
    try buf.appendSlice(alloc, s);
}
fn raw(alloc: std.mem.Allocator, buf: *Buf, s: []const u8) !void {
    try buf.appendSlice(alloc, s);
}

fn cKindOf(k: spec.ArgKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "uint8_t",
        .u16 => "uint16_t",
        .u32, .u32_as_usize => "uint32_t",
        .f32 => "float",
        else => unreachable,
    };
}
fn zigArgType(k: spec.ArgKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "u8",
        .u16 => "u16",
        .u32, .u32_as_usize => "u32",
        .f32 => "f32",
        else => unreachable,
    };
}
fn bindKindTag(k: spec.BindKind) []const u8 {
    return switch (k) {
        .str => "str",
        .u8 => "u8",
        .u32 => "u32",
        .f32 => "f32",
    };
}
fn cbTypedef(k: spec.CbKind) []const u8 {
    return switch (k) {
        .bool_u8 => "cabi.PrismBoolFn",
        .u32 => "cabi.PrismU32Fn",
        .f32 => "cabi.PrismF32Fn",
        .u8_u8 => "cabi.PrismU8U8Fn",
        .u8_enum => "cabi.PrismU8EnumFn",
    };
}
fn cCbTypedef(k: spec.CbKind) []const u8 {
    return switch (k) {
        .bool_u8 => "prism_bool_fn",
        .u32 => "prism_u32_fn",
        .f32 => "prism_f32_fn",
        .u8_u8 => "prism_u8u8_fn",
        .u8_enum => "prism_u8enum_fn",
    };
}
fn trampolineFor(k: spec.CbKind) []const u8 {
    return switch (k) {
        .bool_u8 => "cabi.onChangeTrampoline",
        .u32 => "cabi.onU32ChangeTrampoline",
        .f32 => "cabi.onF32ChangeTrampoline",
        .u8_u8 => "cabi.onU8U8ChangeTrampoline",
        .u8_enum => "cabi.onU8EnumChangeTrampoline",
    };
}
fn cbField(k: spec.CbKind) []const u8 {
    return switch (k) {
        .bool_u8 => "bool_cb",
        .u32 => "u32_cb",
        .f32 => "f32_cb",
        .u8_u8 => "u8u8_cb",
        .u8_enum => "u8enum_cb",
    };
}
fn invalidationTag(l: spec.InvalidationLevel) []const u8 {
    return switch (l) {
        .measure => "measure",
        .visual => "visual",
    };
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── generated.zig ──────────────────────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

fn emitZigCtor(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    // Signature.
    try w(alloc, buf, "pub export fn prism_{s}_new(t: ?*cabi.PrismTree", .{s.name});
    for (s.ctor) |a| {
        switch (a.kind) {
            .str => try raw(alloc, buf, ", ptr: ?[*]const u8, len: usize"),
            .child, .child_opt => try w(alloc, buf, ", {s}_h: ?*cabi.PrismControl", .{a.name}),
            .children => try w(alloc, buf, ", {s}: ?[*]const ?*cabi.PrismControl, n: usize", .{a.name}),
            else => try w(alloc, buf, ", {s}: {s}", .{ a.name, zigArgType(a.kind) }),
        }
    }
    try raw(alloc, buf, ") callconv(.c) ?*cabi.PrismControl {\n");
    try raw(alloc, buf, "    const tree = cabi.treeOf(t) orelse return null;\n");

    // Ctor-arg validation/prep, in declared order.
    var ctor_call = std.ArrayListUnmanaged(u8).empty;
    defer ctor_call.deinit(alloc);
    var first = true;
    for (s.ctor) |a| {
        if (!first) try raw(alloc, &ctor_call, ", ");
        first = false;
        switch (a.kind) {
            .str => {
                try raw(alloc, buf, "    if (len > 0 and ptr == null) { tree.last_error = cabi.PRISM_ERR_NULL; return null; }\n");
                try w(alloc, buf, "    const {s} = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{a.name});
                try w(alloc, &ctor_call, "{s}", .{a.name});
            },
            .u8_enum => {
                try w(alloc, buf, "    const {s}_v = cabi.checkedEnum({s}, {s}) orelse {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }};\n", .{ a.name, a.enum_name.?, a.name });
                try w(alloc, &ctor_call, "{s}_v", .{a.name});
            },
            .u32_as_usize => try w(alloc, &ctor_call, "@as(usize, {s})", .{a.name}),
            .child => {
                try w(alloc, buf,
                    \\    const {s}_c = cabi.parentOneChild(tree, {s}_h) catch |err| {{ tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG; return null; }};
                    \\
                , .{ a.name, a.name });
                try w(alloc, &ctor_call, "{s}_c", .{a.name});
            },
            .child_opt => {
                try w(alloc, buf,
                    \\    var {s}_c: ?*prism.Control = null;
                    \\    if ({s}_h) |ch| {{ {s}_c = cabi.parentOneChild(tree, ch) catch |err| {{ tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG; return null; }}; }}
                    \\
                , .{ a.name, a.name, a.name });
                try w(alloc, &ctor_call, "{s}_c", .{a.name});
            },
            .children => {
                try w(alloc, buf,
                    \\    const {s}_kids = cabi.parentChildren(tree, cabi.sliceOfControls({s}, n)) catch |err| {{ tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG; return null; }} orelse {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};
                    \\
                , .{ a.name, a.name });
                try w(alloc, &ctor_call, "{s}_kids", .{a.name});
            },
            else => try w(alloc, &ctor_call, "{s}", .{a.name}),
        }
    }

    try raw(alloc, buf, "    const node = tree.arena.allocator().create(Node) catch { tree.last_error = cabi.PRISM_ERR_OOM; return null; };\n");
    try w(alloc, buf, "    node.* = .{{ .kind = .{s}, .tree = tree, .body = .{{ .{s} = prism.{s}.{s}({s}) }} }};\n", .{ s.name, s.name, @typeName(s.Type)[std.mem.lastIndexOf(u8, @typeName(s.Type), ".").? + 1 ..], s.ctor_fn, ctor_call.items });
    try raw(alloc, buf, "    cabi.seedBuiltins(node);\n");
    try raw(alloc, buf, "    node.control().ctx = node;\n");
    try raw(alloc, buf, "    tree.node_list.append(tree.galloc, node) catch { tree.last_error = cabi.PRISM_ERR_OOM; return null; };\n");
    try raw(alloc, buf, "    tree.last_error = cabi.PRISM_OK;\n");
    try raw(alloc, buf, "    return @ptrCast(node);\n}\n");
}

fn emitZigSetter(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, st: spec.Setter) !void {
    const arg_ty = switch (st.kind) {
        .f32 => "f32",
        .u32_as_usize => "u32",
        .color => "u8",
        .child_opt => "?*cabi.PrismControl",
    };
    try w(alloc, buf, "pub export fn prism_{s}_set_{s}(c: ?*cabi.PrismControl, v: {s}) callconv(.c) i32 {{\n", .{ s.name, st.suffix, arg_ty });
    try w(alloc, buf, "    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;\n    if (node.kind != .{s}) return cabi.PRISM_ERR_KIND;\n", .{s.name});
    if (st.guard_bind_field) |f| {
        try w(alloc, buf, "    if (node.body.{s}.{s} != null) return cabi.PRISM_ERR_STATE;\n", .{ s.name, f });
    }
    switch (st.kind) {
        .f32, .color => try w(alloc, buf, "    node.body.{s}.{s}(v);\n", .{ s.name, st.method }),
        .u32_as_usize => try w(alloc, buf, "    node.body.{s}.{s}(@as(usize, v));\n", .{ s.name, st.method }),
        .child_opt => {
            try w(alloc, buf,
                \\    var new_ctrl: ?*prism.Control = null;
                \\    if (v) |ch| {{
                \\        const child = cabi.nodeOf(ch) orelse return cabi.PRISM_ERR_NULL;
                \\        if (child.tree != node.tree or child.parented) return cabi.PRISM_ERR_ARG;
                \\        child.parented = true;
                \\        new_ctrl = child.control();
                \\    }}
                \\    if (node.body.{s}.child) |old_ctrl| {{
                \\        const old_node: *Node = @ptrCast(@alignCast(old_ctrl.ctx.?));
                \\        old_node.parented = false;
                \\    }}
                \\    node.body.{s}.{s}(new_ctrl);
                \\
            , .{ s.name, s.name, st.method });
        },
    }
    try raw(alloc, buf, "    return cabi.PRISM_OK;\n}\n");
}

fn emitZigBind(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, b: spec.Bind) !void {
    try w(alloc, buf, "pub export fn prism_{s}_bind_{s}(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {{\n", .{ s.name, b.suffix });
    try w(alloc, buf,
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    if (node.kind != .{s}) return cabi.PRISM_ERR_KIND;
        \\    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
        \\    if (sn.kind != .{s}) return cabi.PRISM_ERR_KIND;
        \\    var ctrl_holder = &node.body.{s};
        \\    const ctrl = &ctrl_holder.control;
        \\    if (!sn.body.{s}.trySubscribe(ctrl, .{s})) return cabi.PRISM_ERR_FULL;
        \\    if (ctrl_holder.{s}) |old| old.unsubscribe(ctrl);
        \\    ctrl_holder.{s} = &sn.body.{s};
        \\    ctrl.invalidate(.{s});
        \\    return cabi.PRISM_OK;
        \\}}
        \\
    , .{ s.name, bindKindTag(b.kind), s.name, bindKindTag(b.kind), invalidationTag(b.level), b.field, b.field, bindKindTag(b.kind), invalidationTag(b.level) });

    try w(alloc, buf, "pub export fn prism_{s}_unbind_{s}(c: ?*cabi.PrismControl) callconv(.c) i32 {{\n", .{ s.name, b.suffix });
    try w(alloc, buf,
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    if (node.kind != .{s}) return cabi.PRISM_ERR_KIND;
        \\
    , .{s.name});
    // A control with MORE THAN ONE bind (Calendar's day; TimePicker's hour+minute) has no single generic
    // `unbind()` — each bind gets its own suffix-named unbind method. Every other (single-bind) control's
    // own `unbind()` is generic, matching the default branch below.
    if (std.mem.eql(u8, s.name, "calendar")) {
        try raw(alloc, buf, "    node.body.calendar.unbindDay();\n");
    } else if (std.mem.eql(u8, s.name, "timepicker")) {
        if (std.mem.eql(u8, b.suffix, "hour")) {
            try raw(alloc, buf, "    node.body.timepicker.unbindHour();\n");
        } else {
            try raw(alloc, buf, "    node.body.timepicker.unbindMinute();\n");
        }
    } else {
        try w(alloc, buf, "    node.body.{s}.unbind();\n", .{s.name});
    }
    try w(alloc, buf, "    node.control().invalidate(.{s});\n    return cabi.PRISM_OK;\n}}\n", .{invalidationTag(b.level)});
}

fn emitZigCallback(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, cb: spec.Callback) !void {
    try w(alloc, buf, "pub export fn prism_{s}_on_{s}(c: ?*cabi.PrismControl, fn_: ?{s}) callconv(.c) i32 {{\n", .{ s.name, cb.suffix, cbTypedef(cb.kind) });
    try w(alloc, buf,
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    if (node.kind != .{s}) return cabi.PRISM_ERR_KIND;
        \\    node.{s} = fn_;
        \\    node.body.{s}.{s} = if (fn_ != null) {s} else null;
        \\    return cabi.PRISM_OK;
        \\}}
        \\
    , .{ s.name, cbField(cb.kind), s.name, cb.field, trampolineFor(cb.kind) });
}

pub fn writeGeneratedZig(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try raw(alloc, &buf,
        \\//! GENERATED — do not hand-edit. Produced by `tools/gen-cabi.zig` from `src/cabi/spec.zig`
        \\//! (c-abi.md §12). `zig build cabi-check` fails the build if this file drifts from a fresh run.
        \\
        \\const std = @import("std");
        \\const prism = @import("prism");
        \\const cabi = @import("cabi.zig");
        \\
        \\const Kind = enum {
        \\
    );
    inline for (specs) |s| try w(alloc, &buf, "    {s},\n", .{s.name});
    try raw(alloc, &buf,
        \\};
        \\
        \\pub const Node = struct {
        \\    kind: Kind,
        \\    tree: *cabi.Tree,
        \\    user: ?*anyopaque = null,
        \\    parented: bool = false,
        \\    n_actions: u8 = 0,
        \\    builtin_count: u8 = 0,
        \\    actions: [cabi.PRISM_MAX_ACTIONS]prism.Action = undefined,
        \\    cbs: [cabi.PRISM_MAX_ACTIONS]?cabi.PrismActionFn = .{ null, null, null, null },
        \\    bool_cb: ?cabi.PrismBoolFn = null,
        \\    u32_cb: ?cabi.PrismU32Fn = null,
        \\    f32_cb: ?cabi.PrismF32Fn = null,
        \\    u8u8_cb: ?cabi.PrismU8U8Fn = null,
        \\    u8enum_cb: ?cabi.PrismU8EnumFn = null,
        \\    str_buf: std.ArrayListUnmanaged(u8) = .empty,
        \\    name_buf: std.ArrayListUnmanaged(u8) = .empty,
        \\    id_buf: std.ArrayListUnmanaged(u8) = .empty,
        \\    invoke_caps_buf: std.ArrayListUnmanaged(u16) = .empty,
        \\    body: union(Kind) {
        \\
    );
    inline for (specs) |s| try w(alloc, &buf, "        {s}: prism.{s},\n", .{ s.name, @typeName(s.Type)[std.mem.lastIndexOf(u8, @typeName(s.Type), ".").? + 1 ..] });
    try raw(alloc, &buf,
        \\    },
        \\
        \\    pub fn control(self: *Node) *prism.Control {
        \\        return switch (self.kind) {
        \\
    );
    inline for (specs) |s| try w(alloc, &buf, "            .{s} => &self.body.{s}.control,\n", .{ s.name, s.name });
    try raw(alloc, &buf,
        \\        };
        \\    }
        \\};
        \\
        \\export fn prism_control_set_invoke_caps(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    if (node.kind != .button and node.kind != .checkbox) return cabi.PRISM_ERR_KIND;
        \\    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
        \\    cabi.replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, cabi.sliceOfU16(caps, n)) catch return cabi.PRISM_ERR_OOM;
        \\    const held = node.invoke_caps_buf.items;
        \\    switch (node.kind) {
        \\        .button => node.body.button.invoke_caps = .{ .held = held },
        \\        .checkbox => node.body.checkbox.invoke_caps = .{ .held = held },
        \\        else => unreachable,
        \\    }
        \\    return cabi.PRISM_OK;
        \\}
        \\
        \\
    );

    inline for (specs) |s| {
        if (s.frozen) {
            try raw(alloc, &buf, frozenZigBody(s.name));
            continue;
        }
        try raw(alloc, &buf, "\n// ── ");
        try raw(alloc, &buf, s.name);
        try raw(alloc, &buf, " ──\n");
                const ctor_start = buf.items.len;
        try emitZigCtor(alloc, &buf, s);
        // Prefix the just-appended ctor with "export " already added above; re-add for setters/binds/cbs below.
        _ = ctor_start;
        for (s.setters) |st| {
                        try emitZigSetter(alloc, &buf, s, st);
        }
        for (s.binds) |b| {
                        try emitZigBind(alloc, &buf, s, b);
            // (unbind emitted as the second export inside emitZigBind's own "export " prefix below)
        }
        for (s.callbacks) |cb| {
                        try emitZigCallback(alloc, &buf, s, cb);
        }
    }
    return buf.toOwnedSlice(alloc);
}

/// Slice 1's frozen bodies — verbatim, never derived. See spec.zig's module doc comment.
fn frozenZigBody(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "textblock")) return @embedFile("frozen/textblock.zig.txt");
    if (std.mem.eql(u8, name, "button")) return @embedFile("frozen/button.zig.txt");
    if (std.mem.eql(u8, name, "checkbox")) return @embedFile("frozen/checkbox.zig.txt");
    if (std.mem.eql(u8, name, "stackpanel")) return @embedFile("frozen/stackpanel.zig.txt");
    if (std.mem.eql(u8, name, "border")) return @embedFile("frozen/border.zig.txt");
    unreachable;
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── header ─────────────────────────────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
fn emitHeaderProto(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    if (s.frozen) {
        try raw(alloc, buf, frozenHeaderBlock(s.name));
        return;
    }
    try w(alloc, buf, "PrismControl* prism_{s}_new(PrismTree* t", .{s.name});
    for (s.ctor) |a| {
        switch (a.kind) {
            .str => try raw(alloc, buf, ", const uint8_t* ptr, size_t len"),
            .child, .child_opt => try w(alloc, buf, ", PrismControl* {s}", .{a.name}),
            .children => try w(alloc, buf, ", PrismControl* const* {s}, size_t n", .{a.name}),
            else => try w(alloc, buf, ", {s} {s}", .{ cKindOf(a.kind), a.name }),
        }
    }
    try raw(alloc, buf, ");\n");
    for (s.setters) |st| {
        const c_ty = switch (st.kind) {
            .f32 => "float",
            .u32_as_usize => "uint32_t",
            .color => "uint8_t",
            .child_opt => "PrismControl*",
        };
        try w(alloc, buf, "int32_t prism_{s}_set_{s}(PrismControl* c, {s} v);\n", .{ s.name, st.suffix, c_ty });
    }
    for (s.binds) |b| {
        try w(alloc, buf, "int32_t prism_{s}_bind_{s}(PrismControl* c, PrismSignal* sig);\n", .{ s.name, b.suffix });
        try w(alloc, buf, "int32_t prism_{s}_unbind_{s}(PrismControl* c);\n", .{ s.name, b.suffix });
    }
    for (s.callbacks) |cb| {
        try w(alloc, buf, "int32_t prism_{s}_on_{s}(PrismControl* c, {s} fn);\n", .{ s.name, cb.suffix, cCbTypedef(cb.kind) });
    }
    try raw(alloc, buf, "\n");
}
fn frozenHeaderBlock(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "textblock")) return @embedFile("frozen/textblock.h.txt");
    if (std.mem.eql(u8, name, "button")) return @embedFile("frozen/button.h.txt");
    if (std.mem.eql(u8, name, "checkbox")) return @embedFile("frozen/checkbox.h.txt");
    if (std.mem.eql(u8, name, "stackpanel")) return @embedFile("frozen/stackpanel.h.txt");
    if (std.mem.eql(u8, name, "border")) return @embedFile("frozen/border.h.txt");
    unreachable;
}

pub fn writeHeader(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try raw(alloc, &buf, @embedFile("frozen/header_preamble.h.txt"));
    var wrote_new_banner = false;
    inline for (specs) |s| {
        if (!s.frozen and !wrote_new_banner) {
            try raw(alloc, &buf, "/* ── controls — new (mechanical, ABI minor 1) ──────────────────────────────────────────────────────── */\n");
            wrote_new_banner = true;
        }
        try emitHeaderProto(alloc, &buf, s);
    }
    try raw(alloc, &buf, @embedFile("frozen/header_tail.h.txt"));
    return buf.toOwnedSlice(alloc);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── C# ─────────────────────────────────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
fn cSharpArgType(k: spec.ArgKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "byte",
        .u16 => "ushort",
        .u32, .u32_as_usize => "uint",
        .f32 => "float",
        else => unreachable,
    };
}

/// Escape a C# reserved keyword as a verbatim identifier (`@checked`) — `spec.zig`'s ctor-arg names are
/// chosen to read well as Zig parameter names (`checkbox`'s `checked` matches `Checkbox.init`'s own
/// parameter), which happens to collide with a handful of C# keywords when echoed verbatim as a P/Invoke
/// parameter name.
fn csIdent(name: []const u8) []const u8 {
    inline for (.{
        "checked",  "unchecked", "event", "string", "this",    "base",
        "class",    "object",    "params", "ref",    "out",     "in",
        "is",       "as",        "new",   "null",   "true",
        "false",    "default",   "void",
    }) |r| {
        if (std.mem.eql(u8, name, r)) return "@" ++ r;
    }
    return name;
}

fn frozenNativeMethodsBlock(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "textblock")) return @embedFile("frozen/textblock.cs.txt");
    if (std.mem.eql(u8, name, "button")) return @embedFile("frozen/button.cs.txt");
    if (std.mem.eql(u8, name, "checkbox")) return @embedFile("frozen/checkbox.cs.txt");
    if (std.mem.eql(u8, name, "stackpanel")) return @embedFile("frozen/stackpanel.cs.txt");
    if (std.mem.eql(u8, name, "border")) return @embedFile("frozen/border.cs.txt");
    unreachable;
}

fn emitNativeMethodsDecl(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    if (s.frozen) {
        try raw(alloc, buf, frozenNativeMethodsBlock(s.name));
        return;
    }
    try w(alloc, buf, "    [LibraryImport(LibraryName)]\n    public static partial nint prism_{s}_new(nint t", .{s.name});
    for (s.ctor) |a| {
        switch (a.kind) {
            .str => try raw(alloc, buf, ", byte* ptr, nuint len"),
            .child, .child_opt => try w(alloc, buf, ", nint {s}", .{csIdent(a.name)}),
            .children => try w(alloc, buf, ", nint* {s}, nuint n", .{csIdent(a.name)}),
            else => try w(alloc, buf, ", {s} {s}", .{ cSharpArgType(a.kind), csIdent(a.name) }),
        }
    }
    try raw(alloc, buf, ");\n\n");
    for (s.setters) |st| {
        const cs_ty = switch (st.kind) {
            .f32 => "float",
            .u32_as_usize => "uint",
            .color => "byte",
            .child_opt => "nint",
        };
        try w(alloc, buf, "    [LibraryImport(LibraryName)]\n    public static partial int prism_{s}_set_{s}(nint c, {s} v);\n\n", .{ s.name, st.suffix, cs_ty });
    }
    for (s.binds) |b| {
        try w(alloc, buf, "    [LibraryImport(LibraryName)]\n    public static partial int prism_{s}_bind_{s}(nint c, nint sig);\n\n", .{ s.name, b.suffix });
        try w(alloc, buf, "    [LibraryImport(LibraryName)]\n    public static partial int prism_{s}_unbind_{s}(nint c);\n\n", .{ s.name, b.suffix });
    }
    for (s.callbacks) |cb| {
        // The delegate's VALUE parameter list (everything between the leading `nint` control handle and
        // the trailing `nint` user pointer) — one type for every kind except `u8_u8`, which carries two.
        const delegate_params = switch (cb.kind) {
            .bool_u8, .u8_enum => "byte",
            .u32 => "uint",
            .f32 => "float",
            .u8_u8 => "byte, byte",
        };
        try w(alloc, buf, "    [LibraryImport(LibraryName)]\n    public static partial int prism_{s}_on_{s}(nint c, delegate* unmanaged[Cdecl]<nint, {s}, nint, void> fn);\n\n", .{ s.name, cb.suffix, delegate_params });
    }
}

pub fn writeNativeMethodsGenerated(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try raw(alloc, &buf,
        \\using System.Runtime.InteropServices;
        \\
        \\namespace Prism.Native;
        \\
        \\/// <summary>GENERATED (c-abi.md §12) from src/cabi/spec.zig by tools/gen-cabi.zig — every
        \\/// per-control P/Invoke declaration, INCLUDING the five slice-1 controls (regenerated
        \\/// symbol-for-symbol). `zig build cabi-check` fails the build if this file drifts from a fresh
        \\/// run. Do not hand-edit; edit spec.zig and regenerate.</summary>
        \\internal static unsafe partial class NativeMethods
        \\{
        \\
    );
    inline for (specs) |s| try emitNativeMethodsDecl(alloc, &buf, s);
    try raw(alloc, &buf, "}\n");
    return buf.toOwnedSlice(alloc);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── driver ─────────────────────────────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
fn writeFile(io: std.Io, path: []const u8, contents: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = contents, .flags = .{ .truncate = true } });
}

fn filesDiffer(io: std.Io, a_path: []const u8, b_path: []const u8, alloc: std.mem.Allocator) !bool {
    const a = std.Io.Dir.cwd().readFileAlloc(io, a_path, alloc, .unlimited) catch |err| {
        if (err == error.FileNotFound) return true;
        return err;
    };
    defer alloc.free(a);
    const b = std.Io.Dir.cwd().readFileAlloc(io, b_path, alloc, .unlimited) catch |err| {
        if (err == error.FileNotFound) return true;
        return err;
    };
    defer alloc.free(b);
    return !std.mem.eql(u8, a, b);
}

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator; // short-lived CLI tool — no leak-checking needed
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(alloc);
    defer args.deinit();
    _ = args.next();
    const mode = args.next() orelse {
        std.debug.print("usage: gen-cabi write|check ...\n", .{});
        return error.MissingArg;
    };

    const gen_zig = try writeGeneratedZig(alloc);
    defer alloc.free(gen_zig);
    const header = try writeHeader(alloc);
    defer alloc.free(header);
    const native_methods = try writeNativeMethodsGenerated(alloc);
    defer alloc.free(native_methods);

    if (std.mem.eql(u8, mode, "write")) {
        const gen_zig_path = args.next() orelse return error.MissingArg;
        const header_path = args.next() orelse return error.MissingArg;
        const native_methods_path = args.next() orelse return error.MissingArg;
        try writeFile(io, gen_zig_path, gen_zig);
        try writeFile(io, header_path, header);
        try writeFile(io, native_methods_path, native_methods);
        return;
    } else if (std.mem.eql(u8, mode, "check")) {
        const tmp_dir = args.next() orelse return error.MissingArg;
        const gen_zig_real = args.next() orelse return error.MissingArg;
        const header_real = args.next() orelse return error.MissingArg;
        const native_methods_real = args.next() orelse return error.MissingArg;

        try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
        const tmp_gen_zig = try std.fs.path.join(alloc, &.{ tmp_dir, "generated.zig" });
        defer alloc.free(tmp_gen_zig);
        const tmp_header = try std.fs.path.join(alloc, &.{ tmp_dir, "prism_c.h" });
        defer alloc.free(tmp_header);
        const tmp_native_methods = try std.fs.path.join(alloc, &.{ tmp_dir, "NativeMethods.Generated.cs" });
        defer alloc.free(tmp_native_methods);
        try writeFile(io, tmp_gen_zig, gen_zig);
        try writeFile(io, tmp_header, header);
        try writeFile(io, tmp_native_methods, native_methods);

        var any_diff = false;
        if (try filesDiffer(io, tmp_gen_zig, gen_zig_real, alloc)) {
            std.debug.print("cabi-check: DRIFT in {s}\n", .{gen_zig_real});
            any_diff = true;
        }
        if (try filesDiffer(io, tmp_header, header_real, alloc)) {
            std.debug.print("cabi-check: DRIFT in {s}\n", .{header_real});
            any_diff = true;
        }
        if (try filesDiffer(io, tmp_native_methods, native_methods_real, alloc)) {
            std.debug.print("cabi-check: DRIFT in {s}\n", .{native_methods_real});
            any_diff = true;
        }
        if (any_diff) {
            std.debug.print("cabi-check: FAIL — committed artifacts differ from a fresh generation. Run `zig build cabi-gen` and commit the result.\n", .{});
            return error.CabiDrift;
        }
        std.debug.print("cabi-check: PASS — committed artifacts match a fresh generation.\n", .{});
        return;
    }
    std.debug.print("usage: gen-cabi write|check ...\n", .{});
    return error.UnknownMode;
}
