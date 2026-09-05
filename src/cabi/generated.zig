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
        };
    }
};

pub export fn prism_control_set_invoke_caps(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .button and node.kind != .checkbox) return cabi.PRISM_ERR_KIND;
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, cabi.sliceOfU16(caps, n)) catch return cabi.PRISM_ERR_OOM;
    const held = node.invoke_caps_buf.items;
    switch (node.kind) {
        .button => node.body.button.invoke_caps = .{ .held = held },
        .checkbox => node.body.checkbox.invoke_caps = .{ .held = held },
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
    op.* = txt.ptr;
    ol.* = txt.len;
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_bind_text(c: ?*cabi.PrismControl, str_sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    if (node.kind != .textblock) return cabi.PRISM_ERR_KIND;
    const sn = cabi.signalOf(str_sig) orelse return cabi.PRISM_ERR_NULL;
    if (sn.kind != .str) return cabi.PRISM_ERR_KIND;
    var tb = &node.body.textblock;
    const ctrl = &tb.control;
    // Try the NEW signal FIRST — if it's already at PRISM_MAX_SUBS, nothing about the old binding is
    // touched (c-abi.md §6: PRISM_ERR_FULL at PRISM_MAX_SUBS).
    if (!sn.body.str.trySubscribe(ctrl, .measure)) return cabi.PRISM_ERR_FULL;
    if (tb.text_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.progressbar;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.value_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.slider;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.value_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.scrollbar;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.value_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.stepper;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.step_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.calendar;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u8.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.day_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.numericupdown;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.f32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.value_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.pagination;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.page_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.timepicker;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u8.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.hour_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.timepicker;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u8.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.minute_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.combobox;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .visual)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.index_sig) |old| old.unsubscribe(ctrl);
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
    var ctrl_holder = &node.body.tabcontrol;
    const ctrl = &ctrl_holder.control;
    if (!sn.body.u32.trySubscribe(ctrl, .measure)) return cabi.PRISM_ERR_FULL;
    if (ctrl_holder.selected_sig) |old| old.unsubscribe(ctrl);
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
    if (cols_n > 0 and cols_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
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
