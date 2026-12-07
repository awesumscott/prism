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
//!       shape as `scenarios/generated.mk`'s own selftest in the Enix repo.
//!
//! Comptime validation (before any text is emitted): every spec's `ctor`/`setters`/`binds`/`callbacks`
//! entry is checked against its `Type` via `@typeInfo`/`@hasField`/`@hasDecl` — a spec naming a field or
//! method the control doesn't actually have is a COMPILE ERROR in THIS generator, not a runtime surprise
//! in the emitted code (the task's own requirement). See `validateSpecs`.

const std = @import("std");
const spec = @import("spec");
const prism = @import("prism");
const specs = spec.specs;

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── comptime validation — a spec naming a field/fn the control lacks is a COMPILE ERROR here ─────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
/// Whether `path` (`"field"` or a dotted `"range.b.sig"`) names a field of `T`, walking nested struct
/// fields: a control whose bind point lives inside an embedded model (`Slider.range.b.sig`) names it by
/// path, and a typo in the path is a compile error here rather than in generated.zig.
fn hasFieldPath(comptime T: type, comptime path: []const u8) bool {
    comptime var cur = T;
    comptime var it = std.mem.splitScalar(u8, path, '.');
    inline while (comptime it.next()) |part| {
        if (@typeInfo(cur) != .@"struct" or !@hasField(cur, part)) return false;
        cur = @FieldType(cur, part);
    }
    return true;
}

/// Whether the ctor `s.ctor_fn` returns an error union (derived from the function's own type; no spec
/// flag). Its error is mapped through `cabi.statusOf` and the ctor returns NULL (PRISM_ERR_ARG for a
/// rejected argument), so an invalid range or date never constructs.
fn ctorFallible(comptime s: spec.ControlSpec) bool {
    if (!@hasDecl(s.Type, s.ctor_fn)) return false;
    const rt = @typeInfo(@TypeOf(@field(s.Type, s.ctor_fn))).@"fn".return_type orelse return false;
    return @typeInfo(rt) == .error_union;
}

comptime {
    for (specs) |s| {
        if (!@hasField(s.Type, "control")) @compileError(s.name ++ ": Type has no `control` field");
        if (!@hasDecl(s.Type, s.ctor_fn)) @compileError(s.name ++ ": Type has no `" ++ s.ctor_fn ++ "` decl (ctor_fn)");
        for (s.ctor) |a| {
            if (a.kind == .u8_enum and a.enum_name == null) @compileError(s.name ++ ": a u8_enum ctor arg needs enum_name");
            if (a.kind == .signal and a.signal_kind == null) @compileError(s.name ++ ": a signal ctor arg needs signal_kind");
            // 01M28T65K: `usize`/`caps` are mechanical unconditionally; `signal`'s mechanical rendering
            // ALSO needs to know which invalidation level its ctor-time `trySubscribe` fires (mirrors
            // `Bind.level`) -- a frozen entry leaves it null (same "frozen leaves it null" shape as
            // `target_ty` below), since its template subscribes by hand (or, like RadioButton,
            // deliberately never subscribes at all -- see `ArgKind`'s doc in spec.zig).
            if (a.kind == .signal and a.signal_level == null and !s.frozen) @compileError(s.name ++ ": a signal ctor arg on a mechanical entry needs signal_level (01M28T65K)");
            if (a.kind == .items_struct) {
                if (a.desc_name == null) @compileError(s.name ++ ": an items_struct ctor arg needs desc_name");
                if (std.mem.eql(u8, a.desc_name.?, "GridTrack")) @compileError(s.name ++ ": desc_name GridTrack is items_track's own mirror");
                // A mechanical entry's conversion target; a frozen template converts by hand (see
                // `CtorArg.target_ty`'s doc).
                if (a.target_ty == null and !s.frozen) @compileError(s.name ++ ": an items_struct ctor arg on a mechanical entry needs target_ty");
                if (a.desc_fields.len == 0) @compileError(s.name ++ ": an items_struct ctor arg needs desc_fields");
                for (a.desc_fields) |f| {
                    if (f.kind == .u8_enum and f.enum_name == null) @compileError(s.name ++ ": an items_struct u8_enum field needs enum_name");
                }
            }
            // BUG-A (01M1T2JKAH): a `parallel_to` name must be a REAL sibling ctor arg, or the managed-side
            // emitter's count lookup hits its `unreachable` at generate time instead of a compile error here.
            if (a.parallel_to) |other| {
                var found = false;
                for (s.ctor) |a2| {
                    if (std.mem.eql(u8, a2.name, other)) found = true;
                }
                if (!found) @compileError(s.name ++ ": parallel_to names a ctor arg that doesn't exist: " ++ other);
            }
        }
        // 01M2F8E5X: a mechanical ctor with a `.signal` arg emits `const b = node.bodyOf(.<k>).?;` before
        // its ctor-time `trySubscribe`, so a ctor arg named `b` would render a PARAMETER the bind shadows
        // -- a Zig error inside generated.zig, one file away from the table that caused it. Caught here
        // instead, which is this generator's whole premise. Frozen entries never reach `emitZigCtor`
        // (RadioButton's own `group` is one), so the collision cannot arise for them.
        if (!s.frozen) {
            var has_signal_ctor_arg = false;
            for (s.ctor) |a| {
                if (a.kind == .signal) has_signal_ctor_arg = true;
            }
            if (has_signal_ctor_arg) {
                for (s.ctor) |a| {
                    if (std.mem.eql(u8, a.name, "b")) @compileError(s.name ++ ": a ctor arg named `b` collides with the body bind emitZigCtor emits for a ctor-time signal subscribe (01M2F8E5X) -- rename the arg");
                }
            }
        }
        for (s.setters) |st| {
            if (!@hasDecl(s.Type, st.method)) @compileError(s.name ++ ": Type has no `" ++ st.method ++ "` decl (setter)");
            if (st.guard_bind_field) |f| {
                if (!hasFieldPath(s.Type, f)) @compileError(s.name ++ ": Type has no `" ++ f ++ "` field (setter guard)");
            }
        }
        for (s.binds) |b| {
            if (!hasFieldPath(s.Type, b.field)) @compileError(s.name ++ ": Type has no `" ++ b.field ++ "` field (bind)");
        }
        // A control with >1 bind, OR exactly 1 bind but no GENERIC `unbind()` decl, needs its OWN entry
        // in `emitZigBind`'s hardcoded unbind-dispatch name list (calendar/timepicker/tabcontrol) — this
        // assert can't check the list's CONTENTS (it's a runtime `std.mem.eql` chain in the emitter, not
        // data this file can see), only that a control matching either shape is one of the three known
        // names, so a FUTURE multi-bind (or no-generic-unbind) control that forgets to update that list
        // fails HERE, at generate time, instead of emitting a call to a method that doesn't exist.
        // `s.frozen` is its OWN escape: `emitZigBind` is never invoked for a frozen entry at all (its
        // body is the stored template, spliced in before the setters/binds/callbacks loops even run —
        // see `writeGeneratedZig`), so a frozen control's `binds` metadata (01M1TT63E: populated only far
        // enough to drive the mechanical ctor/bind TESTS) can name whatever real unbind method the
        // control actually has without needing a dispatch-list entry nothing will ever reach.
        const known_multi_unbind = std.mem.eql(u8, s.name, "calendar") or std.mem.eql(u8, s.name, "timepicker") or std.mem.eql(u8, s.name, "tabcontrol");
        if (s.binds.len > 1 and !known_multi_unbind and !s.frozen) {
            @compileError(s.name ++ ": >1 bind but not in emitZigBind's hardcoded unbind-dispatch list (01M1T2JKAH)");
        }
        if (s.binds.len == 1 and !@hasDecl(s.Type, "unbind") and !known_multi_unbind and !s.frozen) {
            @compileError(s.name ++ ": 1 bind but Type has no generic `unbind()` decl, and isn't in emitZigBind's hardcoded dispatch list (01M1T2JKAH)");
        }
        for (s.callbacks) |cb| {
            if (!@hasField(s.Type, cb.field)) @compileError(s.name ++ ": Type has no `" ++ cb.field ++ "` field (callback)");
            if (cb.kind == .u8_enum and cb.enum_name == null) @compileError(s.name ++ ": a u8_enum callback needs enum_name");
        }
        // R4 (01M1TAHM6C): `writeCsControlFile` types its `_changed` event field and `EnsureRegistered`
        // straight from `s.callbacks[0]` -- a spec entry with a SECOND callback would silently emit
        // duplicate C# members (two `_changed`/`_registered` fields, two `EnsureRegistered` methods) that
        // only `dotnet build` catches, far from this table. Caught here instead, at generate time.
        if (s.callbacks.len > 1) @compileError(s.name ++ ": more than one callback is not supported (writeCsControlFile types from callbacks[0])");
    }
}

// ONE definition per descriptor mirror (01M28HAJA). `collectDescs` emits each `Prism<desc_name>` once,
// keyed by NAME -- so two `items_struct` args sharing a name must also share a field list, or the second
// one's fields would be silently dropped and its ctor would read a struct of a different layout. And no
// template may declare its own copy: every mirror is generated from this table (a frozen template
// consumes it), which is what used to collide when a frozen entry's descriptor was populated here.
comptime {
    @setEvalBranchQuota(200_000);
    for (specs) |s1| {
        for (s1.ctor) |a1| {
            if (a1.kind != .items_struct) continue;
            for (specs) |s2| {
                for (s2.ctor) |a2| {
                    if (a2.kind != .items_struct or !std.mem.eql(u8, a1.desc_name.?, a2.desc_name.?)) continue;
                    if (!descFieldsEqual(a1.desc_fields, a2.desc_fields)) @compileError("desc_name " ++ a1.desc_name.? ++ " is declared by " ++ s1.name ++ " and " ++ s2.name ++ " with different desc_fields");
                }
            }
        }
    }
}
fn descFieldsEqual(a: []const spec.DescField, b: []const spec.DescField) bool {
    if (a.len != b.len) return false;
    for (a, b) |fa, fb| {
        if (!std.mem.eql(u8, fa.name, fb.name) or fa.kind != fb.kind) return false;
        if ((fa.enum_name == null) != (fb.enum_name == null)) return false;
        if (fa.enum_name) |ea| if (!std.mem.eql(u8, ea, fb.enum_name.?)) return false;
    }
    return true;
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── tiny string-building helpers ──────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
const Buf = std.ArrayList(u8);

fn w(alloc: std.mem.Allocator, buf: *Buf, comptime fmt: []const u8, args: anytype) !void {
    const s = try alloc.print(fmt, args);
    defer alloc.free(s);
    try buf.appendSlice(alloc, s);
}
fn raw(alloc: std.mem.Allocator, buf: *Buf, s: []const u8) !void {
    try buf.appendSlice(alloc, s);
}

/// True when a control's ctor has MORE than one `.str` arg (01M1T5HZV NIT). Every `.str` arg's C
/// params are named plainly `ptr`/`len` when there's only one -- byte-stable with every existing
/// signature, including every frozen template -- but two `.str` ctor args used to BOTH emit the
/// literal `ptr`/`len` pair, an invalid/ambiguous duplicate-name C declaration. Callers suffix with the
/// arg's own `name` (`<name>_ptr`/`<name>_len`) ONLY when this returns true, so a ctor with zero or one
/// `.str` arg is completely unaffected. Shared by every emitter that names a `.str` ctor arg's params:
/// the Zig ctor's signature AND body (`emitZigCtor`), the header (`emitHeaderProto`), and the C#
/// P/Invoke decl (`emitNativeMethodsDecl`).
fn hasMultipleStrArgs(ctor: []const spec.CtorArg) bool {
    var n: usize = 0;
    for (ctor) |a| {
        if (a.kind == .str) n += 1;
    }
    return n > 1;
}

fn cKindOf(k: spec.ArgKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "uint8_t",
        .u16 => "uint16_t",
        .u32, .u32_as_usize => "uint32_t",
        .f32 => "float",
        .usize => "size_t",
        else => unreachable,
    };
}
fn zigArgType(k: spec.ArgKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "u8",
        .u16 => "u16",
        .u32, .u32_as_usize => "u32",
        .f32 => "f32",
        .usize => "usize",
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
// ── descriptor mirrors (items_struct / items_track, 01M1ST0DX — c-abi.md §12 class-C) ────────────────
// A descriptor's scalar/enum/child fields share ONE type mapping across C/Zig/C#; a `str` field widens
// to a `(ptr, len)` pair in every emitted form (never a single field) — see spec.zig's `DescFieldKind`.
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
fn descCFieldType(k: spec.DescFieldKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "uint8_t",
        .u16 => "uint16_t",
        .u32 => "uint32_t",
        .f32 => "float",
        .child => "PrismControl*",
        .str, .caps => unreachable, // widen to two fields — handled by the caller before reaching this
    };
}
fn descZigFieldType(k: spec.DescFieldKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "u8",
        .u16 => "u16",
        .u32 => "u32",
        .f32 => "f32",
        .child => "?*cabi.PrismControl",
        .str, .caps => unreachable,
    };
}
fn descCsFieldType(k: spec.DescFieldKind) []const u8 {
    return switch (k) {
        .u8, .u8_enum => "byte",
        .u16 => "ushort",
        .u32 => "uint",
        .f32 => "float",
        .child => "nint",
        .str, .caps => unreachable,
    };
}

/// One descriptor mirror this table needs, deduplicated by name (`items_track`'s is always the single
/// hardcoded `GridTrack` regardless of which spec/ctor-arg reaches it — `CtorArg.desc_name` is unused for
/// that kind, per its doc comment). Walks FROZEN entries too, deliberately: the generator is the one
/// definer of every mirror, and a frozen template only consumes its `Prism<desc_name>` (01M28HAJA —
/// the duplicate a populated frozen descriptor used to trip was a template declaring its own copy;
/// `checkTemplatesDeclareNoDescs` now refuses that at generate time, and the comptime block above
/// refuses one name carrying two field lists).
const DescRef = struct { name: []const u8, fields: []const spec.DescField, is_track: bool };
const MAX_DESCS = 16;

fn collectDescs(out: *[MAX_DESCS]DescRef) usize {
    var n: usize = 0;
    inline for (specs) |s| {
        for (s.ctor) |a| {
            const ref: DescRef = switch (a.kind) {
                .items_struct => .{ .name = a.desc_name.?, .fields = a.desc_fields, .is_track = false },
                .items_track => .{ .name = "GridTrack", .fields = &.{}, .is_track = true },
                else => continue,
            };
            var dup = false;
            for (out[0..n]) |d| {
                if (std.mem.eql(u8, d.name, ref.name)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) {
                out[n] = ref;
                n += 1;
            }
        }
    }
    return n;
}

/// Refuse a frozen template that declares a descriptor mirror the generator already emits (01M28HAJA).
/// Zig and C would reject the resulting redeclaration when compiled, but only far from this table; C#
/// would NOT — a template's copy nests inside `NativeMethods` while the generated one is top-level in
/// `Prism.Native`, two distinct types of identical layout, so a drifted copy would marshal silently.
fn checkTemplatesDeclareNoDescs(alloc: std.mem.Allocator) !void {
    var descs: [MAX_DESCS]DescRef = undefined;
    const n = collectDescs(&descs);
    var bad = false;
    inline for (specs) |s| {
        if (s.frozen) {
            const templates = [_]struct { file: []const u8, text: []const u8 }{
                .{ .file = ".zig.txt", .text = frozenZigBody(s.name) },
                .{ .file = ".h.txt", .text = frozenHeaderBlock(s.name) },
                .{ .file = ".cs.txt", .text = frozenNativeMethodsBlock(s.name) },
                .{ .file = ".ctrl.cs.txt", .text = frozenCtrlBody(s.name) },
            };
            for (descs[0..n]) |d| {
                const zig_decl = try alloc.print("Prism{s} = ", .{d.name});
                defer alloc.free(zig_decl);
                const struct_decl = try alloc.print("struct Prism{s}", .{d.name});
                defer alloc.free(struct_decl);
                for (templates) |tpl| {
                    if (std.mem.find(u8, tpl.text, zig_decl) != null or declaresIdent(tpl.text, struct_decl)) {
                        std.debug.print("gen-cabi: tools/frozen/{s}{s} declares Prism{s} -- descriptor mirrors are generated from spec.zig; delete the template's copy\n", .{ s.name, tpl.file, d.name });
                        bad = true;
                    }
                }
            }
        }
    }
    if (bad) return error.TemplateDeclaresDescriptor;
}
/// `needle` occurs in `text` as a whole identifier (not as a prefix of a longer one).
fn declaresIdent(text: []const u8, needle: []const u8) bool {
    var from: usize = 0;
    while (std.mem.findPos(u8, text, from, needle)) |at| {
        const end = at + needle.len;
        if (end >= text.len or !(std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) return true;
        from = end;
    }
    return false;
}

fn emitHeaderDescStruct(alloc: std.mem.Allocator, buf: *Buf, d: DescRef) !void {
    if (d.is_track) {
        try raw(alloc, buf,
            \\/* Grid's own track-descriptor mirror (ArgKind.items_track, spec.zig): kind 0=fixed 1=auto 2=star. */
            \\typedef struct PrismGridTrack {
            \\    uint8_t kind;
            \\    uint16_t v;
            \\} PrismGridTrack;
            \\
            \\
        );
        return;
    }
    try w(alloc, buf, "typedef struct Prism{s} {{\n", .{d.name});
    for (d.fields) |f| {
        if (f.kind == .str) {
            try w(alloc, buf, "    const uint8_t* {s}_ptr;\n    size_t {s}_len;", .{ f.name, f.name });
        } else if (f.kind == .caps) {
            try w(alloc, buf, "    const uint16_t* {s}_ptr;\n    size_t {s}_len;", .{ f.name, f.name });
        } else {
            try w(alloc, buf, "    {s} {s};", .{ descCFieldType(f.kind), f.name });
        }
        if (f.doc) |doc| try w(alloc, buf, " /* {s} */", .{doc});
        try raw(alloc, buf, "\n");
    }
    try w(alloc, buf, "}} Prism{s};\n\n", .{d.name});
}

fn emitZigDescStruct(alloc: std.mem.Allocator, buf: *Buf, d: DescRef) !void {
    if (d.is_track) {
        try raw(alloc, buf,
            \\pub const PrismGridTrack = extern struct {
            \\    kind: u8,
            \\    v: u16,
            \\};
            \\
            \\
        );
        return;
    }
    try w(alloc, buf, "pub const Prism{s} = extern struct {{\n", .{d.name});
    for (d.fields) |f| {
        if (f.kind == .str) {
            try w(alloc, buf, "    {s}_ptr: ?[*]const u8,\n    {s}_len: usize,\n", .{ f.name, f.name });
        } else if (f.kind == .caps) {
            try w(alloc, buf, "    {s}_ptr: ?[*]const u16,\n    {s}_len: usize,\n", .{ f.name, f.name });
        } else {
            try w(alloc, buf, "    {s}: {s},\n", .{ f.name, descZigFieldType(f.kind) });
        }
    }
    try raw(alloc, buf, "};\n\n");
}

fn emitCsDescStruct(alloc: std.mem.Allocator, buf: *Buf, d: DescRef) !void {
    if (d.is_track) {
        try raw(alloc, buf,
            \\    [StructLayout(LayoutKind.Sequential)]
            \\    public struct PrismGridTrack
            \\    {
            \\        public byte kind;
            \\        public ushort v;
            \\    }
            \\
            \\
        );
        return;
    }
    try w(alloc, buf, "    [StructLayout(LayoutKind.Sequential)]\n    public unsafe struct Prism{s}\n    {{\n", .{d.name});
    for (d.fields) |f| {
        if (f.kind == .str) {
            try w(alloc, buf, "        public byte* {s}_ptr;\n        public nuint {s}_len;\n", .{ f.name, f.name });
        } else if (f.kind == .caps) {
            try w(alloc, buf, "        public ushort* {s}_ptr;\n        public nuint {s}_len;\n", .{ f.name, f.name });
        } else {
            try w(alloc, buf, "        public {s} {s};\n", .{ descCsFieldType(f.kind), f.name });
        }
    }
    try raw(alloc, buf, "    }\n\n");
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── generated.zig ──────────────────────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

fn emitZigCtor(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    // Signature.
    try w(alloc, buf, "pub export fn prism_{s}_new(t: ?*cabi.PrismTree", .{s.name});
    for (s.ctor) |a| {
        switch (a.kind) {
            .str => if (hasMultipleStrArgs(s.ctor))
                try w(alloc, buf, ", {s}_ptr: ?[*]const u8, {s}_len: usize", .{ a.name, a.name })
            else
                try raw(alloc, buf, ", ptr: ?[*]const u8, len: usize"),
            .child, .child_opt => try w(alloc, buf, ", {s}_h: ?*cabi.PrismControl", .{a.name}),
            .children => try w(alloc, buf, ", {s}: ?[*]const ?*cabi.PrismControl, n: usize", .{a.name}),
            .items_str => try w(alloc, buf, ", {s}_ptrs: ?[*]const ?[*]const u8, {s}_lens: ?[*]const usize, {s}_n: usize", .{ a.name, a.name, a.name }),
            .items_struct => try w(alloc, buf, ", {s}_ptr: ?[*]const Prism{s}, {s}_n: usize", .{ a.name, a.desc_name.?, a.name }),
            .items_track => try w(alloc, buf, ", {s}_ptr: ?[*]const PrismGridTrack, {s}_n: usize", .{ a.name, a.name }),
            // A ctor-time signal handle: `_h` suffix mirrors `.child`'s own handle-param convention
            // (`emitZigBind`'s bind export uses the same suffix on its own `sig_h` param).
            .signal => try w(alloc, buf, ", {s}_h: ?*cabi.PrismSignal", .{a.name}),
            // A cap set crossing the boundary: a plain typed array + count, same shape as `.items_track`
            // (a flat array of ONE wire-mirror type, no per-element struct conversion).
            .caps => try w(alloc, buf, ", {s}_ptr: ?[*]const u16, {s}_n: usize", .{ a.name, a.name }),
            else => try w(alloc, buf, ", {s}: {s}", .{ a.name, zigArgType(a.kind) }),
        }
    }
    try raw(alloc, buf, ") callconv(.c) ?*cabi.PrismControl {\n");
    try raw(alloc, buf, "    const tree = cabi.treeOf(t) orelse return null;\n");

    // PASS 0 (BUG-E, 01M1T2JKAH; seen-set BUG-2, 01M1TAHM6C; 01M970B8B): EVERY check that needs no commit runs
    // here, before ANY child is parented or anything is allocated for the control: the NULL-with-count guard
    // of every array and string (descriptor `.str` fields included), every scalar and descriptor enum, every
    // grid track, the `parallel_to` count match, and each child handle (belongs to `tree`, not already
    // parented, not a DUPLICATE of one seen anywhere earlier in this ctor, across args, not just within one
    // array). A check that ran after the first child committed would strand that child `parented = true`
    // forever. The committing steps below therefore cannot fail on an argument, only on memory.
    var has_child_arg = false;
    for (s.ctor) |a| {
        switch (a.kind) {
            .child, .child_opt, .children => has_child_arg = true,
            .items_struct => {
                for (a.desc_fields) |f| {
                    if (f.kind == .child) has_child_arg = true;
                }
            },
            else => {},
        }
    }
    if (has_child_arg) {
        try raw(alloc, buf, "    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;\n    defer _seen0.deinit(tree.galloc);\n");
    }
    for (s.ctor) |a| {
        switch (a.kind) {
            .str => {
                if (hasMultipleStrArgs(s.ctor)) {
                    try w(alloc, buf, "    _ = cabi.sliceOf({s}_ptr, {s}_len) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{ a.name, a.name });
                } else {
                    try raw(alloc, buf, "    _ = cabi.sliceOf(ptr, len) catch |e| { tree.last_error = cabi.statusOf(e); return null; };\n");
                }
            },
            .u8_enum => try w(alloc, buf, "    const {s}_v = cabi.checkedEnum({s}, {s}) orelse {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }};\n", .{ a.name, a.enum_name.?, a.name }),
            .u8, .u16, .u32, .u32_as_usize => {
                if (a.max) |m| try w(alloc, buf, "    if ({s} > {d}) {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }}\n", .{ a.name, m });
                if (a.below) |other| try w(alloc, buf, "    if (@as(usize, {s}) >= @max(@as(usize, {s}), 1)) {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }}\n", .{ a.name, other });
            },
            .child => try w(alloc, buf, "    cabi.checkChildSeen(tree, &_seen0, {s}_h) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{a.name}),
            .child_opt => try w(alloc, buf, "    if ({s}_h) |_ch| {{ cabi.checkChildSeen(tree, &_seen0, _ch) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }}; }}\n", .{a.name}),
            .children => try w(alloc, buf, "    {{\n        const _cs0 = cabi.sliceOfControls({s}, n) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n        var _ci0: usize = 0;\n        while (_ci0 < _cs0.len) : (_ci0 += 1) {{\n            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n        }}\n    }}\n", .{a.name}),
            .items_str => try w(alloc, buf, "    if ({s}_n > 0 and ({s}_ptrs == null or {s}_lens == null)) {{ tree.last_error = cabi.PRISM_ERR_NULL; return null; }}\n", .{ a.name, a.name, a.name }),
            .items_struct => {
                try w(alloc, buf, "    if ({s}_n > 0 and {s}_ptr == null) {{ tree.last_error = cabi.PRISM_ERR_NULL; return null; }}\n", .{ a.name, a.name });
                var has_check = false;
                for (a.desc_fields) |f| {
                    switch (f.kind) {
                        .str, .u8_enum, .child => has_check = true,
                        else => {},
                    }
                }
                if (has_check) {
                    try w(alloc, buf, "    if ({s}_n > 0) {{\n        var _i0: usize = 0;\n        while (_i0 < {s}_n) : (_i0 += 1) {{\n            const _d0 = {s}_ptr.?[_i0];\n", .{ a.name, a.name, a.name });
                    for (a.desc_fields) |f| {
                        switch (f.kind) {
                            .str => try w(alloc, buf, "            _ = cabi.sliceOf(_d0.{s}_ptr, _d0.{s}_len) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{ f.name, f.name }),
                            .u8_enum => try w(alloc, buf, "            _ = cabi.checkedEnum({s}, _d0.{s}) orelse {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }};\n", .{ f.enum_name.?, f.name }),
                            .child => try w(alloc, buf, "            cabi.checkChildSeen(tree, &_seen0, _d0.{s}) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{f.name}),
                            else => {},
                        }
                    }
                    try raw(alloc, buf, "        }\n    }\n");
                }
            },
            .items_track => {
                try w(alloc, buf, "    if ({s}_n > 0 and {s}_ptr == null) {{ tree.last_error = cabi.PRISM_ERR_NULL; return null; }}\n", .{ a.name, a.name });
                // The track cap (`MAX_GRID_TRACKS`) and the `placement`/`children` count match are Grid.init's own
                // checks (01M970B8F): its error becomes PRISM_ERR_ARG through `statusOf`, run before any child commits.
                try w(alloc, buf, "    {{\n        var _i0: usize = 0;\n        while (_i0 < {s}_n) : (_i0 += 1) {{\n            const _d0 = {s}_ptr.?[_i0];\n            _ = cabi.trackFromDesc(_d0.kind, _d0.v) orelse {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }};\n        }}\n    }}\n", .{ a.name, a.name });
            },
            .caps => try w(alloc, buf, "    _ = cabi.sliceOfU16({s}_ptr, {s}_n) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{ a.name, a.name }),
            .signal => {
                // Validate BEFORE construction (signalOf/kind/same-tree — mirrors emitZigBind's own BUG-1
                // fix exactly): a ctor-time subscribe needs the SignalNode again after the Node exists, so
                // its handle is resolved once here and reused post-construction below.
                try w(alloc, buf,
                    \\    const {s}_sn = cabi.signalOf({s}_h) orelse {{ tree.last_error = cabi.PRISM_ERR_NULL; return null; }};
                    \\    if ({s}_sn.kind != .{s}) {{ tree.last_error = cabi.PRISM_ERR_KIND; return null; }}
                    \\    // Same-tree invariant (BUG-1, 01M1TAHM6C): a signal belongs to the tree that
                    \\    // created it, exactly like a control -- letting a cross-tree signal reach a
                    \\    // ctor-time subscribe would leave EITHER tree's destroy dangling the other's
                    \\    // pointer (c-abi.md §12).
                    \\    if ({s}_sn.tree != tree) {{ tree.last_error = cabi.PRISM_ERR_ARG; return null; }}
                    \\
                , .{ a.name, a.name, a.name, bindKindTag(a.signal_kind.?), a.name });
            },
            else => {},
        }
    }
    // The node and its `node_list` slot are reserved BEFORE anything is parented (01M970B8B): an OOM here
    // strands nothing, and `commitNode`'s append below cannot fail.
    // An error-union `init` runs before this (see `early`), so a refused ctor never allocates the Node either.
    const early = comptime ctorFallible(s);
    const reserve_node = "    const node = tree.arena.allocator().create(Node) catch { tree.last_error = cabi.PRISM_ERR_OOM; return null; };\n    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch { tree.last_error = cabi.PRISM_ERR_OOM; return null; };\n";
    if (!early) try raw(alloc, buf, reserve_node);

    // PREP: every allocation (strings, arrays, tracks, caps copies) in declared order. Child kinds are
    // collected into `parent` and committed AFTER every allocation, so no allocation failure can strand a
    // parented child.
    var ctor_call = std.ArrayList(u8).empty;
    defer ctor_call.deinit(alloc);
    var parent = std.ArrayList(u8).empty;
    defer parent.deinit(alloc);
    var first = true;
    // An `init` that can refuse (an error union) runs BEFORE any child is committed, on the children's recovered
    // `*Control`s (`cabi.recoverChildren`, no marking), so a refusal strands nothing; the `parent` steps then
    // only mark the handles parented (`cabi.markParented`), which cannot fail.
    for (s.ctor) |a| {
        if (!first) try raw(alloc, &ctor_call, ", ");
        first = false;
        switch (a.kind) {
            .str => {
                if (hasMultipleStrArgs(s.ctor)) {
                    try w(alloc, buf, "    const {s} = cabi.copyToArena(tree, cabi.sliceOf({s}_ptr, {s}_len) catch unreachable) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{ a.name, a.name, a.name });
                } else {
                    try w(alloc, buf, "    const {s} = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{a.name});
                }
                try w(alloc, &ctor_call, "{s}", .{a.name});
            },
            .u8_enum => try w(alloc, &ctor_call, "{s}_v", .{a.name}),
            .u32_as_usize => try w(alloc, &ctor_call, "@as(usize, {s})", .{a.name}),
            .child => {
                if (early) {
                    try w(alloc, buf, "    const {s}_c = cabi.nodeOf({s}_h).?.control();\n", .{ a.name, a.name });
                    try w(alloc, &parent, "    cabi.nodeOf({s}_h).?.parented = true;\n", .{a.name});
                } else try w(alloc, &parent, "    const {s}_c = cabi.parentOneChild(tree, {s}_h) catch unreachable;\n", .{ a.name, a.name });
                try w(alloc, &ctor_call, "{s}_c", .{a.name});
            },
            .child_opt => {
                if (early) {
                    try w(alloc, buf, "    const {s}_c: ?*prism.Control = if ({s}_h) |ch| cabi.nodeOf(ch).?.control() else null;\n", .{ a.name, a.name });
                    try w(alloc, &parent, "    if ({s}_h) |ch| cabi.nodeOf(ch).?.parented = true;\n", .{a.name});
                } else try w(alloc, &parent, "    const {s}_c: ?*prism.Control = if ({s}_h) |ch| (cabi.parentOneChild(tree, ch) catch unreachable) else null;\n", .{ a.name, a.name });
                try w(alloc, &ctor_call, "{s}_c", .{a.name});
            },
            .children => if (early) {
                try w(alloc, buf, "    const {s}_kids = cabi.recoverChildren(tree, cabi.sliceOfControls({s}, n) catch unreachable) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{ a.name, a.name });
                try w(alloc, &parent, "    cabi.markParented(cabi.sliceOfControls({s}, n) catch unreachable);\n", .{a.name});
                try w(alloc, &ctor_call, "{s}_kids", .{a.name});
            } else {
                // `parentChildren` allocates the recovered slice BEFORE it marks anything parented, so a
                // failure there strands nothing; it is the last committing step for that reason.
                try w(alloc, &parent, "    const {s}_kids = cabi.parentChildren(tree, cabi.sliceOfControls({s}, n) catch unreachable) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{ a.name, a.name });
                try w(alloc, &ctor_call, "{s}_kids", .{a.name});
            },
            .items_str => {
                try w(alloc, buf, "    const {s} = cabi.copyStrArray(tree, {s}_ptrs, {s}_lens, {s}_n) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{ a.name, a.name, a.name, a.name });
                try w(alloc, &ctor_call, "{s}", .{a.name});
            },
            .items_struct => {
                try w(alloc, buf, "    const {s} = tree.arena.allocator().alloc({s}, {s}_n) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{ a.name, a.target_ty.?, a.name });
                var has_child = false;
                try w(alloc, buf, "    {{\n        var _i: usize = 0;\n        while (_i < {s}_n) : (_i += 1) {{\n            const _d = {s}_ptr.?[_i];\n            {s}[_i] = .{{\n", .{ a.name, a.name, a.name });
                for (a.desc_fields) |f| {
                    switch (f.kind) {
                        .str => try w(alloc, buf, "                .{s} = cabi.copyToArena(tree, cabi.sliceOf(_d.{s}_ptr, _d.{s}_len) catch unreachable) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }},\n", .{ f.name, f.name, f.name }),
                        .u8_enum => try w(alloc, buf, "                .{s} = cabi.checkedEnum({s}, _d.{s}) orelse unreachable,\n", .{ f.name, f.enum_name.?, f.name }),
                        // Placeholder: PASS 0 validated the handle; it is parented (and written) below, after
                        // every allocation of the whole ctor.
                        .child => {
                            has_child = true;
                            try w(alloc, buf, "                .{s} = undefined,\n", .{f.name});
                        },
                        .u8, .u16, .u32, .f32 => try w(alloc, buf, "                .{s} = _d.{s},\n", .{ f.name, f.name }),
                        // `.caps` is frozen-only today (TableView's per-cell invoke_caps, 01M28J533):
                        // the template does its own conversion, so no mechanical control has ever needed
                        // one. Panic loud at generate time rather than emit an arena-dupe path nothing
                        // exercises -- the first mechanical consumer lands it WITH its test.
                        .caps => std.debug.panic("emitZigCtor: desc field '{s}' is `.caps` on a MECHANICAL control -- add the arena-dupe conversion here first", .{f.name}),
                    }
                }
                try raw(alloc, buf, "            };\n        }\n    }\n");
                if (has_child and early) std.debug.panic("emitZigCtor: '{s}' has an error-union ctor and an items_struct with child fields -- recover them before init first", .{s.name});
                if (has_child) {
                    try w(alloc, &parent, "    {{\n        var _i: usize = 0;\n        while (_i < {s}_n) : (_i += 1) {{\n            const _d = {s}_ptr.?[_i];\n", .{ a.name, a.name });
                    for (a.desc_fields) |f| {
                        if (f.kind == .child) try w(alloc, &parent, "            {s}[_i].{s} = cabi.parentOneChild(tree, _d.{s}) catch unreachable;\n", .{ a.name, f.name, f.name });
                    }
                    try raw(alloc, &parent, "        }\n    }\n");
                }
                try w(alloc, &ctor_call, "{s}", .{a.name});
            },
            .items_track => {
                try w(alloc, buf, "    const {s} = tree.arena.allocator().alloc(prism.Track, {s}_n) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{ a.name, a.name });
                try w(alloc, buf,
                    \\    {{
                    \\        var _i: usize = 0;
                    \\        while (_i < {s}_n) : (_i += 1) {{
                    \\            const _d = {s}_ptr.?[_i];
                    \\            {s}[_i] = cabi.trackFromDesc(_d.kind, _d.v) orelse unreachable;
                    \\        }}
                    \\    }}
                    \\
                , .{ a.name, a.name, a.name });
                try w(alloc, &ctor_call, "{s}", .{a.name});
            },
            .caps => {
                // Arena-dupe into a tree-owned, set-once copy (remotepane.zig.txt's exact shape) --
                // construction-time, never mutated after (unlike `prism_control_set_invoke_caps`'s
                // repeatedly-settable general-buffer path).
                try w(alloc, buf, "    const {s}_copy = tree.arena.allocator().dupe(u16, cabi.sliceOfU16({s}_ptr, {s}_n) catch unreachable) catch {{ tree.last_error = cabi.PRISM_ERR_OOM; return null; }};\n", .{ a.name, a.name, a.name });
                // An untyped struct literal, not a named `cabi.CapSet{...}` -- lets Zig's result-type
                // inference resolve it against whatever the real ctor's own CapSet-shaped param type is
                // (this generator never needs to name it), same as the frozen template.
                try w(alloc, &ctor_call, ".{{ .held = cabi.capsOf({s}_copy) }}", .{a.name});
            },
            .signal => try w(alloc, &ctor_call, "&{s}_sn.body.{s}", .{ a.name, bindKindTag(a.signal_kind.?) }),
            else => try w(alloc, &ctor_call, "{s}", .{a.name}),
        }
    }
    // COMMIT: the infallible-on-arguments steps (PASS 0 proved them), children last. An error-union `init` (an
    // invalid range or date, Grid's track cap) runs first: its error becomes the status and the ctor returns NULL
    // with nothing committed (see `early` above).
    const type_name = @typeName(s.Type)[std.mem.findLast(u8, @typeName(s.Type), ".").? + 1 ..];
    if (early) {
        try w(alloc, buf, "    const _body = prism.{s}.{s}({s}) catch |e| {{ tree.last_error = cabi.statusOf(e); return null; }};\n", .{ type_name, s.ctor_fn, ctor_call.items });
        try raw(alloc, buf, reserve_node);
        try raw(alloc, buf, parent.items);
        try w(alloc, buf, "    node.* = .{{ .kind = .{s}, .tree = tree, .body = .{{ .{s} = _body }} }};\n", .{ s.name, s.name });
    } else {
        try raw(alloc, buf, parent.items);
        try w(alloc, buf, "    node.* = .{{ .kind = .{s}, .tree = tree, .body = .{{ .{s} = prism.{s}.{s}({s}) }} }};\n", .{ s.name, s.name, type_name, s.ctor_fn, ctor_call.items });
    }
    var has_signal_arg = false;
    for (s.ctor) |a| {
        if (a.kind == .signal) has_signal_arg = true;
    }
    // Ctor-time signal subscribe (01M28T65K, spec.zig's ArgKind doc): the SUBSCRIBE happens here, not in
    // the validation pass above, because `trySubscribe` needs a stable arena `&control` -- an address
    // that does not exist until the `node.* = ...` line above runs. Mirrors radiobutton.zig.txt's own
    // hand shape exactly (BUG-1, 01M1TAHM6C's ctor-time cross-tree check plus this subscribe both moved
    // out of a separate bind export because RadioButton's group binds AT construction) -- INCLUDING its
    // `bodyOf` bind: the body was just WRITTEN, so `.?` re-states the already-known tag as a PROVEN
    // pointer. Emitting `&node.body.<name>.control` instead would work, and would be the ONE unproven
    // tagged-union access left in the whole C layer (01M2F8E5X): a whole-union copy per touch in a Debug
    // build, and a second idiom in the one file whose job is to make every export identical. One idiom,
    // emitted once, however many signal args a future mechanical control declares (c-abi.md 2/12).
    if (has_signal_arg) {
        try w(alloc, buf, "    const b = node.bodyOf(.{s}).?;\n", .{s.name});
        for (s.ctor) |a| {
            if (a.kind != .signal) continue;
            try w(alloc, buf, "    if (!{s}_sn.body.{s}.trySubscribe(&b.control, .{s})) {{ tree.last_error = cabi.PRISM_ERR_FULL; return null; }}\n", .{ a.name, bindKindTag(a.signal_kind.?), invalidationTag(a.signal_level.?) });
        }
        // Rollback (matches radiobutton.zig.txt): if the tree can't even track the finished Node, its
        // ctor-time subscription must not outlive that failure either -- unsubscribe before returning
        // OOM, or the signal's subscriber list holds a pointer to a Node nobody (not even this tree)
        // has a way to reach again.
        try raw(alloc, buf, "    const handle = cabi.commitNode(tree, node) orelse {\n");
        for (s.ctor) |a| {
            if (a.kind != .signal) continue;
            try w(alloc, buf, "        {s}_sn.body.{s}.unsubscribe(&b.control);\n", .{ a.name, bindKindTag(a.signal_kind.?) });
        }
        try raw(alloc, buf, "        return null;\n    };\n    return handle;\n}\n");
    } else {
        try raw(alloc, buf, "    return cabi.commitNode(tree, node);\n}\n");
    }
}

fn emitZigSetter(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, st: spec.Setter) !void {
    const arg_ty = switch (st.kind) {
        .f32 => "f32",
        .u32_as_usize => "u32",
        .color, .flag => "u8",
        .child_opt => "?*cabi.PrismControl",
    };
    try w(alloc, buf, "pub export fn prism_{s}_set_{s}(c: ?*cabi.PrismControl, v: {s}) callconv(.c) i32 {{\n", .{ s.name, st.suffix, arg_ty });
    try w(alloc, buf, "    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;\n    const b = node.bodyOf(.{s}) orelse return cabi.PRISM_ERR_KIND;\n", .{s.name});
    if (st.guard_bind_field) |f| {
        try w(alloc, buf, "    if (b.{s} != null) return cabi.PRISM_ERR_STATE;\n", .{f});
    }
    if (st.max) |m| try w(alloc, buf, "    if (v > {d}) return cabi.PRISM_ERR_ARG;\n", .{m});
    if (st.below_field) |f| try w(alloc, buf, "    if (v >= b.{s}) return cabi.PRISM_ERR_ARG;\n", .{f});
    switch (st.kind) {
        .f32, .color => try w(alloc, buf, "    b.{s}(v);\n", .{st.method}),
        .flag => try w(alloc, buf, "    b.{s}(v != 0);\n", .{st.method}),
        .u32_as_usize => try w(alloc, buf, "    b.{s}(@as(usize, v));\n", .{st.method}),
        .child_opt => {
            try w(alloc, buf,
                \\    var new_ctrl: ?*prism.Control = null;
                \\    if (v) |ch| {{
                \\        const child = cabi.nodeOf(ch) orelse return cabi.PRISM_ERR_NULL;
                \\        if (child.tree != node.tree or child.parented) return cabi.PRISM_ERR_ARG;
                \\        child.parented = true;
                \\        new_ctrl = child.control();
                \\    }}
                \\    if (b.child) |old_ctrl| {{
                \\        const old_node: *Node = @ptrCast(@alignCast(old_ctrl.ctx.?));
                \\        old_node.parented = false;
                \\    }}
                \\    b.{s}(new_ctrl);
                \\
            , .{st.method});
        },
    }
    try raw(alloc, buf, "    return cabi.PRISM_OK;\n}\n");
}

fn emitZigBind(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, b: spec.Bind) !void {
    try w(alloc, buf, "pub export fn prism_{s}_bind_{s}(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {{\n", .{ s.name, b.suffix });
    try w(alloc, buf,
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    const b = node.bodyOf(.{s}) orelse return cabi.PRISM_ERR_KIND;
        \\    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
        \\    if (sn.kind != .{s}) return cabi.PRISM_ERR_KIND;
        \\    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
        \\    // control; nothing checked this before, so a signal from tree A bound to a control in tree
        \\    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
        \\    // in the signal's subscriber list, or a freed signal a control still points at).
        \\    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
        \\    const ctrl_holder = b;
        \\    const ctrl = &ctrl_holder.control;
        \\    if (!sn.body.{s}.trySubscribe(ctrl, .{s})) return cabi.PRISM_ERR_FULL;
        \\    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
        \\    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
        \\    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
        \\    if (ctrl_holder.{s}) |old| {{
        \\        if (old != &sn.body.{s}) old.unsubscribe(ctrl);
        \\    }}
        \\    ctrl_holder.{s} = &sn.body.{s};
        \\    ctrl.invalidate(.{s});
        \\    return cabi.PRISM_OK;
        \\}}
        \\
    , .{ s.name, bindKindTag(b.kind), bindKindTag(b.kind), invalidationTag(b.level), b.field, bindKindTag(b.kind), b.field, bindKindTag(b.kind), invalidationTag(b.level) });

    try w(alloc, buf, "pub export fn prism_{s}_unbind_{s}(c: ?*cabi.PrismControl) callconv(.c) i32 {{\n", .{ s.name, b.suffix });
    try w(alloc, buf,
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    const b = node.bodyOf(.{s}) orelse return cabi.PRISM_ERR_KIND;
        \\
    , .{s.name});
    // A control with MORE THAN ONE bind (Calendar's day; TimePicker's hour+minute) has no single generic
    // `unbind()` — each bind gets its own suffix-named unbind method. TabControl has exactly one bind but
    // ALSO no generic `unbind()` (confirmed from source: only `bindSelected`/`unbindSelected` exist —
    // 01M1ST0DX). Every other (single-bind, generic-`unbind`) control matches the default branch below.
    if (std.mem.eql(u8, s.name, "calendar")) {
        try raw(alloc, buf, "    b.unbindDay();\n");
    } else if (std.mem.eql(u8, s.name, "timepicker")) {
        if (std.mem.eql(u8, b.suffix, "hour")) {
            try raw(alloc, buf, "    b.unbindHour();\n");
        } else {
            try raw(alloc, buf, "    b.unbindMinute();\n");
        }
    } else if (std.mem.eql(u8, s.name, "tabcontrol")) {
        try raw(alloc, buf, "    b.unbindSelected();\n");
    } else {
        try w(alloc, buf, "    b.unbind();\n", .{});
    }
    try w(alloc, buf, "    node.control().invalidate(.{s});\n    return cabi.PRISM_OK;\n}}\n", .{invalidationTag(b.level)});
}

fn emitZigCallback(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, cb: spec.Callback) !void {
    try w(alloc, buf, "pub export fn prism_{s}_on_{s}(c: ?*cabi.PrismControl, fn_: ?{s}) callconv(.c) i32 {{\n", .{ s.name, cb.suffix, cbTypedef(cb.kind) });
    try w(alloc, buf,
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    const b = node.bodyOf(.{s}) orelse return cabi.PRISM_ERR_KIND;
        \\    node.{s} = fn_;
        \\    b.{s} = if (fn_ != null) {s} else null;
        \\    return cabi.PRISM_OK;
        \\}}
        \\
    , .{ s.name, cbField(cb.kind), cb.field, trampolineFor(cb.kind) });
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
        \\
    );
    {
        var descs: [MAX_DESCS]DescRef = undefined;
        const n = collectDescs(&descs);
        if (n > 0) {
            try raw(alloc, &buf, "// ── descriptor mirrors (items_struct / items_track, c-abi.md §12) ──\n");
            for (descs[0..n]) |d| try emitZigDescStruct(alloc, &buf, d);
        }
    }
    try raw(alloc, &buf,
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
        \\    str_cb: ?cabi.PrismStrFn = null,
        \\    str_submit_cb: ?cabi.PrismStrFn = null,
        \\    idx_cb: ?cabi.PrismIndexFn = null,
        \\    idx_str_cb: ?cabi.PrismIndexStrFn = null,
        \\    // New in ABI major 4 (01M28J533): TableView's control-column cell buttons. ONE callback per
        \\    // CONTROL (the `idx_cb` pattern), but the interactive unit is addressed by (row, col) rather
        \\    // than by a single index -- each cell's own `cabi.CellCtx` carries that pair and
        \\    // `cabi.cellButtonTrampoline` forwards it here.
        \\    cell_cb: ?cabi.PrismCellFn = null,
        \\    // New in ABI minor 7 (01M8XMBKFP): TableView's context hook (`prism_tableview_on_context`); the
        \\    // library's `on_context` is `cabi.tableContextTrampoline`, which reads this slot at fire time.
        \\    row_context_cb: ?cabi.PrismRowContextFn = null,
        \\    eval_cb: ?cabi.PrismEvalFn = null,
        \\    // N4 (01M1TAHM6C): a plain [PRISM_EVAL_OUT_CAP]u8 (4096 bytes) here sat on EVERY Node
        \\    // regardless of kind -- only `.repl` ever uses it. An optional arena-allocated slice costs
        \\    // the other 55 kinds one pointer + one length (16 bytes) instead of 4096; the repl ctor
        \\    // (tools/frozen/repl.zig.txt) allocates it once, and `onEvalTrampoline` (cabi.zig) force-
        \\    // unwraps it -- sound because `eval_cb` (and therefore this trampoline) is only ever
        \\    // non-null on a `.repl` node.
        \\    eval_out_buf: ?[]u8 = null,
        \\    // New in ABI major 2 (01M28J4W2/01M28K4A8): Repl's popup seam. `strlist_cb`/`candidates_sink`
        \\    // parallel `eval_cb`'s own pattern (a §4a PrismStrSink instead of an out-buffer);
        \\    // `complete_cb` is a SEPARATE prism_eval_fn slot from `eval_cb` (on_complete vs on_eval are two
        \\    // different hooks that happen to share one wire shape) so both can be wired simultaneously.
        \\    strlist_cb: ?cabi.PrismStrListFn = null,
        \\    candidates_sink: ?*cabi.StrSinkNode = null,
        \\    complete_cb: ?cabi.PrismEvalFn = null,
        \\    // A Repl-owned CompletionPopup Node (allocated once, on the first prism_repl_on_candidates
        \\    // registration) -- `popup_node` on the .repl node points AT it; `repl_owned_popup` on the
        \\    // .completionpopup node itself so prism_completionpopup_on_accept can refuse a caller trying
        \\    // to steal its accept hook (the seam owns it -- c-abi.md §9b).
        \\    popup_node: ?*Node = null,
        \\    repl_owned_popup: bool = false,
        \\    // New in ABI major 2 (01M28J4MT): ContextMenu's submenu cascade. One child Node per branch
        \\    // row in THIS level's own `items` (local index, lazily allocated on first open, reused on every
        \\    // re-open -- c-abi.md §9b); `cm_is_cascade_child` marks a Node this file allocated as a child
        \\    // (never returned from prism_contextmenu_new), so prism_contextmenu_open/on_invoke can refuse
        \\    // it (PRISM_ERR_STATE) the way the doc requires.
        \\    cm_children: []?*Node = &.{},
        \\    cm_is_cascade_child: bool = false,
        \\    str_buf: std.ArrayList(u8) = .empty,
        \\    name_buf: std.ArrayList(u8) = .empty,
        \\    id_buf: std.ArrayList(u8) = .empty,
        \\    invoke_caps_buf: std.ArrayList(u16) = .empty,
        \\    body: union(Kind) {
        \\
    );
    inline for (specs) |s| try w(alloc, &buf, "        {s}: prism.{s},\n", .{ s.name, @typeName(s.Type)[std.mem.findLast(u8, @typeName(s.Type), ".").? + 1 ..] });
    try raw(alloc, &buf,
        \\    },
        \\
        \\    /// Switches on `body` ITSELF, not on the parallel `kind` field, and takes the payload by
        \\    /// POINTER. Both halves are load-bearing (01M2EYVG6):
        \\    ///
        \\    /// `switch (self.kind)` left Zig no proof of `body`'s active tag, so every `self.body.<f>`
        \\    /// arm was an UNPROVEN tagged-union field access. Debug lowers that to a safety check that
        \\    /// loads the WHOLE union by value to read its tag -- a 31 KB memcpy into a per-arm stack
        \\    /// slot, once for each of the arms, for a 1.68 MB stack frame on a function that returns a
        \\    /// pointer. It blew .NET's 1.5 MB main thread at the first control constructor on Windows
        \\    /// (the C# binding's very first call), while Linux's 8 MB stack hid it entirely.
        \\    ///
        \\    /// Switching on the union makes the tag the switch's own premise, so no check and no copy is
        \\    /// emitted; `inline else` monomorphizes one arm per member, and `|*payload|` keeps it a
        \\    /// pointer into `self.body` rather than a copy of it. Every member is a prism control and
        \\    /// every prism control embeds `control: Control`, which is what makes one arm cover all.
        \\    pub fn control(self: *Node) *prism.Control {
        \\        return switch (self.body) {
        \\            inline else => |*payload| &payload.control,
        \\        };
        \\    }
        \\
        \\    /// This node's body AS `k`, or null when it is some other kind — the KIND GUARD AND THE
        \\    /// NARROWING AS ONE ACT, which is the point (01M2F31M8). The shape every typed export used
        \\    /// to open with was:
        \\    ///
        \\    ///     if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
        \\    ///     ... node.body.repl ...          // and again, and again
        \\    ///
        \\    /// That guard tests the PARALLEL `kind` field, so it proves nothing to the compiler about
        \\    /// `body`'s active tag: every `node.body.repl` after it is an UNPROVEN tagged-union field
        \\    /// access, which Debug lowers to a safety check that copies the WHOLE union (31 KB) into a
        \\    /// fresh stack slot to read one tag byte. N accesses, N copies —
        \\    /// `prism_repl_on_candidates` reached 267,920 bytes of frame from eight of them, and the
        \\    /// same pattern at 56 arms gave `control()` a 1.68 MB frame that blew .NET's main thread
        \\    /// (01M2EYVG6).
        \\    ///
        \\    /// Switching on `body` makes the tag the switch's own premise: one proven access here, a
        \\    /// plain pointer out, and no copy at any call site however many times it dereferences.
        \\    /// Returning an OPTIONAL rather than taking the guard's error code keeps this module free
        \\    /// of the ABI's status values — the caller still writes its own `orelse return`.
        \\    pub fn bodyOf(self: *Node, comptime k: Kind) ?*@FieldType(@FieldType(Node, "body"), @tagName(k)) {
        \\        return switch (self.body) {
        \\            k => |*payload| payload,
        \\            else => null,
        \\        };
        \\    }
        \\};
        \\
        \\pub export fn prism_control_set_invoke_caps(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
        \\    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
        \\    // BUG-3 (01M1TAHM6C): Tag.onKeystroke gates its close action on `self.invoke_caps.has(cap)` exactly
        \\    // like Button/Checkbox/RadioButton do, but this export used to reject `.tag` with
        \\    // PRISM_ERR_KIND -- a closable Tag with a non-PUBLIC cap could be invoked from the agent path
        \\    // (prism_control_invoke, which presents its own caps directly) but never from Enter/Space,
        \\    // because there was no way to grant its keyboard path the cap it needed. TableView also
        \\    // carries an `invoke_caps` field (table_view.zig CellButton) but it is PER-CELL -- one
        \\    // embedded Button per data row, each seeded from its own CellButton.invoke_caps at
        \\    // construction -- so there is no single control-level field for this export to write, and
        \\    // `.tableview` stays PRISM_ERR_KIND here rather than silently doing nothing or picking one
        \\    // cell arbitrarily. Each cell declares its OWN set in `PrismCellButtonDesc.invoke_caps`
        \\    // (01M28J533, c-abi.md §4b) -- the per-cell surface this comment used to call unbuilt.
        \\    // A ContextMenu's are the caps its keyboard path presents (Enter on a row, Right into a branch)
        \\    // while it owns the keyboard as the topmost overlay entry; its cascade children copy them at
        \\    // every open (contextmenu.zig.txt, 01M28T85G).
        \\    // A Slider's and a NumericUpDown's are the caps its keyboard presents for `set_value` (01M970B8X).
        \\    if (node.kind != .button and node.kind != .checkbox and node.kind != .radiobutton and node.kind != .tag and node.kind != .contextmenu and node.kind != .slider and node.kind != .numericupdown) return cabi.PRISM_ERR_KIND;
        \\    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
        \\    cabi.replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, cabi.sliceOfU16(caps, n) catch |e| return cabi.statusOf(e)) catch return cabi.PRISM_ERR_OOM;
        \\    const held = node.invoke_caps_buf.items;
        \\    // Switch on `body`, NOT on the parallel `kind` field (01M2F31M8): switching on the union
        \\    // makes the active tag the switch's OWN premise, so each arm's pointer capture is proven and
        \\    // costs nothing. The `node.kind` form this replaced produced five UNPROVEN accesses, each
        \\    // lowered in Debug to a whole-union (31 KB) stack copy just to read a tag byte. The kind
        \\    // guard above keeps its place: it owns the ERROR CODE and must run before the allocation.
        \\    switch (node.body) {
        \\        .button => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
        \\        .checkbox => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
        \\        .radiobutton => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
        \\        .tag => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
        \\        .contextmenu => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
        \\        .slider => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
        \\        .numericupdown => |*p| p.invoke_caps = .{ .held = cabi.capsOf(held) },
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
    // class B (01M1ST0DP) + class D (01M1ST0E4) hand adapters.
    if (std.mem.eql(u8, name, "textinput")) return @embedFile("frozen/textinput.zig.txt");
    if (std.mem.eql(u8, name, "textarea")) return @embedFile("frozen/textarea.zig.txt");
    if (std.mem.eql(u8, name, "console")) return @embedFile("frozen/console.zig.txt");
    if (std.mem.eql(u8, name, "repl")) return @embedFile("frozen/repl.zig.txt");
    if (std.mem.eql(u8, name, "radiobutton")) return @embedFile("frozen/radiobutton.zig.txt");
    if (std.mem.eql(u8, name, "remotepane")) return @embedFile("frozen/remotepane.zig.txt");
    if (std.mem.eql(u8, name, "scrollviewer")) return @embedFile("frozen/scrollviewer.zig.txt");
    // the last 6 class-C controls (01M1SZMYSK).
    if (std.mem.eql(u8, name, "accordion")) return @embedFile("frozen/accordion.zig.txt");
    if (std.mem.eql(u8, name, "treeview")) return @embedFile("frozen/treeview.zig.txt");
    if (std.mem.eql(u8, name, "list")) return @embedFile("frozen/list.zig.txt");
    if (std.mem.eql(u8, name, "tableview")) return @embedFile("frozen/tableview.zig.txt");
    if (std.mem.eql(u8, name, "breadcrumb")) return @embedFile("frozen/breadcrumb.zig.txt");
    if (std.mem.eql(u8, name, "contextmenu")) return @embedFile("frozen/contextmenu.zig.txt");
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
            .str => if (hasMultipleStrArgs(s.ctor))
                try w(alloc, buf, ", const uint8_t* {s}_ptr, size_t {s}_len", .{ a.name, a.name })
            else
                try raw(alloc, buf, ", const uint8_t* ptr, size_t len"),
            .child, .child_opt => try w(alloc, buf, ", PrismControl* {s}", .{a.name}),
            .children => try w(alloc, buf, ", PrismControl* const* {s}, size_t n", .{a.name}),
            .items_str => try w(alloc, buf, ", const uint8_t* const* {s}_ptrs, const size_t* {s}_lens, size_t {s}_n", .{ a.name, a.name, a.name }),
            .items_struct => try w(alloc, buf, ", const Prism{s}* {s}, size_t {s}_n", .{ a.desc_name.?, a.name, a.name }),
            .items_track => try w(alloc, buf, ", const PrismGridTrack* {s}, size_t {s}_n", .{ a.name, a.name }),
            .signal => try w(alloc, buf, ", PrismSignal* {s}", .{a.name}),
            .caps => try w(alloc, buf, ", const uint16_t* {s}, size_t {s}_n", .{ a.name, a.name }),
            else => try w(alloc, buf, ", {s} {s}", .{ cKindOf(a.kind), a.name }),
        }
    }
    try raw(alloc, buf, ");\n");
    for (s.setters) |st| {
        const c_ty = switch (st.kind) {
            .f32 => "float",
            .u32_as_usize => "uint32_t",
            .color, .flag => "uint8_t",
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
    if (std.mem.eql(u8, name, "textinput")) return @embedFile("frozen/textinput.h.txt");
    if (std.mem.eql(u8, name, "textarea")) return @embedFile("frozen/textarea.h.txt");
    if (std.mem.eql(u8, name, "console")) return @embedFile("frozen/console.h.txt");
    if (std.mem.eql(u8, name, "repl")) return @embedFile("frozen/repl.h.txt");
    if (std.mem.eql(u8, name, "radiobutton")) return @embedFile("frozen/radiobutton.h.txt");
    if (std.mem.eql(u8, name, "remotepane")) return @embedFile("frozen/remotepane.h.txt");
    if (std.mem.eql(u8, name, "scrollviewer")) return @embedFile("frozen/scrollviewer.h.txt");
    if (std.mem.eql(u8, name, "accordion")) return @embedFile("frozen/accordion.h.txt");
    if (std.mem.eql(u8, name, "treeview")) return @embedFile("frozen/treeview.h.txt");
    if (std.mem.eql(u8, name, "list")) return @embedFile("frozen/list.h.txt");
    if (std.mem.eql(u8, name, "tableview")) return @embedFile("frozen/tableview.h.txt");
    if (std.mem.eql(u8, name, "breadcrumb")) return @embedFile("frozen/breadcrumb.h.txt");
    if (std.mem.eql(u8, name, "contextmenu")) return @embedFile("frozen/contextmenu.h.txt");
    unreachable;
}

/// `PRISM_KEYCODE_FOO` for `Key.foo`: upper-cased. The names are the `key` of `prism_tree_key_edge` and the
/// `keycode` of `PRISM_CHORD` (the keystroke wire form of `prism_tree_key`).
fn upperSnake(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    return std.ascii.allocUpperString(alloc, name);
}

/// The physical-key vocabulary, generated from `prism.Key`/`KeyAction`/`Mods` so the header cannot drift
/// from the library (c-abi.md §9e): `enum prism_key`, `enum prism_key_action`, `PRISM_MOD_*`.
fn emitHeaderKeys(alloc: std.mem.Allocator, buf: *Buf) !void {
    try raw(alloc, buf,
        \\/* ── physical keys (c-abi.md §9e, ABI minor 3) -- GENERATED from prism.Key; ordinals are append-only ─── */
        \\/* prism_tree_key_edge's `key`, and the `keycode` of PRISM_CHORD (a keystroke, prism_tree_key). Names the key by its US-layout legend (the W3C UI Events `code` set), never
        \\ * the character it types. An ordinal outside this set is PRISM_ERR_ARG. */
        \\enum prism_key {
        \\
    );
    inline for (@typeInfo(prism.Key).@"enum".field_names, @typeInfo(prism.Key).@"enum".field_values) |fname, fvalue| {
        try w(alloc, buf, "    PRISM_KEYCODE_{s} = {d},\n", .{ try upperSnake(alloc, fname), fvalue });
    }
    try raw(alloc, buf, "};\n/* prism_tree_key_edge's `action`. */\nenum prism_key_action {\n");
    inline for (@typeInfo(prism.KeyAction).@"enum".field_names, @typeInfo(prism.KeyAction).@"enum".field_values) |fname, fvalue| {
        try w(alloc, buf, "    PRISM_KEY_ACTION_{s} = {d},\n", .{ try upperSnake(alloc, fname), fvalue });
    }
    try raw(alloc, buf, "};\n/* prism_tree_key_edge's `mods`: a bit set; any other bit is PRISM_ERR_ARG. */\n");
    comptime var bit: u8 = 0;
    inline for (@typeInfo(prism.Mods).@"struct".field_names) |fname| {
        if (fname[0] == '_') continue;
        try w(alloc, buf, "#define PRISM_MOD_{s} 0x{X:0>2}u\n", .{ try upperSnake(alloc, fname), @as(u8, 1) << bit });
        bit += 1;
    }
    try raw(alloc, buf, "\n");
}

/// The pointer stream's vocabulary, generated from `prism.PointerKind`/`MouseButton`/`MouseButtons`/
/// `WheelUnit`/`PointerFlags` so the header cannot drift from the library (c-abi.md §9d).
fn emitHeaderPointer(alloc: std.mem.Allocator, buf: *Buf) !void {
    try raw(alloc, buf,
        \\/* ── the pointer stream (c-abi.md §9d, ABI minor 4) -- GENERATED from prism.PointerKind / MouseButton /
        \\ * WheelUnit / PointerFlags; ordinals and bits are append-only ─────────────────────────────────── */
        \\/* prism_tree_pointer_event's `kind`. `cancel` is a gesture taken away: held buttons are released. */
        \\enum prism_pointer_kind {
        \\
    );
    inline for (@typeInfo(prism.PointerKind).@"enum".field_names, @typeInfo(prism.PointerKind).@"enum".field_values) |fname, fvalue| {
        try w(alloc, buf, "    PRISM_POINTER_KIND_{s} = {d},\n", .{ try upperSnake(alloc, fname), fvalue });
    }
    try raw(alloc, buf, "};\n/* prism_tree_pointer_event's `button`: the one a down or up is for. */\nenum prism_pointer_button {\n");
    inline for (@typeInfo(prism.MouseButton).@"enum".field_names, @typeInfo(prism.MouseButton).@"enum".field_values) |fname, fvalue| {
        try w(alloc, buf, "    PRISM_POINTER_BUTTON_{s} = {d},\n", .{ try upperSnake(alloc, fname), fvalue });
    }
    try raw(alloc, buf, "};\n/* prism_tree_pointer_wheel's `unit`. line and page deltas are in 120ths of a unit; pixel is surface pixels. */\nenum prism_wheel_unit {\n");
    inline for (@typeInfo(prism.WheelUnit).@"enum".field_names, @typeInfo(prism.WheelUnit).@"enum".field_values) |fname, fvalue| {
        try w(alloc, buf, "    PRISM_WHEEL_UNIT_{s} = {d},\n", .{ try upperSnake(alloc, fname), fvalue });
    }
    try raw(alloc, buf, "};\n/* prism_tree_pointer_event's `buttons`: the mask held AFTER the event; any other bit is PRISM_ERR_ARG. */\n");
    comptime var bit: u8 = 0;
    inline for (@typeInfo(prism.MouseButtons).@"struct".field_names) |fname| {
        if (fname[0] == '_') continue;
        try w(alloc, buf, "#define PRISM_BUTTONS_{s} 0x{X:0>2}u\n", .{ try upperSnake(alloc, fname), @as(u8, 1) << bit });
        bit += 1;
    }
    try raw(alloc, buf, "/* prism_tree_pointer_event's `*out_flags` bits. */\n");
    comptime var fbit: u5 = 0;
    inline for (@typeInfo(prism.PointerFlags).@"struct".field_names) |fname| {
        if (fname[0] == '_') continue;
        try w(alloc, buf, "#define PRISM_POINTER_{s} 0x{X:0>2}u\n", .{ try upperSnake(alloc, fname), @as(u32, 1) << fbit });
        fbit += 1;
    }
    try raw(alloc, buf, "\n");
}

pub fn writeHeader(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try raw(alloc, &buf, @embedFile("frozen/header_preamble.h.txt"));
    {
        var descs: [MAX_DESCS]DescRef = undefined;
        const n = collectDescs(&descs);
        if (n > 0) {
            try raw(alloc, &buf, "/* ── descriptor mirrors (items_struct / items_track, ABI minor 3) ───────────────────────────────── */\n");
            for (descs[0..n]) |d| try emitHeaderDescStruct(alloc, &buf, d);
        }
    }
    var wrote_new_banner = false;
    inline for (specs) |s| {
        if (!s.frozen and !wrote_new_banner) {
            try raw(alloc, &buf, "/* ── controls — new (mechanical, ABI minor 1) ──────────────────────────────────────────────────────── */\n");
            wrote_new_banner = true;
        }
        try emitHeaderProto(alloc, &buf, s);
    }
    try emitHeaderKeys(alloc, &buf);
    try emitHeaderPointer(alloc, &buf);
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
        .usize => "nuint",
        else => unreachable,
    };
}

/// Escape a C# reserved keyword as a verbatim identifier (`@checked`) — `spec.zig`'s ctor-arg names are
/// chosen to read well as Zig parameter names (`checkbox`'s `checked` matches `Checkbox.init`'s own
/// parameter), which happens to collide with a handful of C# keywords when echoed verbatim as a P/Invoke
/// parameter name.
fn csIdent(name: []const u8) []const u8 {
    inline for (.{
        "checked", "unchecked", "event",  "string", "this", "base",
        "class",   "object",    "params", "ref",    "out",  "in",
        "is",      "as",        "new",    "null",   "true", "false",
        "default", "void",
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
    if (std.mem.eql(u8, name, "textinput")) return @embedFile("frozen/textinput.cs.txt");
    if (std.mem.eql(u8, name, "textarea")) return @embedFile("frozen/textarea.cs.txt");
    if (std.mem.eql(u8, name, "console")) return @embedFile("frozen/console.cs.txt");
    if (std.mem.eql(u8, name, "repl")) return @embedFile("frozen/repl.cs.txt");
    if (std.mem.eql(u8, name, "radiobutton")) return @embedFile("frozen/radiobutton.cs.txt");
    if (std.mem.eql(u8, name, "remotepane")) return @embedFile("frozen/remotepane.cs.txt");
    if (std.mem.eql(u8, name, "scrollviewer")) return @embedFile("frozen/scrollviewer.cs.txt");
    if (std.mem.eql(u8, name, "accordion")) return @embedFile("frozen/accordion.cs.txt");
    if (std.mem.eql(u8, name, "treeview")) return @embedFile("frozen/treeview.cs.txt");
    if (std.mem.eql(u8, name, "list")) return @embedFile("frozen/list.cs.txt");
    if (std.mem.eql(u8, name, "tableview")) return @embedFile("frozen/tableview.cs.txt");
    if (std.mem.eql(u8, name, "breadcrumb")) return @embedFile("frozen/breadcrumb.cs.txt");
    if (std.mem.eql(u8, name, "contextmenu")) return @embedFile("frozen/contextmenu.cs.txt");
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
            .str => if (hasMultipleStrArgs(s.ctor))
                try w(alloc, buf, ", byte* {s}Ptr, nuint {s}Len", .{ csIdent(a.name), csIdent(a.name) })
            else
                try raw(alloc, buf, ", byte* ptr, nuint len"),
            .child, .child_opt => try w(alloc, buf, ", nint {s}", .{csIdent(a.name)}),
            .children => try w(alloc, buf, ", nint* {s}, nuint n", .{csIdent(a.name)}),
            .items_str => try w(alloc, buf, ", byte** {s}Ptrs, nuint* {s}Lens, nuint {s}N", .{ csIdent(a.name), csIdent(a.name), csIdent(a.name) }),
            .items_struct => try w(alloc, buf, ", Prism{s}* {s}, nuint {s}N", .{ a.desc_name.?, csIdent(a.name), csIdent(a.name) }),
            .items_track => try w(alloc, buf, ", PrismGridTrack* {s}, nuint {s}N", .{ csIdent(a.name), csIdent(a.name) }),
            .signal => try w(alloc, buf, ", nint {s}", .{csIdent(a.name)}),
            .caps => try w(alloc, buf, ", ushort* {s}, nuint {s}N", .{ csIdent(a.name), csIdent(a.name) }),
            else => try w(alloc, buf, ", {s} {s}", .{ cSharpArgType(a.kind), csIdent(a.name) }),
        }
    }
    try raw(alloc, buf, ");\n\n");
    for (s.setters) |st| {
        const cs_ty = switch (st.kind) {
            .f32 => "float",
            .u32_as_usize => "uint",
            .color, .flag => "byte",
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

/// PRISM_ABI_MINOR as the header preamble defines it (`#define PRISM_ABI_MINOR <n>u`), so the C#
/// binding's required-minor constant comes from the same line the header ships.
fn headerAbiMinor() ![]const u8 {
    const pre = @embedFile("frozen/header_preamble.h.txt");
    const key = "#define PRISM_ABI_MINOR ";
    const at = std.mem.find(u8, pre, key) orelse return error.NoAbiMinorDefine;
    var p = at + key.len;
    while (p < pre.len and std.ascii.isDigit(pre[p])) p += 1;
    return pre[at + key.len .. p];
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
        \\    /// <summary>prism_c.h's PRISM_ABI_MINOR — the minor this binding's declarations were generated
        \\    /// against. A native library reporting a lower minor lacks exports this file binds, so
        \\    /// EnsureLoaded rejects it (c-abi.md §10a).</summary>
        \\
    );
    try w(alloc, &buf, "    public const uint AbiMinor = {s}u;\n\n", .{try headerAbiMinor()});
    inline for (specs) |s| try emitNativeMethodsDecl(alloc, &buf, s);
    try raw(alloc, &buf, "}\n\n");
    {
        var descs: [MAX_DESCS]DescRef = undefined;
        const n = collectDescs(&descs);
        if (n > 0) {
            try raw(alloc, &buf,
                \\/// <summary>GENERATED (c-abi.md §12) descriptor mirrors for `items_struct`/`items_track` ctor
                \\/// args — one `[StructLayout(Sequential)]` struct per unique `desc_name`, blittable field for
                \\/// field with the header's `Prism<name>` typedef. Top-level (not nested in `NativeMethods`)
                \\/// so a wrapper class's own `Prism.Controls` namespace can reference `Prism.Native.Prism<name>`
                \\/// directly, same as every other native-layer type.</summary>
                \\
            );
            for (descs[0..n]) |d| try emitCsDescStruct(alloc, &buf, d);
        }
    }
    return buf.toOwnedSlice(alloc);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── per-control C# wrapper classes (BUG-F, 01M1T2JKAH) ────────────────────────────────────────────────
// `bindings/csharp/Prism/Generated/Controls/<Name>.cs` — one file per spec entry, the 5th cabi-check
// artifact (a whole DIRECTORY, diffed file-by-file in `main`'s check mode below). A mechanical entry is
// derived here from ctor/setters/binds/callbacks exactly like generated.zig/prism_c.h; a FROZEN entry
// splices a stored verbatim template (tools/frozen/<name>.ctrl.cs.txt) exactly like its Zig/header
// halves. Four controls (Tag/PropertyGrid/CompletionPopup/StatusBar) are mechanical in spec.zig but ALSO
// carry a hand export beside their mechanical entry (Image.set/clearPixels, 01M8QEP4D; Tag.initClosable; PropertyGrid.selected/on_commit;
// CompletionPopup.on_accept; StatusBar.initWidths — spec.zig's module doc comment): for these the
// generated file is `partial` and a hand-written `bindings/csharp/Prism/Controls/<Name>.Extra.cs`
// (OUTSIDE Generated/, so cabi-check never sees it) supplies the hand half — symmetric with cabi.zig's
// own "hand export beside the mechanical entry" pattern.
//
// Local-variable names inside an emitted Create() are ALWAYS `<argName><Suffix>` — a fully mechanical,
// collision-free rule traded deliberately for exact byte-parity with the old hand-written files (an
// internal, never-externally-visible naming choice; the PUBLIC surface — ctor/property/method/event
// names — instead follows the deterministic rules documented per-emitter below, matching the old
// hand-written names wherever they were already consistent and renaming only where they were not
// — see BUG-F's closing report for the exact rename list).
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

const HYBRID_CONTROLS = [_][]const u8{ "tag", "propertygrid", "completionpopup", "statusbar", "image" };
fn isHybridControl(name: []const u8) bool {
    for (HYBRID_CONTROLS) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}
comptime {
    // R6 (01M1TAHM6C): this list was four bare string literals with nothing tying it back to
    // `spec.zig` -- a typo or a stale name after a rename would silently make `isHybridControl` return
    // false for a control that DOES carry a hand export (or true for one that doesn't), and nothing
    // would catch it until a `.Extra.cs` file failed to compile or didn't exist. Assert every name is a
    // real spec entry.
    for (HYBRID_CONTROLS) |n| {
        var found = false;
        for (specs) |s| {
            if (std.mem.eql(u8, s.name, n)) found = true;
        }
        if (!found) @compileError("HYBRID_CONTROLS names a control not in spec.zig's specs: " ++ n);
    }
}

fn csClassName(comptime T: type) []const u8 {
    const tn = @typeName(T);
    return tn[std.mem.findLast(u8, tn, ".").? + 1 ..];
}

fn csPascalFromSnake(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    var cap_next = true;
    for (s) |c| {
        if (c == '_') {
            cap_next = true;
            continue;
        }
        if (cap_next) {
            try out.append(alloc, std.ascii.toUpper(c));
            cap_next = false;
        } else {
            try out.append(alloc, c);
        }
    }
    return out.toOwnedSlice(alloc);
}
fn csCamelFromSnake(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const p = try csPascalFromSnake(alloc, s);
    if (p.len > 0) p[0] = std.ascii.toLower(p[0]);
    return p;
}

/// `CtorArg.enum_name`/`Callback.enum_name` ("prism.X") -> the C# enum TYPE that already exists in
/// Enums.cs. Almost always a bare suffix strip; ScrollBar's own `prism.ScrollBarOrientation` is the one
/// exception — its tag set (Horizontal/Vertical) is identical to `prism.Orientation`'s, so Enums.cs never
/// grew a second C# type for it (no ScrollBarOrientation type exists there) — the wrapper reuses the
/// shared `Orientation`.
fn csEnumType(enum_name: []const u8) []const u8 {
    const prefix = "prism.";
    const bare = if (std.mem.startsWith(u8, enum_name, prefix)) enum_name[prefix.len..] else enum_name;
    if (std.mem.eql(u8, bare, "ScrollBarOrientation")) return "Orientation";
    return bare;
}
fn csSignalType(k: spec.BindKind) []const u8 {
    return switch (k) {
        .str => "StringSignal",
        .u8 => "ByteSignal",
        .u32 => "UIntSignal",
        .f32 => "FloatSignal",
    };
}

fn ctorNeedsUnsafe(ctor: []const spec.CtorArg) bool {
    for (ctor) |a| {
        switch (a.kind) {
            .str, .children, .items_str, .items_struct, .items_track, .caps => return true,
            else => {},
        }
    }
    return false;
}
fn hasSignalCtorArg(ctor: []const spec.CtorArg) bool {
    for (ctor) |a| {
        if (a.kind == .signal) return true;
    }
    return false;
}
fn descHasStrField(a: spec.CtorArg) bool {
    for (a.desc_fields) |f| {
        if (f.kind == .str) return true;
    }
    return false;
}
fn ctorNeedsGcHandles(ctor: []const spec.CtorArg) bool {
    for (ctor) |a| {
        switch (a.kind) {
            .items_str => return true,
            .items_struct => if (descHasStrField(a)) return true,
            else => {},
        }
    }
    return false;
}
fn ctorNeedsSystemText(ctor: []const spec.CtorArg) bool {
    for (ctor) |a| {
        if (a.kind == .str) return true;
    }
    return false;
}

/// A descriptor field's PUBLIC (wrapper-facing) C# type — distinct from `descCsFieldType` (the blittable
/// native-mirror type in NativeMethods.Generated.cs): a `str` field is a real `string`, a `child` field is
/// a real `Control`, a `u8_enum` field is the real enum type — never a raw byte/pointer.
fn wrapperDescFieldCsType(f: spec.DescField) []const u8 {
    return switch (f.kind) {
        .str => "string",
        .u8 => "byte",
        .u16 => "ushort",
        .u32 => "uint",
        .f32 => "float",
        .u8_enum => csEnumType(f.enum_name.?),
        .child => "Control",
        // Only TableView's per-cell `invoke_caps` uses `.caps` today and TableView is FROZEN, so its
        // wrapper/marshalling is hand-written in tools/frozen/tableview.ctrl.cs.txt and this mechanical
        // path never sees it. A future MECHANICAL control with a caps desc field needs the public type
        // here AND the per-element pinning in `emitCsCtorAndCreate`'s items_struct branch -- panic loud
        // at generate time rather than emit half a marshaller (the `no test literal` branch's precedent).
        .caps => std.debug.panic("wrapperDescFieldCsType: field '{s}' is `.caps` on a MECHANICAL control -- add the C# ushort[] pin path first", .{f.name}),
    };
}

/// The public descriptor record type for an `items_struct` ctor arg — `public readonly record struct
/// <desc_name>(<Field, ...>)`, one field per `desc_fields` entry in table order. A `u8_enum` field gets a
/// `= <Enum>.Default` default (RichTextRun's Fg/Bg — the ONLY current consumer; a future u8_enum desc
/// field inherits the same default for free, matching this file's one existing hand precedent exactly).
fn emitCsDescRecord(alloc: std.mem.Allocator, buf: *Buf, a: spec.CtorArg) !void {
    try w(alloc, buf, "public readonly record struct {s}(", .{a.desc_name.?});
    for (a.desc_fields, 0..) |f, i| {
        if (i != 0) try raw(alloc, buf, ", ");
        const pascal = try csPascalFromSnake(alloc, f.name);
        const ty = wrapperDescFieldCsType(f);
        if (f.kind == .u8_enum) {
            try w(alloc, buf, "{s} {s} = {s}.Default", .{ ty, pascal, ty });
        } else {
            try w(alloc, buf, "{s} {s}", .{ ty, pascal });
        }
    }
    try raw(alloc, buf, ");\n\n");
}

/// Grid's OWN `items_track` public surface (spec.zig: `.items_track` always hardcodes `GridTrack` — no
/// table-driven desc_fields exist for it, so this is a fixed block, not a per-arg derivation, mirroring
/// `emitCsDescStruct`'s own `is_track` special case).
const TRACK_RECORD =
    \\/// <summary>A `Grid` track's size — mirrors `prism.Track`'s `union(enum){ fixed: u16, auto,
    \\/// star: u16 }`. A tagged union, not a plain field-list struct, so it converts to the wire's
    \\/// `PrismGridTrack{kind,v}` pair by hand (c-abi.md §12's `ArgKind.items_track`) rather than through
    \\/// the generic per-field `items_struct` copy every other descriptor here uses.</summary>
    \\public abstract record Track
    \\{
    \\    public sealed record FixedTrack(ushort Value) : Track;
    \\    public sealed record AutoTrack : Track;
    \\    public sealed record StarTrack(ushort Value) : Track;
    \\
    \\    public static Track Fixed(ushort value) => new FixedTrack(value);
    \\    public static readonly Track Auto = new AutoTrack();
    \\    public static Track Star(ushort weight) => new StarTrack(weight);
    \\
    \\    internal PrismGridTrack ToNative() => this switch
    \\    {
    \\        FixedTrack f => new PrismGridTrack { kind = 0, v = f.Value },
    \\        AutoTrack => new PrismGridTrack { kind = 1, v = 0 },
    \\        StarTrack s => new PrismGridTrack { kind = 2, v = s.Value },
    \\        _ => throw new ArgumentOutOfRangeException(nameof(Track), this, "unreachable Track variant"),
    \\    };
    \\}
    \\
    \\
;

fn csCtorArgType(alloc: std.mem.Allocator, a: spec.CtorArg, is_last: bool) ![]const u8 {
    return switch (a.kind) {
        .u8 => "byte",
        .u16 => "ushort",
        .u32, .u32_as_usize => "uint",
        .f32 => "float",
        .u8_enum => csEnumType(a.enum_name.?),
        .str => "string",
        .child => "Control",
        .child_opt => "Control?",
        .children => if (is_last) @as([]const u8, "params Control[]") else @as([]const u8, "Control[]"),
        .items_str => "string[]",
        .items_struct => try alloc.print("{s}[]", .{a.desc_name.?}),
        .items_track => "Track[]",
        .usize => "nuint",
        .signal => csSignalType(a.signal_kind.?),
        .caps => "ushort[]",
    };
}

/// Emits BOTH the public ctor (a thin `: base(tree, Create(tree, ...))` forwarder) and the private static
/// `Create` factory that does the real marshalling — mirroring `emitZigCtor`'s own three-pass shape
/// (validate arrays non-null, build native args, make the call), but in C# marshalling idiom: a plain
/// `.str` arg widens to Encoding.GetBytes + a `fixed` pointer; `.children`/`.items_str`/`.items_struct`/
/// `.items_track` each build a native-shaped array then `fixed` it; any arg needing per-element UTF-8
/// pinning (`.items_str`, or an `.items_struct` with a `.str` field) additionally wraps the whole body in
/// a `List<GCHandle>` + `try/finally DescMarshal.FreeAll` (DescMarshal.cs's own documented contract).
fn emitCsCtorAndCreate(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, class_name: []const u8) !void {
    const needs_unsafe = ctorNeedsUnsafe(s.ctor);
    const needs_gc = ctorNeedsGcHandles(s.ctor);
    const unsafe_kw: []const u8 = if (needs_unsafe) "unsafe " else "";
    const lead: []const u8 = if (s.ctor.len > 0) ", " else "";

    var params = Buf.empty;
    defer params.deinit(alloc);
    var arg_names = std.ArrayList([]const u8).empty;
    defer arg_names.deinit(alloc);
    for (s.ctor, 0..) |a, i| {
        const camel = try csCamelFromSnake(alloc, a.name);
        try arg_names.append(alloc, camel);
        if (i != 0) try raw(alloc, &params, ", ");
        const ty = try csCtorArgType(alloc, a, i == s.ctor.len - 1);
        try w(alloc, &params, "{s} {s}", .{ ty, camel });
    }
    var arg_list = Buf.empty;
    defer arg_list.deinit(alloc);
    for (arg_names.items, 0..) |n, i| {
        if (i != 0) try raw(alloc, &arg_list, ", ");
        try raw(alloc, &arg_list, n);
    }

    try w(alloc, buf, "    public {s}{s}(PrismTree tree{s}{s}) : base(tree, Create(tree{s}{s}))\n    {{\n    }}\n\n", .{
        unsafe_kw, class_name, lead, params.items, lead, arg_list.items,
    });

    try w(alloc, buf, "    private static {s}nint Create(PrismTree tree{s}{s})\n    {{\n", .{ unsafe_kw, lead, params.items });
    try raw(alloc, buf, "        tree.CheckThread();\n");

    var pre = Buf.empty; // .str preps -- always BEFORE any try/handles block
    defer pre.deinit(alloc);
    var body = Buf.empty; // every other kind's prep, in ctor order
    defer body.deinit(alloc);
    var fixed_clauses = std.ArrayList([]const u8).empty;
    defer fixed_clauses.deinit(alloc);
    var call_args = Buf.empty;
    defer call_args.deinit(alloc);

    for (s.ctor, 0..) |a, i| {
        const camel = arg_names.items[i];
        if (i != 0) try raw(alloc, &call_args, ", ");
        switch (a.kind) {
            .usize => try w(alloc, &call_args, "{s}", .{camel}),
            .signal => {
                try w(alloc, &pre, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                // Managed twin of the native same-tree check (BUG-1, 01M1TAHM6C) -- a clear
                // ArgumentException here beats an opaque PrismException from the native ctor-time refusal.
                try w(alloc, &pre, "        if (!ReferenceEquals({s}.Tree, tree)) throw new ArgumentException(\"{s} belongs to a different PrismTree\", nameof({s}));\n", .{ camel, camel, camel });
                try w(alloc, &call_args, "{s}.Handle", .{camel});
            },
            .caps => {
                try w(alloc, &body, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                try fixed_clauses.append(alloc, try alloc.print("        fixed (ushort* {s}Ptr = {s})\n", .{ camel, camel }));
                try w(alloc, &call_args, "{s}Ptr, (nuint){s}.Length", .{ camel, camel });
            },
            .u8, .u16, .u32, .u32_as_usize, .f32 => try w(alloc, &call_args, "{s}", .{camel}),
            .u8_enum => try w(alloc, &call_args, "(byte){s}", .{camel}),
            .str => {
                try w(alloc, &pre, "        var {s}Bytes = Encoding.UTF8.GetBytes({s});\n", .{ camel, camel });
                try fixed_clauses.append(alloc, try alloc.print("        fixed (byte* {s}Ptr = {s}Bytes)\n", .{ camel, camel }));
                try w(alloc, &call_args, "{s}Ptr, (nuint){s}Bytes.Length", .{ camel, camel });
            },
            .child => {
                try w(alloc, &pre, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                try w(alloc, &call_args, "{s}.Handle", .{camel});
            },
            .child_opt => try w(alloc, &call_args, "{s}?.Handle ?? 0", .{camel}),
            .children => {
                try w(alloc, &body, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                try w(
                    alloc,
                    &body,
                    "        var {s}Handles = new nint[{s}.Length];\n        for (int i = 0; i < {s}.Length; i++)\n        {{\n            {s}Handles[i] = {s}[i].Handle;\n        }}\n",
                    .{ camel, camel, camel, camel, camel },
                );
                try fixed_clauses.append(alloc, try alloc.print("        fixed (nint* {s}Ptr = {s}Handles)\n", .{ camel, camel }));
                try w(alloc, &call_args, "{s}Ptr, (nuint){s}Handles.Length", .{ camel, camel });
            },
            .items_str => {
                try w(alloc, &body, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                try w(
                    alloc,
                    &body,
                    "        var {s}Ptrs = new byte*[{s}.Length];\n        var {s}Lens = new nuint[{s}.Length];\n        for (int i = 0; i < {s}.Length; i++)\n        {{\n            DescMarshal.PinUtf8({s}[i], handles, out {s}Ptrs[i], out {s}Lens[i]);\n        }}\n",
                    .{ camel, camel, camel, camel, camel, camel, camel, camel },
                );
                try fixed_clauses.append(alloc, try alloc.print("        fixed (byte** {s}PtrsPtr = {s}Ptrs)\n", .{ camel, camel }));
                try fixed_clauses.append(alloc, try alloc.print("        fixed (nuint* {s}LensPtr = {s}Lens)\n", .{ camel, camel }));
                try w(alloc, &call_args, "{s}PtrsPtr, {s}LensPtr, (nuint){s}.Length", .{ camel, camel, camel });
            },
            .items_struct => {
                try w(alloc, &body, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                try w(alloc, &body, "        var {s}Descs = new Prism{s}[{s}.Length];\n        for (int i = 0; i < {s}.Length; i++)\n        {{\n", .{ camel, a.desc_name.?, camel, camel });
                for (a.desc_fields) |f| {
                    if (f.kind == .str) {
                        const fpascal = try csPascalFromSnake(alloc, f.name);
                        const fcamel = try csCamelFromSnake(alloc, f.name);
                        try w(alloc, &body, "            DescMarshal.PinUtf8({s}[i].{s}, handles, out var {s}Ptr, out var {s}Len);\n", .{ camel, fpascal, fcamel, fcamel });
                    }
                }
                try w(alloc, &body, "            {s}Descs[i] = new Prism{s}\n            {{\n", .{ camel, a.desc_name.? });
                for (a.desc_fields) |f| {
                    const fpascal = try csPascalFromSnake(alloc, f.name);
                    switch (f.kind) {
                        .str => {
                            const fcamel = try csCamelFromSnake(alloc, f.name);
                            try w(alloc, &body, "                {s}_ptr = {s}Ptr,\n                {s}_len = {s}Len,\n", .{ f.name, fcamel, f.name, fcamel });
                        },
                        .child => try w(alloc, &body, "                {s} = {s}[i].{s}.Handle,\n", .{ f.name, camel, fpascal }),
                        .u8_enum => try w(alloc, &body, "                {s} = (byte){s}[i].{s},\n", .{ f.name, camel, fpascal }),
                        .u8, .u16, .u32, .f32 => try w(alloc, &body, "                {s} = {s}[i].{s},\n", .{ f.name, camel, fpascal }),
                        // See `wrapperDescFieldCsType`'s `.caps` arm: frozen-only today, and a mechanical
                        // consumer must land the pin path before this emitter can write one.
                        .caps => std.debug.panic("emitCsCtorAndCreate: desc field '{s}' is `.caps` on a MECHANICAL control -- add the C# ushort[] pin path first", .{f.name}),
                    }
                }
                try raw(alloc, &body, "            };\n        }\n");
                try fixed_clauses.append(alloc, try alloc.print("        fixed (Prism{s}* {s}DescsPtr = {s}Descs)\n", .{ a.desc_name.?, camel, camel }));
                try w(alloc, &call_args, "{s}DescsPtr, (nuint){s}.Length", .{ camel, camel });
            },
            .items_track => {
                try w(alloc, &body, "        ArgumentNullException.ThrowIfNull({s});\n", .{camel});
                try w(
                    alloc,
                    &body,
                    "        var {s}Descs = new PrismGridTrack[{s}.Length];\n        for (int i = 0; i < {s}.Length; i++)\n        {{\n            {s}Descs[i] = {s}[i].ToNative();\n        }}\n",
                    .{ camel, camel, camel, camel, camel },
                );
                try fixed_clauses.append(alloc, try alloc.print("        fixed (PrismGridTrack* {s}DescsPtr = {s}Descs)\n", .{ camel, camel }));
                try w(alloc, &call_args, "{s}DescsPtr, (nuint){s}.Length", .{ camel, camel });
            },
        }
    }

    // BUG-A (01M1T2JKAH)'s own managed-side twin: a `parallel_to` ctor arg (Grid's `placement` vs
    // `children`) gets a MANAGED length check too, so a mismatch fails fast with a real `ArgumentException`
    // (naming the real bad argument) instead of only surfacing as a native round-trip's `PrismException`.
    // Appended to `body` (not `pre`), so it runs AFTER every array's own ArgumentNullException.ThrowIfNull
    // above (both referenced arrays are guaranteed non-null by the time `.Length` is read here) and still
    // before the native call.
    for (s.ctor, 0..) |a, i| {
        if (a.parallel_to) |other_name| {
            const this_camel = arg_names.items[i];
            var other_camel: []const u8 = this_camel;
            for (s.ctor, 0..) |a2, j| {
                if (std.mem.eql(u8, a2.name, other_name)) {
                    other_camel = arg_names.items[j];
                    break;
                }
            }
            try w(alloc, &body, "        if ({s}.Length != {s}.Length) throw new ArgumentException(\"{s} and {s} must have the same length\", nameof({s}));\n", .{
                this_camel, other_camel, this_camel, other_camel, this_camel,
            });
        }
    }

    try raw(alloc, buf, pre.items);
    if (needs_gc) {
        try raw(alloc, buf,
            \\        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
            \\        try
            \\        {
            \\
        );
    }
    try raw(alloc, buf, body.items);
    for (fixed_clauses.items) |fc| try raw(alloc, buf, fc);
    if (fixed_clauses.items.len > 0) try raw(alloc, buf, "        {\n    ");
    try w(alloc, buf, "        return PrismTree.CheckHandle(tree, NativeMethods.prism_{s}_new(tree.Handle{s}{s}), nameof(NativeMethods.prism_{s}_new));\n", .{
        s.name, lead, call_args.items, s.name,
    });
    if (fixed_clauses.items.len > 0) try raw(alloc, buf, "        }\n");
    if (needs_gc) {
        try raw(alloc, buf,
            \\        }
            \\        finally
            \\        {
            \\            DescMarshal.FreeAll(handles);
            \\        }
            \\
        );
    }
    try raw(alloc, buf, "    }\n\n");
}

/// The native call of a setter, as C# statements at `indent`. A control with a callback can fire it from
/// inside the setter (Slider.Value = 7 -> on_change), where an exception the handler threw is parked on
/// the tree; the setter rethrows it BEFORE the status check, same as Checkbox.Checked (c-abi.md §4), or
/// the NEXT unrelated call would surface it.
fn emitCsSetterCall(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, indent: []const u8, call: []const u8) !void {
    if (s.callbacks.len > 0) {
        try w(alloc, buf, "{s}int status = {s};\n{s}Tree.RethrowIfParked();\n{s}PrismException.ThrowIfError(status);\n", .{ indent, call, indent, indent });
    } else {
        try w(alloc, buf, "{s}PrismException.ThrowIfError({s});\n", .{ indent, call });
    }
}

fn emitCsSetter(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, st: spec.Setter) !void {
    const pascal = try csPascalFromSnake(alloc, st.suffix);
    switch (st.kind) {
        .child_opt => {
            const camel = try csCamelFromSnake(alloc, st.suffix);
            try w(alloc, buf, "    public void Set{s}(Control? {s})\n    {{\n        Tree.CheckThread();\n", .{ pascal, camel });
            try emitCsSetterCall(alloc, buf, s, "        ", try alloc.print("NativeMethods.prism_{s}_set_{s}(Handle, {s}?.Handle ?? 0)", .{ s.name, st.suffix, camel }));
            try raw(alloc, buf, "    }\n\n");
        },
        .flag => {
            try w(alloc, buf, "    public bool {s}\n    {{\n        set\n        {{\n            Tree.CheckThread();\n", .{pascal});
            try emitCsSetterCall(alloc, buf, s, "            ", try alloc.print("NativeMethods.prism_{s}_set_{s}(Handle, value ? (byte)1 : (byte)0)", .{ s.name, st.suffix }));
            try raw(alloc, buf, "        }\n    }\n\n");
        },
        .f32, .u32_as_usize, .color => {
            const ty: []const u8 = switch (st.kind) {
                .f32 => "float",
                .u32_as_usize => "uint",
                .color => "byte",
                .child_opt, .flag => unreachable,
            };
            try w(alloc, buf, "    public {s} {s}\n    {{\n        set\n        {{\n            Tree.CheckThread();\n", .{ ty, pascal });
            try emitCsSetterCall(alloc, buf, s, "            ", try alloc.print("NativeMethods.prism_{s}_set_{s}(Handle, value)", .{ s.name, st.suffix }));
            try raw(alloc, buf, "        }\n    }\n\n");
        },
    }
}

/// Bind/Unbind are ALWAYS named `Bind<PascalSuffix>`/`Unbind<PascalSuffix>` — a uniform rule chosen over
/// the old hand files' inconsistent mix (some matched a same-named setter and dropped the suffix, e.g.
/// plain `Bind`/`Unbind`; others kept it; Pagination/Stepper even used the suffix on Bind but not Unbind).
/// A uniform suffix is the only rule that also survives a MULTI-bind control unambiguously (TimePicker's
/// hour/minute both bind a ByteSignal — two same-typed `Bind(ByteSignal)` overloads would collide).
fn emitCsBind(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, b: spec.Bind) !void {
    const pascal = try csPascalFromSnake(alloc, b.suffix);
    const sig_ty = csSignalType(b.kind);
    const multi = s.binds.len > 1;
    const field: []const u8 = if (multi) try alloc.print("_bound{s}", .{pascal}) else "_bound";
    try w(alloc, buf,
        \\    public void Bind{s}({s} signal)
        \\    {{
        \\        Tree.CheckThread();
        \\        ArgumentNullException.ThrowIfNull(signal);
        \\        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        \\        // cross-tree signal here, with a clear message, rather than letting it reach the
        \\        // native PRISM_ERR_ARG as an opaque PrismException.
        \\        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        \\        PrismException.ThrowIfError(NativeMethods.prism_{s}_bind_{s}(Handle, signal.Handle));
        \\        {s} = signal;
        \\    }}
        \\
        \\    public void Unbind{s}()
        \\    {{
        \\        Tree.CheckThread();
        \\        PrismException.ThrowIfError(NativeMethods.prism_{s}_unbind_{s}(Handle));
        \\        {s} = null;
        \\    }}
        \\
        \\
    , .{ pascal, sig_ty, s.name, b.suffix, field, pascal, s.name, b.suffix, field });
}

fn cbEventName(alloc: std.mem.Allocator, suffix: []const u8) ![]const u8 {
    if (std.mem.eql(u8, suffix, "change")) return "Changed";
    return csPascalFromSnake(alloc, suffix);
}
fn cbIface(k: spec.CbKind) []const u8 {
    return switch (k) {
        .f32 => "IFloatChanged",
        .u32 => "IUInt32Changed",
        .u8_u8 => "IUInt8PairChanged",
        .u8_enum => "IColorChanged",
        .bool_u8 => std.debug.panic("cbIface: bool_u8 has no mechanical C# interface -- frozen-only shape (Button/Checkbox use RegisterActionSlot/BoolFn directly)", .{}),
    };
}
fn cbActionTypeParams(k: spec.CbKind) []const u8 {
    return switch (k) {
        .f32 => "float",
        .u32 => "uint",
        .u8_u8 => "byte, byte",
        .u8_enum => "Color",
        .bool_u8 => unreachable,
    };
}
fn cbRaiseParams(k: spec.CbKind) []const u8 {
    return switch (k) {
        .f32 => "float value",
        .u32 => "uint value",
        .u8_u8 => "byte a, byte b",
        .u8_enum => "Color value",
        .bool_u8 => unreachable,
    };
}
fn cbInvokeArgs(k: spec.CbKind) []const u8 {
    return switch (k) {
        .u8_u8 => "a, b",
        else => "value",
    };
}
fn cbTrampolineExpr(k: spec.CbKind) []const u8 {
    return switch (k) {
        .f32 => "Trampolines.Float32Fn",
        .u32 => "Trampolines.UInt32Fn",
        .u8_u8 => "Trampolines.UInt8PairFn",
        .u8_enum => "Trampolines.ColorFn",
        .bool_u8 => unreachable,
    };
}

fn emitCsCallback(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, cb: spec.Callback, class_name: []const u8) !void {
    const event_name = try cbEventName(alloc, cb.suffix);
    const params = cbActionTypeParams(cb.kind);
    try w(alloc, buf,
        \\    public event Action<{s}, {s}>? {s}
        \\    {{
        \\        add
        \\        {{
        \\            EnsureRegistered();
        \\            _changed += value;
        \\        }}
        \\        remove => _changed -= value;
        \\    }}
        \\
        \\    private unsafe void EnsureRegistered()
        \\    {{
        \\        if (_registered) return;
        \\        Tree.CheckThread();
        \\        PrismException.ThrowIfError(NativeMethods.prism_{s}_on_{s}(Handle, {s}));
        \\        _registered = true;
        \\    }}
        \\
        \\    void {s}.RaiseChanged({s}) => _changed?.Invoke(this, {s});
        \\
    , .{ class_name, params, event_name, s.name, cb.suffix, cbTrampolineExpr(cb.kind), cbIface(cb.kind), cbRaiseParams(cb.kind), cbInvokeArgs(cb.kind) });
}

fn frozenCtrlBody(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "textblock")) return @embedFile("frozen/textblock.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "button")) return @embedFile("frozen/button.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "checkbox")) return @embedFile("frozen/checkbox.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "stackpanel")) return @embedFile("frozen/stackpanel.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "border")) return @embedFile("frozen/border.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "textinput")) return @embedFile("frozen/textinput.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "textarea")) return @embedFile("frozen/textarea.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "console")) return @embedFile("frozen/console.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "repl")) return @embedFile("frozen/repl.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "radiobutton")) return @embedFile("frozen/radiobutton.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "remotepane")) return @embedFile("frozen/remotepane.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "scrollviewer")) return @embedFile("frozen/scrollviewer.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "accordion")) return @embedFile("frozen/accordion.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "treeview")) return @embedFile("frozen/treeview.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "list")) return @embedFile("frozen/list.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "tableview")) return @embedFile("frozen/tableview.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "breadcrumb")) return @embedFile("frozen/breadcrumb.ctrl.cs.txt");
    if (std.mem.eql(u8, name, "contextmenu")) return @embedFile("frozen/contextmenu.ctrl.cs.txt");
    unreachable;
}

fn writeCsControlFile(alloc: std.mem.Allocator, s: spec.ControlSpec) ![]u8 {
    var buf = Buf.empty;
    defer buf.deinit(alloc);

    if (s.frozen) {
        try raw(alloc, &buf, frozenCtrlBody(s.name));
        return buf.toOwnedSlice(alloc);
    }

    const class_name = csClassName(s.Type);
    const hybrid = isHybridControl(s.name);
    const needs_gc = ctorNeedsGcHandles(s.ctor);
    const needs_text = ctorNeedsSystemText(s.ctor);
    const needs_signals = s.binds.len > 0 or hasSignalCtorArg(s.ctor);

    if (needs_gc) try raw(alloc, &buf, "using System.Runtime.InteropServices;\n");
    if (needs_text) try raw(alloc, &buf, "using System.Text;\n");
    try raw(alloc, &buf, "using Prism.Native;\n");
    if (needs_signals) try raw(alloc, &buf, "using Prism.Signals;\n");
    try raw(alloc, &buf, "\nnamespace Prism.Controls;\n\n");

    // Descriptor mirror record types (items_struct/items_track), inline before the class -- matches the
    // existing hand convention (Page/PropertyRow/Run/GridPos each lived beside their one consuming
    // control). Renamed to the table's own `desc_name` throughout (Page -> TabPage, Run -> RichTextRun)
    // rather than the old files' shortened hand picks -- a documented mechanical rename (BUG-F).
    var emitted_track_record = false;
    for (s.ctor) |a| {
        if (a.kind == .items_struct) try emitCsDescRecord(alloc, &buf, a);
        if (a.kind == .items_track and !emitted_track_record) {
            try raw(alloc, &buf, TRACK_RECORD);
            emitted_track_record = true;
        }
    }

    try w(alloc, &buf, "// GENERATED (c-abi.md §12) from src/cabi/spec.zig's {s} entry.\n", .{s.name});
    if (hybrid) {
        try w(
            alloc,
            &buf,
            "// {s} also carries a HAND export beside this mechanical entry (spec.zig's module doc\n// comment) -- see bindings/csharp/Prism/Controls/{s}.Extra.cs for that half.\n",
            .{ class_name, class_name },
        );
    }

    var ifaces = Buf.empty;
    defer ifaces.deinit(alloc);
    if (s.callbacks.len > 0) try w(alloc, &ifaces, ", {s}", .{cbIface(s.callbacks[0].kind)});

    try w(alloc, &buf, "public sealed {s}class {s} : Control{s}\n{{\n", .{
        if (hybrid) @as([]const u8, "partial ") else @as([]const u8, ""), class_name, ifaces.items,
    });

    for (s.binds) |b| {
        const pascal = try csPascalFromSnake(alloc, b.suffix);
        const multi = s.binds.len > 1;
        const field: []const u8 = if (multi) try alloc.print("_bound{s}", .{pascal}) else "_bound";
        try w(alloc, &buf, "    private {s}? {s};\n", .{ csSignalType(b.kind), field });
    }
    if (s.callbacks.len > 0) {
        try w(alloc, &buf, "    private Action<{s}, {s}>? _changed;\n    private bool _registered;\n", .{ class_name, cbActionTypeParams(s.callbacks[0].kind) });
    }
    if (s.binds.len > 0 or s.callbacks.len > 0) try raw(alloc, &buf, "\n");

    for (s.binds) |b| {
        const pascal = try csPascalFromSnake(alloc, b.suffix);
        const multi = s.binds.len > 1;
        const field: []const u8 = if (multi) try alloc.print("_bound{s}", .{pascal}) else "_bound";
        const prop: []const u8 = if (multi) try alloc.print("Bound{s}Signal", .{pascal}) else "BoundSignal";
        try w(alloc, &buf, "    public {s}? {s} => {s};\n", .{ csSignalType(b.kind), prop, field });
    }
    if (s.binds.len > 0) try raw(alloc, &buf, "\n");

    try emitCsCtorAndCreate(alloc, &buf, s, class_name);
    for (s.setters) |st| try emitCsSetter(alloc, &buf, s, st);
    for (s.binds) |b| try emitCsBind(alloc, &buf, s, b);
    for (s.callbacks) |cb| try emitCsCallback(alloc, &buf, s, cb, class_name);

    try raw(alloc, &buf, "}\n");
    return buf.toOwnedSlice(alloc);
}

const ControlFile = struct { name: []const u8, content: []const u8 };

/// FROZEN entries can't trust `csClassName(s.Type)` (`@typeName`) for a FILE name the way mechanical
/// entries can: four of them (`textinput`/`textarea`/`console`/`repl`) are typed at their barrel-default
/// instantiation (`s.Type` is really e.g. `ConsoleTyped(64, 256, 256)`, a generic-function-instantiated
/// alias), so `@typeName` reveals the instantiation, not the friendly alias name the class inside the
/// template actually uses. This mirrors `frozenCtrlBody`'s own per-name dispatch.
fn frozenClassName(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "textblock")) return "TextBlock";
    if (std.mem.eql(u8, name, "button")) return "Button";
    if (std.mem.eql(u8, name, "checkbox")) return "Checkbox";
    if (std.mem.eql(u8, name, "stackpanel")) return "StackPanel";
    if (std.mem.eql(u8, name, "border")) return "Border";
    if (std.mem.eql(u8, name, "textinput")) return "TextInput";
    if (std.mem.eql(u8, name, "textarea")) return "TextArea";
    if (std.mem.eql(u8, name, "console")) return "Console";
    if (std.mem.eql(u8, name, "repl")) return "Repl";
    if (std.mem.eql(u8, name, "radiobutton")) return "RadioButton";
    if (std.mem.eql(u8, name, "remotepane")) return "RemotePane";
    if (std.mem.eql(u8, name, "scrollviewer")) return "ScrollViewer";
    if (std.mem.eql(u8, name, "accordion")) return "Accordion";
    if (std.mem.eql(u8, name, "treeview")) return "TreeView";
    if (std.mem.eql(u8, name, "list")) return "List";
    if (std.mem.eql(u8, name, "tableview")) return "TableView";
    if (std.mem.eql(u8, name, "breadcrumb")) return "Breadcrumb";
    if (std.mem.eql(u8, name, "contextmenu")) return "ContextMenu";
    unreachable;
}

/// `Prism.PrismKey` / `PrismKeyAction` / `PrismMods`, generated from the same `prism.Key`/`KeyAction`/
/// `Mods` the header's enums are (c-abi.md §9e), so the managed face cannot drift either.
fn writeCsKeys(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    try raw(alloc, &buf,
        \\namespace Prism;
        \\
        \\/// <summary>GENERATED (c-abi.md §9e) from prism.Key by tools/gen-cabi.zig — a PHYSICAL key by its US-layout
        \\/// legend (the W3C UI Events `code` set), never the character it types. Ordinals are append-only.</summary>
        \\public enum PrismKey : byte
        \\{
        \\
    );
    inline for (@typeInfo(prism.Key).@"enum".field_names, @typeInfo(prism.Key).@"enum".field_values) |fname, fvalue| {
        try w(alloc, &buf, "    {s} = {d},\n", .{ try csPascalFromSnake(alloc, fname), fvalue });
    }
    try raw(alloc, &buf, "}\n\n/// <summary>GENERATED. A key transition.</summary>\npublic enum PrismKeyAction : byte\n{\n");
    inline for (@typeInfo(prism.KeyAction).@"enum".field_names, @typeInfo(prism.KeyAction).@"enum".field_values) |fname, fvalue| {
        try w(alloc, &buf, "    {s} = {d},\n", .{ try csPascalFromSnake(alloc, fname), fvalue });
    }
    try raw(alloc, &buf, "}\n\n/// <summary>GENERATED. Modifier bits at a key edge.</summary>\n[Flags]\npublic enum PrismMods : byte\n{\n    None = 0,\n");
    comptime var bit: u8 = 0;
    inline for (@typeInfo(prism.Mods).@"struct".field_names) |fname| {
        if (fname[0] == '_') continue;
        try w(alloc, &buf, "    {s} = 0x{X:0>2},\n", .{ try csPascalFromSnake(alloc, fname), @as(u8, 1) << bit });
        bit += 1;
    }
    try raw(alloc, &buf, "}\n");
    return buf.toOwnedSlice(alloc);
}

/// `Prism.PrismPointerKind` / `PrismPointerButton` / `PrismWheelUnit` / `PrismButtons` / `PrismPointerFlags`,
/// generated from the same prism types the header's pointer enums are (c-abi.md §9d).
fn writeCsPointer(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    try raw(alloc, &buf,
        \\namespace Prism;
        \\
        \\/// <summary>GENERATED (c-abi.md §9d) from prism.PointerKind by tools/gen-cabi.zig. Cancel is a gesture taken
        \\/// away (a lost capture): held buttons are released. Ordinals are append-only.</summary>
        \\public enum PrismPointerKind : byte
        \\{
        \\
    );
    inline for (@typeInfo(prism.PointerKind).@"enum".field_names, @typeInfo(prism.PointerKind).@"enum".field_values) |fname, fvalue| {
        try w(alloc, &buf, "    {s} = {d},\n", .{ try csPascalFromSnake(alloc, fname), fvalue });
    }
    try raw(alloc, &buf, "}\n\n/// <summary>GENERATED. The button a pointer down or up is for.</summary>\npublic enum PrismPointerButton : byte\n{\n");
    inline for (@typeInfo(prism.MouseButton).@"enum".field_names, @typeInfo(prism.MouseButton).@"enum".field_values) |fname, fvalue| {
        try w(alloc, &buf, "    {s} = {d},\n", .{ try csPascalFromSnake(alloc, fname), fvalue });
    }
    try raw(alloc, &buf, "}\n\n/// <summary>GENERATED. A wheel delta's unit: Line and Page are in 120ths of a unit, Pixel in surface pixels.</summary>\npublic enum PrismWheelUnit : byte\n{\n");
    inline for (@typeInfo(prism.WheelUnit).@"enum".field_names, @typeInfo(prism.WheelUnit).@"enum".field_values) |fname, fvalue| {
        try w(alloc, &buf, "    {s} = {d},\n", .{ try csPascalFromSnake(alloc, fname), fvalue });
    }
    try raw(alloc, &buf, "}\n\n/// <summary>GENERATED. The mouse buttons held.</summary>\n[Flags]\npublic enum PrismButtons : byte\n{\n    None = 0,\n");
    comptime var bit: u8 = 0;
    inline for (@typeInfo(prism.MouseButtons).@"struct".field_names) |fname| {
        if (fname[0] == '_') continue;
        try w(alloc, &buf, "    {s} = 0x{X:0>2},\n", .{ try csPascalFromSnake(alloc, fname), @as(u8, 1) << bit });
        bit += 1;
    }
    try raw(alloc, &buf, "}\n\n/// <summary>GENERATED. What a pointer event answered.</summary>\n[Flags]\npublic enum PrismPointerFlags : uint\n{\n    None = 0,\n");
    comptime var fbit: u5 = 0;
    inline for (@typeInfo(prism.PointerFlags).@"struct".field_names) |fname| {
        if (fname[0] == '_') continue;
        try w(alloc, &buf, "    {s} = 0x{X:0>2},\n", .{ try csPascalFromSnake(alloc, fname), @as(u32, 1) << fbit });
        fbit += 1;
    }
    try raw(alloc, &buf, "}\n");
    return buf.toOwnedSlice(alloc);
}

fn writeCsControlFiles(alloc: std.mem.Allocator) ![]ControlFile {
    var out = std.ArrayList(ControlFile).empty;
    inline for (specs) |s| {
        const content = try writeCsControlFile(alloc, s);
        const class_name = if (s.frozen) frozenClassName(s.name) else csClassName(s.Type);
        const name = try alloc.print("{s}.cs", .{class_name});
        try out.append(alloc, .{ .name = name, .content = content });
    }
    try out.append(alloc, .{ .name = "PrismKey.cs", .content = try writeCsKeys(alloc) });
    try out.append(alloc, .{ .name = "PrismPointer.cs", .content = try writeCsPointer(alloc) });
    return out.toOwnedSlice(alloc);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── generated_test.zig — mechanical per-control tests (01M1ST89S, extended to FROZEN entries by
// 01M1TT63E) ───────────────────────────────────────────────────────────────────────────────────────
// Every non-frozen spec'd control gets: ctor non-NULL; a combined wrong-kind check over every typed
// export it has (setter/bind/callback — every one of those checks `node.kind` BEFORE touching its other
// args, so a placeholder 0/null value is safe for the kind check regardless of the arg's real type);
// each setter's round trip (no `get` export exists in the table's vocabulary, so the round trip is
// OBSERVED via layout + row_text before/after, the same seam the bind test below already uses — proves
// the value actually took effect, not just that the call returned PRISM_OK); each bind's
// bind-then-signal-set-repaints contract (painted=1, and the rendered row differs — or, for a control
// whose value only recolors, the accent readback plus semantic read-back `emitRenderedValueCheck` emits
// per spec.zig's `Observe` — the accent readback is what closes the "invalidated but not actually
// re-rendered" gap painted=1 leaves, since the semantic model reads are current without a paint); each
// callback registers cleanly and, when the SAME control also has a matching-kind setter, fires exactly
// once on a REAL value change (Enix's debugging.md §Diagnostic integrity: able to fail, not just able to
// return PRISM_OK). A callback with no matching setter (RadioButton's `on_change`, which fires from
// `select()` on key/invoke) gets the registration check plus the wrong-kind check only.
//
// A FROZEN control's export body is always a stored template (never derived here), but its `ctor`/
// `setters`/`binds`/`callbacks` describe that template's real exports exactly (01M1TT63E, 01M28HAJA), so
// it gets every test above, calling straight into the real hand-written export. The ctor test is also
// the proof the description is exact: it calls `prism_<name>_new` with one argument per `ctor` entry, so
// a row that disagrees with the template's signature fails to compile. Template-only exports no table
// row describes keep their hand coverage in `cabi_test.zig`.
//
// Ctor argument values are picked PURELY from (ArgKind, occurrence-within-this-control's-ctor) — never
// from the control's NAME — so a future spec entry (the sibling lane's ~17 more class-A controls, "the
// SAME shapes with different field names" per c-abi.md §12) gets a working generated test with no
// changes needed here. The occurrence-indexed sequences (f32: 0, 1, 0.1, 0.5; u32_as_usize: 5, 1) exist
// because today's table has two SAME-kind ctor args on one control each (Slider's min/max/step/value;
// Stepper's step_count/current) that need DISTINCT, ORDERED values — a single constant would construct
// a degenerate control (min==max, or a step index that can never move) and silently break the round-trip
// assertion below it.
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

fn setterArgTy(k: spec.SetterKind) []const u8 {
    return switch (k) {
        .f32 => "f32",
        .u32_as_usize => "u32",
        .color, .flag => "u8",
        .child_opt => "?*cabi.PrismControl",
    };
}
/// Placeholder value for the WRONG-KIND check only — every setter/bind/callback shim checks
/// `node.kind` before it does anything else with this argument, so its actual value never matters.
fn setterPlaceholder(k: spec.SetterKind) []const u8 {
    return switch (k) {
        .f32, .u32_as_usize, .color, .flag => "0",
        .child_opt => "null",
    };
}
/// The CHANGED value a round-trip test writes (distinct from every ctor-sequence value above, and
/// within every current control's own clamp range — c-abi.md §6/§12).
fn setterChangedLiteral(s: spec.ControlSpec, k: spec.SetterKind) []const u8 {
    return switch (k) {
        .f32 => f32ChangedLiteral(s),
        .u32_as_usize => "3",
        .color => "0", // TimePicker's setHour/setMinute use .color (01M1T2JKAH NIT: this comment was
        // stale) — a raw uint8_t write with no glyph-observable round trip; its own round-trip test
        // (emitSetterRoundTrip) degrades to the painted-only assertion, and its callback test still
        // fires for real (emitCallbackTest's `compatible` switch maps
        // `.u8_u8` callbacks to a `.color` setter)
        .flag => "1",
        .child_opt => unreachable, // child_opt supplies its OWN handle variable — see emitSetterRoundTrip
    };
}
/// The f32 a round-trip test writes. A control whose ctor carries a min/max RANGE (>= 2 f32 args —
/// Slider, NumericUpDown: the ctor sequence puts min=0, max=1, value=0.5) gets `0`, the range's floor:
/// it differs from the ctor value under EVERY rendering, including NumericUpDown's default
/// `decimals = 0`, where 0.5 and 0.9 both round to "1" and a 0.9 write is invisible (measured 2026-09-05
/// when the class-A and test-emitter lanes composed). A range-less control (ProgressBar, ScrollBar:
/// value starts at 0) gets `0.9`, which is visibly not 0.
fn f32ChangedLiteral(s: spec.ControlSpec) []const u8 {
    var n_f32: usize = 0;
    for (s.ctor) |a| {
        if (a.kind == .f32) n_f32 += 1;
    }
    return if (n_f32 >= 2) "0" else "0.9";
}
/// The VALUE parameter list of a test callback for `k` — one param for every single-value kind, two for
/// `u8_u8` (the TimePicker hour+minute shape). Names are `_` (the test counts firings, never reads them).
fn cbValueParams(k: spec.CbKind) []const u8 {
    return switch (k) {
        .bool_u8, .u8_enum => "_: u8",
        .u32 => "_: u32",
        .f32 => "_: f32",
        .u8_u8 => "_: u8, _: u8",
    };
}

/// Emit ctor-arg setup statements (child handles) + the ctor call itself, binding the result to
/// `var_name` via `.?` (a NULL ctor return panics the test loudly — the same "must be able to fail"
/// shape `cabi_test.zig`'s ported tests already use throughout).
/// Knobs for the NULL-with-count ctor tests (01M970B8B): `null_arg` replaces ctor arg `null_arg`'s pointer(s) with
/// NULL and its count with 5; with `null_field` also set, the arg is an `items_struct` and instead its element 0's
/// descriptor `.str` field `null_field` gets `(NULL, 5)`. `adopt` receives one `checkChild` line per child handle
/// the setup created, so the test can prove none was left parented.
const CtorOpts = struct {
    null_arg: ?usize = null,
    null_field: ?[]const u8 = null,
    adopt: ?*Buf = null,
};
fn emitCtorSetupAndCall(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, var_name: []const u8) !void {
    try emitCtorSetupAndCallOpts(alloc, buf, s, var_name, .{});
}
fn emitCtorSetupAndCallOpts(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, var_name: []const u8, opts: CtorOpts) !void {
    const buf_start = buf.items.len;
    var f32_i: usize = 0;
    var usize_i: usize = 0;
    var child_i: usize = 0;
    const child_labels = [_][]const u8{ "P", "Q", "R", "S" };
    var args_buf = Buf.empty;
    defer args_buf.deinit(alloc);
    var first = true;
    for (s.ctor, 0..) |a, arg_i| {
        if (!first) try raw(alloc, &args_buf, ", ");
        first = false;
        const arg_start = args_buf.items.len;
        defer if (opts.null_arg == arg_i) {
            args_buf.items.len = arg_start;
            if (opts.null_field) |f| {
                // `buf` still holds this arg's `<name>_items` literal; copy it, poison one descriptor string.
                args_buf.appendSlice(alloc, "&") catch unreachable;
                args_buf.appendSlice(alloc, a.name) catch unreachable;
                args_buf.appendSlice(alloc, "_bad, ") catch unreachable;
                args_buf.appendSlice(alloc, a.name) catch unreachable;
                args_buf.appendSlice(alloc, "_bad.len") catch unreachable;
                w(alloc, buf, "    var {s}_bad = {s}_items;\n    {s}_bad[0].{s}_ptr = null;\n    {s}_bad[0].{s}_len = 5;\n", .{ a.name, a.name, a.name, f, a.name, f }) catch unreachable;
            } else {
                const repl: []const u8 = switch (a.kind) {
                    .items_str => "null, null, 5",
                    else => "null, 5",
                };
                args_buf.appendSlice(alloc, repl) catch unreachable;
            }
        };
        switch (a.kind) {
            .str => try raw(alloc, &args_buf, "\"x\", 1"),
            .u8 => try raw(alloc, &args_buf, "1"),
            .u16 => try raw(alloc, &args_buf, "2024"),
            .u32 => try raw(alloc, &args_buf, "1"),
            .u32_as_usize => {
                const seq = [_][]const u8{ "5", "1" };
                try raw(alloc, &args_buf, seq[usize_i % seq.len]);
                usize_i += 1;
            },
            .f32 => {
                const seq = [_][]const u8{ "0", "1", "0.1", "0.5" };
                try raw(alloc, &args_buf, seq[f32_i % seq.len]);
                f32_i += 1;
            },
            .u8_enum => try raw(alloc, &args_buf, "0"),
            .child => {
                try w(alloc, buf, "    const {s}_h = generated.prism_textblock_new(t, \"{s}\", 1).?;\n", .{ a.name, child_labels[child_i % child_labels.len] });
                child_i += 1;
                try w(alloc, &args_buf, "{s}_h", .{a.name});
            },
            .child_opt => try raw(alloc, &args_buf, "null"),
            .children => {
                // Grid's `placement` is `parallel_to = "children"` (BUG-A, 01M1T2JKAH): the two GridPos
                // literals below (see the `items_struct` "GridPos" branch) need exactly 2 REAL child
                // handles, not the generic empty "null, 0" -- 0 children with 2 placements now correctly
                // fails `prism_grid_new`'s parity check instead of silently under-covering it.
                if (std.mem.eql(u8, s.name, "grid")) {
                    try w(alloc, buf, "    const {s}_c0 = generated.prism_textblock_new(t, \"G0\", 2).?;\n", .{a.name});
                    try w(alloc, buf, "    const {s}_c1 = generated.prism_textblock_new(t, \"G1\", 2).?;\n", .{a.name});
                    try w(alloc, buf, "    const {s}_arr = [_]?*cabi.PrismControl{{ {s}_c0, {s}_c1 }};\n", .{ a.name, a.name, a.name });
                    try w(alloc, &args_buf, "&{s}_arr, {s}_arr.len", .{ a.name, a.name });
                } else {
                    try raw(alloc, &args_buf, "null, 0");
                }
            },
            .items_str => {
                // FOUR items, not two: a control with a u32-bind on an items-bounded index (ComboBox's
                // `index_sig`) clamps the generic bind test's fixed literal pair ("1","3") to valid
                // range — with only 2 items both clamp to the SAME index and the round-trip row-diff
                // assertion below can never distinguish before/after (01M1ST0DX; the same reasoning as
                // the `TabPage` items_struct literal above).
                try w(alloc, buf,
                    \\    const {s}_strs = [_][]const u8{{ "aa", "bb", "cc", "dd" }};
                    \\    var {s}_ptrs: [{s}_strs.len]?[*]const u8 = undefined;
                    \\    var {s}_lens: [{s}_strs.len]usize = undefined;
                    \\    for ({s}_strs, 0..) |_it, _idx| {{
                    \\        {s}_ptrs[_idx] = _it.ptr;
                    \\        {s}_lens[_idx] = _it.len;
                    \\    }}
                    \\
                , .{ a.name, a.name, a.name, a.name, a.name, a.name, a.name, a.name });
                try w(alloc, &args_buf, "&{s}_ptrs, &{s}_lens, {s}_strs.len", .{ a.name, a.name, a.name });
            },
            .items_struct => {
                // Ctor argument values are picked by (ArgKind, desc_name) — see this function's module
                // doc comment. Every current `items_struct` desc has its own fixed 2-element literal set
                // below; a future desc this emitter doesn't recognize fails loud at generate time rather
                // than emitting broken Zig.
                const desc = a.desc_name.?;
                if (std.mem.eql(u8, desc, "TabPage")) {
                    // FOUR pages, not two: the generic u32-bind test's fixed literal pair ("1","3") must
                    // land on two DISTINCT, IN-RANGE indices for the round-trip row-diff to be meaningful
                    // (a 2-page control clamps both to the same page — no visible change; 01M1ST0DX).
                    try w(alloc, buf, "    const {s}_c0 = generated.prism_textblock_new(t, \"T0\", 2).?;\n", .{a.name});
                    try w(alloc, buf, "    const {s}_c1 = generated.prism_textblock_new(t, \"T1\", 2).?;\n", .{a.name});
                    try w(alloc, buf, "    const {s}_c2 = generated.prism_textblock_new(t, \"T2\", 2).?;\n", .{a.name});
                    try w(alloc, buf, "    const {s}_c3 = generated.prism_textblock_new(t, \"T3\", 2).?;\n", .{a.name});
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismTabPage{{
                        \\        .{{ .title_ptr = "One", .title_len = 3, .content = {s}_c0 }},
                        \\        .{{ .title_ptr = "Two", .title_len = 3, .content = {s}_c1 }},
                        \\        .{{ .title_ptr = "Three", .title_len = 5, .content = {s}_c2 }},
                        \\        .{{ .title_ptr = "Four", .title_len = 4, .content = {s}_c3 }},
                        \\    }};
                        \\
                    , .{ a.name, a.name, a.name, a.name, a.name });
                } else if (std.mem.eql(u8, desc, "PropertyRow")) {
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismPropertyRow{{
                        \\        .{{ .name_ptr = "n0", .name_len = 2, .value_ptr = "v0", .value_len = 2 }},
                        \\        .{{ .name_ptr = "n1", .name_len = 2, .value_ptr = "v1", .value_len = 2 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "RichTextRun")) {
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismRichTextRun{{
                        \\        .{{ .text_ptr = "hi", .text_len = 2, .fg = 0, .bg = 0 }},
                        \\        .{{ .text_ptr = "yo", .text_len = 2, .fg = 1, .bg = 0 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "GridPos")) {
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismGridPos{{
                        \\        .{{ .row = 0, .col = 0 }},
                        \\        .{{ .row = 0, .col = 1 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "SectionDesc")) {
                    try w(alloc, buf, "    const {s}_c0 = generated.prism_textblock_new(t, \"S0\", 2).?;\n", .{a.name});
                    try w(alloc, buf, "    const {s}_c1 = generated.prism_textblock_new(t, \"S1\", 2).?;\n", .{a.name});
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismSectionDesc{{
                        \\        .{{ .title_ptr = "One", .title_len = 3, .content = {s}_c0 }},
                        \\        .{{ .title_ptr = "Two", .title_len = 3, .content = {s}_c1 }},
                        \\    }};
                        \\
                    , .{ a.name, a.name, a.name });
                } else if (std.mem.eql(u8, desc, "TreeNodeDesc")) {
                    // FOUR depth-0 rows: a flat §3a forest the depth rule accepts, with enough visible rows
                    // that the generic u32 setter literal ("3") names a real, distinct row (setCursor
                    // no-ops out of range, which would leave nothing to observe).
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismTreeNodeDesc{{
                        \\        .{{ .label_ptr = "aa", .label_len = 2, .depth = 0, .expanded = 0 }},
                        \\        .{{ .label_ptr = "bb", .label_len = 2, .depth = 0, .expanded = 0 }},
                        \\        .{{ .label_ptr = "cc", .label_len = 2, .depth = 0, .expanded = 0 }},
                        \\        .{{ .label_ptr = "dd", .label_len = 2, .depth = 0, .expanded = 0 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "TableColumnDesc")) {
                    // ONE column: with `items_str`'s four cells and `.usize`'s "4" below, that is 4 rows x 1
                    // column -- `cells_n == rows_n * cols_n` holds, and the u32 setter literal ("3") names a
                    // real, distinct row.
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismTableColumnDesc{{
                        \\        .{{ .title_ptr = "Col", .title_len = 3, .width = 6 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "CellButtonDesc")) {
                    // EMPTY on purpose (01M28J533): this control's generated setter test is
                    // `Observe.selected_row`, which proves the row cursor moved by watching the accent
                    // cells move -- a control column paints the embedded Button's own chrome instead of
                    // row text, so seeding buttons here would change what that generic test observes.
                    // The ctor arg's real conversion coverage (identity, cap gating, the ARG rejections)
                    // is `cabi_test.zig`'s hand suite; what this literal proves is the SIGNATURE, which
                    // an empty array proves exactly as well.
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismCellButtonDesc{{}};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "SegmentDesc")) {
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismSegmentDesc{{
                        \\        .{{ .label_ptr = "home", .label_len = 4, .cap = 0 }},
                        \\        .{{ .label_ptr = "docs", .label_len = 4, .cap = 0 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else if (std.mem.eql(u8, desc, "MenuItemDesc")) {
                    try w(alloc, buf,
                        \\    const {s}_items = [_]generated.PrismMenuItemDesc{{
                        \\        .{{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "open", .id_len = 4 }},
                        \\        .{{ .label_ptr = "Save", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "save", .id_len = 4 }},
                        \\    }};
                        \\
                    , .{a.name});
                } else {
                    std.debug.panic("emitCtorSetupAndCall: no test literal for items_struct desc '{s}' -- add one", .{desc});
                }
                try w(alloc, &args_buf, "&{s}_items, {s}_items.len", .{ a.name, a.name });
            },
            .items_track => {
                try w(alloc, buf,
                    \\    const {s}_items = [_]generated.PrismGridTrack{{
                    \\        .{{ .kind = 0, .v = 9 }},
                    \\        .{{ .kind = 2, .v = 1 }},
                    \\    }};
                    \\
                , .{a.name});
                try w(alloc, &args_buf, "&{s}_items, {s}_items.len", .{ a.name, a.name });
            },
            // "4": TableView's `rows_n`, the one `.usize` consumer -- paired with the TableColumnDesc
            // literal's single column and `items_str`'s four cells (a broken pairing makes the ctor return
            // NULL, and the `.?` below panics the test loudly rather than passing a degenerate control).
            .usize => try raw(alloc, &args_buf, "4"),
            .signal => {
                const sk = a.signal_kind.?;
                const init_lit: []const u8 = switch (sk) {
                    .str => "\"a\", 1",
                    .u8 => "5",
                    .u32 => "1",
                    .f32 => "0.1",
                };
                try w(alloc, buf, "    const {s}_sig = cabi.prism_signal_{s}_new(t, {s}).?;\n", .{ a.name, bindKindTag(sk), init_lit });
                try w(alloc, &args_buf, "{s}_sig", .{a.name});
            },
            .caps => {
                try w(alloc, buf, "    const {s}_caps = [_]u16{{ 1, 2 }};\n", .{a.name});
                try w(alloc, &args_buf, "&{s}_caps, {s}_caps.len", .{ a.name, a.name });
            },
        }
    }
    if (opts.null_arg != null) {
        // The replaced arg's setup literal is no longer passed anywhere: discard it so it is not an unused local.
        var lit_it = std.mem.splitScalar(u8, buf.items[buf_start..], '\n');
        var discards = Buf.empty;
        defer discards.deinit(alloc);
        while (lit_it.next()) |line| {
            if (!std.mem.startsWith(u8, line, "    const ") or std.mem.find(u8, line, " = [_]") == null) continue;
            const ns = "    const ".len;
            const ne = std.mem.find(u8, line[ns..], " ").? + ns;
            try w(alloc, &discards, "    _ = &{s};\n", .{line[ns..ne]});
        }
        try raw(alloc, buf, discards.items);
        try w(alloc, buf, "    try testing.expect(generated.prism_{s}_new(t{s}{s}) == null);\n", .{
            s.name,
            if (s.ctor.len > 0) @as([]const u8, ", ") else @as([]const u8, ""),
            args_buf.items,
        });
        try raw(alloc, buf, "    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));\n");
        // Every child handle the setup created must still be adoptable: a NULL rejection strands nothing.
        if (opts.adopt) |ab| {
            var it = std.mem.splitScalar(u8, buf.items[buf_start..], '\n');
            while (it.next()) |line| {
                if (std.mem.find(u8, line, " = generated.prism_textblock_new(t,") == null) continue;
                const name_start = std.mem.find(u8, line, "const ").? + "const ".len;
                const name_end = std.mem.find(u8, line[name_start..], " ").? + name_start;
                try w(alloc, ab, "    try cabi.checkChild(&tree, {s});\n", .{line[name_start..name_end]});
            }
        }
        return;
    }
    try w(alloc, buf, "    const {s} = generated.prism_{s}_new(t{s}{s}).?;\n", .{
        var_name,
        s.name,
        if (s.ctor.len > 0) @as([]const u8, ", ") else @as([]const u8, ""),
        args_buf.items,
    });
}

/// One test per array/string ctor arg (and per descriptor `.str` field) passing `(NULL, n > 0)`: the ctor returns NULL
/// with PRISM_ERR_NULL, and no child handle the call was given is left parented (01M970B8B).
fn emitNullCountTests(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    for (s.ctor, 0..) |a, ai| {
        switch (a.kind) {
            .str, .children, .items_str, .items_struct, .items_track, .caps => {},
            else => continue,
        }
        try w(alloc, buf, "test \"generated: prism_{s}_new rejects {s} = (NULL, n > 0) with PRISM_ERR_NULL\" {{\n", .{ s.name, a.name });
        try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
        var adopt = Buf.empty;
        defer adopt.deinit(alloc);
        try emitCtorSetupAndCallOpts(alloc, buf, s, "ctrl", .{ .null_arg = ai, .adopt = &adopt });
        try raw(alloc, buf, adopt.items);
        try raw(alloc, buf, "}\n\n");
        if (a.kind == .items_struct) {
            if (std.mem.eql(u8, a.desc_name.?, "CellButtonDesc")) continue; // its generated literal is empty
            for (a.desc_fields) |f| {
                if (f.kind != .str) continue;
                try w(alloc, buf, "test \"generated: prism_{s}_new rejects {s}[0].{s} = (NULL, n > 0) with PRISM_ERR_NULL\" {{\n", .{ s.name, a.name, f.name });
                try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
                var adopt2 = Buf.empty;
                defer adopt2.deinit(alloc);
                try emitCtorSetupAndCallOpts(alloc, buf, s, "ctrl", .{ .null_arg = ai, .null_field = f.name, .adopt = &adopt2 });
                try raw(alloc, buf, adopt2.items);
                try raw(alloc, buf, "}\n\n");
            }
        }
    }
}

fn emitCtorTest(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    try w(alloc, buf, "test \"generated: prism_{s}_new returns non-NULL\" {{\n", .{s.name});
    try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
    try emitCtorSetupAndCall(alloc, buf, s, "ctrl");
    try raw(alloc, buf, "    _ = ctrl;\n}\n\n");
}

fn emitKindTest(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec) !void {
    if (s.setters.len == 0 and s.binds.len == 0 and s.callbacks.len == 0) return;
    try w(alloc, buf, "test \"generated: {s}'s typed exports return PRISM_ERR_KIND on a wrong-kind handle\" {{\n", .{s.name});
    try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
    if (std.mem.eql(u8, s.name, "avatar")) {
        try raw(alloc, buf, "    const other = generated.prism_spinner_new(t).?;\n");
    } else {
        try raw(alloc, buf, "    const other = generated.prism_avatar_new(t, \"Z\", 1).?;\n");
    }
    for (s.setters) |st| {
        try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_{s}_set_{s}(other, {s}));\n", .{ s.name, st.suffix, setterPlaceholder(st.kind) });
    }
    for (s.binds) |b| {
        try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_{s}_bind_{s}(other, null));\n", .{ s.name, b.suffix });
    }
    for (s.callbacks) |cb| {
        try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_{s}_on_{s}(other, null));\n", .{ s.name, cb.suffix });
    }
    try raw(alloc, buf, "}\n\n");
}

/// The rendered-change check for a control whose value visibly changes ONLY by fg color (`s.observe !=
/// .glyphs` — spec.zig's `Observe`). `row_text` reads plain UTF-8 glyphs, never color, so no row-diff
/// can pass for these: `Calendar.selected_day` recolors the same digit; `Stepper.current` recolors the
/// same circled-digit/connector glyphs; `List`/`TreeView`/`TableView` ink the selected row in
/// `theme.color(.accent)` and nothing else. `painted == 1` (asserted unconditionally by the caller)
/// proves subscribe+invalidate but not that the NEW value rendered, so each gets two failable checks:
/// the surface's accent cells moved (`accentMask` — the render proof; the model reads below would pass
/// on a stale render, 01M28T85G RISK 13), then the model read back through `prism_tree_semantic`:
/// - `.selected_row` — exactly one direct semantic child carries `state.selected`, and it is the
///   changed index (`selectedRow` in the emitted preamble). Catches a stale selection left marked
///   (01M28KC9J: `list.zig` gained a render-time `sem_state.selected` sync to make this real).
/// - `.typed_value` — the control's own typed `core.SemanticValue` (01M28M28Q, Scott 2026-09-11: the
///   value of a single-leaf control is a TYPED PROPERTY on its node, not a structural fact about hidden
///   children) moved to the changed value. WHICH variant carries it is per control (Calendar's day is
///   a `.date`, Stepper's step an `.index`) — a new `.typed_value` control adds its arm here, and
///   generation panics until it does rather than emit a vacuous test.
/// `expected` is the changed value as source text.
fn emitRenderedValueCheck(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, expected: []const u8) !void {
    // FIRST the render itself (the caller captured `amask_before` ahead of the change): the accent must
    // be on the surface and must have MOVED. The semantic checks below read the model, which is current
    // without any paint (List syncs `sem_state.selected` at invalidate time; a typed value is read live)
    // -- so on their own they pass on a stale render; this is what fails one (01M28T85G RISK 13).
    try raw(alloc, buf,
        \\    const amask_after = accentMask(t);
        \\    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
        \\    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
        \\
    );
    switch (s.observe) {
        .glyphs => unreachable, // the caller's row-diff path
        .selected_row => try w(alloc, buf, "    try testing.expectEqual(@as(?usize, {s}), try selectedRow(t, ctrl)); // the NEW row is the one marked selected, and no other\n", .{expected}),
        .typed_value => {
            try raw(alloc, buf,
                \\    var sembuf: [512]u8 = undefined;
                \\    var semlen: usize = 0;
                \\    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_semantic(t, ctrl, null, 0, &sembuf, sembuf.len, &semlen));
                \\    var semrd = prism.SemWireReader.init(sembuf[0..semlen]);
                \\
            );
            if (std.mem.eql(u8, s.name, "calendar")) {
                try w(alloc, buf,
                    \\    var found_day: ?u8 = null;
                    \\    while (semrd.next()) |e| {{
                    \\        if (e.kind != .open) continue;
                    \\        found_day = switch (e.typed) {{ .date => |d| d.day, else => null }};
                    \\    }}
                    \\    try testing.expectEqual(@as(?u8, {s}), found_day); // the NEW day is the live typed property, not just repainted
                    \\
                , .{expected});
            } else if (std.mem.eql(u8, s.name, "stepper")) {
                try w(alloc, buf,
                    \\    var found_index: ?u32 = null;
                    \\    while (semrd.next()) |e| {{
                    \\        if (e.kind != .open) continue;
                    \\        found_index = switch (e.typed) {{ .index => |ix| ix.index, else => null }};
                    \\    }}
                    \\    try testing.expectEqual(@as(?u32, {s}), found_index); // the NEW step is the live typed property, not just repainted
                    \\
                , .{expected});
            } else {
                std.debug.panic("emitRenderedValueCheck: '{s}' is .typed_value but has no typed-variant arm -- add one", .{s.name});
            }
        },
    }
}

// Layout size shared by every round-trip/bind mechanical test: tall enough (not just wide) that a
// VERTICAL control with row-based positioning (ScrollBar's vertical thumb travels `r.h - 2` rows) has
// real resolution to move between the two test values — at h=3 a vertical ScrollBar's 1-row track can
// only ever show the thumb in the same place, which is a geometry artifact, not evidence the setter/bind
// did nothing (measured: h=3 false-failed prism_scrollbar_set_value's round trip before this fix).
const TEST_LAYOUT_W = 24;
const TEST_LAYOUT_H = 12;

fn emitSetterRoundTrip(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, st: spec.Setter) !void {
    try w(alloc, buf, "test \"generated: prism_{s}_set_{s} round trip (rendered output changes)\" {{\n", .{ s.name, st.suffix });
    try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
    try emitCtorSetupAndCall(alloc, buf, s, "ctrl");
    try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, {d}, {d}));\n", .{ TEST_LAYOUT_W, TEST_LAYOUT_H });
    try w(alloc, buf, "    var before: [512]u8 = undefined;\n    const blen = snapshotRows(t, {d}, &before);\n", .{TEST_LAYOUT_H});
    if (s.observe != .glyphs) try raw(alloc, buf, "    const amask_before = accentMask(t);\n");
    if (st.kind == .child_opt) {
        try raw(alloc, buf, "    const rt_h = generated.prism_textblock_new(t, \"ZZ\", 2).?;\n");
        try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, generated.prism_{s}_set_{s}(ctrl, rt_h));\n", .{ s.name, st.suffix });
    } else {
        try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, generated.prism_{s}_set_{s}(ctrl, {s}));\n", .{ s.name, st.suffix, setterChangedLiteral(s, st.kind) });
    }
    try raw(alloc, buf, "    var painted: u8 = 0;\n    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));\n    try testing.expectEqual(@as(u8, 1), painted);\n");
    if (s.observe != .glyphs) {
        try raw(alloc, buf, "    _ = blen; // color-only change -- row_text can't see it; the semantic read-back below is the rendered-value check\n");
        if (st.kind != .u32_as_usize) std.debug.panic("emitSetterRoundTrip: '{s}' observes a non-glyph value through a non-u32 setter -- extend emitRenderedValueCheck", .{s.name});
        try emitRenderedValueCheck(alloc, buf, s, setterChangedLiteral(s, st.kind));
    } else if (st.kind == .color or st.kind == .flag) {
        try raw(alloc, buf, "    _ = blen; // raw-u8 .color / .flag setter -- no glyph-observable round trip; painted=1 above is the assertion\n");
    } else {
        try w(alloc, buf, "    var after: [512]u8 = undefined;\n    const alen = snapshotRows(t, {d}, &after);\n    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));\n", .{TEST_LAYOUT_H});
    }
    try raw(alloc, buf, "}\n\n");
}

fn emitBindTest(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, b: spec.Bind) !void {
    try w(alloc, buf, "test \"generated: prism_{s}_bind_{s} then a signal set repaints\" {{\n", .{ s.name, b.suffix });
    try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
    try emitCtorSetupAndCall(alloc, buf, s, "ctrl");
    const tag = bindKindTag(b.kind);
    const init_lit: []const u8, const changed_lit: []const u8 = switch (b.kind) {
        .str => .{ "\"a\", 1", "\"bb\", 2" },
        .u8 => .{ "5", "20" },
        .u32 => .{ "1", "3" },
        .f32 => .{ "0.1", "0.9" },
    };
    try w(alloc, buf, "    const sig = cabi.prism_signal_{s}_new(t, {s}).?;\n", .{ tag, init_lit });
    try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, generated.prism_{s}_bind_{s}(ctrl, sig));\n", .{ s.name, b.suffix });
    try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, {d}, {d}));\n", .{ TEST_LAYOUT_W, TEST_LAYOUT_H });
    try w(alloc, buf, "    var before: [512]u8 = undefined;\n    const blen = snapshotRows(t, {d}, &before);\n", .{TEST_LAYOUT_H});
    if (s.observe != .glyphs) try raw(alloc, buf, "    const amask_before = accentMask(t);\n");
    try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_{s}_set(sig, {s}));\n", .{ tag, changed_lit });
    try raw(alloc, buf, "    var painted: u8 = 0;\n    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));\n    try testing.expectEqual(@as(u8, 1), painted);\n");
    if (s.observe != .glyphs) {
        try raw(alloc, buf, "    _ = blen; // this control's bound field recolors without changing any glyph -- row_text can't see it; the semantic read-back below is the rendered-value check\n");
        // The changed bind value as the expected rendered value: the u32 literal is the index itself;
        // Calendar's u8 day literal is the day. A str/f32 bind has no index/typed reading defined.
        const expected: []const u8 = switch (b.kind) {
            .u32, .u8 => changed_lit,
            .str, .f32 => std.debug.panic("emitBindTest: '{s}' observes a non-glyph value through a {s} bind -- extend emitRenderedValueCheck", .{ s.name, tag }),
        };
        try emitRenderedValueCheck(alloc, buf, s, expected);
    } else {
        try w(alloc, buf, "    var after: [512]u8 = undefined;\n    const alen = snapshotRows(t, {d}, &after);\n    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered\n", .{TEST_LAYOUT_H});
    }
    try raw(alloc, buf, "}\n\n");

    // BUG-1 (01M1TAHM6C): a signal created on a DIFFERENT tree must be rejected, not silently bound
    // cross-tree (a dangling pointer waiting for either tree to be destroyed first).
    try w(alloc, buf, "test \"generated: prism_{s}_bind_{s} rejects a cross-tree signal\" {{\n", .{ s.name, b.suffix });
    try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
    try emitCtorSetupAndCall(alloc, buf, s, "ctrl");
    try raw(alloc, buf, "    var other_tree = newTree();\n    defer other_tree.deinit();\n    const other_t = treePtr(&other_tree);\n");
    try w(alloc, buf, "    const sig = cabi.prism_signal_{s}_new(other_t, {s}).?;\n", .{ tag, init_lit });
    try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_{s}_bind_{s}(ctrl, sig));\n", .{ s.name, b.suffix });
    try raw(alloc, buf, "}\n\n");
}

fn emitCallbackTest(alloc: std.mem.Allocator, buf: *Buf, s: spec.ControlSpec, cb: spec.Callback) !void {
    try w(alloc, buf, "test \"generated: prism_{s}_on_{s} registers cleanly\" {{\n", .{ s.name, cb.suffix });
    try raw(alloc, buf, "    var tree = newTree();\n    defer tree.deinit();\n    const t = treePtr(&tree);\n");
    try emitCtorSetupAndCall(alloc, buf, s, "ctrl");
    try raw(alloc, buf, "    var hits: u32 = 0;\n");
    try w(alloc, buf,
        \\    const Impl = struct {{
        \\        fn cb(_: ?*cabi.PrismControl, {s}, ctx: ?*anyopaque) callconv(.c) void {{
        \\            const p: *u32 = @ptrCast(@alignCast(ctx.?));
        \\            p.* += 1;
        \\        }}
        \\    }};
        \\
    , .{cbValueParams(cb.kind)});
    try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, generated.prism_{s}_on_{s}(ctrl, Impl.cb));\n", .{ s.name, cb.suffix });
    try raw(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));\n");
    // A matching-kind setter on the SAME control proves the callback actually FIRES, not just that
    // registration returned PRISM_OK (Enix's debugging.md §Diagnostic integrity — a check with no
    // reachable failing path reads as coverage while proving nothing). A callback-only control
    // (RadioButton: `on_change` fires from `select()`, reached by key/invoke, not by a setter) falls
    // back to the registration-only check below; its firing is hand-tested in `cabi_test.zig`.
    var fired = false;
    for (s.setters) |st| {
        const compatible = switch (cb.kind) {
            .f32 => st.kind == .f32,
            .u32 => st.kind == .u32_as_usize,
            .u8_u8 => st.kind == .color, // TimePicker: set_hour/set_minute ride the raw-u8 `.color` setter kind
            .bool_u8, .u8_enum => false,
        };
        if (compatible) {
            try w(alloc, buf, "    try testing.expectEqual(cabi.PRISM_OK, generated.prism_{s}_set_{s}(ctrl, {s}));\n", .{ s.name, st.suffix, setterChangedLiteral(s, st.kind) });
            try raw(alloc, buf, "    try testing.expectEqual(@as(u32, 1), hits);\n");
            fired = true;
            break;
        }
    }
    if (!fired) try raw(alloc, buf, "    _ = &hits; // no matching-kind setter on this control to trigger a real change -- registration-only check\n");
    try raw(alloc, buf, "}\n\n");
}

pub fn writeGeneratedTestZig(alloc: std.mem.Allocator) ![]u8 {
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try raw(alloc, &buf,
        \\//! GENERATED — do not hand-edit. Produced by `tools/gen-cabi.zig` from `src/cabi/spec.zig`
        \\//! (c-abi.md §12, tracker 01M1ST89S) — mechanical per-control tests for EVERY spec entry,
        \\//! frozen ones included: a frozen entry's `ctor`/`setters`/`binds`/`callbacks` describe its real
        \\//! hand-written exports exactly (01M1TT63E, 01M28HAJA), so these run against the template's own
        \\//! code; the template-only exports no table row describes keep their hand tests in
        \\//! `cabi_test.zig`. `zig build cabi-check` fails the build if this file drifts from a fresh run.
        \\
        \\const std = @import("std");
        \\const testing = std.testing;
        \\const cabi = @import("cabi.zig");
        \\const generated = @import("generated.zig");
        \\const prism = @import("prism");
        \\
        \\fn newTree() cabi.Tree {
        \\    return cabi.Tree.initWith(testing.allocator);
        \\}
        \\fn treePtr(tree: *cabi.Tree) ?*cabi.PrismTree {
        \\    return @ptrCast(tree);
        \\}
        \\/// Concatenate every row `[0, h)` into one buffer for a before/after content comparison --
        \\/// the round-trip evidence for a setter/bind with no `get` export in the table's vocabulary.
        \\fn snapshotRows(t: ?*cabi.PrismTree, h: u16, buf: []u8) usize {
        \\    var total: usize = 0;
        \\    var y: u16 = 0;
        \\    while (y < h) : (y += 1) {
        \\        var row: [128]u8 = undefined;
        \\        var row_len: usize = 0;
        \\        if (cabi.prism_tree_row_text(t, y, &row, row.len, &row_len) != cabi.PRISM_OK) continue;
        \\        const take = @min(row_len, buf.len - total);
        \\        @memcpy(buf[total..][0..take], row[0..take]);
        \\        total += take;
        \\    }
        \\    return total;
        \\}
        \\/// The index, among `ctrl`'s DIRECT semantic children, of the one child whose `state.selected` is
        \\/// set (null when none is) -- the rendered-value check for a control whose selection only
        \\/// recolors (spec.zig's `Observe.selected_row`). More than one marked child is a stale selection
        \\/// left behind, and fails.
        \\fn selectedRow(t: ?*cabi.PrismTree, ctrl: ?*cabi.PrismControl) !?usize {
        \\    var sembuf: [4096]u8 = undefined;
        \\    var semlen: usize = 0;
        \\    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_semantic(t, ctrl, null, 0, &sembuf, sembuf.len, &semlen));
        \\    var semrd = prism.SemWireReader.init(sembuf[0..semlen]);
        \\    var depth: usize = 0; // the control itself opens at depth 1, its rows at depth 2
        \\    var row: usize = 0;
        \\    var found: ?usize = null;
        \\    while (semrd.next()) |e| {
        \\        switch (e.kind) {
        \\            .open => {
        \\                depth += 1;
        \\                if (depth == 2) {
        \\                    if (e.state.selected) {
        \\                        try testing.expectEqual(@as(?usize, null), found);
        \\                        found = row;
        \\                    }
        \\                    row += 1;
        \\                }
        \\            },
        \\            .tomb => if (depth == 1) {
        \\                row += 1;
        \\            },
        \\            .close => depth -= 1,
        \\            .layer => break, // a floating overlay entry follows the control's own subtree -- never its rows
        \\        }
        \\    }
        \\    try testing.expect(row > 0); // the control really exposed rows -- an empty projection proves nothing
        \\    return found;
        \\}
        \\/// Which cells the last paint inked in the theme's accent (fg or bg), folded to a count + an
        \\/// order-sensitive hash of their positions: the RENDER-side proof for a control whose value only
        \\/// recolors. The semantic read-backs above can pass on a stale render (List's `sem_state.selected`
        \\/// syncs at invalidate time, Calendar/Stepper's typed value is read live -- neither needs a paint),
        \\/// so a check that the accent actually MOVED on the surface is what proves the new value was
        \\/// drawn (01M28T85G RISK 13).
        \\const AccentMask = struct { count: usize, hash: u64 };
        \\fn accentMask(t: ?*cabi.PrismTree) AccentMask {
        \\    const s = &cabi.treeOf(t).?.surface.?;
        \\    const accent = s.theme.color(.accent);
        \\    var m = AccentMask{ .count = 0, .hash = 0xcbf29ce484222325 };
        \\    var y: u16 = 0;
        \\    while (y < s.h) : (y += 1) {
        \\        var x: u16 = 0;
        \\        while (x < s.w) : (x += 1) {
        \\            const c = s.at(x, y);
        \\            if (c.fg != accent and c.bg != accent) continue;
        \\            m.count += 1;
        \\            m.hash = (m.hash ^ (@as(u64, y) << 16 | x)) *% 0x100000001b3;
        \\        }
        \\    }
        \\    return m;
        \\}
        \\
        \\
    );
    inline for (specs) |s| {
        // A FROZEN entry's export BODY is a stored template (never derived — see `writeGeneratedZig`),
        // but its `ctor`/`setters`/`binds`/`callbacks` describe that template's real exports exactly
        // (01M1TT63E, 01M28HAJA), so every test below runs against the hand-written code the same way it
        // runs against a derived export. An empty field simply produces no test from it; template-only
        // exports no table row describes keep their hand coverage in `cabi_test.zig`.
        try emitCtorTest(alloc, &buf, s);
        try emitNullCountTests(alloc, &buf, s);
        try emitKindTest(alloc, &buf, s);
        for (s.setters) |st| try emitSetterRoundTrip(alloc, &buf, s, st);
        for (s.binds) |b| try emitBindTest(alloc, &buf, s, b);
        for (s.callbacks) |cb| try emitCallbackTest(alloc, &buf, s, cb);
    }
    return buf.toOwnedSlice(alloc);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── driver ─────────────────────────────────────────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
/// Render emitted Zig through `std.zig.Ast` so every generated `.zig` artifact is canonically formatted
/// BY CONSTRUCTION — the repo's `fmt-guard` (`make unit`) checks generated files like any other, and a
/// generator that emits near-formatted text drifts from `zig fmt` on every template edit (measured
/// 2026-09-05: four cabi files red, and transitively the prove-teeth kernel-build harness). A parse
/// error here is a generator bug (the text would not compile either), so it fails loud.
fn formatZig(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    const z = try alloc.dupeSentinel(u8, src, 0);
    defer alloc.free(z);
    var ast = try std.zig.Ast.parse(alloc, z, .{ .mode = .zig });
    defer ast.deinit(alloc);
    if (ast.errors.len != 0) return error.GeneratedZigDoesNotParse;
    return ast.renderAlloc(alloc);
}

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

    try checkTemplatesDeclareNoDescs(alloc);
    const gen_zig_raw = try writeGeneratedZig(alloc);
    defer alloc.free(gen_zig_raw);
    const gen_zig = try formatZig(alloc, gen_zig_raw);
    defer alloc.free(gen_zig);
    const header = try writeHeader(alloc);
    defer alloc.free(header);
    const native_methods = try writeNativeMethodsGenerated(alloc);
    defer alloc.free(native_methods);
    const gen_test_zig_raw = try writeGeneratedTestZig(alloc);
    defer alloc.free(gen_test_zig_raw);
    const gen_test_zig = try formatZig(alloc, gen_test_zig_raw);
    defer alloc.free(gen_test_zig);
    const cs_control_files = try writeCsControlFiles(alloc);

    if (std.mem.eql(u8, mode, "write")) {
        const gen_zig_path = args.next() orelse return error.MissingArg;
        const header_path = args.next() orelse return error.MissingArg;
        const native_methods_path = args.next() orelse return error.MissingArg;
        const gen_test_zig_path = args.next() orelse return error.MissingArg;
        const cs_controls_dir = args.next() orelse return error.MissingArg;
        try writeFile(io, gen_zig_path, gen_zig);
        try writeFile(io, header_path, header);
        try writeFile(io, native_methods_path, native_methods);
        try writeFile(io, gen_test_zig_path, gen_test_zig);
        // The directory is entirely mechanical output (BUG-F, 01M1T2JKAH) -- wipe it and recreate so a
        // control removed from spec.zig can never leave a stale file cabi-check would otherwise miss.
        std.Io.Dir.cwd().deleteTree(io, cs_controls_dir) catch |err| {
            if (err != error.FileNotFound) return err;
        };
        try std.Io.Dir.cwd().createDirPath(io, cs_controls_dir);
        for (cs_control_files) |f| {
            const p = try std.Io.Dir.path.join(alloc, &.{ cs_controls_dir, f.name });
            try writeFile(io, p, f.content);
        }
        return;
    } else if (std.mem.eql(u8, mode, "check")) {
        const tmp_dir = args.next() orelse return error.MissingArg;
        const gen_zig_real = args.next() orelse return error.MissingArg;
        const header_real = args.next() orelse return error.MissingArg;
        const native_methods_real = args.next() orelse return error.MissingArg;
        const gen_test_zig_real = args.next() orelse return error.MissingArg;
        const cs_controls_dir_real = args.next() orelse return error.MissingArg;

        try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
        const tmp_gen_zig = try std.Io.Dir.path.join(alloc, &.{ tmp_dir, "generated.zig" });
        defer alloc.free(tmp_gen_zig);
        const tmp_header = try std.Io.Dir.path.join(alloc, &.{ tmp_dir, "prism_c.h" });
        defer alloc.free(tmp_header);
        const tmp_native_methods = try std.Io.Dir.path.join(alloc, &.{ tmp_dir, "NativeMethods.Generated.cs" });
        defer alloc.free(tmp_native_methods);
        const tmp_gen_test_zig = try std.Io.Dir.path.join(alloc, &.{ tmp_dir, "generated_test.zig" });
        defer alloc.free(tmp_gen_test_zig);
        const tmp_controls_dir = try std.Io.Dir.path.join(alloc, &.{ tmp_dir, "Controls" });
        defer alloc.free(tmp_controls_dir);
        try writeFile(io, tmp_gen_zig, gen_zig);
        try writeFile(io, tmp_header, header);
        try writeFile(io, tmp_native_methods, native_methods);
        try writeFile(io, tmp_gen_test_zig, gen_test_zig);
        try std.Io.Dir.cwd().createDirPath(io, tmp_controls_dir);
        for (cs_control_files) |f| {
            const p = try std.Io.Dir.path.join(alloc, &.{ tmp_controls_dir, f.name });
            try writeFile(io, p, f.content);
        }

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
        if (try filesDiffer(io, tmp_gen_test_zig, gen_test_zig_real, alloc)) {
            std.debug.print("cabi-check: DRIFT in {s}\n", .{gen_test_zig_real});
            any_diff = true;
        }
        // The 5th artifact is a whole DIRECTORY: every expected file must match content, byte for byte
        // (missing counts as differ, via filesDiffer's own FileNotFound->true), AND the real directory
        // must carry no EXTRA file the fresh generation didn't produce (a control removed from spec.zig
        // whose stale wrapper nobody deleted).
        for (cs_control_files) |f| {
            const real_p = try std.Io.Dir.path.join(alloc, &.{ cs_controls_dir_real, f.name });
            const tmp_p = try std.Io.Dir.path.join(alloc, &.{ tmp_controls_dir, f.name });
            if (try filesDiffer(io, tmp_p, real_p, alloc)) {
                std.debug.print("cabi-check: DRIFT in {s}\n", .{real_p});
                any_diff = true;
            }
        }
        {
            var real_dir = std.Io.Dir.cwd().openDir(io, cs_controls_dir_real, .{ .iterate = true }) catch |err| {
                if (err == error.FileNotFound) {
                    std.debug.print("cabi-check: DRIFT — {s} does not exist\n", .{cs_controls_dir_real});
                    return error.CabiDrift;
                }
                return err;
            };
            defer real_dir.close(io);
            var it = real_dir.iterate();
            while (try it.next(io)) |entry| {
                if (entry.kind != .file) continue;
                var found = false;
                for (cs_control_files) |f| {
                    if (std.mem.eql(u8, f.name, entry.name)) {
                        found = true;
                        break;
                    }
                }
                if (!found) {
                    std.debug.print("cabi-check: DRIFT — extra file {s}/{s} not produced by a fresh generation\n", .{ cs_controls_dir_real, entry.name });
                    any_diff = true;
                }
            }
        }
        if (any_diff) {
            std.debug.print("cabi-check: FAIL — committed artifacts differ from a fresh generation. Run `zig build cabi-gen` and commit the result.\n", .{});
            return error.CabiDrift;
        }
        // Success is silent: a 0.17 build Run step reports any stderr as a diagnostic (a `failed command:` line).
        return;
    }
    std.debug.print("usage: gen-cabi write|check ...\n", .{});
    return error.UnknownMode;
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── tests: mechanical `.usize`/`.signal`/`.caps` rendering (01M28T65K) ────────────────────────────────
// No control in `spec.zig`'s real `specs` table uses these three kinds on a MECHANICAL (non-frozen)
// entry today (RadioButton/RemotePane/TableView's real uses are all frozen, so `cabi-check`'s own
// byte-diff never reaches this code — a fresh `zig build cabi-gen` run against the current `specs` is
// confirmed byte-IDENTICAL to the committed artifacts with this rendering added). Per Enix's debugging.md rule
// 5 (a diagnostic must be ABLE to fail), the tests below call the emitters DIRECTLY against a synthetic
// `ControlSpec` that never touches `specs`/`cabi.zig`/`src/controls/` — so the rendering is checked
// without needing a real ABI-visible consumer. Each assertion is a substring of the GENERATED ARTIFACT
// text (not of this generator's own source), so it goes RED the instant the emitted shape drifts: delete
// the same-tree check, drop the OOM-rollback unsubscribe, reorder validate-before-construct, forget the
// CapSet arena-dupe, or mis-type a header/P-Invoke/wrapper parameter, and the matching `expect` fails.
const testing_only_synth = struct {
    // A trivial named struct only so `@typeName` (emitZigCtor's ctor-fn-call text) has something to
    // slice — its shape is never read by any emitter (no `@hasField`/`@hasDecl` runs outside the real
    // `specs` comptime walk at the top of this file, so a fixture never needs to look like a real control).
    const Ctrl = struct {};
    const ctor: [3]spec.CtorArg = .{
        .{ .name = "n", .kind = .usize },
        .{ .name = "group", .kind = .signal, .signal_kind = .u32, .signal_level = .visual },
        .{ .name = "caps", .kind = .caps },
    };
    const control_spec = spec.ControlSpec{
        .name = "synthsignal",
        .Type = Ctrl,
        .kind_tag = 255,
        .frozen = false,
        .ctor = &ctor,
    };

    // The same fixture MINUS the signal arg (01M2F8E5X). Two specs, not one reused instance, because the
    // assertion it serves is that the body bind appears for one and NOT for the other — a fixture that
    // could not differ would prove nothing (Enix's debugging.md rule 5).
    const plain_ctor: [1]spec.CtorArg = .{
        .{ .name = "n", .kind = .usize },
    };
    const no_signal_spec = spec.ControlSpec{
        .name = "synthplain",
        .Type = Ctrl,
        .kind_tag = 254,
        .frozen = false,
        .ctor = &plain_ctor,
    };
};

test "emitZigCtor: an error-union init maps its error through statusOf and returns NULL; an infallible one does not" {
    const alloc = std.testing.allocator;
    const Fallible = struct {
        pub fn init(n: usize) error{Bad}!@This() {
            _ = n;
            return .{};
        }
    };
    const ctor: [1]spec.CtorArg = .{.{ .name = "n", .kind = .usize }};
    const fallible_spec = spec.ControlSpec{ .name = "synthfallible", .Type = Fallible, .kind_tag = 253, .frozen = false, .ctor = &ctor };
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, fallible_spec);
    try std.testing.expect(std.mem.find(u8, buf.items, "const _body = prism.Fallible.init(n) catch |e| { tree.last_error = cabi.statusOf(e); return null; };") != null);
    try std.testing.expect(std.mem.find(u8, buf.items, ".body = .{ .synthfallible = _body }") != null);
    var plain = Buf.empty;
    defer plain.deinit(alloc);
    try emitZigCtor(alloc, &plain, testing_only_synth.no_signal_spec);
    try std.testing.expect(std.mem.find(u8, plain.items, "_body") == null);
}

test "emitZigCtor: an error-union init with children runs before any child is marked parented" {
    const alloc = std.testing.allocator;
    const Fallible = struct {
        pub fn init(kids: []const *prism.Control) error{Bad}!@This() {
            _ = kids;
            return .{};
        }
    };
    const ctor: [1]spec.CtorArg = .{.{ .name = "children", .kind = .children }};
    const fallible_spec = spec.ControlSpec{ .name = "synthkids", .Type = Fallible, .kind_tag = 252, .frozen = false, .ctor = &ctor };
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, fallible_spec);
    const out = buf.items;
    const recover = std.mem.find(u8, out, "cabi.recoverChildren(tree,") orelse return error.TestUnexpectedResult;
    const init_at = std.mem.find(u8, out, "prism.Fallible.init(children_kids) catch |e| { tree.last_error = cabi.statusOf(e); return null; }") orelse return error.TestUnexpectedResult;
    const mark = std.mem.find(u8, out, "cabi.markParented(") orelse return error.TestUnexpectedResult;
    try std.testing.expect(recover < init_at and init_at < mark); // a refusal returns before the mark
    try std.testing.expect(std.mem.find(u8, out, "parentChildren") == null);
}

test "emitZigCtor: mechanical .usize passes through as a bare size_t/usize param" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, testing_only_synth.control_spec);
    const out = buf.items;
    try std.testing.expect(std.mem.find(u8, out, ", n: usize") != null);
}

test "emitZigCtor: mechanical .caps arena-dupes into an untyped CapSet literal (matches remotepane.zig.txt)" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, testing_only_synth.control_spec);
    const out = buf.items;
    try std.testing.expect(std.mem.find(u8, out, ", caps_ptr: ?[*]const u16, caps_n: usize") != null);
    // The NULL-with-count guard is `sliceOfU16`'s own error, mapped through `statusOf`, in PASS 0.
    try std.testing.expect(std.mem.find(u8, out, "_ = cabi.sliceOfU16(caps_ptr, caps_n) catch |e| { tree.last_error = cabi.statusOf(e); return null; };") != null);
    try std.testing.expect(std.mem.find(u8, out, "cabi.sliceOfU16(caps_ptr, caps_n)") != null);
    try std.testing.expect(std.mem.find(u8, out, ".{ .held = cabi.capsOf(caps_copy) }") != null);
}

test "emitZigCtor: mechanical .signal validates before construction, subscribes after, and rolls back on OOM" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, testing_only_synth.control_spec);
    const out = buf.items;
    try std.testing.expect(std.mem.find(u8, out, ", group_h: ?*cabi.PrismSignal") != null);
    try std.testing.expect(std.mem.find(u8, out, "cabi.signalOf(group_h)") != null);
    try std.testing.expect(std.mem.find(u8, out, "group_sn.kind != .u32") != null);
    // Same-tree invariant (BUG-1, 01M1TAHM6C's ctor-time twin) — refusing this is what makes a
    // subscriber and its signal always share one tree's atomic wholesale free (spec.zig's ArgKind doc).
    try std.testing.expect(std.mem.find(u8, out, "group_sn.tree != tree") != null);
    try std.testing.expect(std.mem.find(u8, out, "&group_sn.body.u32") != null);
    try std.testing.expect(std.mem.find(u8, out, "group_sn.body.u32.trySubscribe(&b.control, .visual)") != null);
    try std.testing.expect(std.mem.find(u8, out, "PRISM_ERR_FULL") != null);
    // The OOM-rollback unsubscribe (radiobutton.zig.txt's own shape) — a construction that ultimately
    // can't be tracked by the tree must not leave a live subscription to it.
    try std.testing.expect(std.mem.find(u8, out, "group_sn.body.u32.unsubscribe(&b.control)") != null);

    // ORDER: validate (signalOf/kind/tree) before the Node exists, subscribe only after — reversing this
    // is exactly the bug the design note in spec.zig's ArgKind doc calls out (no stable `&control` exists
    // before construction).
    const validate_at = std.mem.find(u8, out, "cabi.signalOf(group_h)").?;
    const ctor_at = std.mem.find(u8, out, "node.* = .{").?;
    const subscribe_at = std.mem.find(u8, out, "trySubscribe(&b.control").?;
    try std.testing.expect(validate_at < ctor_at);
    try std.testing.expect(ctor_at < subscribe_at);
}

test "emitZigCtor: the ctor-time subscribe narrows through bodyOf, never an unproven node.body access" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, testing_only_synth.control_spec);
    const out = buf.items;
    // POSITIVE: the just-written body is bound ONCE, as a proven pointer, and both the subscribe and its
    // OOM-rollback unsubscribe reach the control THROUGH that bind.
    try std.testing.expect(std.mem.find(u8, out, "const b = node.bodyOf(.synthsignal).?;") != null);
    const write_at = std.mem.find(u8, out, "node.* = .{").?;
    const bind_at = std.mem.find(u8, out, "const b = node.bodyOf(.synthsignal).?;").?;
    const sub_at = std.mem.find(u8, out, "trySubscribe(&b.control").?;
    const unsub_at = std.mem.find(u8, out, "unsubscribe(&b.control").?;
    try std.testing.expect(write_at < bind_at); // `.?` is only sound AFTER the body is written
    try std.testing.expect(bind_at < sub_at);
    try std.testing.expect(sub_at < unsub_at);
    // NEGATIVE, paired with the positive above: the pre-01M2F31M8 idiom is GONE from this emitter. A
    // regression to `&node.body.<k>.control` compiles, passes every other assertion here, and reads as an
    // ordinary refactor -- while costing a whole-union copy per touch in Debug (c-abi.md §2) and leaving
    // the generator as the last place in the C layer emitting the unproven form.
    try std.testing.expect(std.mem.find(u8, out, "node.body.synthsignal") == null);
}

test "emitZigCtor: a ctor with NO signal arg emits no body bind (an unused local would not compile)" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitZigCtor(alloc, &buf, testing_only_synth.no_signal_spec);
    const out = buf.items;
    // The INCLUDES half of the bind lives in the test above; this is its EXCLUDES half, and the two
    // together are what pin `has_signal_arg` to the right condition rather than to "always" or "never".
    try std.testing.expect(std.mem.find(u8, out, "node.bodyOf(") == null);
    try std.testing.expect(std.mem.find(u8, out, "trySubscribe") == null);
    // ...and the no-signal spec still renders a real ctor, so an emitter that returned early would fail.
    try std.testing.expect(std.mem.find(u8, out, "pub export fn prism_synthplain_new") != null);
    try std.testing.expect(std.mem.find(u8, out, "return cabi.commitNode(tree, node);") != null);
}

test "emitHeaderProto: mechanical .usize/.signal/.caps render the matching C declaration" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitHeaderProto(alloc, &buf, testing_only_synth.control_spec);
    const out = buf.items;
    try std.testing.expect(std.mem.find(u8, out, "size_t n") != null);
    try std.testing.expect(std.mem.find(u8, out, "PrismSignal* group") != null);
    try std.testing.expect(std.mem.find(u8, out, "const uint16_t* caps, size_t caps_n") != null);
}

test "emitNativeMethodsDecl: mechanical .usize/.signal/.caps render the matching P/Invoke decl" {
    const alloc = std.testing.allocator;
    var buf = Buf.empty;
    defer buf.deinit(alloc);
    try emitNativeMethodsDecl(alloc, &buf, testing_only_synth.control_spec);
    const out = buf.items;
    try std.testing.expect(std.mem.find(u8, out, "nuint n") != null);
    try std.testing.expect(std.mem.find(u8, out, "nint group") != null);
    try std.testing.expect(std.mem.find(u8, out, "ushort* caps, nuint capsN") != null);
}

test "emitCsCtorAndCreate: mechanical .signal/.caps render a typed wrapper param + null/tree checks + pinning" {
    // An arena, not `std.testing.allocator` directly: `emitCsCtorAndCreate` allocates several small
    // per-arg camelCase/fixed-clause strings via the passed allocator that it never frees itself (the
    // real caller is `writeCsControlFiles`'s own short-lived arena) -- unrelated to the .signal/.caps
    // rendering this test checks, so an arena here avoids a leak failure this test isn't about.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var buf = Buf.empty;
    try emitCsCtorAndCreate(alloc, &buf, testing_only_synth.control_spec, "SynthSignal");
    const out = buf.items;
    // .signal's wrapper-facing type comes from csSignalType(signal_kind) — the SAME family a `.binds`
    // entry's BindX uses, so a UInt32 signal ctor arg and a UInt32 bind share one wrapper type.
    try std.testing.expect(std.mem.find(u8, out, "UIntSignal group") != null);
    try std.testing.expect(std.mem.find(u8, out, "ArgumentNullException.ThrowIfNull(group)") != null);
    try std.testing.expect(std.mem.find(u8, out, "ReferenceEquals(group.Tree, tree)") != null);
    try std.testing.expect(std.mem.find(u8, out, "group.Handle") != null);
    // .caps's wrapper-facing type is a managed array, pinned with `fixed` (remotepane.ctrl.cs.txt's shape).
    try std.testing.expect(std.mem.find(u8, out, "ushort[] caps") != null);
    try std.testing.expect(std.mem.find(u8, out, "ArgumentNullException.ThrowIfNull(caps)") != null);
    try std.testing.expect(std.mem.find(u8, out, "fixed (ushort* capsPtr = caps)") != null);
}

test "csCtorArgType: .usize/.signal/.caps have real (non-unreachable) C# wrapper types" {
    const alloc = std.testing.allocator;
    try std.testing.expectEqualStrings("nuint", try csCtorArgType(alloc, testing_only_synth.ctor[0], false));
    try std.testing.expectEqualStrings("UIntSignal", try csCtorArgType(alloc, testing_only_synth.ctor[1], false));
    try std.testing.expectEqualStrings("ushort[]", try csCtorArgType(alloc, testing_only_synth.ctor[2], true));
}
