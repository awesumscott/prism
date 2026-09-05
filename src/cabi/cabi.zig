//! The prism C ABI (`docs/c-abi.md`; the contract is `include/prism_c.h` — implement THAT file, byte
//! for byte in symbol names/signatures). A peer of `backends/`: imports `prism`/`prism_terminal`/
//! `prism_app` (`prism_win32` on Windows), imported by nothing — the core never depends on this.
//!
//! Shape (c-abi.md §2): every handle the C caller holds is a pointer to a C-LAYER record we own —
//! `Node` for a control, `SignalNode` for a signal, `Tree` for the tree itself — never a raw
//! `*prism.Control`. `PrismTree`/`PrismControl`/`PrismSignal` are the OPAQUE types the header declares;
//! `treeOf`/`nodeOf`/`signalOf` recover the real record via a checked `@ptrCast`+`@alignCast`. A
//! `Node`/`SignalNode` lives in its tree's arena (stable address, freed only by `prism_tree_destroy`);
//! a growable string buffer (textblock `set_text`, a str signal's value) lives on the tree's GENERAL
//! allocator instead — the arena would leak a copy per mutation.
//!
//! Every export returns a status code (`PRISM_OK`/`PRISM_ERR_*`) or a nullable handle; nothing panics
//! on a checkable precondition and no Zig error/panic/`[]const u8`/raw `*Control` crosses the boundary.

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

pub const PRISM_ABI_VERSION: u32 = 1;
pub const PRISM_MAX_ACTIONS: usize = 4;
pub const PRISM_CAP_PUBLIC: u16 = 0;

// ── opaque handles (prism_c.h) ─────────────────────────────────────────────────────────────────────
pub const PrismTree = opaque {};
pub const PrismControl = opaque {};
pub const PrismSignal = opaque {};

// ── callbacks (prism_c.h) ──────────────────────────────────────────────────────────────────────────
pub const PrismActionFn = *const fn (?*PrismControl, ?*anyopaque) callconv(.c) void;
pub const PrismBoolFn = *const fn (?*PrismControl, u8, ?*anyopaque) callconv(.c) void;
pub const PrismTickFn = *const fn (?*anyopaque) callconv(.c) void;

/// `PrismRunOptions` (prism_c.h) — `extern struct` so its layout matches the C struct field-for-field;
/// field NAMES need not match (only order/type do), but they're kept identical for readability.
pub const PrismRunOptions = extern struct {
    mode: u8,
    width: u16,
    height: u16,
    title_ptr: ?[*]const u8,
    title_len: usize,
    on_tick: ?PrismTickFn,
    tick_user: ?*anyopaque,
};

// ── verb/role/orientation/run-mode tag validation ──────────────────────────────────────────────────
// A garbage tag off the boundary is a status code, never `@enumFromInt` (c-abi.md §5; the
// `wire_sink.zig` `checkedEnum` pattern). `prism.Verb`/`prism.Role`/`prism.Orientation` already carry
// the SAME ordinals the header hand-declares (Verb's ordinals are wire-stable by the library's own
// convention), so one generic checked-conversion serves every enum here.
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
/// Copy `bytes` into `tree`'s arena (construction-time / renamed strings — never individually freed;
/// c-abi.md §3).
fn copyToArena(tree: *Tree, bytes: []const u8) ![]const u8 {
    const out = try tree.arena.allocator().alloc(u8, bytes.len);
    @memcpy(out, bytes);
    return out;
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
    /// Per-node action storage — the slice a control's `Control.actions` field points INTO (stable
    /// address in the arena; c-abi.md §4's `Button.init` note). `undefined` entries past `n_actions`
    /// are never read (the control's `actions` slice is re-pointed to `actions[0..n_actions]`).
    actions: [PRISM_MAX_ACTIONS]prism.Action = undefined,
    /// The C callback registered per action slot, invoked by the matching `trampolines[i]`.
    cbs: [PRISM_MAX_ACTIONS]?PrismActionFn = .{ null, null, null, null },
    /// The single `on_change` callback a Checkbox node may carry.
    bool_cb: ?PrismBoolFn = null,
    /// Growable general-allocator buffer backing a TextBlock's `set_text` (c-abi.md §3). Unused
    /// (zero-capacity, `deinit` a no-op) for every other kind.
    str_buf: std.ArrayListUnmanaged(u8) = .{},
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

/// Register a C callback on `node`'s action slot for `verb` (shared body for `prism_control_add_action`
/// and the `prism_button_on_click` convenience). Re-registering an existing verb replaces it in place;
/// otherwise consumes a fresh slot, `PRISM_ERR_FULL` past `PRISM_MAX_ACTIONS`.
fn addAction(node: *Node, verb: u8, cap: u16, fn_: PrismActionFn) i32 {
    const v = checkedEnum(prism.Verb, verb) orelse return PRISM_ERR_ARG;
    var idx: ?usize = null;
    var i: usize = 0;
    while (i < node.n_actions) : (i += 1) {
        if (node.actions[i].verb == v) {
            idx = i;
            break;
        }
    }
    if (idx == null) {
        if (node.n_actions >= PRISM_MAX_ACTIONS) return PRISM_ERR_FULL;
        idx = node.n_actions;
        node.n_actions += 1;
    }
    const slot = idx.?;
    node.cbs[slot] = fn_;
    node.actions[slot] = .{ .verb = v, .cap = cap, .handler = trampolines[slot] };
    node.control().actions = node.actions[0..node.n_actions];
    return PRISM_OK;
}

/// One per action slot (`PRISM_MAX_ACTIONS` of these): installed as `Action.handler`, recovers the
/// owning `Node` from `Control.ctx` (set at construction) and forwards to the slot's C callback with
/// `(control_handle, node.user)` (c-abi.md §4).
fn makeTrampoline(comptime idx: usize) *const fn (*prism.Control, ?*anyopaque) void {
    const Impl = struct {
        fn call(_: *prism.Control, ctx: ?*anyopaque) void {
            const node: *Node = @ptrCast(@alignCast(ctx.?));
            if (node.cbs[idx]) |cb| cb(@ptrCast(node), node.user);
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
    if (node.bool_cb) |cb| cb(@ptrCast(node), @intFromBool(checked), node.user);
}

/// Per-iteration `on_tick` trampoline for `prism_tree_run` — `prism_app.Options.on_tick` is a plain-Zig
/// fn pointer, so a `prism_tick_fn` (callconv(.c)) cannot be stored there directly; this wraps it.
fn tickTrampoline(ctx: ?*anyopaque) void {
    const tree: *Tree = @ptrCast(@alignCast(ctx.?));
    if (tree.run_on_tick) |cb| cb(tree.run_tick_user);
}

// ── the C-layer Signal record (c-abi.md §6) ────────────────────────────────────────────────────────
const SigKind = enum { str, bool, i32, f32 };

pub const SignalNode = struct {
    kind: SigKind,
    tree: *Tree,
    /// Growable general-allocator buffer backing a str signal's owned value (c-abi.md §3). Unused for
    /// bool/i32/f32 signals.
    str_buf: std.ArrayListUnmanaged(u8) = .{},
    body: union(SigKind) {
        str: prism.Signal([]const u8),
        bool: prism.Signal(bool),
        i32: prism.Signal(i32),
        f32: prism.Signal(f32),
    },
};

// ── the tree (c-abi.md §2, §9) ─────────────────────────────────────────────────────────────────────
pub const Tree = struct {
    /// General allocator for mutable string buffers (str signals, `set_text`) and tree-owned scratch
    /// (the focus-order copy, the headless Surface). Injectable — `initWith` for tests.
    galloc: std.mem.Allocator,
    /// Owns every `Node`/`SignalNode` + construction-time/renamed strings + copied children arrays
    /// (stable addresses, never individually freed — freed whole by `prism_tree_destroy`).
    arena: std.heap.ArenaAllocator,
    /// Every `Node` this tree has created, so `prism_tree_destroy` can free each one's `str_buf` (the
    /// `Node` itself lives in the arena; its general-allocator buffer does not).
    node_list: std.ArrayListUnmanaged(*Node) = .{},
    signal_list: std.ArrayListUnmanaged(*SignalNode) = .{},
    /// The headless cell Surface (c-abi.md §9) — allocated on first `prism_tree_layout`, reallocated
    /// on a size change. `scheduler`/`area` are set alongside it.
    surface: ?prism.Surface = null,
    scheduler: ?prism.Scheduler = null,
    area: prism.Rect = .{},
    /// The tree-owned copy of the last `prism_tree_set_focus` array (general-allocator, replaced in
    /// place on re-set) and the `FocusRing` `prism_tree_key` routes through.
    focus_items: []const *prism.Control = &.{},
    ring: prism.FocusRing = .{ .items = &.{} },
    /// Re-entry guard for `prism_tree_run` (`PRISM_ERR_STATE` on re-entry).
    running: bool = false,
    run_on_tick: ?PrismTickFn = null,
    run_tick_user: ?*anyopaque = null,

    /// Internal constructor taking an explicit allocator for BOTH roles (general + the arena's child
    /// allocator) — what the host-unit tests call with `std.testing.allocator` so a leak fails the
    /// test. `prism_tree_new` wraps this with a hosted allocator.
    pub fn initWith(alloc: std.mem.Allocator) Tree {
        return .{ .galloc = alloc, .arena = std.heap.ArenaAllocator.init(alloc) };
    }

    pub fn deinit(self: *Tree) void {
        for (self.node_list.items) |n| n.str_buf.deinit(self.galloc);
        self.node_list.deinit(self.galloc);
        for (self.signal_list.items) |s| s.str_buf.deinit(self.galloc);
        self.signal_list.deinit(self.galloc);
        if (self.focus_items.len > 0) self.galloc.free(@constCast(self.focus_items));
        if (self.surface) |*s| s.deinit(self.galloc);
        self.arena.deinit();
    }
};

// ── tree lifecycle ──────────────────────────────────────────────────────────────────────────────────
export fn prism_tree_new() callconv(.c) ?*PrismTree {
    const alloc = std.heap.smp_allocator;
    const t = alloc.create(Tree) catch return null;
    t.* = Tree.initWith(alloc);
    return @ptrCast(t);
}

export fn prism_tree_destroy(t: ?*PrismTree) callconv(.c) void {
    const tree = treeOf(t) orelse return;
    const alloc = tree.galloc;
    tree.deinit();
    alloc.destroy(tree);
}

export fn prism_abi_version() callconv(.c) u32 {
    return PRISM_ABI_VERSION;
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
    const copied = copyToArena(node.tree, sliceOf(ptr, len)) catch return PRISM_ERR_OOM;
    node.control().name = copied;
    return PRISM_OK;
}
export fn prism_control_set_id(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (len > prism.ID_MAX) return PRISM_ERR_ARG;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    const copied = copyToArena(node.tree, sliceOf(ptr, len)) catch return PRISM_ERR_OOM;
    node.control().id = copied;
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
    const cb = fn_ orelse return PRISM_ERR_NULL;
    return addAction(node, verb, cap, cb);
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
    if (len > 0 and ptr == null) return null;
    const label = copyToArena(tree, sliceOf(ptr, len)) catch return null;
    const node = tree.arena.allocator().create(Node) catch return null;
    node.* = .{ .kind = .textblock, .tree = tree, .body = undefined };
    node.body = .{ .textblock = prism.TextBlock.init(label) };
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_textblock_set_text(c: ?*PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    node.str_buf.clearRetainingCapacity();
    node.str_buf.appendSlice(node.tree.galloc, sliceOf(ptr, len)) catch return PRISM_ERR_OOM;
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
    node.body.textblock.bindText(&sn.body.str);
    return PRISM_OK;
}
export fn prism_textblock_unbind(c: ?*PrismControl) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .textblock) return PRISM_ERR_KIND;
    node.body.textblock.unbind();
    return PRISM_OK;
}

// ── Button ──────────────────────────────────────────────────────────────────────────────────────────
export fn prism_button_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) return null;
    const label = copyToArena(tree, sliceOf(ptr, len)) catch return null;
    const node = tree.arena.allocator().create(Node) catch return null;
    node.* = .{ .kind = .button, .tree = tree, .body = undefined };
    // `Button.init` takes the actions slice at init (c-abi.md §4 note): start empty, re-point on
    // `add_action`/`on_click` — the slice must point INTO the node (stable arena address).
    node.body = .{ .button = prism.Button.init(label, node.actions[0..0]) };
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_button_on_click(c: ?*PrismControl, fn_: ?PrismActionFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .button) return PRISM_ERR_KIND;
    const cb = fn_ orelse return PRISM_ERR_NULL;
    return addAction(node, @intFromEnum(prism.Verb.invoke), PRISM_CAP_PUBLIC, cb);
}

// ── Checkbox ────────────────────────────────────────────────────────────────────────────────────────
export fn prism_checkbox_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize, checked: u8) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) return null;
    const label = copyToArena(tree, sliceOf(ptr, len)) catch return null;
    const node = tree.arena.allocator().create(Node) catch return null;
    node.* = .{ .kind = .checkbox, .tree = tree, .body = undefined };
    node.body = .{ .checkbox = prism.Checkbox.init(label, checked != 0) };
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_checkbox_set(c: ?*PrismControl, checked: u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .checkbox) return PRISM_ERR_KIND;
    node.body.checkbox.set(checked != 0);
    return PRISM_OK;
}
export fn prism_checkbox_get(c: ?*PrismControl, out_checked: ?*u8) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .checkbox) return PRISM_ERR_KIND;
    const out = out_checked orelse return PRISM_ERR_NULL;
    out.* = @intFromBool(node.body.checkbox.checked);
    return PRISM_OK;
}
export fn prism_checkbox_on_change(c: ?*PrismControl, fn_: ?PrismBoolFn) callconv(.c) i32 {
    const node = nodeOf(c) orelse return PRISM_ERR_NULL;
    if (node.kind != .checkbox) return PRISM_ERR_KIND;
    const cb = fn_ orelse return PRISM_ERR_NULL;
    node.bool_cb = cb;
    node.body.checkbox.on_change = onChangeTrampoline;
    return PRISM_OK;
}

// ── StackPanel / Border ─────────────────────────────────────────────────────────────────────────────
export fn prism_stackpanel_new(t: ?*PrismTree, orientation: u8, children: ?[*]const ?*PrismControl, n: usize) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    const orient = checkedEnum(prism.Orientation, orientation) orelse return null;
    if (n > 0 and children == null) return null;
    // Validate every child FIRST (same tree, not already parented) before mutating anything.
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const child = nodeOf(children.?[i]) orelse return null;
        if (child.tree != tree or child.parented) return null;
    }
    const kids = tree.arena.allocator().alloc(*prism.Control, n) catch return null;
    i = 0;
    while (i < n) : (i += 1) {
        const child = nodeOf(children.?[i]).?;
        child.parented = true;
        kids[i] = child.control();
    }
    const node = tree.arena.allocator().create(Node) catch return null;
    node.* = .{ .kind = .stackpanel, .tree = tree, .body = undefined };
    var sp = prism.StackPanel.init(kids);
    sp.orientation = orient;
    node.body = .{ .stackpanel = sp };
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_border_new(t: ?*PrismTree, child_h: ?*PrismControl) callconv(.c) ?*PrismControl {
    const tree = treeOf(t) orelse return null;
    const child = nodeOf(child_h) orelse return null;
    if (child.tree != tree or child.parented) return null;
    child.parented = true;
    const node = tree.arena.allocator().create(Node) catch return null;
    node.* = .{ .kind = .border, .tree = tree, .body = undefined };
    node.body = .{ .border = prism.Border.init(child.control()) };
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}

// ── signals ─────────────────────────────────────────────────────────────────────────────────────────
export fn prism_signal_str_new(t: ?*PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    if (len > 0 and ptr == null) return null;
    const node = tree.arena.allocator().create(SignalNode) catch return null;
    node.* = .{ .kind = .str, .tree = tree, .body = undefined };
    node.str_buf.appendSlice(tree.galloc, sliceOf(ptr, len)) catch return null;
    node.body = .{ .str = prism.Signal([]const u8).init(node.str_buf.items) };
    tree.signal_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_signal_str_set(s: ?*PrismSignal, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .str) return PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return PRISM_ERR_NULL;
    const bytes = sliceOf(ptr, len);
    const sig = &node.body.str;
    if (std.mem.eql(u8, sig.get(), bytes)) return PRISM_OK; // no-op write is silent (c-abi.md §6)
    // Copy into a FRESH buffer before touching anything (c-abi.md §6: "copies into the signal's owned
    // buffer BEFORE calling set") — `sig.get()` above still points at the OLD `str_buf`, so mutating it
    // in place before the compare would make every write read as a no-op (the aliasing bug this avoids).
    var new_buf: std.ArrayListUnmanaged(u8) = .{};
    new_buf.appendSlice(node.tree.galloc, bytes) catch return PRISM_ERR_OOM;
    var old_buf = node.str_buf;
    node.str_buf = new_buf;
    sig.set(node.str_buf.items); // definitely different content ⇒ notifies subscribers
    old_buf.deinit(node.tree.galloc);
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
export fn prism_signal_bool_new(t: ?*PrismTree, v: u8) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(SignalNode) catch return null;
    node.* = .{ .kind = .bool, .tree = tree, .body = .{ .bool = prism.Signal(bool).init(v != 0) } };
    tree.signal_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_signal_bool_set(s: ?*PrismSignal, v: u8) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .bool) return PRISM_ERR_KIND;
    node.body.bool.set(v != 0);
    return PRISM_OK;
}
export fn prism_signal_bool_get(s: ?*PrismSignal, out_v: ?*u8) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .bool) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = @intFromBool(node.body.bool.get());
    return PRISM_OK;
}
export fn prism_signal_i32_new(t: ?*PrismTree, v: i32) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(SignalNode) catch return null;
    node.* = .{ .kind = .i32, .tree = tree, .body = .{ .i32 = prism.Signal(i32).init(v) } };
    tree.signal_list.append(tree.galloc, node) catch return null;
    return @ptrCast(node);
}
export fn prism_signal_i32_set(s: ?*PrismSignal, v: i32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .i32) return PRISM_ERR_KIND;
    node.body.i32.set(v);
    return PRISM_OK;
}
export fn prism_signal_i32_get(s: ?*PrismSignal, out_v: ?*i32) callconv(.c) i32 {
    const node = signalOf(s) orelse return PRISM_ERR_NULL;
    if (node.kind != .i32) return PRISM_ERR_KIND;
    const out = out_v orelse return PRISM_ERR_NULL;
    out.* = node.body.i32.get();
    return PRISM_OK;
}
export fn prism_signal_f32_new(t: ?*PrismTree, v: f32) callconv(.c) ?*PrismSignal {
    const tree = treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(SignalNode) catch return null;
    node.* = .{ .kind = .f32, .tree = tree, .body = .{ .f32 = prism.Signal(f32).init(v) } };
    tree.signal_list.append(tree.galloc, node) catch return null;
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
    if (w == 0 or h == 0) return PRISM_ERR_ARG;
    const needs_alloc = tree.surface == null or tree.surface.?.w != w or tree.surface.?.h != h;
    if (needs_alloc) {
        if (tree.surface) |*s| s.deinit(tree.galloc);
        tree.surface = prism.Surface.init(tree.galloc, w, h) catch return PRISM_ERR_OOM;
    }
    tree.scheduler = prism.Scheduler.init(node.control());
    tree.scheduler.?.invalidateAll(); // force a full measure/arrange/render regardless of dirty state
    tree.area = .{ .x = 0, .y = 0, .w = w, .h = h };
    _ = tree.scheduler.?.frame(&tree.surface.?, tree.area); // clears the surface, then renders
    return PRISM_OK;
}
export fn prism_tree_frame(t: ?*PrismTree) callconv(.c) i32 {
    const tree = treeOf(t) orelse return PRISM_ERR_NULL;
    if (tree.scheduler == null or tree.surface == null) return PRISM_ERR_STATE;
    _ = tree.scheduler.?.frame(&tree.surface.?, tree.area);
    return PRISM_OK;
}
/// Write one byte of row output, counting the TOTAL needed length regardless of whether it fit —
/// the `PRISM_ERR_TOO_SMALL` contract (`*out_len` = bytes needed even when `cap` was too small).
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
            return PRISM_ERR_ARG;
        };
        items[i] = node.control();
    }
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
    _ = tree;
    const node = nodeOf(root) orelse return PRISM_ERR_NULL;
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
    if (tree.running) return PRISM_ERR_STATE;

    const tag = checkedEnum(RunModeTag, opts.mode) orelse return PRISM_ERR_ARG;
    const mode: prism_app.Mode = switch (tag) {
        .terminal => .terminal,
        .native => .native,
        .window, .semantic => return PRISM_ERR_UNSUPPORTED,
    };
    if (mode == .native and (opts.width == 0 or opts.height == 0)) return PRISM_ERR_ARG;
    if (opts.title_len > 0 and opts.title_ptr == null) return PRISM_ERR_NULL;
    const title: []const u8 = if (opts.title_len > 0) opts.title_ptr.?[0..opts.title_len] else &.{};

    tree.run_on_tick = opts.on_tick;
    tree.run_tick_user = opts.tick_user;
    tree.running = true;
    defer tree.running = false;

    prism_app.runRoot(tree.galloc, node.control(), .{
        .mode = mode,
        .width = opts.width,
        .height = opts.height,
        .title = title,
        .focus_items = tree.focus_items,
        .on_tick = if (opts.on_tick != null) tickTrampoline else null,
        .tick_ctx = tree,
    }) catch return PRISM_ERR_IO;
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
/// Concatenate every row `[0, h)` (space-trimmed per row is NOT done — callers substring-match, so
/// trailing padding is harmless) into one buffer for a substring assertion, sidestepping exact-row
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
    try testing.expectEqual(PRISM_OK, prism_tree_frame(t));
    try testing.expect(rowsContain(t, 4, "clicked"));
    try testing.expect(!rowsContain(t, 4, "before"));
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

test "cabi: a wrong-kind handle returns PRISM_ERR_KIND" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const btn = prism_button_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, prism_textblock_set_text(btn, "y", 1));

    const tb = prism_textblock_new(t, "", 0).?;
    const bsig = prism_signal_bool_new(t, 0).?;
    try testing.expectEqual(PRISM_ERR_KIND, prism_textblock_bind_text(tb, bsig));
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
    try testing.expectEqual(PRISM_OK, prism_checkbox_set(cb, 0)); // already false ⇒ no-op
    try testing.expectEqual(@as(u32, 0), g_change_hits);
    try testing.expectEqual(PRISM_OK, prism_checkbox_set(cb, 1)); // a real change
    try testing.expectEqual(@as(u32, 1), g_change_hits);

    var out: u8 = 0;
    try testing.expectEqual(PRISM_OK, prism_checkbox_get(cb, &out));
    try testing.expectEqual(@as(u8, 1), out);
}

test "cabi: stackpanel_new refuses a child already parented (returns NULL)" {
    var tree = newTestTree();
    defer tree.deinit();
    const t = asTreePtr(&tree);
    const tb = prism_textblock_new(t, "x", 1).?;
    var kids1 = [_]?*PrismControl{tb};
    const p1 = prism_stackpanel_new(t, 0, &kids1, 1);
    try testing.expect(p1 != null);

    var kids2 = [_]?*PrismControl{tb}; // already parented under p1
    const p2 = prism_stackpanel_new(t, 0, &kids2, 1);
    try testing.expect(p2 == null);
}
