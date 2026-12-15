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

pub const Kind = enum {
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
    themed,
};

pub const Node = struct {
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
    // New in ABI minor 3 (5.3, A1): the row-style, copy-writer and on_copied hooks of the three list kinds
    // (`prism_control_on_row_style` / `_on_copy` / `_on_copied`); the library hooks are `cabi.*Trampoline`s.
    row_style_cb: ?cabi.PrismRowStyleFn = null,
    copy_cb: ?cabi.PrismCopyFn = null,
    copied_cb: ?cabi.PrismCopiedFn = null,
    eval_cb: ?cabi.PrismEvalFn = null,
    // Repl's popup seam (c-abi.md §9b): `strlist_cb` parallels `eval_cb`'s pattern (a §4a PrismStrSink
    // instead of an out-buffer); `complete_cb` is a SEPARATE prism_eval_fn slot from `eval_cb` (on_complete
    // vs on_eval are two different hooks that happen to share one wire shape) so both can be wired at once.
    strlist_cb: ?cabi.PrismStrListFn = null,
    complete_cb: ?cabi.PrismEvalFn = null,
    /// The per-kind scratch that is not part of a control's body (the Repl's out-buffer, sink and popup,
    /// a ContextMenu's cascade): see `cabi.Extra`.
    extra: cabi.Extra = .none,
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
        textarea: prism.TextAreaTyped(4096),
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
        themed: prism.Themed,
    },

    /// This node's kind: the active tag of `body`, the ONE record of it (there is no parallel `kind` field
    /// to drift from the body, 01M970B9J).
    pub fn kind(self: *const Node) Kind {
        return std.meta.activeTag(self.body);
    }

    /// Switches on `body` ITSELF and takes the payload by
    /// POINTER. Both halves are load-bearing (01M2EYVG6):
    ///
    /// A switch on anything but the union left Zig no proof of `body`'s active tag, so every `self.body.<f>`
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
    ///     if (node.kind() != .repl) return cabi.PRISM_ERR_KIND;
    ///     ... node.body.repl ...          // and again, and again
    ///
    /// That guard tests a DERIVED value, so it proves nothing to the compiler about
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

    /// Free everything this node holds on the general allocator: its own buffers, every body `deinit()` the
    /// control declares (generated from the table: a `deinit` taking only `self`), and its `extra`. The
    /// record itself lives in the tree arena.
    pub fn deinit(self: *Node) void {
        const alloc = self.tree.galloc;
        self.str_buf.deinit(alloc);
        self.name_buf.deinit(alloc);
        self.id_buf.deinit(alloc);
        self.invoke_caps_buf.deinit(alloc);
        self.extra.deinit(alloc);
        switch (self.body) {
            .scrollviewer => |*p| p.deinit(),
            .treeview => |*p| p.deinit(),
            .tableview => |*p| p.deinit(),
            else => {},
        }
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
    // A Slider's and a NumericUpDown's are the caps its keyboard presents for `set_value` (01M970B8X).
    // ONE switch on `body` resolves the field to write (01M2F31M8: switching on the union makes the
    // active tag the switch's own premise, so each arm's pointer capture is proven and costs nothing); a
    // kind without the field is the error, so there is no second kind list to keep in step.
    const slot: *prism.CapSet = switch (node.body) {
        .button => |*p| &p.invoke_caps,
        .checkbox => |*p| &p.invoke_caps,
        .slider => |*p| &p.invoke_caps,
        .tag => |*p| &p.invoke_caps,
        .numericupdown => |*p| &p.invoke_caps,
        .radiobutton => |*p| &p.invoke_caps,
        .contextmenu => |*p| &p.invoke_caps,
        else => return cabi.PRISM_ERR_KIND,
    };
    if (n > 0 and caps == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u16, node.tree.galloc, &node.invoke_caps_buf, cabi.sliceOfU16(caps, n) catch |e| return cabi.statusOf(e)) catch return cabi.PRISM_ERR_OOM;
    slot.* = .{ .held = cabi.capsOf(node.invoke_caps_buf.items) };
    return cabi.PRISM_OK;
}

// ── TextBlock ───────────────────────────────────────────────────────────────────────────────────────
pub export fn prism_textblock_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (len > 0 and ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    }) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .textblock = undefined } };
    node.body = .{ .textblock = prism.TextBlock.init(label) };
    return cabi.commitNode(tree, node);
}
pub export fn prism_textblock_set_text(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    // R5 (cabi review 01M1SQ5S3P): a bound TextBlock's displayed text is the SIGNAL's value
    // (get_text reads through it) — a raw set_text here would silently write somewhere nobody reads,
    // which is worse than an error. Unbind first, or set through the signal.
    if (b.text.sig != null) return cabi.PRISM_ERR_STATE;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e)) catch return cabi.PRISM_ERR_OOM;
    b.text.local = node.str_buf.items;
    b.control.invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    const txt: []const u8 = b.text.get(null);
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
    // The new signal is subscribed first (`PRISM_ERR_FULL` at PRISM_MAX_SUBS leaves the old binding untouched,
    // c-abi.md §6) and re-binding the SAME signal must not unsubscribe it (BUG-C, 01M1T2JKAH): `tryBindOptional`.
    prism.tryBindOptional([]const u8, &b.text.sig, &b.control, &sn.body.str, .measure) catch return cabi.PRISM_ERR_FULL;
    // BUG-3 (cabi review 01M1SQ5S3P): the C ABI's bind bypasses the control's own `bindX` (which would
    // call `bindOptional` → `subscribe`, an error-returning path this status-code layer does not use — c-abi.md §6), so it
    // must invalidate by hand at the SAME level a real `bindX` would. Without this, a bind issued AFTER
    // the first `prism_tree_layout` rendered stale text until an unrelated change happened to mark the
    // tree dirty (Scheduler short-circuits a clean tree).
    b.control.invalidate(.measure);
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_unbind_text(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    b.unbindText();
    node.control().invalidate(.measure); // BUG-3 — see bind_text's comment
    return cabi.PRISM_OK;
}
pub export fn prism_textblock_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.textblock) orelse return cabi.PRISM_ERR_KIND;
    const col = std.enums.fromInt(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.control().style.fg = if (col == .default) null else col; // wire byte 0 (`default`) is the unset override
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
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    }) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .button = undefined } };
    // `Button.init` takes the actions slice at init: start empty, re-point on add_action/on_click — the
    // slice must point INTO the node (stable arena address).
    node.body = .{ .button = prism.Button.init(label, node.actions[0..0]) };
    return cabi.commitNode(tree, node);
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
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    }) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .checkbox = undefined } };
    node.body = .{ .checkbox = prism.Checkbox.init(label, checked != 0) };
    return cabi.commitNode(tree, node);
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
    out.* = @intFromBool(b.isChecked());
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
    const orient = std.enums.fromInt(prism.Orientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    // The node and its tracking slot first, then the children (01M970B8B): an OOM must not strand them parented.
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    }) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .stackpanel = undefined } };
    var sp = prism.StackPanel.init(kids);
    sp.orientation = orient;
    node.body = .{ .stackpanel = sp };
    return cabi.commitNode(tree, node);
}
pub export fn prism_border_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    // Validate, reserve the node and its tracking slot, and only then parent (01M970B8B): an OOM must not
    // strand the child `parented = true`.
    cabi.checkChild(tree, child_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_ctrl = cabi.parentOneChild(tree, child_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .border = undefined } };
    node.body = .{ .border = prism.Border.init(child_ctrl) };
    return cabi.commitNode(tree, node);
}
pub export fn prism_border_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.border) orelse return cabi.PRISM_ERR_KIND;
    const col = std.enums.fromInt(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.control().style.fg = if (col == .default) null else col; // wire byte 0 (`default`) is the unset override
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

// ── avatar ──
pub export fn prism_avatar_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const initials = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .avatar = prism.Avatar.init(initials) } };
    return cabi.commitNode(tree, node);
}

// ── spinner ──
pub export fn prism_spinner_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .spinner = prism.Spinner.init() } };
    return cabi.commitNode(tree, node);
}

// ── progressbar ──
pub export fn prism_progressbar_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const name = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .progressbar = prism.ProgressBar.init(name) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_progressbar_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.progressbar) orelse return cabi.PRISM_ERR_KIND;
    if (b.range.b.sig != null) return cabi.PRISM_ERR_STATE;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.f32.value), &b.range.b.sig, &b.control, &sn.body.f32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    const _body = prism.Slider.initRange(min, max, step, value) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .slider = _body } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_slider_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.slider) orelse return cabi.PRISM_ERR_KIND;
    if (b.range.b.sig != null) return cabi.PRISM_ERR_STATE;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.f32.value), &b.range.b.sig, &b.control, &sn.body.f32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    const orientation_v = std.enums.fromInt(prism.ScrollBarOrientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .scrollbar = prism.ScrollBar.init(orientation_v) } };
    return cabi.commitNode(tree, node);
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.f32.value), &b.value_sig, &b.control, &sn.body.f32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    if (@as(usize, current) >= @max(@as(usize, step_count), 1)) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .stepper = prism.Stepper.init(@as(usize, step_count), @as(usize, current)) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_stepper_set_current(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.stepper) orelse return cabi.PRISM_ERR_KIND;
    if (b.idx.b.sig != null) return cabi.PRISM_ERR_STATE;
    if (v >= b.idx.count) return cabi.PRISM_ERR_ARG;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u32.value), &b.idx.b.sig, &b.control, &sn.body.u32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_stepper_unbind_step(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.stepper) orelse return cabi.PRISM_ERR_KIND;
    b.unbindStep();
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
    const _body = prism.Calendar.init(year, month) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .calendar = _body } };
    return cabi.commitNode(tree, node);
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u8.value), &b.day.sig, &b.control, &sn.body.u8, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    cabi.checkChildSeen(tree, &_seen0, child_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const title = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_c = cabi.parentOneChild(tree, child_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .groupbox = prism.GroupBox.init(title, child_c) } };
    return cabi.commitNode(tree, node);
}

// ── mount ──
pub export fn prism_mount_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    if (child_h) |_ch| {
        cabi.checkChildSeen(tree, &_seen0, _ch) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_c: ?*prism.Control = if (child_h) |ch| (cabi.parentOneChild(tree, ch) catch unreachable) else null;
    node.* = .{ .tree = tree, .body = .{ .mount = prism.Mount.init(child_c) } };
    return cabi.commitNode(tree, node);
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
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch unreachable) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .canvas = prism.Canvas.init(children_kids) } };
    return cabi.commitNode(tree, node);
}

// ── splitview ──
pub export fn prism_splitview_new(t: ?*cabi.PrismTree, first_h: ?*cabi.PrismControl, second_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, first_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    cabi.checkChildSeen(tree, &_seen0, second_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const first_c = cabi.parentOneChild(tree, first_h) catch unreachable;
    const second_c = cabi.parentOneChild(tree, second_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .splitview = prism.SplitView.init(first_c, second_c) } };
    return cabi.commitNode(tree, node);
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
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .windowleaf = prism.WindowLeaf.fromRaw(handle, incarnation) } };
    return cabi.commitNode(tree, node);
}

// ── tag ──
pub export fn prism_tag_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .tag = prism.Tag.init(label) } };
    return cabi.commitNode(tree, node);
}

// ── separator ──
pub export fn prism_separator_new(t: ?*cabi.PrismTree, orientation: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const orientation_v = std.enums.fromInt(prism.Orientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .separator = prism.Separator.init(orientation_v) } };
    return cabi.commitNode(tree, node);
}

// ── badge ──
pub export fn prism_badge_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const text = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .badge = prism.Badge.init(text) } };
    return cabi.commitNode(tree, node);
}

// ── tooltip ──
pub export fn prism_tooltip_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const text = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .tooltip = prism.Tooltip.init(text) } };
    return cabi.commitNode(tree, node);
}

// ── numericupdown ──
pub export fn prism_numericupdown_new(t: ?*cabi.PrismTree, min: f32, max: f32, step: f32, value: f32) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const _body = prism.NumericUpDown.initRange(min, max, step, value) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .numericupdown = _body } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_numericupdown_set_value(c: ?*cabi.PrismControl, v: f32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.numericupdown) orelse return cabi.PRISM_ERR_KIND;
    if (b.range.b.sig != null) return cabi.PRISM_ERR_STATE;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.f32.value), &b.range.b.sig, &b.control, &sn.body.f32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    if (@as(usize, current) >= @max(@as(usize, page_count), 1)) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .pagination = prism.Pagination.init(@as(usize, page_count), @as(usize, current)) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_pagination_set_page(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.pagination) orelse return cabi.PRISM_ERR_KIND;
    if (b.idx.b.sig != null) return cabi.PRISM_ERR_STATE;
    if (v >= b.idx.count) return cabi.PRISM_ERR_ARG;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u32.value), &b.idx.b.sig, &b.control, &sn.body.u32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_pagination_unbind_page(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.pagination) orelse return cabi.PRISM_ERR_KIND;
    b.unbindPage();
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
    const _body = prism.DatePicker.init(year, month, day) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .datepicker = _body } };
    return cabi.commitNode(tree, node);
}

// ── card ──
pub export fn prism_card_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    cabi.checkChildSeen(tree, &_seen0, child_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const title = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_c = cabi.parentOneChild(tree, child_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .card = prism.Card.init(title, child_c) } };
    return cabi.commitNode(tree, node);
}

// ── expander ──
pub export fn prism_expander_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, content_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    cabi.checkChildSeen(tree, &_seen0, content_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const title = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const content_c = cabi.parentOneChild(tree, content_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .expander = prism.Expander.init(title, content_c) } };
    return cabi.commitNode(tree, node);
}

// ── popup ──
pub export fn prism_popup_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    cabi.checkChildSeen(tree, &_seen0, child_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child_c = cabi.parentOneChild(tree, child_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .popup = prism.Popup.init(child_c) } };
    return cabi.commitNode(tree, node);
}

// ── dockpanel ──
pub export fn prism_dockpanel_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch unreachable) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .dockpanel = prism.DockPanel.init(children_kids) } };
    return cabi.commitNode(tree, node);
}

// ── uniformgrid ──
pub export fn prism_uniformgrid_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch unreachable) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .uniformgrid = prism.UniformGrid.init(children_kids) } };
    return cabi.commitNode(tree, node);
}

// ── wrappanel ──
pub export fn prism_wrappanel_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch unreachable) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .wrappanel = prism.WrapPanel.init(children_kids) } };
    return cabi.commitNode(tree, node);
}

// ── rebar ──
pub export fn prism_rebar_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch unreachable) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .rebar = prism.Rebar.init(children_kids) } };
    return cabi.commitNode(tree, node);
}

// ── toolbar ──
pub export fn prism_toolbar_new(t: ?*cabi.PrismTree, children: ?[*]const ?*cabi.PrismControl, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    var _seen0: std.ArrayList(?*cabi.PrismControl) = .empty;
    defer _seen0.deinit(tree.galloc);
    {
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids = cabi.parentChildren(tree, cabi.sliceOfControls(children, n) catch unreachable) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .toolbar = prism.ToolBar.init(children_kids) } };
    return cabi.commitNode(tree, node);
}

// ── tilebox ──
pub export fn prism_tilebox_new(t: ?*cabi.PrismTree, orientation: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const orientation_v = std.enums.fromInt(prism.TileOrientation, orientation) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .tilebox = prism.TileBox.init(orientation_v) } };
    return cabi.commitNode(tree, node);
}

// ── image ──
pub export fn prism_image_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const alt = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .image = prism.Image.init(alt) } };
    return cabi.commitNode(tree, node);
}

// ── timepicker ──
pub export fn prism_timepicker_new(t: ?*cabi.PrismTree, hour: u8, minute: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (hour > 23) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    if (minute > 59) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .timepicker = prism.TimePicker.init(hour, minute) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_timepicker_set_hour(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    if (b.hour.sig != null) return cabi.PRISM_ERR_STATE;
    if (v > 23) return cabi.PRISM_ERR_ARG;
    b.setHour(v);
    return cabi.PRISM_OK;
}
pub export fn prism_timepicker_set_minute(c: ?*cabi.PrismControl, v: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.timepicker) orelse return cabi.PRISM_ERR_KIND;
    if (b.minute.sig != null) return cabi.PRISM_ERR_STATE;
    if (v > 59) return cabi.PRISM_ERR_ARG;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u8.value), &b.hour.sig, &b.control, &sn.body.u8, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u8.value), &b.minute.sig, &b.control, &sn.body.u8, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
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
    const selected_v = std.enums.fromInt(prism.Color, selected) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .colorpicker = prism.ColorPicker.init(selected_v) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_colorpicker_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismU8EnumFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.colorpicker) orelse return cabi.PRISM_ERR_KIND;
    node.u8enum_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onU8EnumChangeTrampoline(cabi.CallbackEnum(prism.ColorPicker, "on_change")) else null;
    return cabi.PRISM_OK;
}

// ── combobox ──
pub export fn prism_combobox_new(t: ?*cabi.PrismTree, ptr: ?[*]const u8, len: usize, items_ptrs: ?[*]const ?[*]const u8, items_lens: ?[*]const usize, items_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    _ = cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    if (items_n > 0 and (items_ptrs == null or items_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const name = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const items = cabi.copyStrArray(tree, items_ptrs, items_lens, items_n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .combobox = prism.ComboBox.initNamed(name, items) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_combobox_set_index(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.combobox) orelse return cabi.PRISM_ERR_KIND;
    if (b.index.sig != null) return cabi.PRISM_ERR_STATE;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u32.value), &b.index.sig, &b.control, &sn.body.u32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_combobox_unbind_index(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.combobox) orelse return cabi.PRISM_ERR_KIND;
    b.unbindIndex();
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
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const candidates = cabi.copyStrArray(tree, candidates_ptrs, candidates_lens, candidates_n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .completionpopup = prism.CompletionPopup.init(candidates) } };
    return cabi.commitNode(tree, node);
}

// ── statusbar ──
pub export fn prism_statusbar_new(t: ?*cabi.PrismTree, panes_ptrs: ?[*]const ?[*]const u8, panes_lens: ?[*]const usize, panes_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (panes_n > 0 and (panes_ptrs == null or panes_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const panes = cabi.copyStrArray(tree, panes_ptrs, panes_lens, panes_n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .statusbar = prism.StatusBar.init(panes) } };
    return cabi.commitNode(tree, node);
}

// ── propertygrid ──
pub export fn prism_propertygrid_new(t: ?*cabi.PrismTree, rows_ptr: ?[*]const PrismPropertyRow, rows_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (rows_n > 0 and rows_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (rows_n > 0) {
        var _i0: usize = 0;
        while (_i0 < rows_n) : (_i0 += 1) {
            const _d0 = rows_ptr.?[_i0];
            _ = cabi.sliceOf(_d0.name_ptr, _d0.name_len) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
            _ = cabi.sliceOf(_d0.value_ptr, _d0.value_len) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const rows = tree.arena.allocator().alloc(prism.PropertyRow, rows_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < rows_n) : (_i += 1) {
            const _d = rows_ptr.?[_i];
            rows[_i] = .{
                .name = cabi.copyToArena(tree, cabi.sliceOf(_d.name_ptr, _d.name_len) catch unreachable) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
                .value = cabi.copyToArena(tree, cabi.sliceOf(_d.value_ptr, _d.value_len) catch unreachable) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
            };
        }
    }
    node.* = .{ .tree = tree, .body = .{ .propertygrid = prism.PropertyGrid.init(rows) } };
    return cabi.commitNode(tree, node);
}

// ── richtext ──
pub export fn prism_richtext_new(t: ?*cabi.PrismTree, runs_ptr: ?[*]const PrismRichTextRun, runs_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (runs_n > 0 and runs_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (runs_n > 0) {
        var _i0: usize = 0;
        while (_i0 < runs_n) : (_i0 += 1) {
            const _d0 = runs_ptr.?[_i0];
            _ = cabi.sliceOf(_d0.text_ptr, _d0.text_len) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
            _ = std.enums.fromInt(prism.Color, _d0.fg) orelse {
                tree.last_error = cabi.PRISM_ERR_ARG;
                return null;
            };
            _ = std.enums.fromInt(prism.Color, _d0.bg) orelse {
                tree.last_error = cabi.PRISM_ERR_ARG;
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const runs = tree.arena.allocator().alloc(prism.RichTextRun, runs_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < runs_n) : (_i += 1) {
            const _d = runs_ptr.?[_i];
            runs[_i] = .{
                .text = cabi.copyToArena(tree, cabi.sliceOf(_d.text_ptr, _d.text_len) catch unreachable) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
                .fg = if (_d.fg == 0) null else std.enums.fromInt(prism.Color, _d.fg) orelse unreachable,
                .bg = if (_d.bg == 0) null else std.enums.fromInt(prism.Color, _d.bg) orelse unreachable,
            };
        }
    }
    node.* = .{ .tree = tree, .body = .{ .richtext = prism.RichText.init(runs) } };
    return cabi.commitNode(tree, node);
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
    if (pages_n > 0 and pages_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (pages_n > 0) {
        var _i0: usize = 0;
        while (_i0 < pages_n) : (_i0 += 1) {
            const _d0 = pages_ptr.?[_i0];
            _ = cabi.sliceOf(_d0.title_ptr, _d0.title_len) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
            cabi.checkChildSeen(tree, &_seen0, _d0.content) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const pages = tree.arena.allocator().alloc(prism.TabPage, pages_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < pages_n) : (_i += 1) {
            const _d = pages_ptr.?[_i];
            pages[_i] = .{
                .title = cabi.copyToArena(tree, cabi.sliceOf(_d.title_ptr, _d.title_len) catch unreachable) catch {
                    tree.last_error = cabi.PRISM_ERR_OOM;
                    return null;
                },
                .content = undefined,
            };
        }
    }
    {
        var _i: usize = 0;
        while (_i < pages_n) : (_i += 1) {
            const _d = pages_ptr.?[_i];
            pages[_i].content = cabi.parentOneChild(tree, _d.content) catch unreachable;
        }
    }
    node.* = .{ .tree = tree, .body = .{ .tabcontrol = prism.TabControl.init(pages) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_tabcontrol_set_selected(c: ?*cabi.PrismControl, v: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tabcontrol) orelse return cabi.PRISM_ERR_KIND;
    if (b.selected.sig != null) return cabi.PRISM_ERR_STATE;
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
    // BUG-C (01M1T2JKAH): the new signal is subscribed first (`PRISM_ERR_FULL` leaves the old binding
    // intact) and re-binding the SAME signal must not unsubscribe it: both are `tryBindOptional`'s contract.
    prism.tryBindOptional(@TypeOf(sn.body.u32.value), &b.selected.sig, &b.control, &sn.body.u32, .measure) catch return cabi.PRISM_ERR_FULL;
    b.control.invalidate(.measure);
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
    if (cols_n > 0 and cols_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    {
        var _i0: usize = 0;
        while (_i0 < cols_n) : (_i0 += 1) {
            const _d0 = cols_ptr.?[_i0];
            _ = cabi.trackFromDesc(_d0.kind, _d0.v) orelse {
                tree.last_error = cabi.PRISM_ERR_ARG;
                return null;
            };
        }
    }
    if (rows_n > 0 and rows_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    {
        var _i0: usize = 0;
        while (_i0 < rows_n) : (_i0 += 1) {
            const _d0 = rows_ptr.?[_i0];
            _ = cabi.trackFromDesc(_d0.kind, _d0.v) orelse {
                tree.last_error = cabi.PRISM_ERR_ARG;
                return null;
            };
        }
    }
    {
        const _cs0 = cabi.sliceOfControls(children, n) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        var _ci0: usize = 0;
        while (_ci0 < _cs0.len) : (_ci0 += 1) {
            cabi.checkChildSeen(tree, &_seen0, _cs0[_ci0]) catch |e| {
                tree.last_error = cabi.statusOf(e);
                return null;
            };
        }
    }
    if (placement_n > 0 and placement_ptr == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    var _scratch = std.heap.ArenaAllocator.init(tree.galloc);
    defer _scratch.deinit();
    const cols = _scratch.allocator().alloc(prism.Track, cols_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < cols_n) : (_i += 1) {
            const _d = cols_ptr.?[_i];
            cols[_i] = cabi.trackFromDesc(_d.kind, _d.v) orelse unreachable;
        }
    }
    const rows = _scratch.allocator().alloc(prism.Track, rows_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    {
        var _i: usize = 0;
        while (_i < rows_n) : (_i += 1) {
            const _d = rows_ptr.?[_i];
            rows[_i] = cabi.trackFromDesc(_d.kind, _d.v) orelse unreachable;
        }
    }
    const children_kids = cabi.recoverChildren(_scratch.allocator(), cabi.sliceOfControls(children, n) catch unreachable) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const placement = _scratch.allocator().alloc(prism.GridPos, placement_n) catch {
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
    _ = prism.Grid.init(cols, rows, children_kids, placement) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const cols_a = tree.arena.allocator().dupe(prism.Track, cols) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const rows_a = tree.arena.allocator().dupe(prism.Track, rows) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const children_kids_a = tree.arena.allocator().dupe(*prism.Control, children_kids) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const placement_a = tree.arena.allocator().dupe(prism.GridPos, placement) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const _body = prism.Grid.init(cols_a, rows_a, children_kids_a, placement_a) catch unreachable; // accepted a moment ago on identical values
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    cabi.markParented(cabi.sliceOfControls(children, n) catch unreachable);
    node.* = .{ .tree = tree, .body = .{ .grid = _body } };
    return cabi.commitNode(tree, node);
}
// ── TextInput (class B, 01M1ST0DP) — TextInputTyped(256), the barrel default ──────────────────────────
pub export fn prism_textinput_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .textinput = prism.TextInput.init() } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_textinput_set_text(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // TextInput.setText silently CLAMPS an over-capacity write (an inline [256]u8 buffer) -- the c-abi
    // boundary prefers an explicit status over a silent truncation (c-abi.md §7), so the cap is checked
    // HERE, before the real setText ever runs.
    if (len > b.buf.len) return cabi.PRISM_ERR_ARG;
    b.setText(cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e));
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
    return cabi.bindOutbound(node, sig, b);
}
pub export fn prism_textinput_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    return cabi.unbindOutbound(b);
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
pub export fn prism_textinput_set_fg(c: ?*cabi.PrismControl, color: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.textinput) orelse return cabi.PRISM_ERR_KIND;
    const col = std.enums.fromInt(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.control().style.fg = if (col == .default) null else col; // wire byte 0 (`default`) is the unset override
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
// ── TextArea (class B, 01M1ST0DP) — TextAreaTyped(4096), the barrel default ─────────────────────────
pub export fn prism_textarea_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .textarea = prism.TextArea.init() } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_textarea_set_text(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    const text = cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e);
    b.setText(text) catch return cabi.PRISM_ERR_ARG; // over PRISM_TEXTAREA_CAP bytes: nothing changes
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_get_text(c: ?*cabi.PrismControl, out_ptr: ?*?[*]const u8, out_len: ?*usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    const op = out_ptr orelse return cabi.PRISM_ERR_NULL;
    const ol = out_len orelse return cabi.PRISM_ERR_NULL;
    const txt = b.slice();
    op.* = if (txt.len > 0) txt.ptr else null; // an empty result's ptr is NULL (header_preamble conventions)
    ol.* = txt.len;
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    return cabi.bindOutbound(node, sig, b);
}
pub export fn prism_textarea_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    return cabi.unbindOutbound(b);
}
pub export fn prism_textarea_on_change(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    node.str_cb = fn_;
    b.on_change = if (fn_ != null) cabi.onStrChangeTrampoline else null;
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
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
pub export fn prism_textarea_append_line(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.textarea) orelse return cabi.PRISM_ERR_KIND;
    const text = cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e);
    b.appendLine(text);
    return cabi.PRISM_OK;
}
// ── Console (class B, 01M1ST0DP) — ConsoleTyped(64, 256, 256), the barrel default ─────────────────────
pub export fn prism_console_new(t: ?*cabi.PrismTree) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .console = prism.Console.init() } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_console_append(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.append(cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e));
    return cabi.PRISM_OK;
}
pub export fn prism_console_appendline(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.console) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.appendLine(cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e));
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
    // Returns a slice DIRECTLY into the ring's own storage (no scratch copy, mirroring TextBlock's
    // get_text) -- valid until the ring evicts this slot (max_lines further appendLine/appendLine-via-
    // append-then-flush calls), a narrower but explicit staleness window than the tree-wide "next
    // non-get call" rule, inherent to a fixed-capacity ring.
    const line = b.lineSlice(@intCast(index)) orelse return cabi.PRISM_ERR_ARG;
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
    // so it cannot be used to CONTINUE one). A no-op when no line is partial: it never adds a line.
    b.flush();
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
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e)) catch return cabi.PRISM_ERR_OOM;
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
// `CompletionPopup` Node ONCE (on the first registration) and wires `repl.popup` to it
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
    // The repl-only scratch (`cabi.ReplExtra`: the eval out-buffer, the candidates sink, the owned popup)
    // lives in `node.extra`, so the trampolines reach it without an unwrap (01M970B9J).
    const out_buf = tree.arena.allocator().alloc(u8, cabi.PRISM_EVAL_OUT_CAP) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .repl = prism.Repl.init() }, .extra = .{ .repl = .{ .eval_out_buf = out_buf, .sink = .{ .alloc = tree.galloc } } } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_repl_append(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.append(cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e));
    return cabi.PRISM_OK;
}
pub export fn prism_repl_appendline(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    b.appendLine(cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e));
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
    cabi.replaceBuf(u8, node.tree.galloc, &node.str_buf, cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e)) catch return cabi.PRISM_ERR_OOM;
    b.setPrompt(node.str_buf.items); // invalidates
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
    const entry = b.histSlice(@intCast(index)) orelse return cabi.PRISM_ERR_ARG;
    op.* = if (entry.len > 0) entry.ptr else null;
    ol.* = entry.len;
    return cabi.PRISM_OK;
}
pub export fn prism_repl_bind_output(c: ?*cabi.PrismControl, sig: ?*cabi.PrismSignal) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    return cabi.bindOutbound(node, sig, b);
}
pub export fn prism_repl_unbind_output(c: ?*cabi.PrismControl) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    return cabi.unbindOutbound(b);
}
pub export fn prism_repl_on_eval(c: ?*cabi.PrismControl, fn_: ?cabi.PrismEvalFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    node.eval_cb = fn_;
    b.on_eval = if (fn_ != null) cabi.onEvalTrampoline else null;
    return cabi.PRISM_OK;
}

/// Wire (non-NULL) or unwire (NULL) the popup-completion seam. Wiring allocates a Repl-owned
/// `CompletionPopup` Node on FIRST registration only (arena-owned, reused forever after; the
/// `cabi.StrSinkNode` is born with the Repl, in `node.extra`); unwiring closes an open popup (if any) and detaches the seam, leaving both allocated
/// for a later re-wire. The close is `Repl.closePopup` — a removal from `tree.overlay`, which is the
/// whole close because the popup's open-state IS its overlay membership (01M28TBWV): a re-wired Repl never
/// routes keys to a popup the unwire left behind (01M28T85G BUG 5). `PRISM_ERR_STATE` from inside this
/// Repl's own `on_candidates` callback (its sink is open): the Tab in flight still owns the seam it is
/// about to show its result in, so it can be neither torn down nor re-pointed under it (01M28T85G BUG 4).
pub export fn prism_repl_on_candidates(c: ?*cabi.PrismControl, fn_: ?cabi.PrismStrListFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.repl) orelse return cabi.PRISM_ERR_KIND;
    const tree = node.tree;
    const rx = &node.extra.repl;
    if (rx.sink.open) return cabi.PRISM_ERR_STATE;
    if (fn_ != null) {
        if (rx.popup_node == null) {
            const popup = tree.arena.allocator().create(Node) catch return cabi.PRISM_ERR_OOM;
            // Born `parented` (c-abi.md §9b): the popup lives only in the overlay, so no layout
            // constructor may adopt it into the main tree (01M28T85G BUG 7).
            popup.* = .{ .tree = tree, .body = .{ .completionpopup = prism.CompletionPopup.init(&.{}) }, .extra = .repl_popup, .parented = true };
            cabi.seedBuiltins(popup);
            popup.control().ctx = popup;
            tree.node_list.append(tree.galloc, popup) catch return cabi.PRISM_ERR_OOM;
            rx.popup_node = popup;
        }
        node.strlist_cb = fn_;
        b.on_candidates = cabi.onCandidatesTrampoline;
        b.popup = .{ .popup = &rx.popup_node.?.body.completionpopup, .layer = &tree.overlay };
    } else {
        b.closePopup(); // removal from the overlay = the whole close (see the doc above)
        node.strlist_cb = null;
        b.on_candidates = null;
        b.popup = null;
    }
    return cabi.PRISM_OK;
}

/// The Repl-owned popup's handle — adopt it once, before any generic `prism_tree_overlay_top`/`_hit_test`
/// can surface it (c-abi.md §9b). `PRISM_ERR_STATE` while `prism_repl_on_candidates` has never wired the
/// seam.
pub export fn prism_repl_popup(c: ?*cabi.PrismControl) callconv(.c) ?*cabi.PrismControl {
    const node = cabi.nodeOf(c) orelse return null;
    if (node.bodyOf(.repl) == null) {
        node.tree.last_error = cabi.PRISM_ERR_KIND;
        return null;
    }
    const popup = node.extra.repl.popup_node orelse {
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
    // Tab (popup seam) pushes/removes the Repl-owned popup through the core Zig OverlayLayer API
    // DIRECTLY (repl.zig's onKeystroke) -- no before/after compare needed: `OverlayLayer.push`/`remove` bump
    // the layer's own generation (01M28PCSY finding 5), so this is picked up automatically.
    return cabi.routeOwnKey(node, key, out_consumed);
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
    const label = cabi.copyToArena(tree, cabi.sliceOf(ptr, len) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    }) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .radiobutton = prism.RadioButton.init(label, @as(usize, index), &sn.body.u32) } };
    // The body was just WRITTEN, so its tag is known here; `bodyOf(...).?` re-states that as a proven
    // pointer so the accesses below cost nothing (01M2F31M8 -- an unproven `node.body.radiobutton` is a
    // whole-union stack copy per access in Debug).
    const b = node.bodyOf(.radiobutton).?;
    // Manual subscribe, NOT `RadioButton.bindGroup()` -- bindGroup calls the error-returning
    // `Signal.subscribe` (spec.zig's Bind doc / c-abi.md §6: the C ABI must use the bool-returning
    // `trySubscribe`, never the error-union path a real `bindX` calls, so a full signal is a status
    // code here, never a Zig error escaping the ABI).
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
    _ = node.bodyOf(.radiobutton) orelse return cabi.PRISM_ERR_KIND;
    const col = std.enums.fromInt(prism.Color, color) orelse return cabi.PRISM_ERR_ARG;
    node.control().style.fg = if (col == .default) null else col; // wire byte 0 (`default`) is the unset override
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
// ── RemotePane (class D, 01M1ST0E4) ─────────────────────────────────────────────────────────────────
pub export fn prism_remotepane_new(t: ?*cabi.PrismTree, handle: u32, caps: ?[*]const u16, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    // `RemotePane.init` takes `core.CapSet` (a `[]const u16` VALUE, held for the control's lifetime) --
    // copy into the tree's arena FIRST (construction-time, set-once, never mutated after -- the same
    // convention as a construction-time string/children array, not the mutable general-buffer path
    // `prism_control_set_invoke_caps` uses for a REPEATEDLY-settable cap set).
    const caps_copy = tree.arena.allocator().dupe(u16, cabi.sliceOfU16(caps, n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    }) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .remotepane = prism.RemotePane.init(handle, .{ .held = cabi.capsOf(caps_copy) }) } };
    return cabi.commitNode(tree, node);
}
pub export fn prism_remotepane_set_projection(c: ?*cabi.PrismControl, ptr: ?[*]const u8, len: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.remotepane) orelse return cabi.PRISM_ERR_KIND;
    if (len > 0 and ptr == null) return cabi.PRISM_ERR_NULL;
    // `setProjection` reconstructs synchronously into the pane's OWN fixed `[MAX_NODES]ReconNode` buffer
    // (each ReconNode copies its own name/id/value into inline storage) -- `bytes` need not outlive the
    // call, so no tree-owned copy is needed here (unlike the ctor's caps, which the control keeps).
    b.setProjection(cabi.sliceOf(ptr, len) catch |e| return cabi.statusOf(e));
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
    // Validate, reserve the node and its tracking slot, and only then parent (01M970B8B): an OOM must not
    // strand the child `parented = true`.
    cabi.checkChild(tree, child_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const child = cabi.parentOneChild(tree, child_h) catch unreachable;
    // ScrollViewer.init is INFALLIBLE (`fn init(alloc, child) ScrollViewer`, no `!`) -- the task
    // hypothesis of a `PRISM_ERR_OOM` ctor path was wrong; there is none. The allocator is the tree's
    // GENERAL allocator (`tree.galloc`), NOT the arena: `scratch` (the off-screen child-render Surface)
    // is grown/replaced across frames exactly like every other MUTABLE tree-owned buffer (c-abi.md §3),
    // and an arena bump-allocator would never reclaim a stale scratch on resize, ballooning per frame.
    node.* = .{ .tree = tree, .body = .{ .scrollviewer = prism.ScrollViewer.init(tree.galloc, child) } };
    return cabi.commitNode(tree, node);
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
// `Accordion.init` writes `header_ctrl`/`_index` INTO the slice in place, which no existing
// ArgKind produces (`items_struct` already allocates via `.alloc()`, which IS mutable — the real gap was
// never immutability, it was Accordion's OWN back-pointer bug below). `sections`/`single_expand` (a real
// `bool`, not a wire `u8` any ArgKind converts) have no accurate mechanical rendering, so this is a hand
// adapter exactly like class B/D, reusing `items_struct`'s per-field conversion BY HAND (title: str,
// content: child) since Section's shape matches PropertyRow/TabPage's exactly.
//
// THE BACK-POINTER (session-rag findings 20260626080253/080458): `Accordion.init` returns by value, so it
// leaves `sec._accordion` null; the core seats it on every `children()` walk (01M28T85G), which covers
// everything after the first layout; the one seat below, at the node's stable address, covers a caller that
// drives a header verb (`prism_control_invoke`) or key before any layout has walked the tree.
//
// `PrismSectionDesc` is generated from spec.zig's `accordion` ctor row, never declared here (01M28HAJA).
pub export fn prism_accordion_new(t: ?*cabi.PrismTree, sections: ?[*]const PrismSectionDesc, sections_n: usize, single_expand: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (sections_n > 0 and sections == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    // Accordion's own `_children_buf` is fixed at `prism.AccordionMaxSections * 2`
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
        const d = sections.?[i];
        // A NULL title with a count is NULL (01M970B8B), caught here with every other check, before any
        // section's content parents.
        _ = cabi.sliceOf(d.title_ptr, d.title_len) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        cabi.checkChildSeen(tree, &_seen0, d.content) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
    }
    // Reserve the node and its tracking slot, and do every allocation, BEFORE the first content parents
    // (01M970B8B): an OOM past this point would strand parented children.
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const secs = tree.arena.allocator().alloc(prism.AccordionSection, sections_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    i = 0;
    while (i < sections_n) : (i += 1) {
        const d = sections.?[i];
        const title = cabi.copyToArena(tree, cabi.sliceOf(d.title_ptr, d.title_len) catch unreachable) catch {
            tree.last_error = cabi.PRISM_ERR_OOM;
            return null;
        };
        secs[i] = .{ .title = title, .content = undefined };
    }
    i = 0;
    while (i < sections_n) : (i += 1) {
        secs[i].content = cabi.parentOneChild(tree, sections.?[i].content) catch unreachable;
    }
    const acc = prism.Accordion.init(secs, single_expand != 0) catch |e| {
        tree.last_error = cabi.statusOf(e); // TooManySections: the count check above already refused it
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .accordion = acc } };
    const b = node.bodyOf(.accordion).?; // just written above; a proven pointer (01M2F31M8)
    // See this file's header comment: seat every section's `_accordion` at the REAL, stable
    // `node.body.accordion` before any verb can reach a header.
    for (b.sections) |*sec| sec._accordion = b;
    return cabi.commitNode(tree, node);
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
/// group's own level is whatever depth its FIRST row actually carries). `prism_treeview_new` runs `checkDepthSeq`
/// first and refuses a malformed sequence (the first row not at depth 0, or a row more than one level deeper than the one before it), so this only ever
/// sees a well-formed sequence. Every label + the returned slice itself
/// is arena-copied, so the produced forest outlives the call exactly like every other construction-time
/// copy (`cabi.copyToArena`'s doc).
fn buildForest(tree: *cabi.Tree, descs: []const PrismTreeNodeDesc, start: *usize, depth: u8) std.mem.Allocator.Error![]prism.TreeNode {
    const a = tree.arena.allocator();
    var list: std.ArrayList(prism.TreeNode) = .empty;
    while (start.* < descs.len and descs[start.*].depth == depth) {
        const d = descs[start.*];
        start.* += 1;
        const label = try cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len) catch unreachable); // checked in `prism_treeview_new`'s PASS 0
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
    // PASS 0 (01M970B8B): a NULL label with a count is PRISM_ERR_NULL, caught before anything is built.
    for (descs) |d| {
        _ = cabi.sliceOf(d.label_ptr, d.label_len) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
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
    node.* = .{ .tree = tree, .body = .{ .treeview = prism.TreeView.init(tree.arena.allocator(), roots) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    } } };
    return cabi.commitNode(tree, node);
}

/// Set the selection cursor to `row_index` (a visible-row index). An index past the last visible row is
/// PRISM_ERR_ARG and leaves the cursor alone (c-abi.md §5's out-of-range invariant).
pub export fn prism_treeview_set_cursor(c: ?*cabi.PrismControl, row_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.treeview) orelse return cabi.PRISM_ERR_KIND;
    if (row_index >= b.rows.len) return cabi.PRISM_ERR_ARG;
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
    return cabi.routeOwnKey(node, key, out_consumed);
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
    const items = cabi.copyStrArray(tree, items_ptrs, items_lens, items_n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .list = prism.List.init(tree.arena.allocator(), items) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    } } };
    return cabi.commitNode(tree, node);
}

/// Set (or clear, `has_value = 0`) the selected index; `confirm != 0` also fires `on_confirm`. R5 (cabi
/// review 01M1SQ5S3P): refuses while `sel` is `.bound`, matching every mechanical guarded setter.
pub export fn prism_list_set_selected(c: ?*cabi.PrismControl, has_value: u8, idx: u32, confirm: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.list) orelse return cabi.PRISM_ERR_KIND;
    if (b.sel == .bound) return cabi.PRISM_ERR_STATE;
    if (has_value == 0) {
        b.sel = .{ .local = null };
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
    // `tryBindOptional` over the signal `sel` currently names (the `.local` arm has none): the new signal is
    // subscribed first and the SAME signal re-bound stays subscribed (BUG-C, 01M1T2JKAH). The signal is then the
    // one source (`List.bindSelected`'s own logic, via the status-code path rather than the error-returning `bindOptional`).
    var cur: ?*prism.Signal(usize) = switch (b.sel) {
        .bound => |old| old,
        .local => null,
    };
    prism.tryBindOptional(usize, &cur, &b.control, &sn.body.u32, .visual) catch return cabi.PRISM_ERR_FULL;
    b.sel = .{ .bound = cur.? };
    b.control.invalidate(.visual);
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

/// Register List's context hook (new in ABI minor 3, 01M9VDHAT). The library's `List.on_context` is
/// `cabi.listContextTrampoline`, installed here and cleared with a NULL `fn_`, so with no hook the request is not
/// taken and continues outward. `row` is the row index (the list has selected it) or `PRISM_ROW_NONE` for the frame,
/// the blank area below the rows, or a keyboard request with nothing selected.
pub export fn prism_list_on_context(c: ?*cabi.PrismControl, fn_: ?cabi.PrismRowContextFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.list) orelse return cabi.PRISM_ERR_KIND;
    node.row_context_cb = fn_;
    b.on_context = if (fn_ != null) cabi.listContextTrampoline else null;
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
    // PASS 0 (01M970B8B): every NULL-with-count guard first (an ARG verdict on the counts must not mask a NULL),
    // then the column titles, before any allocation.
    if (cells_n > 0 and (cell_ptrs == null or cell_lens == null)) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    if (buttons_n > 0 and buttons == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    // A product that overflows `usize` can never equal a real `cells_n` (and would wrap into one that does).
    const expect_cells = std.math.mul(usize, rows_n, cols_n) catch {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    if (cells_n != expect_cells) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    var i: usize = 0;
    while (i < cols_n) : (i += 1) {
        const cd = cols.?[i];
        _ = cabi.sliceOf(cd.title_ptr, cd.title_len) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
    }
    const columns = tree.arena.allocator().alloc(prism.Column, cols_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    i = 0;
    while (i < cols_n) : (i += 1) {
        const cd = cols.?[i];
        const title = cabi.copyToArena(tree, cabi.sliceOf(cd.title_ptr, cd.title_len) catch unreachable) catch {
            tree.last_error = cabi.PRISM_ERR_OOM;
            return null;
        };
        columns[i] = .{ .title = title, .width = cd.width };
    }
    const flat = cabi.copyStrArray(tree, cell_ptrs, cell_lens, cells_n) catch |e| {
        tree.last_error = cabi.statusOf(e);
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
            tree.last_error = cabi.statusOf(err);
            return null;
        };
    }
    node.* = .{ .tree = tree, .body = .{ .tableview = prism.TableView.init(tree.arena.allocator(), columns, rows) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    } } };
    return cabi.commitNode(tree, node);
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
        const ctx = try a.create(cabi.CellCtx);
        ctx.* = .{ .node = node, .row = d.row, .col = d.col };
        cells[at] = .{
            .label = try cabi.copyToArena(tree, try cabi.sliceOf(d.label_ptr, d.label_len)),
            .handler = cabi.cellButtonTrampoline,
            .cap = cabi.capOf(d.cap),
            .ctx = ctx,
            .invoke_caps = .{ .held = cabi.capsOf(try a.dupe(u16, try cabi.sliceOfU16(d.invoke_caps_ptr, d.invoke_caps_len))) },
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

/// The data cells of column `col` take `fg`/`bg` (`prism_color`, 0 = unset) over the table's own style and under its row
/// style (`Column.style`, A1). `col` past the last column or a byte that is not a colour is PRISM_ERR_ARG; nothing is written.
pub export fn prism_tableview_set_column_style(c: ?*cabi.PrismControl, col: u32, fg: u8, bg: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    if (col >= b.columns.len) return cabi.PRISM_ERR_ARG;
    const f = cabi.colorArg(fg) catch return cabi.PRISM_ERR_ARG;
    const g = cabi.colorArg(bg) catch return cabi.PRISM_ERR_ARG;
    // `columns` was allocated from the tree's arena at construction (above), so it is writable storage behind a const slice.
    const cols: []prism.Column = @constCast(b.columns);
    cols[col].style = .{ .fg = f, .bg = g };
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}
/// The header row's own `fg`/`bg` (`prism_color`, 0 = unset), `TableView.header_style` (A1).
pub export fn prism_tableview_set_header_style(c: ?*cabi.PrismControl, fg: u8, bg: u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    const f = cabi.colorArg(fg) catch return cabi.PRISM_ERR_ARG;
    const g = cabi.colorArg(bg) catch return cabi.PRISM_ERR_ARG;
    b.header_style = .{ .fg = f, .bg = g };
    node.control().invalidate(.visual);
    return cabi.PRISM_OK;
}

pub export fn prism_tableview_set_row_cursor(c: ?*cabi.PrismControl, row_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    if (row_index >= b.rows.len) return cabi.PRISM_ERR_ARG; // out of range: rejected, the cursor stays (c-abi.md §5)
    b.setRowCursor(.at(row_index)); // a DISPLAY position (prism_c.h), never a data row
    return cabi.PRISM_OK;
}
pub export fn prism_tableview_click_header(c: ?*cabi.PrismControl, col_index: u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND;
    if (col_index >= b.columns.len) return cabi.PRISM_ERR_ARG; // out of range: rejected, the sort state stays
    b.clickHeader(@intCast(col_index));
    return cabi.PRISM_OK;
}
/// Route one key through the control's own `on_keystroke` (Up/Down move the row cursor, Left/Right move the
/// column cursor, Enter activates a control-column cell / 's' sorts on the cursor column).
/// `key` is a keystroke in wire form (c-abi.md §9j); a value it refuses is PRISM_ERR_ARG.
pub export fn prism_tableview_key(c: ?*cabi.PrismControl, key: u32, out_consumed: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    _ = node.bodyOf(.tableview) orelse return cabi.PRISM_ERR_KIND; // guard only: this fn touches the node, not the body
    return cabi.routeOwnKey(node, key, out_consumed);
}
// ── Breadcrumb (class C hand adapter, 01M1SZMYSK) — `Segment{label, action: core.Action}` needs a
// per-item CAP + no ArgKind converts a wire cap into an Action's field. `prism_breadcrumb_activate`
// goes through `Breadcrumb.activate` (cap check, then the segment's handler, then `on_navigate`), the same
// path the semantic stubs' `invoke` takes; `prism_breadcrumb_on_invoke` installs `on_navigate` so the
// registered index callback fires with the fired index (01M970B90).
// `PrismSegmentDesc` is generated from spec.zig's `breadcrumb` ctor row, never declared here (01M28HAJA).
pub export fn prism_breadcrumb_new(t: ?*cabi.PrismTree, segments: ?[*]const PrismSegmentDesc, segments_n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    if (segments_n > 0 and segments == null) {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    }
    // PASS 0: every label's NULL-with-count guard runs before anything is allocated (01M970B8B).
    var i: usize = 0;
    while (i < segments_n) : (i += 1) {
        const d = segments.?[i];
        _ = cabi.sliceOf(d.label_ptr, d.label_len) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
    }
    const segs = tree.arena.allocator().alloc(prism.BreadcrumbSegment, segments_n) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    i = 0;
    while (i < segments_n) : (i += 1) {
        const d = segments.?[i];
        const label = cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len) catch unreachable) catch {
            tree.last_error = cabi.PRISM_ERR_OOM;
            return null;
        };
        segs[i] = .{ .label = label, .action = .{ .verb = .invoke, .cap = cabi.capOf(d.cap) } };
    }
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    node.* = .{ .tree = tree, .body = .{ .breadcrumb = prism.Breadcrumb.init(segs) } };
    return cabi.commitNode(tree, node);
}

pub export fn prism_breadcrumb_on_invoke(c: ?*cabi.PrismControl, fn_: ?cabi.PrismIndexFn) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const bc = node.bodyOf(.breadcrumb) orelse return cabi.PRISM_ERR_KIND;
    node.idx_cb = fn_;
    bc.on_navigate = cabi.onListConfirmTrampoline; // the control-shaped (control, index, ctx) hook; it reads `idx_cb`
    bc.on_navigate_ctx = node;
    return cabi.PRISM_OK;
}

/// Navigate to segment `index`, cap-checked against `caps` (empty/NULL = PUBLIC only) by `Breadcrumb.activate`,
/// which runs the segment's handler and fires the registered `on_invoke` callback with `index`.
pub export fn prism_breadcrumb_activate(c: ?*cabi.PrismControl, index: u32, caps: ?[*]const u16, n: usize) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const bc = node.bodyOf(.breadcrumb) orelse return cabi.PRISM_ERR_KIND;
    if (index >= bc.segments.len) return cabi.PRISM_ERR_ARG;
    const capset = cabi.capSetOf(caps, n) catch |e| return cabi.statusOf(e);
    bc.activate(index, capset) catch |e| return switch (e) {
        error.OutOfRange => cabi.PRISM_ERR_ARG,
        error.Denied => cabi.PRISM_ERR_DENIED,
        error.Disabled => cabi.PRISM_ERR_STATE, // as prism_control_invoke on a disabled control
    };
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
// ONE CHILD NODE PER BRANCH ROW: `node.extra.contextmenu.children[local_index]` (local to THAT level's own `items`,
// lazily allocated on first open, REUSED on every re-open, c-abi.md §9b "who owns a child"). A reopen only
// `resetForOpen`s the menu (highlight back to the first row): the Node owns fields on its control -- `ctx`
// (the trampolines' only way back to the Node), a name, an id, the caller's action slots -- that a re-init
// would wipe, and did (01M28T85G BUG 3: a reopened child's `prism_control_invoke` panicked on a null
// `ctx`). A child is born `parented` (§9b), so no layout constructor can adopt it into the main tree
// (BUG 7). `extra.contextmenu.is_cascade_child` marks every Node this file allocates so `prism_contextmenu_open`/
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
    parent_cap: ?prism.Cap,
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
        const own_cap: ?prism.Cap = if (attenuate) prism.ctxAttenuateChildCap(parent_cap, cabi.capOf(d.cap)) else cabi.capOf(d.cap);
        if (d.is_separator != 0) {
            if (is_branch) return error.Arg; // a separator can't be a branch (§9b)
            try list.append(a, .{ .menu_item = .{ .label = "", .separator = true } });
            continue;
        }
        const label = try cabi.copyToArena(tree, cabi.sliceOf(d.label_ptr, d.label_len) catch unreachable); // PASS 0 of `prism_contextmenu_new` checked it
        // The row's author-assigned automation id (01M296ERP) — copied into the arena like `label`, then
        // carried on the `Item` itself (`context_menu.zig`'s `Item.id` doc): `deriveSemFace` copies it
        // verbatim onto that row's re-derived stub on every walk, so it never depends on this row's flat
        // index or depth — an id a C caller left empty (`id_len == 0`) stays empty here too, and the wire
        // sink's own id authoring gate (unchanged) withholds that row's verb exactly as for any other
        // actable `Control` with no id.
        const id = try cabi.copyToArena(tree, cabi.sliceOf(d.id_ptr, d.id_len) catch unreachable);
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
    // PASS 0 (01M970B8B): a NULL label or id with a count is PRISM_ERR_NULL, before anything is allocated.
    for (descs) |d| {
        _ = cabi.sliceOf(d.label_ptr, d.label_len) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
        _ = cabi.sliceOf(d.id_ptr, d.id_len) catch |e| {
            tree.last_error = cabi.statusOf(e);
            return null;
        };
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
        tree.last_error = cabi.statusOf(err);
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
    node.* = .{ .tree = tree, .body = .{ .contextmenu = undefined }, .extra = .{ .contextmenu = .{ .children = cm_children } } };
    const b = node.bodyOf(.contextmenu).?; // just written above; a proven pointer (01M2F31M8)
    b.initInPlace(roots);
    armKeyboard(node);
    return cabi.commitNode(tree, node);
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
/// Which (if any) of `node`'s own `extra.contextmenu.children` is currently pushed into the overlay — open-state is
/// ALWAYS derived this way, never cached (c-abi.md §9b: a generic `prism_tree_overlay_pop`, e.g. Escape
/// routed by a host, must never desync a cached index).
fn findOpenChild(tree: *cabi.Tree, node: *Node) ?*Node {
    for (tree.overlay.entries[0..tree.overlay.count]) |e| {
        for (node.extra.contextmenu.children) |maybe_child| {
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

/// Push the ROOT menu `c` through `ContextMenu.open`, which sizes it against `tree.overlay.bounds` (the
/// widest mnemonic-stripped label + the branch-glyph column) because only the library can (c-abi.md §9b).
/// `bounds` is the LIVE projection's surface (`tree.overlay.bounds`: the running loop's terminal while
/// `prism_tree_run` runs, else the last `prism_tree_layout`), so a menu opened from `on_tick` clamps to
/// the screen the user sees (01M28T85G RISK 10). Opens on the first item when called from a keyboard-sourced row-context callback, on none otherwise. `PRISM_ERR_STATE` on a cascade child, on a root already
/// in the overlay (a new anchor is never silently ignored), or before any projection has composited
/// (`error.NoBounds`); `PRISM_ERR_FULL` past `PRISM_MAX_OVERLAYS`. The menu is sized in the pixel session's unit under
/// the pixel seam, with a null anchor so every projected root carries it (01M9RQX5H: it was a cell-sized sliver there).
pub export fn prism_contextmenu_open(c: ?*cabi.PrismControl, ax: u16, ay: u16) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    if (node.extra.contextmenu.is_cascade_child) return cabi.PRISM_ERR_STATE;
    // `OverlayLayer.push` bumps the layer's own generation (01M28PCSY finding 5) -- nothing separate to raise.
    b.opened_by = node.tree.pending_context_source orelse .pointer; // the row-context callback running now says how its request arrived
    b.openIn(&node.tree.overlay, null, ax, ay, cabi.menuUnit(node.tree)) catch |err| return switch (err) {
        error.NoBounds, error.AlreadyOpen => cabi.PRISM_ERR_STATE,
        error.Full => cabi.PRISM_ERR_FULL,
    };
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
    const hi = cm.highlight orelse return error.State; // nothing highlighted: no branch to open
    if (hi >= cm.items.len) return error.State;
    const it = cm.items[hi];
    if (!it.selectable() or !it.isBranch()) return error.State;
    if (!it.permits(caps)) return error.Denied;
    const slot = &node.extra.contextmenu.children[hi];
    if (findOpenChild(tree, node)) |open_child| {
        if (slot.* != null and slot.*.? == open_child) return open_child; // the branch already open: unchanged
        closeCascadeFrom(tree, open_child);
        _ = tree.overlay.remove(open_child.control());
    }
    const child_node: *Node = if (slot.*) |existing| reuse: {
        // Reset, never re-init: the Node owns `ctx`, the name/id and the caller's action slots on this
        // control, and every one must survive the reopen (01M28T85G BUG 3).
        const reused = existing.bodyOf(.contextmenu).?; // a cascade child this file owns (01M2F31M8)
        reused.resetForOpen();
        reused.highlight = reused.firstSelectable(); // a cascade child opens on its first row, as `openSubmenu` leaves it
        break :reuse existing;
    } else fresh: {
        const child = try tree.arena.allocator().create(Node);
        const cm_children = try tree.arena.allocator().alloc(?*Node, it.sub_items.len);
        @memset(cm_children, null);
        // Born `parented` (c-abi.md §9b): a cascade child lives only in the overlay, so no layout
        // constructor may adopt it into the main tree (01M28T85G BUG 7).
        child.* = .{ .tree = tree, .body = .{ .contextmenu = undefined }, .extra = .{ .contextmenu = .{ .children = cm_children, .is_cascade_child = true } }, .parented = true };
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
    try cabi.replaceBuf(u16, tree.galloc, &child_node.invoke_caps_buf, cabi.capsToRaw(cm.invoke_caps.held));
    ccm.invoke_caps = .{ .held = cabi.capsOf(child_node.invoke_caps_buf.items) };
    ccm.open_ctx = cm.unit(); // a cascade child sizes in its parent's unit (pixels under the pixel seam), not cells
    const child_rect = cm.subRectOf(ccm.items, parent_rect, bounds);
    // `OverlayLayer.push`/`remove` (above, on a branch switch) bump the layer's own generation
    // (01M28PCSY finding 5) -- no separate before/after compare needed.
    _ = tree.overlay.push(child_node.control(), child_rect, node.control()) catch |e| return switch (e) {
        error.Full => error.Full,
        error.AlreadyOpen => error.State, // unreachable: any open child of `node` was closed above
    };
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
    if (node.bodyOf(.contextmenu) == null) {
        node.tree.last_error = cabi.PRISM_ERR_KIND;
        return null;
    }
    const tree = node.tree;
    const capset = cabi.capSetOf(caps, n) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const child = openSubmenuOf(node, capset) catch |err| {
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
    if (node.extra.contextmenu.is_cascade_child) return cabi.PRISM_ERR_STATE;
    node.idx_cb = fn_;
    return cabi.PRISM_OK;
}

/// Move the highlight by `delta` (+1 down, -1 up; wraps, skips separators).
pub export fn prism_contextmenu_move(c: ?*cabi.PrismControl, delta: i32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    b.move(cabi.moveDelta(delta, b.items.len));
    return cabi.PRISM_OK;
}
/// Activate the highlighted row under `caps` (empty/NULL = PUBLIC only) — fires `on_invoke` with its
/// index iff a cap-satisfying, selectable leaf's action ran. `out_fired` (may be NULL) reports whether it did.
pub export fn prism_contextmenu_activate(c: ?*cabi.PrismControl, caps: ?[*]const u16, n: usize, out_fired: ?*u8) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    const fired = b.activate(cabi.capSetOf(caps, n) catch |e| return cabi.statusOf(e));
    if (out_fired) |o| o.* = @intFromBool(fired);
    return cabi.PRISM_OK;
}
/// The current highlight row index, or `0xFFFFFFFF` (`UINT32_MAX`) when nothing is highlighted -- the state of a menu
/// opened without the keyboard (01M9VAYHQ).
pub export fn prism_contextmenu_highlight(c: ?*cabi.PrismControl, out_v: ?*u32) callconv(.c) i32 {
    const node = cabi.nodeOf(c) orelse return cabi.PRISM_ERR_NULL;
    const b = node.bodyOf(.contextmenu) orelse return cabi.PRISM_ERR_KIND;
    const out = out_v orelse return cabi.PRISM_ERR_NULL;
    out.* = if (b.highlight) |h| @intCast(h) else std.math.maxInt(u32);
    return cabi.PRISM_OK;
}
// ── Themed (a scope over one child, A1 / 01M9V871N) ────────────────────────────────────────────────
// `Themed.init(child, *const Palette)` only STORES the palette pointer, so each ctor copies the eight colours into the
// tree's arena (`palette`'s address is stable for the tree's life). Two ctors, one body: `prism_themed_new` takes the
// palette of a `ThemeTag` preset (the colours the pixel seam names with the same tag), `prism_themed_new_colors` the
// eight colours themselves in `prism_color_token` order. A refused ctor reserves nothing and parents nothing
// (01M970B8B): every check runs before the child is parented.
fn themedNew(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl, palette: prism.Palette) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    cabi.checkChild(tree, child_h) catch |e| {
        tree.last_error = cabi.statusOf(e);
        return null;
    };
    const node = tree.arena.allocator().create(Node) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    const stored = tree.arena.allocator().create(prism.Palette) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    tree.node_list.ensureUnusedCapacity(tree.galloc, 1) catch {
        tree.last_error = cabi.PRISM_ERR_OOM;
        return null;
    };
    stored.* = palette;
    const child_ctrl = cabi.parentOneChild(tree, child_h) catch unreachable;
    node.* = .{ .tree = tree, .body = .{ .themed = undefined } };
    node.body = .{ .themed = prism.Themed.init(child_ctrl, stored) };
    return cabi.commitNode(tree, node);
}
pub export fn prism_themed_new(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl, theme: u8) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    const tag = std.enums.fromInt(cabi.ThemeTag, theme) orelse {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    };
    const preset: prism.Theme = switch (tag) {
        .default => prism.theme.default,
        .light => prism.theme.light,
        .high_contrast => prism.theme.high_contrast,
        .classic => prism.theme.classic,
        .native => prism.theme.native,
        .system => prism.theme.system, // the host's own colours (the subtree back in the system look)
    };
    var palette: prism.Palette = undefined;
    inline for (@typeInfo(prism.Palette).@"struct".field_names) |name| @field(palette, name) = @field(preset, name);
    return themedNew(t, child_h, palette);
}
pub export fn prism_themed_new_colors(t: ?*cabi.PrismTree, child_h: ?*cabi.PrismControl, colors: ?[*]const u8, n: usize) callconv(.c) ?*cabi.PrismControl {
    const tree = cabi.treeOf(t) orelse return null;
    comptime std.debug.assert(@typeInfo(prism.ColorToken).@"enum".field_names.len == 8);
    if (n != 8) {
        tree.last_error = cabi.PRISM_ERR_ARG;
        return null;
    }
    const p = colors orelse {
        tree.last_error = cabi.PRISM_ERR_NULL;
        return null;
    };
    var palette: prism.Palette = undefined;
    inline for (@typeInfo(prism.ColorToken).@"enum".field_names, 0..) |name, i| {
        @field(palette, name) = std.enums.fromInt(prism.Color, p[i]) orelse {
            tree.last_error = cabi.PRISM_ERR_ARG;
            return null;
        };
    }
    return themedNew(t, child_h, palette);
}
