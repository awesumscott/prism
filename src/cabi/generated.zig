//! GENERATED — do not hand-edit. Produced by `tools/gen-cabi.zig` from `src/cabi/spec.zig`
//! (c-abi.md §12). `zig build cabi-check` fails the build if this file drifts from a fresh run.

const std = @import("std");
const prism = @import("prism");
const cabi = @import("cabi.zig");

// ── descriptor mirrors (items_struct / items_track, c-abi.md §12) ──
pub const PrismPropertyRow = extern struct {
    name_ptr: ?[*]const u8,
    name_len: usize,
    value_ptr: ?[*]const u8,
    value_len: usize,
};

pub const PrismRichTextRun = extern struct {
    text_ptr: ?[*]const u8,
    text_len: usize,
    fg: u8,
    bg: u8,
};

pub const PrismTabPage = extern struct {
    title_ptr: ?[*]const u8,
    title_len: usize,
    content: ?*cabi.PrismControl,
};

pub const PrismGridTrack = extern struct {
    kind: u8,
    v: u16,
};

pub const PrismGridPos = extern struct {
    row: u16,
    col: u16,
};

pub const PrismSectionDesc = extern struct {
    title_ptr: ?[*]const u8,
    title_len: usize,
    content: ?*cabi.PrismControl,
};

pub const PrismTreeNodeDesc = extern struct {
    label_ptr: ?[*]const u8,
    label_len: usize,
    depth: u8,
    expanded: u8,
};

pub const PrismTableColumnDesc = extern struct {
    title_ptr: ?[*]const u8,
    title_len: usize,
    width: u16,
};

pub const PrismCellButtonDesc = extern struct {
    row: u32,
    col: u32,
    label_ptr: ?[*]const u8,
    label_len: usize,
    cap: u16,
    invoke_caps_ptr: ?[*]const u16,
    invoke_caps_len: usize,
};

pub const PrismSegmentDesc = extern struct {
    label_ptr: ?[*]const u8,
    label_len: usize,
    cap: u16,
};

pub const PrismMenuItemDesc = extern struct {
    label_ptr: ?[*]const u8,
    label_len: usize,
    cap: u16,
    is_separator: u8,
    depth: u8,
    id_ptr: ?[*]const u8,
    id_len: usize,
};

const Kind = enum {
    textblock,
    button,
    checkbox,
    stackpanel,
    border,
    avatar,
    spinner,
    progressbar,
    slider,
    scrollbar,
    stepper,
    calendar,
    groupbox,
    mount,
    canvas,
    splitview,
    windowleaf,
    tag,
    separator,
    badge,
    tooltip,
    numericupdown,
    pagination,
    datepicker,
    card,
    expander,
    popup,
    dockpanel,
    uniformgrid,
    wrappanel,
    rebar,
    toolbar,
    tilebox,
    image,
    timepicker,
    colorpicker,
    combobox,
    completionpopup,
    statusbar,
    propertygrid,
    richtext,
    tabcontrol,
    grid,
    textinput,
    textarea,
    console,
    repl,
    radiobutton,
    remotepane,
    scrollviewer,
    accordion,
    treeview,
    list,
    tableview,
    breadcrumb,
    contextmenu,
};

pub const Node = struct {
    kind: Kind,
    tree: *cabi.Tree,
    user: ?*anyopaque = null,
    parented: bool = false,
    n_actions: u8 = 0,
    builtin_count: u8 = 0,
    actions: [cabi.PRISM_MAX_ACTIONS]prism.Action = undefined,
    cbs: [cabi.PRISM_MAX_ACTIONS]?cabi.PrismActionFn = .{ null, null, null, null },
    bool_cb: ?cabi.PrismBoolFn = null,
    u32_cb: ?cabi.PrismU32Fn = null,
    f32_cb: ?cabi.PrismF32Fn = null,
    u8u8_cb: ?cabi.PrismU8U8Fn = null,
    u8enum_cb: ?cabi.PrismU8EnumFn = null,
    str_cb: ?cabi.PrismStrFn = null,
    str_submit_cb: ?cabi.PrismStrFn = null,
    void_cb: ?cabi.PrismActionFn = null,
    idx_cb: ?cabi.PrismIndexFn = null,
    idx_str_cb: ?cabi.PrismIndexStrFn = null,
    // New in ABI major 4 (01M28J533): TableView's control-column cell buttons. ONE callback per
    // CONTROL (the `idx_cb` pattern), but the interactive unit is addressed by (row, col) rather
    // than by a single index -- each cell's own `cabi.CellCtx` carries that pair and
    // `cabi.cellButtonTrampoline` forwards it here.
    cell_cb: ?cabi.PrismCellFn = null,
    // New in ABI minor 7 (01M8XMBKFP): TableView's context hook (`prism_tableview_on_context`); the
    // library's `on_context` is `cabi.tableContextTrampoline`, which reads this slot at fire time.
    row_context_cb: ?cabi.PrismRowContextFn = null,
    eval_cb: ?cabi.PrismEvalFn = null,
    // N4 (01M1TAHM6C): a plain [PRISM_EVAL_OUT_CAP]u8 (4096 bytes) here sat on EVERY Node
    // regardless of kind -- only `.repl` ever uses it. An optional arena-allocated slice costs
    // the other 55 kinds one pointer + one length (16 bytes) instead of 4096; the repl ctor
    // (tools/frozen/repl.zig.txt) allocates it once, and `onEvalTrampoline` (cabi.zig) force-
    // unwraps it -- sound because `eval_cb` (and therefore this trampoline) is only ever
    // non-null on a `.repl` node.
    eval_out_buf: ?[]u8 = null,
    // New in ABI major 2 (01M28J4W2/01M28K4A8): Repl's popup seam. `strlist_cb`/`candidates_sink`
    // parallel `eval_cb`'s own pattern (a §4a PrismStrSink instead of an out-buffer);
    // `complete_cb` is a SEPARATE prism_eval_fn slot from `eval_cb` (on_complete vs on_eval are two
    // different hooks that happen to share one wire shape) so both can be wired simultaneously.
    strlist_cb: ?cabi.PrismStrListFn = null,
    candidates_sink: ?*cabi.StrSinkNode = null,
    complete_cb: ?cabi.PrismEvalFn = null,
    // A Repl-owned CompletionPopup Node (allocated once, on the first prism_repl_on_candidates
    // registration) -- `popup_node` on the .repl node points AT it; `repl_owned_popup` on the
    // .completionpopup node itself so prism_completionpopup_on_accept can refuse a caller trying
    // to steal its accept hook (the seam owns it -- c-abi.md §9b).
    popup_node: ?*Node = null,
    repl_owned_popup: bool = false,
    // New in ABI major 2 (01M28J4MT): ContextMenu's submenu cascade. One child Node per branch
    // row in THIS level's own `items` (local index, lazily allocated on first open, reused on every
    // re-open -- c-abi.md §9b); `cm_is_cascade_child` marks a Node this file allocated as a child
    // (never returned from prism_contextmenu_new), so prism_contextmenu_open/on_invoke can refuse
    // it (PRISM_ERR_STATE) the way the doc requires.
    cm_children: []?*Node = &.{},
    cm_is_cascade_child: bool = false,
    str_buf: std.ArrayList(u8) = .empty,
    name_buf: std.ArrayList(u8) = .empty,
    id_buf: std.ArrayList(u8) = .empty,
    invoke_caps_buf: std.ArrayList(u16) = .empty,
    body: union(Kind) {
        textblock: prism.TextBlock,
        button: prism.Button,
        checkbox: prism.Checkbox,
        stackpanel: prism.StackPanel,
        border: prism.Border,
        avatar: prism.Avatar,
        spinner: prism.Spinner,
        progressbar: prism.ProgressBar,
        slider: prism.Slider,
        scrollbar: prism.ScrollBar,
        stepper: prism.Stepper,
        calendar: prism.Calendar,
        groupbox: prism.GroupBox,
        mount: prism.Mount,
        canvas: prism.Canvas,
        splitview: prism.SplitView,
        windowleaf: prism.WindowLeaf,
        tag: prism.Tag,
        separator: prism.Separator,
        badge: prism.Badge,
        tooltip: prism.Tooltip,
        numericupdown: prism.NumericUpDown,
        pagination: prism.Pagination,
        datepicker: prism.DatePicker,
        card: prism.Card,
        expander: prism.Expander,
        popup: prism.Popup,
        dockpanel: prism.DockPanel,
        uniformgrid: prism.UniformGrid,
        wrappanel: prism.WrapPanel,
        rebar: prism.Rebar,
        toolbar: prism.ToolBar,
        tilebox: prism.TileBox,
        image: prism.Image,
        timepicker: prism.TimePicker,
        colorpicker: prism.ColorPicker,
        combobox: prism.ComboBox,
        completionpopup: prism.CompletionPopup,
        statusbar: prism.StatusBar,
        propertygrid: prism.PropertyGrid,
        richtext: prism.RichText,
        tabcontrol: prism.TabControl,
        grid: prism.Grid,
        textinput: prism.TextInputTyped(256),
        textarea: prism.TextAreaTyped(16, 128),
        console: prism.ConsoleTyped(64, 256, 256),
        repl: prism.ReplTyped(64, 256, 256, 50, 256),
        radiobutton: prism.RadioButton,
        remotepane: prism.RemotePane,
        scrollviewer: prism.ScrollViewer,
        accordion: prism.Accordion,
        treeview: prism.TreeView,
        list: prism.List,
        tableview: prism.TableView,
        breadcrumb: prism.Breadcrumb,
        contextmenu: prism.ContextMenu,
    },

    /// Switches on `body` ITSELF, not on the parallel `kind` field, and takes the payload by
    /// POINTER. Both halves are load-bearing (01M2EYVG6):
    ///
    /// `switch (self.kind)` left Zig no proof of `body`'s active tag, so every `self.body.<f>`
    /// arm was an UNPROVEN tagged-union field access. Debug lowers that to a safety check that
    /// loads the WHOLE union by value to read its tag -- a 31 KB memcpy into a per-arm stack
    /// slot, once for each of the arms, for a 1.68 MB stack frame on a function that returns a
    /// pointer. It blew .NET's 1.5 MB main thread at the first control constructor on Windows
    /// (the C# binding's very first call), while Linux's 8 MB stack hid it entirely.
    ///
    /// Switching on the union makes the tag the switch's own premise, so no check and no copy is
    /// emitted; `inline else` monomorphizes one arm per member, and `|*payload|` keeps it a
    /// pointer into `self.body` rather than a copy of it. Every member is a prism control and
    /// every prism control embeds `control: Control`, which is what makes one arm cover all.
    pub fn control(self: *Node) *prism.Control {
        return switch (self.body) {
            inline else => |*payload| &payload.control,
        };
    }

    /// This node's body AS `k`, or null when it is some other kind — the KIND GUARD AND THE
    /// NARROWING AS ONE ACT, which is the point (01M2F31M8). The shape every typed export used
    /// to open with was:
    ///
    ///     if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    ///     ... node.body.repl ...          // and again, and again
    ///
    /// That guard tests the PARALLEL `kind` field, so it proves nothing to the compiler about
    /// `body`'s active tag: every `node.body.repl` after it is an UNPROVEN tagged-union field
    /// access, which Debug lowers to a safety check that copies the WHOLE union (31 KB) into a
    /// fresh stack slot to read one tag byte. N accesses, N copies —
    /// `prism_repl_on_candidates` reached 267,920 bytes of frame from eight of them, and the
    /// same pattern at 56 arms gave `control()` a 1.68 MB frame that blew .NET's main thread
    /// (01M2EYVG6).
    ///
    /// Switching on `body` makes the tag the switch's own premise: one proven access here, a
    /// plain pointer out, and no copy at any call site however many times it dereferences.
    /// Returning an OPTIONAL rather than taking the guard's error code keeps this module free
    /// of the ABI's status values — the caller still writes its own `orelse return`.
    pub fn bodyOf(self: *Node, comptime k: Kind) ?*@FieldType(@FieldType(Node, "body"), @tagName(k)) {
        return switch (self.body) {
            k => |*payload| payload,
            else => null,
        };
    }
};

pub export fn prism_control_set_invoke_caps(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    // BUG-3 (01M1TAHM6C): Tag.onKeystroke gates its close action on `self.invoke_caps.has(cap)` exactly
    // like Button/Checkbox/RadioButton do, but this export used to reject `.tag` with
    // PRISM_ERR_KIND -- a closable Tag with a non-PUBLIC cap could be invoked from the agent path
    // (prism_control_invoke, which presents its own caps directly) but never from Enter/Space,
    // because there was no way to grant its keyboard path the cap it needed. TableView also
    // carries an `invoke_caps` field (table_view.zig CellButton) but it is PER-CELL -- one
    // embedded Button per data row, each seeded from its own CellButton.invoke_caps at
    // construction -- so there is no single control-level field for this export to write, and
    // `.tableview` stays PRISM_ERR_KIND here rather than silently doing nothing or picking one
    // cell arbitrarily. Each cell declares its OWN set in `PrismCellButtonDesc.invoke_caps`
    // (01M28J533, c-abi.md §4b) -- the per-cell surface this comment used to call unbuilt.
    // A ContextMenu's are the caps its keyboard path presents (Enter on a row, Right into a branch)
    // while it owns the keyboard as the topmost overlay entry; its cascade children copy them at
    // every open (contextmenu.zig.txt, 01M28T85G).
    if (node.kind != .button and node.kind != .checkbox and node.kind != .radiobutton and node.kind != .tag and node.kind != .contextmenu) return cabi.PRISM_ERR_KIND;
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, cabi.sliceOfU16(caps, n)) catch return cabi.PRISM_ERR_OOM;
    const held = node.invoke_caps_buf.items;
    // Switch on `body`, NOT on the parallel `kind` field (01M2F31M8): switching on the union
    // makes the active tag the switch's OWN premise, so each arm's pointer capture is proven and
    // costs nothing. The `node.kind` form this replaced produced five UNPROVEN accesses, each
    // lowered in Debug to a whole-union (31 KB) stack copy just to read a tag byte. The kind
    // guard above keeps its place: it owns the ERROR CODE and must run before the allocation.
    switch (node.body) {
        .button => |*p| p.invoke_caps = .{ .held = held },
        .checkbox => |*p| p.invoke_caps = .{ .held = held },
        .radiobutton => |*p| p.invoke_caps = .{ .held = held },
        .tag => |*p| p.invoke_caps = .{ .held = held },
        .contextmenu => |*p| p.invoke_caps = .{ .held = held },
        else => unreachable,
    }
    return cabi.PRISM_OK;
}

// ── TextBlock ───────────────────────────────────────────────────────────────────────────────────────
pub export fn prism_textblock_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .textblock, .tree = tree, .body = undefined };
    node.body = .{ .textblock = prism.TextBlock.init(label) };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_textblock_set_text(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    // R5 (cabi review 01M1SQ5S3P): a bound TextBlock's displayed text is the SIGNAL's value
    // (get_text reads through it) — a raw set_text here would silently write somewhere nobody reads,
    // which is worse than an error. Unbind first, or set through the signal.
    if (b.text_sig != null) return cabi.PRISM_ERR_STATE;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len)) catch return cabi.PRISM_ERR_OOM;
    var tb = b;
    tb.text = node.str_buf.items;
    tb.control.invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    const tb = b;
    const txt: []const u8 = if (tb.text_sig) |sg| sg.get() else tb.text;
    // 01M1TT636 (ABI minor 6): apply the uniform (NULL, 0) empty-OUT-string rule here too -- textblock
    // was the sole historical exception (header_preamble.h.txt used to carve it out explicitly), left
    // over from slice 1 predating the rule. An exception every binding must special-case is worse than a
    // documented minor-version behavior change, and the C# wrapper already branches on `len == 0` before
    // ever touching `ptr` (TextBlock.Text's getter), so this is safe within 1.x.
    op.* = if (txt.len > 0) txt.ptr else null;
    ol.* = txt.len;
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_bind_text(c: ?*cabi.PrismControl, str_sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(str_sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    var tb = b;
    const ctrl = &tb.control;
    // Try the NEW signal FIRST — if it's already at PRISM_MAX_SUBS, nothing about the old binding is
    // touched (c-abi.md §6: PRISM_ERR_FULL at PRISM_MAX_SUBS).
    if (!sn.body.str.trySubscribe(ctrl, .measure)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): `trySubscribe` is IDEMPOTENT (returns true WITHOUT adding a second entry when
    // already subscribed) — re-binding the SAME signal a control is already bound to must NOT unsubscribe
    // it (old == new here), or the control is left PRISM_OK but with a dead binding (subscribed to
    // nothing).
    if (tb.text_sig) |old| {
        if (old != &sn.body.str) old.unsubscribe(ctrl);
    }
    tb.text_sig = &sn.body.str;
    // BUG-3 (cabi review 01M1SQ5S3P): the C ABI's bind bypasses the control's own `bindX` (which would
    // call `bindOptional` → `subscribe`, an ASSERT-based path this layer can't use — c-abi.md §6), so it
    // must invalidate by hand at the SAME level a real `bindX` would. Without this, a bind issued AFTER
    // the first `prism_tree_layout` rendered stale text until an unrelated change happened to mark the
    // tree dirty (Scheduler short-circuits a clean tree).
    ctrl.invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_unbind_text(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.measure); // BUG-3 — see bind_text's comment
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    b.fg = col;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

pub export fn prism_textblock_set_wrap(c: ?*cabi.PrismControl, on: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    b.setWrap(on != 0); // invalidates measure on a change (the height depends on the width)
    return cabi.PRISM_OK;
}
// ── Button ──────────────────────────────────────────────────────────────────────────────────────────
pub export fn prism_button_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .button, .tree = tree, .body = undefined };
    // `Button.init` takes the actions slice at init: start empty, re-point on add_action/on_click — the
    // slice must point INTO the node (stable arena address).
    node.body = .{ .button = prism.Button.init(label, node.actions[0..0]) };
    cabi.seedBuiltins(node); // no-op for Button (no built-ins), kept uniform across every constructor
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_button_on_click(c: ?*cabi.PrismControl, fn_: ?cabi.PrismActionFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.button) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    return cabi.addAction(node, @backingInt(prism.Verb.invoke), cabi.PRISM_CAP_PUBLIC, fn_);
}

// ── Checkbox ────────────────────────────────────────────────────────────────────────────────────────
pub export fn prism_checkbox_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, checked: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .checkbox, .tree = tree, .body = undefined };
    node.body = .{ .checkbox = prism.Checkbox.init(label, checked != 0) };
    cabi.seedBuiltins(node); // Checkbox is BORN with a `.toggle` → toggleHandler built-in
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_checkbox_set_checked(c: ?*cabi.PrismControl, checked: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.checkbox) orelse return cabi.PRISM_ERR_KIND;
    b.set(checked != 0);
    return cabi.PRISM_OK;
}
pub export fn prism_checkbox_get_checked(c: ?*cabi.PrismControl, out_checked: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.checkbox) orelse return cabi.PRISM_ERR_KIND;
    const out = out_checked orelse return cabi.PRISM_ERR_NULL;
    out.* = @intFromBool(b.checked);
    return cabi.PRISM_OK;
}
pub export fn prism_checkbox_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismBoolFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.checkbox) orelse return cabi.PRISM_ERR_KIND;
    node.bool_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onChangeTrampoline else null;
    return cabi.PRISM_OK;
}

pub export fn prism_stackpanel_new(t: ?*cabi.PrismTree, orientation: u8, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const orient = cabi.checkedEnum(prism.Orientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .stackpanel, .tree = tree, .body = undefined };
    var sp = prism.StackPanel.init(kids);
    sp.orientation = orient;
    node.body = .{ .stackpanel = sp };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_border_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const child_ctrl = cabi.parentOneChild(tree, child_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .border, .tree = tree, .body = undefined };
    node.body = .{ .border = prism.Border.init(child_ctrl) };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_border_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.border) orelse return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    b.fg = col;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

// ── avatar ──
pub export fn prism_avatar_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const initials = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .avatar, .tree = tree, .body = .{ .avatar = prism.Avatar.init(initials) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── spinner ──
pub export fn prism_spinner_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .spinner, .tree = tree, .body = .{ .spinner = prism.Spinner.init() } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── progressbar ──
pub export fn prism_progressbar_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const name = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .progressbar, .tree = tree, .body = .{ .progressbar = prism.ProgressBar.init(name) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_progressbar_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.progressbar) orelse return cabi.PRISM_ERR_KIND;
    if (b.value_sig != null) return cabi.PRISM_ERR_STATE;
    b.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_progressbar_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.progressbar) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.value_sig) |old| {
        if (old != &sn.body.f32) old.unsubscribe(ctrl);
    }
    ctrl_holder.value_sig = &sn.body.f32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_progressbar_unbind_value(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.progressbar) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

// ── slider ──
pub export fn prism_slider_new(t: ?*cabi.PrismTree, min: f32, max: f32, step: f32, value: f32) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .slider, .tree = tree, .body = .{ .slider = prism.Slider.init(min, max, step, value) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_slider_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.slider) orelse return cabi.PRISM_ERR_KIND;
    if (b.value_sig != null) return cabi.PRISM_ERR_STATE;
    b.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_slider_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.slider) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.value_sig) |old| {
        if (old != &sn.body.f32) old.unsubscribe(ctrl);
    }
    ctrl_holder.value_sig = &sn.body.f32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_slider_unbind_value(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.slider) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_slider_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismF32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.slider) orelse return cabi.PRISM_ERR_KIND;
    node.f32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onF32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── scrollbar ──
pub export fn prism_scrollbar_new(t: ?*cabi.PrismTree, orientation: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const orientation_v = cabi.checkedEnum(prism.ScrollBarOrientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .scrollbar, .tree = tree, .body = .{ .scrollbar = prism.ScrollBar.init(orientation_v) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_scrollbar_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollbar) orelse return cabi.PRISM_ERR_KIND;
    if (b.value_sig != null) return cabi.PRISM_ERR_STATE;
    b.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollbar_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollbar) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.value_sig) |old| {
        if (old != &sn.body.f32) old.unsubscribe(ctrl);
    }
    ctrl_holder.value_sig = &sn.body.f32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollbar_unbind_value(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollbar) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollbar_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismF32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollbar) orelse return cabi.PRISM_ERR_KIND;
    node.f32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onF32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── stepper ──
pub export fn prism_stepper_new(t: ?*cabi.PrismTree, step_count: u32, current: u32) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .stepper, .tree = tree, .body = .{ .stepper = prism.Stepper.init(@as(usize, step_count), @as(usize, current)) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_stepper_set_current(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.stepper) orelse return cabi.PRISM_ERR_KIND;
    if (b.step_sig != null) return cabi.PRISM_ERR_STATE;
    b.setCurrent(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_stepper_bind_step(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.stepper) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.step_sig) |old| {
        if (old != &sn.body.u32) old.unsubscribe(ctrl);
    }
    ctrl_holder.step_sig = &sn.body.u32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_stepper_unbind_step(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.stepper) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_stepper_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.stepper) orelse return cabi.PRISM_ERR_KIND;
    node.u32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── calendar ──
pub export fn prism_calendar_new(t: ?*cabi.PrismTree, year: u16, month: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .calendar, .tree = tree, .body = .{ .calendar = prism.Calendar.init(year, month) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_calendar_bind_day(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.calendar) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u8) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u8.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.day_sig) |old| {
        if (old != &sn.body.u8) old.unsubscribe(ctrl);
    }
    ctrl_holder.day_sig = &sn.body.u8;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_calendar_unbind_day(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.calendar) orelse return cabi.PRISM_ERR_KIND;
    b.unbindDay();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

// ── groupbox ──
pub export fn prism_groupbox_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, child_h) catch |err| {
        tree.last_error = switch (err) {
            error.Null => cabi.PRISM_ERR_NULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            else => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const title = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_c = cabi.parentOneChild(tree, child_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .groupbox, .tree = tree, .body = .{ .groupbox = prism.GroupBox.init(title, child_c) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── mount ──
pub export fn prism_mount_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    if (child_h) |_ch| {
        cabi.checkChildSeen(tree, &_seen0, _ch) catch |err| {
            tree.last_error = switch (err) {
                error.Null => cabi.PRISM_ERR_NULL,
                error.OutOfMemory => cabi.PRISM_ERR_OOM,
                else => cabi.PRISM_ERR_ARG,
            };
            return null;
        };
    }
    var child_c: ?*prism.Control = null;
    if (child_h) |ch| {
        child_c = cabi.parentOneChild(tree, ch) catch |err| {
            tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
            return null;
        };
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .mount, .tree = tree, .body = .{ .mount = prism.Mount.init(child_c) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_mount_set_child(c: ?*cabi.PrismControl, v: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.mount) orelse return cabi.PRISM_ERR_KIND;
    var new_ctrl: ?*prism.Control = null;
    if (v) |ch| {
        const child = cabi.nodeOf(ch) orelse return cabi.PRISM_ERR_NULL;
        if (child.tree != node.tree or child.parented) return cabi.PRISM_ERR_ARG;
        child.parented = true;
        new_ctrl = child.control();
    }
    if (b.child) |old_ctrl| {
        const old_node: *Node = @ptrCast(@alignCast(old_ctrl.ctx.?));
        old_node.parented = false;
    }
    b.set(new_ctrl);
    return cabi.PRISM_OK;
}

// ── canvas ──
pub export fn prism_canvas_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .canvas, .tree = tree, .body = .{ .canvas = prism.Canvas.init(children_kids) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── splitview ──
pub export fn prism_splitview_new(t: ?*cabi.PrismTree, first_h: ?*cabi.PrismControl, second_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, first_h) catch |err| {
        tree.last_error = switch (err) {
            error.Null => cabi.PRISM_ERR_NULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            else => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    cabi.checkChildSeen(tree, &_seen0, second_h) catch |err| {
        tree.last_error = switch (err) {
            error.Null => cabi.PRISM_ERR_NULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            else => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    const first_c = cabi.parentOneChild(tree, first_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const second_c = cabi.parentOneChild(tree, second_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .splitview, .tree = tree, .body = .{ .splitview = prism.SplitView.init(first_c, second_c) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_splitview_set_ratio(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.splitview) orelse return cabi.PRISM_ERR_KIND;
    b.setRatio(v);
    return cabi.PRISM_OK;
}

// ── windowleaf ──
pub export fn prism_windowleaf_new(t: ?*cabi.PrismTree, handle: u32, incarnation: u32) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .windowleaf, .tree = tree, .body = .{ .windowleaf = prism.WindowLeaf.init(handle, incarnation) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── tag ──
pub export fn prism_tag_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .tag, .tree = tree, .body = .{ .tag = prism.Tag.init(label) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── separator ──
pub export fn prism_separator_new(t: ?*cabi.PrismTree, orientation: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const orientation_v = cabi.checkedEnum(prism.Orientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .separator, .tree = tree, .body = .{ .separator = prism.Separator.initOriented(orientation_v) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── badge ──
pub export fn prism_badge_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const text = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .badge, .tree = tree, .body = .{ .badge = prism.Badge.init(text) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── tooltip ──
pub export fn prism_tooltip_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const text = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .tooltip, .tree = tree, .body = .{ .tooltip = prism.Tooltip.init(text) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── numericupdown ──
pub export fn prism_numericupdown_new(t: ?*cabi.PrismTree, min: f32, max: f32, step: f32, value: f32) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .numericupdown, .tree = tree, .body = .{ .numericupdown = prism.NumericUpDown.init(min, max, step, value) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_numericupdown_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.numericupdown) orelse return cabi.PRISM_ERR_KIND;
    if (b.value_sig != null) return cabi.PRISM_ERR_STATE;
    b.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_numericupdown_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.numericupdown) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.value_sig) |old| {
        if (old != &sn.body.f32) old.unsubscribe(ctrl);
    }
    ctrl_holder.value_sig = &sn.body.f32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_numericupdown_unbind_value(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.numericupdown) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_numericupdown_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismF32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.numericupdown) orelse return cabi.PRISM_ERR_KIND;
    node.f32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onF32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── pagination ──
pub export fn prism_pagination_new(t: ?*cabi.PrismTree, page_count: u32, current: u32) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .pagination, .tree = tree, .body = .{ .pagination = prism.Pagination.init(@as(usize, page_count), @as(usize, current)) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_pagination_set_page(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.pagination) orelse return cabi.PRISM_ERR_KIND;
    if (b.page_sig != null) return cabi.PRISM_ERR_STATE;
    b.setPage(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_pagination_bind_page(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.pagination) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.page_sig) |old| {
        if (old != &sn.body.u32) old.unsubscribe(ctrl);
    }
    ctrl_holder.page_sig = &sn.body.u32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_pagination_unbind_page(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.pagination) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_pagination_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.pagination) orelse return cabi.PRISM_ERR_KIND;
    node.u32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── datepicker ──
pub export fn prism_datepicker_new(t: ?*cabi.PrismTree, year: u16, month: u8, day: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .datepicker, .tree = tree, .body = .{ .datepicker = prism.DatePicker.init(year, month, day) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── card ──
pub export fn prism_card_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, child_h) catch |err| {
        tree.last_error = switch (err) {
            error.Null => cabi.PRISM_ERR_NULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            else => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const title = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_c = cabi.parentOneChild(tree, child_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .card, .tree = tree, .body = .{ .card = prism.Card.init(title, child_c) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── expander ──
pub export fn prism_expander_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, content_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, content_h) catch |err| {
        tree.last_error = switch (err) {
            error.Null => cabi.PRISM_ERR_NULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            else => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const title = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const content_c = cabi.parentOneChild(tree, content_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .expander, .tree = tree, .body = .{ .expander = prism.Expander.init(title, content_c) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── popup ──
pub export fn prism_popup_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, child_h) catch |err| {
        tree.last_error = switch (err) {
            error.Null => cabi.PRISM_ERR_NULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            else => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    const child_c = cabi.parentOneChild(tree, child_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .popup, .tree = tree, .body = .{ .popup = prism.Popup.init(child_c) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── dockpanel ──
pub export fn prism_dockpanel_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .dockpanel, .tree = tree, .body = .{ .dockpanel = prism.DockPanel.init(children_kids) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── uniformgrid ──
pub export fn prism_uniformgrid_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .uniformgrid, .tree = tree, .body = .{ .uniformgrid = prism.UniformGrid.init(children_kids) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── wrappanel ──
pub export fn prism_wrappanel_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .wrappanel, .tree = tree, .body = .{ .wrappanel = prism.WrapPanel.init(children_kids) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── rebar ──
pub export fn prism_rebar_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .rebar, .tree = tree, .body = .{ .rebar = prism.Rebar.init(children_kids) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── toolbar ──
pub export fn prism_toolbar_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .toolbar, .tree = tree, .body = .{ .toolbar = prism.ToolBar.init(children_kids) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── tilebox ──
pub export fn prism_tilebox_new(t: ?*cabi.PrismTree, orientation: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const orientation_v = cabi.checkedEnum(prism.TileOrientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .tilebox, .tree = tree, .body = .{ .tilebox = prism.TileBox.init(orientation_v) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── image ──
pub export fn prism_image_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const alt = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .image, .tree = tree, .body = .{ .image = prism.Image.init(alt) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── timepicker ──
pub export fn prism_timepicker_new(t: ?*cabi.PrismTree, hour: u8, minute: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .timepicker, .tree = tree, .body = .{ .timepicker = prism.TimePicker.init(hour, minute) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_timepicker_set_hour(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    if (b.hour_sig != null) return cabi.PRISM_ERR_STATE;
    b.setHour(v);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_set_minute(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    if (b.minute_sig != null) return cabi.PRISM_ERR_STATE;
    b.setMinute(v);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_bind_hour(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u8) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u8.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.hour_sig) |old| {
        if (old != &sn.body.u8) old.unsubscribe(ctrl);
    }
    ctrl_holder.hour_sig = &sn.body.u8;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_unbind_hour(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    b.unbindHour();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_bind_minute(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u8) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u8.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.minute_sig) |old| {
        if (old != &sn.body.u8) old.unsubscribe(ctrl);
    }
    ctrl_holder.minute_sig = &sn.body.u8;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_unbind_minute(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    b.unbindMinute();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU8U8Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    node.u8u8_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU8U8ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── colorpicker ──
pub export fn prism_colorpicker_new(t: ?*cabi.PrismTree, selected: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const selected_v = cabi.checkedEnum(prism.Color, selected) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .colorpicker, .tree = tree, .body = .{ .colorpicker = prism.ColorPicker.init(selected_v) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_colorpicker_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU8EnumFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.colorpicker) orelse return cabi.PRISM_ERR_KIND;
    node.u8enum_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU8EnumChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── combobox ──
pub export fn prism_combobox_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, items_ptrs: ?[*]const ?[*]const u8, items_lens: ?[*]const usize, items_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const name = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    if (items_n > 0 and (items_ptrs == null or items_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const items = cabi.copyStrArray(tree, items_ptrs, items_lens, items_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .combobox, .tree = tree, .body = .{ .combobox = prism.ComboBox.initNamed(name, items) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_combobox_set_index(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.combobox) orelse return cabi.PRISM_ERR_KIND;
    if (b.index_sig != null) return cabi.PRISM_ERR_STATE;
    b.setIndex(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_combobox_bind_index(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.combobox) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.index_sig) |old| {
        if (old != &sn.body.u32) old.unsubscribe(ctrl);
    }
    ctrl_holder.index_sig = &sn.body.u32;
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_combobox_unbind_index(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.combobox) orelse return cabi.PRISM_ERR_KIND;
    b.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_combobox_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.combobox) orelse return cabi.PRISM_ERR_KIND;
    node.u32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}

// ── completionpopup ──
pub export fn prism_completionpopup_new(t: ?*cabi.PrismTree, candidates_ptrs: ?[*]const ?[*]const u8, candidates_lens: ?[*]const usize, candidates_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (candidates_n > 0 and (candidates_ptrs == null or candidates_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const candidates = cabi.copyStrArray(tree, candidates_ptrs, candidates_lens, candidates_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .completionpopup, .tree = tree, .body = .{ .completionpopup = prism.CompletionPopup.init(candidates) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── statusbar ──
pub export fn prism_statusbar_new(t: ?*cabi.PrismTree, panes_ptrs: ?[*]const ?[*]const u8, panes_lens: ?[*]const usize, panes_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (panes_n > 0 and (panes_ptrs == null or panes_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const panes = cabi.copyStrArray(tree, panes_ptrs, panes_lens, panes_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .statusbar, .tree = tree, .body = .{ .statusbar = prism.StatusBar.init(panes) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── propertygrid ──
pub export fn prism_propertygrid_new(t: ?*cabi.PrismTree, rows_ptr: ?[*]const PrismPropertyRow, rows_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (rows_n > 0 and rows_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const rows = tree.arena.allocator().alloc(prism.PropertyRow, rows_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < rows_n) : (_i += 1) {
            const _d = rows_ptr.?[_i];
            rows[_i] = .{
                .name = cabi.copyToArena(tree, cabi.sliceOf(_d.name_ptr, _d.name_len)) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
                .value = cabi.copyToArena(tree, cabi.sliceOf(_d.value_ptr, _d.value_len)) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .propertygrid, .tree = tree, .body = .{ .propertygrid = prism.PropertyGrid.init(rows) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

// ── richtext ──
pub export fn prism_richtext_new(t: ?*cabi.PrismTree, runs_ptr: ?[*]const PrismRichTextRun, runs_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (runs_n > 0 and runs_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const runs = tree.arena.allocator().alloc(prism.RichTextRun, runs_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < runs_n) : (_i += 1) {
            const _d = runs_ptr.?[_i];
            runs[_i] = .{
                .text = cabi.copyToArena(tree, cabi.sliceOf(_d.text_ptr, _d.text_len)) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
                .fg = cabi.checkedEnum(prism.Color, _d.fg) orelse {
                    tree.last_error = cabi.PRISM_ERR_ARG;
                    return null;
                },
                .bg = cabi.checkedEnum(prism.Color, _d.bg) orelse {
                    tree.last_error = cabi.PRISM_ERR_ARG;
                    return null;
                },
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .richtext, .tree = tree, .body = .{ .richtext = prism.RichText.init(runs) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_richtext_set_wrap(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.richtext) orelse return cabi.PRISM_ERR_KIND;
    b.setWrap(v != 0);
    return cabi.PRISM_OK;
}

// ── tabcontrol ──
pub export fn prism_tabcontrol_new(t: ?*cabi.PrismTree, pages_ptr: ?[*]const PrismTabPage, pages_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    if (pages_n > 0 and pages_ptr != null) {
        var _i0: usize = 0;
        while (_i0 < pages_n) : (_i0 += 1) {
            const _d0 = pages_ptr.?[_i0];
            cabi.checkChildSeen(tree, &_seen0, _d0.content) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    if (pages_n > 0 and pages_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const pages = tree.arena.allocator().alloc(prism.TabPage, pages_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < pages_n) : (_i += 1) {
            const _d = pages_ptr.?[_i];
            pages[_i] = .{
                .title = cabi.copyToArena(tree, cabi.sliceOf(_d.title_ptr, _d.title_len)) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
                .content = cabi.parentOneChild(tree, _d.content) catch |err| {
                    tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
                    return null;
                },
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .tabcontrol, .tree = tree, .body = .{ .tabcontrol = prism.TabControl.init(pages) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_tabcontrol_set_selected(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tabcontrol) orelse return cabi.PRISM_ERR_KIND;
    if (b.selected_sig != null) return cabi.PRISM_ERR_STATE;
    b.selectTab(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_tabcontrol_bind_selected(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tabcontrol) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    const ctrl_holder = b;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .measure)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is IDEMPOTENT (true, no new entry, when already
    // subscribed) -- re-binding the SAME signal must not unsubscribe it (old == new here), or
    // the control ends up PRISM_OK with a dead binding (subscribed to nothing).
    if (ctrl_holder.selected_sig) |old| {
        if (old != &sn.body.u32) old.unsubscribe(ctrl);
    }
    ctrl_holder.selected_sig = &sn.body.u32;
    ctrl.invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_tabcontrol_unbind_selected(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tabcontrol) orelse return cabi.PRISM_ERR_KIND;
    b.unbindSelected();
    node.control().invalidate(.measure);
    return cabi.PRISM_OK;
}

// ── grid ──
pub export fn prism_grid_new(t: ?*cabi.PrismTree, cols_ptr: ?[*]const PrismGridTrack, cols_n: usize, rows_ptr: ?[*]const PrismGridTrack, rows_n: usize, children: ?[*]const ?*cabi.PrismControl, n: usize, placement_ptr: ?[*]const PrismGridPos, placement_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n);
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |err| {
                tree.last_error = switch (err) {
                    error.Null => cabi.PRISM_ERR_NULL,
                    error.OutOfMemory => cabi.PRISM_ERR_OOM,
                    else => cabi.PRISM_ERR_ARG,
                };
                return null;
            };
        }
    }
    if (placement_n != n) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    if (cols_n > 0 and cols_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (cols_n > prism.MAX_GRID_TRACKS) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const cols = tree.arena.allocator().alloc(prism.Track, cols_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < cols_n) : (_i += 1) {
            const _d = cols_ptr.?[_i];
            cols[_i] = cabi.trackFromDesc(_d.kind, _d.v) orelse {
                tree.last_error = cabi.PRISM_ERR_ARG;
                return null;
            };
        }
    }
    if (rows_n > 0 and rows_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (rows_n > prism.MAX_GRID_TRACKS) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const rows = tree.arena.allocator().alloc(prism.Track, rows_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < rows_n) : (_i += 1) {
            const _d = rows_ptr.?[_i];
            rows[_i] = cabi.trackFromDesc(_d.kind, _d.v) orelse {
                tree.last_error = cabi.PRISM_ERR_ARG;
                return null;
            };
        }
    }
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n)) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    } orelse {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    if (placement_n > 0 and placement_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const placement = tree.arena.allocator().alloc(prism.GridPos, placement_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < placement_n) : (_i += 1) {
            const _d = placement_ptr.?[_i];
            placement[_i] = .{
                .row = _d.row,
                .col = _d.col,
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .grid, .tree = tree, .body = .{ .grid = prism.Grid.init(cols, rows, children_kids, placement) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
// ── TextInput (class B, 01M1ST0DP) — TextInputTyped(256), the barrel default ──────────────────────────
pub export fn prism_textinput_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .textinput, .tree = tree, .body = .{ .textinput = prism.TextInput.init() } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_textinput_set_text(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // TextInput.setText silently CLAMPS an over-capacity write (an inline [256]u8 buffer) -- the c-abi
    // boundary prefers an explicit status over a silent truncation (c-abi.md §7), so the cap is checked
    // HERE, before the real setText ever runs.
    if (len > b.buf.len) return cabi.PRISM_ERR_ARG;
    b.setText(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    const txt = b.slice();
    // An empty result's ptr is NULL (header_preamble.h.txt's conventions block, 01M1T5HZV item 5 —
    // this used to return the buffer's base address even at len 0, the inconsistency that NIT fixed).
    op.* = if (txt.len > 0) txt.ptr else null;
    ol.* = txt.len;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    // OUTBOUND only: TextInput WRITES this signal on every edit (bindOutput is a plain pointer
    // assignment on the prism side) -- unlike an INBOUND bind there is no subscribe/PRISM_MAX_SUBS
    // involved, so no PRISM_ERR_FULL path exists here.
    b.bindOutput(&sn.body.str);
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    b.out_sig = null;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    node.str_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onStrChangeTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_on_submit(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    node.str_submit_cb = fn_;
    b.on_submit = if (fn_ != null) cabi.onStrSubmitTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_set_mask(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    b.mask = v != 0;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_set_multiline(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    b.multiline = v != 0;
    node.control().invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    b.fg = col;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
// ── TextArea (class B, 01M1ST0DP) — TextAreaTyped(16, 128), the barrel default ─────────────────────────
pub export fn prism_textarea_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .textarea, .tree = tree, .body = .{ .textarea = prism.TextArea.init() } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_textarea_set_text(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    const text = cabi.sliceOf(ptr, len);
    var ta = b;
    const line_cap = ta.lines[0].len;
    const max_lines = ta.lines.len;
    // Validate the WHOLE split fits before mutating anything -- a rejected set must leave the control
    // untouched, not partially replaced (TextArea has no atomic "replace all" of its own: `appendLine`,
    // the only PUBLIC entry point that can rebuild the document, mutates as it goes).
    {
        var n: usize = 0;
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |line| {
            if (line.len > line_cap) return cabi.PRISM_ERR_ARG;
            n += 1;
        }
        if (n > max_lines) return cabi.PRISM_ERR_ARG;
    }
    // Reset to the fresh-construction state, then replay through the PUBLIC `appendLine` -- `notifyChange`/
    // `splitLine`/etc. are file-private `fn`s in text_area.zig, invisible here; `appendLine` already does
    // exactly the right thing (fill the first empty line, then grow) and fires the SAME change plumbing
    // (invalidate + on_change + out_sig) a real edit would. Struct fields carry no cross-file visibility
    // in Zig (only `fn`/`pub fn` do), so writing them directly here is not a boundary violation.
    ta.num_lines = 1;
    ta.line_len[0] = 0;
    ta.caret_row = 0;
    ta.caret_col = 0;
    ta.next_seq = 0;
    ta.anchor_seq = null;
    var it2 = std.mem.splitScalar(u8, text, '\n');
    while (it2.next()) |line| ta.appendLine(line);
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    var ta = b;
    // Serialize into the control's OWN `sig_buf` (`\n`-joined -- the SAME format `notifyChange` already
    // computes there when an out_sig is bound; zero extra allocation, no Node-level scratch needed).
    // NARROWER borrow contract than TextBlock's get_text: this rebuilds `sig_buf` on EVERY call, so the
    // returned pointer is valid only until the NEXT `prism_textarea_get_text` call too, not just until
    // the next mutating one.
    var pos: usize = 0;
    for (0..ta.num_lines) |ri| {
        const line = ta.lineSlice(ri);
        const room = ta.sig_buf.len -| pos;
        const n = @min(line.len, room);
        @memcpy(ta.sig_buf[pos..][0..n], line[0..n]);
        pos += n;
        if (ri + 1 < ta.num_lines and pos < ta.sig_buf.len) {
            ta.sig_buf[pos] = '\n';
            pos += 1;
        }
    }
    ta.sig_len = pos;
    // An empty result's ptr is NULL (header_preamble.h.txt's conventions block, 01M1T5HZV item 5 —
    // this used to return sig_buf's base address even at pos 0, the inconsistency that NIT fixed).
    op.* = if (pos > 0) ta.sig_buf[0..].ptr else null;
    ol.* = pos;
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    b.bindOutput(&sn.body.str);
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    b.out_sig = null;
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismActionFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    // TextArea.on_change carries NO value (unlike TextInput's) -- it reuses the existing prism_action_fn
    // shape (control, user) via a dedicated generic void_cb slot, not the new prism_str_fn.
    node.void_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onVoidChangeTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_set_follow_tail(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    b.follow_tail = v != 0;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_set_read_only(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    b.read_only = v != 0;
    return cabi.PRISM_OK;
}
// ── Console (class B, 01M1ST0DP) — ConsoleTyped(64, 256, 256), the barrel default ─────────────────────
pub export fn prism_console_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .console, .tree = tree, .body = .{ .console = prism.Console.init() } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_console_append(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.append(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_console_appendline(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.appendLine(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_console_line_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(b.lineCount());
    return cabi.PRISM_OK;
}
pub export fn prism_console_get_line(c: ?*cabi.PrismControl, index: u32, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    if (index >= b.lineCount()) return cabi.PRISM_ERR_ARG;
    // Returns a slice DIRECTLY into the ring's own storage (no scratch copy, mirroring TextBlock's
    // get_text) -- valid until the ring evicts this slot (max_lines further appendLine/appendLine-via-
    // append-then-flush calls), a narrower but explicit staleness window than the tree-wide "next
    // non-get call" rule, inherent to a fixed-capacity ring.
    const line = b.lineSlice(@intCast(index));
    op.* = if (line.len > 0) line.ptr else null;
    ol.* = line.len;
    return cabi.PRISM_OK;
}
pub export fn prism_console_flush(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    // Commits whatever `append` has accumulated in the partial head line as a complete entry, WITHOUT
    // writing more text -- the only way to close a partial line from the C side (`appendline` itself
    // always flushes an EXISTING partial as its OWN line first, per Console.appendLine's own doc comment,
    // so it cannot be used to CONTINUE one).
    b.flushLine();
    return cabi.PRISM_OK;
}
pub export fn prism_console_scroll_up(c: ?*cabi.PrismControl, n: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    b.scrollUp(@intCast(n));
    return cabi.PRISM_OK;
}
pub export fn prism_console_scroll_down(c: ?*cabi.PrismControl, n: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    b.scrollDown(@intCast(n));
    return cabi.PRISM_OK;
}
pub export fn prism_console_set_prompt(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // The prompt is a `[]const u8` prism itself keeps around (read every render) -- copy into the tree's
    // general per-node buffer (str_buf; Console has no OTHER use for it) so it outlives the caller's
    // buffer, same convention as TextBlock.set_text.
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len)) catch return cabi.PRISM_ERR_OOM;
    b.prompt = node.str_buf.items;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_console_on_submit(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    node.str_submit_cb = fn_;
    b.on_submit = if (fn_ != null) cabi.onStrSubmitTrampoline else null;
    return cabi.PRISM_OK;
}
// ── Repl (class B, 01M1ST0DP) — ReplTyped(64, 256, 256, 50, 256), the barrel default ──────────────────
// `on_eval` (`?*const fn(*Control, cmd: []const u8, ctx) ?[]const u8`) landed 01M1SZMYSK via the
// `prism_eval_fn` out-buffer convention (cabi.zig's `PrismEvalFn`/`onEvalTrampoline` doc).
//
// The popup-completion seam (01M28J4W2, c-abi.md §9b) is now REPL-OWNED, not caller-supplied (Rejected:
// "a caller-supplied CompletionPopup" -- the Repl rewrites the popup's candidates/ctx/on_accept every Tab,
// so a caller's own registration on it would silently die). `prism_repl_on_candidates` allocates the
// `CompletionPopup` Node ONCE (on the first registration) and wires `repl.popup`/`repl.popup_layer` to it
// + `&tree.overlay` directly (the OverlayLayer C surface, 01M1TT62Z, that this seam was blocked on). The
// candidates themselves cross through the §4a `PrismStrSink` convention (`cabi.onCandidatesTrampoline`) --
// `CompletionPopup.candidates` borrows the sink's committed storage, which the core Repl only re-fires
// on Tab while the popup is CLOSED (repl.zig's onKeystroke), so it is never rewritten while borrowed.
//
// The suffix seam (`on_complete`, 01M28K4A8) reuses `prism_eval_fn`'s shape verbatim (one string bounded
// by a cap the callee sees) via its OWN Node scratch field (`complete_cb`), separate from `eval_cb` since
// on_eval and on_complete are two different hooks that only happen to share one wire shape.
pub export fn prism_repl_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .repl, .tree = tree, .body = .{ .repl = prism.Repl.init() } };
    // N4 (01M1TAHM6C): `eval_out_buf` moved from an unconditional per-Node field to a per-repl-instance
    // arena allocation -- only THIS kind ever uses it (onEvalTrampoline, cabi.zig).
    node.eval_out_buf = tree.arena.allocator().alloc(u8, cabi.PRISM_EVAL_OUT_CAP) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_repl_append(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.append(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_repl_appendline(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.appendLine(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_repl_line_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(b.lineCount());
    return cabi.PRISM_OK;
}
pub export fn prism_repl_set_prompt(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len)) catch return cabi.PRISM_ERR_OOM;
    b.setPrompt(node.str_buf.items);
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_repl_hist_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(b.histCount());
    return cabi.PRISM_OK;
}
pub export fn prism_repl_get_hist(c: ?*cabi.PrismControl, index: u32, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    if (index >= b.histCount()) return cabi.PRISM_ERR_ARG;
    const entry = b.histSlice(@intCast(index));
    op.* = if (entry.len > 0) entry.ptr else null;
    ol.* = entry.len;
    return cabi.PRISM_OK;
}
pub export fn prism_repl_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    b.bindOutput(&sn.body.str);
    return cabi.PRISM_OK;
}
pub export fn prism_repl_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    b.out_sig = null;
    return cabi.PRISM_OK;
}
pub export fn prism_repl_on_eval(c: ?*cabi.PrismControl, fn_: ?cabi.PrismEvalFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    node.eval_cb = fn_;
    b.on_eval = if (fn_ != null) cabi.onEvalTrampoline else null;
    return cabi.PRISM_OK;
}

/// Wire (non-NULL) or unwire (NULL) the popup-completion seam. Wiring allocates a Repl-owned
/// `CompletionPopup` Node + a `cabi.StrSinkNode` on FIRST registration only (both arena-owned, reused
/// forever after); unwiring closes an open popup (if any) and detaches the seam, leaving both allocated
/// for a later re-wire. The close is `Repl.closePopup` — a removal from `tree.overlay`, which is the
/// whole close because the popup's open-state IS its overlay membership (01M28TBWV): a re-wired Repl never
/// routes keys to a popup the unwire left behind (01M28T85G BUG 5). `PRISM_ERR_STATE` from inside this
/// Repl's own `on_candidates` callback (its sink is open): the Tab in flight still owns the seam it is
/// about to show its result in, so it can be neither torn down nor re-pointed under it (01M28T85G BUG 4).
pub export fn prism_repl_on_candidates(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrListFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    const tree = node.tree;
    if (node.candidates_sink) |sink| if (sink.open) return cabi.PRISM_ERR_STATE;
    if (fn_ != null) {
        if (node.candidates_sink == null) {
            const sink = tree.arena.allocator().create(cabi.StrSinkNode) catch return cabi.PRISM_ERR_OOM;
            sink.* = .{ .alloc = tree.galloc };
            node.candidates_sink = sink;
        }
        if (node.popup_node == null) {
            const popup = tree.arena.allocator().create(Node) catch return cabi.PRISM_ERR_OOM;
            // Born `parented` (c-abi.md §9b): the popup lives only in the overlay, so no layout
            // constructor may adopt it into the main tree (01M28T85G BUG 7).
            popup.* = .{ .kind = .completionpopup, .tree = tree, .body = .{ .completionpopup = prism.CompletionPopup.init(&.{}) }, .repl_owned_popup = true, .parented = true };
            cabi.seedBuiltins(popup);
            popup.control().ctx = popup;
            tree.node_list.append(tree.galloc, popup) catch return cabi.PRISM_ERR_OOM;
            node.popup_node = popup;
        }
        node.strlist_cb = fn_;
        b.on_candidates = cabi.onCandidatesTrampoline;
        b.popup = &node.popup_node.?.body.completionpopup;
        b.popup_layer = &tree.overlay;
    } else {
        b.closePopup(); // removal from the overlay = the whole close (see the doc above)
        node.strlist_cb = null;
        b.on_candidates = null;
        b.popup = null;
        b.popup_layer = null;
    }
    return cabi.PRISM_OK;
}

/// The Repl-owned popup's handle — adopt it once, before any generic `prism_tree_overlay_top`/`_hit_test`
/// can surface it (c-abi.md §9b). `PRISM_ERR_STATE` while `prism_repl_on_candidates` has never wired the
/// seam.
pub export fn prism_repl_popup(c: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const node = cabi.nodeOf(c) orelse return null;
    if (node.kind != .repl) {
        node.tree.last_error = cabi.PRISM_ERR_KIND;
        return null;
    }
    const popup = node.popup_node orelse {
        node.tree.last_error = cabi.PRISM_ERR_STATE;
        return null;
    };
    node.tree.last_error = cabi.PRISM_OK;
    return @ptrCast(popup);
}

/// The suffix-completion seam — reuses `prism_eval_fn`'s shape (c-abi.md §9b): one string bounded by a
/// cap the callee sees. A SEPARATE Node slot from `prism_repl_on_eval`'s (`complete_cb`, not `eval_cb`):
/// on_eval fires on submit, on_complete fires on Tab (when the popup seam is unwired) — two different
/// hooks that only happen to share one wire shape.
pub export fn prism_repl_on_complete(c: ?*cabi.PrismControl, fn_: ?cabi.PrismEvalFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    node.complete_cb = fn_;
    b.on_complete = if (fn_ != null) cabi.onCompleteTrampoline else null;
    return cabi.PRISM_OK;
}

/// Route one key through the control's OWN `on_keystroke` directly -- mirrors `prism_treeview_key`: a caller
/// (a C# test, a non-terminal host) drives Repl's key handling without building a focus ring. Through
/// the generic seams a FOCUSED Repl gets Tab too -- it `wants_tab`, so `FocusRing.handleKey` offers it
/// Tab before cycling focus (01M28T85G RISK 14), in `prism_tree_key` and `prism_tree_run` alike.
/// `key` is a keystroke in wire form (c-abi.md §9j); a value it refuses is PRISM_ERR_ARG.
pub export fn prism_repl_key(c: ?*cabi.PrismControl, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    const ks = prism.Keystroke.fromWire(key) orelse return cabi.PRISM_ERR_ARG;
    // Tab (popup seam) pushes/removes the Repl-owned popup through the core Zig OverlayLayer API
    // DIRECTLY (repl.zig's onKeystroke) -- no before/after compare needed: `OverlayLayer.push`/`remove` bump
    // the layer's own generation (01M28PCSY finding 5), so this is picked up automatically.
    const consumed = node.control().keystroke(ks);
    if (out_consumed) |o| o.* = @intFromBool(consumed);
    return cabi.PRISM_OK;
}
// ── RadioButton (class D, 01M1ST0E4) ────────────────────────────────────────────────────────────────
pub export fn prism_radiobutton_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, index: u32, group: ?*cabi.PrismSignal) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const sn = cabi.signalOf(group) orelse {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    };
    if (sn.kind != .u32) {
        tree.last_error = cabi.PRISM_ERR_KIND;
        return null;
    }
    // BUG-1 (01M1TAHM6C): the group signal is bound at CONSTRUCTION here, unlike every other control's
    // separate bind_<field> export -- the cross-tree check belongs in the ctor itself.
    if (sn.tree != tree) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .radiobutton, .tree = tree, .body = .{ .radiobutton = prism.RadioButton.init(label, @as(usize, index), &sn.body.u32) } };
    // The body was just WRITTEN, so its tag is known here; `bodyOf(...).?` re-states that as a proven
    // pointer so the accesses below cost nothing (01M2F31M8 -- an unproven `node.body.radiobutton` is a
    // whole-union stack copy per access in Debug).
    const b = node.bodyOf(.radiobutton).?;
    // Manual subscribe, NOT `RadioButton.bindGroup()` -- bindGroup calls the ASSERT-based
    // `Signal.subscribe` (spec.zig's Bind doc / c-abi.md §6: the C ABI must use the bool-returning
    // `trySubscribe`, never the assert-based path a real `bindX` calls, so a full signal is a status
    // code here, never a panic).
    if (!sn.body.u32.trySubscribe(&b.control, .visual)) {
        tree.last_error = cabi.PRISM_ERR_FULL;
        return null;
    }
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        sn.body.u32.unsubscribe(&b.control);
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_radiobutton_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.radiobutton) orelse return cabi.PRISM_ERR_KIND;
    // Reuses the existing usize-valued trampoline (Stepper/Pagination's shape) verbatim -- RadioButton's
    // own on_change is ALSO `fn(*Control, selected: usize, ctx) void`.
    node.u32_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_radiobutton_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.radiobutton) orelse return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    b.fg = col;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
// ── RemotePane (class D, 01M1ST0E4) ─────────────────────────────────────────────────────────────────
pub export fn prism_remotepane_new(t: ?*cabi.PrismTree, handle: u32, caps: ?[*]const u16, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (n > 0 and caps == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    // `RemotePane.init` takes `core.CapSet` (a `[]const u16` VALUE, held for the control's lifetime) --
    // copy into the tree's arena FIRST (construction-time, set-once, never mutated after -- the same
    // convention as a construction-time string/children array, not the mutable general-buffer path
    // `prism_control_set_invoke_caps` uses for a REPEATEDLY-settable cap set).
    const caps_copy = tree.arena.allocator().dupe(u16, cabi.sliceOfU16(caps, n)) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .remotepane, .tree = tree, .body = .{ .remotepane = prism.RemotePane.init(handle, .{ .held = caps_copy }) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_remotepane_set_projection(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.remotepane) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // `setProjection` reconstructs synchronously into the pane's OWN fixed `[MAX_NODES]ReconNode` buffer
    // (each ReconNode copies its own name/id/value into inline storage) -- `bytes` need not outlive the
    // call, so no tree-owned copy is needed here (unlike the ctor's caps, which the control keeps).
    b.setProjection(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_remotepane_is_truncated(c: ?*cabi.PrismControl, out_v: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.remotepane) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intFromBool(b.isTruncated());
    return cabi.PRISM_OK;
}
// ── ScrollViewer (class D, 01M1ST0E4) ───────────────────────────────────────────────────────────────
pub export fn prism_scrollviewer_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const child = cabi.parentOneChild(tree, child_h) catch |err| {
        tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    // ScrollViewer.init is INFALLIBLE (`fn init(alloc, child) ScrollViewer`, no `!`) -- the task
    // hypothesis of a `PRISM_ERR_OOM` ctor path was wrong; there is none. The allocator is the tree's
    // GENERAL allocator (`tree.galloc`), NOT the arena: `scratch` (the off-screen child-render Surface)
    // is grown/replaced across frames exactly like every other MUTABLE tree-owned buffer (c-abi.md §3),
    // and an arena bump-allocator would never reclaim a stale scratch on resize, ballooning per frame.
    node.* = .{ .kind = .scrollviewer, .tree = tree, .body = .{ .scrollviewer = prism.ScrollViewer.init(tree.galloc, child) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_scrollviewer_set_scroll(c: ?*cabi.PrismControl, x: u16, y: u16) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollviewer) orelse return cabi.PRISM_ERR_KIND;
    b.setScroll(x, y);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollviewer_ensure_visible(c: ?*cabi.PrismControl, y: u16, h: u16) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollviewer) orelse return cabi.PRISM_ERR_KIND;
    b.ensureVisible(y, h);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollviewer_set_show_scrollbar(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.scrollviewer) orelse return cabi.PRISM_ERR_KIND;
    b.show_scrollbar = v != 0;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
// ── Accordion (class C hand adapter, 01M1SZMYSK) — `[]Section` needs a MUTABLE, RETAINED arena copy:
// `Accordion.init` writes `header_ctrl`/`_accordion`/`_index` INTO the slice in place, which no existing
// ArgKind produces (`items_struct` already allocates via `.alloc()`, which IS mutable — the real gap was
// never immutability, it was Accordion's OWN back-pointer bug below). `sections`/`single_expand` (a real
// `bool`, not a wire `u8` any ArgKind converts) have no accurate mechanical rendering, so this is a hand
// adapter exactly like class B/D, reusing `items_struct`'s per-field conversion BY HAND (title: str,
// content: child) since Section's shape matches PropertyRow/TabPage's exactly.
//
// THE BACK-POINTER (session-rag findings 20260626080253/080458): `Accordion.init` returns by value, so the
// `sec._accordion` it stores points into its own dead frame once the value settles in `node.body.accordion`.
// The core re-seats it on every `children()` walk (01M28T85G), which covers everything after the first
// layout; the one re-point below covers a caller that drives a header verb (`prism_control_invoke`) or key
// before any layout has walked the tree.
//
// `PrismSectionDesc` is generated from spec.zig's `accordion` ctor row, never declared here (01M28HAJA).
pub export fn prism_accordion_new(t: ?*cabi.PrismTree, sections: ?[*]const PrismSectionDesc, sections_n: usize, single_expand: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (sections_n > 0 and sections == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    // Accordion's own `_children_buf`/`_children_len` are fixed at `prism.AccordionMaxSections * 2`
    // (accordion.zig) -- more sections than that would write out of bounds in `childrenFn`.
    if (sections_n > prism.AccordionMaxSections) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    // PASS 0 (BUG-E, 01M1T2JKAH; seen-set BUG-2, 01M1TAHM6C): validate every section's `content` handle
    // before any of them parents, AND reject the SAME handle appearing in two sections -- `checkChild`
    // alone doesn't catch that (neither occurrence is parented yet at PASS-0 time), so the commit loop
    // below used to strand the FIRST section's content parented forever when a SECOND section repeated
    // it (the same failure shape TabControl's mechanical items_struct pages had).
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    var i: usize = 0;
    while (i < sections_n) : (i += 1) {
        cabi.checkChildSeen(tree, &_seen0, sections.?[i].content) catch |err| {
            tree.last_error = switch (err) {
                error.Null => cabi.PRISM_ERR_NULL,
                error.OutOfMemory => cabi.PRISM_ERR_OOM,
                else => cabi.PRISM_ERR_ARG,
            };
            return null;
        };
    }
    const secs = tree.arena.allocator().alloc(prism.AccordionSection, sections_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    i = 0;
    while (i < sections_n) : (i += 1) {
        const d = sections.?[i];
        const title = cabi.copyToArena(tree, cabi.sliceOf(d.title_ptr, d.title_len)) catch {
            tree.last_error = cabi.PRISM_ERR_OOM;
            return null;
        };
        const content = cabi.parentOneChild(tree, d.content) catch |err| {
            tree.last_error = if (err == error.Null) cabi.PRISM_ERR_NULL else cabi.PRISM_ERR_ARG;
            return null;
        };
        secs[i] = .{ .title = title, .content = content };
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .accordion, .tree = tree, .body = .{ .accordion = prism.Accordion.init(secs, single_expand != 0) } };
    const b = node.bodyOf(.accordion).?; // just written above; a proven pointer (01M2F31M8)
    // See this file's header comment: seat every section's `_accordion` at the REAL, stable
    // `node.body.accordion` before any verb can reach a header.
    for (b.sections) |*sec| sec._accordion = b;
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

/// Toggle section `index` (expand<->collapse; `single_expand` collapses the others). Mirrors what
/// `headerOnKeystroke`/Enter-Space already does on the section's own header sub-control, addressed by index
/// instead (the section headers carry no `PrismControl` handle of their own to invoke through).
pub export fn prism_accordion_toggle(c: ?*cabi.PrismControl, index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.accordion) orelse return cabi.PRISM_ERR_KIND;
    if (index >= b.sections.len) return cabi.PRISM_ERR_ARG;
    b.toggle(@intCast(index));
    return cabi.PRISM_OK;
}

/// Read section `index`'s current `expanded` state.
pub export fn prism_accordion_expanded(c: ?*cabi.PrismControl, index: u32, out_v: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.accordion) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    if (index >= b.sections.len) return cabi.PRISM_ERR_ARG;
    out.* = @intFromBool(b.sections[index].expanded);
    return cabi.PRISM_OK;
}
// ── TreeView (class C hand adapter, 01M1SZMYSK) — `[]TreeNode` is RECURSIVE (a node's `children` is
// itself a `[]TreeNode`) and `init` takes an ALLOCATOR (`!TreeView`, like `List`/`TableView`); neither
// shape has an ArgKind rendering. The wire descriptor is the FLATTENED pre-order, depth-tagged forest
// (`PrismTreeNodeDesc`) -- the same shape the native `.tree` projection already uses (core.TreeNodeDesc)
// -- rebuilt here into the real recursive tree via `buildForest`'s standard depth-stack parse. A node's
// `has_children` is never sent: it is IMPLICIT in the depth sequence (a node is a branch iff the row
// after it is strictly deeper), matching `TreeNode.isBranch()`'s own `children.len != 0` contract exactly.
// `PrismTreeNodeDesc` is generated from spec.zig's `treeview` ctor row, never declared here (01M28HAJA).

/// Parse `descs[start.*..]` into a real `[]TreeNode` forest at `depth`, consuming every row equal to
/// `depth` as a SIBLING and recursing on a run of deeper rows as that sibling's children (the child
/// group's own level is whatever depth its FIRST row actually carries -- gracefully absorbs any depth
/// jump instead of validating a strict +1 step, so a malformed input still parses to a deterministic,
/// crash-free tree rather than failing the whole construction). Every label + the returned slice itself
/// is arena-copied, so the produced forest outlives the call exactly like every other construction-time
/// copy (`cabi.copyToArena`'s doc).
fn buildForest(tree: *cabi.Tree, descs: []const PrismTreeNodeDesc, start: *usize, depth: u8) std.mem.Allocator.Error![]prism.TreeNode {
    const a = tree.arena.allocator();
    var list: std.ArrayList(prism.TreeNode) = .empty;
    while (start.* < descs.len and descs[start.*].depth == depth) {
        const d = descs[start.*];
        start.* += 1;
        const label = try cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len));
        var children: []prism.TreeNode = &.{};
        if (start.* < descs.len and descs[start.*].depth > depth) {
            children = try buildForest(tree, descs, start, descs[start.*].depth);
        }
        try list.append(a, .{ .label = label, .children = children, .expanded = d.expanded != 0 });
    }
    return try list.toOwnedSlice(a);
}

pub export fn prism_treeview_new(t: ?*cabi.PrismTree, nodes: ?[*]const PrismTreeNodeDesc, nodes_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (nodes_n > 0 and nodes == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const descs = if (nodes) |p| p[0..nodes_n] else &[_]PrismTreeNodeDesc{};
    // 01M28K41M: align with the strict §3a rule every recursive descriptor shares (ContextMenu's cascade,
    // c-abi.md §9b, is the other consumer) -- `rows[0].depth == 0` and each row at most one deeper than
    // its predecessor -- checked in ONE pass up front rather than this parse's own former two-direction
    // laxness (a nonzero first-row depth taken as the root level; a child group allowed to jump more than
    // one level). A malformed sequence is now PRISM_ERR_ARG before `buildForest` ever runs, not just when
    // it happens to strand rows the old `start != descs.len` check could catch.
    if (!cabi.checkDepthSeq(PrismTreeNodeDesc, descs, "depth")) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    var start: usize = 0;
    const roots = buildForest(tree, descs, &start, 0) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    // R3 (01M1TAHM6C): belt-and-suspenders, now that checkDepthSeq's up-front pass already guarantees a
    // valid sequence is a well-formed pre-order forest by construction (c-abi.md §3a) -- `buildForest`
    // should always consume every row for such a sequence, so this should be unreachable, but it costs
    // nothing to keep as the real guard against a hole in that proof rather than trusting it unchecked.
    if (start != descs.len) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .treeview, .tree = tree, .body = .{ .treeview = prism.TreeView.init(tree.arena.allocator(), roots) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    } } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

/// Set the selection cursor to `row_index` (a visible-row index) — `TreeView.setCursor`'s own public
/// contract: a no-op on an out-of-range index (the native tree is the authority).
pub export fn prism_treeview_set_cursor(c: ?*cabi.PrismControl, row_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.treeview) orelse return cabi.PRISM_ERR_KIND;
    b.setCursor(@intCast(row_index));
    return cabi.PRISM_OK;
}

/// The number of currently-VISIBLE rows (collapsed subtrees pruned) — `tv.rows.len`.
pub export fn prism_treeview_row_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.treeview) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(b.rows.len);
    return cabi.PRISM_OK;
}

/// Route one key through the control's OWN `on_keystroke` directly (Up/Down move the cursor; Left/Right
/// collapse/expand or step to parent/first-child; Enter/Space toggle a branch) -- the same real
/// behavior `prism_tree_key`'s FocusRing would reach once focused, exposed per-control so a caller can
/// drive expand/collapse without first wiring `prism_tree_set_focus` (TreeView offers no INDEX-addressed
/// `setExpanded`, only a cursor-relative one, so this is the faithful mapping of what the control
/// actually offers).
/// `key` is a keystroke in wire form (c-abi.md §9j); a value it refuses is PRISM_ERR_ARG.
pub export fn prism_treeview_key(c: ?*cabi.PrismControl, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.treeview) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    const ks = prism.Keystroke.fromWire(key) orelse return cabi.PRISM_ERR_ARG;
    const consumed = node.control().keystroke(ks);
    if (out_consumed) |o| o.* = @intFromBool(consumed);
    return cabi.PRISM_OK;
}

/// Register TreeView's context hook (new in ABI minor 11, 01M93RDVZ). The library's `TreeView.on_context` is
/// `cabi.treeContextTrampoline`, installed here and cleared with a NULL `fn_`, so with no hook the request is not
/// taken and continues outward (the platform keeps its default). `row` is the VISIBLE row or `PRISM_ROW_NONE`.
pub export fn prism_treeview_on_context(c: ?*cabi.PrismControl, fn_: ?cabi.PrismRowContextFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.treeview) orelse return cabi.PRISM_ERR_KIND;
    node.row_context_cb = fn_;
    b.on_context = if (fn_ != null) cabi.treeContextTrampoline else null;
    return cabi.PRISM_OK;
}
// ── List (class C hand adapter, 01M1SZMYSK) — `init(alloc, items) !List` needs an ALLOCATOR (like
// TreeView/TableView), which no ArgKind expresses; `items` itself is a plain `items_str` shape (reused
// by hand here). `bindSelected`/`unbindSelected`/`setSelected` mirror the mechanical Bind/Setter
// vocabulary's OWN conventions (trySubscribe, the R5 bound-field guard, BUG-C's idempotent-rebind fix)
// closely enough to write by hand rather than widen ArgKind/SetterKind for a single allocator-needing
// consumer. `on_confirm`'s shape (`*Control, index: usize, ctx`) is exactly the new `PrismIndexFn`.
pub export fn prism_list_new(t: ?*cabi.PrismTree, items_ptrs: ?[*]const ?[*]const u8, items_lens: ?[*]const usize, items_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (items_n > 0 and (items_ptrs == null or items_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const items = cabi.copyStrArray(tree, items_ptrs, items_lens, items_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .list, .tree = tree, .body = .{ .list = prism.List.init(tree.arena.allocator(), items) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    } } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

/// Set (or clear, `has_value = 0`) the selected index; `confirm != 0` also fires `on_confirm`. R5 (cabi
/// review 01M1SQ5S3P): refuses while `selected_sig` is bound, matching every mechanical guarded setter.
pub export fn prism_list_set_selected(c: ?*cabi.PrismControl, has_value: u8, idx: u32, confirm: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.list) orelse return cabi.PRISM_ERR_KIND;
    if (b.selected_sig != null) return cabi.PRISM_ERR_STATE;
    if (has_value == 0) {
        b.selected = null;
        node.control().invalidate(.visual);
        return cabi.PRISM_OK;
    }
    // N3 (01M1TAHM6C): `List.setSelected` CLAMPS an out-of-range index (its own documented native-Zig
    // contract, unchanged for that caller) -- the C ABI boundary picks the uniform ERR_ARG convention
    // instead (matching accordion/breadcrumb) rather than silently clamping across a language boundary.
    if (idx >= b.items.len) return cabi.PRISM_ERR_ARG;
    b.setSelected(@intCast(idx), confirm != 0);
    return cabi.PRISM_OK;
}

pub export fn prism_list_bind_selected(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.list) orelse return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    var lst = b;
    const ctrl = &lst.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    // BUG-C (01M1T2JKAH): trySubscribe is idempotent -- re-binding the SAME signal must not unsubscribe it.
    if (lst.selected_sig) |old| {
        if (old != &sn.body.u32) old.unsubscribe(ctrl);
    }
    lst.selected_sig = &sn.body.u32;
    // Sync local state from the signal's current value (mirrors `List.bindSelected`'s own logic, via
    // `trySubscribe` rather than the assert-based `bindOptional`/`subscribe` c-abi.md §6 forbids here).
    if (lst.items.len > 0) {
        const v = sn.body.u32.get();
        lst.selected = if (v < lst.items.len) v else null;
    }
    ctrl.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_list_unbind_selected(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.list) orelse return cabi.PRISM_ERR_KIND;
    b.unbindSelected();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

pub export fn prism_list_on_confirm(c: ?*cabi.PrismControl, fn_: ?cabi.PrismIndexFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.list) orelse return cabi.PRISM_ERR_KIND;
    node.idx_cb = fn_;
    b.on_confirm = if (fn_ != null) cabi.onListConfirmTrampoline else null;
    return cabi.PRISM_OK;
}
// ── TableView (class C hand adapter, 01M1SZMYSK; control columns 01M28J533) ──────────────────────────
// `init(alloc, columns, rows) !TableView` needs an ALLOCATOR (like List/TreeView). `rows` is
// `[]const []const []const u8` (row x cell); the wire shape is a FLAT `items_str`-style `(ptrs, lens, n)`
// triple with `n = rows_n * cols_n`, sliced into `cols_n`-wide row spans here (a `Column`'s own
// `title`/`width` fit `items_struct`'s vocabulary exactly, so `PrismTableColumnDesc` is generated from
// spec.zig's `tableview` ctor row, never declared here -- 01M28HAJA).
//
// CONTROL COLUMNS (`Column.buttons`, one `CellButton{label,handler,cap,ctx,invoke_caps}` per data row --
// an embedded interactive `Button` painted and hit-tested IN the cell; nothing to do with the
// OverlayLayer, which the filing task's original premise had it grouped with). Two things make this
// surface different from every other per-item control in this ABI, and both are answered by mirroring an
// existing idiom rather than inventing one:
//
//   * IDENTITY IS A PAIR. `prism_index_fn` names one position in one sequence; a cell is (row, column) in
//     a grid. So the wire gains `prism_cell_fn(control, row, col, user)` -- `prism_index_fn`'s shape with
//     the second coordinate, registered ONCE per control (`prism_tableview_on_cell_invoke`), exactly like
//     `prism_breadcrumb_on_invoke`/`prism_contextmenu_on_invoke`. Each cell's `CellButton.handler` is the
//     SHARED `cabi.cellButtonTrampoline` and its `ctx` is that cell's own arena-allocated `cabi.CellCtx`
//     ({node, row, col}) -- the `cabi.IdxCtx` pattern contextmenu.zig.txt already uses, one coordinate
//     wider. The `row` a callback reports is the DATA row the caller supplied, bound at construction, so
//     the table's sort permutation can never renumber it.
//   * THE BUTTONS ARE CTOR DATA, NOT A SETTER. `TableView.init` -> `buildRows` consumes `Column.buttons`
//     to build the per-cell child controls, so a post-construction `set_cell_button` could not place one
//     without rebuilding every row (`setRows`, which also resets sort state and drops any cell
//     augmentation). Hence the `buttons` ctor parameter -- and hence PRISM_ABI_MAJOR 4: the ctor's arity
//     changed (c-abi.md §4b).
//
// WIRE SHAPE: one FLAT `PrismCellButtonDesc[]` keyed by (row, col), not a per-column array-of-arrays --
// the same choice the cells themselves already make, and the only one expressible as a single
// `items_struct`. A column MENTIONED by any descriptor must be covered CONTIGUOUSLY from row 0: its
// descriptors are exactly rows `0..k-1`, each once (`k` = that column's descriptor count, `k <= rows_n`),
// anything else is `PRISM_ERR_ARG`. That is not a convenience check -- `prism.Column.buttons` is a slice
// parallel to `rows` with `cellButton(ri, ci)` reading `buttons[ri]` for `ri < buttons.len`, so a
// "sparse" column has no representation for a HOLE: a missing middle row would silently become some
// other row's button, and a trailing gap is the legitimate `k < rows_n` case (rows past `k` stay text
// cells). Never a silent clamp or a silently misattributed cell (c-abi.md §9b Invariants).
pub export fn prism_tableview_new(
    t: ?*cabi.PrismTree,
    cols: ?[*]const PrismTableColumnDesc,
    cols_n: usize,
    cell_ptrs: ?[*]const ?[*]const u8,
    cell_lens: ?[*]const usize,
    cells_n: usize,
    rows_n: usize,
    buttons: ?[*]const PrismCellButtonDesc,
    buttons_n: usize,
) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (cols_n > 0 and cols == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (cells_n != rows_n * cols_n) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    if (buttons_n > 0 and buttons == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const columns = tree.arena.allocator().alloc(prism.Column, cols_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    var i: usize = 0;
    while (i < cols_n) : (i += 1) {
        const cd = cols.?[i];
        const title = cabi.copyToArena(tree, cabi.sliceOf(cd.title_ptr, cd.title_len)) catch {
            tree.last_error = cabi.PRISM_ERR_OOM;
            return null;
        };
        columns[i] = .{ .title = title, .width = cd.width };
    }
    if (cells_n > 0 and (cell_ptrs == null or cell_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const flat = cabi.copyStrArray(tree, cell_ptrs, cell_lens, cells_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const rows = tree.arena.allocator().alloc([]const []const u8, rows_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    i = 0;
    while (i < rows_n) : (i += 1) rows[i] = flat[i * cols_n .. (i + 1) * cols_n];
    // `node` is allocated BEFORE the cell buttons (contextmenu.zig.txt's own shape): every `CellCtx`
    // closes over a stable `*Node`, and an arena allocation never moves, so this address is final even
    // though `node.*` isn't written until below.
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    if (buttons_n > 0) {
        buildCellButtons(tree, node, columns, rows_n, buttons.?[0..buttons_n]) catch |err| {
            tree.last_error = switch (err) {
                error.OutOfMemory => cabi.PRISM_ERR_OOM,
                error.Arg => cabi.PRISM_ERR_ARG,
                error.Null => cabi.PRISM_ERR_NULL,
            };
            return null;
        };
    }
    node.* = .{ .kind = .tableview, .tree = tree, .body = .{ .tableview = prism.TableView.init(tree.arena.allocator(), columns, rows) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    } } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

/// Convert the flat `(row, col)` descriptor array into each mentioned column's `Column.buttons` slice,
/// under this file's coverage rule (see its header comment). Runs BEFORE `TableView.init`, because
/// `init` -> `buildRows` is what turns a `CellButton` into the cell's embedded `Button`.
///
/// `error.Arg` covers every mis-keyed descriptor: a column out of range, a row past `rows_n`, a row past
/// its own column's descriptor count (the hole case -- a column's rows must be `0..k-1`), and a duplicate
/// (row, col). `error.Null` is a caps `(ptr, len)` pair with a NULL pointer and a nonzero length, the
/// same convention every other pointer/length pair on this boundary uses.
fn buildCellButtons(
    tree: *cabi.Tree,
    node: *Node,
    columns: []prism.Column,
    rows_n: usize,
    descs: []const PrismCellButtonDesc,
) (std.mem.Allocator.Error || error{ Arg, Null })!void {
    const a = tree.arena.allocator();
    // Pass 1: per-column descriptor counts (which also FIX each column's `buttons.len`).
    const counts = try a.alloc(usize, columns.len);
    @memset(counts, 0);
    for (descs) |d| {
        if (d.col >= columns.len or d.row >= rows_n) return error.Arg;
        counts[d.col] += 1;
    }
    // Pass 2: one flat backing array + per-column offsets, so a cell's slot is `offs[col] + row`.
    const offs = try a.alloc(usize, columns.len);
    var running: usize = 0;
    for (columns, 0..) |_, ci| {
        offs[ci] = running;
        running += counts[ci];
    }
    const cells = try a.alloc(prism.CellButton, descs.len);
    const filled = try a.alloc(bool, descs.len);
    @memset(filled, false);
    for (descs) |d| {
        if (d.row >= counts[d.col]) return error.Arg; // a hole: this column's rows aren't 0..k-1
        const at = offs[d.col] + d.row;
        if (filled[at]) return error.Arg; // the same (row, col) twice
        filled[at] = true;
        if (d.invoke_caps_len > 0 and d.invoke_caps_ptr == null) return error.Null;
        const ctx = try a.create(cabi.CellCtx);
        ctx.* = .{ .node = node, .row = d.row, .col = d.col };
        cells[at] = .{
            .label = try cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len)),
            .handler = cabi.cellButtonTrampoline,
            .cap = d.cap,
            .ctx = ctx,
            .invoke_caps = .{ .held = try a.dupe(u16, cabi.sliceOfU16(d.invoke_caps_ptr, d.invoke_caps_len)) },
        };
    }
    // Every slot is now written exactly once: `descs.len` distinct in-range (row, col) pairs, each
    // column's rows bounded by its own count -- so no `filled` check is needed a second time here.
    for (columns, 0..) |*col, ci| {
        if (counts[ci] > 0) col.buttons = cells[offs[ci] .. offs[ci] + counts[ci]];
    }
}

/// Register the ONE per-control callback every control-column cell button reports through
/// (`cabi.cellButtonTrampoline` -> this `cell_cb`), mirroring `prism_breadcrumb_on_invoke`/
/// `prism_contextmenu_on_invoke` with the per-CELL `(row, col)` shape. Registering it after construction
/// is fine and is the point: each cell's trampoline is installed at construction and reads this slot at
/// FIRE time, so a table built before its host wired the hook still delivers.
pub export fn prism_tableview_on_cell_invoke(c: ?*cabi.PrismControl, fn_: ?cabi.PrismCellFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    node.cell_cb = fn_;
    return cabi.PRISM_OK;
}

/// Register TableView's context hook (new in ABI minor 7, 01M8XMBKFP). The library's `TableView.on_context` is
/// `cabi.tableContextTrampoline`, installed here and cleared with a NULL `fn_`, so with no hook the request is not
/// taken and continues outward (the platform keeps its default). The slot is read at fire time.
pub export fn prism_tableview_on_context(c: ?*cabi.PrismControl, fn_: ?cabi.PrismRowContextFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    node.row_context_cb = fn_;
    b.on_context = if (fn_ != null) cabi.tableContextTrampoline else null;
    return cabi.PRISM_OK;
}

pub export fn prism_tableview_set_row_cursor(c: ?*cabi.PrismControl, row_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    b.setRowCursor(.at(row_index)); // a DISPLAY position (prism_c.h), never a data row
    return cabi.PRISM_OK;
}
pub export fn prism_tableview_click_header(c: ?*cabi.PrismControl, col_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    b.clickHeader(@intCast(col_index));
    return cabi.PRISM_OK;
}
/// Route one key through the control's own `on_keystroke` (Up/Down move the row cursor, Left/Right move the
/// column cursor, Enter activates a control-column cell / 's' sorts on the cursor column).
/// `key` is a keystroke in wire form (c-abi.md §9j); a value it refuses is PRISM_ERR_ARG.
pub export fn prism_tableview_key(c: ?*cabi.PrismControl, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    const ks = prism.Keystroke.fromWire(key) orelse return cabi.PRISM_ERR_ARG;
    const consumed = node.control().keystroke(ks);
    if (out_consumed) |o| o.* = @intFromBool(consumed);
    return cabi.PRISM_OK;
}
// ── Breadcrumb (class C hand adapter, 01M1SZMYSK) — `Segment{label, action: core.Action}` needs a
// per-item CAP + no ArgKind converts a wire cap into an Action's field; `Breadcrumb` also has NO
// on_keystroke/on_pointer/widget of its own (confirmed from source: navigation is host-driven), so there is no
// path in the control itself that ever fires a segment's `action.handler` -- it is a genuinely unused
// field today. Rather than install a handler nothing would call through, `prism_breadcrumb_activate`
// below IS the host-driven activation seam: it cap-checks the segment DIRECTLY and fires the control's
// single registered `on_invoke` callback with the fired index -- the same "drive it the way an agent
// would" shape `prism_control_invoke` gives every other control, scoped to this control's per-item shape.
// `PrismSegmentDesc` is generated from spec.zig's `breadcrumb` ctor row, never declared here (01M28HAJA).
pub export fn prism_breadcrumb_new(t: ?*cabi.PrismTree, segments: ?[*]const PrismSegmentDesc, segments_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (segments_n > 0 and segments == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const segs = tree.arena.allocator().alloc(prism.BreadcrumbSegment, segments_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    var i: usize = 0;
    while (i < segments_n) : (i += 1) {
        const d = segments.?[i];
        const label = cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len)) catch {
            tree.last_error = cabi.PRISM_ERR_OOM;
            return null;
        };
        segs[i] = .{ .label = label, .action = .{ .verb = .invoke, .cap = d.cap } };
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .kind = .breadcrumb, .tree = tree, .body = .{ .breadcrumb = prism.Breadcrumb.init(segs) } };
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

pub export fn prism_breadcrumb_on_invoke(c: ?*cabi.PrismControl, fn_: ?cabi.PrismIndexFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.breadcrumb) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    node.idx_cb = fn_;
    return cabi.PRISM_OK;
}

/// Navigate to segment `index`, cap-checked against `caps` (empty/NULL = PUBLIC only). Fires the
/// registered `on_invoke` callback with `index` on success.
pub export fn prism_breadcrumb_activate(c: ?*cabi.PrismControl, index: u32, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.breadcrumb) orelse return cabi.PRISM_ERR_KIND;
    const bc = b;
    if (index >= bc.segments.len) return cabi.PRISM_ERR_ARG;
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    const capset = cabi.capSetOf(caps, n);
    if (!capset.has(bc.segments[index].action.cap)) return cabi.PRISM_ERR_DENIED;
    if (node.idx_cb) |cb| {
        node.tree.in_callback += 1;
        defer node.tree.in_callback -= 1;
        cb(@ptrCast(node), index, node.user);
    }
    return cabi.PRISM_OK;
}
// ── ContextMenu (class C hand adapter, 01M1SZMYSK; submenu cascade 01M28J4MT, c-abi.md §9b) ───────────
// `menu.MenuItem.action` is a ctx-only `fn(ctx: ?*anyopaque) void` (no `*Control`, unlike every other
// action/callback shape in this ABI), so a per-item fire needs its OWN small arena-allocated
// `{node, index}` ctx record (`cabi.IdxCtx`) and a dedicated ctx-only trampoline
// (`cabi.contextMenuActionTrampoline`) rather than the generic action slots (`ContextMenu.activate` calls
// `action(ctx)` directly, bypassing `Control.actions`/`prism_control_invoke` entirely).
//
// SUBMENU CASCADE: `PrismMenuItemDesc` gains a `depth` (§3a) -- the whole menu, at every nesting level,
// crosses as ONE flat pre-order array, rebuilt HERE into the cap-carrying `Item.sub_items` tree
// (`buildMenuLevel`, mirroring treeview.zig.txt's `buildForest`). Every row's cap is pre-ATTENUATED
// against its own (already-attenuated) parent branch's cap AT BUILD TIME: the core `attenuateChildCap`
// doc says it "re-applies at each open" because the Zig API recomputes it every call rather than caching,
// but for a tree this file builds once and never mutates, the input to that computation (parent + child's
// OWN declared cap) never changes across opens -- so pre-computing it once here is the SAME result on
// every subsequent open, and it means `prism_contextmenu_open_submenu` below never touches caps at all;
// it only pushes an already-correct, already-built child.
//
// ONE CHILD NODE PER BRANCH ROW: `node.cm_children[local_index]` (local to THAT level's own `items`,
// lazily allocated on first open, REUSED on every re-open, c-abi.md §9b "who owns a child"). A reopen only
// `resetForOpen`s the menu (highlight back to the first row): the Node owns fields on its control -- `ctx`
// (the trampolines' only way back to the Node), a name, an id, the caller's action slots -- that a re-init
// would wipe, and did (01M28T85G BUG 3: a reopened child's `prism_control_invoke` panicked on a null
// `ctx`). A child is born `parented` (§9b), so no layout constructor can adopt it into the main tree
// (BUG 7). `cm_is_cascade_child` marks every Node this file allocates so `prism_contextmenu_open`/
// `_on_invoke` can refuse one (PRISM_ERR_STATE): only a Node returned from `prism_contextmenu_new` is a root.
//
// KEYBOARD: every menu Node carries the core ContextMenu's generic `on_keystroke`, so while it is the topmost
// overlay entry it owns the keyboard in `prism_tree_key` AND `prism_tree_run` alike (01M28T85G RISK 9):
// its `layer` is `tree.overlay`, its `submenu` hook is `keyboardOpenSubmenu` (the SAME open logic the
// export runs), and its `invoke_caps` (`prism_control_set_invoke_caps` on the root) are copied into each
// child's own buffer at every open, so a later re-grant on the root never leaves a child pointing at freed
// storage.
//
// NEVER A SILENT CLAMP (§9b Invariants): a level whose semantic face would drop rows or truncate labels
// (`prism.ContextMenu.semFaceFits`: > MAX_SEM_ITEMS rows, or labels past the name arena) is PRISM_ERR_ARG
// at construction, the root included (01M28T85G RISK 16).
//
// `PrismMenuItemDesc` is generated from spec.zig's `contextmenu` ctor row, never declared here (01M28HAJA).

/// Recursively rebuild one level (`depth`) of the flat `descs` array into the `sub_items` tree
/// `ContextMenu` expects, mirroring `treeview.zig.txt`'s `buildForest` — consume every row at `depth` as
/// a sibling, recursing on an immediately-deeper run as that sibling's children. `ctxs` is ONE
/// arena-allocated `[items_n]IdxCtx` shared by every LEAF across every level (indexed by each row's own
/// flat pre-order position, its identity at the boundary per §3a/§9b); a branch needs no ctx (it has no
/// action). `parent_cap` is the DIRECT parent branch's already-attenuated cap (PUBLIC at the root, where
/// top-level items keep their declared cap unattenuated — matching the flat, single-level construction
/// this replaces). Returns `error.Arg` for a separator followed by a deeper row (§9b: a separator can't
/// be a branch) or a branch with more than `PRISM_MAX_SUB_ITEMS` direct children (never a silent drop).
fn buildMenuLevel(
    tree: *cabi.Tree,
    root_node: *Node,
    ctxs: []cabi.IdxCtx,
    descs: []const PrismMenuItemDesc,
    start: *usize,
    depth: u8,
    parent_cap: prism.Cap,
    attenuate: bool,
) (std.mem.Allocator.Error || error{Arg})![]prism.ContextMenuItem {
    const a = tree.arena.allocator();
    var list: std.ArrayList(prism.ContextMenuItem) = .empty;
    while (start.* < descs.len and descs[start.*].depth == depth) {
        const d = descs[start.*];
        const row_flat_index = start.*;
        start.* += 1;
        // `> depth`, never `depth + 1` (a u8 arithmetic overflow trap at depth 255) -- the pre-validated
        // §3a sequence (`cabi.checkDepthSeq`, run once before this recurses at all) already guarantees no
        // row jumps by more than one level, so "deeper than depth" and "exactly depth+1" coincide; reading
        // the NEXT row's own already-valid depth value (like treeview.zig.txt's buildForest does) instead
        // of computing one avoids the overflow entirely.
        const is_branch = start.* < descs.len and descs[start.*].depth > depth;
        const own_cap: prism.Cap = if (attenuate) prism.ctxAttenuateChildCap(parent_cap, d.cap) else d.cap;
        if (d.is_separator != 0) {
            if (is_branch) return error.Arg; // a separator can't be a branch (§9b)
            try list.append(a, .{ .menu_item = .{ .label = "", .separator = true } });
            continue;
        }
        const label = try cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len));
        // The row's author-assigned automation id (01M296ERP) — copied into the arena like `label`, then
        // carried on the `Item` itself (`context_menu.zig`'s `Item.id` doc): `deriveSemFace` copies it
        // verbatim onto that row's re-derived stub on every walk, so it never depends on this row's flat
        // index or depth — an id a C caller left empty (`id_len == 0`) stays empty here too, and the wire
        // sink's own id authoring gate (unchanged) withholds that row's verb exactly as for any other
        // actable `Control` with no id.
        const id = try cabi.copyToArena(tree, cabi.sliceOf(d.id_ptr, d.id_len));
        if (is_branch) {
            const child_depth = descs[start.*].depth; // == depth+1 given the pre-validated sequence
            const sub_items = try buildMenuLevel(tree, root_node, ctxs, descs, start, child_depth, own_cap, true);
            if (sub_items.len > prism.CTX_MAX_SUB_ITEMS) return error.Arg;
            try list.append(a, .{ .menu_item = .{ .label = label }, .cap = own_cap, .sub_items = sub_items, .id = id });
        } else {
            ctxs[row_flat_index] = .{ .node = root_node, .index = @intCast(row_flat_index) };
            try list.append(a, .{
                .menu_item = .{ .label = label, .action = cabi.contextMenuActionTrampoline, .ctx = &ctxs[row_flat_index] },
                .cap = own_cap,
                .id = id,
            });
        }
    }
    if (!prism.ContextMenu.semFaceFits(list.items)) return error.Arg; // never a silent semantic-face drop
    return try list.toOwnedSlice(a);
}

pub export fn prism_contextmenu_new(t: ?*cabi.PrismTree, items: ?[*]const PrismMenuItemDesc, items_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (items_n > 0 and items == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const descs = if (items) |p| p[0..items_n] else &[_]PrismMenuItemDesc{};
    if (!cabi.checkDepthSeq(PrismMenuItemDesc, descs, "depth")) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    // `node` is allocated FIRST (before the menu items, which need a stable *Node to close over) --
    // an arena allocation never moves, so this address is final even though `node.*` isn't written
    // until every item is built.
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const ctxs = tree.arena.allocator().alloc(cabi.IdxCtx, items_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    var start: usize = 0;
    const roots = buildMenuLevel(tree, node, ctxs, descs, &start, 0, prism.PUBLIC, false) catch |err| {
        tree.last_error = switch (err) {
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
            error.Arg => cabi.PRISM_ERR_ARG,
        };
        return null;
    };
    // Belt-and-suspenders, mirroring treeview.zig.txt's R3 note: `checkDepthSeq` + `buildMenuLevel`'s own
    // recursion should always fully consume a valid sequence, so this should be unreachable -- kept as
    // the real guard against a hole in that proof rather than trusting it unchecked.
    if (start != descs.len) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const cm_children = tree.arena.allocator().alloc(?*Node, roots.len) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    @memset(cm_children, null);
    // Written straight into the arena Node (`initInPlace`). No address fix-up follows: the menu's semantic
    // face is derived at whatever address it is walked at (context_menu.zig's `deriveSemFace`, 01M28T85G
    // BUG 6), so construction has nothing address-dependent to re-seat.
    node.* = .{ .kind = .contextmenu, .tree = tree, .body = .{ .contextmenu = undefined }, .cm_children = cm_children };
    const b = node.bodyOf(.contextmenu).?; // just written above; a proven pointer (01M2F31M8)
    b.initInPlace(roots);
    armKeyboard(node);
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

/// Scan the overlay for `node`'s OWN entry, returning its rect if present (needed as `subRectFor`'s
/// `parent_rect`). Cheap: `tree.overlay.count` is bounded by `PRISM_MAX_OVERLAYS` (8).
fn overlayRectOf(tree: *cabi.Tree, node: *Node) ?prism.Rect {
    const c = node.control();
    for (tree.overlay.entries[0..tree.overlay.count]) |e| {
        if (e.control == c) return e.rect;
    }
    return null;
}
/// Which (if any) of `node`'s own `cm_children` is currently pushed into the overlay — open-state is
/// ALWAYS derived this way, never cached (c-abi.md §9b: a generic `prism_tree_overlay_pop`, e.g. Escape
/// routed by a host, must never desync a cached index).
fn findOpenChild(tree: *cabi.Tree, node: *Node) ?*Node {
    for (tree.overlay.entries[0..tree.overlay.count]) |e| {
        for (node.cm_children) |maybe_child| {
            if (maybe_child) |child| {
                if (child.control() == e.control) return child;
            }
        }
    }
    return null;
}
/// Close whatever cascade is open FROM `node` — its own open child, and (recursively, deepest-first)
/// everything THAT child opened. A no-op if nothing of `node`'s is open.
fn closeCascadeFrom(tree: *cabi.Tree, node: *Node) void {
    // The library's `closeCascade` walks `ContextMenu.open_child` down; keep it in step (01M93YAKB).
    if (node.bodyOf(.contextmenu)) |b| b.open_child = null;
    if (findOpenChild(tree, node)) |child| {
        closeCascadeFrom(tree, child);
        _ = tree.overlay.remove(child.control());
    }
}

/// Give a menu Node the keyboard authority it exercises as the topmost overlay entry (this file's KEYBOARD
/// note): the tree's one layer, and this file's submenu hook for Right/Enter on a branch.
fn armKeyboard(node: *Node) void {
    // Callers only ever pass a contextmenu node; `.?` keeps the same failure semantics the previous
    // `&node.body.contextmenu` had (a wrong kind was already a Debug panic), without its per-access copy.
    const b = node.bodyOf(.contextmenu).?;
    b.layer = &node.tree.overlay;
    b.submenu = .{ .open = keyboardOpenSubmenu };
}

/// The keyboard's Right/Enter on a branch (`ContextMenu.Submenu`) — the SAME open the export runs, under
/// the caps the menu's keyboard presents.
fn keyboardOpenSubmenu(_: ?*anyopaque, m: *prism.ContextMenu) bool {
    const node: *Node = @ptrCast(@alignCast(m.control.ctx orelse return false));
    _ = openSubmenuOf(node, m.invoke_caps) catch return false;
    return true;
}

/// Push the ROOT menu `c` at `ContextMenu.rectFor(items, ax, ay, bounds)` — the library sizes it (the
/// widest mnemonic-stripped label + the branch-glyph column) because only it can (c-abi.md §9b). `bounds`
/// is the LIVE projection's surface (`tree.overlay.bounds`: the running loop's terminal while
/// `prism_tree_run` runs, else the last `prism_tree_layout`), so a menu opened from `on_tick` clamps to
/// the screen the user sees (01M28T85G RISK 10). `PRISM_ERR_STATE` on a cascade child, on a root already
/// in the overlay (a new anchor is never silently ignored), or before any projection has composited.
pub export fn prism_contextmenu_open(c: ?*cabi.PrismControl, ax: u16, ay: u16) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    const tree = node.tree;
    if (node.cm_is_cascade_child) return cabi.PRISM_ERR_STATE;
    const bounds = tree.overlay.bounds orelse return cabi.PRISM_ERR_STATE;
    if (overlayRectOf(tree, node) != null) return cabi.PRISM_ERR_STATE; // already open
    const rect = prism.ContextMenu.rectFor(b.items, ax, ay, bounds);
    // `OverlayLayer.push` bumps the layer's own generation (01M28PCSY finding 5) -- nothing separate to raise.
    _ = tree.overlay.push(node.control(), rect, null) catch return cabi.PRISM_ERR_FULL;
    return cabi.PRISM_OK;
}

const OpenSubmenuError = error{ State, Denied, Full, OutOfMemory };

/// The one submenu-open path: `prism_contextmenu_open_submenu` and the keyboard (`keyboardOpenSubmenu`)
/// both run it, so they can never disagree on caps, child reuse or placement. See the export's doc.
fn openSubmenuOf(node: *Node, caps: prism.CapSet) OpenSubmenuError!*Node {
    const tree = node.tree;
    const parent_rect = overlayRectOf(tree, node) orelse return error.State;
    const bounds = tree.overlay.bounds orelse return error.State;
    const cm = node.bodyOf(.contextmenu) orelse return error.State;
    if (cm.highlight >= cm.items.len) return error.State;
    const it = cm.items[cm.highlight];
    if (!it.selectable() or !it.isBranch()) return error.State;
    if (!caps.has(it.cap)) return error.Denied;
    const slot = &node.cm_children[cm.highlight];
    if (findOpenChild(tree, node)) |open_child| {
        if (slot.* != null and slot.*.? == open_child) return open_child; // the branch already open: unchanged
        closeCascadeFrom(tree, open_child);
        _ = tree.overlay.remove(open_child.control());
    }
    const child_node: *Node = if (slot.*) |existing| reuse: {
        // Reset, never re-init: the Node owns `ctx`, the name/id and the caller's action slots on this
        // control, and every one must survive the reopen (01M28T85G BUG 3).
        existing.bodyOf(.contextmenu).?.resetForOpen(); // a cascade child this file owns (01M2F31M8)
        break :reuse existing;
    } else fresh: {
        const child = try tree.arena.allocator().create(Node);
        const cm_children = try tree.arena.allocator().alloc(?*Node, it.sub_items.len);
        @memset(cm_children, null);
        // Born `parented` (c-abi.md §9b): a cascade child lives only in the overlay, so no layout
        // constructor may adopt it into the main tree (01M28T85G BUG 7).
        child.* = .{ .kind = .contextmenu, .tree = tree, .body = .{ .contextmenu = undefined }, .cm_children = cm_children, .cm_is_cascade_child = true, .parented = true };
        child.bodyOf(.contextmenu).?.initInPlace(it.sub_items); // just constructed above (01M2F31M8)
        armKeyboard(child);
        cabi.seedBuiltins(child);
        child.control().ctx = child;
        try tree.node_list.append(tree.galloc, child);
        slot.* = child;
        break :fresh child;
    };
    // The cascade shares one keyboard context: the parent link (Left/Escape hand the keyboard back; a
    // fired leaf closes the whole chain) and the parent's caps, COPIED into the child's own buffer so a
    // later re-grant on the parent never leaves this slice pointing at freed storage.
    const ccm = child_node.bodyOf(.contextmenu).?; // the cascade child this file just created/adopted
    ccm.parent_menu = cm;
    cm.open_child = ccm; // so a leaf fired by a pointer press on `cm` closes this child too (01M93YAKB)
    try cabi.replaceBuf(u16, tree.galloc, &child_node.invoke_caps_buf, cm.invoke_caps.held);
    ccm.invoke_caps = .{ .held = child_node.invoke_caps_buf.items };
    const child_rect = prism.ContextMenu.subRectFor(ccm.items, parent_rect, cm.highlight, bounds);
    // `OverlayLayer.push`/`remove` (above, on a branch switch) bump the layer's own generation
    // (01M28PCSY finding 5) -- no separate before/after compare needed.
    _ = tree.overlay.push(child_node.control(), child_rect, node.control()) catch return error.Full;
    return child_node;
}

/// Open the highlighted branch's child beside `c`'s own overlay entry (`subRectFor`), returning the
/// child's handle — the SAME handle on every open of that branch. `PRISM_ERR_STATE`: `c` not in the
/// overlay, the highlight isn't a selectable branch, no projection has composited yet, or `c` is a
/// NULL/wrong-kind handle (via `prism_tree_last_error`); `PRISM_ERR_DENIED`: the branch's
/// (already-attenuated) cap isn't held; `PRISM_ERR_FULL`: `PRISM_MAX_OVERLAYS`. Opening a DIFFERENT
/// branch of `c` first closes the cascade already open from `c`; reopening the branch already open
/// returns its handle unchanged.
pub export fn prism_contextmenu_open_submenu(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) ?*cabi.PrismControl {
    const node = cabi.nodeOf(c) orelse return null;
    if (node.kind != .contextmenu) {
        node.tree.last_error = cabi.PRISM_ERR_KIND;
        return null;
    }
    const tree = node.tree;
    if (n > 0 and caps == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const child = openSubmenuOf(node, cabi.capSetOf(caps, n)) catch |err| {
        tree.last_error = switch (err) {
            error.State => cabi.PRISM_ERR_STATE,
            error.Denied => cabi.PRISM_ERR_DENIED,
            error.Full => cabi.PRISM_ERR_FULL,
            error.OutOfMemory => cabi.PRISM_ERR_OOM,
        };
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(child);
}

/// Close the cascade opened FROM `c`: its open child and everything that child opened. `PRISM_OK` when
/// nothing is open (mirrors `prism_tree_overlay_pop`'s STATE-only-on-genuine-misuse convention — an
/// already-closed cascade is not misuse). Closing the key-owning (topmost) menu itself is plain
/// `prism_tree_overlay_pop`, not this export.
pub export fn prism_contextmenu_close_submenu(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    const tree = node.tree;
    // `closeCascadeFrom` -> `tree.overlay.remove` bumps the layer's own generation, iff it actually
    // removes something (01M28PCSY finding 5) -- no separate before/after compare needed.
    closeCascadeFrom(tree, node);
    return cabi.PRISM_OK;
}

pub export fn prism_contextmenu_on_invoke(c: ?*cabi.PrismControl, fn_: ?cabi.PrismIndexFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    // §9b: registered on the ROOT; a cascade child reports through the SAME root's idx_cb regardless of
    // how deep it fired (contextMenuActionTrampoline's ctx always names the root — buildMenuLevel's doc).
    if (node.cm_is_cascade_child) return cabi.PRISM_ERR_STATE;
    node.idx_cb = fn_;
    return cabi.PRISM_OK;
}

/// Move the highlight by `delta` (+1 down, -1 up; wraps, skips separators).
pub export fn prism_contextmenu_move(c: ?*cabi.PrismControl, delta: i32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    b.move(@intCast(delta));
    return cabi.PRISM_OK;
}
/// Activate the highlighted row under `caps` (empty/NULL = PUBLIC only) — fires `on_invoke` with its
/// index iff a cap-satisfying, selectable leaf's action ran. `out_fired` (may be NULL) reports whether it did.
pub export fn prism_contextmenu_activate(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize, out_fired: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    const fired = b.activate(cabi.capSetOf(caps, n));
    if (out_fired) |o| o.* = @intFromBool(fired);
    return cabi.PRISM_OK;
}
/// The current highlight row index.
pub export fn prism_contextmenu_highlight(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(b.highlight);
    return cabi.PRISM_OK;
}
