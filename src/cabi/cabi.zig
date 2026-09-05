//! The prism C ABI (`docs/c-abi.md`; the contract is `include/prism_c.h` — implement THAT file, byte
//! for byte in symbol names/signatures). A peer of `backends/`: imports `prism`/`prism_terminal`/
//! `prism_app` (`prism_win32` on Windows), imported by nothing — the core never depends on this.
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

// ── status codes (prism_c.h) ───────────────────────────────────────────────────────────────────────
pub const PRISM_OK: i32 = 0;
pub const PRISM_ERR_NULL: i32 = -1;
pub const PRISM_ERR_KIND: i32 = -2;
pub const PRISM_ERR_OOM: i32 = -3;
pub const PRISM_ERR_ARG: i32 = -4;
pub const PRISM_ERR_FULL: i32 = -5;
pub const PRISM_ERR_STATE: i32 = -6;
pub const PRISM_ERR_UNSUPPORTED: i32 = -7;
pub const PRISM_ERR_DENIED: i32 = -8;
pub const PRISM_ERR_NOT_FOUND: i32 = -9;
pub const PRISM_ERR_TOO_SMALL: i32 = -10;
pub const PRISM_ERR_IO: i32 = -11;

pub const PRISM_ABI_MAJOR: u32 = 1;
pub const PRISM_ABI_MINOR: u32 = 0;
pub const PRISM_MAX_ACTIONS: usize = 4;
pub const PRISM_CAP_PUBLIC: u16 = 0;
pub const PRISM_SEM_FLAG_TRUNCATED: u8 = 0x01;
pub const PRISM_SEM_FLAG_BAD_ID: u8 = 0x02;
const PRISM_STATE_DISABLED: u8 = 0x01;
const PRISM_STATE_CHECKED: u8 = 0x02;
const PRISM_STATE_SELECTED: u8 = 0x04;
const PRISM_STATE_HOVERED: u8 = 0x08;

// ── opaque handles (prism_c.h) ─────────────────────────────────────────────────────────────────────
pub const PrismTree = opaque {};
pub const PrismControl = opaque {};
pub const PrismSignal = opaque {};

// ── callbacks (prism_c.h) ──────────────────────────────────────────────────────────────────────────
pub const PrismActionFn = *const fn (?*PrismControl, ?*anyopaque) callconv(.c) void;
pub const PrismBoolFn = *const fn (?*PrismControl, u8, ?*anyopaque) callconv(.c) void;
pub const PrismTickFn = *const fn (?*anyopaque) callconv(.c) void;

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
// A garbage tag off the boundary is a status code, never `@enumFromInt` (c-abi.md §5; the
// `wire_sink.zig` `checkedEnum` pattern). `prism.Verb`/`prism.Role`/`prism.Color`/`prism.Orientation`
// already carry the SAME ordinals the header hand-declares, so one generic checked-conversion serves
// every enum here.
fn checkedEnum(comptime E: type, v: anytype) ?E {
    inline for (@typeInfo(E).@"enum".fields) |f| {
        if (f.value == v) return @enumFromInt(v);
    }
    return null;
}

/// The full `prism_run_mode` tag set (prism_c.h) — used ONLY to tell a garbage tag (`PRISM_ERR_ARG`)
/// from a recognized-but-unsupported one (`PRISM_ERR_UNSUPPORTED`: WINDOW/SEMANTIC, slice-1 out of
/// scope). Ordinals match `prism_app.Mode`'s own declaration order 1:1.
const RunModeTag = enum(u8) { terminal = 0, window = 1, native = 2, semantic = 3 };

// ── small helpers ───────────────────────────────────────────────────────────────────────────────────
inline fn treeOf(p: ?*PrismTree) ?*Tree {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
inline fn nodeOf(p: ?*PrismControl) ?*Node {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
inline fn signalOf(p: ?*PrismSignal) ?*SignalNode {
    const q = p orelse return null;
    return @ptrCast(@alignCast(q));
}
inline fn sliceOf(ptr: ?[*]const u8, len: usize) []const u8 {
    if (len == 0) return &.{};
    return ptr.?[0..len];
}
inline fn sliceOfU16(ptr: ?[*]const u16, len: usize) []const u16 {
    if (len == 0) return &.{};
    return ptr.?[0..len];
}
/// Copy `bytes` into `tree`'s arena (construction-time strings ONLY — never individually freed;
/// c-abi.md §3). Every MUTABLE string (`set_text`, a renamed control's name/id, `invoke_caps`, a str
/// signal's value) uses `replaceBuf` on the general allocator instead.
fn copyToArena(tree: *Tree, bytes: []const u8) ![]const u8 {
    const out = try tree.arena.allocator().alloc(u8, bytes.len);
    @memcpy(out, bytes);
    return out;
}
/// Replace `buf` (general-allocator-owned) with a fresh copy of `items`, freeing the OLD storage only
/// AFTER the copy is made — safe even when `items` ALIASES the buffer being replaced
/// (`set_text(c, get_text(c))`; c-abi.md §3). A `clearRetainingCapacity` + `appendSlice` in place would
/// self-alias against the exact same memory, which is UB for a strict memcpy.
fn replaceBuf(comptime T: type, alloc: std.mem.Allocator, buf: *std.ArrayListUnmanaged(T), items: []const T) !void {
    var new_buf: std.ArrayListUnmanaged(T) = .empty;
    errdefer new_buf.deinit(alloc);
    try new_buf.appendSlice(alloc, items);
    var old_buf = buf.*;
    buf.* = new_buf;
    old_buf.deinit(alloc);
}
fn capSetOf(caps: ?[*]const u16, n: usize) prism.CapSet {
    if (n == 0) return .{};
    return .{ .held = caps.?[0..n] };
}

// ── the C-layer Node record (c-abi.md §2, §4) ──────────────────────────────────────────────────────
const Kind = enum { textblock, button, checkbox, stackpanel, border };

pub const Node = struct {
    kind: Kind,
    tree: *Tree,
    /// The caller's opaque context, handed back to every callback registered on this control
    /// (c-abi.md §4). Set once via `prism_control_set_user`.
    user: ?*anyopaque = null,
    /// Refused-reparent guard for a StackPanel/Border child (c-abi.md invariant: a child may appear
    /// under exactly one parent).
    parented: bool = false,
    n_actions: u8 = 0,
    /// How many of the leading `[0, builtin_count)` slots were SEEDED from the control's own built-in
    /// actions at construction (Checkbox is born with `.toggle`; prism_c.h item 9) rather than added by
    /// the caller. Re-registering a built-in verb is `PRISM_ERR_ARG`; only `[builtin_count, n_actions)`
    /// may be replaced.
    builtin_count: u8 = 0,
    /// Per-node action storage — the slice a control's `Control.actions` field points INTO (stable
    /// address in the arena; c-abi.md §4's `Button.init` note).
    actions: [PRISM_MAX_ACTIONS]prism.Action = undefined,
    /// The C callback registered per action slot (null for a seeded built-in slot, whose handler is the
    /// library's OWN function — e.g. `toggleHandler` — never a trampoline; also null for a caller slot
    /// registered with `fn == NULL`, a discoverable action with no handler).
    cbs: [PRISM_MAX_ACTIONS]?PrismActionFn = .{ null, null, null, null },
    /// The single `on_change` callback a Checkbox node may carry.
    bool_cb: ?PrismBoolFn = null,
    /// Growable general-allocator buffers (c-abi.md §3): `str_buf` backs a TextBlock's `set_text`;
    /// `name_buf`/`id_buf` back a renamed/re-identified control's `name`/`id` (mutable, NOT arena, per
    /// the revised header); `invoke_caps_buf` backs `prism_control_set_invoke_caps`'s owned copy.
    /// `deinit`-safe (a no-op) for a node that never touched them.
    str_buf: std.ArrayListUnmanaged(u8) = .empty,
    name_buf: std.ArrayListUnmanaged(u8) = .empty,
    id_buf: std.ArrayListUnmanaged(u8) = .empty,
    invoke_caps_buf: std.ArrayListUnmanaged(u16) = .empty,
    body: union(Kind) {
        textblock: prism.TextBlock,
        button: prism.Button,
        checkbox: prism.Checkbox,
        stackpanel: prism.StackPanel,
        border: prism.Border,
    },

    /// The embedded `*prism.Control` for the active kind (c-abi.md §2). Switches on `self.kind`
    /// (always kept in lockstep with `body`'s active tag by construction) rather than a pointer-capture
    /// switch on `self.body`, so this never depends on `body`'s runtime-checked active-field assert.
    pub fn control(self: *Node) *prism.Control {
        return switch (self.kind) {
            .textblock => &self.body.textblock.control,
            .button => &self.body.button.control,
            .checkbox => &self.body.checkbox.control,
            .stackpanel => &self.body.stackpanel.control,
            .border => &self.body.border.control,
        };
    }
};

/// Seed `node.actions[0..]` from whatever the control's OWN construction already installed as its
/// built-in action set (Checkbox is "born" with `.toggle`; the other four controls have none — a no-op
/// there). Marks those slots `builtin_count` so a later `prism_control_add_action`'s
/// `control.actions = node.actions[0..n_actions]` re-point can never silently steal them. `cbs[i]`
/// stays null for a seeded slot (its handler is the library's own function, not a C callback).
fn seedBuiltins(node: *Node) void {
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
/// and the `prism_button_on_click` convenience). `fn_ == null` is legal — a cap-gated, discoverable
/// action with no handler (`invokeAction` already treats a null handler as a no-op success).
/// Re-registering an existing CALLER slot replaces it; re-registering a BUILT-IN slot's verb is
/// `PRISM_ERR_ARG`; a brand new verb consumes a fresh slot, `PRISM_ERR_FULL` past `PRISM_MAX_ACTIONS`.
fn addAction(node: *Node, verb: u8, cap: u16, fn_: ?PrismActionFn) i32 {
    const v = checkedEnum(prism.Verb, verb) orelse return PRISM_ERR_ARG;
    var i: usize = 0;
    while (i < node.n_actions) : (i += 1) {
        if (node.actions[i].verb == v) {
            if (i < node.builtin_count) return PRISM_ERR_ARG; // re-registering a built-in verb
            node.cbs[i] = fn_;
            node.actions[i] = .{ .verb = v, .cap = cap, .handler = if (fn_ != null) trampolines[i] else null };
            node.control().actions = node.actions[0..node.n_actions];
            return PRISM_OK;
        }
    }
    if (node.n_actions >= PRISM_MAX_ACTIONS) return PRISM_ERR_FULL;
    const slot = node.n_actions;
    node.n_actions += 1;
    node.cbs[slot] = fn_;
    node.actions[slot] = .{ .verb = v, .cap = cap, .handler = if (fn_ != null) trampolines[slot] else null };
    node.control().actions = node.actions[0..node.n_actions];
    return PRISM_OK;
}

/// One per action slot (`PRISM_MAX_ACTIONS` of these): installed as `Action.handler`, recovers the
/// owning `Node` from `Control.ctx` (set at construction) and forwards to the slot's C callback with
/// `(control_handle, node.user)` (c-abi.md §4). Tracks `tree.in_callback` around the call so
/// `prism_tree_destroy`/`prism_tree_run` can refuse re-entry from inside a callback (prism_c.h item 5).
fn makeTrampoline(comptime idx: usize) *const fn (*prism.Control, ?*anyopaque) void {
    const Impl = struct {
        fn call(_: *prism.Control, ctx: ?*anyopaque) void {
            const node: *Node = @ptrCast(@alignCast(ctx.?));
            const cb = node.cbs[idx] orelse return;
            node.tree.in_callback += 1;
            defer node.tree.in_callback -= 1;
            cb(@ptrCast(node), node.user);
        }
    };
    return Impl.call;
}
const trampolines = [PRISM_MAX_ACTIONS]*const fn (*prism.Control, ?*anyopaque) void{
    makeTrampoline(0), makeTrampoline(1), makeTrampoline(2), makeTrampoline(3),
};

/// The single `Checkbox.on_change` trampoline (one callback per control, unlike the verb-indexed
/// action slots above): recovers the `Node` from `ctx`, forwards to `node.bool_cb`.
fn onChangeTrampoline(_: *prism.Control, checked: bool, ctx: ?*anyopaque) void {
    const node: *Node = @ptrCast(@alignCast(ctx.?));
    const cb = node.bool_cb orelse return;
    node.tree.in_callback += 1;
    defer node.tree.in_callback -= 1;
    cb(@ptrCast(node), @intFromBool(checked), node.user);
}

/// Per-iteration `on_tick` trampoline for `prism_tree_run` — `prism_app.Options.on_tick` is a plain-Zig
/// fn pointer, so a `prism_tick_fn` (callconv(.c)) cannot be stored there directly; this wraps it.
fn tickTrampoline(ctx: ?*anyopaque) void {
    const tree: *Tree = @ptrCast(@alignCast(ctx.?));
    const cb = tree.run_on_tick orelse return;
    tree.in_callback += 1;
    defer tree.in_callback -= 1;
    cb(tree.run_tick_user);
}

/// `terminal.RunOptions.on_key` hook installed by `prism_tree_run` for EVERY run (a cheap no-op unless
/// `raw_arrows` is set): when the C caller asked for raw arrow routing (`PrismRunOptions.raw_arrows`),
/// an arrow key goes to the currently-focused control's `on_key` directly instead of the terminal loop's
/// default arrow→focus-move mapping (prism_c.h item 16 — the hosted terminal arm has no `raw_arrows`
/// field of its own, so this rides the existing host-first key hook instead).
fn rawArrowsOnKey(ctx: ?*anyopaque, key: u21) bool {
    const tree: *Tree = @ptrCast(@alignCast(ctx.?));
    if (!tree.raw_arrows) return false;
    const et = prism.enix_term;
    if (key == et.Key.up or key == et.Key.down or key == et.Key.left or key == et.Key.right) {
        for (tree.focus_items) |c| {
            if (c.focused) {
                if (c.on_key) |h| return h(c, key);
                return true; // no handler on the focused control ⇒ still suppress the default move
            }
        }
        return true; // no focused control ⇒ still suppress the default move
    }
    return false;
}

// ── the C-layer Signal record (c-abi.md §6) ────────────────────────────────────────────────────────
// The measured instantiation set (census 2026-09-05): str / u8 / u32 / f32. `bool` and `i32` were
// dropped — no control in `src/controls` binds either.
const SigKind = enum { str, u8, u32, f32 };

pub const SignalNode = struct {
    kind: SigKind,
    tree: *Tree,
    /// Growable general-allocator buffer backing a str signal's owned value (c-abi.md §3). Unused for
    /// u8/u32/f32 signals.
    str_buf: std.ArrayListUnmanaged(u8) = .empty,
    body: union(SigKind) {
        str: prism.Signal([]const u8),
        u8: prism.Signal(u8),
        u32: prism.Signal(u32),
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
    node_list: std.ArrayListUnmanaged(*Node) = .empty,
    signal_list: std.ArrayListUnmanaged(*SignalNode) = .empty,
    /// The headless cell Surface (c-abi.md §9) — allocated on first `prism_tree_layout`, reallocated
    /// on a size change. `scheduler`/`area` are set alongside it.
    surface: ?prism.Surface = null,
    scheduler: ?prism.Scheduler = null,
    area: prism.Rect = .{},
    /// The tree-owned copy of the last `prism_tree_set_focus` array (general-allocator, replaced in
    /// place on re-set) and the `FocusRing` `prism_tree_key` routes through.
    focus_items: []const *prism.Control = &.{},
    ring: prism.FocusRing = .{ .items = &.{} },
    /// Re-entry guard for `prism_tree_run` (`PRISM_ERR_STATE` on re-entry OR from a callback).
    running: bool = false,
    /// Depth counter incremented around every C callback invocation (the four trampolines above);
    /// `prism_tree_destroy`/`prism_tree_run` refuse (`PRISM_ERR_STATE`) while this is nonzero
    /// (prism_c.h item 5 — a callback may call almost anything on its tree, but not those two).
    in_callback: u32 = 0,
    /// The status behind the most recent NULL-returning constructor (`prism_tree_last_error`); cleared
    /// to `PRISM_OK` by the next successful one.
    last_error: i32 = PRISM_OK,
    /// `prism_tree_request_quit`'s flag, polled by the terminal loop each iteration and by the native
    /// arm's wrapped tick (run_app.zig).
    quit_requested: bool = false,
    /// `PrismRunOptions.raw_arrows`, read by `rawArrowsOnKey`.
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
        for (self.node_list.items) |n| {
            n.str_buf.deinit(self.galloc);
            n.name_buf.deinit(self.galloc);
            n.id_buf.deinit(self.galloc);
            n.invoke_caps_buf.deinit(self.galloc);
        }
        self.node_list.deinit(self.galloc);
        for (self.signal_list.items) |s| s.str_buf.deinit(self.galloc);
        self.signal_list.deinit(self.galloc);
        if (self.focus_items.len > 0) self.galloc.free(@constCast(self.focus_items));
        if (self.surface) |*s| s.deinit(self.galloc);
        self.arena.deinit();
    }
};

// ── library / tree lifecycle ───────────────────────────────────────────────────────────────────────
export fn prism_abi_version() callconv(.c) u32 {
    return (PRISM_ABI_MAJOR << 16) | PRISM_ABI_MINOR;
}

export fn prism_tree_new() callconv(.c) ?*PrismTree {
    const alloc = std.heap.smp_allocator;
    const t = alloc.create(Tree) catch return null;
    t.* = Tree.initWith(alloc);
    return @ptrCast(t);
}

export fn prism_tree_destroy(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (tree.running or tree.in_callback > 0) return PRISM_ERR_STATE;
    const alloc = tree.galloc;
    tree.deinit();
    alloc.destroy(tree);
    return PRISM_OK;
}

export fn prism_tree_last_error(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    return tree.last_error;
}

// ── generic control surface ─────────────────────────────────────────────────────────────────────────
export fn prism_control_set_user(c: ?*PrismControl, user: ?*anyopaque) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    node.user = user;
    return PRISM_OK;
}
export fn prism_control_get_user(c: ?*PrismControl, out_user: ?*?*anyopaque) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const out = out_user orelse return PRISM_ERR_NULL;
    out.* = node.user;
    return PRISM_OK;
}
export fn prism_control_set_role(c: ?*PrismControl, role: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const r = checkedEnum(prism.Role, role) orelse return PRISM_ERR_ARG;
    node.control().role = r;
    return PRISM_OK;
}
export fn prism_control_set_name(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    replaceBuf(u8, node.tree.galloc, &node.name_buf, sliceOf(ptr, len)) catch return PRISM_ERR_OOM;
    node.control().name = node.name_buf.items;
    return PRISM_OK;
}
export fn prism_control_set_id(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (len > prism.ID_MAX) return PRISM_ERR_ARG;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    replaceBuf(u8, node.tree.galloc, &node.id_buf, sliceOf(ptr, len)) catch return PRISM_ERR_OOM;
    node.control().id = node.id_buf.items;
    return PRISM_OK;
}
export fn prism_control_set_state(c: ?*PrismControl, state_bits: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const ctrl = node.control();
    ctrl.sem_state = .{
        .disabled = (state_bits & PRISM_STATE_DISABLED) != 0,
        .checked = (state_bits & PRISM_STATE_CHECKED) != 0,
        .selected = (state_bits & PRISM_STATE_SELECTED) != 0,
        .hovered = (state_bits & PRISM_STATE_HOVERED) != 0,
    };
    ctrl.invalidate(.visual);
    return PRISM_OK;
}
export fn prism_control_set_observe_cap(c: ?*PrismControl, cap: u16, tombstone: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const ctrl = node.control();
    ctrl.observe_cap = cap;
    ctrl.tombstone = tombstone != 0;
    return PRISM_OK;
}
export fn prism_control_add_action(c: ?*PrismControl, verb: u8, cap: u16, fn_: ?PrismActionFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    return addAction(node, verb, cap, fn_);
}
export fn prism_control_set_invoke_caps(c: ?*PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .button and node.kind != .checkbox) return PRISM_ERR_KIND;
    if (n > 0 and caps == null) return PRISM_ERR_NULL;
    replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, sliceOfU16(caps, n)) catch return PRISM_ERR_OOM;
    const held = node.invoke_caps_buf.items;
    switch (node.kind) {
        .button => node.body.button.invoke_caps = .{ .held = held },
        .checkbox => node.body.checkbox.invoke_caps = .{ .held = held },
        else => unreachable,
    }
    return PRISM_OK;
}
export fn prism_control_invoke(c: ?*PrismControl, verb: u8, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    const v = checkedEnum(prism.Verb, verb) orelse return PRISM_ERR_ARG;
    if (n > 0 and caps == null) return PRISM_ERR_NULL;
    prism.invokeAction(node.control(), v, capSetOf(caps, n)) catch |err| return switch (err) {
        error.Denied => PRISM_ERR_DENIED,
        error.ActionNotFound => PRISM_ERR_NOT_FOUND,
    };
    return PRISM_OK;
}
export fn prism_control_rect(c: ?*PrismControl, out_x: ?*u16, out_y: ?*u16, out_w: ?*u16, out_h: ?*u16) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (out_x == null or out_y == null or out_w == null or out_h == null) return PRISM_ERR_NULL;
    const r = node.control().rect;
    out_x.?.* = r.x;
    out_y.?.* = r.y;
    out_w.?.* = r.w;
    out_h.?.* = r.h;
    return PRISM_OK;
}

// ── TextBlock ───────────────────────────────────────────────────────────────────────────────────────
export fn prism_textblock_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    const label = copyToArena(tree, sliceOf(ptr, len)) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .textblock, .tree = tree, .body = undefined };
    node.body = .{ .textblock = prism.TextBlock.init(label) };
    seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_textblock_set_text(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    replaceBuf(u8, node.tree.galloc, &node.str_buf, sliceOf(ptr, len)) catch return PRISM_ERR_OOM;
    var tb = &node.body.textblock;
    tb.text = node.str_buf.items;
    tb.control.invalidate(.measure);
    return PRISM_OK;
}
export fn prism_textblock_get_text(c: ?*PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    const op = out_ptr orelse return PRISM_ERR_NULL;
    const ol = out_len orelse return PRISM_ERR_NULL;
    const tb = &node.body.textblock;
    const txt: []const u8 = if (tb.text_sig) |sg| sg.get() else tb.text;
    op.* = txt.ptr;
    ol.* = txt.len;
    return PRISM_OK;
}
export fn prism_textblock_bind_text(c: ?*PrismControl, str_sig: ?*PrismSignal) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    const sn = signalOf(str_sig) orelse return PRISM_ERR_NULL;
    if (sn.kind != .str) return PRISM_ERR_KIND;
    var tb = &node.body.textblock;
    const ctrl = &tb.control;
    // Try the NEW signal FIRST — if it's already at PRISM_MAX_SUBS, nothing about the old binding is
    // touched (c-abi.md §6 / prism_c.h `prism_textblock_bind_text`: PRISM_ERR_FULL at PRISM_MAX_SUBS).
    if (!sn.body.str.trySubscribe(ctrl, .measure)) return PRISM_ERR_FULL;
    if (tb.text_sig) |old| old.unsubscribe(ctrl);
    tb.text_sig = &sn.body.str;
    return PRISM_OK;
}
export fn prism_textblock_unbind_text(c: ?*PrismControl) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    node.body.textblock.unbind();
    return PRISM_OK;
}
export fn prism_textblock_set_fg(c: ?*PrismControl, color: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    const col = checkedEnum(prism.Color, color) orelse return PRISM_ERR_ARG;
    node.body.textblock.fg = col;
    node.control().invalidate(.visual);
    return PRISM_OK;
}

// ── Button ──────────────────────────────────────────────────────────────────────────────────────────
export fn prism_button_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    const label = copyToArena(tree, sliceOf(ptr, len)) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .button, .tree = tree, .body = undefined };
    // `Button.init` takes the actions slice at init (c-abi.md §4 note): start empty, re-point on
    // `add_action`/`on_click` — the slice must point INTO the node (stable arena address).
    node.body = .{ .button = prism.Button.init(label, node.actions[0..0]) };
    seedBuiltins(node); // no-op for Button (no built-ins), kept uniform across all five constructors
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_button_on_click(c: ?*PrismControl, fn_: ?PrismActionFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .button) return PRISM_ERR_KIND;
    return addAction(node, @intFromEnum(prism.Verb.invoke), PRISM_CAP_PUBLIC, fn_);
}

// ── Checkbox ────────────────────────────────────────────────────────────────────────────────────────
export fn prism_checkbox_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize, checked: u8) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    const label = copyToArena(tree, sliceOf(ptr, len)) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .checkbox, .tree = tree, .body = undefined };
    node.body = .{ .checkbox = prism.Checkbox.init(label, checked != 0) };
    seedBuiltins(node); // Checkbox is BORN with a `.toggle` → toggleHandler built-in (checkbox.zig)
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_checkbox_set_checked(c: ?*PrismControl, checked: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .checkbox) return PRISM_ERR_KIND;
    node.body.checkbox.set(checked != 0);
    return PRISM_OK;
}
export fn prism_checkbox_get_checked(c: ?*PrismControl, out_checked: ?*u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .checkbox) return PRISM_ERR_KIND;
    const out = out_checked orelse return PRISM_ERR_NULL;
    out.* = @intFromBool(node.body.checkbox.checked);
    return PRISM_OK;
}
export fn prism_checkbox_on_change(c: ?*PrismControl, fn_: ?PrismBoolFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .checkbox) return PRISM_ERR_KIND;
    node.bool_cb = fn_;
    node.body.checkbox.on_change = if (fn_ != null) onChangeTrampoline else null;
    return PRISM_OK;
}

// ── StackPanel / Border ─────────────────────────────────────────────────────────────────────────────
export fn prism_stackpanel_new(t: ?*PrismTree, orientation: u8, children: ?[*]const ?*PrismControl, n: usize) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    const orient = checkedEnum(prism.Orientation, orientation) orelse {
        tree.last_error = PRISM_ERR_ARG;
        return null;
    };
    if (n > 0 and children == null) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    // Validate every child FIRST (same tree, not already parented) before mutating anything.
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const child = nodeOf(children.?[i]) orelse {
            tree.last_error = PRISM_ERR_NULL;
            return null;
        };
        if (child.tree != tree or child.parented) {
            tree.last_error = PRISM_ERR_ARG;
            return null;
        }
    }
    const kids = tree.arena.allocator().alloc(*prism.Control, n) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    i = 0;
    while (i < n) : (i += 1) {
        const child = nodeOf(children.?[i]).?;
        child.parented = true;
        kids[i] = child.control();
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .stackpanel, .tree = tree, .body = undefined };
    var sp = prism.StackPanel.init(kids);
    sp.orientation = orient;
    node.body = .{ .stackpanel = sp };
    seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_border_new(t: ?*PrismTree, child_h: ?*PrismControl) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    const child = nodeOf(child_h) orelse {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    };
    if (child.tree != tree or child.parented) {
        tree.last_error = PRISM_ERR_ARG;
        return null;
    }
    child.parented = true;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .border, .tree = tree, .body = undefined };
    node.body = .{ .border = prism.Border.init(child.control()) };
    seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_border_set_fg(c: ?*PrismControl, color: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .border) return PRISM_ERR_KIND;
    const col = checkedEnum(prism.Color, color) orelse return PRISM_ERR_ARG;
    node.body.border.fg = col;
    node.control().invalidate(.visual);
    return PRISM_OK;
}

// ── signals (str / u8 / u32 / f32 — census 2026-09-05, c-abi.md §6) ────────────────────────────────
export fn prism_signal_str_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = PRISM_ERR_NULL;
        return null;
    }
    const node = tree.arena.allocator().create(SignalNode) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .str, .tree = tree, .body = undefined };
    node.str_buf.appendSlice(tree.galloc, sliceOf(ptr, len)) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.body = .{ .str = prism.Signal([]const u8).init(node.str_buf.items) };
    tree.signal_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_signal_str_set(s: ?*PrismSignal, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .str) return PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    const bytes = sliceOf(ptr, len);
    const sig = &node.body.str;
    if (std.mem.eql(u8, sig.get(), bytes)) return PRISM_OK; // no-op write is silent (c-abi.md §6)
    // Stage into a FRESH buffer before touching anything: `sig.get()` above still points at the OLD
    // `str_buf`, so replacing it in place before the compare would make every write read as a no-op
    // (the aliasing hazard `replaceBuf` avoids) — and `bytes` may itself alias the OLD buffer
    // (`set_text`-style feedback), which `replaceBuf`'s copy-then-swap handles too.
    replaceBuf(u8, node.tree.galloc, &node.str_buf, bytes) catch return PRISM_ERR_OOM;
    sig.set(node.str_buf.items); // definitely different content ⇒ notifies subscribers
    return PRISM_OK;
}
export fn prism_signal_str_get(s: ?*PrismSignal, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .str) return PRISM_ERR_KIND;
    const op = out_ptr orelse return PRISM_ERR_NULL;
    const ol = out_len orelse return PRISM_ERR_NULL;
    const v = node.body.str.get();
    op.* = v.ptr;
    ol.* = v.len;
    return PRISM_OK;
}
export fn prism_signal_u8_new(t: ?*PrismTree, v: u8) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(SignalNode) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .u8, .tree = tree, .body = .{ .u8 = prism.Signal(u8).init(v) } };
    tree.signal_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_signal_u8_set(s: ?*PrismSignal, v: u8) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u8) return PRISM_ERR_KIND;
    node.body.u8.set(v);
    return PRISM_OK;
}
export fn prism_signal_u8_get(s: ?*PrismSignal, out_v: ?*u8) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u8) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = node.body.u8.get();
    return PRISM_OK;
}
export fn prism_signal_u32_new(t: ?*PrismTree, v: u32) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(SignalNode) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .u32, .tree = tree, .body = .{ .u32 = prism.Signal(u32).init(v) } };
    tree.signal_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_signal_u32_set(s: ?*PrismSignal, v: u32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u32) return PRISM_ERR_KIND;
    node.body.u32.set(v);
    return PRISM_OK;
}
export fn prism_signal_u32_get(s: ?*PrismSignal, out_v: ?*u32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .u32) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = node.body.u32.get();
    return PRISM_OK;
}
export fn prism_signal_f32_new(t: ?*PrismTree, v: f32) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(SignalNode) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .f32, .tree = tree, .body = .{ .f32 = prism.Signal(f32).init(v) } };
    tree.signal_list.append(tree.galloc, node) catch {
        tree.last_error = PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = PRISM_OK;
    return @ptrCast(node);
}
export fn prism_signal_f32_set(s: ?*PrismSignal, v: f32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .f32) return PRISM_ERR_KIND;
    node.body.f32.set(v);
    return PRISM_OK;
}
export fn prism_signal_f32_get(s: ?*PrismSignal, out_v: ?*f32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .f32) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = node.body.f32.get();
    return PRISM_OK;
}

// ── the headless seam (c-abi.md §9) ────────────────────────────────────────────────────────────────
export fn prism_tree_layout(t: ?*PrismTree, root: ?*PrismControl, w: u16, h: u16) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
    if (node.tree != tree) return PRISM_ERR_ARG;
    if (w == 0 or h == 0) return PRISM_ERR_ARG;
    const needs_alloc = tree.surface == null or tree.surface.?.w != w or tree.surface.?.h != h;
    if (needs_alloc) {
        if (tree.surface) |*s| s.deinit(tree.galloc);
        tree.surface = prism.Surface.init(tree.galloc, w, h) catch return PRISM_ERR_OOM;
    }
    tree.scheduler = prism.Scheduler.init(node.control());
    // Force a full measure/arrange/render regardless of dirty state — a per-subtree memo would
    // otherwise leave a freshly (re)allocated Surface blank (prism_c.h `prism_tree_layout`).
    tree.scheduler.?.invalidateAll();
    tree.area = .{ .x = 0, .y = 0, .w = w, .h = h };
    _ = tree.scheduler.?.frame(&tree.surface.?, tree.area); // clears the surface, then renders
    return PRISM_OK;
}
export fn prism_tree_frame(t: ?*PrismTree, out_painted: ?*u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (tree.scheduler == null or tree.surface == null) return PRISM_ERR_STATE;
    // `Scheduler.frame` already implements exactly the contract this export documents: measure iff
    // measure-dirty, arrange iff arrange-dirty, clear+render iff visual-dirty, no-op if clean.
    const painted = tree.scheduler.?.frame(&tree.surface.?, tree.area);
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
export fn prism_tree_row_text(t: ?*PrismTree, y: u16, buf: ?[*]u8, cap: usize, out_len: ?*usize) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const ol = out_len orelse return PRISM_ERR_NULL;
    if (tree.surface == null) return PRISM_ERR_STATE;
    const s = &tree.surface.?;
    if (y >= s.h) return PRISM_ERR_ARG;
    var needed: usize = 0;
    var x: u16 = 0;
    while (x < s.w) : (x += 1) {
        const cell = s.at(x, y);
        if (cell.cont) continue; // covered by the wide glyph to its left (Surface.dumpPlain's rule)
        const g = cell.glyph();
        if (g.len == 1 and (g[0] < 0x20 or g[0] == 0x7f)) {
            putRowByte(buf, cap, &needed, '?');
        } else {
            for (g) |b| putRowByte(buf, cap, &needed, b);
        }
    }
    ol.* = needed;
    if (needed > cap) return PRISM_ERR_TOO_SMALL;
    return PRISM_OK;
}
export fn prism_tree_set_focus(t: ?*PrismTree, controls: ?[*]const ?*PrismControl, n: usize) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (n > 0 and controls == null) return PRISM_ERR_NULL;
    const items = tree.galloc.alloc(*prism.Control, n) catch return PRISM_ERR_OOM;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const node = nodeOf(controls.?[i]) orelse {
            tree.galloc.free(items);
            return PRISM_ERR_NULL;
        };
        if (node.tree != tree) {
            tree.galloc.free(items);
            return PRISM_ERR_ARG;
        }
        items[i] = node.control();
    }
    tree.ring.unlight(); // clear the OLD focus cue — FocusRing.init below never does this itself
    if (tree.focus_items.len > 0) tree.galloc.free(@constCast(tree.focus_items));
    tree.focus_items = items;
    tree.ring = prism.FocusRing.init(items);
    return PRISM_OK;
}
export fn prism_tree_key(t: ?*PrismTree, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const out = out_consumed orelse return PRISM_ERR_NULL;
    const k = std.math.cast(u21, key) orelse return PRISM_ERR_ARG;
    out.* = @intFromBool(tree.ring.handleKey(k));
    return PRISM_OK;
}
export fn prism_tree_semantic(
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
    prism.semanticView(node.control(), .{ .caps = capSetOf(caps, n), .host_focused = true }, &wire);
    const needed = wire.serializedLen();
    const buf_slice: []u8 = if (buf) |b| b[0..cap] else &.{};
    _ = wire.serialize(buf_slice);
    ol.* = needed;
    if (needed > cap) return PRISM_ERR_TOO_SMALL;
    return PRISM_OK;
}

// ── the run loop ────────────────────────────────────────────────────────────────────────────────────
export fn prism_tree_run(t: ?*PrismTree, root: ?*PrismControl, opts_ptr: ?*const PrismRunOptions) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
    const opts = opts_ptr orelse return PRISM_ERR_NULL;
    if (node.tree != tree) return PRISM_ERR_ARG;
    if (tree.running or tree.in_callback > 0) return PRISM_ERR_STATE;
    if (opts.struct_size != @sizeOf(PrismRunOptions)) return PRISM_ERR_ARG;

    const tag = checkedEnum(RunModeTag, opts.mode) orelse return PRISM_ERR_ARG;
    const mode: prism_app.Mode = switch (tag) {
        .terminal => .terminal,
        .native => .native,
        .window, .semantic => return PRISM_ERR_UNSUPPORTED,
    };
    if (mode == .native and (opts.width == 0 or opts.height == 0)) return PRISM_ERR_ARG;
    if (opts.title_len > 0 and opts.title_ptr == null) return PRISM_ERR_NULL;
    if (opts.quit_keys_len > 0 and opts.quit_keys_ptr == null) return PRISM_ERR_NULL;
    const title: []const u8 = if (opts.title_len > 0) opts.title_ptr.?[0..opts.title_len] else &.{};
    const default_quit_keys = [_]u8{0x03}; // Ctrl-C, per prism_c.h's documented NULL default
    const quit_keys: []const u8 = if (opts.quit_keys_ptr) |p| p[0..opts.quit_keys_len] else &default_quit_keys;

    tree.run_on_tick = opts.on_tick;
    tree.run_tick_user = opts.tick_user;
    tree.raw_arrows = opts.raw_arrows != 0;
    tree.quit_requested = false;
    tree.running = true;
    defer tree.running = false;

    prism_app.runRoot(tree.galloc, node.control(), .{
        .mode = mode,
        .width = opts.width,
        .height = opts.height,
        .title = title,
        .quit_keys = quit_keys,
        .focus_items = tree.focus_items,
        .on_tick = if (opts.on_tick != null) tickTrampoline else null,
        .tick_ctx = tree,
        .on_key = rawArrowsOnKey,
        .key_ctx = tree,
        .quit_requested = &tree.quit_requested,
    }) catch return PRISM_ERR_IO;
    return PRISM_OK;
}
export fn prism_tree_request_quit(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (!tree.running) return PRISM_ERR_STATE;
    tree.quit_requested = true;
    return PRISM_OK;
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── host-unit tests — call the export fns AS ZIG FUNCTIONS over a `std.testing.allocator`-backed tree
// (leaks fail the test; every test must be able to FAIL — docs/debugging.md §Diagnostic integrity).
// ═══════════════════════════════════════════════════════════════════════════════════════════════════
const testing = std.testing;

fn newTestTree() Tree {
    return Tree.initWith(testing.allocator);
}
fn asTreePtr(tree: *Tree) ?*PrismTree {
    return @ptrCast(tree);
}
/// Concatenate every row `[0, h)` into one buffer for a substring assertion, sidestepping exact-row
/// geometry (border insets, stack order) in the tests below.
fn rowsContain(t: ?*PrismTree, h: u16, needle: []const u8) bool {
    var buf: [4096]u8 = undefined;
    var total: usize = 0;
    var y: u16 = 0;
    while (y < h) : (y += 1) {
        var row: [256]u8 = undefined;
        var row_len: usize = 0;
        if (prism_tree_row_text(t, y, &row, row.len, &row_len) != PRISM_OK) continue;
        if (total + row_len <= buf.len) {
            @memcpy(buf[total..][0..row_len], row[0..row_len]);
            total += row_len;
        }
    }
    return std.mem.indexOf(u8, buf[0..total], needle) != null;
}

test "cabi: layout renders a Border(StackPanel(TextBlock bound to signal, Button)) tree" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);

    const sig = prism_signal_str_new(t, "hi", 2).?;
    const tb = prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, prism_textblock_bind_text(tb, sig));
    const btn = prism_button_new(t, "OK", 2).?;
    const kids = [_]?*PrismControl{ tb, btn };
    const panel = prism_stackpanel_new(t, 0, &kids, 2).?;
    const border = prism_border_new(t, panel).?;

    try testing.expectEqual(PRISM_OK, prism_tree_layout(t, border, 40, 6));
    try testing.expect(rowsContain(t, 6, "hi"));
    try testing.expect(rowsContain(t, 6, "OK"));
}

var g_click_sig: ?*PrismSignal = null;
fn testOnClick(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    _ = prism_signal_str_set(g_click_sig, "clicked", 7);
}

test "cabi: a button callback sets a bound str signal; tree_frame reflects it" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);

    const sig = prism_signal_str_new(t, "before", 6).?;
    g_click_sig = sig;
    defer g_click_sig = null;
    const tb = prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, prism_textblock_bind_text(tb, sig));
    const btn = prism_button_new(t, "Go", 2).?;
    try testing.expectEqual(PRISM_OK, prism_button_on_click(btn, testOnClick));
    const kids = [_]?*PrismControl{ tb, btn };
    const panel = prism_stackpanel_new(t, 0, &kids, 2).?;

    try testing.expectEqual(PRISM_OK, prism_tree_layout(t, panel, 40, 4));
    try testing.expect(rowsContain(t, 4, "before"));

    try testing.expectEqual(PRISM_OK, prism_control_invoke(btn, @intFromEnum(prism.Verb.invoke), null, 0));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(rowsContain(t, 4, "clicked"));
    try testing.expect(!rowsContain(t, 4, "before"));
}

test "cabi: frame after a signal set of LONGER text renders the whole new text" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const sig = prism_signal_str_new(t, "idle", 4).?;
    const tb = prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, prism_textblock_bind_text(tb, sig));
    try testing.expectEqual(PRISM_OK, prism_tree_layout(t, tb, 20, 1));
    try testing.expect(rowsContain(t, 1, "idle"));

    try testing.expectEqual(PRISM_OK, prism_signal_str_set(sig, "saved (verb invoke)", 19));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(rowsContain(t, 1, "saved (verb invoke)"));
}

test "cabi: set_text aliasing its own get_text output is safe (shrink)" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const tb = prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, prism_textblock_set_text(tb, "hello world", 11)); // now backed by str_buf

    var ptr: ?[*]const u8 = null;
    var len: usize = 0;
    try testing.expectEqual(PRISM_OK, prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 11), len);

    try testing.expectEqual(PRISM_OK, prism_textblock_set_text(tb, ptr, 5)); // ptr ALIASES str_buf itself
    try testing.expectEqual(PRISM_OK, prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 5), len);
    try testing.expect(std.mem.eql(u8, ptr.?[0..len], "hello"));
}

var g_invoke_hits: u32 = 0;
fn countingCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_invoke_hits += 1;
}

test "cabi: invoke enforces cap gating (DENIED) and reports a missing verb (NOT_FOUND)" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const btn = prism_button_new(t, "S", 1).?;
    try testing.expectEqual(PRISM_OK, prism_control_add_action(btn, @intFromEnum(prism.Verb.invoke), 7, countingCb));

    g_invoke_hits = 0;
    try testing.expectEqual(PRISM_ERR_DENIED, prism_control_invoke(btn, @intFromEnum(prism.Verb.invoke), null, 0));
    try testing.expectEqual(@as(u32, 0), g_invoke_hits);

    var caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, prism_control_invoke(btn, @intFromEnum(prism.Verb.invoke), &caps, 1));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);

    try testing.expectEqual(PRISM_ERR_NOT_FOUND, prism_control_invoke(btn, @intFromEnum(prism.Verb.toggle), null, 0));
}

test "cabi: invoke_caps lets Enter fire a cap-gated action; without it Enter is a silent no-op" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const btn = prism_button_new(t, "S", 1).?;
    try testing.expectEqual(PRISM_OK, prism_control_add_action(btn, @intFromEnum(prism.Verb.invoke), 5, countingCb));
    var items = [_]?*PrismControl{btn};
    try testing.expectEqual(PRISM_OK, prism_tree_set_focus(t, &items, 1));

    g_invoke_hits = 0;
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_key(t, '\r', &consumed)); // no invoke_caps yet ⇒ Denied, swallowed
    try testing.expectEqual(@as(u8, 1), consumed); // Button.onKey consumes Enter regardless of the cap outcome
    try testing.expectEqual(@as(u32, 0), g_invoke_hits);

    var caps = [_]u16{5};
    try testing.expectEqual(PRISM_OK, prism_control_set_invoke_caps(btn, &caps, 1));
    try testing.expectEqual(PRISM_OK, prism_tree_key(t, '\r', &consumed));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);
}

test "cabi: re-registering a Checkbox's built-in .toggle verb is PRISM_ERR_ARG; invoke still flips it" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const cb = prism_checkbox_new(t, "opt", 3, 0).?;
    try testing.expectEqual(PRISM_ERR_ARG, prism_control_add_action(cb, @intFromEnum(prism.Verb.toggle), 0, countingCb));
    try testing.expectEqual(PRISM_OK, prism_control_invoke(cb, @intFromEnum(prism.Verb.toggle), null, 0));
    var out: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_checkbox_get_checked(cb, &out));
    try testing.expectEqual(@as(u8, 1), out);
}

test "cabi: a wrong-kind handle returns PRISM_ERR_KIND" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const btn = prism_button_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, prism_textblock_set_text(btn, "y", 1));

    const tb = prism_textblock_new(t, "", 0).?;
    const usig = prism_signal_u8_new(t, 0).?; // bool removed from the signal set ⇒ u8 exercises the same KIND path
    try testing.expectEqual(PRISM_ERR_KIND, prism_textblock_bind_text(tb, usig));
}

test "cabi: row_text TOO_SMALL contract; PRISM_ERR_STATE before the first layout" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const tb = prism_textblock_new(t, "hello", 5).?;

    var buf: [2]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_ERR_STATE, prism_tree_row_text(t, 0, &buf, buf.len, &out_len));

    try testing.expectEqual(PRISM_OK, prism_tree_layout(t, tb, 10, 1));
    try testing.expectEqual(PRISM_ERR_TOO_SMALL, prism_tree_row_text(t, 0, &buf, buf.len, &out_len));
    try testing.expectEqual(@as(usize, 10), out_len); // the full 10-cell row is needed
}

var g_enter_hits: u32 = 0;
fn onEnterCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_enter_hits += 1;
}

test "cabi: tree_key Tab cycles focus; Enter invokes the focused button" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const b1 = prism_button_new(t, "A", 1).?;
    const b2 = prism_button_new(t, "B", 1).?;
    try testing.expectEqual(PRISM_OK, prism_button_on_click(b2, onEnterCb));
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, prism_tree_set_focus(t, &items, 2));

    g_enter_hits = 0;
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_key(t, '\t', &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, prism_tree_key(t, '\r', &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_enter_hits);
}

test "cabi: set_focus called again unlights the previous ring (exactly one control ends up focused)" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const b1 = prism_button_new(t, "A", 1).?;
    const b2 = prism_button_new(t, "B", 1).?;
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, prism_tree_set_focus(t, &items, 2));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_key(t, '\t', &consumed)); // focus moves to b2

    try testing.expectEqual(PRISM_OK, prism_tree_set_focus(t, &items, 2)); // re-set ⇒ unlights b2, focuses b1

    const kids = [_]?*PrismControl{ b1, b2 };
    const panel = prism_stackpanel_new(t, 0, &kids, 2).?;
    var buf: [256]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_semantic(t, panel, null, 0, &buf, buf.len, &out_len));
    var rd = prism.SemWireReader.init(buf[0..out_len]);
    var focused_count: u32 = 0;
    while (rd.next()) |e| {
        if (e.kind == .open and e.state.focused) focused_count += 1;
    }
    try testing.expectEqual(@as(u32, 1), focused_count);
}

test "cabi: semantic projection round-trips through SemWireReader and redacts by cap" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const btn = prism_button_new(t, "Run", 3).?;
    try testing.expectEqual(PRISM_OK, prism_control_set_role(btn, @intFromEnum(prism.Role.button)));
    try testing.expectEqual(PRISM_OK, prism_control_set_id(btn, "run", 3));
    try testing.expectEqual(PRISM_OK, prism_button_on_click(btn, countingCb));

    const secret_tb = prism_textblock_new(t, "secret", 6).?;
    try testing.expectEqual(PRISM_OK, prism_control_set_observe_cap(secret_tb, 9, 0)); // no tombstone ⇒ silence

    const kids = [_]?*PrismControl{ btn, secret_tb };
    const panel = prism_stackpanel_new(t, 0, &kids, 2).?;

    var buf: [512]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_semantic(t, panel, null, 0, &buf, buf.len, &out_len));

    var rd = prism.SemWireReader.init(buf[0..out_len]);
    var saw_button_invoke = false;
    var saw_secret = false;
    while (rd.next()) |e| {
        if (e.kind == .open and std.mem.eql(u8, e.name, "Run")) {
            for (e.verbs) |v| {
                if (v == .invoke) saw_button_invoke = true;
            }
        }
        if (std.mem.eql(u8, e.name, "secret")) saw_secret = true;
    }
    try testing.expect(saw_button_invoke);
    try testing.expect(!saw_secret); // the cap-9 node never entered the projection at all
}

test "cabi: an action-bearing node without an id withholds its verbs and flags BAD_ID" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const btn = prism_button_new(t, "NoId", 4).?;
    try testing.expectEqual(PRISM_OK, prism_button_on_click(btn, countingCb)); // action-bearing, no set_id call

    var buf: [256]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_semantic(t, btn, null, 0, &buf, buf.len, &out_len));
    try testing.expect(out_len >= 1);
    try testing.expect((buf[0] & PRISM_SEM_FLAG_BAD_ID) != 0);

    var rd = prism.SemWireReader.init(buf[0..out_len]);
    var verb_count: usize = 0;
    while (rd.next()) |e| {
        if (e.kind == .open) verb_count += e.verbs.len;
    }
    try testing.expectEqual(@as(usize, 0), verb_count);
}

test "cabi: prism_control_set_state sets sem_state bits, reflected in the semantic projection" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const tb = prism_textblock_new(t, "note", 4).?;
    try testing.expectEqual(PRISM_OK, prism_control_set_state(tb, 0x02 | 0x08)); // CHECKED | HOVERED

    var buf: [128]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, prism_tree_semantic(t, tb, null, 0, &buf, buf.len, &out_len));
    var rd = prism.SemWireReader.init(buf[0..out_len]);
    const e = rd.next().?;
    try testing.expect(e.state.checked);
    try testing.expect(e.state.hovered);
    try testing.expect(!e.state.selected);
    try testing.expect(!e.state.disabled);
}

var g_change_hits: u32 = 0;
fn onChangeCb(_: ?*PrismControl, _: u8, _: ?*anyopaque) callconv(.c) void {
    g_change_hits += 1;
}

test "cabi: checkbox on_change fires once per real change, not on a no-op" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const cb = prism_checkbox_new(t, "opt", 3, 0).?;
    try testing.expectEqual(PRISM_OK, prism_checkbox_on_change(cb, onChangeCb));

    g_change_hits = 0;
    try testing.expectEqual(PRISM_OK, prism_checkbox_set_checked(cb, 0)); // already false ⇒ no-op
    try testing.expectEqual(@as(u32, 0), g_change_hits);
    try testing.expectEqual(PRISM_OK, prism_checkbox_set_checked(cb, 1)); // a real change
    try testing.expectEqual(@as(u32, 1), g_change_hits);

    var out: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_checkbox_get_checked(cb, &out));
    try testing.expectEqual(@as(u8, 1), out);
}

test "cabi: stackpanel_new refuses a child already parented (returns NULL, sets last_error ARG)" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const tb = prism_textblock_new(t, "x", 1).?;
    var kids1 = [_]?*PrismControl{tb};
    const p1 = prism_stackpanel_new(t, 0, &kids1, 1);
    try testing.expect(p1 != null);
    try testing.expectEqual(PRISM_OK, prism_tree_last_error(t));

    var kids2 = [_]?*PrismControl{tb}; // already parented under p1
    const p2 = prism_stackpanel_new(t, 0, &kids2, 1);
    try testing.expect(p2 == null);
    try testing.expectEqual(PRISM_ERR_ARG, prism_tree_last_error(t));
}

test "cabi: the 17th bind on one signal returns PRISM_ERR_FULL" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const sig = prism_signal_str_new(t, "x", 1).?;
    var tbs: [17]?*PrismControl = undefined;
    var i: usize = 0;
    while (i < 16) : (i += 1) {
        tbs[i] = prism_textblock_new(t, "", 0).?;
        try testing.expectEqual(PRISM_OK, prism_textblock_bind_text(tbs[i].?, sig));
    }
    tbs[16] = prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_ERR_FULL, prism_textblock_bind_text(tbs[16].?, sig));
}

test "cabi: prism_tree_run rejects a mismatched PrismRunOptions.struct_size" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const tb = prism_textblock_new(t, "x", 1).?;
    const opts = PrismRunOptions{
        .struct_size = 4, // deliberately wrong
        .mode = 0,
        .width = 0,
        .height = 0,
        .raw_arrows = 0,
        .quit_keys_ptr = null,
        .quit_keys_len = 0,
        .title_ptr = null,
        .title_len = 0,
        .on_tick = null,
        .tick_user = null,
    };
    try testing.expectEqual(PRISM_ERR_ARG, prism_tree_run(t, tb, &opts));
}

test "cabi: destroy refuses (PRISM_ERR_STATE, frees nothing) while a callback is in flight" {
    // Heap-allocated (unlike every other test's stack `Tree`): `prism_tree_destroy` itself calls
    // `alloc.destroy(tree)`, which requires a pointer `alloc.create` actually produced.
    const tree = testing.allocator.create(Tree) catch unreachable;
    tree.* = Tree.initWith(testing.allocator);
    const t = asTreePtr(tree);
    const btn = prism_button_new(t, "S", 1).?;
    const Impl = struct {
        fn cb(c: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
            const node = nodeOf(c).?;
            // Attempting destroy/run FROM inside a callback must be refused, not honored.
            testing.expectEqual(PRISM_ERR_STATE, prism_tree_destroy(asTreePtr(node.tree))) catch unreachable;
        }
    };
    try testing.expectEqual(PRISM_OK, prism_button_on_click(btn, Impl.cb));
    try testing.expectEqual(PRISM_OK, prism_control_invoke(btn, @intFromEnum(prism.Verb.invoke), null, 0));
    // The callback returned (in_callback back to 0) ⇒ destroy now succeeds normally.
    try testing.expectEqual(PRISM_OK, prism_tree_destroy(t));
}

test "cabi: stackpanel_new refuses a child from another tree" {
    var tree_a = newTestTree();
    defer tree_a.deinit();
    var tree_b = newTestTree();
    defer tree_b.deinit();
    const ta = asTreePtr(&tree_a);
    const tb_ = asTreePtr(&tree_b);
    const foreign = prism_textblock_new(tb_, "x", 1).?;
    var kids = [_]?*PrismControl{foreign};
    const p = prism_stackpanel_new(ta, 0, &kids, 1);
    try testing.expect(p == null);
    try testing.expectEqual(PRISM_ERR_ARG, prism_tree_last_error(ta));
}
