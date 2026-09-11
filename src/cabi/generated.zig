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
    eval_cb: ?cabi.PrismEvalFn = null,
    // N4 (01M1TAHM6C): a plain [PRISM_EVAL_OUT_CAP]u8 (4096 bytes) here sat on EVERY Node
    // regardless of kind -- only `.repl` ever uses it. An optional arena-allocated slice costs
    // the other 55 kinds one pointer + one length (16 bytes) instead of 4096; the repl ctor
    // (tools/frozen/repl.zig.txt) allocates it once, and `onEvalTrampoline` (cabi.zig) force-
    // unwraps it -- sound because `eval_cb` (and therefore this trampoline) is only ever
    // non-null on a `.repl` node.
    eval_out_buf: ?[]u8 = null,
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

    pub fn control(self: *Node) *prism.Control {
        return switch (self.kind) {
            .textblock => &self.body.textblock.control,
            .button => &self.body.button.control,
            .checkbox => &self.body.checkbox.control,
            .stackpanel => &self.body.stackpanel.control,
            .border => &self.body.border.control,
            .avatar => &self.body.avatar.control,
            .spinner => &self.body.spinner.control,
            .progressbar => &self.body.progressbar.control,
            .slider => &self.body.slider.control,
            .scrollbar => &self.body.scrollbar.control,
            .stepper => &self.body.stepper.control,
            .calendar => &self.body.calendar.control,
            .groupbox => &self.body.groupbox.control,
            .mount => &self.body.mount.control,
            .canvas => &self.body.canvas.control,
            .splitview => &self.body.splitview.control,
            .windowleaf => &self.body.windowleaf.control,
            .tag => &self.body.tag.control,
            .separator => &self.body.separator.control,
            .badge => &self.body.badge.control,
            .tooltip => &self.body.tooltip.control,
            .numericupdown => &self.body.numericupdown.control,
            .pagination => &self.body.pagination.control,
            .datepicker => &self.body.datepicker.control,
            .card => &self.body.card.control,
            .expander => &self.body.expander.control,
            .popup => &self.body.popup.control,
            .dockpanel => &self.body.dockpanel.control,
            .uniformgrid => &self.body.uniformgrid.control,
            .wrappanel => &self.body.wrappanel.control,
            .rebar => &self.body.rebar.control,
            .toolbar => &self.body.toolbar.control,
            .tilebox => &self.body.tilebox.control,
            .image => &self.body.image.control,
            .timepicker => &self.body.timepicker.control,
            .colorpicker => &self.body.colorpicker.control,
            .combobox => &self.body.combobox.control,
            .completionpopup => &self.body.completionpopup.control,
            .statusbar => &self.body.statusbar.control,
            .propertygrid => &self.body.propertygrid.control,
            .richtext => &self.body.richtext.control,
            .tabcontrol => &self.body.tabcontrol.control,
            .grid => &self.body.grid.control,
            .textinput => &self.body.textinput.control,
            .textarea => &self.body.textarea.control,
            .console => &self.body.console.control,
            .repl => &self.body.repl.control,
            .radiobutton => &self.body.radiobutton.control,
            .remotepane => &self.body.remotepane.control,
            .scrollviewer => &self.body.scrollviewer.control,
            .accordion => &self.body.accordion.control,
            .treeview => &self.body.treeview.control,
            .list => &self.body.list.control,
            .tableview => &self.body.tableview.control,
            .breadcrumb => &self.body.breadcrumb.control,
            .contextmenu => &self.body.contextmenu.control,
        };
    }
};

pub export fn prism_control_set_invoke_caps(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    // BUG-3 (01M1TAHM6C): Tag.onKey gates its close action on `self.invoke_caps.has(cap)` exactly
    // like Button/Checkbox/RadioButton do, but this export used to reject `.tag` with
    // PRISM_ERR_KIND -- a closable Tag with a non-PUBLIC cap could be invoked from the agent path
    // (prism_control_invoke, which presents its own caps directly) but never from Enter/Space,
    // because there was no way to grant its keyboard path the cap it needed. TableView also
    // carries an `invoke_caps` field (table_view.zig CellButton) but it is PER-CELL -- one
    // embedded Button per data row, each seeded from its own CellButton.invoke_caps at
    // construction -- so there is no single control-level field for this export to write; a
    // per-cell setter is a materially different (larger) surface with no consumer yet, so
    // `.tableview` stays PRISM_ERR_KIND here rather than silently doing nothing or picking one
    // cell arbitrarily.
    if (node.kind != .button and node.kind != .checkbox and node.kind != .radiobutton and node.kind != .tag) return cabi.PRISM_ERR_KIND;
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, cabi.sliceOfU16(caps, n)) catch return cabi.PRISM_ERR_OOM;
    const held = node.invoke_caps_buf.items;
    switch (node.kind) {
        .button => node.body.button.invoke_caps = .{ .held = held },
        .checkbox => node.body.checkbox.invoke_caps = .{ .held = held },
        .radiobutton => node.body.radiobutton.invoke_caps = .{ .held = held },
        .tag => node.body.tag.invoke_caps = .{ .held = held },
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
    if (node.kind != .textblock) return cabi.PRISM_ERR_KIND;
    // R5 (cabi review 01M1SQ5S3P): a bound TextBlock's displayed text is the SIGNAL's value
    // (get_text reads through it) — a raw set_text here would silently write somewhere nobody reads,
    // which is worse than an error. Unbind first, or set through the signal.
    if (node.body.textblock.text_sig != null) return cabi.PRISM_ERR_STATE;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len)) catch return cabi.PRISM_ERR_OOM;
    var tb = &node.body.textblock;
    tb.text = node.str_buf.items;
    tb.control.invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textblock) return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    const tb = &node.body.textblock;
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
    if (node.kind != .textblock) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(str_sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    var tb = &node.body.textblock;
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
    if (node.kind != .textblock) return cabi.PRISM_ERR_KIND;
    node.body.textblock.unbind();
    node.control().invalidate(.measure); // BUG-3 — see bind_text's comment
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textblock) return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.body.textblock.fg = col;
    node.control().invalidate(.visual);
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
    if (node.kind != .button) return cabi.PRISM_ERR_KIND;
    return cabi.addAction(node, @intFromEnum(prism.Verb.invoke), cabi.PRISM_CAP_PUBLIC, fn_);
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
    if (node.kind != .checkbox) return cabi.PRISM_ERR_KIND;
    node.body.checkbox.set(checked != 0);
    return cabi.PRISM_OK;
}
pub export fn prism_checkbox_get_checked(c: ?*cabi.PrismControl, out_checked: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .checkbox) return cabi.PRISM_ERR_KIND;
    const out = out_checked orelse return cabi.PRISM_ERR_NULL;
    out.* = @intFromBool(node.body.checkbox.checked);
    return cabi.PRISM_OK;
}
pub export fn prism_checkbox_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismBoolFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .checkbox) return cabi.PRISM_ERR_KIND;
    node.bool_cb = fn_;
    node.body.checkbox.on_change = if (fn_ != null) cabi.onChangeTrampoline else null;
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
    if (node.kind != .border) return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.body.border.fg = col;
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
    if (node.kind != .progressbar) return cabi.PRISM_ERR_KIND;
    if (node.body.progressbar.value_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.progressbar.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_progressbar_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .progressbar) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.progressbar;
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
    if (node.kind != .progressbar) return cabi.PRISM_ERR_KIND;
    node.body.progressbar.unbind();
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
    if (node.kind != .slider) return cabi.PRISM_ERR_KIND;
    if (node.body.slider.value_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.slider.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_slider_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .slider) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.slider;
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
    if (node.kind != .slider) return cabi.PRISM_ERR_KIND;
    node.body.slider.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_slider_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismF32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .slider) return cabi.PRISM_ERR_KIND;
    node.f32_cb = fn_;
    node.body.slider.on_change = if (fn_ != null) cabi.onF32ChangeTrampoline else null;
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
    if (node.kind != .scrollbar) return cabi.PRISM_ERR_KIND;
    if (node.body.scrollbar.value_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.scrollbar.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollbar_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .scrollbar) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.scrollbar;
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
    if (node.kind != .scrollbar) return cabi.PRISM_ERR_KIND;
    node.body.scrollbar.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollbar_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismF32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .scrollbar) return cabi.PRISM_ERR_KIND;
    node.f32_cb = fn_;
    node.body.scrollbar.on_change = if (fn_ != null) cabi.onF32ChangeTrampoline else null;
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
    if (node.kind != .stepper) return cabi.PRISM_ERR_KIND;
    if (node.body.stepper.step_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.stepper.setCurrent(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_stepper_bind_step(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .stepper) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.stepper;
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
    if (node.kind != .stepper) return cabi.PRISM_ERR_KIND;
    node.body.stepper.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_stepper_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .stepper) return cabi.PRISM_ERR_KIND;
    node.u32_cb = fn_;
    node.body.stepper.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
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
    if (node.kind != .calendar) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u8) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.calendar;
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
    if (node.kind != .calendar) return cabi.PRISM_ERR_KIND;
    node.body.calendar.unbindDay();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

// ── groupbox ──
pub export fn prism_groupbox_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    if (node.kind != .mount) return cabi.PRISM_ERR_KIND;
    var new_ctrl: ?*prism.Control = null;
    if (v) |ch| {
        const child = cabi.nodeOf(ch) orelse return cabi.PRISM_ERR_NULL;
        if (child.tree != node.tree or child.parented) return cabi.PRISM_ERR_ARG;
        child.parented = true;
        new_ctrl = child.control();
    }
    if (node.body.mount.child) |old_ctrl| {
        const old_node: *Node = @ptrCast(@alignCast(old_ctrl.ctx.?));
        old_node.parented = false;
    }
    node.body.mount.set(new_ctrl);
    return cabi.PRISM_OK;
}

// ── canvas ──
pub export fn prism_canvas_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    if (node.kind != .splitview) return cabi.PRISM_ERR_KIND;
    node.body.splitview.setRatio(v);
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
    if (node.kind != .numericupdown) return cabi.PRISM_ERR_KIND;
    if (node.body.numericupdown.value_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.numericupdown.setValue(v);
    return cabi.PRISM_OK;
}
pub export fn prism_numericupdown_bind_value(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .numericupdown) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .f32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.numericupdown;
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
    if (node.kind != .numericupdown) return cabi.PRISM_ERR_KIND;
    node.body.numericupdown.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_numericupdown_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismF32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .numericupdown) return cabi.PRISM_ERR_KIND;
    node.f32_cb = fn_;
    node.body.numericupdown.on_change = if (fn_ != null) cabi.onF32ChangeTrampoline else null;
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
    if (node.kind != .pagination) return cabi.PRISM_ERR_KIND;
    if (node.body.pagination.page_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.pagination.setPage(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_pagination_bind_page(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .pagination) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.pagination;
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
    if (node.kind != .pagination) return cabi.PRISM_ERR_KIND;
    node.body.pagination.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_pagination_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .pagination) return cabi.PRISM_ERR_KIND;
    node.u32_cb = fn_;
    node.body.pagination.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    if (node.body.timepicker.hour_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.timepicker.setHour(v);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_set_minute(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    if (node.body.timepicker.minute_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.timepicker.setMinute(v);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_bind_hour(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u8) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.timepicker;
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
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    node.body.timepicker.unbindHour();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_bind_minute(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u8) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.timepicker;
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
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    node.body.timepicker.unbindMinute();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU8U8Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .timepicker) return cabi.PRISM_ERR_KIND;
    node.u8u8_cb = fn_;
    node.body.timepicker.on_change = if (fn_ != null) cabi.onU8U8ChangeTrampoline else null;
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
    if (node.kind != .colorpicker) return cabi.PRISM_ERR_KIND;
    node.u8enum_cb = fn_;
    node.body.colorpicker.on_change = if (fn_ != null) cabi.onU8EnumChangeTrampoline else null;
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
    if (node.kind != .combobox) return cabi.PRISM_ERR_KIND;
    if (node.body.combobox.index_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.combobox.setIndex(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_combobox_bind_index(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .combobox) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.combobox;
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
    if (node.kind != .combobox) return cabi.PRISM_ERR_KIND;
    node.body.combobox.unbind();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_combobox_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .combobox) return cabi.PRISM_ERR_KIND;
    node.u32_cb = fn_;
    node.body.combobox.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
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

// ── tabcontrol ──
pub export fn prism_tabcontrol_new(t: ?*cabi.PrismTree, pages_ptr: ?[*]const PrismTabPage, pages_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    if (node.kind != .tabcontrol) return cabi.PRISM_ERR_KIND;
    if (node.body.tabcontrol.selected_sig != null) return cabi.PRISM_ERR_STATE;
    node.body.tabcontrol.selectTab(@as(usize, v));
    return cabi.PRISM_OK;
}
pub export fn prism_tabcontrol_bind_selected(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .tabcontrol) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    // BUG-1 (01M1TAHM6C): a signal belongs to the tree it was created on, exactly like a
    // control; nothing checked this before, so a signal from tree A bound to a control in tree
    // B would leave EITHER tree's destroy dangling the other's pointer (a freed *Control still
    // in the signal's subscriber list, or a freed signal a control still points at).
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG;
    var ctrl_holder = &node.body.tabcontrol;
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
    if (node.kind != .tabcontrol) return cabi.PRISM_ERR_KIND;
    node.body.tabcontrol.unbindSelected();
    node.control().invalidate(.measure);
    return cabi.PRISM_OK;
}

// ── grid ──
pub export fn prism_grid_new(t: ?*cabi.PrismTree, cols_ptr: ?[*]const PrismGridTrack, cols_n: usize, rows_ptr: ?[*]const PrismGridTrack, rows_n: usize, children: ?[*]const ?*cabi.PrismControl, n: usize, placement_ptr: ?[*]const PrismGridPos, placement_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // TextInput.setText silently CLAMPS an over-capacity write (an inline [256]u8 buffer) -- the c-abi
    // boundary prefers an explicit status over a silent truncation (c-abi.md §7), so the cap is checked
    // HERE, before the real setText ever runs.
    if (len > node.body.textinput.buf.len) return cabi.PRISM_ERR_ARG;
    node.body.textinput.setText(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    const txt = node.body.textinput.slice();
    // An empty result's ptr is NULL (header_preamble.h.txt's conventions block, 01M1T5HZV item 5 —
    // this used to return the buffer's base address even at len 0, the inconsistency that NIT fixed).
    op.* = if (txt.len > 0) txt.ptr else null;
    ol.* = txt.len;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    // OUTBOUND only: TextInput WRITES this signal on every edit (bindOutput is a plain pointer
    // assignment on the prism side) -- unlike an INBOUND bind there is no subscribe/PRISM_MAX_SUBS
    // involved, so no PRISM_ERR_FULL path exists here.
    node.body.textinput.bindOutput(&sn.body.str);
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    node.body.textinput.out_sig = null;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    node.str_cb = fn_;
    node.body.textinput.on_change = if (fn_ != null) cabi.onStrChangeTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_on_submit(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    node.str_submit_cb = fn_;
    node.body.textinput.on_submit = if (fn_ != null) cabi.onStrSubmitTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_set_mask(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    node.body.textinput.mask = v != 0;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_set_multiline(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    node.body.textinput.multiline = v != 0;
    node.control().invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textinput_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textinput) return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.body.textinput.fg = col;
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
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    const text = cabi.sliceOf(ptr, len);
    var ta = &node.body.textarea;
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
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    var ta = &node.body.textarea;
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
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    node.body.textarea.bindOutput(&sn.body.str);
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    node.body.textarea.out_sig = null;
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismActionFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    // TextArea.on_change carries NO value (unlike TextInput's) -- it reuses the existing prism_action_fn
    // shape (control, user) via a dedicated generic void_cb slot, not the new prism_str_fn.
    node.void_cb = fn_;
    node.body.textarea.on_change = if (fn_ != null) cabi.onVoidChangeTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_set_follow_tail(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    node.body.textarea.follow_tail = v != 0;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_set_read_only(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textarea) return cabi.PRISM_ERR_KIND;
    node.body.textarea.read_only = v != 0;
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
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    node.body.console.append(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_console_appendline(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    node.body.console.appendLine(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_console_line_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(node.body.console.lineCount());
    return cabi.PRISM_OK;
}
pub export fn prism_console_get_line(c: ?*cabi.PrismControl, index: u32, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    if (index >= node.body.console.lineCount()) return cabi.PRISM_ERR_ARG;
    // Returns a slice DIRECTLY into the ring's own storage (no scratch copy, mirroring TextBlock's
    // get_text) -- valid until the ring evicts this slot (max_lines further appendLine/appendLine-via-
    // append-then-flush calls), a narrower but explicit staleness window than the tree-wide "next
    // non-get call" rule, inherent to a fixed-capacity ring.
    const line = node.body.console.lineSlice(@intCast(index));
    op.* = if (line.len > 0) line.ptr else null;
    ol.* = line.len;
    return cabi.PRISM_OK;
}
pub export fn prism_console_flush(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    // Commits whatever `append` has accumulated in the partial head line as a complete entry, WITHOUT
    // writing more text -- the only way to close a partial line from the C side (`appendline` itself
    // always flushes an EXISTING partial as its OWN line first, per Console.appendLine's own doc comment,
    // so it cannot be used to CONTINUE one).
    node.body.console.flushLine();
    return cabi.PRISM_OK;
}
pub export fn prism_console_scroll_up(c: ?*cabi.PrismControl, n: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    node.body.console.scrollUp(@intCast(n));
    return cabi.PRISM_OK;
}
pub export fn prism_console_scroll_down(c: ?*cabi.PrismControl, n: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    node.body.console.scrollDown(@intCast(n));
    return cabi.PRISM_OK;
}
pub export fn prism_console_set_prompt(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // The prompt is a `[]const u8` prism itself keeps around (read every render) -- copy into the tree's
    // general per-node buffer (str_buf; Console has no OTHER use for it) so it outlives the caller's
    // buffer, same convention as TextBlock.set_text.
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len)) catch return cabi.PRISM_ERR_OOM;
    node.body.console.prompt = node.str_buf.items;
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_console_on_submit(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .console) return cabi.PRISM_ERR_KIND;
    node.str_submit_cb = fn_;
    node.body.console.on_submit = if (fn_ != null) cabi.onStrSubmitTrampoline else null;
    return cabi.PRISM_OK;
}
// ── Repl (class B, 01M1ST0DP) — ReplTyped(64, 256, 256, 50, 256), the barrel default ──────────────────
// `on_eval` (`?*const fn(*Control, cmd: []const u8, ctx) ?[]const u8`) landed 01M1SZMYSK via the new
// `prism_eval_fn` out-buffer convention (cabi.zig's `PrismEvalFn`/`onEvalTrampoline` doc). The
// popup-completion seam (`on_complete`/`on_candidates`/`popup`/`popup_layer`) is STILL not built — it
// needs a caller-owned `CompletionPopup` + `OverlayLayer` pair, and no C ABI surface for `OverlayLayer`
// exists at all (the same gap ContextMenu's submenu cascade hits) — filed, not invented unreviewed
// (CLAUDE.md "defers are Scott's call").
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
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    node.body.repl.append(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_repl_appendline(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    node.body.repl.appendLine(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_repl_line_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(node.body.repl.lineCount());
    return cabi.PRISM_OK;
}
pub export fn prism_repl_set_prompt(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len)) catch return cabi.PRISM_ERR_OOM;
    node.body.repl.setPrompt(node.str_buf.items);
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_repl_hist_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(node.body.repl.histCount());
    return cabi.PRISM_OK;
}
pub export fn prism_repl_get_hist(c: ?*cabi.PrismControl, index: u32, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    if (index >= node.body.repl.histCount()) return cabi.PRISM_ERR_ARG;
    const entry = node.body.repl.histSlice(@intCast(index));
    op.* = if (entry.len > 0) entry.ptr else null;
    ol.* = entry.len;
    return cabi.PRISM_OK;
}
pub export fn prism_repl_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    node.body.repl.bindOutput(&sn.body.str);
    return cabi.PRISM_OK;
}
pub export fn prism_repl_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    node.body.repl.out_sig = null;
    return cabi.PRISM_OK;
}
pub export fn prism_repl_on_eval(c: ?*cabi.PrismControl, fn_: ?cabi.PrismEvalFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .repl) return cabi.PRISM_ERR_KIND;
    node.eval_cb = fn_;
    node.body.repl.on_eval = if (fn_ != null) cabi.onEvalTrampoline else null;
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
    // Manual subscribe, NOT `RadioButton.bindGroup()` -- bindGroup calls the ASSERT-based
    // `Signal.subscribe` (spec.zig's Bind doc / c-abi.md §6: the C ABI must use the bool-returning
    // `trySubscribe`, never the assert-based path a real `bindX` calls, so a full signal is a status
    // code here, never a panic).
    if (!sn.body.u32.trySubscribe(&node.body.radiobutton.control, .visual)) {
        tree.last_error = cabi.PRISM_ERR_FULL;
        return null;
    }
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        sn.body.u32.unsubscribe(&node.body.radiobutton.control);
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}
pub export fn prism_radiobutton_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU32Fn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .radiobutton) return cabi.PRISM_ERR_KIND;
    // Reuses the existing usize-valued trampoline (Stepper/Pagination's shape) verbatim -- RadioButton's
    // own on_change is ALSO `fn(*Control, selected: usize, ctx) void`.
    node.u32_cb = fn_;
    node.body.radiobutton.on_change = if (fn_ != null) cabi.onU32ChangeTrampoline else null;
    return cabi.PRISM_OK;
}
pub export fn prism_radiobutton_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .radiobutton) return cabi.PRISM_ERR_KIND;
    const col = cabi.checkedEnum(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.body.radiobutton.fg = col;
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
    if (node.kind != .remotepane) return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // `setProjection` reconstructs synchronously into the pane's OWN fixed `[MAX_NODES]ReconNode` buffer
    // (each ReconNode copies its own name/id/value into inline storage) -- `bytes` need not outlive the
    // call, so no tree-owned copy is needed here (unlike the ctor's caps, which the control keeps).
    node.body.remotepane.setProjection(cabi.sliceOf(ptr, len));
    return cabi.PRISM_OK;
}
pub export fn prism_remotepane_is_truncated(c: ?*cabi.PrismControl, out_v: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .remotepane) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intFromBool(node.body.remotepane.isTruncated());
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
    if (node.kind != .scrollviewer) return cabi.PRISM_ERR_KIND;
    node.body.scrollviewer.setScroll(x, y);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollviewer_ensure_visible(c: ?*cabi.PrismControl, y: u16, h: u16) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .scrollviewer) return cabi.PRISM_ERR_KIND;
    node.body.scrollviewer.ensureVisible(y, h);
    return cabi.PRISM_OK;
}
pub export fn prism_scrollviewer_set_show_scrollbar(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .scrollviewer) return cabi.PRISM_ERR_KIND;
    node.body.scrollviewer.show_scrollbar = v != 0;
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
// KNOWN BUG WORKED AROUND, NOT FIXED (session-rag findings 20260626080253/080458): `Accordion.init` sets
// `sec._accordion = &acc` where `acc` is the function's OWN by-value-return local -- the returned
// Accordion settles at a DIFFERENT address once copied into `node.body.accordion`, so every section's
// `_accordion` back-pointer dangles unless fixed up. We re-point it at the real, stable storage right
// after construction -- the exact `TreeItem.fixup()` self-referential-pointer pattern this file's sibling
// `treeview.zig.txt` already uses for the same reason.
pub const PrismSectionDesc = extern struct {
    title_ptr: ?[*]const u8,
    title_len: usize,
    content: ?*cabi.PrismControl,
};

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
    var _seen0: std.ArrayListUnmanaged(?*cabi.PrismControl) = .empty;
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
    // The fixup (see this file's header comment): re-point every section's `_accordion` at the REAL,
    // stable `node.body.accordion` now that the value has settled at its final address.
    for (node.body.accordion.sections) |*sec| sec._accordion = &node.body.accordion;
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
/// `headerOnKey`/Enter-Space already does on the section's own header sub-control, addressed by index
/// instead (the section headers carry no `PrismControl` handle of their own to invoke through).
pub export fn prism_accordion_toggle(c: ?*cabi.PrismControl, index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .accordion) return cabi.PRISM_ERR_KIND;
    if (index >= node.body.accordion.sections.len) return cabi.PRISM_ERR_ARG;
    node.body.accordion.toggle(@intCast(index));
    return cabi.PRISM_OK;
}

/// Read section `index`'s current `expanded` state.
pub export fn prism_accordion_expanded(c: ?*cabi.PrismControl, index: u32, out_v: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .accordion) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    if (index >= node.body.accordion.sections.len) return cabi.PRISM_ERR_ARG;
    out.* = @intFromBool(node.body.accordion.sections[index].expanded);
    return cabi.PRISM_OK;
}
// ── TreeView (class C hand adapter, 01M1SZMYSK) — `[]TreeNode` is RECURSIVE (a node's `children` is
// itself a `[]TreeNode`) and `init` takes an ALLOCATOR (`!TreeView`, like `List`/`TableView`); neither
// shape has an ArgKind rendering. The wire descriptor is the FLATTENED pre-order, depth-tagged forest
// (`PrismTreeNodeDesc`) -- the same shape the native `.tree` projection already uses (core.TreeNodeDesc)
// -- rebuilt here into the real recursive tree via `buildForest`'s standard depth-stack parse. A node's
// `has_children` is never sent: it is IMPLICIT in the depth sequence (a node is a branch iff the row
// after it is strictly deeper), matching `TreeNode.isBranch()`'s own `children.len != 0` contract exactly.
pub const PrismTreeNodeDesc = extern struct {
    label_ptr: ?[*]const u8,
    label_len: usize,
    depth: u8,
    expanded: u8,
};

/// Parse `descs[start.*..]` into a real `[]TreeNode` forest at `depth`, consuming every row equal to
/// `depth` as a SIBLING and recursing on a run of deeper rows as that sibling's children (the child
/// group's own level is whatever depth its FIRST row actually carries -- gracefully absorbs any depth
/// jump instead of validating a strict +1 step, so a malformed input still parses to a deterministic,
/// crash-free tree rather than failing the whole construction). Every label + the returned slice itself
/// is arena-copied, so the produced forest outlives the call exactly like every other construction-time
/// copy (`cabi.copyToArena`'s doc).
fn buildForest(tree: *cabi.Tree, descs: []const PrismTreeNodeDesc, start: *usize, depth: u8) std.mem.Allocator.Error![]prism.TreeNode {
    const a = tree.arena.allocator();
    var list: std.ArrayListUnmanaged(prism.TreeNode) = .empty;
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
    var start: usize = 0;
    const roots = buildForest(tree, descs, &start, if (descs.len > 0) descs[0].depth else 0) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    // R3 (01M1TAHM6C): a malformed depth sequence (e.g. [0,2,1] -- a jump that skips a level) makes
    // `buildForest`'s recursion stop consuming rows it can't fit anywhere, silently DROPPING the rest of
    // `descs` rather than erroring -- `start` short of `descs.len` here is exactly that signature, for
    // ANY malformed sequence, not just this one example.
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
    if (node.kind != .treeview) return cabi.PRISM_ERR_KIND;
    node.body.treeview.setCursor(@intCast(row_index));
    return cabi.PRISM_OK;
}

/// The number of currently-VISIBLE rows (collapsed subtrees pruned) — `tv.rows.len`.
pub export fn prism_treeview_row_count(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .treeview) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(node.body.treeview.rows.len);
    return cabi.PRISM_OK;
}

/// Route one key through the control's OWN `on_key` directly (Up/Down move the cursor; Left/Right
/// collapse/expand or step to parent/first-child; Enter/Space toggle a branch) -- the same real
/// behavior `prism_tree_key`'s FocusRing would reach once focused, exposed per-control so a caller can
/// drive expand/collapse without first wiring `prism_tree_set_focus` (TreeView offers no INDEX-addressed
/// `setExpanded`, only a cursor-relative one, so this is the faithful mapping of what the control
/// actually offers).
pub export fn prism_treeview_key(c: ?*cabi.PrismControl, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .treeview) return cabi.PRISM_ERR_KIND;
    const k = std.math.cast(u21, key) orelse return cabi.PRISM_ERR_ARG;
    const consumed = node.control().on_key.?(node.control(), k);
    if (out_consumed) |o| o.* = @intFromBool(consumed);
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
    if (node.kind != .list) return cabi.PRISM_ERR_KIND;
    if (node.body.list.selected_sig != null) return cabi.PRISM_ERR_STATE;
    if (has_value == 0) {
        node.body.list.selected = null;
        node.control().invalidate(.visual);
        return cabi.PRISM_OK;
    }
    // N3 (01M1TAHM6C): `List.setSelected` CLAMPS an out-of-range index (its own documented native-Zig
    // contract, unchanged for that caller) -- the C ABI boundary picks the uniform ERR_ARG convention
    // instead (matching accordion/breadcrumb) rather than silently clamping across a language boundary.
    if (idx >= node.body.list.items.len) return cabi.PRISM_ERR_ARG;
    node.body.list.setSelected(@intCast(idx), confirm != 0);
    return cabi.PRISM_OK;
}

pub export fn prism_list_bind_selected(c: ?*cabi.PrismControl, sig_h: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .list) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(sig_h) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .u32) return cabi.PRISM_ERR_KIND;
    if (sn.tree != node.tree) return cabi.PRISM_ERR_ARG; // BUG-1 (01M1TAHM6C)
    var lst = &node.body.list;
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
    if (node.kind != .list) return cabi.PRISM_ERR_KIND;
    node.body.list.unbindSelected();
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

pub export fn prism_list_on_confirm(c: ?*cabi.PrismControl, fn_: ?cabi.PrismIndexFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .list) return cabi.PRISM_ERR_KIND;
    node.idx_cb = fn_;
    node.body.list.on_confirm = if (fn_ != null) cabi.onListConfirmTrampoline else null;
    return cabi.PRISM_OK;
}
// ── TableView (class C hand adapter, 01M1SZMYSK) — `init(alloc, columns, rows) !TableView` needs an
// ALLOCATOR (like List/TreeView). `rows` is `[]const []const []const u8` (row x cell); the wire shape is
// a FLAT `items_str`-style `(ptrs, lens, n)` triple with `n = rows_n * cols_n`, sliced into `cols_n`-wide
// row spans here (a `Column`'s own `title`/`width` fit `items_struct`'s vocabulary exactly, so
// `PrismTableColumnDesc` mirrors it by hand rather than pulling in the mechanical machinery for a single
// consumer). `Column.buttons` (a per-row embedded interactive Button, `CellButton{label,handler,cap,ctx,
// invoke_caps}`) is NOT wired here -- filed (01M1SZMYSK's remainder) as a distinct follow-on: it needs a
// per-CELL (row, AND column) ctx-carrying callback, a materially larger surface than every other control
// in this wave, and no consumer of a control-column exists yet to prove the shape against. Ctor,
// row/col cursor, sort-by-header, and key routing (Up/Down/Left/Right/Enter/'s') all work today.
pub const PrismTableColumnDesc = extern struct {
    title_ptr: ?[*]const u8,
    title_len: usize,
    width: u16,
};

pub export fn prism_tableview_new(
    t: ?*cabi.PrismTree,
    cols: ?[*]const PrismTableColumnDesc,
    cols_n: usize,
    cell_ptrs: ?[*]const ?[*]const u8,
    cell_lens: ?[*]const usize,
    cells_n: usize,
    rows_n: usize,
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
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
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

pub export fn prism_tableview_set_row_cursor(c: ?*cabi.PrismControl, row_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .tableview) return cabi.PRISM_ERR_KIND;
    node.body.tableview.setRowCursor(@intCast(row_index));
    return cabi.PRISM_OK;
}
pub export fn prism_tableview_click_header(c: ?*cabi.PrismControl, col_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .tableview) return cabi.PRISM_ERR_KIND;
    node.body.tableview.clickHeader(@intCast(col_index));
    return cabi.PRISM_OK;
}
/// Route one key through the control's own `on_key` (Up/Down move the row cursor, Left/Right move the
/// column cursor, Enter activates a control-column cell / 's' sorts on the cursor column).
pub export fn prism_tableview_key(c: ?*cabi.PrismControl, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .tableview) return cabi.PRISM_ERR_KIND;
    const k = std.math.cast(u21, key) orelse return cabi.PRISM_ERR_ARG;
    const consumed = node.control().on_key.?(node.control(), k);
    if (out_consumed) |o| o.* = @intFromBool(consumed);
    return cabi.PRISM_OK;
}
// ── Breadcrumb (class C hand adapter, 01M1SZMYSK) — `Segment{label, action: core.Action}` needs a
// per-item CAP + no ArgKind converts a wire cap into an Action's field; `Breadcrumb` also has NO
// on_key/on_pointer/widget of its own (confirmed from source: navigation is host-driven), so there is no
// path in the control itself that ever fires a segment's `action.handler` -- it is a genuinely unused
// field today. Rather than install a handler nothing would call through, `prism_breadcrumb_activate`
// below IS the host-driven activation seam: it cap-checks the segment DIRECTLY and fires the control's
// single registered `on_invoke` callback with the fired index -- the same "drive it the way an agent
// would" shape `prism_control_invoke` gives every other control, scoped to this control's per-item shape.
pub const PrismSegmentDesc = extern struct {
    label_ptr: ?[*]const u8,
    label_len: usize,
    cap: u16,
};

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
    if (node.kind != .breadcrumb) return cabi.PRISM_ERR_KIND;
    node.idx_cb = fn_;
    return cabi.PRISM_OK;
}

/// Navigate to segment `index`, cap-checked against `caps` (empty/NULL = PUBLIC only). Fires the
/// registered `on_invoke` callback with `index` on success.
pub export fn prism_breadcrumb_activate(c: ?*cabi.PrismControl, index: u32, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .breadcrumb) return cabi.PRISM_ERR_KIND;
    const bc = &node.body.breadcrumb;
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
// ── ContextMenu (class C hand adapter, 01M1SZMYSK) — TOP LEVEL ONLY: `menu.MenuItem.action` is a
// ctx-only `fn(ctx: ?*anyopaque) void` (no `*Control`, unlike every other action/callback shape in this
// ABI), so a per-item fire needs its OWN small arena-allocated `{node, index}` ctx record (`cabi.IdxCtx`)
// and a dedicated ctx-only trampoline (`cabi.contextMenuActionTrampoline`) rather than the generic action
// slots (`ContextMenu.activate` calls `action(ctx)` directly, bypassing `Control.actions`/
// `prism_control_invoke` entirely). Submenu CASCADE (`openSubmenu`/`closeSubmenu`, per-child cap
// attenuation) is FILED, not built: it needs caller-owned `child`/`child_items_buf` storage plus an
// `OverlayLayer` handle, and no C ABI surface exists for `OverlayLayer` at all today (CompletionPopup/
// Popup's own overlay use is entirely host/Zig-side) -- exposing one submenu level is not a small
// addition on top of this ctor, it is a second surface. `move`/`activate` (the highlight cursor + a
// cap-checked fire on the highlighted item) are the real, tested behavior exposed here.
pub const PrismMenuItemDesc = extern struct {
    label_ptr: ?[*]const u8,
    label_len: usize,
    cap: u16,
    is_separator: u8,
};

pub export fn prism_contextmenu_new(t: ?*cabi.PrismTree, items: ?[*]const PrismMenuItemDesc, items_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (items_n > 0 and items == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    // `node` is allocated FIRST (before the menu items, which need a stable *Node to close over) --
    // an arena allocation never moves, so this address is final even though `node.*` isn't written
    // until every item is built.
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const menu_items = tree.arena.allocator().alloc(prism.ContextMenuItem, items_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const ctxs = tree.arena.allocator().alloc(cabi.IdxCtx, items_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    var i: usize = 0;
    while (i < items_n) : (i += 1) {
        const d = items.?[i];
        ctxs[i] = .{ .node = node, .index = @intCast(i) };
        if (d.is_separator != 0) {
            menu_items[i] = .{ .menu_item = .{ .label = "", .separator = true } };
        } else {
            const label = cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len)) catch {
                tree.last_error = cabi.PRISM_ERR_OOM;
                return null;
            };
            menu_items[i] = .{
                .menu_item = .{ .label = label, .action = cabi.contextMenuActionTrampoline, .ctx = &ctxs[i] },
                .cap = d.cap,
            };
        }
    }
    node.* = .{ .kind = .contextmenu, .tree = tree, .body = .{ .contextmenu = prism.ContextMenu.init(menu_items) } };
    // Fixup (mirrors accordion.zig.txt's back-pointer fixup): ContextMenu.init's OWN `sem_nodes`/
    // `sem_kids`/`sem_actions`/`sem_names` are all self-referential (built at the LOCAL `self` init()
    // returned by value), so re-run it now that the value has settled at the REAL, stable
    // node.body.contextmenu -- confirmed via a real crash (01M1SZMYSK): ContextMenu alone often "got
    // lucky" (the stale addresses stayed readable), but adding a second control sharing the arena
    // reliably clobbered them into a segfault. See context_menu.zig's buildSemNodes doc comment.
    node.body.contextmenu.buildSemNodes();
    cabi.seedBuiltins(node);
    node.control().ctx = node;
    tree.node_list.append(tree.galloc, node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.last_error = cabi.PRISM_OK;
    return @ptrCast(node);
}

pub export fn prism_contextmenu_on_invoke(c: ?*cabi.PrismControl, fn_: ?cabi.PrismIndexFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .contextmenu) return cabi.PRISM_ERR_KIND;
    node.idx_cb = fn_;
    return cabi.PRISM_OK;
}

/// Move the highlight by `delta` (+1 down, -1 up; wraps, skips separators).
pub export fn prism_contextmenu_move(c: ?*cabi.PrismControl, delta: i32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .contextmenu) return cabi.PRISM_ERR_KIND;
    node.body.contextmenu.move(@intCast(delta));
    return cabi.PRISM_OK;
}
/// Activate the highlighted row under `caps` (empty/NULL = PUBLIC only) — fires `on_invoke` with its
/// index iff a cap-satisfying, selectable leaf's action ran. `out_fired` (may be NULL) reports whether it did.
pub export fn prism_contextmenu_activate(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize, out_fired: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .contextmenu) return cabi.PRISM_ERR_KIND;
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    const fired = node.body.contextmenu.activate(cabi.capSetOf(caps, n));
    if (out_fired) |o| o.* = @intFromBool(fired);
    return cabi.PRISM_OK;
}
/// The current highlight row index.
pub export fn prism_contextmenu_highlight(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .contextmenu) return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = @intCast(node.body.contextmenu.highlight);
    return cabi.PRISM_OK;
}
