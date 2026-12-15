//! The prism C ABI (`c-abi.md`; the contract is `include/prism_c.h` — implement THAT file, byte
//! for byte in symbol names/signatures). A peer of `backends/`: imports `prism`/`prism_terminal`/
//! `prism_app` (`prism_win32` on Windows).
//!
//! **Split with `generated.zig` (c-abi.md §12):** this file owns the KIND-AGNOSTIC machinery — status
//! codes, opaque handles, callback typedefs, `Tree`/`SignalNode`, the generic control-surface exports
//! (`prism_control_set_user`/`set_role`/`set_name`/`set_id`/`set_state`/`set_observe_cap`/`add_action`/
//! `invoke`/`rect` — every one of these needs only `Node`'s COMMON fields + its `control()` method, never
//! a specific `Kind`), the four signals, the headless seam, and the run loop. `generated.zig` (the
//! generator's committed output, `tools/gen-cabi.zig` / `src/cabi/spec.zig`) owns `Kind`, `Node` (whose
//! `body` union grows one arm per control — the only reason this file can't own it too), and every
//! per-control constructor/setter/bind/callback export, INCLUDING the five slice-1 controls (regenerated
//! symbol-for-symbol from `spec.zig`'s frozen entries — c-abi.md §12). The two files import each other
//! (`generated.zig` needs `Tree`; this file needs `generated.Node` for `Tree.node_list` and `nodeOf`) —
//! a pointer-only circular `@import` compiles cleanly in Zig (verified 2026-09-05: neither struct embeds
//! the other by value, only behind a pointer, so there is no dependency-loop in type layout).
//!
//! Shape (c-abi.md §2): every handle the C caller holds is a pointer to a C-LAYER record we own —
//! `Node` for a control, `SignalNode` for a signal, `Tree` for the tree itself — never a raw
//! `*prism.Control`. `PrismTree`/`PrismControl`/`PrismSignal` are the OPAQUE types the header declares;
//! `treeOf`/`nodeOf`/`signalOf` recover the real record via a checked `@ptrCast`+`@alignCast`. A
//! `Node`/`SignalNode` lives in its tree's arena (stable address, freed only by `prism_tree_destroy`);
//! every GROWABLE buffer (a TextBlock's `set_text`, a renamed control's `name`/`id`, a control's
//! `invoke_caps`, a str signal's value) lives on the tree's GENERAL allocator instead, replaced via
//! `replaceBuf` — which stages the new copy in FRESH memory before releasing the old, so an input that
//! ALIASES the very buffer being replaced (`set_text(c, get_text(c))`) is always safe (c-abi.md §3).
//!
//! Every export returns a status code (`PRISM_OK`/`PRISM_ERR_*`) or a nullable handle (whose reason is
//! then readable via `prism_tree_last_error`); nothing panics on a checkable precondition and no Zig
//! error/panic/`[]const u8`/raw `*Control` crosses the boundary.

const std = @import("std");
const prism = @import("prism");
const prism_app = @import("prism_app");
const generated = @import("generated.zig");
const abi = @import("abi.zig");

// ── status codes (prism_c.h; `abi.Status` is the one definition the header is generated from) ──────
pub const PRISM_OK: i32 = @backingInt(abi.Status.ok);
pub const PRISM_ERR_NULL: i32 = @backingInt(abi.Status.err_null);
pub const PRISM_ERR_KIND: i32 = @backingInt(abi.Status.err_kind);
pub const PRISM_ERR_OOM: i32 = @backingInt(abi.Status.err_oom);
pub const PRISM_ERR_ARG: i32 = @backingInt(abi.Status.err_arg);
pub const PRISM_ERR_FULL: i32 = @backingInt(abi.Status.err_full);
pub const PRISM_ERR_STATE: i32 = @backingInt(abi.Status.err_state);
pub const PRISM_ERR_UNSUPPORTED: i32 = @backingInt(abi.Status.err_unsupported);
pub const PRISM_ERR_DENIED: i32 = @backingInt(abi.Status.err_denied);
pub const PRISM_ERR_NOT_FOUND: i32 = @backingInt(abi.Status.err_not_found);
pub const PRISM_ERR_TOO_SMALL: i32 = @backingInt(abi.Status.err_too_small);
pub const PRISM_ERR_IO: i32 = @backingInt(abi.Status.err_io);

pub const PRISM_ABI_MAJOR: u32 = 5; // 01M970B84: `key` in `prism_tree_key` and the three per-control `_key` exports is a
// keystroke in wire form (c-abi.md §9j); the C0 and U+F0xx command codes are gone. The break is semantic: the
// signatures stand, and an old caller's 0x0D is now `PRISM_ERR_ARG` and its 0xF002 is text. Minor resets to 0.
// Also semantic in major 5 (01M970B8B), each answered something milder before: an out-of-range `prism_treeview_set_cursor`,
// `prism_tableview_set_row_cursor` or `prism_tableview_click_header` is `PRISM_ERR_ARG`; `prism_control_set_state` with a bit
// beyond DISABLED|CHECKED|SELECTED|HOVERED is `PRISM_ERR_ARG` (HOVERED is known, not settable); `PrismPixelOptions.bevel_depth`
// above 1 is `PRISM_ERR_ARG`; a NULL pointer with a count is `PRISM_ERR_NULL` everywhere. (c-abi.md §9j lists them too.)
// (previous: major 4, 01M28J533: `prism_tableview_new` gains a `buttons` parameter (the
// control-column cell buttons, `PrismCellButtonDesc[]`, c-abi.md §4b). `Column.buttons` is consumed by
// `TableView.init`'s own row build, so the cell buttons are CONSTRUCTION data -- there is no
// post-construction setter that could carry them additively, and a second constructor beside this one
// would fork the control's ctor in a table (spec.zig) whose whole contract is one ctor row per control.
// An old caller's call site has the wrong ARITY against the new library, which is what a major bump is
// for. Minor resets to 0.
// major 3, minor 0 (01M296ERP): ContextMenu's PrismMenuItemDesc gains `id_ptr`/`id_len`
// (the row's author-assigned automation id, c-abi.md §9b, Enix's semantic-ui.md §Relocation) so a menu row's
// verb reaches the wire (FLAG_BAD_ID) at all -- UNLIKE `depth` below, this does NOT fit in the struct's
// tail padding: two more (ptr, len) fields GROW `sizeof(PrismMenuItemDesc)` (24 -> 40 on x86_64, 12 -> 20
// on i686 -- measured via @sizeOf on both targets), so an old caller's array stride is flat-out wrong
// against the new library, not merely reading a repurposed byte. Minor resets to 0.
// major 2, minor 0: ContextMenu's PrismMenuItemDesc gains a `depth`
// field -- in the struct's former tail padding, so no size or offset moves; the break is SEMANTIC (an old
// caller never writes that byte, so whatever it held reads as a depth, c-abi.md §9b) -- and TreeView's
// depth parse tightens to the strict §3a rule (a behavior change a caller could observe) -- both ride the
// SAME major bump so the ABI breaks once (01M28J4MT, 01M28K41M). Minor resets to 0 per the header's own
// rule ("major bumps on an incompatible change; minor on an additive one" -- prism_c.h).
// `include/prism_c.h` states these two numbers too; cabi_test.zig fails the build when they disagree
// (01M28T85G BUG 8 — the header once said minor 0 while this said 1).
pub const PRISM_ABI_MINOR: u32 = 3; // major 5, minor 3 (01M9VDHAT), see above.
// Also at 5.3 (A1, 01M9V871N), additive: `prism_control_set_fg/_bg/_set_elevation` (the style override on every kind, the legacy
// per-kind `set_fg`s unchanged), `prism_tableview_set_column_style/_set_header_style`, `prism_tabcontrol_set_selected_tab_style`,
// `prism_tree_set_system_colors` and the theme tag `PRISM_THEME_SYSTEM` = 5 (Y2: the host's own colours for the pixel seam; c-abi.md §9l),
// `prism_control_on_row_style`, `prism_themed_new/_new_colors`, `prism_control_set_mnemonics`, `prism_control_set_copy/_on_copy/
// _on_copied` and `prism_copy_put`.
// major 5, minor 2 (01M9VBGEE): a BEHAVIOR change, no new symbol -- arrows never move focus between controls (Tab and
// Shift+Tab only); `prism_tree_key` answers 0 for an arrow no control took, and a radio group is one Tab stop (c-abi.md §9).
// major 5, minor 1 (01M972P74): additive (c-abi.md §9j) -- `prism_tree_preedit`, `prism_tree_text_anchor`,
// `prism_tree_take_composition_cancel`: the pixel seam's IME composition. Three new symbols, nothing existing touched.
// (previous: major 5, minor 0 (01M970B84).)
// (previous: major 4, minor 11 (01M93SW0QV): additive (c-abi.md §9g) -- `prism_clipboard_set_text_ex(text, len, out_sent)`,
// the clipboard call that says whether its OK was confirmed (a native clipboard) or only sent (OSC 52, the browser).
// One new symbol, nothing existing touched: `prism_clipboard_set_text` answers PRISM_OK for both, as before.
// Also at minor 11 (01M93RDVZ): `prism_treeview_on_context(c, fn)`, the TreeView twin of `prism_tableview_on_context`,
// the same `prism_row_context_fn` with `row` the VISIBLE row (the index `prism_treeview_set_cursor` takes) or `PRISM_ROW_NONE`.
// (previous: major 4, minor 10 (01M8XMCPN): a BEHAVIOR change, no new symbol -- `prism_tree_run` with
// `PRISM_MODE_WINDOW` opens the desktop window in a library built with `-Ddesktop=wgz` (desktop-host.md; c-abi.md §9i);
// every other build still answers PRISM_ERR_UNSUPPORTED for it.
// (previous: major 4, minor 9 (01M8Y1HC6): a BEHAVIOR change, no new symbol -- `prism_tree_key` routes an
// arrow through `FocusRing.handleArrow` (the control's `on_keystroke` is the claim, a text caret keeps its edge, else the
// ring moved; minor 2 later made a decline answer 0 and never move the ring) and `prism_tree_run` passes `raw_arrows` to the loop ("an arrow never moves focus")
// instead of a hook that offered the arrow to the control (c-abi.md §9; rendering-projections.md "Arrow keys").
// (previous: major 4, minor 8 (review of 01M8XMBKG): `prism_tree_set_context_synthesis(t, on)`,
// additive (c-abi.md §9h) -- the switch for the router's context synthesis, so a host that reports kind 5 and
// forwards the secondary button makes one request per gesture. One new symbol, nothing existing touched.
// (previous: major 4, minor 7 (01M8XMBKFP): the context request, additive (c-abi.md §9h) --
// `prism_tableview_on_context(c, fn)` with `prism_row_context_fn` and `PRISM_ROW_NONE`; and two existing inputs became
// valid with no symbol of their own: `prism_tree_pointer_event` kind 5 (`context`, 01M8XMBKD) and the Menu-key chord
// (`Key.context_menu`, 01M8XMBKDK / 6f8c77c) through `prism_tree_key`. Also at this minor, with no symbol:
// `PrismPixelOptions.hover_mix` (01M8QEP4J) in the first former `_pad2` byte; an older library ignores it.
// (previous: major 4, minor 6 (01M8X8EN5): the OS clipboard, additive (c-abi.md §9g) --
// `prism_clipboard_set_text(text, len)`: one new symbol, nothing existing touched.
// (previous: major 4, minor 5 (01M8SDEFG): word wrap, additive (c-abi.md §9f) --
// `prism_textblock_set_wrap` / `prism_richtext_set_wrap` (a `uint8_t` flag through the controls' `setWrap`, which
// invalidates measure). Two new symbols, nothing existing touched.)
// (previous: major 4, minor 4 (01M8QSBE5): the pointer stream over the pixel seam, additive
// (c-abi.md §9d) — `prism_tree_pointer_event` (kind, button, buttons mask, mods, caps; flags and hit out),
// `prism_tree_pointer_wheel` and `prism_tree_release_input`; `enum prism_pointer_kind`/`prism_pointer_button`/
// `prism_wheel_unit` and the `PRISM_BUTTONS_*`/`PRISM_POINTER_*` bits are generated from the prism types.
// Three new symbols, nothing existing touched.
// (previous: major 4, minor 3 (01M8QEP4D): the pixel seam's keyboard and Image pixels,
// additive (c-abi.md §9e) — `prism_tree_key_edge`/`prism_tree_host_focus` cross physical key edges (and a
// focus loss that releases held keys), `prism_image_set_pixels`/`_clear_pixels` borrow a host buffer for an
// `Image`; `enum prism_key` is generated from `prism.Key`. Four new symbols, nothing existing touched.
// (previous: major 4, minor 2 (01M2M8MQ7): the pixel seam's remaining two
// knobs, both additive (c-abi.md §9d) — `prism_tree_pointer_move` routes the host's pointer MOVES
// (the half of the device that is not a click) through `OverlayLayer.pointerMove`, and
// `prism_tree_layout_px_opts` takes a VERSIONED `PrismPixelOptions` (`struct_size` first, §10a) so a
// host can supply its own palette, its own box metrics, its display's DPI and a font selection
// instead of only a preset tag. `prism_tree_layout_px` is retained and forwards to it, so an ABI-4.1
// caller links and runs unchanged.
// major 4, minor 1 (01M1TT63N): the HOST-EMBED pixel seam
// (c-abi.md §9c) — `prism_tree_layout_px`/`_frame_px` render the tree into a tree-owned truecolor
// `PixelSurface`, `prism_tree_pixels` borrows that buffer for a host to blit into a window IT owns, and
// `prism_tree_pointer` routes the host's OWN pointer device through `hit_test.pointerDown`. Purely
// additive: four new symbols, no existing signature or struct touched, so an ABI-4.0 caller links and
// runs unchanged — which is exactly the case §10a's major/minor split exists to express.
// major 2, minor 3 (01M28TCAF): `prism_tree_semantic` projects the
// forest — `root` with `tree.overlay` floating above it, each entry behind a `layer` record (stream
// version 2, c-abi.md §10) — and `prism_tree_key`'s key owner is the topmost entry WITH an `on_keystroke`, so a
// key-transparent entry pushed over an open menu no longer hands the keys back to the focus ring.
// major 2, minor 2 (01M28T85G): the semantic stream carries its own
// format version in-band (byte 1 — `SemanticWire.WIRE_VERSION`, c-abi.md §10), so from here on a stream
// layout change is signaled IN the stream and every reader since fails closed on a version it doesn't
// know, rather than riding this number; a ContextMenu owns the keyboard as the topmost overlay entry
// (`prism_control_set_invoke_caps` grants its keyboard caps); a focused Repl is offered Tab before the
// focus ring cycles.
// major 2, minor 1: (01M28M28Q) `prism_tree_semantic`'s per-event stream gained a trailing typed-value
// field (`core.SemanticValue`/`ValueTag` — wire_sink.zig).
// major 2, minor 0: PrismMenuItemDesc.depth + the submenu cascade
// (prism_contextmenu_open/_open_submenu/_close_submenu, one child Node per branch row, reused); the §3a
// depth-sequence rule shared by TreeView + ContextMenu (cabi.checkDepthSeq); the §4a PrismStrSink
// variable-count string convention (prism_strsink_push) + its first consumer, Repl's popup-completion
// seam (prism_repl_on_candidates/_popup, a Repl-owned CompletionPopup Node) and suffix seam
// (prism_repl_on_complete, reusing prism_eval_fn's shape) — the core Repl hooks on_candidates/on_complete
// now carry (*Control, prefix, ctx) like on_eval, migrating every in-tree caller off a ctx-less prefix-only
// callback (01M28J4MT/01M28K41M/01M28J4W2/01M28K4A8).
/// Capacity of a Repl node's `eval_out_buf` scratch buffer (01M1SZMYSK) — the ONLY callback shape in
/// this ABI that returns data (`Repl.on_eval: ?[]const u8`) needs an out-buffer convention: the C
/// callback writes its result into a TREE-owned buffer of this size and reports how many bytes, rather
/// than returning an owned pointer across the boundary (c-abi.md §2's "no allocation crosses the
/// boundary" invariant). 4096 comfortably covers a REPL's single-line eval result; a longer one is
/// truncated (the callback's own `out_cap` tells it the limit, same convention as `prism_tree_row_text`).
pub const PRISM_EVAL_OUT_CAP: usize = abi.EVAL_OUT_CAP;
pub const PRISM_MAX_ACTIONS: usize = abi.MAX_ACTIONS;
pub const PRISM_CAP_PUBLIC: u16 = 0;
/// `prism_tree_semantic`'s in-band stream format version (byte 1 = `0x80 | this`; c-abi.md §10) — the
/// library's own `SemanticWire.WIRE_VERSION`, stated in the header as `PRISM_SEM_WIRE_VERSION` and held
/// equal to it by cabi_test.zig.
pub const PRISM_SEM_WIRE_VERSION: u32 = prism.SemanticWire.WIRE_VERSION;
pub const PRISM_SEM_FLAG_TRUNCATED: u8 = prism.SemanticWire.FLAG_TRUNCATED;
pub const PRISM_SEM_FLAG_BAD_ID: u8 = prism.SemanticWire.FLAG_BAD_ID;

// ── opaque handles (prism_c.h) ─────────────────────────────────────────────────────────────────────
pub const PrismTree = opaque {};
pub const PrismControl = opaque {};
pub const PrismSignal = opaque {};
/// New in ABI major 2 (c-abi.md §4a) — a variable-count string result's tree-owned, reused sink; see
/// `StrSinkNode`, `prism_strsink_push`.
pub const PrismStrSink = opaque {};

// ── callbacks (prism_c.h) ──────────────────────────────────────────────────────────────────────────
pub const PrismActionFn = *const fn (?*PrismControl, ?*anyopaque) callconv(.c) void;
pub const PrismBoolFn = *const fn (?*PrismControl, u8, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 1 (c-abi.md §12): the on_change shape for a usize-valued control (Stepper,
/// Pagination, …) — `usize`'s wire width is `uint32_t` (header note: "u32 carries prism's usize
/// indices"), matching `prism_signal_u32_*`.
pub const PrismU32Fn = *const fn (?*PrismControl, u32, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 1: the on_change shape for an f32-valued control (Slider, ScrollBar, NumericUpDown, …).
pub const PrismF32Fn = *const fn (?*PrismControl, f32, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 2 (01M1ST0DE): the on_change shape for a two-`u8`-valued control (TimePicker's
/// hour+minute — the shape doesn't fit any single-value `CbKind`, hence this new one).
pub const PrismU8U8Fn = *const fn (?*PrismControl, u8, u8, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 2: the on_change shape for an enum-valued control (ColorPicker's `Color`) — the tag
/// crosses as `uint8_t` like every enum off the boundary (c-abi.md §5), but UNLIKE an incoming ctor arg
/// this direction needs no `std.enums.fromInt` check: the value is a real Zig enum already (produced
/// internally by the control), so the trampoline just `@backingInt`s it.
pub const PrismU8EnumFn = *const fn (?*PrismControl, u8, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 3 (01M1ST0DP): the on_change/on_submit shape for a str-VALUED hook (TextInput's
/// on_change/on_submit, Console's on_submit) — `(control, ptr, len, user)`, the same never-NUL-terminated
/// `(ptr, len)` UTF-8 convention every string crosses the boundary with (c-abi.md §3). `ptr` is NULL when
/// `len == 0` (an empty string), matching `sliceOf`'s own convention on the way IN.
pub const PrismStrFn = *const fn (?*PrismControl, ?[*]const u8, usize, ?*anyopaque) callconv(.c) void;
pub const PrismTickFn = *const fn (?*anyopaque) callconv(.c) void;
/// New in ABI minor 5 (01M1SZMYSK): the per-ITEM invoke shape for a control whose interactive unit is a
/// single item rather than the whole control (a Breadcrumb segment, a ContextMenu entry) — `(control,
/// item_index, user)`. One callback registered per CONTROL; the index tells the caller which item fired.
pub const PrismIndexFn = *const fn (?*PrismControl, u32, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 5: the per-item shape for a hook that ALSO carries a str payload keyed by an index
/// (PropertyGrid's `on_commit(row, new_value)`) — `(control, index, ptr, len, user)`, the same
/// never-NUL-terminated `(ptr, len)` convention every string crosses the boundary with.
pub const PrismIndexStrFn = *const fn (?*PrismControl, u32, ?[*]const u8, usize, ?*anyopaque) callconv(.c) void;
/// New in ABI major 4 (01M28J533): the per-CELL invoke shape for a control whose interactive unit is
/// addressed by a (row, column) PAIR rather than by one index — TableView's control-column cell buttons,
/// its first and only consumer. `PrismIndexFn` structurally cannot carry this: one `u32` names one
/// position in one sequence, and a cell's identity is two coordinates in a grid (packing them into one
/// word would make every consumer un-pack a convention the header would then have to define and every
/// binding re-implement). One callback registered per CONTROL, exactly like `PrismIndexFn`; `row` is the
/// DATA row the caller supplied (invariant under the table's own sort), `col` the column index.
/// New in ABI minor 7 (01M8XMBKFP): TableView's context request. `row` is the DATA row or `PRISM_ROW_NONE`; `x`, `y` a
/// point in the root's layout space that `prism_contextmenu_open` takes unchanged.
pub const PrismRowContextFn = *const fn (?*PrismControl, u32, u16, u16, ?*anyopaque) callconv(.c) void;
/// `row` of a `PrismRowContextFn` when no row was asked about (the header, below the rows, an empty table).
pub const PRISM_ROW_NONE: u32 = abi.ROW_NONE;
pub const PrismCellFn = *const fn (?*PrismControl, u32, u32, ?*anyopaque) callconv(.c) void;
/// New in ABI minor 3 (5.3, A1): a style as three bytes, 0 meaning unset in each: `fg`/`bg` a `prism_color`
/// (0 = default = unset), `elevation` a `prism_elevation` (0 = unset, 1 flat, 2 raised, 3 recessed). The row-style
/// callback's out parameter; it arrives all zero.
pub const PrismStyle = extern struct { fg: u8 = 0, bg: u8 = 0, elevation: u8 = 0, _pad: u8 = 0 };
/// `prism_control_on_row_style`'s hook: `row` is the List's row index, the TableView's DATA row (as supplied at
/// construction, right under a sort) or the TreeView's VISIBLE row; fill `*out` (a byte that is not a valid colour or
/// elevation reads as unset). Called while the control draws, so it must be quick and must not touch the tree.
pub const PrismRowStyleFn = *const fn (?*PrismControl, u32, ?*PrismStyle, ?*anyopaque) callconv(.c) void;
/// The writer a `PrismCopyFn` fills through `prism_copy_put`; valid only inside that call.
pub const PrismCopyOut = opaque {};
/// `prism_control_on_copy`'s hook: write the text for the copy chord with `prism_copy_put`.
pub const PrismCopyFn = *const fn (?*PrismControl, ?*PrismCopyOut, ?*anyopaque) callconv(.c) void;
/// `prism_control_on_copied`'s hook: `result` is `prism_clipboard_result` (0 ok, 1 sent, 2 unsupported, 3 failed).
pub const PrismCopiedFn = *const fn (?*PrismControl, u8, ?*anyopaque) callconv(.c) void;
/// The one record a copy callback writes through (`Tree.copy_out`): open only while the callback runs.
pub const CopyOut = struct {
    writer: ?*std.Io.Writer = null,
    failed: bool = false,
};
/// New in ABI minor 5: Repl's `on_eval` — the one callback in this ABI that RETURNS data. `in`/`in_len`
/// carry the submitted command; the callback writes its result (if any) into the caller-provided
/// `out`/`out_cap` (a tree-owned scratch buffer, `PRISM_EVAL_OUT_CAP` bytes — see its doc) and sets
/// `*out_len` to the bytes written (clamped to `out_cap` by the trampoline, mirroring
/// `prism_tree_row_text`'s "needed vs fit" split), returning 1 if it produced output or 0 for none.
pub const PrismEvalFn = *const fn (?*PrismControl, ?[*]const u8, usize, ?[*]u8, usize, ?*usize, ?*anyopaque) callconv(.c) u8;
/// New in ABI major 2 (c-abi.md §4a): a callback returning a VARIABLE NUMBER of strings (Repl's
/// `on_candidates` — the first, and so far only, consumer). `prism_eval_fn`'s out-buffer caps both the
/// count and the bytes and cannot be retried for a bigger buffer without re-running the caller's code, so
/// this shape hands the callback an opaque, tree-owned `PrismStrSink` it pushes each string into
/// (`prism_strsink_push`) and returns 1 to commit what it pushed or 0 for "no result" — see `StrSinkNode`.
pub const PrismStrListFn = *const fn (?*PrismControl, ?[*]const u8, usize, ?*PrismStrSink, ?*anyopaque) callconv(.c) u8;

/// `PrismRunOptions` (prism_c.h): opens with `struct_size` so a field can be added later without an ABI
/// break (`prism_tree_run` rejects an unrecognized size). Field order/types reproduce the header's
/// documented x86-64 layout exactly (comptime-asserted below) — names need not match (only layout does)
/// but are kept identical for readability.
pub const PrismRunOptions = extern struct {
    struct_size: u32,
    mode: u8,
    _pad0: u8 = 0,
    width: u16,
    height: u16,
    raw_arrows: u8,
    _pad1: [5]u8 = .{ 0, 0, 0, 0, 0 },
    quit_keys_ptr: ?[*]const u8,
    quit_keys_len: usize,
    title_ptr: ?[*]const u8,
    title_len: usize,
    on_tick: ?PrismTickFn,
    tick_user: ?*anyopaque,
};
comptime {
    // The header documents this layout ONLY for a 64-bit target (Linux and Windows alike); a 32-bit
    // build would naturally get a smaller struct (narrower pointers/usize), which is fine — the
    // assert only pins the case the header actually promises a number for.
    if (@sizeOf(usize) == 8 and @sizeOf(PrismRunOptions) != 64) {
        @compileError("PrismRunOptions must be exactly 64 bytes on a 64-bit target (prism_c.h's documented layout) — check field order/padding");
    }
}

// ── verb/role/color/orientation/run-mode tag validation ────────────────────────────────────────────
// A garbage tag off the boundary is a status code, never `@fromBackingInt` (c-abi.md §5): every checked
// conversion is `std.enums.fromInt(E, tag) orelse <PRISM_ERR_ARG>`. `prism.Verb`/`prism.Role`/`prism.Color`/
// `prism.Orientation` ARE the ordinals the header's enums are generated from, so it serves every enum here —
// INCLUDING each new control's own `Orientation`-shaped enum (`generated.zig`'s per-control ctors call it with
// their own type).

/// The tag sets that cross as `uint8_t` (`abi.zig` holds the definitions and their docs; the header's enums are generated
/// from them). `RunModeTag` tells a garbage run mode (`PRISM_ERR_ARG`) from a recognized-but-unsupported one.
pub const RunModeTag = abi.RunModeTag;
pub const ThemeTag = abi.ThemeTag;
pub const FontTag = abi.FontTag;

/// `PrismPixelOptions.flags` bits (`abi.PixelOpt`): which OPTIONAL groups of the struct the caller filled in. An unknown
/// bit is `PRISM_ERR_ARG`, the same rule §5 applies to a garbage enum tag.
pub const PRISM_PIXEL_OPT_COLORS: u32 = @bitCast(abi.PixelOpt{ .colors = true });
pub const PRISM_PIXEL_OPT_METRICS: u32 = @bitCast(abi.PixelOpt{ .metrics = true });
const PIXEL_OPT_KNOWN: u32 = abi.PixelOpt.known_mask;

/// `PrismPixelOptions` (prism_c.h, c-abi.md §9d) — the host-embed pixel seam's caller-supplied theme +
/// metrics, opening with `struct_size` exactly as `PrismRunOptions` does (§10a) so the palette, the box
/// model and the font selection can each gain a field later without an ABI break. `colors` is in
/// `core.ColorToken` declaration order, the same order `PixelTheme.color` switches on, so the two can
/// never be transcribed out of step (a comptime block below pins it).
///
/// Unlike `PrismRunOptions` this struct holds NO pointers and no `usize`, so its layout is identical on
/// 32- and 64-bit targets — the size assert below therefore pins one number for every target rather
/// than only the 64-bit one, and a `struct_size` written by a 32-bit caller matches a 64-bit library's.
pub const PrismPixelOptions = extern struct {
    struct_size: u32,
    /// `PRISM_PIXEL_OPT_*` bitset; unknown bits are `PRISM_ERR_ARG`.
    flags: u32 = 0,
    /// `ThemeTag` — the BASE preset. Supplies the palette, and the box metrics, that the two optional
    /// groups then override; with neither group set this reproduces `prism_tree_layout_px` exactly.
    theme: u8 = 0,
    /// `FontTag` — which built-in bitmap face to measure and draw with.
    font: u8 = 0,
    /// Integer glyph replication, 1..`pixel_surface.max_font_scale`; 0 is read as 1. Above the max is
    /// `PRISM_ERR_ARG` rather than a silent clamp — a host that asked for 8x and got 4x would lay its
    /// window out for the size it asked for.
    font_scale: u8 = 0,
    _pad0: u8 = 0,
    /// The display's DPI. 0 means `PixelMetrics.reference_dpi` (96) — i.e. no scaling. Otherwise the
    /// resolved box metrics are `PixelMetrics.scaledFor(dpi)`, which is the same per-field rescale
    /// `win32.zig`'s DPI-aware window does. This scales the BOX MODEL only; the bitmap face has no
    /// continuous size, so glyph scale is `font_scale`'s job and a host doing DPI properly sets both.
    dpi: u16 = 0,
    _pad1: u16 = 0,
    /// `PRISM_PIXEL_OPT_COLORS`: the eight role colors as `0x00RRGGBB`, in `core.ColorToken` order —
    /// bg, fg, accent, danger, hover, border, bevel_light, bevel_dark.
    colors: [abi.PIXEL_COLORS]u32 = @splat(0),
    /// `PRISM_PIXEL_OPT_METRICS`: the `core.PixelMetrics` box model, in device pixels at the REFERENCE
    /// DPI (96) — `dpi` above rescales them, so a caller writes one set of numbers whatever the display.
    control_pad: u16 = 0,
    control_gap: u16 = 0,
    bevel_width: u16 = 0,
    border_radius: u16 = 0,
    focus_ring_inset: u16 = 0,
    focus_ring_width: u16 = 0,
    button_pad_h: u16 = 0,
    button_pad_v: u16 = 0,
    checkbox_box_px: u16 = 0,
    scrollbar_thick: u16 = 0,
    /// A MODE (0 = solid edge, 1 = gradient), not a length — carried through `scaledFor` unscaled.
    bevel_depth: u8 = 0,
    /// How far a hovered Button/Checkbox/RadioButton face mixes toward the `hover` role, over 255
    /// (`PixelMetrics.hover_mix`); 0 = no hover face. Takes the first `_pad2` byte, so the layout and size
    /// are unchanged and a caller built before it existed (zeroed there) gets 0 = the face it always had. New at
    /// ABI minor 7: an older library ignores the byte, so a caller that needs the face checks the minor.
    /// Only read with PRISM_PIXEL_OPT_METRICS; the presets carry prism's default (64).
    hover_mix: u8 = 0,
    _pad2: [2]u8 = .{ 0, 0 },
};
comptime {
    // No pointer or usize field, so this is the size on EVERY target the library builds for, and the
    // header can state one number. A field added in the tail padding would not move it — which is the
    // one growth this struct must NOT accept silently, since `struct_size` is how a caller's version is
    // recognized; anything added here goes AFTER `_pad2` and grows the number.
    if (@sizeOf(PrismPixelOptions) != 72) {
        @compileError("PrismPixelOptions must be exactly 72 bytes on every target (prism_c.h's documented layout) — check field order/padding");
    }
    // `colors` is indexed by `ColorToken`'s ordinal on both sides of the boundary. Driven by the enum
    // itself so a role added to the vocabulary fails HERE rather than silently reading a neighbour's
    // color — the same guard shape `pixel_surface.zig`'s `pixelThemeFrom` convergence block uses.
    const tok_values = @typeInfo(prism.ColorToken).@"enum".field_values;
    if (tok_values.len != 8) @compileError("PrismPixelOptions.colors was 8 entries; core.ColorToken has a different count now — an array size change is NOT additive: bump PRISM_ABI_MAJOR (the header and C# follow abi.PIXEL_COLORS)");
    for (tok_values, 0..) |value, i| {
        if (value != i) @compileError("core.ColorToken ordinals are no longer 0..7 in declaration order — PrismPixelOptions.colors indexes by them");
    }
}

// ── small helpers ───────────────────────────────────────────────────────────────────────────────────
pub inline fn treeOf(p: ?*PrismTree) ?*Tree {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
pub inline fn nodeOf(p: ?*PrismControl) ?*generated.Node {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
pub inline fn signalOf(p: ?*PrismSignal) ?*SignalNode {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
pub inline fn sinkOf(p: ?*PrismStrSink) ?*StrSinkNode {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
/// §3a's ONE validation rule for a flat pre-order, depth-tagged descriptor array (`rows[0].depth == 0`
/// and `rows[i].depth <= rows[i-1].depth + 1`, else the whole array is malformed): shared by every
/// recursive-descriptor control (TreeView's `PrismTreeNodeDesc`, ContextMenu's `PrismMenuItemDesc`) so the
/// one encoding has exactly one implementation of its own check, rather than each control re-deriving it
/// (01M28K41M found TreeView's own inline version was laxer in two directions). `+|` (saturating add)
/// guards a `depth == 255` row from wrapping the comparison rather than correctly rejecting anything
/// deeper. `comptime depth_field` lets one function serve both descriptor structs without a shared
/// interface — Zig has none to spare here (both are `extern struct`s owned by their own frozen template).
pub fn checkDepthSeq(comptime T: type, descs: []const T, comptime depth_field: []const u8) bool {
    if (descs.len == 0) return true;
    if (@field(descs[0], depth_field) != 0) return false;
    var i: usize = 1;
    while (i < descs.len) : (i += 1) {
        if (@field(descs[i], depth_field) > @field(descs[i - 1], depth_field) +| 1) return false;
    }
    return true;
}
/// The one shape every `(ptr, len)` pair crossing the boundary is read through: `len == 0` is the empty
/// slice whatever `ptr` is, `ptr == NULL` with `len > 0` is `error.Null` (c-abi.md §7: "NULL with a count is
/// NULL"). There is no unchecked form, so no caller can forget the guard.
pub inline fn sliceOf(ptr: ?[*]const u8, len: usize) error{Null}![]const u8 {
    if (len == 0) return &.{};
    return (ptr orelse return error.Null)[0..len];
}
pub inline fn sliceOfU16(ptr: ?[*]const u16, len: usize) error{Null}![]const u16 {
    if (len == 0) return &.{};
    return (ptr orelse return error.Null)[0..len];
}
pub inline fn sliceOfControls(ptr: ?[*]const ?*PrismControl, len: usize) error{Null}![]const ?*PrismControl {
    if (len == 0) return &.{};
    return (ptr orelse return error.Null)[0..len];
}
/// The one error-to-status mapping every fallible path shares (c-abi.md §1): `Null` is PRISM_ERR_NULL,
/// `OutOfMemory` is PRISM_ERR_OOM, anything else is a rejected argument.
pub fn statusOf(err: anyerror) i32 {
    return switch (err) {
        error.Null => PRISM_ERR_NULL,
        error.OutOfMemory => PRISM_ERR_OOM,
        else => PRISM_ERR_ARG,
    };
}
/// `ContextMenu.move`'s step: `delta` reduced modulo the item count, so the library's `idx + delta` can never
/// overflow `isize` (which is 32 bits on a 32-bit target, where a raw `i32` delta of `maxInt` does) while a wrap
/// by `delta` and by `delta mod n` land on the same row.
pub fn moveDelta(delta: i32, n: usize) isize {
    if (n == 0) return 0;
    return @intCast(@rem(@as(i64, delta), @as(i64, @intCast(n))));
}
/// The ctor tail every constructor ends with: seed the built-in actions, point the control back at its
/// node, track the node, report OK. A caller that must not strand anything on an OOM here reserves the
/// slot first (`tree.node_list.ensureUnusedCapacity(tree.galloc, 1)`) BEFORE it parents any child, so
/// the append below cannot fail.
pub fn commitNode(tree: *Tree, node: *generated.Node) ?*PrismControl {
    seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
/// Copy `bytes` into `tree`'s arena (construction-time strings ONLY — never individually freed;
/// c-abi.md §3). Every MUTABLE string (`set_text`, a renamed control's name/id, `invoke_caps`, a str
/// signal's value) uses `replaceBuf` on the general allocator instead.
pub fn copyToArena(tree: *Tree, bytes: []const u8) ![]const u8 {
    const out = try tree.arena.allocator().alloc(u8, bytes.len);
    @memcpy(out, bytes);
    return out;
}
/// Replace `buf` (general-allocator-owned) with a fresh copy of `items`, freeing the OLD storage only
/// AFTER the copy is made — safe even when `items` ALIASES the buffer being replaced
/// (`set_text(c, get_text(c))`; c-abi.md §3). A `clearRetainingCapacity` + `appendSlice` in place would
/// self-alias against the exact same memory, which is UB for a strict memcpy.
pub fn replaceBuf(comptime T: type, alloc: std.mem.Allocator, buf: *std.ArrayList(T), items: []const T) !void {
    var new_buf: std.ArrayList(T) = .empty;
    errdefer new_buf.deinit(alloc);
    try new_buf.appendSlice(alloc, items);
    var old_buf = buf.*;
    buf.* = new_buf;
    old_buf.deinit(alloc);
}
/// The C ABI carries a cap as a bare `uint16_t`; the library's `Cap` is a distinct `enum(u16)` of the same
/// layout. These are the only conversions (the boundary rule): raw -> `Cap`, and raw slice -> `[]const Cap`.
pub inline fn capOf(raw: u16) prism.Cap {
    return @fromBackingInt(@intCast(raw));
}
pub inline fn capsOf(raw: []const u16) []const prism.Cap {
    return @ptrCast(raw);
}
pub inline fn capsToRaw(caps: []const prism.Cap) []const u16 {
    return @ptrCast(caps);
}
pub fn capSetOf(caps: ?[*]const u16, n: usize) error{Null}!prism.CapSet {
    return .{ .held = capsOf(try sliceOfU16(caps, n)) };
}

/// Arena-copy a `(const uint8_t* const* ptrs, const size_t* lens, size_t n)` triple into a tree-owned
/// `[]const []const u8` (`ArgKind.items_str`, 01M1ST0DX — c-abi.md §12) — every string AND the outer
/// slice live in the arena, so the result is stable for the tree's lifetime like every other
/// construction-time copy (`copyToArena`'s doc). `ptrs`/`lens` NULL with `n > 0` is `error.Null`; a NULL individual `ptrs[i]` with a nonzero `lens[i]` is treated as an empty string rather
/// than a fault, matching `sliceOf`'s own `len == 0` shortcut convention (a caller passing a genuinely
/// dangling non-null pointer with `lens[i] == 0` is the one shape this can't distinguish from NULL —
/// same tradeoff `sliceOf` already makes for a single string).
pub fn copyStrArray(tree: *Tree, ptrs_arg: ?[*]const ?[*]const u8, lens_arg: ?[*]const usize, n: usize) ![]const []const u8 {
    if (n == 0) return &.{};
    const ptrs = ptrs_arg orelse return error.Null;
    const lens = lens_arg orelse return error.Null;
    const out = try tree.arena.allocator().alloc([]const u8, n);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const l = lens[i];
        // BUG-D (01M1T2JKAH): a NULL ptrs[i] with lens[i] > 0 used to `.?`-panic here, contradicting this
        // doc's own "treated as an empty string" claim (the doc was right; the code was wrong) — check
        // the per-element pointer too, matching `sliceOf`'s own `len == 0` shortcut convention.
        const p = ptrs[i];
        const bytes: []const u8 = if (l == 0 or p == null) &.{} else p.?[0..l];
        out[i] = try copyToArena(tree, bytes);
    }
    return out;
}

/// Convert one Grid track descriptor (the `PrismGridTrack{kind,v}` wire pair) into a real `prism.Track`
/// — `null` on an unrecognized `kind` tag (a garbage byte off the boundary, never `@fromBackingInt`;
/// c-abi.md §5). `kind`: 0 = `.fixed`, 1 = `.auto`, 2 = `.star`. `Track` is a tagged union, not a plain
/// field-list struct, so it gets this hand conversion instead of `items_struct`'s generic per-field copy
/// (`ArgKind.items_track`'s doc, spec.zig).
pub fn trackFromDesc(kind: u8, v: u16) ?prism.Track {
    return switch (kind) {
        0 => .{ .fixed = v },
        1 => .auto,
        2 => .{ .star = v },
        else => null,
    };
}

/// Validate ONLY — no mutation — that `child_h` recovers to a control belonging to `tree` and not
/// already parented. The first of two passes `emitZigCtor` now makes over every child-bearing ctor arg
/// (BUG-E, 01M1T2JKAH): a ctor with more than one such arg (SplitView's first+second, an `items_struct`
/// array whose elements each carry a `.child` field) used to validate-and-mutate each arg IN TURN, so a
/// LATER arg's failure left an EARLIER arg's children stuck `parented = true` forever — there is no
/// per-control free to undo it. Calling this for every child-bearing arg BEFORE any of them commits
/// closes the common case (a bad handle); a same-ctor OOM during a LATER arg's own array allocation
/// (inside `parentChildren`/the `items_struct` element loop) after an EARLIER arg already committed is a
/// residual, much rarer gap this validate-first pass does not fully close (no rollback list) — accepted
/// given effort/likelihood, and no worse than every landed control's pre-existing single-arg behavior.
pub fn checkChild(tree: *Tree, child_h: ?*PrismControl) !void {
    const child = nodeOf(child_h) orelse return error.Null;
    if (child.tree != tree or child.parented) return error.Arg;
}
/// BUG-2 (01M1TAHM6C): `emitZigCtor`'s PASS 0 (BUG-E's own validate-before-any-commit pass) used to
/// validate each child-bearing ctor arg's handles INDEPENDENTLY — sound for a NULL/wrong-tree/already-
/// parented handle, but blind to the SAME handle appearing twice, whether within one `items_struct`
/// array (TabControl pages, Accordion sections — each element's `checkChild` passes individually since
/// none is parented yet at PASS-0 time) or ACROSS two separate args (SplitView's `first`/`second`). The
/// commit phase then parents the FIRST occurrence before the SECOND's `parentOneChild` rejects it
/// (already parented by the first) — stranding the first `parented = true` forever, with no per-control
/// free to undo it. `checkChildSeen` closes this by threading ONE running "seen" list through every
/// child-bearing ctor arg in declared order — individual `.child`/`.child_opt` args, EVERY element of a
/// `.children` array, and EVERY `.child` desc field of an `items_struct` array — so a duplicate anywhere
/// in the whole ctor is caught here, before ANY of them commits `parented = true`.
pub fn checkChildSeen(tree: *Tree, seen: *std.ArrayList(?*PrismControl), child_h: ?*PrismControl) !void {
    try checkChild(tree, child_h);
    for (seen.items) |s| {
        if (s == child_h) return error.Arg;
    }
    try seen.append(tree.galloc, child_h);
}
/// Validate every child in `children` FIRST (belongs to `tree`, not already parented, and not a
/// DUPLICATE of an earlier entry in this same array — the same handle twice would otherwise double-
/// arrange, a risk noted alongside BUG-E) before mutating anything, then mark each `parented = true` and
/// return the recovered `*prism.Control` slice copied into `tree`'s arena. Shared by every
/// children-taking control's constructor (`generated.zig`) — the same validate-then-commit shape
/// `prism_stackpanel_new` used by hand in slice 1.
pub fn parentChildren(tree: *Tree, children: []const ?*PrismControl) error{ Null, Arg, OutOfMemory }![]*prism.Control {
    var i: usize = 0;
    while (i < children.len) : (i += 1) {
        const child = nodeOf(children[i]) orelse return error.Null;
        if (child.tree != tree or child.parented) return error.Arg;
        var j: usize = 0;
        while (j < i) : (j += 1) {
            if (children[j] == children[i]) return error.Arg; // duplicate handle in one array
        }
    }
    const kids = try tree.arena.allocator().alloc(*prism.Control, children.len);
    i = 0;
    while (i < children.len) : (i += 1) {
        const child = nodeOf(children[i]).?;
        child.parented = true;
        kids[i] = child.control();
    }
    return kids;
}
/// The recovered `*prism.Control` slice for `children`, allocated from `alloc` (the constructor's scratch), WITHOUT
/// marking anything parented: for a constructor whose `init` can refuse (it runs on this slice before any child is
/// committed, then on a copy in the tree arena).
/// The handles must already have passed PASS 0's checks (belong to `tree`, unparented, no duplicates);
/// `markParented` commits them once `init` has succeeded.
pub fn recoverChildren(alloc: std.mem.Allocator, children: []const ?*PrismControl) error{OutOfMemory}![]*prism.Control {
    const kids = try alloc.alloc(*prism.Control, children.len);
    for (children, 0..) |h, i| kids[i] = nodeOf(h).?.control();
    return kids;
}
/// Mark every handle in `children` parented (the commit half of `recoverChildren`; cannot fail).
pub fn markParented(children: []const ?*PrismControl) void {
    for (children) |h| nodeOf(h).?.parented = true;
}
/// Single-child version of `parentChildren` (Border/GroupBox/Card/…): validate then mark parented,
/// returning the recovered `*prism.Control`.
pub fn parentOneChild(tree: *Tree, child_h: ?*PrismControl) !*prism.Control {
    try checkChild(tree, child_h);
    const child = nodeOf(child_h).?;
    child.parented = true;
    return child.control();
}

/// `prism_<ctrl>_key` for the controls that expose one (Repl/TreeView/TableView): route the wire keystroke `key`
/// through the node's OWN `on_keystroke` directly, no focus ring built. The caller has already checked the kind;
/// a keystroke `Keystroke.fromWire` refuses is `PRISM_ERR_ARG`, and `out_consumed` (may be NULL) reports whether
/// the control took it.
pub fn routeOwnKey(node: *generated.Node, key: u32, out_consumed: ?*u8) i32 {
    const ks = prism.Keystroke.fromWire(key) orelse return PRISM_ERR_ARG;
    const consumed = node.control().keystroke(ks);
    if (out_consumed) |o| o.* = @intFromBool(consumed);
    return PRISM_OK;
}

// ── the C-layer Node record (c-abi.md §2, §4) — `Kind`/`Node` themselves live in `generated.zig` ─────
// (the only per-control-extensible part; everything below operates on `*generated.Node` GENERICALLY,
// touching only its common fields and its public `control()` method, never a specific `Kind` arm).

/// Seed `node.actions[0..]` from whatever the control's OWN construction already installed as its
/// built-in action set (Checkbox is "born" with `.toggle`; most controls have none — a no-op there).
/// Marks those slots `builtin_count` so a later `prism_control_add_action`'s
/// `control.actions = node.actions[0..n_actions]` re-point can never silently steal them. `cbs[i]`
/// stays null for a seeded slot (its handler is the library's own function, not a C callback).
pub fn seedBuiltins(node: *generated.Node) void {
    const builtin = node.control().actions;
    var i: usize = 0;
    while (i < builtin.len and i < PRISM_MAX_ACTIONS) : (i += 1) {
        node.actions[i] = builtin[i];
        node.cbs[i] = null;
    }
    node.builtin_count = @intCast(i);
    node.n_actions = @intCast(i);
    node.control().actions = node.actions[0..node.n_actions];
}

/// Register a C callback on `node`'s action slot for `verb` (shared body for `prism_control_add_action`
/// and every control's `on_click`-shaped convenience). `fn_ == null` is legal — a cap-gated,
/// discoverable action with no handler (`prism_control_invoke` answers `PRISM_OK` for it once the cap is
/// presented: there is nothing to run). Re-registering an existing CALLER slot replaces it; re-registering a BUILT-IN slot's verb
/// is `PRISM_ERR_ARG` (except a Slider's / NumericUpDown's `set_value` with a NULL callback, which sets its cap); a brand new verb consumes a fresh slot, `PRISM_ERR_FULL` past `PRISM_MAX_ACTIONS`.
pub fn addAction(node: *generated.Node, verb: u8, cap: u16, fn_: ?PrismActionFn) i32 {
    const v = std.enums.fromInt(prism.Verb, verb) orelse return PRISM_ERR_ARG;
    var i: usize = 0;
    while (i < node.n_actions) : (i += 1) {
        if (node.actions[i].verb == v) {
            if (i < node.builtin_count) {
                // A Slider's / NumericUpDown's built-in `set_value` may be GATED: its cap is replaced and the
                // library's handler kept (a host has no handler of its own to give, so `fn_` must be null).
                // Any other built-in verb is not re-registrable.
                if (v != .set_value or (node.kind() != .slider and node.kind() != .numericupdown) or fn_ != null) return PRISM_ERR_ARG;
                node.actions[i].cap = capOf(cap);
                node.control().actions = node.actions[0..node.n_actions];
                return PRISM_OK;
            }
            node.cbs[i] = fn_;
            node.actions[i] = .{ .verb = v, .cap = capOf(cap), .handler = if (fn_ != null) trampolines[i] else null };
            node.control().actions = node.actions[0..node.n_actions];
            return PRISM_OK;
        }
    }
    if (node.n_actions >= PRISM_MAX_ACTIONS) return PRISM_ERR_FULL;
    const slot = node.n_actions;
    node.n_actions += 1;
    node.cbs[slot] = fn_;
    node.actions[slot] = .{ .verb = v, .cap = capOf(cap), .handler = if (fn_ != null) trampolines[slot] else null };
    node.control().actions = node.actions[0..node.n_actions];
    return PRISM_OK;
}

/// The return type of the C callback stored in `generated.Node.<field>`.
fn FireResult(comptime field: []const u8) type {
    const F = @typeInfo(@FieldType(generated.Node, field)).optional.child;
    return @typeInfo(@typeInfo(F).pointer.child).@"fn".return_type.?;
}

/// The ONE place a C callback is invoked from a trampoline: calls `node.<field>` as
/// `cb(handle, ...args, node.user)` inside the `tree.in_callback` bracket (`prism_tree_destroy`/`_run`
/// refuse re-entry while it is nonzero), or returns null when no callback is registered. Every
/// node-addressed trampoline below goes through it, so no trampoline can forget the bracket (01M970B9J).
fn fire(node: *generated.Node, comptime field: []const u8, args: anytype) ?FireResult(field) {
    const cb = @field(node, field) orelse return null;
    node.tree.in_callback += 1;
    defer node.tree.in_callback -= 1;
    const handle: *PrismControl = @ptrCast(node);
    return @call(.auto, cb, .{handle} ++ args ++ .{node.user});
}

/// One per action slot (`PRISM_MAX_ACTIONS` of these): installed as `Action.handler`, recovers the
/// owning `Node` from `Control.ctx` (set at construction) and forwards to the slot's C callback with
/// `(control_handle, node.user)` (c-abi.md §4). Tracks `tree.in_callback` around the call so
/// `prism_tree_destroy`/`prism_tree_run` can refuse re-entry from inside a callback (prism_c.h item 5).
fn makeTrampoline(comptime idx: usize) *const fn (*prism.Control, ?*anyopaque) void {
    const Impl = struct {
        fn call(_: *prism.Control, ctx: ?*anyopaque) void {
            const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
            const cb = node.cbs[idx] orelse return;
            node.tree.in_callback += 1;
            defer node.tree.in_callback -= 1;
            cb(@ptrCast(node), node.user);
        }
    };
    return Impl.call;
}
pub const trampolines = [PRISM_MAX_ACTIONS]*const fn (*prism.Control, ?*anyopaque) void{
    makeTrampoline(0), makeTrampoline(1), makeTrampoline(2), makeTrampoline(3),
};

/// The `bool`-valued on_change trampoline (Checkbox's `.toggle`; one callback per control, unlike the
/// verb-indexed action slots above): recovers the `Node` from `ctx`, forwards to `node.bool_cb`.
pub fn onChangeTrampoline(_: *prism.Control, checked: bool, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "bool_cb", .{@intFromBool(checked)});
}
/// The `usize`-valued on_change trampoline (Stepper/Pagination-shaped controls) — new in ABI minor 1.
pub fn onU32ChangeTrampoline(_: *prism.Control, value: usize, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "u32_cb", .{@as(u32, @intCast(value))});
}
/// The `f32`-valued on_change trampoline (Slider/ScrollBar/NumericUpDown-shaped controls) — new in ABI
/// minor 1.
pub fn onF32ChangeTrampoline(_: *prism.Control, value: f32, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "f32_cb", .{value});
}
/// The two-`u8`-valued on_change trampoline (TimePicker's hour+minute) — new in ABI minor 2.
pub fn onU8U8ChangeTrampoline(_: *prism.Control, a: u8, b: u8, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "u8u8_cb", .{ a, b });
}
/// The enum-valued callback type of `T.<field>`: the second parameter of its `fn(*Control, E, ctx)` hook, so
/// the table needs no enum name beside the field (01M970B9J).
pub fn CallbackEnum(comptime T: type, comptime field: []const u8) type {
    const F = @typeInfo(@FieldType(T, field)).optional.child;
    return @typeInfo(@typeInfo(F).pointer.child).@"fn".param_types[1].?;
}
/// The enum-valued on_change trampoline (ColorPicker's `Color`) for enum type `E` (`CallbackEnum`) — new in ABI minor 2.
pub fn onU8EnumChangeTrampoline(comptime E: type) *const fn (*prism.Control, E, ?*anyopaque) void {
    return struct {
        fn call(_: *prism.Control, value: E, ctx: ?*anyopaque) void {
            const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
            _ = fire(node, "u8enum_cb", .{@backingInt(value)});
        }
    }.call;
}

/// The str-valued trampoline for a control's PRIMARY str hook (TextInput's on_change, the only current
/// `str_cb` consumer) — new in ABI minor 3. Recovers the Node from `ctx`, forwards `(control, ptr, len,
/// user)`; `ptr` is null for an empty string, matching every other string export's convention.
pub fn onStrChangeTrampoline(_: *prism.Control, text: []const u8, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "str_cb", .{ if (text.len > 0) text.ptr else null, text.len });
}
/// The str-valued trampoline for a control's SECONDARY str hook (TextInput's on_submit, Console's
/// on_submit) — a SEPARATE Node field (`str_submit_cb`) from `onStrChangeTrampoline`'s `str_cb` because
/// TextInput needs BOTH hooks active on the SAME node simultaneously; new in ABI minor 3.
pub fn onStrSubmitTrampoline(_: *prism.Control, text: []const u8, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "str_submit_cb", .{ if (text.len > 0) text.ptr else null, text.len });
}
/// Per-item ctx record for a control whose interactive unit is addressed by INDEX rather than by its
/// own `*Control` (ContextMenu entries — 01M1SZMYSK) — one arena-allocated record per item at
/// construction, recovered by that item's own action trampoline below. `node` is stable (arena-owned)
/// by the time the item's action ever fires.
pub const IdxCtx = struct { node: *generated.Node, index: u32 };

/// `IdxCtx`'s two-coordinate twin — the per-CELL ctx record for TableView's control-column buttons
/// (01M28J533). One arena-allocated record per cell button at construction, handed to that cell's
/// embedded `Button` as its `Control.ctx` (the views.md opaque-owner path `table_view.zig`'s `CellButton`
/// already documents), and recovered by `cellButtonTrampoline` below. `row` is the DATA row index the C
/// caller supplied — bound at construction, so the table's own sort permutation can never renumber it.
pub const CellCtx = struct { node: *generated.Node, row: u32, col: u32 };

/// A §4a `PrismStrSink`'s backing record — ONE per consumer (e.g. one per Repl wired for candidates),
/// arena-allocated once and REUSED across every call (never a fresh sink per call): `bytes`/`spans`/
/// `items_buf` are general-allocator buffers that grow to their high-water mark and are freed with the
/// tree, exactly like every other per-owner growable buffer in this file (`str_buf`, `name_buf`, …).
pub const StrSinkNode = struct {
    /// The allocator every buffer below grows on (the tree's general allocator, set at creation).
    alloc: std.mem.Allocator,
    /// True only while the owning callback is on the stack — the sink's one "writable" window (§4a). A
    /// push outside this window is `PRISM_ERR_STATE`; a re-entrant call into the SAME consumer while this
    /// is true yields no result without calling back at all (checked by the consumer's own trampoline
    /// BEFORE opening, not here).
    open: bool = false,
    /// Set by a failed push (`PRISM_ERR_NULL`/`PRISM_ERR_OOM`) — marks the whole list for discard, exactly
    /// like a 0 return, per §4a "all or nothing".
    failed: bool = false,
    /// Every pushed string's bytes this generation, reused/grown across calls.
    bytes: std.ArrayList(u8) = .empty,
    /// (offset, len) into `bytes` for each pushed string, in push order.
    spans: std.ArrayList([2]usize) = .empty,
    /// The `[]const u8` slices formed AFTER a successful commit (§4a: "formed after the callback commits
    /// — never while a push can still grow the byte buffer under earlier slices") — this is what a
    /// consumer (CompletionPopup.candidates) borrows until the next call reopens this sink.
    items_buf: std.ArrayList([]const u8) = .empty,

    /// Reset for a fresh call (clears retained capacity — no reallocation on the common repeat-size case)
    /// and mark the sink open. The caller (a consumer's trampoline) has already checked `!open` first —
    /// see `cabi.onCandidatesTrampoline`'s doc.
    pub fn beginCall(self: *StrSinkNode) void {
        self.bytes.clearRetainingCapacity();
        self.spans.clearRetainingCapacity();
        self.failed = false;
        self.open = true;
    }

    /// Close the writable window and, iff the callback committed (`wrote != 0`) and nothing failed, build
    /// + return the borrowed `[]const []const u8` from `bytes`/`spans`. Null on discard (0 return, a
    /// failed push, or OOM building the index itself — the last also counts as "no result" per §4a, there
    /// being no narrower status to report through a plain slice return).
    pub fn endCall(self: *StrSinkNode, wrote: bool) ?[]const []const u8 {
        self.open = false;
        if (!wrote or self.failed) return null;
        self.items_buf.clearRetainingCapacity();
        for (self.spans.items) |sp| {
            self.items_buf.append(self.alloc, self.bytes.items[sp[0] .. sp[0] + sp[1]]) catch return null;
        }
        return self.items_buf.items;
    }
};

/// The scratch only a `.repl` node uses (c-abi.md §9b), held in `Node.extra` so no other kind pays for it and
/// no trampoline unwraps an optional.
pub const ReplExtra = struct {
    /// The out-buffer `PrismEvalFn` stages its result in (`onEvalTrampoline`/`onCompleteTrampoline`).
    eval_out_buf: []u8,
    /// The §4a sink `onCandidatesTrampoline` hands the C callback. Embedded, so its address is the node's.
    sink: StrSinkNode,
    /// The Repl-owned `CompletionPopup` Node (allocated once, on the first `prism_repl_on_candidates`).
    popup_node: ?*generated.Node = null,
};

/// The scratch only a `.contextmenu` node uses: the submenu cascade (c-abi.md §9b).
pub const ContextMenuExtra = struct {
    /// One child Node per branch row of THIS level's `items` (local index, lazily allocated on first open,
    /// reused on every re-open).
    children: []?*generated.Node,
    /// True for a Node this layer allocated as a cascade child (never returned from `prism_contextmenu_new`),
    /// so `prism_contextmenu_open`/`_on_invoke` can refuse it (`PRISM_ERR_STATE`).
    is_cascade_child: bool = false,
};

/// Per-kind state that is not part of a control's body. The tag follows the node's kind (each ctor writes both):
/// `.repl` for a `.repl` node, `.contextmenu` for a `.contextmenu` node, `.repl_popup` marks a
/// `.completionpopup` node a Repl owns (so `prism_completionpopup_on_accept` can refuse to steal its accept
/// hook), `.none` for every other node.
pub const Extra = union(enum) {
    none,
    repl: ReplExtra,
    repl_popup,
    contextmenu: ContextMenuExtra,

    /// Free the general-allocator buffers (the records themselves live in the tree arena).
    pub fn deinit(self: *Extra, alloc: std.mem.Allocator) void {
        switch (self.*) {
            .repl => |*r| {
                r.sink.bytes.deinit(alloc);
                r.sink.spans.deinit(alloc);
                r.sink.items_buf.deinit(alloc);
            },
            .none, .repl_popup, .contextmenu => {},
        }
    }
};

/// ContextMenu's per-item `menu.MenuItem.action` (ctx-only: `fn(ctx: ?*anyopaque) void`, no `*Control` —
/// unlike every other trampoline here) — installed on EVERY non-separator item at construction,
/// `ctx = &item's own IdxCtx`; forwards to the control's single registered `idx_cb` with that item's
/// index. New in ABI minor 5.
pub fn contextMenuActionTrampoline(ctx: ?*anyopaque) void {
    const ic: *IdxCtx = @ptrCast(@alignCast(ctx.?));
    _ = fire(ic.node, "idx_cb", .{ic.index});
}

/// TableView's per-cell `CellButton.handler` (`fn(*Control, ctx) void` — the embedded Button's own
/// action handler shape, with the cell's `Control.ctx` as the opaque owner pointer) — installed on EVERY
/// control-column cell at construction with `ctx = &that cell's own CellCtx`; forwards to the control's
/// single registered `cell_cb` with that cell's (row, col). New in ABI major 4 (01M28J533).
///
/// The `*Control` it receives is the embedded cell `Button`, which is NOT a `Node` and has no handle in
/// this ABI — so the handle that reaches the C caller is the TABLEVIEW's (`cc.node`), exactly as a
/// ContextMenu row reports through its root. `in_callback` is tracked around the call like every other
/// trampoline here, so a callback re-entering `prism_tree_destroy`/`prism_tree_run` is refused.
pub fn cellButtonTrampoline(_: *prism.Control, ctx: ?*anyopaque) void {
    const cc: *CellCtx = @ptrCast(@alignCast(ctx.?));
    _ = fire(cc.node, "cell_cb", .{ cc.row, cc.col });
}

/// `TableView.on_context`'s shape (`fn(*Control, ?DataRow, x, y, ctx) void`, `ctx` the node) — the library hook the
/// C ABI's `prism_tableview_on_context` installs; forwards to the registered `row_context_cb`. New in ABI minor 7.
pub fn tableContextTrampoline(_: *prism.Control, row: ?prism.DataRow, x: u16, y: u16, source: prism.ContextRequest.Source, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    const prev = node.tree.pending_context_source; // a request made from inside a request's callback: put the outer one back
    node.tree.pending_context_source = source;
    defer node.tree.pending_context_source = prev;
    const r: u32 = if (row) |d| std.math.cast(u32, d.index()) orelse PRISM_ROW_NONE else PRISM_ROW_NONE;
    _ = fire(node, "row_context_cb", .{ r, x, y });
}

/// `TreeView.on_context`'s shape (`fn(*Control, ?*TreeNode, x, y, ctx) void`, `ctx` the node) — the library hook the
/// C ABI's `prism_treeview_on_context` installs; forwards to the registered `row_context_cb` with the VISIBLE row. The
/// tree has already moved its cursor to the node's row (`TreeView.requestContext`), so the cursor IS that row. New in
/// ABI minor 11.
pub fn treeContextTrampoline(c: *prism.Control, node_: ?*prism.TreeNode, x: u16, y: u16, source: prism.ContextRequest.Source, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    const prev = node.tree.pending_context_source; // a request made from inside a request's callback: put the outer one back
    node.tree.pending_context_source = source;
    defer node.tree.pending_context_source = prev;
    const tv = prism.TreeView.fromControl(c);
    const r: u32 = if (node_ != null and tv != null) std.math.cast(u32, tv.?.cursor) orelse PRISM_ROW_NONE else PRISM_ROW_NONE;
    _ = fire(node, "row_context_cb", .{ r, x, y });
}

/// `List.on_context`'s shape (`fn(*Control, ?usize, x, y, source, ctx) void`, `ctx` the node) -- the library hook the
/// C ABI's `prism_list_on_context` installs; forwards to the registered `row_context_cb` with the row index (the list
/// has already selected a real row). New in ABI minor 3.
pub fn listContextTrampoline(_: *prism.Control, row: ?usize, x: u16, y: u16, source: prism.ContextRequest.Source, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    const prev = node.tree.pending_context_source; // a request made from inside a request's callback: put the outer one back
    node.tree.pending_context_source = source;
    defer node.tree.pending_context_source = prev;
    const r: u32 = if (row) |i| std.math.cast(u32, i) orelse PRISM_ROW_NONE else PRISM_ROW_NONE;
    _ = fire(node, "row_context_cb", .{ r, x, y });
}

// ── A1 (5.3): row style, copy and on_copied hooks ──────────────────────────────────────────────────
/// A wire colour byte as an override: 0 (`default`) is unset; a byte that is not a colour is null here and an error
/// at a setter (`colorArg`).
fn colorFromWire(b: u8) ?prism.Color {
    const col = std.enums.fromInt(prism.Color, b) orelse return null;
    return if (col == .default) null else col;
}
fn elevationFromWire(b: u8) ?prism.theme.Elevation {
    return switch (b) {
        1 => .flat,
        2 => .raised,
        3 => .recessed,
        else => null,
    };
}
/// A setter's colour byte: the override (null for 0) or `error.Arg` for a byte that is not a `prism_color`.
pub fn colorArg(b: u8) error{Arg}!?prism.Color {
    const col = std.enums.fromInt(prism.Color, b) orelse return error.Arg;
    return if (col == .default) null else col;
}
pub fn elevationArg(b: u8) error{Arg}!?prism.theme.Elevation {
    if (b == 0) return null;
    return elevationFromWire(b) orelse error.Arg;
}
fn rowStyleOf(node: *generated.Node, row: usize) prism.Style {
    var out = PrismStyle{};
    node.tree.in_draw += 1; // a draw-time callback: the tree's surface / session must not be freed or replaced under the pass
    defer node.tree.in_draw -= 1;
    _ = fire(node, "row_style_cb", .{ std.math.cast(u32, row) orelse std.math.maxInt(u32), &out });
    return .{ .fg = colorFromWire(out.fg), .bg = colorFromWire(out.bg), .elevation = elevationFromWire(out.elevation) };
}
/// `List.row_style`'s shape (`ctx` the node); forwards to the registered `row_style_cb` with the row index.
pub fn listRowStyleTrampoline(_: *const prism.List, index: usize, ctx: ?*anyopaque) prism.Style {
    return rowStyleOf(@ptrCast(@alignCast(ctx.?)), index);
}
/// `TableView.row_style`'s shape; the callback gets the DATA row.
pub fn tableRowStyleTrampoline(_: *const prism.TableView, row: prism.DataRow, ctx: ?*anyopaque) prism.Style {
    return rowStyleOf(@ptrCast(@alignCast(ctx.?)), row.index());
}
/// `TreeView.row_style`'s shape; the callback gets the node's VISIBLE row.
pub fn treeRowStyleTrampoline(tree: *const prism.TreeView, node_: *const prism.TreeNode, ctx: ?*anyopaque) prism.Style {
    for (tree.rows, 0..) |r, i| {
        if (r.node == node_) return rowStyleOf(@ptrCast(@alignCast(ctx.?)), i);
    }
    return .{};
}
/// `Copy.custom`'s shape: opens the tree's one `CopyOut` record over `out` for the callback, which fills it through
/// `prism_copy_put`. A failed put is a failed copy.
pub fn copyTrampoline(_: *prism.Control, out: *std.Io.Writer, ctx: ?*anyopaque) std.Io.Writer.Error!void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    const rec = &node.tree.copy_out;
    if (rec.writer != null) return; // a copy started from inside a copy callback: nothing
    rec.* = .{ .writer = out };
    defer rec.* = .{};
    _ = fire(node, "copy_cb", .{@as(?*PrismCopyOut, @ptrCast(rec))});
    if (rec.failed) return error.WriteFailed;
}
/// `on_copied`'s shape; the result crosses as its ordinal.
pub fn copiedTrampoline(_: *prism.Control, result: prism.clipboard.Result, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "copied_cb", .{@as(u8, @backingInt(result))});
}

/// `List.on_confirm`'s shape (`fn(*Control, index: usize, ctx) void`) — new in ABI minor 5.
pub fn onListConfirmTrampoline(_: *prism.Control, index: usize, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "idx_cb", .{@as(u32, @intCast(index))});
}

/// `PropertyGrid.on_commit`'s shape (`fn(*Control, row: usize, new_value: []const u8, ctx) void`) — new
/// in ABI minor 5.
pub fn onPropertyGridCommitTrampoline(_: *prism.Control, row: usize, new_value: []const u8, ctx: ?*anyopaque) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "idx_str_cb", .{ @as(u32, @intCast(row)), if (new_value.len > 0) new_value.ptr else null, new_value.len });
}

/// `CompletionPopup.on_accept`'s shape (`fn(ctx: ?*anyopaque, chosen: []const u8) void` — ctx FIRST, no
/// `*Control` at all, unlike `prism_str_fn`'s own signature) — reuses the generic `str_cb` scratch slot
/// (unused by CompletionPopup otherwise; c-abi.md §12 explains the shape). New in ABI
/// minor 5.
pub fn onAcceptTrampoline(ctx: ?*anyopaque, text: []const u8) void {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    _ = fire(node, "str_cb", .{ if (text.len > 0) text.ptr else null, text.len });
}

/// `Repl.on_eval`'s shape (`fn(*Control, cmd: []const u8, ctx) ?[]const u8`) — the out-buffer convention
/// (`PrismEvalFn`'s doc): stages the C callback's result in `node.eval_out_buf` and returns a slice into
/// it (valid until the next call on this node, same borrowed-output convention as `get_text`). New in
/// ABI minor 5.
pub fn onEvalTrampoline(_: *prism.Control, cmd: []const u8, ctx: ?*anyopaque) ?[]const u8 {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    // `eval_cb` is only ever set via `prism_repl_on_eval`, so this IS a repl node and `extra.repl` is live.
    const buf = node.extra.repl.eval_out_buf;
    var out_len: usize = 0;
    const wrote = fire(node, "eval_cb", .{ if (cmd.len > 0) cmd.ptr else null, cmd.len, buf.ptr, buf.len, &out_len }) orelse return null;
    if (wrote == 0) return null;
    const n = @min(out_len, buf.len);
    return buf[0..n];
}

/// `Repl.on_candidates`'s shape (`fn(*Control, prefix: []const u8, ctx) ?[]const []const u8`) — the §4a
/// sink convention: opens `sink` (already checked `!open` below — a re-entrant call into this SAME
/// consumer while its sink is open yields no result WITHOUT calling back, per §4a), calls the C callback
/// with a fresh `PrismStrSink`, and returns the committed borrowed slice or null. New in ABI major 2.
pub fn onCandidatesTrampoline(_: *prism.Control, prefix: []const u8, ctx: ?*anyopaque) ?[]const []const u8 {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    if (node.strlist_cb == null) return null;
    // `strlist_cb` is only ever set by `prism_repl_on_candidates`, so this IS a repl node and its sink exists.
    const sink = &node.extra.repl.sink;
    if (sink.open) return null; // re-entrant into the same consumer — §4a: no result, no call
    sink.beginCall();
    const wrote = fire(node, "strlist_cb", .{ if (prefix.len > 0) prefix.ptr else null, prefix.len, @as(*PrismStrSink, @ptrCast(sink)) }) orelse 0;
    return sink.endCall(wrote != 0);
}

/// `Repl.on_complete`'s shape (`fn(*Control, prefix: []const u8, ctx) ?[]const u8`) — reuses
/// `prism_eval_fn`'s out-buffer convention verbatim (c-abi.md §9b: the suffix seam's `on_complete` returns
/// one string bounded by a cap the callee sees, `prism_eval_fn`'s contract reused), via the SAME
/// `eval_out_buf` scratch `onEvalTrampoline` uses (the two are never in flight at once — single-threaded,
/// and Tab / submit are two different keys). New in ABI major 2.
pub fn onCompleteTrampoline(_: *prism.Control, prefix: []const u8, ctx: ?*anyopaque) ?[]const u8 {
    const node: *generated.Node = @ptrCast(@alignCast(ctx.?));
    const buf = node.extra.repl.eval_out_buf;
    var out_len: usize = 0;
    const wrote = fire(node, "complete_cb", .{ if (prefix.len > 0) prefix.ptr else null, prefix.len, buf.ptr, buf.len, &out_len }) orelse return null;
    if (wrote == 0) return null;
    const n = @min(out_len, buf.len);
    return buf[0..n];
}

/// Per-iteration `on_tick` trampoline for `prism_tree_run` — `prism_app.Options.on_tick` is a plain-Zig
/// fn pointer, so a `prism_tick_fn` (callconv(.c)) cannot be stored there directly; this wraps it.
fn tickTrampoline(ctx: ?*anyopaque, _: prism.Tick) void {
    const tree: *Tree = @ptrCast(@alignCast(ctx.?));
    const cb = tree.run_on_tick orelse return;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    cb(tree.run_tick_user);
}

/// `prism_<ctrl>_bind_output` for the controls that WRITE a str signal on every edit (TextInput/TextArea/Repl): resolve
/// and check `sig` (NULL, not a str signal, or another tree's), then `body.bindOutput`. OUTBOUND only: a plain
/// pointer assignment on the prism side, no subscription involved, so there is no `PRISM_ERR_FULL` path.
pub fn bindOutbound(node: *generated.Node, sig: ?*PrismSignal, body: anytype) i32 {
    const sn = signalOf(sig) orelse return PRISM_ERR_NULL;
    if (sn.kind != .str) return PRISM_ERR_KIND;
    if (sn.tree != node.tree) return PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    body.bindOutput(&sn.body.str);
    return PRISM_OK;
}
/// `prism_<ctrl>_unbind_output`: stop writing the signal (`bindOutbound`'s pair).
pub fn unbindOutbound(body: anytype) i32 {
    body.out_sig = null;
    return PRISM_OK;
}

// ── the C-layer Signal record (c-abi.md §6) ────────────────────────────────────────────────────────
// The measured instantiation set (census 2026-09-05): str / u8 / u32 / f32. `bool` and `i32` were
// dropped — no control in `src/controls` binds either. The u32 kind's Zig-side value type is `usize`
// (FIXED 2026-09-05 for the generator: every real usize-index bind in `src/controls` — Stepper/
// Pagination/List/ComboBox/TabControl/RadioButton's `bindX(sig: *Signal(usize))` — needs a genuine
// `Signal(usize)`, not a `Signal(u32)`; `usize` and `u32` are DISTINCT instantiations of the generic
// `Signal(T)` on a 64-bit host, so the old `Signal(u32)` body could never bind to any of them. Slice 1
// never exercised this kind, so the fix is free of behavior change for any existing caller. The wire
// stays `uint32_t` — "u32 carries prism's usize indices" (prism_c.h) — narrowed/widened at the boundary.
const SigKind = enum { str, u8, u32, f32 };

pub const SignalNode = struct {
    kind: SigKind,
    tree: *Tree,
    /// Growable general-allocator buffer backing a str signal's owned value (c-abi.md §3). Unused for
    /// u8/u32/f32 signals.
    str_buf: std.ArrayList(u8) = .empty,
    body: union(SigKind) {
        str: prism.Signal([]const u8),
        u8: prism.Signal(u8),
        u32: prism.Signal(usize),
        f32: prism.Signal(f32),
    },
};

// ── the tree (c-abi.md §2, §9) ─────────────────────────────────────────────────────────────────────
pub const Tree = struct {
    /// General allocator for mutable string/array buffers and tree-owned scratch (the focus-order
    /// copy, the headless Surface). Injectable — `initWith` for tests.
    galloc: std.mem.Allocator,
    /// Owns every `Node`/`SignalNode` + construction-time strings + copied children arrays (stable
    /// addresses, never individually freed — freed whole by `prism_tree_destroy`).
    arena: std.heap.ArenaAllocator,
    /// Every `Node`/`SignalNode` this tree has created, so `prism_tree_destroy` can free each one's
    /// general-allocator buffers (the record itself lives in the arena; its buffers do not).
    node_list: std.ArrayList(*generated.Node) = .empty,
    signal_list: std.ArrayList(*SignalNode) = .empty,
    /// The headless cell Surface (c-abi.md §9) — allocated on first `prism_tree_layout`, reallocated
    /// on a size change. `gate`/`area` are set alongside it.
    surface: ?prism.Surface = null,
    /// The cell seam's `FrameGate` (scheduler + this seam's OWN view of `overlay`'s generation — a running
    /// loop keeps its own, so neither can consume a change the other still has to draw, 01M28T85G RISK 10).
    gate: ?prism.FrameGate = null,
    area: prism.Rect = .{},
    /// The tree-owned copy of the last `prism_tree_set_focus` array (general-allocator, replaced in
    /// place on re-set) and the `FocusRing` `prism_tree_key` routes through.
    focus_items: []const *prism.Control = &.{},
    ring: prism.FocusRing = .{ .items = &.{} },
    /// The overlay/z-layer (01M1TT62Z, `render/overlay.zig`) — floats caller-pushed control subtrees
    /// above the main tree, hit-tested first. Fixed-depth stack of BORROWED pointers (like `focus_items`'
    /// role, but the overlay owns no backing array to free — `OverlayLayer` is a plain value). Rendered
    /// over `surface` at the end of `prism_tree_layout`/`prism_tree_frame`; `prism_tree_key` consults its
    /// top entry before the `FocusRing`.
    overlay: prism.OverlayLayer = .{},
    /// ── the host-embed pixel seam (c-abi.md §9c) ────────────────────────────────────────────────
    /// The seam is one `PixelSession` (`render/pixel_session.zig`): the tree-owned truecolor buffer a host
    /// blits into a window IT owns, the cell grid, the scheduler on the pixel `LayoutContext`, the resolved
    /// themes, the face, the hover target and this seam's own overlay generation all live there. Created
    /// by the first `prism_tree_layout_px` and REPLACED by every later one (which is why
    /// `prism_tree_pixels`' borrow is documented as valid only until the next `_layout_px` — §3's borrow
    /// rule, one seam further out). Null until the first layout.
    px: ?*prism.PixelSession = null,
    /// The handle of the control the session reports hovered, cached beside it so the no-transition path —
    /// the common one in a move stream — costs no `controlToHandle` scan at all. Cleared with the session.
    hover_handle: ?*PrismControl = null,
    /// The writer record a copy callback fills through `prism_copy_put` (A1); open only inside that callback.
    copy_out: CopyOut = .{},
    /// The control `hover_handle` was resolved for. A frame that ran a layout pass re-resolves the hover
    /// under a still pointer, so the handle is refreshed whenever the session's hover differs from this.
    hover_ctl: ?*prism.Control = null,
    /// Whether the session's router makes the context request from the secondary button
    /// (`PointerRouter.synth_context`), set by `prism_tree_set_context_synthesis` and carried into every
    /// session `prism_tree_layout_px` creates. Default on: a host that forwards only the buttons gets the request.
    synth_context: bool = true,
    /// How the context request now running a row-context callback (`tableContextTrampoline` / `treeContextTrampoline` / `listContextTrampoline`)
    /// arrived, null outside one. `prism_contextmenu_open` reads it so a menu opened from that callback opens the
    /// way the request came (a keyboard request highlights the first item) without a new symbol; any other open is a
    /// pointer open.
    pending_context_source: ?prism.ContextRequest.Source = null,
    /// Re-entry guard for `prism_tree_run` (`PRISM_ERR_STATE` on re-entry OR from a callback).
    running: bool = false,
    /// Depth counter incremented around every C callback invocation (the trampolines above);
    /// `prism_tree_destroy`/`prism_tree_run` refuse (`PRISM_ERR_STATE`) while this is nonzero
    /// (prism_c.h item 5 — a callback may call almost anything on its tree, but not those two).
    in_callback: u32 = 0,
    /// Depth counter of the callbacks that run FROM a render/paint pass (today only the row-style callback, `rowStyleOf`): the pass
    /// is walking `tree.surface` / the pixel session, so every export that frees or replaces either (`prism_tree_layout*`,
    /// `_frame*`, `_set_focus`, `_destroy`) or rewrites what the pass reads (`_set_system_colors`) returns `PRISM_ERR_STATE`
    /// while this is nonzero (c-abi.md §9). A callback that re-lays the tree out would otherwise free the surface mid-render.
    in_draw: u32 = 0,
    /// Depth counter of the pixel-seam routing exports that can run a handler (`prism_tree_pointer`, `_pointer_event`,
    /// `_pointer_wheel`, `_key_edge`, `_host_focus`, `_release_input`): each holds the `PixelSession` it routes
    /// into for the whole call, so `prism_tree_layout_px_opts` (which REPLACES and frees that session) is
    /// refused with `PRISM_ERR_STATE` while this is nonzero (c-abi.md section 9d).
    px_route: u32 = 0,
    /// The host's own colours (`prism_tree_set_system_colors`, c-abi.md §9l): what a `sys_*` cell colour and the system theme resolve to on
    /// the pixel seam. Lives here, not in the session, because `prism_tree_layout_px` replaces the session; the built-in classic light set until set.
    system_colors: prism.SystemColors = prism.theme.classic_system_colors,
    /// The status behind the most recent NULL-returning constructor (`prism_tree_last_error`); cleared
    /// to `PRISM_OK` by the next successful one.
    last_error: i32 = PRISM_OK,
    /// `prism_tree_request_quit`'s flag, polled by the terminal loop each iteration and by the native
    /// arm's wrapped tick (run_app.zig).
    quit_requested: bool = false,
    /// `PrismRunOptions.raw_arrows`, passed to `RunOptions.raw_arrows` by `prism_tree_run`.
    raw_arrows: bool = false,
    run_on_tick: ?PrismTickFn = null,
    run_tick_user: ?*anyopaque = null,

    /// Internal constructor taking an explicit allocator for BOTH roles (general + the arena's child
    /// allocator) — what the host-unit tests call with `std.testing.allocator` so a leak fails the
    /// test. `prism_tree_new` wraps this with a hosted allocator.
    pub fn initWith(alloc: std.mem.Allocator) Tree {
        return .{ .galloc = alloc, .arena = std.heap.ArenaAllocator.init(alloc) };
    }

    pub fn deinit(self: *Tree) void {
        // `Node.deinit` (generated from the table) frees the node's general-allocator buffers, runs every body
        // `deinit()` the control declares, and frees its `extra`; the records themselves live in the arena.
        for (self.node_list.items) |n| n.deinit();
        self.node_list.deinit(self.galloc);
        for (self.signal_list.items) |s| s.str_buf.deinit(self.galloc);
        self.signal_list.deinit(self.galloc);
        if (self.focus_items.len > 0) self.galloc.free(@constCast(self.focus_items));
        if (self.surface) |*s| s.deinit(self.galloc);
        // The host-embed pixel seam's session (c-abi.md §9c) — absent on a tree that never called
        // `prism_tree_layout_px`.
        if (self.px) |sess| sess.deinit();
        self.arena.deinit();
    }
};

// ── library / tree lifecycle ───────────────────────────────────────────────────────────────────────
pub export fn prism_abi_version() callconv(.c) u32 {
    return (PRISM_ABI_MAJOR << 16) | PRISM_ABI_MINOR;
}

/// The ABI version as an ASCII marker linked INTO every built `prism_c` binary, so the version can be
/// read out of a `.so`/`.dll` FILE without loading or running it. `prism_abi_version()` above answers the
/// same question, but only to a process that has already loaded the library — and the packaging step that
/// most needs the answer (`bindings/csharp/Prism/Prism.csproj`'s `PrismVerifyNatives`, 01M1TT63W) is
/// packing a `prism_c.dll` cross-compiled for Windows, which this Linux host cannot load at all. Without
/// a static marker, a stale native from an older tree could be packaged beside a current `Prism.dll` and
/// the mismatch would surface only as a `PrismAbiException` on a consumer's machine.
/// `export` (not merely `pub`) so the linker keeps the bytes in both the ELF `.so` and the PE `.dll`.
pub const abi_stamp = std.fmt.comptimePrint("PRISM_ABI_STAMP={d}.{d}", .{ PRISM_ABI_MAJOR, PRISM_ABI_MINOR });
pub export const prism_abi_stamp: [abi_stamp.len + 1]u8 = (abi_stamp ++ "\x00").*;

pub export fn prism_tree_new() callconv(.c) ?*PrismTree {
    const alloc = std.heap.smp_allocator;
    const t = alloc.create(Tree) catch return null;
    t.* = Tree.initWith(alloc);
    return @ptrCast(t);
}

pub export fn prism_tree_destroy(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (tree.running or tree.in_callback > 0 or tree.in_draw > 0) return PRISM_ERR_STATE;
    const alloc = tree.galloc;
    tree.deinit();
    alloc.destroy(tree);
    return PRISM_OK;
}

pub export fn prism_tree_last_error(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    return tree.last_error;
}

// ── generic control surface (any kind) — every one of these touches only Node's COMMON fields plus its
// public `control()` method, so none of them needs to live in `generated.zig` ───────────────────────
pub export fn prism_control_set_user(c: ?*PrismControl, user: ?*anyopaque) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    node.user = user;
    return PRISM_OK;
}
pub export fn prism_control_get_user(c: ?*PrismControl, out_user: ?*?*anyopaque) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const out = out_user orelse return PRISM_ERR_NULL;
    out.* = node.user;
    return PRISM_OK;
}
pub export fn prism_control_set_role(c: ?*PrismControl, role: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const r = std.enums.fromInt(prism.Role, role) orelse return PRISM_ERR_ARG;
    node.control().role = r;
    return PRISM_OK;
}
pub export fn prism_control_set_name(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    replaceBuf(u8, node.tree.galloc, &node.name_buf, sliceOf(ptr, len) catch |e| return statusOf(e)) catch return PRISM_ERR_OOM;
    node.control().name = node.name_buf.items;
    return PRISM_OK;
}
pub export fn prism_control_set_id(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (len > prism.ID_MAX) return PRISM_ERR_ARG;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    replaceBuf(u8, node.tree.galloc, &node.id_buf, sliceOf(ptr, len) catch |e| return statusOf(e)) catch return PRISM_ERR_OOM;
    node.control().id = node.id_buf.items;
    return PRISM_OK;
}
pub export fn prism_control_set_state(c: ?*PrismControl, state_bits: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    // Unknown bits are rejected (the section 5 rule `prism_tree_key_edge`/`_pointer_event` follow). HOVERED is
    // known but not settable: the pointer router owns `hovered`, so it is ignored here and the current value kept.
    if (state_bits & ~abi.StateBit.known_mask != 0) return PRISM_ERR_ARG;
    const bits: abi.StateBit = @bitCast(state_bits);
    const ctrl = node.control();
    ctrl.sem_state = .{
        .disabled = bits.disabled,
        .checked = bits.checked,
        .selected = bits.selected,
        .hovered = ctrl.sem_state.hovered,
    };
    ctrl.invalidate(.visual);
    return PRISM_OK;
}
// ── A1 (5.3): style, mnemonics, copy ─────────────────────────────────────────────────────────────
/// The per-instance style override (`Control.style`), valid on every kind. `color` is a `prism_color` (0 = unset).
pub export fn prism_control_set_fg(c: ?*PrismControl, color: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const col = colorArg(color) catch return PRISM_ERR_ARG;
    node.control().style.fg = col;
    node.control().invalidate(.visual);
    return PRISM_OK;
}
pub export fn prism_control_set_bg(c: ?*PrismControl, color: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const col = colorArg(color) catch return PRISM_ERR_ARG;
    node.control().style.bg = col;
    node.control().invalidate(.visual);
    return PRISM_OK;
}
/// `elevation` is a `prism_elevation`: 0 unset (the control type's own default), 1 flat, 2 raised, 3 recessed.
pub export fn prism_control_set_elevation(c: ?*PrismControl, elevation: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const e = elevationArg(elevation) catch return PRISM_ERR_ARG;
    node.control().style.elevation = e;
    node.control().invalidate(.visual);
    return PRISM_OK;
}
/// Whether this control's label (and semantic name) is `&`-marked text (`Control.mnemonics`). A labelled kind starts on.
pub export fn prism_control_set_mnemonics(c: ?*PrismControl, on: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    node.control().mnemonics = on != 0;
    node.control().invalidate(.measure); // the shown label changes width
    return PRISM_OK;
}

const ListLike = union(enum) { list: *prism.List, table: *prism.TableView, tree: *prism.TreeView };
/// The body of a List, TableView or TreeView: the kinds that copy their selection and take a row style.
fn listLikeOf(node: *generated.Node) ?ListLike {
    if (node.bodyOf(.list)) |b| return .{ .list = b };
    if (node.bodyOf(.tableview)) |b| return .{ .table = b };
    if (node.bodyOf(.treeview)) |b| return .{ .tree = b };
    return null;
}
fn setCopyOf(lk: ListLike, v: prism.Copy) void {
    switch (lk) {
        inline else => |b| b.copy = v,
    }
}

/// What the copy chord does on a List, TableView or TreeView: 0 the built-in selection text, 1 off (the key goes on).
/// Replaces a `prism_control_on_copy` writer. `PRISM_ERR_KIND` on any other kind.
pub export fn prism_control_set_copy(c: ?*PrismControl, mode: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const lk = listLikeOf(node) orelse return PRISM_ERR_KIND;
    const v: prism.Copy = switch (mode) {
        0 => .selection,
        1 => .off,
        else => return PRISM_ERR_ARG,
    };
    node.copy_cb = null;
    setCopyOf(lk, v);
    return PRISM_OK;
}
/// The app writes the copy text: `fn` calls `prism_copy_put` (any number of times) and a copy that wrote nothing copies
/// nothing. NULL restores the built-in selection text. `PRISM_ERR_KIND` on a kind that does not copy.
pub export fn prism_control_on_copy(c: ?*PrismControl, fn_: ?PrismCopyFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const lk = listLikeOf(node) orelse return PRISM_ERR_KIND;
    node.copy_cb = fn_;
    setCopyOf(lk, if (fn_ != null) .{ .custom = copyTrampoline } else .selection);
    return PRISM_OK;
}
/// Append `len` bytes of UTF-8 to the copy text. Only inside a `PrismCopyFn` (else `PRISM_ERR_STATE`); the bytes are
/// copied at the call. `PRISM_ERR_OOM` fails the copy.
pub export fn prism_copy_put(out: ?*PrismCopyOut, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const rec: *CopyOut = @ptrCast(@alignCast(out orelse return PRISM_ERR_NULL));
    const w = rec.writer orelse return PRISM_ERR_STATE;
    if (len == 0) return PRISM_OK;
    const p = ptr orelse return PRISM_ERR_NULL;
    w.writeAll(p[0..len]) catch {
        rec.failed = true;
        return PRISM_ERR_OOM;
    };
    return PRISM_OK;
}
/// Told what the clipboard answered after a copy that offered text (`prism_clipboard_result`); NULL clears it.
pub export fn prism_control_on_copied(c: ?*PrismControl, fn_: ?PrismCopiedFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const lk = listLikeOf(node) orelse return PRISM_ERR_KIND;
    node.copied_cb = fn_;
    const h: ?prism.OnCopied = if (fn_ != null) copiedTrampoline else null;
    switch (lk) {
        inline else => |b| b.on_copied = h,
    }
    return PRISM_OK;
}
/// One row-style hook for a List, TableView or TreeView (`PrismRowStyleFn`); NULL clears it.
pub export fn prism_control_on_row_style(c: ?*PrismControl, fn_: ?PrismRowStyleFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const lk = listLikeOf(node) orelse return PRISM_ERR_KIND;
    node.row_style_cb = fn_;
    switch (lk) {
        .list => |b| b.row_style = if (fn_ != null) listRowStyleTrampoline else null,
        .table => |b| b.row_style = if (fn_ != null) tableRowStyleTrampoline else null,
        .tree => |b| b.row_style = if (fn_ != null) treeRowStyleTrampoline else null,
    }
    node.control().invalidate(.visual);
    return PRISM_OK;
}
pub export fn prism_control_set_observe_cap(c: ?*PrismControl, cap: u16, tombstone: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const ctrl = node.control();
    ctrl.observe_cap = capOf(cap);
    ctrl.tombstone = tombstone != 0;
    return PRISM_OK;
}
pub export fn prism_control_add_action(c: ?*PrismControl, verb: u8, cap: u16, fn_: ?PrismActionFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    return addAction(node, verb, cap, fn_);
}
pub export fn prism_control_invoke(c: ?*PrismControl, verb: u8, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const v = std.enums.fromInt(prism.Verb, verb) orelse return PRISM_ERR_ARG;
    if (n > 0 and caps == null) return PRISM_ERR_NULL;
    prism.invokeAction(node.control(), v, capSetOf(caps, n) catch |e| return statusOf(e)) catch |err| return switch (err) {
        error.Denied => PRISM_ERR_DENIED,
        error.ActionNotFound => PRISM_ERR_NOT_FOUND,
        error.Disabled => PRISM_ERR_STATE, // a disabled control refuses every verb
        // A verb registered with a NULL callback is a discoverable, cap-gated action with nothing to run
        // (`prism_c.h`: the callback MAY be NULL): presenting the cap succeeds, as it always has.
        error.NoHandler => PRISM_OK,
    };
    return PRISM_OK;
}
pub export fn prism_control_rect(c: ?*PrismControl, out_x: ?*u16, out_y: ?*u16, out_w: ?*u16, out_h: ?*u16) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (out_x == null or out_y == null or out_w == null or out_h == null) return PRISM_ERR_NULL;
    const r = node.control().rect;
    out_x.?.* = r.x;
    out_y.?.* = r.y;
    out_w.?.* = r.w;
    out_h.?.* = r.h;
    return PRISM_OK;
}

// ── the §4a variable-count string sink (new in ABI major 2) ───────────────────────────────────────
/// Push one string into a §4a `PrismStrSink`, copied in at the push (never a borrowed pointer past this
/// call — c-abi.md §3). `PRISM_ERR_STATE` while the record is CLOSED (before its first `beginCall` or
/// after an `endCall`, outside any callback) — checked, not UB, exactly like every other out-of-order
/// call in this ABI. This check is RECORD-scoped, not call-scoped (c-abi.md §4a, 01M28PCSY finding 3): a
/// caller that keeps a `PrismStrSink*` past its own callback's return and pushes once the SAME record
/// has been reopened for a LATER call of this consumer still passes (`open == true`) and lands its push
/// in that later call's list — a documented residual of reusing one fixed record/address per consumer,
/// not a gap this function can close without the ABI handing back a value that changes identity every
/// call. A failed push
/// (`PRISM_ERR_NULL` for `ptr == NULL, len > 0`; `PRISM_ERR_OOM`) marks the whole sink failed — a
/// consumer never shows a silently partial list (§4a "all or nothing").
pub export fn prism_strsink_push(s: ?*PrismStrSink, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const sink = sinkOf(s) orelse return PRISM_ERR_NULL;
    if (!sink.open) return PRISM_ERR_STATE;
    if (len > 0 and ptr == null) {
        sink.failed = true;
        return PRISM_ERR_NULL;
    }
    const bytes = sliceOf(ptr, len) catch |e| return statusOf(e);
    const offset = sink.bytes.items.len;
    sink.bytes.appendSlice(sink.alloc, bytes) catch {
        sink.failed = true;
        return PRISM_ERR_OOM;
    };
    sink.spans.append(sink.alloc, .{ offset, bytes.len }) catch {
        sink.failed = true;
        return PRISM_ERR_OOM;
    };
    return PRISM_OK;
}

// ── signals (str / u8 / u32(usize) / f32 — census 2026-09-05, c-abi.md §6) ─────────────────────────
/// The one signal constructor: allocate the record in the tree arena, register it in `signal_list` (so
/// `Tree.deinit` frees its buffers), and return its handle. `last_error` is set either way.
fn newSignal(tree: *Tree, body: @FieldType(SignalNode, "body")) ?*PrismSignal {
    const node = tree.arena.allocator().create(SignalNode) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = std.meta.activeTag(body), .tree = tree, .body = body };
    tree.signal_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_signal_str_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const bytes = sliceOf(ptr, len) catch |e| {
        tree.last_error = statusOf(e);
        return null;
    };
    const handle = newSignal(tree, .{ .str = prism.Signal([]const u8).init(&.{}) }) orelse return null;
    // Registered before its buffer exists, so a failed copy leaves a record `Tree.deinit` frees and no C caller
    // ever sees (the handle is not returned).
    const node = signalOf(handle).?;
    node.str_buf.appendSlice(tree.galloc, bytes) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.body = .{ .str = prism.Signal([]const u8).init(node.str_buf.items) };
    return handle;
}
pub export fn prism_signal_str_set(s: ?*PrismSignal, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .str) return PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    const bytes = sliceOf(ptr, len) catch |e| return statusOf(e);
    const sig = &node.body.str;
    if (std.mem.eql(u8, sig.get(), bytes)) return PRISM_OK; // no-op write is silent (c-abi.md §6)
    // Stage into a FRESH buffer before touching anything: `sig.get()` above still points at the OLD
    // `str_buf`, so replacing it in place before the compare would make every write read as a no-op
    // (the aliasing hazard `replaceBuf` avoids) — and `bytes` may itself alias the OLD buffer
    // (`set_text`-style feedback), which `replaceBuf`'s copy-then-swap handles too.
    replaceBuf(u8, node.tree.galloc, &node.str_buf, bytes) catch return PRISM_ERR_OOM;
    // BUG-1 (cabi review 01M1SQ5S3P): `replaceBuf` just freed the OLD `str_buf` allocation that
    // `sig.value` still points at. `sig.set(...)` would internally re-compare `sig.value` (now
    // DANGLING) against the new bytes via `contentEql` — a use-after-free read, and on an
    // equal-LENGTH old/new pair a spurious "equal" that leaves `sig.value` dangling forever (the
    // notify that should have re-pointed it never runs). The equality check above ALREADY proved
    // `bytes` differs from the true old content, so bypass `Signal.set`'s own (now-unsound) compare
    // entirely: `replace` assigns and notifies without comparing.
    sig.replace(node.str_buf.items);
    return PRISM_OK;
}
pub export fn prism_signal_str_get(s: ?*PrismSignal, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .str) return PRISM_ERR_KIND;
    const op = out_ptr orelse return PRISM_ERR_NULL;
    const ol = out_len orelse return PRISM_ERR_NULL;
    const v = node.body.str.get();
    // N2 (01M1TAHM6C): this used to pass `v.ptr` through as-is, an undocumented exception to the
    // "an empty OUT string's ptr is NULL" rule the header preamble documents (an empty-but-allocated
    // `str_buf` has a real, non-NULL, zero-length backing pointer) -- apply the rule instead of adding a
    // named exception. (`prism_textblock_get_text` carried the ONE other named exception at the time
    // this comment was written; 01M1TT636 later applied the same rule there too, so the preamble now
    // states it with no carved-out exceptions at all.)
    op.* = if (v.len > 0) v.ptr else null;
    ol.* = v.len;
    return PRISM_OK;
}
pub export fn prism_signal_u8_new(t: ?*PrismTree, v: u8) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    return newSignal(tree, .{ .u8 = prism.Signal(u8).init(v) });
}
pub export fn prism_signal_u8_set(s: ?*PrismSignal, v: u8) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u8) return PRISM_ERR_KIND;
    node.body.u8.set(v);
    return PRISM_OK;
}
pub export fn prism_signal_u8_get(s: ?*PrismSignal, out_v: ?*u8) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u8) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = node.body.u8.get();
    return PRISM_OK;
}
pub export fn prism_signal_u32_new(t: ?*PrismTree, v: u32) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    return newSignal(tree, .{ .u32 = prism.Signal(usize).init(@as(usize, v)) });
}
pub export fn prism_signal_u32_set(s: ?*PrismSignal, v: u32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u32) return PRISM_ERR_KIND;
    node.body.u32.set(@as(usize, v));
    return PRISM_OK;
}
pub export fn prism_signal_u32_get(s: ?*PrismSignal, out_v: ?*u32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u32) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    // Real UI indices never approach usize's range on any host; a value that somehow did is clamped
    // rather than wrapped (std.math.cast semantics would ERR_ARG here, but there is no failure path on
    // a pure getter — c-abi.md §7 reserves error returns for checkable PRECONDITIONS, not this).
    out.* = std.math.cast(u32, node.body.u32.get()) orelse std.math.maxInt(u32);
    return PRISM_OK;
}
pub export fn prism_signal_f32_new(t: ?*PrismTree, v: f32) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    return newSignal(tree, .{ .f32 = prism.Signal(f32).init(v) });
}
pub export fn prism_signal_f32_set(s: ?*PrismSignal, v: f32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .f32) return PRISM_ERR_KIND;
    node.body.f32.set(v);
    return PRISM_OK;
}
pub export fn prism_signal_f32_get(s: ?*PrismSignal, out_v: ?*f32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .f32) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = node.body.f32.get();
    return PRISM_OK;
}

// ── Tag's second ctor variant (class D, 01M1ST0E4) ─────────────────────────────────────────────────
// `Tag.initClosable` is a SECOND constructor on the already-tabled MECHANICAL `tag` entry (kind_tag
// already registered by spec.zig's plain `Tag.init` row) -- no new Kind/Node.body arm is needed, so this
// is a hand export placed directly beside the mechanical table (`generated.zig`) rather than a new
// `frozen` spec entry. `Tag.onKeystroke` goes through `invokeAction` on `control.actions`, and `addAction`
// below points `control.actions` at `node.actions` (the Tag leaves a slice it did not install alone), so
// the keyboard path and the agent-invoke path read ONE action table: a later `prism_control_add_action(tag,
// .invoke, ...)` re-registering the verb with a different cap/callback changes both at once.
pub export fn prism_tag_new_closable(t: ?*PrismTree, ptr: ?[*]const u8, len: usize, cap: u16, fn_: ?PrismActionFn) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    const label = copyToArena(tree, sliceOf(ptr, len) catch |e| {
        tree.last_error = statusOf(e);
        return null;
    }) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(generated.Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .tag = prism.Tag.initClosable(label, .{ .verb = .invoke, .cap = capOf(cap), .handler = if (fn_ != null) trampolines[0] else null }) } };
    node.control().ctx = node;
    // `Tag.initClosable` seeds no built-in ACTIONS of its own (`.actions = &.{}`, tag.zig) -- unlike
    // Checkbox's `.toggle` -- so this is a harmless no-op here (builtin_count/n_actions stay 0) rather
    // than the "only ctor that skips it" special case it used to be (01M1T5HZV item 3a): every ctor
    // now runs the same seeding step, and the addAction call right below still lands the close action
    // in slot 0 exactly as before.
    seedBuiltins(node);
    _ = addAction(node, @backingInt(prism.Verb.invoke), cap, fn_);
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}

// ── smaller class-C omissions (01M1SZMYSK) — hand exports beside the mechanical entries, exactly like
// Tag.initClosable above; each attaches to an ALREADY-mechanical spec.zig entry (completionpopup/
// statusbar/propertygrid) and needs no new Kind ────────────────────────────────────────────────────
/// CompletionPopup's `on_accept` — omitted from 01M1ST0DX's landing because its signature (ctx-only, no
/// `*Control`) collided with `prism_str_fn`'s own shape; wired here via `onAcceptTrampoline` instead of
/// inventing a new typedef (c-abi.md §12).
pub export fn prism_completionpopup_on_accept(c: ?*PrismControl, fn_: ?PrismStrFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const cp = node.bodyOf(.completionpopup) orelse return PRISM_ERR_KIND;
    // c-abi.md §9b: a Repl-owned popup's accept hook is owned by the Repl seam itself (it applies the
    // choice to the Repl's input, `repl.zig.txt`'s `popupOnAccept`) — a caller registering its own here
    // would silently die the next time the seam re-wires `on_accept` on Tab. Checked, not silently allowed.
    if (node.extra == .repl_popup) return PRISM_ERR_STATE;
    node.str_cb = fn_;
    cp.ctx = node;
    cp.on_accept = if (fn_ != null) onAcceptTrampoline else null;
    return PRISM_OK;
}

/// StatusBar's second ctor variant — `initWidths(panes, widths)` — a distinct `ctor_fn` the table's
/// one-ctor-per-spec shape can't express alongside the plain `init(panes)` already tabled (same
/// constraint as Image's omitted `initSized`). `widths` are ABSTRACT LAYOUT UNITS (scaled by the layout
/// context's `unit_w` like `Grid.Track.fixed`: columns in a terminal, average-char widths natively) — NOT
/// pixels — except `PRISM_PANE_FIT` (0xFFFF), which sizes that pane to its current text. `widths` may be
/// shorter than `panes` (StatusBar.paneEdges falls back to equal-share for the unspecified tail) or empty
/// (equal-share throughout). The last pane always fills the remainder.
/// A `prism_statusbar_new_widths` width entry meaning "fit this pane to its text" (`StatusBar.PaneWidth.fit`).
pub const PRISM_PANE_FIT: u16 = abi.PANE_FIT;

pub export fn prism_statusbar_new_widths(
    t: ?*PrismTree,
    panes_ptrs: ?[*]const ?[*]const u8,
    panes_lens: ?[*]const usize,
    panes_n: usize,
    widths: ?[*]const u16,
    widths_n: usize,
) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (panes_n > 0 and (panes_ptrs == null or panes_lens == null)) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    const given_widths = sliceOfU16(widths, widths_n) catch |e| {
        tree.last_error = statusOf(e);
        return null;
    };
    const panes = copyStrArray(tree, panes_ptrs, panes_lens, panes_n) catch |e| {
        tree.last_error = statusOf(e);
        return null;
    };
    const w = tree.arena.allocator().alloc(prism.StatusBar.PaneWidth, widths_n) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    for (w, 0..) |*slot, i| {
        const v = given_widths[i];
        slot.* = if (v == PRISM_PANE_FIT) .fit else .{ .units = v };
    }
    const node = tree.arena.allocator().create(generated.Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .statusbar = prism.StatusBar.initSized(panes, w) } };
    return commitNode(tree, node);
}

/// PropertyGrid's `selected` — `PropertyGrid.setSelected`, hand-written rather than routed through the
/// mechanical `Setter` vocabulary (no `SetterKind` fits an optional-clearing set). `has_value = 0` clears the selection (`selected = null`).
pub export fn prism_propertygrid_set_selected(c: ?*PrismControl, has_value: u8, idx: u32) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    // N3 (01M1TAHM6C): an out-of-range index used to be silently accepted (a plain field write; nothing
    // downstream range-checks `selected` before reading `rows[selected]`, harmless only because nothing
    // currently reads OOB, not because it's a designed no-op) -- uniform convention with accordion/
    // breadcrumb's PRISM_ERR_ARG rather than a THIRD undocumented "index" behavior beside their ERR_ARG
    // and List's clamp.
    const pg = node.bodyOf(.propertygrid) orelse return PRISM_ERR_KIND;
    pg.setSelected(if (has_value != 0) @as(usize, idx) else null) catch return PRISM_ERR_ARG;
    return PRISM_OK;
}
/// PropertyGrid's `on_commit(row, new_value)` — the payload doesn't fit any existing `CbKind`; wired via
/// the new `PrismIndexStrFn`.
pub export fn prism_propertygrid_on_commit(c: ?*PrismControl, fn_: ?PrismIndexStrFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const pg = node.bodyOf(.propertygrid) orelse return PRISM_ERR_KIND;
    node.idx_str_cb = fn_;
    pg.on_commit = if (fn_ != null) onPropertyGridCommitTrampoline else null;
    return PRISM_OK;
}

/// TabControl's `selected_tab_style`: `fg` inks the selected tab's label (0 = the accent), `bg` fills it (0 = none).
/// Both are `prism_color`; an out-of-range byte is `PRISM_ERR_ARG` and writes nothing.
pub export fn prism_tabcontrol_set_selected_tab_style(c: ?*PrismControl, fg: u8, bg: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const b = node.bodyOf(.tabcontrol) orelse return PRISM_ERR_KIND;
    const f = colorArg(fg) catch return PRISM_ERR_ARG;
    const g = colorArg(bg) catch return PRISM_ERR_ARG;
    b.selected_tab_style = .{ .fg = f, .bg = g };
    node.control().invalidate(.visual);
    return PRISM_OK;
}

// ── the headless seam (c-abi.md §9) ────────────────────────────────────────────────────────────────
pub export fn prism_tree_layout(t: ?*PrismTree, root: ?*PrismControl, w: u16, h: u16) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
    if (tree.in_draw > 0) return PRISM_ERR_STATE; // from a row-style callback: the surface is mid-render
    if (node.tree != tree) return PRISM_ERR_ARG;
    if (w == 0 or h == 0) return PRISM_ERR_ARG;
    const needs_alloc = tree.surface == null or tree.surface.?.w != w or tree.surface.?.h != h;
    if (needs_alloc) {
        // Build the replacement FIRST: a failed init must leave the old surface in place, never a freed one.
        const fresh = prism.Surface.init(tree.galloc, w, h) catch return PRISM_ERR_OOM;
        if (tree.surface) |*s| s.deinit(tree.galloc);
        tree.surface = fresh;
    }
    tree.gate = prism.FrameGate.init(node.control(), &tree.overlay);
    tree.area = .{ .x = 0, .y = 0, .w = w, .h = h };
    // Force a full measure/arrange/render regardless of dirty state — a per-subtree memo would
    // otherwise leave a freshly (re)allocated Surface blank (prism_c.h `prism_tree_layout`). The gate also
    // publishes the surface size as the overlay's bounds (see `gateBegin`) and records that this seam
    // has now seen the layer's current generation.
    _ = gateBegin(tree, &tree.gate.?, tree.area, true);
    cellPaint(tree);
    return PRISM_OK;
}

/// `FrameGate.begin` on one of the tree's gates. The overlay's bounds are the LIVE projection's: while
/// `prism_tree_run` runs, its loop publishes the terminal's size every frame and a host-embed seam's call
/// must not overwrite it (01M28T85G RISK 10), so a running tree gets its bounds back.
fn gateBegin(tree: *Tree, gate: *prism.FrameGate, area: prism.Rect, force: bool) bool {
    const live = tree.overlay.bounds;
    const painted = gate.begin(area, force);
    if (tree.running) tree.overlay.bounds = live;
    return painted;
}

/// The cell seam's rasterizer: clear, render the tree, composite the overlay stack (01M1TT62Z) over it —
/// the "main tree, then overlays on top" order `OverlayLayer.render`'s own doc comment mandates.
fn cellPaint(tree: *Tree) void {
    const surf = &tree.surface.?;
    @memset(surf.cells, .{});
    tree.gate.?.sched.root.render(surf);
    tree.overlay.render(surf, tree.gate.?.sched.ctx);
}
pub export fn prism_tree_frame(t: ?*PrismTree, out_painted: ?*u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (tree.gate == null or tree.surface == null or tree.in_draw > 0) return PRISM_ERR_STATE;
    // The gate implements exactly the contract this export documents: measure iff measure-dirty, arrange
    // iff arrange-dirty, paint iff visual-dirty, no-op if clean.
    // The one C callback a render reaches is the row-style callback (List / TableView / TreeView `row_style`): it runs
    // from this paint, inside `rowStyleOf`'s `in_draw` bracket, and a re-entrant `prism_tree_layout` / `_frame` from it
    // would free or rewrite the surface being painted, so those return `PRISM_ERR_STATE` while `in_draw` is nonzero.
    // `SubscriberList.notify` only ever calls `Control.invalidate`, never a C callback. A future draw-time callback must
    // take the same `in_draw` bracket (R16, `notify`'s swap-remove-during-iterate hazard, becomes live with one).
    //
    // 01M1TT62Z: the root is only re-cleared + re-rendered when it is visual-dirty (the incremental
    // contract above) — a popup opened/closed since the last frame, or an entry's own repaint (a moved
    // menu highlight), does NOT dirty the root, so left alone it would leave STALE overlay pixels baked
    // into `surface` (open: never painted; close: never erased; highlight: never moved). The gate folds
    // that into the SAME incremental contract (`invalidateAll` on an overlay change) instead of a second
    // repaint path, so `painted` comes back true exactly when the composite has to fire. It asks with
    // this seam's OWN generation, so a frame polled while `prism_tree_run` is up can't consume a change
    // the running loop still has to draw (01M28T85G RISK 10/11).
    const painted = gateBegin(tree, &tree.gate.?, tree.area, false);
    if (painted) cellPaint(tree);
    if (out_painted) |op| op.* = @intFromBool(painted);
    return PRISM_OK;
}
/// Write one byte of row output, counting the TOTAL needed length regardless of whether it fit —
/// the `PRISM_ERR_TOO_SMALL` contract (`*out_len` = bytes needed even when `cap` was too small;
/// computed independently of what fit, unlike `Surface.dumpPlain`'s silent drop).
inline fn putRowByte(buf: ?[*]u8, cap: usize, needed: *usize, byte: u8) void {
    if (needed.* < cap) buf.?[needed.*] = byte;
    needed.* += 1;
}
pub export fn prism_tree_row_text(t: ?*PrismTree, y: u16, buf: ?[*]u8, cap: usize, out_len: ?*usize) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const ol = out_len orelse return PRISM_ERR_NULL;
    // R1 (cabi review 01M1SQ5S3P): `putRowByte` below unwraps `buf.?` whenever `needed < cap` — a NULL
    // `buf` with `cap > 0` reached that unconditionally and panicked. Every other buffer-pair export
    // (`prism_tree_semantic`) already guards this; row_text didn't.
    if (cap > 0 and buf == null) return PRISM_ERR_NULL;
    if (tree.surface == null) return PRISM_ERR_STATE;
    const s = &tree.surface.?;
    if (y >= s.h) return PRISM_ERR_ARG;
    var needed: usize = 0;
    var glyphs = s.rowGlyphs(y);
    while (glyphs.next()) |g| for (g) |b| putRowByte(buf, cap, &needed, b);
    ol.* = needed;
    if (needed > cap) return PRISM_ERR_TOO_SMALL;
    return PRISM_OK;
}
pub export fn prism_tree_set_focus(t: ?*PrismTree, controls: ?[*]const ?*PrismControl, n: usize) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    // BUG-2 (cabi review 01M1SQ5S3P): `prism_tree_run` shares `&tree.ring` with the running loop
    // (below), so a re-set is now VISIBLE to it rather than use-after-free — but re-pointing the focus
    // order out from under a loop mid-iteration is still surprising behavior a caller almost certainly
    // didn't intend from a callback; refuse it outright instead (defense in depth, per the fix note).
    if (tree.running or tree.in_draw > 0) return PRISM_ERR_STATE;
    const given = sliceOfControls(controls, n) catch |e| return statusOf(e);
    const items = tree.galloc.alloc(*prism.Control, n) catch return PRISM_ERR_OOM;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const node = nodeOf(given[i]) orelse {
            tree.galloc.free(items);
            return PRISM_ERR_NULL;
        };
        if (node.tree != tree) {
            tree.galloc.free(items);
            return PRISM_ERR_ARG;
        }
        items[i] = node.control();
    }
    tree.ring.replace(items); // unlights the old target, lights item 0
    if (tree.focus_items.len > 0) tree.galloc.free(@constCast(tree.focus_items));
    tree.focus_items = items;
    return PRISM_OK;
}
pub export fn prism_tree_key(t: ?*PrismTree, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const out = out_consumed orelse return PRISM_ERR_NULL;
    const ks = prism.Keystroke.fromWire(key) orelse return PRISM_ERR_ARG;
    // Committed text on the pixel seam ends the host's composition and is swallowed when it repeats what a focus move
    // already committed (`PixelSession.beginCommit`, the same step `PixelSession.text` takes); a swallowed scalar is consumed.
    if (tree.px) |sess| if (ks == .text) {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(ks.text, &buf) catch return PRISM_ERR_ARG;
        if (!sess.beginCommit(buf[0..n])) {
            out.* = 1;
            return PRISM_OK;
        }
    };
    // The overlay's topmost entry with a wired `on_keystroke` owns the keyboard, exclusively (`OverlayLayer.
    // routeKey` — the SAME rule both terminal loops apply via `prism.routeLoopKey`, so a headless host
    // and a real run agree key for key; rendering-projections.md §3a): an open ContextMenu takes every
    // key (Up/Down/Enter/Right/Left/Escape — its generic `on_keystroke`), consumed or not, and nothing leaks to
    // the background tree. A key-transparent top (a Repl's CompletionPopup, which the Repl drives) or an
    // empty layer falls to the FocusRing. c-abi.md §9b: an `on_keystroke` reached from here may push/pop the
    // overlay through the core Zig OverlayLayer API directly — every mutation bumps the layer's own
    // generation, so no bookkeeping is needed here.
    if (tree.overlay.routeKey(ks)) |consumed| {
        out.* = @intFromBool(consumed);
        return PRISM_OK;
    }
    // Step 2a of `routeLoopKey`: an Alt+letter/digit chord goes to the focused control first, then to the access-key
    // router over the focused control's tree; neither took it: 0 (a host may leave the chord to its platform).
    if (prism.mnemonic_router.chordChar(ks)) |ch| {
        var used = tree.ring.handleKey(ks);
        if (!used) if (prism.mnemonic_router.scopeRoot(&tree.ring)) |root| {
            used = prism.mnemonic_router.route(root, &tree.ring, ch, .{});
        };
        out.* = @intFromBool(used);
        return PRISM_OK;
    }
    // An arrow is the focused control's alone (`FocusRing.handleArrow`): a claimed arrow, a text caret's edge and
    // a radio group's move answer 1; one nobody keeps answers 0, and no arrow moves focus between controls.
    // `raw_arrows` is a RUN option (the control alone, no caret or radio rule): this headless call has no such
    // mode and always applies the rule.
    if (ks.isArrow()) {
        out.* = @intFromBool(tree.ring.handleArrow(ks));
        return PRISM_OK;
    }
    // The context request chord (the Menu key / Shift+F10): the ring first, as `routeLoopKey` does; declined,
    // it is a keyboard context request at the focused control's shown bottom-left (c-abi.md §9h).
    var consumed = tree.ring.handleKey(ks);
    if (!consumed and ks.isContextRequest()) consumed = prism.keyboardContextRequest(&tree.ring);
    out.* = @intFromBool(consumed);
    return PRISM_OK;
}

// ── the host-embed pixel seam (c-abi.md §9c, 01M1TT63N) ────────────────────────────────────────────
// The THIRD hosting mode. `prism_tree_run`'s two modes each have prism own the OS surface AND the event
// loop (a terminal, or a USER32 window with an HWND per leaf); a WinForms/WPF/Avalonia host already owns
// both and cannot call a blocking loop. The headless seam (§9) has the right SHAPE for such a host —
// host-driven, non-blocking, pull-based — but its output is a cell text grid, so a host can assert on
// `row_text` and cannot draw a beveled button. These four exports are that seam in PIXELS:
// `_layout_px`/`_frame_px` paint into a tree-owned `PixelSurface`, `prism_tree_pixels` borrows the RGBA
// buffer for the host's own blit, and `prism_tree_pointer` routes the host's own pointer device.
//
// The pixel projection is `render/pixel_surface.zig`'s `paintSurface` recursion — the SAME one Enix's
// `user/lib/prism_windowed.zig` presents through — driven exactly as that (metal-proven) caller drives it:
// the measure/arrange runs on the PIXEL `LayoutContext`
// (`layoutContextNative`, so a control measures at its true bevel+pad-inclusive native height), and the
// CellAdapter's cell buffer stays CLEARED so a paintless container resolves to the theme background
// instead of a cell render mispositioned by the pixel-unit rects.

/// Resolve the two theme values the pixel seam paints with. The selected preset supplies the COLOR
/// identity; `pixel` metrics are supplied unconditionally (`orelse .{}` — the stock Win9x/USER32
/// dimensional literals), because this seam IS a pixel projection: a cell-only theme would make
/// `BackendPolicy.resolve` veto every node to `.cell` (`pixel_surface.zig`: "no pixel metrics to paint
/// with"), and with the cell buffer deliberately blank that renders an empty window rather than a
/// terminal look. Picking `default` therefore yields a pixel-native BLACK/GREEN program, not a refusal —
/// which is Enix's `theming.md`'s own ruling that a palette and its dimensional metrics are separate choices.
fn resolveThemes(tag: ThemeTag) struct { prism.Theme, prism.pixel_surface.PixelTheme } {
    var t: prism.Theme = switch (tag) {
        .default => prism.theme.default,
        .light => prism.theme.light,
        .high_contrast => prism.theme.high_contrast,
        .classic => prism.theme.classic,
        .native => prism.theme.native,
        .system => prism.theme.system_native,
    };
    if (t.pixel == null) t.pixel = .{};
    return .{ t, prism.pixel_surface.pixelThemeFrom(&t) };
}

/// §9d validation. SEPARATE from the apply below, and called first, so every rejectable field is
/// checked BEFORE anything on the tree is written: a rejected options struct leaves the surface a host
/// is already blitting exactly as it was, rather than half-reconfigured (the same "stage, then commit"
/// rule `_layout_px`'s buffer realloc already follows). Returns the two checked tags, or null.
const PixelTags = struct { tag: ThemeTag, face: FontTag };
fn validatePixelOptions(o: *const PrismPixelOptions) ?PixelTags {
    if (o.struct_size != @sizeOf(PrismPixelOptions)) return null;
    if (o.flags & ~PIXEL_OPT_KNOWN != 0) return null;
    const tag = std.enums.fromInt(ThemeTag, o.theme) orelse return null;
    const face = std.enums.fromInt(FontTag, o.font) orelse return null;
    if (o.font_scale > prism.pixel_surface.max_font_scale) return null;
    _ = std.enums.fromInt(prism.BevelDepth, o.bevel_depth) orelse return null; // a MODE (0 = solid, 1 = gradient), not a length
    return .{ .tag = tag, .face = face };
}

/// Which cell `Color` each `ColorToken` is remapped to when a caller supplies its own palette — the
/// one with that token's ORDINAL as its `paletteIndex`, so role *i* resolves to `colors[i]`.
///
/// The indirection is forced by where a `paint` body's color actually comes from, which is NOT the
/// `PixelTheme`'s role fields: a body asks `theme.color(token)` for a cell `Color` and resolves THAT
/// through `PixelTheme.resolveCell`, which sends every named color through the 8-entry `palette` and
/// consults the role fields only for `.default`. So overriding the role fields alone changes the
/// surface clear and nothing else — a caller-supplied palette that silently did not reach a single
/// widget. Remapping the eight tokens onto the eight distinct palette slots, and filling those slots
/// with the caller's colors, is what makes the eight role colors independently selectable at all.
///
/// Its one visible consequence, stated in the header: under a caller palette the cell color VOCABULARY
/// is the caller's eight roles too, so a control given an explicit `prism_color` resolves to one of
/// them rather than to the dim-ANSI value that color names elsewhere.
const role_cell: [8]prism.Color = .{ .black, .red, .green, .yellow, .blue, .magenta, .cyan, .white };
comptime {
    for (role_cell, 0..) |c, i| {
        if (prism.pixel_surface.paletteIndex(c, false) != i) @compileError(
            "role_cell[i] must be the cell Color whose paletteIndex is i — the caller-palette remap depends on it",
        );
    }
    if (@typeInfo(prism.ColorToken).@"enum".field_names.len != role_cell.len) @compileError(
        "role_cell must have one entry per ColorToken",
    );
}

/// Build the `PixelSession` configuration a VALIDATED options struct asks for. Order: the preset, then
/// the caller's palette, then the caller's box metrics, then (in the session) the DPI rescale, then the
/// face.
fn pixelConfigOf(tree: *Tree, o: *const PrismPixelOptions, v: PixelTags) prism.PixelSession.Config {
    var t, var pt = resolveThemes(v.tag);
    // `pixelThemeFrom` points `pt.system` at the classic table; the host's pushed colours (`prism_tree_set_system_colors`)
    // live in the tree, so every fixed pixel theme must read THEM (a `sys_*` role under NATIVE/DEFAULT/... is the host's).
    pt.system = &tree.system_colors;
    var cfg = prism.PixelSession.Config{ .theme = t, .overlay = &tree.overlay, .ring = &tree.ring, .dpi = o.dpi, .system = &tree.system_colors };
    if (o.flags & PRISM_PIXEL_OPT_COLORS != 0) {
        cfg.palette = o.colors; // the session keeps the eight values `PixelTheme.palette` points at
        inline for (@typeInfo(prism.ColorToken).@"enum".field_names, 0..) |name, i| {
            @field(pt, name) = o.colors[i]; // the `.default` half + the surface clear
            @field(t, name) = role_cell[i]; // the token -> palette-slot remap (see above)
        }
    }
    if (o.flags & PRISM_PIXEL_OPT_METRICS != 0) {
        t.pixel = .{
            .control_pad = o.control_pad,
            .control_gap = o.control_gap,
            .bevel_width = o.bevel_width,
            .bevel_depth = std.enums.fromInt(prism.BevelDepth, o.bevel_depth).?, // validated by `validatePixelOptions`
            .border_radius = o.border_radius,
            .focus_ring_inset = o.focus_ring_inset,
            .focus_ring_width = o.focus_ring_width,
            .button_pad_h = o.button_pad_h,
            .button_pad_v = o.button_pad_v,
            .checkbox_box_px = o.checkbox_box_px,
            .scrollbar_thick = o.scrollbar_thick,
            .hover_mix = o.hover_mix,
        };
    }
    // `scaledBitmapMetrics` takes its base COMPTIME (it monomorphizes `textWidth` on the scaled cell
    // width), so the face selection is a switch over two comptime constants, not a runtime value fed in.
    cfg.metrics = switch (v.face) {
        .font_8x16 => prism.pixel_surface.scaledBitmapMetrics(prism.pixel_surface.font8x16_metrics, o.font_scale),
        .font_8x8 => prism.pixel_surface.scaledBitmapMetrics(prism.pixel_surface.font8x8_metrics, o.font_scale),
    };
    cfg.theme = t;
    // The system theme keeps no fixed PixelTheme: the session derives it from `tree.system_colors` (`pixelThemeFromSys`) and re-derives it
    // when the host reports new ones. Explicit caller colours pin the palette, as for any other base.
    cfg.ptheme = if (v.tag == .system and o.flags & PRISM_PIXEL_OPT_COLORS == 0) null else pt;
    return cfg;
}

/// The unit a menu opened from C is sized in: the pixel session's `LayoutContext` when the host-embed seam is laid
/// out, cells otherwise (the headless seam's gate is the cell look). The menu keeps the null anchor (it floats from
/// whatever root is projected, so `prism_tree_semantic` of any root still carries it) and takes the unit
/// separately, through `ContextMenu.openIn`.
pub fn menuUnit(tree: *Tree) prism.LayoutContext {
    if (tree.px) |sess| return sess.gate.sched.ctx;
    return prism.layout.cell;
}

/// One pixel-seam frame on the session. A running `prism_tree_run` loop owns the overlay's bounds (see
/// `gateBegin`), so they are put back when the tree is running.
fn pxFrame(tree: *Tree, sess: *prism.PixelSession) prism.PixelSession.FrameResult {
    const live = tree.overlay.bounds;
    const r = sess.frame(@import("prism_terminal").hostNow()); // the OS clock: it times the held press's repeat (`PointerRouter.held`); the seam sets no on_tick
    if (tree.running) tree.overlay.bounds = live;
    return r;
}

/// Measure + arrange `root` at `w × h` PIXELS and paint it into a tree-owned truecolor surface.
/// Re-callable; a different size reallocates the buffer AND forces a full relayout + repaint, exactly as
/// `prism_tree_layout` does for the cell seam (a per-subtree memo would otherwise leave the fresh buffer
/// blank). `theme` is a `ThemeTag` wire value; an unknown one is `PRISM_ERR_ARG`, never an
/// `@fromBackingInt` (§5).
///
/// Retained unchanged at ABI 4.2 and IMPLEMENTED as `prism_tree_layout_px_opts` with a default-filled
/// options value — ONE implementation, so the preset form and the options form cannot drift into two
/// behaviours (§9d).
pub export fn prism_tree_layout_px(t: ?*PrismTree, root: ?*PrismControl, w: u16, h: u16, theme: u8) callconv(.c) i32 {
    const opts = PrismPixelOptions{ .struct_size = @sizeOf(PrismPixelOptions), .theme = theme };
    return prism_tree_layout_px_opts(t, root, w, h, &opts);
}

/// `prism_tree_layout_px` with a caller-supplied palette, box metrics, DPI and font instead of a bare
/// preset tag (c-abi.md §9d) — identical in every other respect, including the reallocate-and-full-
/// repaint on a size change. `opts` is a VERSIONED struct (`struct_size` first, §10a): the library
/// rejects a size it does not recognize with `PRISM_ERR_ARG`, which is what lets the palette, the box
/// model and the font selection each gain a field later without a major bump. An unknown theme tag,
/// font tag, flag bit, or an out-of-range `font_scale` is likewise `PRISM_ERR_ARG`, and NOTHING on the
/// tree is written before every one of them has passed — a rejected call leaves the surface a host is
/// already blitting exactly as it was, rather than half-reconfigured.
pub export fn prism_tree_layout_px_opts(
    t: ?*PrismTree,
    root: ?*PrismControl,
    w: u16,
    h: u16,
    opts_ptr: ?*const PrismPixelOptions,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
    const opts = opts_ptr orelse return PRISM_ERR_NULL;
    if (tree.in_draw > 0) return PRISM_ERR_STATE; // from a row-style callback: the session is mid-paint
    if (node.tree != tree) return PRISM_ERR_ARG;
    if (w == 0 or h == 0) return PRISM_ERR_ARG;
    const checked = validatePixelOptions(opts) orelse return PRISM_ERR_ARG;
    // A handler a routing export is running may not replace the session that export is still writing into
    // (it would free it under the call): refused, the caller relayouts after the event returns (section 5).
    if (tree.px_route > 0) return PRISM_ERR_STATE;
    // Stage the new session BEFORE releasing the old one, so an OOM leaves the tree with the surface the
    // caller already holds a borrow on rather than a freed one (`replaceBuf`'s rule, §3).
    const sess = prism.PixelSession.init(tree.galloc, node.control(), pixelConfigOf(tree, opts, checked)) catch return PRISM_ERR_OOM;
    sess.router.synth_context = tree.synth_context;
    sess.resize(w, h, opts.dpi) catch {
        sess.deinit();
        return PRISM_ERR_OOM;
    };
    // A relayout DROPS the routed hover (§9d): every rect just moved, and this seam keeps no pointer
    // POSITION to re-resolve against, so the alternative is a `hovered` flag claiming a control is under
    // a pointer that may now be over something else. The host's next move re-establishes it. The old
    // session clears the FLAG, not merely the pointer, as it goes — a stale `hovered = true` would
    // otherwise survive on a control nothing points at and show up in the semantic projection as a lie.
    if (tree.px) |old| old.deinit();
    tree.px = sess;
    tree.hover_handle = null;
    tree.hover_ctl = null;
    // The session opts the whole tree into the native-paint branch, publishes the surface the overlay
    // sizes and clamps against (in PIXELS here, the unit this projection lays out in, §9b) and paints in
    // full: a new session is a forced frame.
    _ = pxFrame(tree, sess);
    return PRISM_OK;
}

/// One incremental frame over the last `prism_tree_layout_px`'d root, with `Scheduler.frame` semantics —
/// the pixel twin of `prism_tree_frame`, and the export a host's own paint/idle handler calls (without
/// it a host would have to re-run a whole `_layout_px` per paint). `*out_painted` (may be NULL) is 1 iff
/// anything repainted. `PRISM_ERR_STATE` before the first `_layout_px`.
pub export fn prism_tree_frame_px(t: ?*PrismTree, out_painted: ?*u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    if (tree.in_draw > 0) return PRISM_ERR_STATE; // same as `prism_tree_frame`: from a row-style callback the session is mid-paint
    //
    // An overlay change does not dirty the ROOT (an entry is a root of its own), so left alone a popup
    // opened since the last frame would never be drawn and a closed one never erased — exactly the case
    // `prism_tree_frame` needs the gate for. The session's gate folds it into the SAME incremental
    // contract, asking with the seam's OWN generation (§9a's per-consumer rule).
    const painted = pxFrame(tree, sess) == .painted;
    if (out_painted) |op| op.* = @intFromBool(painted);
    return PRISM_OK;
}

/// Borrow the RGBA buffer the last paint produced: `*out_pixels` is `0x00RRGGBB`, `*out_pitch` pixels
/// per row (always `== *out_w` today; a separate field because every host bitmap API takes a stride and
/// a caller that assumed width would silently corrupt the day a padded surface exists). The borrow is
/// valid until the next `prism_tree_layout_px` — which may REALLOCATE — or `prism_tree_destroy`;
/// `prism_tree_frame_px` repaints in place, so the pointer survives it and the CONTENT does not. A host
/// copies straight into its own bitmap (`WriteableBitmap.WritePixels`, `Bitmap.LockBits`) inside that
/// window. `PRISM_ERR_STATE` before the first `_layout_px`. Any NULL out-parameter is `PRISM_ERR_NULL`:
/// all four are the buffer's shape and a caller that wanted only some of them can pass its own locals.
pub export fn prism_tree_pixels(
    t: ?*PrismTree,
    out_pixels: ?*?[*]const u32,
    out_w: ?*u32,
    out_h: ?*u32,
    out_pitch: ?*u32,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const op = out_pixels orelse return PRISM_ERR_NULL;
    const ow = out_w orelse return PRISM_ERR_NULL;
    const oh = out_h orelse return PRISM_ERR_NULL;
    const opitch = out_pitch orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    op.* = sess.pixels().ptr;
    ow.* = sess.w;
    oh.* = sess.h;
    opitch.* = sess.w;
    return PRISM_OK;
}

/// Route a pointer-down at `(x, y)` — PIXEL coordinates in the same space `prism_tree_layout_px` laid
/// the tree out in, so a host passes its own client-area mouse coordinate through unconverted. The
/// overlay stack is consulted TOP-DOWN first (last-painted-wins, the same order `prism_tree_key` routes
/// keys in), then the main root; the hit's `.invoke` fires through `hit_test.pointerDown`, cap-checked
/// against `caps` by the SAME `invokeAction` an agent's verb goes through — a click never bypasses a cap
/// (`hit_test.zig`: "projection is discovery, invoke is enforcement"). `*out_hit` (required) receives
/// the control under the point whatever the invoke outcome, or NULL when the point missed the tree
/// entirely; a NULL hit with a non-empty overlay is the outside-click a host's dismiss POLICY reads —
/// this export stays the pure mechanism (§9a). `PRISM_ERR_STATE` before the first `_layout_px` (nothing
/// is arranged to hit-test). No `in_callback` bracket here: the action trampoline this reaches installs
/// its own, which is what keeps `prism_tree_destroy` refusing while a click handler is on the stack.
pub export fn prism_tree_pointer(
    t: ?*PrismTree,
    x: u16,
    y: u16,
    caps: ?[*]const u16,
    n: usize,
    out_hit: ?*?*PrismControl,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const out = out_hit orelse return PRISM_ERR_NULL;
    if (n > 0 and caps == null) return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    // The session's immediate cap-checked route: overlays top-down, then the root.
    const hit = sess.click(x, y, capSetOf(caps, n) catch |e| return statusOf(e)) orelse {
        out.* = null;
        return PRISM_OK;
    };
    out.* = controlToHandle(tree, hit);
    return PRISM_OK;
}

/// Route a pointer MOVE at `(x, y)` — the half of a host's pointer device that is not a click
/// (c-abi.md §9d). Same PIXEL space as `prism_tree_pointer`, so a host passes its client-area mouse
/// coordinate through unconverted, and the same forest: the overlay stack is consulted top-down first,
/// then the main root (`OverlayLayer.pointerMove`). The hit gains the `hovered` semantic flag, the
/// control that had it loses it, and BOTH are marked `.visual` dirty so the next `prism_tree_frame_px`
/// repaints them.
///
/// `*out_changed` (may be NULL) is 1 iff the hovered control CHANGED. That flag, not a coalescing
/// buffer, is this seam's whole answer to a host that delivers moves at an arbitrary rate: the route is
/// a hit-test walk with no allocation and no invoke, and a move WITHIN one control re-dirties nothing,
/// so N moves over one control cost one repaint, not N. Rate-limiting is the host's — it owns the loop
/// (§9c), its message pump already coalesces, and prism cannot wake itself to flush a deferred move.
/// `*out_hit` (may be NULL) is the control under the point, or NULL on a miss — what a host driving a
/// tooltip or a status line needs, and an out-param rather than a later addition because a C signature
/// cannot grow one without a major bump.
///
/// What the flag it moves feeds: the semantic projection (an agent/AT reader sees `hovered`),
/// `Tooltip`'s show/hide rule, and `Button`'s CELL render. No pixel `paint` body varies on it yet, so
/// under THIS seam a hover repaints identical output today — `01M2MVMPJ` carries the affordance.
///
/// It is a SEPARATE export from `prism_tree_pointer` rather than an event-kind tag on it because the
/// two differ in what they take and what they enforce, not merely in a label: a click is cap-checked
/// through `invokeAction` and needs `caps`, a move invokes nothing and must not be cap-gated, and a
/// click's routing has an `activate_at` ancestor fallback a move has no use for. The library draws the
/// same line (`hit_test.pointerDown`/`pointerMove` are two functions), and keeping it here keeps
/// "the export that can run a handler" at exactly one export.
///
/// `PRISM_ERR_STATE` before the first `prism_tree_layout_px` (nothing is arranged to hit-test). The route is
/// bracketed by `px_route` like every other export that holds the session: a Slider drag reaches its `on_change`
/// C callback from here, and that callback's `prism_tree_layout_px` must get `PRISM_ERR_STATE`, not free the
/// session under the router.
pub export fn prism_tree_pointer_move(
    t: ?*PrismTree,
    x: u16,
    y: u16,
    out_hit: ?*?*PrismControl,
    out_changed: ?*u8,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    const moved = sess.pointer(.{ .move = .{ .x = x, .y = y } });
    const changed = moved.hover_changed;
    // Resolve the handle ONLY when the session's hover is not the one it was cached for — the scan is
    // `controlToHandle`'s linear walk of `node_list`, and a move stream's common case is no transition at
    // all (§9a's "not hot" claim about that scan is what this preserves now that a pointer event can
    // arrive per mouse message). A layout pass between moves can re-resolve the hover without a move.
    syncHover(tree, sess);
    if (out_hit) |oh| oh.* = tree.hover_handle;
    if (out_changed) |oc| oc.* = @intFromBool(changed);
    return PRISM_OK;
}

/// Route one PHYSICAL key edge from the host's keyboard (c-abi.md §9e) — the half of a keyboard the
/// translated `prism_tree_key` cannot carry: a key-UP, and which key moved rather than what it typed.
/// `key` is a `prism_key` (generated from `prism.Key`, so the header cannot drift from the library),
/// `action` a `prism_key_action`, `mods` a bit set of `PRISM_MOD_*`; an unknown tag or a set unknown mod
/// bit is `PRISM_ERR_ARG` BEFORE anything is routed. `*out_consumed` (required) is 1 iff a recipient took
/// the edge: the host then sends NO translated key for that press (an `up` never translates whatever it
/// returns). The pairing table guarantees every consumed down its up, so a consumer is never left holding
/// a key. `PRISM_ERR_STATE` before the first `prism_tree_layout_px`. The `in_callback` bracket is here
/// because an edge handler may run a bound C callback, which must keep `prism_tree_destroy` refusing.
pub export fn prism_tree_key_edge(
    t: ?*PrismTree,
    key: u8,
    action: u8,
    mods: u8,
    out_consumed: ?*u8,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const out = out_consumed orelse return PRISM_ERR_NULL;
    const k = std.enums.fromInt(prism.Key, key) orelse return PRISM_ERR_ARG;
    const a = std.enums.fromInt(prism.KeyAction, action) orelse return PRISM_ERR_ARG;
    if (mods & ~prism.Mods.known_mask != 0) return PRISM_ERR_ARG;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    out.* = @intFromBool(sess.keyEdge(.{ .key = k, .action = a, .mods = @bitCast(mods) }));
    return PRISM_OK;
}

/// Tell the seam whether the host's window has keyboard focus (c-abi.md §9e). `focused == 0` releases
/// every held key (a synthetic `up` to each consumer) and the pointer, since a host that lost focus will
/// never see the matching ups. Any non-zero `focused` is "focused". `PRISM_ERR_STATE` before the first
/// `prism_tree_layout_px`.
pub export fn prism_tree_host_focus(t: ?*PrismTree, focused: u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    sess.hostFocus(focused != 0);
    return PRISM_OK;
}

/// `prism_tree_set_system_colors` flags: bit 0 the dark scheme, bit 1 high contrast (the host's forced colours).
pub const PRISM_SYSTEM_COLORS_DARK: u8 = 1;
pub const PRISM_SYSTEM_COLORS_HIGH_CONTRAST: u8 = 2;

/// Report the host's own colours (c-abi.md §9l): `colors` points at 8 `uint32_t`, `0x00RRGGBB`, in `core.ColorToken` order (bg, fg, accent,
/// danger, hover, border, bevel_light, bevel_dark). They are what `PRISM_THEME_SYSTEM` and every `PRISM_COLOR_SYS_*` cell colour paint in on
/// the pixel seam; a tree on any other theme with no `sys_*` colour repaints the same pixels. Valid before the first `prism_tree_layout_px`
/// (they are taken by the session it creates) and at any time after: the surface repaints on the next frame, with no layout pass. Call it
/// again whenever the host's colours change (the OS theme, high contrast, light and dark). An unknown flag bit is `PRISM_ERR_ARG` and changes
/// nothing. Safe from any callback except a row-style one (`PRISM_ERR_STATE`: the paint in progress is reading the colours); otherwise it only
/// marks the surface for repaint.
pub export fn prism_tree_set_system_colors(t: ?*PrismTree, colors: ?[*]const u32, flags: u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const c = colors orelse return PRISM_ERR_NULL;
    if (tree.in_draw > 0) return PRISM_ERR_STATE; // from a row-style callback: the paint reads these colours (tearing)
    if (flags & ~(PRISM_SYSTEM_COLORS_DARK | PRISM_SYSTEM_COLORS_HIGH_CONTRAST) != 0) return PRISM_ERR_ARG;
    tree.system_colors = .{
        .bg = c[0] & 0xFFFFFF,
        .fg = c[1] & 0xFFFFFF,
        .accent = c[2] & 0xFFFFFF,
        .danger = c[3] & 0xFFFFFF,
        .hover = c[4] & 0xFFFFFF,
        .border = c[5] & 0xFFFFFF,
        .bevel_light = c[6] & 0xFFFFFF,
        .bevel_dark = c[7] & 0xFFFFFF,
        .scheme = if (flags & PRISM_SYSTEM_COLORS_DARK != 0) .dark else .light,
        .high_contrast = flags & PRISM_SYSTEM_COLORS_HIGH_CONTRAST != 0,
    };
    if (tree.px) |sess| sess.systemColorsChanged();
    return PRISM_OK;
}

/// `prism_tree_preedit`'s `cursor_start` for "no cursor" (the composition's cursor sits at its end).
pub const PRISM_PREEDIT_NO_CURSOR: u32 = 0xFFFF_FFFF;

/// Hand the focused text control the host IME's composition in progress (c-abi.md §9j "Composition"): drawn at the
/// caret, underlined, and never in any text getter. `len == 0` clears; invalid UTF-8 is a clear, not an error.
/// `cursor_start`/`cursor_end` are byte offsets into the text (`PRISM_PREEDIT_NO_CURSOR` for none; start > end is
/// `PRISM_ERR_ARG`). `*out_taken` (optional) is 1 iff a focused control drew it. `PRISM_ERR_STATE` before the first
/// `prism_tree_layout_px`.
pub export fn prism_tree_preedit(
    t: ?*PrismTree,
    ptr: ?[*]const u8,
    len: usize,
    cursor_start: u32,
    cursor_end: u32,
    out_taken: ?*u8,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    const bytes = sliceOf(ptr, len) catch |e| return statusOf(e);
    var cursor: ?prism.PreeditCursor = null;
    if (cursor_start != PRISM_PREEDIT_NO_CURSOR) {
        if (cursor_start > cursor_end) return PRISM_ERR_ARG;
        cursor = .{
            .start = @intCast(@min(cursor_start, std.math.maxInt(u16))),
            .end = @intCast(@min(cursor_end, std.math.maxInt(u16))),
        };
    }
    tree.px_route += 1;
    defer tree.px_route -= 1;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    const taken = sess.preedit(bytes, cursor);
    if (out_taken) |o| o.* = @intFromBool(taken);
    return PRISM_OK;
}

/// The focused text control's caret rect in surface pixels (c-abi.md §9j "Composition"), where the host places its
/// IME window; call it after each frame. `*out_active` is 1 with the rect when a text control is focused, else 0 and
/// the rect zeroed. Every out-pointer is optional. `PRISM_ERR_STATE` before the first `prism_tree_layout_px`.
pub export fn prism_tree_text_anchor(
    t: ?*PrismTree,
    out_x: ?*i32,
    out_y: ?*i32,
    out_w: ?*u32,
    out_h: ?*u32,
    out_active: ?*u8,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    const r = sess.textAnchor();
    if (out_x) |o| o.* = if (r) |a| @intCast(@min(a.x, std.math.maxInt(i32))) else 0;
    if (out_y) |o| o.* = if (r) |a| @intCast(@min(a.y, std.math.maxInt(i32))) else 0;
    if (out_w) |o| o.* = if (r) |a| a.w else 0;
    if (out_h) |o| o.* = if (r) |a| a.h else 0;
    if (out_active) |o| o.* = @intFromBool(r != null);
    return PRISM_OK;
}

/// 1 once after prism committed a composition on an internal focus move, then 0 (c-abi.md §9j "Composition"): the
/// host then tells its IME to discard the composition it still holds. 0 for a NULL tree or before the first layout.
pub export fn prism_tree_take_composition_cancel(t: ?*PrismTree) callconv(.c) u8 {
    const tree = treeOf(t) orelse return 0;
    const sess = tree.px orelse return 0;
    return @intFromBool(sess.takeCompositionCancel());
}

/// Bring the cached hover handle in line with the router's hover (see `prism_tree_pointer_move`).
fn syncHover(tree: *Tree, sess: *prism.PixelSession) void {
    if (sess.router.hover != tree.hover_ctl) {
        tree.hover_ctl = sess.router.hover;
        tree.hover_handle = if (tree.hover_ctl) |h| controlToHandle(tree, h) else null;
    }
}

/// One event of the host's pointer DEVICE (c-abi.md §9d): the stream form, for a host that owns a mouse
/// with buttons and a wheel and would otherwise send only a finished click (`prism_tree_pointer`) and a
/// hover (`prism_tree_pointer_move`). `kind` is a `prism_pointer_kind` (move, down, up, leave, cancel, context),
/// `button` a `prism_pointer_button` (the one a down/up is for; ignored otherwise), `buttons` the mask of
/// `PRISM_BUTTONS_*` the host says is held AFTER this event, `mods` a bit set of `PRISM_MOD_*`.
/// `x`, `y` are signed pixels in the `prism_tree_layout_px` space, and may be negative or past the
/// surface while a control holds capture (clamped to a 24-bit magnitude). A `move` or `down` whose mask
/// lacks a button the router still holds is the `up` the host missed (released outside the window): it is
/// delivered first as a recovered up that ends the gesture but completes no click.
/// An unknown kind or button, or a set unknown buttons/mods bit, is `PRISM_ERR_ARG` BEFORE anything is
/// routed. `caps` gate what a click or a drag does, exactly as in `prism_tree_pointer`. `*out_flags`
/// (required) receives `PRISM_POINTER_*` bits (hit, hover_changed, consumed, captured); `*out_hit` (may be
/// NULL) the control under the pointer, or the one a completed click landed on, or NULL.
/// A host uses this stream OR the `prism_tree_pointer`/`prism_tree_pointer_move` pair within one gesture,
/// not both. `PRISM_ERR_STATE` before the first `prism_tree_layout_px`. The `in_callback` bracket is here
/// because a handler the event reaches may run a bound C callback.
pub export fn prism_tree_pointer_event(
    t: ?*PrismTree,
    kind: u8,
    x: i32,
    y: i32,
    button: u8,
    buttons: u8,
    mods: u8,
    caps: ?[*]const u16,
    n: usize,
    out_flags: ?*u32,
    out_hit: ?*?*PrismControl,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const flags = out_flags orelse return PRISM_ERR_NULL;
    if (n > 0 and caps == null) return PRISM_ERR_NULL;
    const k = std.enums.fromInt(prism.PointerKind, kind) orelse return PRISM_ERR_ARG;
    const b = std.enums.fromInt(prism.MouseButton, button) orelse return PRISM_ERR_ARG;
    if (buttons & ~prism.MouseButtons.known_mask != 0 or mods & ~prism.Mods.known_mask != 0) return PRISM_ERR_ARG;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    // The caps slice is the caller's, valid for this call only: set them around the route, clear after.
    sess.setCaps(capSetOf(caps, n) catch |e| return statusOf(e));
    defer sess.setCaps(.{});
    const r = sess.pointerReported(k, x, y, b, @bitCast(buttons), @bitCast(mods));
    syncHover(tree, sess);
    flags.* = @bitCast(prism.PointerFlags.of(r));
    if (out_hit) |oh| oh.* = if (r.hit) |h| (if (h == tree.hover_ctl) tree.hover_handle else controlToHandle(tree, h)) else null;
    return PRISM_OK;
}

/// One wheel event at `(x, y)` (c-abi.md §9d). `unit` is a `prism_wheel_unit`; `line` and `page` deltas are
/// in 120ths of a unit (a wheel notch of three lines is `dy = 360`), `pixel` deltas are surface pixels.
/// Positive `dy` moves toward later content, positive `dx` right. The wheel is offered from the control
/// under the point outward until one moves; `*out_consumed` (required) is 1 iff one did (the host then
/// suppresses its own scroll), and 0 at every scroller's limit so the host's page scrolls. An unknown unit
/// or mods bit is `PRISM_ERR_ARG` and delivers nothing. `PRISM_ERR_STATE` before the first
/// `prism_tree_layout_px`.
pub export fn prism_tree_pointer_wheel(
    t: ?*PrismTree,
    x: i32,
    y: i32,
    dx: i32,
    dy: i32,
    unit: u8,
    mods: u8,
    out_consumed: ?*u8,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const out = out_consumed orelse return PRISM_ERR_NULL;
    const u = std.enums.fromInt(prism.WheelUnit, unit) orelse return PRISM_ERR_ARG;
    if (mods & ~prism.Mods.known_mask != 0) return PRISM_ERR_ARG;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    const r = sess.wheelReported(x, y, dx, dy, u, @bitCast(mods));
    syncHover(tree, sess);
    out.* = @intFromBool(r.consumed);
    return PRISM_OK;
}

/// Release everything the pointer and keyboard owe the controls that were told of them (c-abi.md §9d): a
/// synthetic `up` to a control holding capture, a `leave` to the hover, a synthetic key `up` to each held
/// key. A host calls it before it rebuilds controls in place (an arena reset returns the same addresses
/// for different controls) and when its window loses capture it never reported. Idempotent.
/// `PRISM_ERR_STATE` before the first `prism_tree_layout_px`.
pub export fn prism_tree_release_input(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const sess = tree.px orelse return PRISM_ERR_STATE;
    tree.px_route += 1;
    defer tree.px_route -= 1;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    sess.releaseInput();
    syncHover(tree, sess);
    return PRISM_OK;
}

/// Whether the pixel seam's router makes the context request from the secondary button (c-abi.md §9h, ABI minor 8):
/// `on` nonzero (the default) makes one from an unconsumed secondary press released over what it hit; 0 makes none,
/// for a host that reports its toolkit's own context gesture as `PRISM_POINTER_KIND_CONTEXT` and still forwards the
/// secondary button's edges, so one gesture is one request. A tree setting: it holds across every later
/// `prism_tree_layout_px`, and may be set before the first.
pub export fn prism_tree_set_context_synthesis(t: ?*PrismTree, on: u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    tree.synth_context = on != 0;
    if (tree.px) |sess| sess.router.synth_context = tree.synth_context;
    return PRISM_OK;
}

/// Show a host-owned `w` x `h` pixel buffer in an `Image` (c-abi.md §9e). `pixels` points at `len`
/// `uint32_t`s, row-major 0x00RRGGBB, and is BORROWED, not copied (a copy per frame is the cost §9c
/// refuses for `prism_tree_pixels`): it must stay valid and unmoved until the next `prism_image_set_pixels`
/// / `prism_image_clear_pixels` on this image or the tree's destroy. A host that rewrites the buffer in
/// place calls this again with the same pointer to repaint (the bind invalidates the image; an in-place
/// rewrite alone does not). `PRISM_ERR_KIND` for a non-Image;
/// `PRISM_ERR_ARG` for `w` or `h` zero, `w * h > len`, or a misaligned pointer, leaving the previous
/// source in place; `PRISM_ERR_NULL` for a NULL `pixels`.
pub export fn prism_image_set_pixels(
    img: ?*PrismControl,
    pixels: ?[*]const u32,
    len: usize,
    w: u16,
    h: u16,
) callconv(.c) i32 {
    const node = nodeOf(img) orelse return PRISM_ERR_NULL;
    const img_body = node.bodyOf(.image) orelse return PRISM_ERR_KIND;
    const p = pixels orelse return PRISM_ERR_NULL;
    if (@intFromPtr(p) % @alignOf(u32) != 0) return PRISM_ERR_ARG;
    if (w == 0 or h == 0 or @as(usize, w) * h > len) return PRISM_ERR_ARG;
    img_body.bindPixelSlice(w, h, p[0..len]) catch return PRISM_ERR_ARG;
    return PRISM_OK;
}

/// Drop an `Image`'s pixel source (c-abi.md §9e); it returns to its placeholder and the host's buffer is
/// no longer referenced. `PRISM_ERR_KIND` for a non-Image.
pub export fn prism_image_clear_pixels(img: ?*PrismControl) callconv(.c) i32 {
    const node = nodeOf(img) orelse return PRISM_ERR_NULL;
    const img_body = node.bodyOf(.image) orelse return PRISM_ERR_KIND;
    img_body.clearPixels();
    return PRISM_OK;
}

// ── overlay layer (01M1TT62Z, c-abi.md) — float a control subtree ABOVE the main tree, hit-tested
// first (`render/overlay.zig`'s `OverlayLayer`). One layer per tree; a fixed `PRISM_MAX_OVERLAYS`-deep
// stack of BORROWED control handles (the layer never frees; `push`/`pop` mirror the Zig API 1:1). The
// headless seam composites the stack over `surface` after every repaint (`prism_tree_layout`/
// `prism_tree_frame` above); `prism_tree_key` consults the top entry before the FocusRing, and
// `prism_tree_pointer` (§9c) consults the stack top-down before the main root. A caller that wants to
// decide the outside-click itself uses `hit_test`/`top`/`is_empty` directly — exactly as `Popup`'s Zig
// doc comment specifies: the layer is a pure mechanism, outside-click / modality policy is the host's
// call, never baked in here.
/// Push `c` (must belong to `t`) onto the top of the overlay stack at absolute rect `(x, y, w, h)` — it
/// becomes the visually-topmost, first-hit-tested, first-key-routed entry. `PRISM_ERR_FULL` beyond
/// `PRISM_MAX_OVERLAYS` concurrently-open entries; `PRISM_ERR_STATE` if `c` is already an entry (open is
/// membership: one control, one entry).
pub export fn prism_tree_overlay_push(t: ?*PrismTree, c: ?*PrismControl, x: u16, y: u16, w: u16, h: u16) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.tree != tree) return PRISM_ERR_ARG;
    // `OverlayLayer.push` bumps the layer's own generation (01M28PCSY finding 5) -- nothing separate to raise.
    _ = tree.overlay.push(node.control(), .{ .x = x, .y = y, .w = w, .h = h }, null) catch |e| return switch (e) {
        error.Full => PRISM_ERR_FULL,
        error.AlreadyOpen => PRISM_ERR_STATE,
    };
    return PRISM_OK;
}
/// Pop the topmost overlay entry (close the most-recently-opened popup). `PRISM_ERR_STATE` if the
/// overlay is empty (nothing to pop) — mirrors `prism_tree_request_quit`'s "call out of order" use of
/// the same code rather than inventing a new one for "the stack happened to be empty".
pub export fn prism_tree_overlay_pop(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    // `OverlayLayer.pop` bumps the layer's own generation (01M28PCSY finding 5) -- nothing separate to raise.
    _ = tree.overlay.pop() orelse return PRISM_ERR_STATE;
    return PRISM_OK;
}
/// Is the overlay stack empty? The host's light-dismiss / modal policy consults this (and `hit_test`)
/// the same way the Zig-level `Popup`/`ContextMenu` host-loop pattern does.
pub export fn prism_tree_overlay_is_empty(t: ?*PrismTree, out_v: ?*u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = @intFromBool(tree.overlay.isEmpty());
    return PRISM_OK;
}
/// The topmost overlay entry's handle (the visually-topmost popup; it owns the keyboard when it wires an
/// `on_keystroke` — `OverlayLayer.keyOwner`), or NULL if the overlay is empty.
pub export fn prism_tree_overlay_top(t: ?*PrismTree) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    const c = tree.overlay.top() orelse return null;
    return controlToHandle(tree, c);
}
/// Hit-test the overlay stack top-down at `(x, y)`: the topmost entry whose subtree covers the point
/// wins (returns null if the point misses every overlay — the caller then hit-tests the main tree
/// itself, or, for a modal popup, treats null as an outside-click). Requires a completed
/// `prism_tree_layout`/`prism_tree_frame` (entries are arranged during render). This is the primitive a
/// host with its OWN pointer source builds ROUTING POLICY atop when it wants to decide the outside-click
/// itself; `prism_tree_pointer` (§9c) is the ready-made route, and consults this same stack first.
pub export fn prism_tree_overlay_hit_test(t: ?*PrismTree, x: u16, y: u16) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    const c = tree.overlay.hitTest(x, y) orelse return null;
    return controlToHandle(tree, c);
}
/// Recover the `*PrismControl` handle for a `*prism.Control` the overlay returns (`top`/`hit_test`).
/// `Node.control()` returns a pointer INTO the node's `body` union (not the node's own address, since
/// `body` isn't the struct's first field), so there is no cheap `@fieldParentPtr`/`@ptrCast` back to
/// `*Node` for an arbitrary `*Control` — this scans `tree.node_list` (every node this tree has ever
/// created) for the one whose `control()` matches. Not hot: called only from an occasional host-driven
/// hit-test/dismiss check, never per-frame.
fn controlToHandle(tree: *Tree, c: *prism.Control) ?*PrismControl {
    for (tree.node_list.items) |n| {
        if (n.control() == c) return @ptrCast(n);
    }
    return null;
}
/// The cap-gated semantic face of `root` AND of `tree.overlay` floating above it (c-abi.md §10): the ABI
/// has one layer per tree, so the forest it projects is always that layer — every open menu, the Repl's
/// popup, a pushed entry. A C push (`prism_tree_overlay_push`, `prism_contextmenu_open`) floats from the
/// projected root; a cascade child from its parent menu, the Repl's popup from its Repl.
pub export fn prism_tree_semantic(
    t: ?*PrismTree,
    root: ?*PrismControl,
    caps: ?[*]const u16,
    n: usize,
    buf: ?[*]u8,
    cap: usize,
    out_len: ?*usize,
) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
    if (node.tree != tree) return PRISM_ERR_ARG;
    const ol = out_len orelse return PRISM_ERR_NULL;
    if (n > 0 and caps == null) return PRISM_ERR_NULL;
    if (cap > 0 and buf == null) return PRISM_ERR_NULL;
    var wire = prism.SemanticWire{};
    prism.semanticView(node.control(), .{ .caps = capSetOf(caps, n) catch |e| return statusOf(e), .host_focused = true, .overlay = &tree.overlay }, &wire);
    const needed = wire.serializedLen();
    const buf_slice: []u8 = if (buf) |b| b[0..cap] else &.{};
    _ = wire.serialize(buf_slice);
    ol.* = needed;
    if (needed > cap) return PRISM_ERR_TOO_SMALL;
    return PRISM_OK;
}

/// `prism_tree_run`'s loop options, from the tree's state (`raw_arrows`, ring, overlay, quit flag, set just before)
/// and the caller's `PrismRunOptions`: the one place each run option reaches `run_app`, so a test can read the
/// mapping without starting a loop.
pub fn runOptionsOf(tree: *Tree, mode: prism_app.Mode, opts: *const PrismRunOptions, title: []const u8, quit_keys: []const u8) prism_app.Options {
    return .{
        .mode = mode,
        .width = opts.width,
        .height = opts.height,
        .title = title,
        .quit_keys = quit_keys,
        .focus_items = tree.focus_items,
        // BUG-2/BUG-5 (cabi review 01M1SQ5S3P): share `tree.ring` — the SAME FocusRing
        // `prism_tree_key`/`prism_tree_set_focus` operate on — instead of letting the loop build its
        // own independent one from `focus_items`. Two rings could desync (a `SendKey(Tab)` from
        // outside the loop moved one, not the other) and, worse, a `set_focus` mid-run (now refused
        // by `prism_tree_set_focus`, but the sharing is the real fix) would have freed the array the loop's OWN local ring
        // still pointed at.
        .ring = &tree.ring,
        // 01M28K3PP: forward the SAME overlay the headless seam composites (`prism_tree_layout`/
        // `_frame` above) so a `prism_tree_overlay_push`'d popup renders in a real terminal run too,
        // not only through the headless `prism_tree_frame` polling seam. 01M28MT3F: `.native` takes it
        // as well — it does not COMPOSITE the layer but RECONCILES it into owned native surfaces, one
        // per entry (an OS menu, the non-activating completion shell, the tracking tooltip, an
        // owner-draw shell), with the layer as the one source of open-state in both directions
        // (rendering-projections.md §3a; c-abi.md §9b). Its ABI consequence: a native run publishes the
        // window's CLIENT PIXELS as `OverlayLayer.bounds`, so `prism_contextmenu_open` sizes against the
        // screen the user is actually looking at.
        .overlay = &tree.overlay,
        .on_tick = if (opts.on_tick != null) tickTrampoline else null,
        .tick_ctx = tree,
        .raw_arrows = tree.raw_arrows, // an arrow never moves focus (terminal.RunOptions.raw_arrows)
        .quit_requested = &tree.quit_requested,
    };
}

// ── the run loop ────────────────────────────────────────────────────────────────────────────────────
/// `prism_tree_run`'s status for a run error. Exhaustive over `RunError`, so a new error is a compile error here until
/// someone decides its status (BUG-4, cabi review 01M1SQ5S3P: every failure used to collapse to `PRISM_ERR_IO`). A mode
/// with no projection on this target, or a window with no window system behind it, is `PRISM_ERR_UNSUPPORTED`; an allocation
/// failure is `PRISM_ERR_OOM` like every other export's; the rest are `PRISM_ERR_IO` (a real terminal/window failure).
pub fn runStatusOf(err: prism_app.RunError) i32 {
    return switch (err) {
        error.Unsupported, error.NoWindowSystem => PRISM_ERR_UNSUPPORTED,
        error.MissingEnixTerminal,
        error.EnixTerminalGeometryMismatch,
        error.EnixTerminalIdleExhausted,
        error.AlreadyRunning,
        error.ArgsUnreadable,
        error.MissingModeValue,
        error.UnknownMode,
        error.Overflow,
        error.WindowFailed,
        error.GraphicsUnavailable,
        error.UnsupportedSurfaceFormat,
        error.FrameFailed,
        error.InvalidUtf8,
        error.NativeWindowFailed,
        error.NotATerminal,
        error.TerminalSetupFailed,
        error.BuildFailed,
        => PRISM_ERR_IO,
        error.OutOfMemory => PRISM_ERR_OOM,
    };
}

pub export fn prism_tree_run(t: ?*PrismTree, root: ?*PrismControl, opts_ptr: ?*const PrismRunOptions) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
    const opts = opts_ptr orelse return PRISM_ERR_NULL;
    if (node.tree != tree) return PRISM_ERR_ARG;
    if (tree.running or tree.in_callback > 0) return PRISM_ERR_STATE;
    if (opts.struct_size != @sizeOf(PrismRunOptions)) return PRISM_ERR_ARG;

    const tag = std.enums.fromInt(RunModeTag, opts.mode) orelse return PRISM_ERR_ARG;
    const mode: prism_app.Mode = switch (tag) {
        .terminal => .terminal,
        .native => .native,
        // The desktop window (desktop-host.md): only a library built with `-Ddesktop=wgz` has one; without it
        // `.window` would be the one-line summary of a render, which is not what a caller of `run` asked for.
        .window => if (prism_app.has_desktop_window) .window else return PRISM_ERR_UNSUPPORTED,
        .semantic => return PRISM_ERR_UNSUPPORTED,
    };
    if ((mode == .native or mode == .window) and (opts.width == 0 or opts.height == 0)) return PRISM_ERR_ARG;
    const title = sliceOf(opts.title_ptr, opts.title_len) catch |e| return statusOf(e);
    // A non-NULL `quit_keys_ptr` with length 0 is the deliberate empty set below; NULL with a length is `PRISM_ERR_NULL`.
    const quit_keys_given = sliceOf(opts.quit_keys_ptr, opts.quit_keys_len) catch |e| return statusOf(e);
    const default_quit_keys = [_]u8{0x03}; // Ctrl-C, per prism_c.h's documented NULL default
    // NIT (cabi review 01M1SQ5S3P): `quit_keys_ptr != NULL, quit_keys_len == 0` is a DELIBERATE empty
    // set (Escape-only quit; the caller opted OUT of the Ctrl-C/`q` default) — distinct from `NULL`,
    // which asks for the default above. `p[0..0]` already expresses this correctly; documented here so
    // the distinction isn't mistaken for a caller bug on review.
    const quit_keys: []const u8 = if (opts.quit_keys_ptr != null) quit_keys_given else &default_quit_keys;

    tree.run_on_tick = opts.on_tick;
    tree.run_tick_user = opts.tick_user;
    tree.raw_arrows = opts.raw_arrows != 0;
    tree.quit_requested = false;
    tree.running = true;
    defer tree.running = false;

    prism_app.runRoot(tree.galloc, node.control(), runOptionsOf(tree, mode, opts, title, quit_keys)) catch |err| return runStatusOf(err);
    return PRISM_OK;
}
pub export fn prism_tree_request_quit(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (!tree.running) return PRISM_ERR_STATE;
    tree.quit_requested = true;
    return PRISM_OK;
}

/// Put UTF-8 `text` on the OS clipboard of the host that is running the loop (c-abi.md §9g): win32 `CF_UNICODETEXT`,
/// the terminal's OSC 52, the browser's `navigator.clipboard`. Process-wide (no tree handle) and valid only while a
/// loop is running, on the thread that entered `prism_tree_run`, so a key/click/tick callback is where it is called.
/// `PRISM_ERR_UNSUPPORTED`: no running host has a clipboard (before `run`, after it, a headless seam, a pixel host);
/// `PRISM_ERR_ARG`: not valid UTF-8; `PRISM_ERR_IO`: the host has one and the write did not happen; `PRISM_ERR_NULL`:
/// `text` NULL with `len` > 0 (NULL with 0 is the empty string).
/// A host that can only emit an unconfirmed request (the terminal's OSC 52, the browser's async write) answers
/// `PRISM_OK` here exactly as before; `prism_clipboard_set_text_ex` is the call that says which kind of OK it was.
pub export fn prism_clipboard_set_text(text: ?[*]const u8, len: usize) callconv(.c) i32 {
    return prism_clipboard_set_text_ex(text, len, null);
}

/// `prism_clipboard_set_text` that also reports what the OK means (c-abi.md §9g, `PRISM_ABI_MINOR` 11). When
/// `out_sent` is non-NULL it is written on every call that reaches the host: 1 = the host emitted a request nothing
/// can confirm (`prism.clipboard.Result.sent`: OSC 52, the browser), 0 = a native clipboard confirmed it (or the call
/// failed). Same statuses and argument checks as `prism_clipboard_set_text`; on an argument error `*out_sent` is 0.
pub export fn prism_clipboard_set_text_ex(text: ?[*]const u8, len: usize, out_sent: ?*u8) callconv(.c) i32 {
    if (out_sent) |o| o.* = 0;
    const s: []const u8 = if (text) |p| p[0..len] else if (len == 0) "" else return PRISM_ERR_NULL;
    if (!std.unicode.utf8ValidateSlice(s)) return PRISM_ERR_ARG;
    return switch (prism.clipboard.setText(s)) {
        .ok => PRISM_OK,
        .sent => blk: {
            if (out_sent) |o| o.* = 1;
            break :blk PRISM_OK;
        },
        .unsupported => PRISM_ERR_UNSUPPORTED,
        .failed => PRISM_ERR_IO,
    };
}

test {
    // Pull `generated.zig`'s own tests into `zig build test` (it is not otherwise referenced from a
    // test block — its `export fn`s are retained regardless, but Zig's test collector only walks
    // `test {}` blocks it can SEE from a referenced file).
    _ = generated;
    // The hand-written ABI tests, then the generator-emitted mechanical ones.
    _ = @import("cabi_test.zig");
    _ = @import("generated_test.zig");
}
