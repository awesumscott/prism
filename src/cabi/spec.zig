//! The ONE table (c-abi.md §12): `tools/gen-cabi.zig` walks `specs` to emit `generated.zig`,
//! `include/prism_c.h`, and `bindings/csharp/Prism/Generated/*.cs`. This file is DATA only — no
//! generation logic lives here (that's the generator's job) so the table stays readable as a census.
//!
//! Coverage (red-team 01M1SKSW1W's census, corrected against the source — see the generator task's
//! final report for the full classification table): the five slice-1 controls are FROZEN (`frozen =
//! true`) — their Zig export bodies and header/C# declarations are the generator's own verbatim
//! templates (`tools/gen-cabi.zig`'s `frozen_bodies`), never derived from `ctor`/`setters`/`binds`/
//! `callbacks` here; those fields exist on a frozen entry only far enough to satisfy `@typeInfo`
//! validation and to register the `Kind` tag + `Node.body` union arm. Fourteen new class-A controls are
//! fully mechanical (`frozen = false`) and drive REAL generation. The remaining class-A controls, all of
//! class B/C/D, and TimePicker/ColorPicker (whose `on_change` shapes don't fit the generic single-value
//! callback vocabulary below) are NOT in this table — see the generator task's report for the omission
//! list + follow-on tracker ids.

const std = @import("std");
const prism = @import("prism");

/// A constructor argument's wire shape. `u32_as_usize`: the control's real Zig-side field/param is
/// `usize` (a prism index type) but the C ABI narrows it to `uint32_t` — same convention as the
/// `prism_signal_u32_*` fix (cabi.zig: "u32 carries prism's usize indices"). `u8_enum`: a control's own
/// `Orientation`-shaped enum, cast through `CtorArg.enum_name` (every such enum's ordinals already
/// match the header's `prism_orientation`/etc. tags — `checkedEnum` validates the tag, `enum_name` says
/// which enum, by source text, to validate/cast into). `child`/`child_opt`/`children`: `PrismControl*` handle(s), parented via
/// `cabi.parentOneChild`/`parentChildren`.
pub const ArgKind = enum { u8, u16, u32, u32_as_usize, f32, str, child, child_opt, children, u8_enum };

pub const CtorArg = struct {
    /// Both the conceptual Zig-side name (documentation only — Zig's `@typeInfo` cannot recover a
    /// function's parameter NAMES, only their types, so this is never round-tripped through reflection)
    /// and, in header/C# generation, the emitted parameter name.
    name: []const u8,
    kind: ArgKind,
    /// Required (and ONLY meaningful) when `kind == .u8_enum` — the exact source text the generator
    /// prints to name the control's own enum type in emitted Zig, e.g. `"prism.ScrollBarOrientation"`
    /// (deliberately a STRING, not the `type` itself: a `type`-valued field would make `CtorArg` —
    /// and transitively every `[]const CtorArg` slice — comptime-only, forcing `inline for` at every
    /// call site that ever touches `spec.ctor`, all the way down through the generator's plain runtime
    /// string-building. `ControlSpec.Type` already pays that cost once, at the outermost `specs` loop;
    /// paying it again per ctor-arg buys only a redundant "is this really an enum" comptime check).
    enum_name: ?[]const u8 = null,
};

pub const BindKind = enum { str, u8, u32, f32 };
/// The invalidation level the control's own `bindX`/direct setter passes to `Scheduler` — recorded here
/// because the C ABI's bind path bypasses the control's own `bindX` method (c-abi.md §6: it must use
/// `trySubscribe`, the bool-returning twin, never the assert-based `subscribe` a real `bindX` calls
/// through `bindOptional`) and so must invalidate at the SAME level by hand (BUG-3, cabi review
/// 01M1SQ5S3P: a bind/unbind that forgets this renders stale until an unrelated change repaints).
pub const InvalidationLevel = enum { measure, visual };

pub const Bind = struct {
    /// `prism_<ctrl>_bind_<suffix>` / `_unbind_<suffix>`.
    suffix: []const u8,
    /// The control's own `?*Signal(T)` FIELD (e.g. `"value_sig"`) — accessed directly, bypassing the
    /// control's `bindX` (see `InvalidationLevel`'s doc).
    field: []const u8,
    kind: BindKind,
    level: InvalidationLevel,
};

pub const CbKind = enum { bool_u8, u32, f32 };
pub const Callback = struct {
    /// `prism_<ctrl>_on_<suffix>`.
    suffix: []const u8,
    /// The control's own callback FIELD (e.g. `"on_change"`).
    field: []const u8,
    kind: CbKind,
};

pub const SetterKind = enum { f32, u32_as_usize, color, child_opt };
pub const Setter = struct {
    /// `prism_<ctrl>_set_<suffix>`.
    suffix: []const u8,
    /// The control's own METHOD name (e.g. `"setValue"`).
    method: []const u8,
    kind: SetterKind,
    /// R5 (cabi review 01M1SQ5S3P): when set, names a `binds[]` entry's `field` — the setter returns
    /// PRISM_ERR_STATE while that signal is bound (a raw write would otherwise be silently shadowed:
    /// the bound signal, not the local value, still drives what's displayed/read).
    guard_bind_field: ?[]const u8 = null,
};

pub const ControlSpec = struct {
    /// The lowercase, unseparated C infix (`prism_<name>_*`) — ALSO the `Kind` enum tag, so it must be
    /// a valid Zig identifier. Matches `ascii_lowercase(@typeName(Type))` for every control in this
    /// table (the established slice-1 convention: `TextBlock` → `textblock`, `StackPanel` →
    /// `stackpanel` — mashed, not `text_block`/`stack_panel`).
    name: []const u8,
    Type: type,
    /// Stable, APPEND-ONLY — asserted (by the generator) to equal the entry's index in `specs`. Slice
    /// 1's five keep 0-4 forever; a new entry always appends, never inserts.
    kind_tag: u8,
    /// `true` for the five slice-1 controls: `tools/gen-cabi.zig` emits their STORED verbatim template
    /// (Zig body / header block / C# wrapper) instead of deriving one from the fields below — see the
    /// module doc comment. `ctor` is still populated (comptime-validated) so the generator's
    /// `@typeInfo` check covers them too.
    frozen: bool = false,
    /// The Zig-side constructor to call — `Type.init(...)` unless overridden (`Separator.initOriented`).
    ctor_fn: []const u8 = "init",
    ctor: []const CtorArg,
    setters: []const Setter = &.{},
    binds: []const Bind = &.{},
    callbacks: []const Callback = &.{},
};

pub const specs = [_]ControlSpec{
    // ── slice 1 (frozen — c-abi.md §12) ────────────────────────────────────────────────────────────
    .{ .name = "textblock", .Type = prism.TextBlock, .kind_tag = 0, .frozen = true, .ctor = &.{
        .{ .name = "text", .kind = .str },
    } },
    .{ .name = "button", .Type = prism.Button, .kind_tag = 1, .frozen = true, .ctor = &.{
        .{ .name = "text", .kind = .str },
    } },
    .{ .name = "checkbox", .Type = prism.Checkbox, .kind_tag = 2, .frozen = true, .ctor = &.{
        .{ .name = "text", .kind = .str },
        .{ .name = "checked", .kind = .u8 },
    } },
    .{ .name = "stackpanel", .Type = prism.StackPanel, .kind_tag = 3, .frozen = true, .ctor = &.{
        .{ .name = "orientation", .kind = .u8_enum, .enum_name = "prism.Orientation" },
        .{ .name = "children", .kind = .children },
    } },
    .{ .name = "border", .Type = prism.Border, .kind_tag = 4, .frozen = true, .ctor = &.{
        .{ .name = "child", .kind = .child },
    } },

    // ── new (mechanical) ────────────────────────────────────────────────────────────────────────────
    .{ .name = "avatar", .Type = prism.Avatar, .kind_tag = 5, .ctor = &.{
        .{ .name = "initials", .kind = .str },
    } },
    .{ .name = "spinner", .Type = prism.Spinner, .kind_tag = 6, .ctor = &.{} },
    .{ .name = "progressbar", .Type = prism.ProgressBar, .kind_tag = 7, .ctor = &.{
        .{ .name = "name", .kind = .str },
    }, .setters = &.{
        .{ .suffix = "value", .method = "setValue", .kind = .f32, .guard_bind_field = "value_sig" },
    }, .binds = &.{
        .{ .suffix = "value", .field = "value_sig", .kind = .f32, .level = .visual },
    } },
    .{ .name = "slider", .Type = prism.Slider, .kind_tag = 8, .ctor = &.{
        .{ .name = "min", .kind = .f32 },
        .{ .name = "max", .kind = .f32 },
        .{ .name = "step", .kind = .f32 },
        .{ .name = "value", .kind = .f32 },
    }, .setters = &.{
        .{ .suffix = "value", .method = "setValue", .kind = .f32, .guard_bind_field = "value_sig" },
    }, .binds = &.{
        .{ .suffix = "value", .field = "value_sig", .kind = .f32, .level = .visual },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .f32 },
    } },
    .{ .name = "scrollbar", .Type = prism.ScrollBar, .kind_tag = 9, .ctor = &.{
        .{ .name = "orientation", .kind = .u8_enum, .enum_name = "prism.ScrollBarOrientation" },
    }, .setters = &.{
        .{ .suffix = "value", .method = "setValue", .kind = .f32, .guard_bind_field = "value_sig" },
    }, .binds = &.{
        .{ .suffix = "value", .field = "value_sig", .kind = .f32, .level = .visual },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .f32 },
    } },
    .{ .name = "stepper", .Type = prism.Stepper, .kind_tag = 10, .ctor = &.{
        .{ .name = "step_count", .kind = .u32_as_usize },
        .{ .name = "current", .kind = .u32_as_usize },
    }, .setters = &.{
        .{ .suffix = "current", .method = "setCurrent", .kind = .u32_as_usize, .guard_bind_field = "step_sig" },
    }, .binds = &.{
        .{ .suffix = "step", .field = "step_sig", .kind = .u32, .level = .visual },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u32 },
    } },
    .{ .name = "calendar", .Type = prism.Calendar, .kind_tag = 11, .ctor = &.{
        .{ .name = "year", .kind = .u16 },
        .{ .name = "month", .kind = .u8 },
    }, .binds = &.{
        .{ .suffix = "day", .field = "day_sig", .kind = .u8, .level = .visual },
    } },
    .{ .name = "groupbox", .Type = prism.GroupBox, .kind_tag = 12, .ctor = &.{
        .{ .name = "title", .kind = .str },
        .{ .name = "child", .kind = .child },
    } },
    .{ .name = "mount", .Type = prism.Mount, .kind_tag = 13, .ctor = &.{
        .{ .name = "child", .kind = .child_opt },
    }, .setters = &.{
        .{ .suffix = "child", .method = "set", .kind = .child_opt },
    } },
    .{ .name = "canvas", .Type = prism.Canvas, .kind_tag = 14, .ctor = &.{
        .{ .name = "children", .kind = .children },
    } },
    .{ .name = "splitview", .Type = prism.SplitView, .kind_tag = 15, .ctor = &.{
        .{ .name = "first", .kind = .child },
        .{ .name = "second", .kind = .child },
    }, .setters = &.{
        .{ .suffix = "ratio", .method = "setRatio", .kind = .f32 },
    } },
    .{ .name = "windowleaf", .Type = prism.WindowLeaf, .kind_tag = 16, .ctor = &.{
        .{ .name = "handle", .kind = .u32 },
        .{ .name = "incarnation", .kind = .u32 },
    } },
    .{ .name = "tag", .Type = prism.Tag, .kind_tag = 17, .ctor = &.{
        .{ .name = "label", .kind = .str },
    } },
    .{ .name = "separator", .Type = prism.Separator, .kind_tag = 18, .ctor_fn = "initOriented", .ctor = &.{
        // `Separator.Orientation` is a module-level alias of `prism.Orientation` (separator.zig),
        // not a member nested in the `Separator` struct itself.
        .{ .name = "orientation", .kind = .u8_enum, .enum_name = "prism.Orientation" },
    } },
};

comptime {
    // Append-only stability (c-abi.md §12): a spec's `kind_tag` must equal its position in `specs`,
    // catching an accidental reorder/insert (which would silently renumber `Kind`'s ordinals) as a
    // compile error instead of a runtime surprise the generator would otherwise happily emit.
    for (specs, 0..) |spec, i| {
        if (spec.kind_tag != i) @compileError("spec.zig: '" ++ spec.name ++ "' kind_tag must equal its index (" ++
            "append-only — see spec.zig's module doc comment)");
    }
}
