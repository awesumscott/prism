//! The ONE table (c-abi.md §12): `tools/gen-cabi.zig` walks `specs` to emit `generated.zig`,
//! `include/prism_c.h`, and `bindings/csharp/Prism/Generated/*.cs`. This file is DATA only — no
//! generation logic lives here (that's the generator's job) so the table stays readable as a census.
//!
//! Coverage (red-team 01M1SKSW1W's census, corrected against the source — see the generator tasks'
//! final reports for the full classification table): the five slice-1 controls are FROZEN (`frozen =
//! true`) — their Zig export bodies and header/C# declarations are the generator's own verbatim
//! templates (`tools/gen-cabi.zig`'s `frozenZigBody` and siblings), never derived from `ctor`/`setters`/
//! `binds`/`callbacks` here; on a frozen entry those fields describe the template's real exports
//! exactly and drive the generated tests plus its descriptor mirrors (see `ControlSpec.frozen`). The
//! other 31 entries are fully
//! mechanical (`frozen = false`) and drive REAL generation: 14 landed first (01M1SKSW98) to prove every
//! ctor/bind/callback SHAPE the vocabulary expresses; 17 more landed in 01M1ST0DE (Badge, Tooltip,
//! NumericUpDown, Pagination, DatePicker, Card, Expander, Popup, DockPanel, UniformGrid, WrapPanel,
//! Rebar, ToolBar, TileBox, Image, TimePicker, ColorPicker) — the same shapes with different field
//! names, PLUS `CbKind.u8_u8`/`u8_enum` (new in this wave) for TimePicker's two-value and ColorPicker's
//! enum-valued `on_change`. 36 controls total (the full class-A census).
//!
//! 01M1ST0DX added 7 class-C **descriptor-array** controls — ComboBox, CompletionPopup, StatusBar,
//! PropertyGrid, RichText, TabControl, Grid (kind_tags 36-42) — via three NEW `ArgKind` members:
//! `items_str` (an arena-copied `[]const []const u8`), `items_struct` (an arena-copied, per-field-
//! converted array into a real Zig struct, via a generated `Prism<desc_name>` mirror), `items_track`
//! (Grid's own escape hatch for its `Track` tagged union).
//!
//! 01M1ST0DP/01M1ST0E4 (this wave) added class B (TextInput/TextArea/Console/Repl) and class D
//! (RadioButton/RemotePane/ScrollViewer) as FROZEN entries (kind_tags 43-49) — their real ctor-arg
//! shapes (a `*Signal(usize)`, a `CapSet`, an `Allocator`) have no mechanical rendering, so their real
//! export bodies live in `tools/frozen/<name>.zig.txt`, spliced in exactly like the five slice-1
//! controls (their `ctor` rows use the frozen-only `ArgKind.signal`/`.caps` — 01M28HAJA). `Tag.initClosable`
//! (a second ctor variant on the already-tabled mechanical `tag` entry) is a hand export in `cabi.zig`
//! directly — it needs no new Kind, so it never touches this table.
//!
//! 01M1SZMYSK landed the LAST 6 class-C controls — Accordion, TreeView, List, TableView, Breadcrumb,
//! ContextMenu (kind_tags 50-55) — all as FROZEN hand adapters rather than widening the mechanical
//! vocabulary for shapes only 1-2 controls each would ever use: Accordion needs a MUTABLE, retained
//! arena copy (`items_struct` already allocates mutable memory via `.alloc()`, so the real gap was
//! Accordion's own `_accordion` back-pointer dangling on a by-value return — worked around with a
//! fixup, same pattern as TreeView below) plus a real `bool` ctor arg (no ArgKind converts a wire `u8`
//! into one); TreeView/List/TableView all need an ALLOCATOR at construction; Breadcrumb/ContextMenu need
//! a per-item fn-pointer+cap descriptor (the new `prism_index_fn`, c-abi.md §4). ContextMenu's own
//! `buildSemNodes` had a SEPARATE dangling-self-pointer bug (its semantic-stub backing is entirely
//! self-referential, exactly the `Accordion._accordion` class of bug) — fixed in `context_menu.zig`
//! itself (made `pub`, re-run once the value settles at its final tree-owned address) and confirmed via
//! a real crash surfaced by combining ContextMenu with TableView in one tree. Three surfaces were FILED
//! out of that wave and have each landed since: ContextMenu submenus + the Repl/CompletionPopup seam
//! (ABI major 2, c-abi.md §9b/§4a) and TableView's control-column cell buttons (ABI major 4, §4b — the
//! `buttons` ctor arg + `prism_cell_fn`). Also
//! landed: the smaller omissions within the 7 earlier class-C controls (CompletionPopup.on_accept,
//! StatusBar.initWidths, PropertyGrid.selected/on_commit, via new hand exports beside their mechanical
//! entries) and Repl.on_eval (the new `prism_eval_fn` out-buffer convention — the one callback in this
//! ABI that returns data). 56 controls total in this table.

const std = @import("std");
const prism = @import("prism");

/// A constructor argument's wire shape. `u32_as_usize`: the control's real Zig-side field/param is
/// `usize` (a prism index type) but the C ABI narrows it to `uint32_t` — same convention as the
/// `prism_signal_u32_*` fix (cabi.zig: "u32 carries prism's usize indices"). `u8_enum`: a control's own
/// `Orientation`-shaped enum, cast through `CtorArg.enum_name` (every such enum's ordinals already
/// match the header's `prism_orientation`/etc. tags — `std.enums.fromInt` validates the tag, `enum_name` says
/// which enum, by source text, to validate/cast into). `child`/`child_opt`/`children`: `PrismControl*` handle(s), parented via
/// `cabi.parentOneChild`/`parentChildren`.
///
/// `items_str` (01M1ST0DX, c-abi.md §12 class-C): a `(const uint8_t* const* ptrs, const size_t* lens,
/// size_t n)` triple, arena-copied via `cabi.copyStrArray` into a tree-owned `[]const []const u8` —
/// covers a control whose real ctor takes a borrowed string array directly (`ComboBox`/`CompletionPopup`/
/// `StatusBar`'s `items`/`candidates`/`panes`). `items_struct`: a `(const Prism<CtorArg.desc_name>*
/// items, size_t n)` pair, arena-copied element-by-element per `CtorArg.desc_fields` into a real
/// `CtorArg.target_ty` array (`PropertyGrid`'s `{name,value}` rows, `RichText`'s `{text,fg,bg}` runs,
/// `TabControl`'s `{title,*Control}` pages — a `.child` field parents its handle exactly like a scalar
/// `.child` ctor arg). `items_track`: Grid's OWN escape hatch — `Track = union(enum){fixed:u16, auto,
/// star:u16}` is not a plain field-list struct (a `.items_struct` targets a Zig **struct**; converting
/// into a **union** needs a hand `switch`, not a per-field copy), so it gets a small purpose-built kind
/// instead of stretching `items_struct`'s vocabulary to cover a union — the wire mirror is always
/// `PrismGridTrack{ uint8_t kind; uint16_t v; }` (kind: 0=fixed,1=auto,2=star), converted via
/// `cabi.trackFromDesc`.
///
/// `usize` / `signal` / `caps` (01M28HAJA, mechanical rendering landed 01M28T65K): a bare `size_t`
/// (TableView's frozen `rows_n`), a `PrismSignal*` of kind `CtorArg.signal_kind` SUBSCRIBED to at
/// construction, and a `(const uint16_t* caps, size_t n)` cap set arena-duped and held for the control's
/// life (RemotePane's frozen `caps`). On a FROZEN entry these still just describe the template's real
/// export exactly (the generated ctor test is the proof — it calls that export with one argument per
/// `ctor` entry and fails to COMPILE on any mismatch); RadioButton's frozen `group` stays hand-written
/// because `RadioButton.init` only STORES the pointer (real subscription is the separate, error-returning
/// `bindGroup`, which the C ABI must never call — c-abi.md §6), which is NOT the mechanical `.signal`
/// contract below, so it can never convert.
///
/// On a MECHANICAL entry, `.signal` means the ctor itself establishes the subscription — ctor-time
/// `trySubscribe(&b.control, signal_level)` right after the Node reaches its stable arena address
/// (subscribing any earlier has no stable `&control` to give the signal; `emitZigCtor` mirrors
/// radiobutton.zig.txt's own hand shape exactly, `b` included — the body was just written, so
/// `const b = node.bodyOf(.<name>).?` re-states the known tag as a proven pointer rather than leaving
/// the C layer's one remaining unproven tagged-union access here, 01M2F8E5X), with a `PRISM_ERR_FULL`
/// status on a full subscriber
/// list and an unsubscribe ROLLBACK if the subsequent `tree.node_list.append` OOMs (so a construction
/// that ultimately fails never leaves a live subscription to a Node nobody holds). `signal_level`
/// (required on a mechanical `.signal` arg — mirrors `Bind.level`) says which invalidation the
/// subscription fires. No explicit teardown is ever emitted: this ABI has no per-control destroy (only
/// whole-tree `prism_tree_destroy`, which frees every Node/SignalNode it owns in one arena, together),
/// so a subscriber and its signal always share exactly one tree and die in the same instant — the
/// same-tree check above (mirroring BUG-1, 01M1TAHM6C) is what makes that atomic co-ownership hold: it
/// is the only way a subscriber could otherwise outlive its signal (or vice versa) in this ABI, by
/// smuggling a handle in from a DIFFERENT tree with its own destroy schedule, and it is refused before
/// the subscribe ever runs. A control needing to REBIND or explicitly unbind a signal later does not fit
/// `.signal` at all — model that as a `.binds` entry instead (which already has its own bind/unbind
/// exports and idempotent-rebind handling).
pub const ArgKind = enum { u8, u16, u32, u32_as_usize, f32, str, child, child_opt, children, u8_enum, items_str, items_struct, items_track, usize, signal, caps };

/// One field of an `items_struct` descriptor mirror — see `ArgKind`'s doc. `name` is both the mirror
/// struct's field-name stem (header/Zig/C#) AND the real target struct's field name (every current
/// control's real field name already matches the natural stem: `PropertyRow{name,value}`,
/// `RichTextRun{text,fg,bg}`, `TabPage{title,content}` — a table entry whose real field name ever
/// differed would need a second "target field name" column; not needed yet). `str` widens to a
/// `(const uint8_t* <name>_ptr, size_t <name>_len)` pair in the mirror, arena-copied on conversion.
/// `child` widens to a `PrismControl* <name>` handle, parented via `cabi.parentOneChild` on conversion
/// (exactly like a scalar `.child` ctor arg). `u8_enum` needs `enum_name` (see `CtorArg.enum_name`'s doc).
/// `caps` (01M28J533) widens to a `(const uint16_t* <name>_ptr, size_t <name>_len)` pair — the DESC-FIELD
/// twin of `ArgKind.caps`'s scalar `(caps, n)` set, arena-duped on conversion and held for the control's
/// life; TableView's per-CELL `invoke_caps` is its first consumer (a cap set is per cell, not per control,
/// so `prism_control_set_invoke_caps` structurally cannot carry it — see `tools/frozen/tableview.zig.txt`).
pub const DescFieldKind = enum { str, u8, u16, u32, f32, u8_enum, child, caps };
pub const DescField = struct {
    name: []const u8,
    kind: DescFieldKind,
    enum_name: ?[]const u8 = null,
    /// `u8_enum` only: the wire ordinal 0 (`default`) maps to `null` in a `?Enum` target field (an unset
    /// colour override); every other ordinal converts as usual.
    zero_is_null: bool = false,
    /// A C caller's contract for this field, emitted as a trailing comment on the header's typedef
    /// member (the header is the C caller's reference; the Zig/C# mirrors are consumed by generated
    /// code). One line, no comment delimiters.
    doc: ?[]const u8 = null,
};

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
    /// Required when `kind == .items_struct` or `.items_track` — the mirror type's name SUFFIX; the
    /// emitted C/Zig/C# type is `Prism<desc_name>` (e.g. `desc_name = "PropertyRow"` ⇒ `PrismPropertyRow`).
    /// `.items_track` always uses `"GridTrack"` (hardcoded in the generator — see `ArgKind`'s doc).
    desc_name: ?[]const u8 = null,
    /// Required when `kind == .items_struct` on a MECHANICAL entry — the real Zig type each descriptor
    /// element converts into, as source text (e.g. `"prism.PropertyRow"`). A frozen entry leaves it null:
    /// its template does its own conversion (TreeView's and ContextMenu's are recursive rebuilds, not a
    /// field-for-field copy), so there is no single target type to name.
    target_ty: ?[]const u8 = null,
    /// Required (and ONLY meaningful) when `kind == .items_struct` — the per-field conversion list, in
    /// mirror-struct field order.
    desc_fields: []const DescField = &.{},
    /// Optional: another ctor arg's `name` this arg's element count must match exactly (Grid's
    /// `placement` vs `children` — BUG-A, 01M1T2JKAH: a mismatched pair panics at the next layout, a
    /// multi-object `for` over unequal slices). The Zig side does not check it: the control's own `init`
    /// refuses a mismatch (Grid.init's `PlacementMismatch`), before any child commits (01M970B8F). The
    /// managed bindings use it to check the arrays' lengths on their side.
    parallel_to: ?[]const u8 = null,
    /// Required (and ONLY meaningful) when `kind == .signal` — which `prism_signal_<kind>_new` family the
    /// handle must come from (RadioButton's group is a `u32` signal carrying its `usize` index).
    signal_kind: ?BindKind = null,
    /// Required when `kind == .signal` on a MECHANICAL entry (same "frozen leaves it null" shape as
    /// `target_ty`) — the invalidation level the ctor-time `trySubscribe` passes, mirroring `Bind.level`.
    /// A frozen entry leaves it null: its template performs its own subscription (or, like RadioButton,
    /// deliberately does not — see `ArgKind`'s doc), never this generic post-construction subscribe.
    signal_level: ?InvalidationLevel = null,
    /// Optional INCLUSIVE upper bound on a scalar arg (TimePicker's hour 23, minute 59): a larger value is
    /// PRISM_ERR_ARG in PASS 0, never a clamp or a wrap (c-abi.md §5's out-of-range invariant, 01M970B8B).
    max: ?u32 = null,
    /// Optional: another scalar ctor arg's `name`; this arg must be strictly BELOW it (Stepper's `current`
    /// below `step_count`, Pagination's below `page_count`), else PRISM_ERR_ARG. A count of 0 counts as 1,
    /// the way the control's own `init` normalizes it.
    below: ?[]const u8 = null,
};

pub const BindKind = enum { str, u8, u32, f32 };
/// The invalidation level the control's own `bindX`/direct setter passes to `Scheduler` — recorded here
/// because the C ABI's bind path bypasses the control's own `bindX` method (c-abi.md §6: it must use
/// `trySubscribe`, the bool-returning twin, never the error-returning `subscribe` a real `bindX` calls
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
    /// The control's own method that detaches this bind (`prism_<ctrl>_unbind_<suffix>` calls it with no
    /// argument). A control with one bind and a generic `unbind()` takes the default; a control with several
    /// binds (Calendar's day, TimePicker's hour+minute) or a differently named one (TabControl's
    /// `unbindSelected`) names it. The generator checks it with `@hasDecl`.
    unbind_method: []const u8 = "unbind",
};

/// `u8_u8`: two `uint8_t` values (e.g. `TimePicker.on_change(hour, minute)`) — wire typedef
/// `prism_u8u8_fn`. `u8_enum`: one `uint8_t` tag carrying an enum's wire ordinal (e.g.
/// `ColorPicker.on_change(Color)`) — wire typedef `prism_u8enum_fn`. Unlike a ctor's `u8_enum` (which
/// checked-converts an INCOMING tag, since it could be garbage), the outgoing direction here needs no
/// checked conversion — the value is a real Zig enum already, `@backingInt`'d at the trampoline.
pub const CbKind = enum { bool_u8, u32, f32, u8_u8, u8_enum };
pub const Callback = struct {
    /// `prism_<ctrl>_on_<suffix>`.
    suffix: []const u8,
    /// The control's own callback FIELD (e.g. `"on_change"`).
    field: []const u8,
    kind: CbKind,
};

/// Kinds usable on a `Setter`. `u8`: any setter method taking a plain `u8` (checked/count/index-shaped), which is
/// exactly `TimePicker.setHour`/`setMinute`'s shape; the generated round-trip test asserts a rendered snapshot
/// diff. It is NOT a checked-enum setter — a control whose setter takes an actual enum (e.g.
/// `ColorPicker.setSelected(Color)`) does not fit any kind here and is left out (no `SetterKind.u8_enum` exists;
/// adding one is a vocabulary widening out of scope for this table's generator task).
///
/// `flag`: a bool crossing as `uint8_t` (0 = false, nonzero = true), `v != 0` into the method; C# surfaces
/// it as a `bool` property. A layout flag (word wrap) has no glyph-observable round trip on its own, so
/// the generated round-trip test degrades to the painted-only assertion.
pub const SetterKind = enum { f32, u32_as_usize, u8, flag, child_opt };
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
    /// Optional INCLUSIVE upper bound on the written value (TimePicker's hour 23, minute 59): a larger value is
    /// PRISM_ERR_ARG and leaves the control unchanged, where the control's own setter would wrap or clamp it.
    max: ?u32 = null,
    /// Optional: names a control field holding a count (`step_count`, `page_count`); the written value must be
    /// strictly below it, else PRISM_ERR_ARG with the control unchanged.
    below_field: ?[]const u8 = null,
};

/// How a generated setter/bind test observes that a value change actually RENDERED (not merely that
/// the control was invalidated — `painted == 1` proves only subscribe+invalidate). A property of the
/// control's render + semantic faces, recorded here because the test emitter cannot derive it.
pub const Observe = enum {
    /// The change alters glyphs `prism_tree_row_text` reads — a before/after row diff.
    glyphs,
    // Both recolor-only variants below first prove the RENDER — the surface's accent-inked cells moved
    // (`accentMask`) — because each one's model read-back passes without any paint (01M28T85G RISK 13).
    /// The change only recolors (row_text cannot see it), but each row is a semantic CHILD of the
    /// control and the value is which child carries `state.selected` — the test asserts exactly one
    /// direct child is selected and it is the changed index (List, TreeView, TableView).
    selected_row,
    /// The change only recolors and the control renders its whole value into one leaf with no child to
    /// address — the value is a typed `core.SemanticValue` on the control's own node (01M28M28Q), read
    /// back through `prism_tree_semantic` (Calendar, Stepper).
    typed_value,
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
    /// `true` for a hand-adapted control: `tools/gen-cabi.zig` emits its STORED verbatim template (Zig
    /// body / header block / C# P/Invoke block / C# wrapper class) instead of deriving one from the
    /// fields below — see the module doc comment. The fields below still describe the template's REAL
    /// exports exactly (01M28HAJA), and drive two things: the generated tests (the ctor test calls the
    /// template's `prism_<name>_new` with one argument per `ctor` entry, so a `ctor` that disagrees with
    /// the real signature fails to compile), and every `items_struct` descriptor mirror, which the
    /// generator alone defines for frozen and mechanical entries alike (a template consumes its
    /// `Prism<desc_name>`, never declares it — one definition, from this table).
    frozen: bool = false,
    /// The C# wrapper class (and file) name when it is not the bare name of `Type`: a frozen entry typed at a generic
    /// instantiation (TextInput/TextArea/Console/Repl, `@typeName` = `ConsoleTyped(...)`) names its alias here.
    cs_class: ?[]const u8 = null,
    /// The Zig-side constructor to call — `Type.init(...)` unless overridden (`Separator.initOriented`).
    ctor_fn: []const u8 = "init",
    ctor: []const CtorArg,
    setters: []const Setter = &.{},
    binds: []const Bind = &.{},
    callbacks: []const Callback = &.{},
    /// How the generated setter/bind tests observe a rendered change — see `Observe`.
    observe: Observe = .glyphs,
};

pub const specs = [_]ControlSpec{
    // ── slice 1 (frozen — c-abi.md §12) ────────────────────────────────────────────────────────────
    .{
        .name = "textblock",
        .Type = prism.TextBlock,
        .kind_tag = 0,
        .frozen = true,
        .ctor = &.{
            .{ .name = "text", .kind = .str },
        },
        .binds = &.{
            // 01M1TT63E: TextBlock's bind_text/unbind_text (frozen/textblock.zig.txt) already mirror the
            // mechanical Bind contract exactly (trySubscribe, the idempotent-rebind fix, invalidate at the
            // same level a real bindX would) — populated so the generic bind-repaint + cross-tree-signal
            // tests exercise the real hand-written export, not just the ctor.
            .{ .suffix = "text", .field = "text.sig", .kind = .str, .level = .measure, .unbind_method = "unbindText" },
        },
    },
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
        .{ .suffix = "value", .method = "setValue", .kind = .f32, .guard_bind_field = "range.b.sig" },
    }, .binds = &.{
        .{ .suffix = "value", .field = "range.b.sig", .kind = .f32, .level = .visual },
    } },
    .{ .name = "slider", .Type = prism.Slider, .kind_tag = 8, .ctor_fn = "initRange", .ctor = &.{
        .{ .name = "min", .kind = .f32 },
        .{ .name = "max", .kind = .f32 },
        .{ .name = "step", .kind = .f32 },
        .{ .name = "value", .kind = .f32 },
    }, .setters = &.{
        .{ .suffix = "value", .method = "setValue", .kind = .f32, .guard_bind_field = "range.b.sig" },
    }, .binds = &.{
        .{ .suffix = "value", .field = "range.b.sig", .kind = .f32, .level = .visual },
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
        .{ .name = "current", .kind = .u32_as_usize, .below = "step_count" },
    }, .setters = &.{
        .{ .suffix = "current", .method = "setCurrent", .kind = .u32_as_usize, .guard_bind_field = "idx.b.sig", .below_field = "idx.count" },
    }, .binds = &.{
        .{ .suffix = "step", .field = "idx.b.sig", .kind = .u32, .level = .visual, .unbind_method = "unbindStep" },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u32 },
    }, .observe = .typed_value },
    .{ .name = "calendar", .Type = prism.Calendar, .kind_tag = 11, .ctor = &.{
        .{ .name = "year", .kind = .u16 },
        .{ .name = "month", .kind = .u8 },
    }, .binds = &.{
        .{ .suffix = "day", .field = "day.sig", .kind = .u8, .level = .visual, .unbind_method = "unbindDay" },
    }, .observe = .typed_value },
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
    .{ .name = "windowleaf", .Type = prism.WindowLeaf, .kind_tag = 16, .ctor_fn = "fromRaw", .ctor = &.{
        .{ .name = "handle", .kind = .u32 },
        .{ .name = "incarnation", .kind = .u32 },
    } },
    .{ .name = "tag", .Type = prism.Tag, .kind_tag = 17, .ctor = &.{
        .{ .name = "label", .kind = .str },
    } },
    .{
        .name = "separator",
        .Type = prism.Separator,
        .kind_tag = 18,
        .ctor_fn = "initOriented",
        .ctor = &.{
            // `Separator.Orientation` is a module-level alias of `prism.Orientation` (separator.zig),
            // not a member nested in the `Separator` struct itself.
            .{ .name = "orientation", .kind = .u8_enum, .enum_name = "prism.Orientation" },
        },
    },

    // ── remaining class-A (mechanical, same shapes as the 14 above — 01M1ST0DE) ───────────────────────
    .{ .name = "badge", .Type = prism.Badge, .kind_tag = 19, .ctor = &.{
        .{ .name = "text", .kind = .str },
    } },
    .{ .name = "tooltip", .Type = prism.Tooltip, .kind_tag = 20, .ctor = &.{
        .{ .name = "text", .kind = .str },
    } },
    .{ .name = "numericupdown", .Type = prism.NumericUpDown, .kind_tag = 21, .ctor_fn = "initRange", .ctor = &.{
        .{ .name = "min", .kind = .f32 },
        .{ .name = "max", .kind = .f32 },
        .{ .name = "step", .kind = .f32 },
        .{ .name = "value", .kind = .f32 },
    }, .setters = &.{
        .{ .suffix = "value", .method = "setValue", .kind = .f32, .guard_bind_field = "range.b.sig" },
    }, .binds = &.{
        .{ .suffix = "value", .field = "range.b.sig", .kind = .f32, .level = .visual },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .f32 },
    } },
    .{ .name = "pagination", .Type = prism.Pagination, .kind_tag = 22, .ctor = &.{
        .{ .name = "page_count", .kind = .u32_as_usize },
        .{ .name = "current", .kind = .u32_as_usize, .below = "page_count" },
    }, .setters = &.{
        .{ .suffix = "page", .method = "setPage", .kind = .u32_as_usize, .guard_bind_field = "idx.b.sig", .below_field = "idx.count" },
    }, .binds = &.{
        .{ .suffix = "page", .field = "idx.b.sig", .kind = .u32, .level = .visual, .unbind_method = "unbindPage" },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u32 },
    } },
    // DatePicker: ctor only — like Calendar/WindowLeaf. Its `day` is bindable on the EMBEDDED
    // `Calendar` (`dp.calendar.day.sig`), not a field of `DatePicker` itself, so the generator (which
    // only sees `Type`'s OWN fields/decls via `@hasField`/`@hasDecl`) cannot bind or set it without a
    // hand adapter reaching through the composite — out of scope for the mechanical table.
    .{ .name = "datepicker", .Type = prism.DatePicker, .kind_tag = 23, .ctor = &.{
        .{ .name = "year", .kind = .u16 },
        .{ .name = "month", .kind = .u8 },
        .{ .name = "day", .kind = .u8 },
    } },
    .{ .name = "card", .Type = prism.Card, .kind_tag = 24, .ctor = &.{
        .{ .name = "title", .kind = .str },
        .{ .name = "child", .kind = .child },
    } },
    .{ .name = "expander", .Type = prism.Expander, .kind_tag = 25, .ctor = &.{
        .{ .name = "title", .kind = .str },
        .{ .name = "content", .kind = .child },
    } },
    .{ .name = "popup", .Type = prism.Popup, .kind_tag = 26, .ctor = &.{
        .{ .name = "child", .kind = .child },
    } },
    .{ .name = "dockpanel", .Type = prism.DockPanel, .kind_tag = 27, .ctor = &.{
        .{ .name = "children", .kind = .children },
    } },
    .{ .name = "uniformgrid", .Type = prism.UniformGrid, .kind_tag = 28, .ctor = &.{
        .{ .name = "children", .kind = .children },
    } },
    .{ .name = "wrappanel", .Type = prism.WrapPanel, .kind_tag = 29, .ctor = &.{
        .{ .name = "children", .kind = .children },
    } },
    .{ .name = "rebar", .Type = prism.Rebar, .kind_tag = 30, .ctor = &.{
        .{ .name = "children", .kind = .children },
    } },
    .{ .name = "toolbar", .Type = prism.ToolBar, .kind_tag = 31, .ctor = &.{
        .{ .name = "children", .kind = .children },
    } },
    // TileBox: ctor only (per the task body) — its mutable insert()/removeAt()/move()/setWeight()
    // grammar takes indices+weights, not a single settable value, so none of it fits Setter's shape.
    .{ .name = "tilebox", .Type = prism.TileBox, .kind_tag = 32, .ctor = &.{
        .{ .name = "orientation", .kind = .u8_enum, .enum_name = "prism.TileOrientation" },
    } },
    // Image: str ctor only (per the task body) — the `initSized` (w,h) variant is a distinct ctor_fn
    // the table's one-ctor-per-spec shape can't express alongside the plain `init`; omitted.
    .{ .name = "image", .Type = prism.Image, .kind_tag = 33, .ctor = &.{
        .{ .name = "alt", .kind = .str },
    } },

    // ── TimePicker / ColorPicker — the two on_change shapes needing the new CbKind members ───────────
    .{ .name = "timepicker", .Type = prism.TimePicker, .kind_tag = 34, .ctor = &.{
        .{ .name = "hour", .kind = .u8, .max = 23 },
        .{ .name = "minute", .kind = .u8, .max = 59 },
    }, .setters = &.{
        .{ .suffix = "hour", .method = "setHour", .kind = .u8, .guard_bind_field = "hour.sig", .max = 23 },
        .{ .suffix = "minute", .method = "setMinute", .kind = .u8, .guard_bind_field = "minute.sig", .max = 59 },
    }, .binds = &.{
        .{ .suffix = "hour", .field = "hour.sig", .kind = .u8, .level = .visual, .unbind_method = "unbindHour" },
        .{ .suffix = "minute", .field = "minute.sig", .kind = .u8, .level = .visual, .unbind_method = "unbindMinute" },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u8_u8 },
    } },
    // ColorPicker: no setter — `setSelected(Color)` takes a checked-enum value, which no `SetterKind`
    // expresses (see `SetterKind`'s doc comment); left out rather than widening the vocabulary.
    .{ .name = "colorpicker", .Type = prism.ColorPicker, .kind_tag = 35, .ctor = &.{
        .{ .name = "selected", .kind = .u8_enum, .enum_name = "prism.Color" },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u8_enum },
    } },

    // ── class-C: descriptor arrays (01M1ST0DX) — confirmed against source; see c-abi.md §12's
    // coverage paragraph for the per-control notes (init signature, mutability, what's omitted+filed).
    .{ .name = "combobox", .Type = prism.ComboBox, .kind_tag = 36, .ctor_fn = "initNamed", .ctor = &.{
        .{ .name = "name", .kind = .str },
        .{ .name = "items", .kind = .items_str },
    }, .setters = &.{
        .{ .suffix = "index", .method = "setIndex", .kind = .u32_as_usize, .guard_bind_field = "index.sig" },
    }, .binds = &.{
        .{ .suffix = "index", .field = "index.sig", .kind = .u32, .level = .visual, .unbind_method = "unbindIndex" },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u32 },
    } },
    // CompletionPopup: ctor only — `on_accept: ?*const fn(?*anyopaque, []const u8) void` doesn't fit any
    // CbKind (no `*Control` first arg, and a `[]const u8` payload needs a `prism_str_fn`-shaped typedef,
    // the sibling lane's region per the task's OUT section); left out rather than colliding with that
    // addition. Filed (01M1SZMYSK).
    .{ .name = "completionpopup", .Type = prism.CompletionPopup, .kind_tag = 37, .ctor = &.{
        .{ .name = "candidates", .kind = .items_str },
    } },
    // StatusBar: `.init(panes)` only — `initWidths(panes, widths)` is a distinct ctor_fn the table's
    // one-ctor-per-spec shape can't express alongside plain `init` (same reasoning as Image's omitted
    // `initSized`); filed (01M1SZMYSK).
    .{ .name = "statusbar", .Type = prism.StatusBar, .kind_tag = 38, .ctor = &.{
        .{ .name = "panes", .kind = .items_str },
    } },
    // PropertyGrid: ctor only — `selected` has no setter method (`?usize` field, no `setSelected`) and
    // `on_commit`'s `(row: usize, new_value: []const u8)` payload doesn't fit any CbKind; filed (01M1SZMYSK).
    .{ .name = "propertygrid", .Type = prism.PropertyGrid, .kind_tag = 39, .ctor = &.{
        .{ .name = "rows", .kind = .items_struct, .desc_name = "PropertyRow", .target_ty = "prism.PropertyRow", .desc_fields = &.{
            .{ .name = "name", .kind = .str },
            .{ .name = "value", .kind = .str },
        } },
    } },
    .{ .name = "richtext", .Type = prism.RichText, .kind_tag = 40, .ctor = &.{
        .{ .name = "runs", .kind = .items_struct, .desc_name = "RichTextRun", .target_ty = "prism.RichTextRun", .desc_fields = &.{
            .{ .name = "text", .kind = .str },
            .{ .name = "fg", .kind = .u8_enum, .enum_name = "prism.Color", .zero_is_null = true },
            .{ .name = "bg", .kind = .u8_enum, .enum_name = "prism.Color", .zero_is_null = true },
        } },
    }, .setters = &.{
        .{ .suffix = "wrap", .method = "setWrap", .kind = .flag },
    } },
    // TabControl: modeled as ONE `items_struct` (`PrismTabPage{title,content}`, `content` a `.child`
    // field parented per-item) rather than the task hypothesis's parallel titles/children arrays —
    // `TabControl.init` takes a single `[]const Page`, exactly what `items_struct` already produces
    // generically; parallel arrays would need a bespoke zip-into-`[]Page` ctor step no other control
    // needs. `selectTab(usize)` is the public setter (the real `setSelected` is private); no `on_change`
    // field exists on `TabControl` (confirmed from source) so no callback entry.
    .{ .name = "tabcontrol", .Type = prism.TabControl, .kind_tag = 41, .ctor = &.{
        .{ .name = "pages", .kind = .items_struct, .desc_name = "TabPage", .target_ty = "prism.TabPage", .desc_fields = &.{
            .{ .name = "title", .kind = .str },
            .{ .name = "content", .kind = .child },
        } },
    }, .setters = &.{
        .{ .suffix = "selected", .method = "selectTab", .kind = .u32_as_usize, .guard_bind_field = "selected.sig" },
    }, .binds = &.{
        .{ .suffix = "selected", .field = "selected.sig", .kind = .u32, .level = .measure, .unbind_method = "unbindSelected" },
    } },
    // Grid — the highest-value class-C item (c-abi.md §12): `Track` (a tagged union) needs `items_track`
    // (see `ArgKind`'s doc); `placement` (`GridPos{row,col}`, a plain struct — no real "conversion",
    // just a field-for-field copy) fits `items_struct` directly; `children` reuses the EXISTING
    // `.children` kind (parented via `cabi.parentChildren`, exactly like StackPanel/Canvas/DockPanel).
    // No setters/binds/callbacks: `Grid.init`'s own fields (`col_px`/`row_px`/spacing/theme) are all
    // resolved internally by measure, not caller-settable.
    .{ .name = "grid", .Type = prism.Grid, .kind_tag = 42, .ctor = &.{
        .{ .name = "cols", .kind = .items_track },
        .{ .name = "rows", .kind = .items_track },
        .{ .name = "children", .kind = .children },
        .{ .name = "placement", .kind = .items_struct, .parallel_to = "children", .desc_name = "GridPos", .target_ty = "prism.GridPos", .desc_fields = &.{
            .{ .name = "row", .kind = .u16 },
            .{ .name = "col", .kind = .u16 },
        } },
    } },

    // ── class B (hand adapters, 01M1ST0DP) — TextInput/TextArea/Console/Repl at their barrel-default
    // instantiations. Each is a fixed-capacity inline buffer + real key-handling, not table-mechanical
    // (a settable FIELD is what the mechanical Setter/Bind/Callback vocabulary expresses; these controls
    // need multi-step editing behavior no single setter call can replicate). `ctor = &.{}` here is
    // ACCURATE, not a placeholder: all four real ctors (`.init()`) are genuinely zero-arg — the frozen
    // template supplies the real body; this entry exists only to register the Kind + Node.body arm and
    // pass the generator's `@hasDecl(Type, "init")` comptime check.
    .{ .name = "textinput", .Type = prism.TextInput, .cs_class = "TextInput", .kind_tag = 43, .frozen = true, .ctor = &.{} },
    .{ .name = "textarea", .Type = prism.TextArea, .cs_class = "TextArea", .kind_tag = 44, .frozen = true, .ctor = &.{} },
    .{ .name = "console", .Type = prism.Console, .cs_class = "Console", .kind_tag = 45, .frozen = true, .ctor = &.{} },
    .{ .name = "repl", .Type = prism.Repl, .cs_class = "Repl", .kind_tag = 46, .frozen = true, .ctor = &.{} },

    // ── class D (hand adapters, 01M1ST0E4) — a ctor-arg shape with no mechanical rendering: a
    // *Signal(usize) bound at construction (RadioButton — the template trySubscribes it), a CapSet held
    // for the control's life (RemotePane), an Allocator + a child control (ScrollViewer). The frozen-only
    // `ArgKind.signal`/`.caps` (01M28HAJA) describe the first two exactly. RadioButton's `set_fg` is not a
    // `Setter` row (it writes the `fg` FIELD through a checked-enum convert — no `SetterKind` names either);
    // RemotePane's `set_projection` takes a byte string and `is_truncated` is a getter — neither is a
    // Setter/Bind/Callback shape. Their hand tests live in `cabi_test.zig`.
    .{ .name = "radiobutton", .Type = prism.RadioButton, .kind_tag = 47, .frozen = true, .ctor = &.{
        .{ .name = "label", .kind = .str },
        .{ .name = "index", .kind = .u32_as_usize },
        .{ .name = "group", .kind = .signal, .signal_kind = .u32 },
    }, .callbacks = &.{
        .{ .suffix = "change", .field = "on_change", .kind = .u32 },
    } },
    .{ .name = "remotepane", .Type = prism.RemotePane, .kind_tag = 48, .frozen = true, .ctor = &.{
        .{ .name = "handle", .kind = .u32 },
        .{ .name = "caps", .kind = .caps },
    } },
    // ScrollViewer: its C-visible ctor is just `(t, child_h)` — the
    // `Allocator` the real `ScrollViewer.init` needs never crosses the boundary (the frozen body supplies
    // `tree.arena.allocator()` internally), so `.child` renders it exactly, the same shape Border already
    // uses (01M1TT63E).
    .{ .name = "scrollviewer", .Type = prism.ScrollViewer, .kind_tag = 49, .frozen = true, .ctor = &.{
        .{ .name = "child", .kind = .child },
    } },

    // ── the last 6 class-C controls (hand adapters, 01M1SZMYSK) — kind_tags 50-55, PRISM_ABI_MINOR 5.
    // Each needed a MUTABLE retained arena copy, an allocator, a recursive rebuild, or a per-item cap the
    // mechanical CONVERSION doesn't express (per-control reasons in each frozen template's header comment)
    // — but every descriptor's WIRE shape is a plain `items_struct` field list, so each ctor below is
    // exact and its `Prism<desc_name>` mirror is generated from it (01M28HAJA; the templates consume it).
    // Breadcrumb/ContextMenu's `on_invoke` is not a `Callback` row: it registers the Node's `idx_cb`,
    // fired by `prism_<name>_activate`, not a control FIELD a trampoline writes. Accordion's `toggle`,
    // TableView's `click_header`, and the `key`/`move`/`open` exports are actions, not settable values.
    .{ .name = "accordion", .Type = prism.Accordion, .kind_tag = 50, .frozen = true, .ctor = &.{
        .{ .name = "sections", .kind = .items_struct, .desc_name = "SectionDesc", .desc_fields = &.{
            .{ .name = "title", .kind = .str },
            .{ .name = "content", .kind = .child, .doc = "parented; must not already belong to another parent/tree" },
        } },
        .{ .name = "single_expand", .kind = .u8 },
    } },
    .{ .name = "treeview", .Type = prism.TreeView, .kind_tag = 51, .frozen = true, .ctor = &.{
        .{ .name = "nodes", .kind = .items_struct, .desc_name = "TreeNodeDesc", .desc_fields = &.{
            .{ .name = "label", .kind = .str },
            .{ .name = "depth", .kind = .u8, .doc = "§3a: rows[0].depth == 0, each row at most one deeper than its predecessor, else prism_treeview_new is PRISM_ERR_ARG (01M28K41M)" },
            .{ .name = "expanded", .kind = .u8, .doc = "seed the initial expansion state" },
        } },
    }, .setters = &.{
        .{ .suffix = "cursor", .method = "setCursor", .kind = .u32_as_usize },
    }, .observe = .selected_row },
    // List: `init(alloc, items) !List` needs an allocator too, but (like ScrollViewer) the C-visible ctor
    // doesn't — `items` is a plain borrowed string array, exactly `.items_str`'s existing shape, no new
    // descriptor type (01M1TT63E). `bindSelected`/`unbindSelected` also mirror the mechanical Bind
    // contract (trySubscribe, idempotent rebind, hand invalidate) closely enough to populate `binds`.
    .{ .name = "list", .Type = prism.List, .kind_tag = 52, .frozen = true, .ctor = &.{
        .{ .name = "items", .kind = .items_str },
    }, .binds = &.{
        .{ .suffix = "selected", .field = "sel", .kind = .u32, .level = .visual, .unbind_method = "unbindSelected" },
    }, .observe = .selected_row },
    // TableView: cells cross as ONE flat row-major `items_str` (`cells_n == rows_n * cols_n`, checked by
    // the template), and `rows_n` is a bare `size_t` — the frozen-only `ArgKind.usize`. `buttons` is the
    // CONTROL-COLUMN surface (01M28J533): one descriptor per CELL, keyed by (row, col) — `Column.buttons`
    // is consumed by `TableView.init`'s own row build, so it is ctor data, never a post-construction
    // setter. PRISM_ABI_MAJOR 4 (a new ctor parameter, c-abi.md §4b).
    .{ .name = "tableview", .Type = prism.TableView, .kind_tag = 53, .frozen = true, .ctor = &.{
        .{ .name = "cols", .kind = .items_struct, .desc_name = "TableColumnDesc", .desc_fields = &.{
            .{ .name = "title", .kind = .str },
            .{ .name = "width", .kind = .u16 },
        } },
        .{ .name = "cells", .kind = .items_str },
        .{ .name = "rows_n", .kind = .usize },
        .{ .name = "buttons", .kind = .items_struct, .desc_name = "CellButtonDesc", .desc_fields = &.{
            .{ .name = "row", .kind = .u32, .doc = "the DATA row this cell button belongs to; a column's rows must be 0..k-1, each exactly once, else prism_tableview_new is PRISM_ERR_ARG (never a silently dropped cell)" },
            .{ .name = "col", .kind = .u32, .doc = "the column index; < cols_n, else PRISM_ERR_ARG" },
            .{ .name = "label", .kind = .str },
            .{ .name = "cap", .kind = .u16, .doc = "the cap gating THIS cell's .invoke action (0 = PUBLIC)" },
            .{ .name = "invoke_caps", .kind = .caps, .doc = "caps this cell PRESENTS on keyboard (Enter) activation, per cell -- mirrors Button.invoke_caps; a pointer click presents the viewer's own caps instead" },
        } },
    }, .setters = &.{
        .{ .suffix = "row_cursor", .method = "setRowCursor", .kind = .u32_as_usize },
    }, .observe = .selected_row },
    .{ .name = "breadcrumb", .Type = prism.Breadcrumb, .kind_tag = 54, .frozen = true, .ctor = &.{
        .{ .name = "segments", .kind = .items_struct, .desc_name = "SegmentDesc", .desc_fields = &.{
            .{ .name = "label", .kind = .str },
            .{ .name = "cap", .kind = .u16 },
        } },
    } },
    .{ .name = "contextmenu", .Type = prism.ContextMenu, .kind_tag = 55, .frozen = true, .ctor = &.{
        .{ .name = "items", .kind = .items_struct, .desc_name = "MenuItemDesc", .desc_fields = &.{
            .{ .name = "label", .kind = .str },
            .{ .name = "cap", .kind = .u16 },
            .{ .name = "is_separator", .kind = .u8 },
            .{ .name = "depth", .kind = .u8, .doc = "§3a: rows[0].depth == 0, each row at most one deeper than its predecessor, else prism_contextmenu_new is PRISM_ERR_ARG; a separator can't be a branch" },
            .{ .name = "id", .kind = .str, .doc = "01M296ERP: the row's author-assigned automation id (Enix's semantic-ui.md §Relocation) -- empty on an actable row means the wire sink withholds its verb (FLAG_BAD_ID), never a positional/derived id (PRISM_ABI_MAJOR 3)" },
        } },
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
