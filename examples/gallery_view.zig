//! The control-gallery as a **View + view-model** (prism Views format, `views.md`).
//!
//! This file is the gallery's content factored into a self-contained, *projection-agnostic* unit: a
//! `GalleryVM` (typed signals + command methods) and a `GalleryView` (the control subtree that binds
//! to it). It imports ONLY `prism` — no backend — so it builds + host-tests anywhere and renders to
//! ANY projection unchanged. This is the MVVM showcase (a smaller, reactive control set); the breadth
//! showcase (49 controls, static/non-VM by design) is `prism.gallery.GalleryScene`
//! (`src/gallery/gallery.zig`), hosted by `win32_gallery.zig` and Enix's `user/win/prismdemo.zig`. THIS
//! View's thin hosts are `cell_gallery.zig` and `fb_gallery.zig`; `live_gallery.zig` embeds THIS View too
//! (`Options.text_input`: a TextInput row and its echo cell) and runs it on `terminal.runOpts`.
//!
//! Format notes (see `views.md`):
//!   - The View RECEIVES a typed `*VM` (stored, not closure-captured), so the same View is authored in
//!     its own file independent of the program's globals — retiring `win32_gallery`'s file-scope `g_*`.
//!   - Commands reach the View via the opaque-context `Action.handler`/`on_change` (`ctx = self` set at
//!     wire time), so a handler reaches the right VM regardless of nesting. The ctx wiring is the
//!     load-bearing binding the revert-proof test below guards.
//!   - `Signal([]const u8)` compares by CONTENT, so each text signal double-buffers its formatted bytes
//!     in the VM (the prior value must survive the compare) — the `*_buf`/`*_bi` pattern from views.md.
//!   - The toolbar (one roving Tab stop, Left/Right/Home/End among its buttons) and the tree are in the focus ring,
//!     in reading order; the status bar is display-only decoration. All are a static subtree the View owns; they
//!     carry no VM binding beyond the toolbar's click counter, so they stay a plain part of `root()`.

const std = @import("std");
const prism = @import("prism");

// ── view-model: typed signals + command methods (no file-scope globals) ──────────────────────────

pub const GalleryVM = struct {
    // counter — three buttons drive it; the bound value cell tracks `count_sig`
    count: i32 = 0,
    count_sig: prism.Signal([]const u8),
    count_buf: [2][32]u8 = undefined,
    count_bi: u1 = 0,

    // toolbar buttons: each click is counted so the verb has a live handler
    toolbar_clicks: u32 = 0,

    // checkbox flag
    flag: bool = false,
    flag_sig: prism.Signal([]const u8),

    // slider value — shared with the ProgressBar via one signal
    slider_val: prism.Signal(f32),

    // radio selection + its label
    radio_sel: usize = 0,
    radio_sig: prism.Signal(usize),
    radio_label_sig: prism.Signal([]const u8),
    radio_label_buf: [2][32]u8 = undefined,
    radio_label_bi: u1 = 0,

    // combo selection display
    combo_label_sig: prism.Signal([]const u8),
    combo_label_buf: [2][32]u8 = undefined,
    combo_label_bi: u1 = 0,

    // text-input echo — the View's TextInput row (`Options.text_input`) publishes here; without that row nothing
    // writes it.
    text_echo_sig: prism.Signal([]const u8),

    /// `gallery_view.zig`'s own seed (0.4). `live_gallery.zig` uses `initSeeded` with its own seed
    /// (0.3) instead — the two demos' initial Slider positions are a real, independent choice per
    /// host, not an accidental duplication, so hoisting the VM must not collapse them to one constant.
    pub fn init() GalleryVM {
        return initSeeded(0.4);
    }

    pub fn initSeeded(slider_seed: f32) GalleryVM {
        return .{
            .count_sig = prism.Signal([]const u8).init("counter: 0"),
            .flag_sig = prism.Signal([]const u8).init("flag: off"),
            .slider_val = prism.Signal(f32).init(slider_seed),
            .radio_sig = prism.Signal(usize).init(0),
            .radio_label_sig = prism.Signal([]const u8).init("align: Left"),
            .combo_label_sig = prism.Signal([]const u8).init("fruit: Apples"),
            .text_echo_sig = prism.Signal([]const u8).init(""),
        };
    }

    fn refreshCount(self: *GalleryVM) void {
        const t = std.mem.print(&self.count_buf[self.count_bi], "counter: {d}", .{self.count}) catch "counter";
        self.count_sig.set(t);
        self.count_bi ^= 1;
    }

    pub fn increment(self: *GalleryVM) void {
        self.count += 1;
        self.refreshCount();
    }
    pub fn decrement(self: *GalleryVM) void {
        self.count -= 1;
        self.refreshCount();
    }
    pub fn reset(self: *GalleryVM) void {
        self.count = 0;
        self.refreshCount();
    }

    pub fn setFlag(self: *GalleryVM, on: bool) void {
        self.flag = on;
        self.flag_sig.set(if (on) "flag: on" else "flag: off");
    }

    pub fn setRadio(self: *GalleryVM, idx: usize) void {
        self.radio_sel = idx;
        const labels = [_][]const u8{ "Left", "Centre", "Right" };
        const lbl = if (idx < labels.len) labels[idx] else "?";
        const t = std.mem.print(&self.radio_label_buf[self.radio_label_bi], "align: {s}", .{lbl}) catch "align";
        self.radio_label_sig.set(t);
        self.radio_label_bi ^= 1;
    }

    pub fn setCombo(self: *GalleryVM, idx: usize, items: []const []const u8) void {
        const lbl = if (idx < items.len) items[idx] else "?";
        const t = std.mem.print(&self.combo_label_buf[self.combo_label_bi], "fruit: {s}", .{lbl}) catch "fruit";
        self.combo_label_sig.set(t);
        self.combo_label_bi ^= 1;
    }
};

// ── static layout tables (comptime-constant — no self-pointers, safe at file scope) ──────────────

const combo_items = [_][]const u8{ "Apples", "Oranges", "Bananas", "Grapes" };

// main form: col 0 labels (fixed 14), col 1 controls (star). One auto row per form entry: 7, or 9 with the TextInput
// row and its echo; the grid is given the first `n` rows / `2n` placements.
const max_form_rows = 9;
const form_cols = [_]prism.Track{ .{ .fixed = 14 }, .{ .star = 1 } };
const form_rows: [max_form_rows]prism.Track = @splat(.auto);
const form_place = blk: {
    var p: [2 * max_form_rows]prism.GridPos = undefined;
    for (0..max_form_rows) |r| {
        p[2 * r] = .{ .row = @intCast(r), .col = 0 };
        p[2 * r + 1] = .{ .row = @intCast(r), .col = 1 };
    }
    break :blk p;
};
const btn_cols = [_]prism.Track{ .auto, .auto, .auto };
const btn_rows = [_]prism.Track{.auto};
const btn_place = [_]prism.GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 } };
const rb_cols = [_]prism.Track{ .auto, .auto, .auto };
const rb_rows = [_]prism.Track{.auto};
const rb_place = [_]prism.GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 } };

// ── the View: owns its control subtree, stores `*VM`, exposes `root()` ────────────────────────────

/// What a host adds to the shared View.
pub const Options = struct {
    /// A TextInput row (in the focus ring before the combo) and a row echoing its text, through
    /// `GalleryVM.text_echo_sig`.
    text_input: bool = false,
    /// Fit a 24-row terminal: drops the "Files:" label, the rule under the tree and the `align:` readout line (the
    /// radio group shows the same value). The full View is 26 rows with the text rows.
    compact: bool = false,
    /// The line under the heading.
    sub: []const u8 = "one tree · many controls · View+VM",
};

pub const GalleryView = struct {
    vm: *GalleryVM,

    // header
    heading: prism.TextBlock,
    sub: prism.TextBlock,
    sep0: prism.Separator,

    // form labels (col 0)
    lbl_btns: prism.TextBlock,
    lbl_count: prism.TextBlock,
    lbl_check: prism.TextBlock,
    lbl_slide: prism.TextBlock,
    lbl_prog: prism.TextBlock,
    lbl_radio: prism.TextBlock,
    lbl_combo: prism.TextBlock,
    lbl_text: prism.TextBlock,
    lbl_echo: prism.TextBlock,

    // bound display value (col 1)
    v_count: prism.TextBlock,
    v_radio: prism.TextBlock,
    v_combo: prism.TextBlock,
    v_text_echo: prism.TextBlock,

    // interactive controls (col 1)
    btn_inc: prism.Button,
    btn_dec: prism.Button,
    btn_reset: prism.Button,
    cb_flag: prism.Checkbox,
    slider: prism.Slider,
    progress: prism.ProgressBar,
    rb0: prism.RadioButton,
    rb1: prism.RadioButton,
    rb2: prism.RadioButton,
    combo: prism.ComboBox,
    text_input: prism.TextInput,
    with_text: bool,

    // sub-layouts
    btn_kids: [3]*prism.Control,
    btn_grid: prism.Grid,
    rb_kids: [3]*prism.Control,
    rb_box: prism.GroupBox,
    rb_grid: prism.Grid,
    form_kids: [2 * max_form_rows]*prism.Control,
    form_n: usize,
    form: prism.Grid,

    // toolbar, tree and status (a static subtree the View owns; no VM binding)
    toolbar_new: prism.Button,
    toolbar_open: prism.Button,
    toolbar_save: prism.Button,
    toolbar_kids: [3]*prism.Control,
    toolbar: prism.ToolBar,
    tree: prism.TreeView,
    tree_label: prism.TextBlock,
    status_bar: prism.StatusBar,

    // composition
    body_kids: [4]*prism.Control,
    body_n: usize,
    body: prism.StackPanel,
    dock_kids: [3]*prism.Control,
    dock: prism.DockPanel,
    outer_kids: [4]*prism.Control,
    outer_n: usize,
    outer: prism.StackPanel,
    border: prism.Border,

    // focus ring (the interactive controls, in tab order): the first `focus_n`
    focus_items: [14]*prism.Control,
    focus_n: usize,

    // The tree's row arena (a dynamic control needs an allocator — held so it outlives the View).
    arena: std.heap.ArenaAllocator,

    /// Wire the whole subtree in place over `vm`. Run ONCE; the View must not move after (controls hold
    /// pointers to each other + `self.vm`). `init` is fallible because `TreeView` allocates its rows.
    pub fn init(self: *GalleryView, vm: *GalleryVM, gpa: std.mem.Allocator) !void {
        return self.initWith(vm, gpa, .{});
    }

    pub fn initWith(self: *GalleryView, vm: *GalleryVM, gpa: std.mem.Allocator, opts: Options) !void {
        try self.build(vm, gpa, opts);
        // Signal binds last (they subscribe, and each can fail): a failed bind unwinds through `deinit`, which
        // unsubscribes whatever did bind (a never-bound control's unbind is a no-op) and frees the arena.
        self.bindAll(vm, opts) catch |e| {
            self.deinit();
            return e;
        };
    }

    fn build(self: *GalleryView, vm: *GalleryVM, gpa: std.mem.Allocator, opts: Options) !void {
        self.vm = vm;
        self.with_text = opts.text_input;
        self.arena = std.heap.ArenaAllocator.init(gpa);
        errdefer self.arena.deinit();
        const a = self.arena.allocator();

        // header
        self.heading = prism.TextBlock.init("prism control gallery");
        self.heading.control.style.fg = .green;
        self.sub = prism.TextBlock.init(opts.sub);
        self.sub.control.style.fg = .cyan;
        self.sep0 = prism.Separator.init(.horizontal);

        // labels
        self.lbl_btns = prism.TextBlock.init("Buttons");
        self.lbl_count = prism.TextBlock.init("Counter");
        self.lbl_check = prism.TextBlock.init("Checkbox");
        self.lbl_slide = prism.TextBlock.init("Slider");
        self.lbl_prog = prism.TextBlock.init("Progress");
        self.lbl_radio = prism.TextBlock.init("Alignment");
        self.lbl_combo = prism.TextBlock.init("Fruit");
        self.lbl_text = prism.TextBlock.init("TextInput");
        self.lbl_echo = prism.TextBlock.init("Echo");

        // bound display values
        self.v_count = prism.TextBlock.init("");
        self.v_count.control.style.fg = .yellow;
        self.v_radio = prism.TextBlock.init("");
        self.v_radio.control.style.fg = .yellow;
        self.v_combo = prism.TextBlock.init("");
        self.v_combo.control.style.fg = .yellow;
        self.v_text_echo = prism.TextBlock.init("");
        self.v_text_echo.control.style.fg = .yellow;

        // buttons — opaque-ctx command handlers
        self.btn_inc = prism.Button.init("  +  ", &.{.{ .verb = .invoke, .handler = onInc }});
        self.btn_dec = prism.Button.init("  -  ", &.{.{ .verb = .invoke, .handler = onDec }});
        self.btn_reset = prism.Button.init("Reset", &.{.{ .verb = .invoke, .handler = onReset }});
        self.btn_inc.control.ctx = self;
        self.btn_dec.control.ctx = self;
        self.btn_reset.control.ctx = self;

        // checkbox (uses on_change, not an action — see views.md)
        self.cb_flag = prism.Checkbox.init("Enable flag", false);
        self.cb_flag.on_change = onFlag;
        self.cb_flag.control.ctx = self;

        // slider + progress share one signal
        self.slider = try prism.Slider.init(.{ .min = 0, .max = 1, .step = 0.05, .value = 0.4, .name = "Volume" });
        self.progress = prism.ProgressBar.init("Loading");

        // radio group
        self.rb0 = prism.RadioButton.init("Left", 0, &vm.radio_sig);
        self.rb1 = prism.RadioButton.init("Centre", 1, &vm.radio_sig);
        self.rb2 = prism.RadioButton.init("Right", 2, &vm.radio_sig);
        self.rb0.on_change = onRadio;
        self.rb1.on_change = onRadio;
        self.rb2.on_change = onRadio;
        self.rb0.control.ctx = self;
        self.rb1.control.ctx = self;
        self.rb2.control.ctx = self;

        // combo
        self.combo = prism.ComboBox.initNamed("Fruit", &combo_items);
        self.combo.on_change = onCombo;
        self.combo.control.ctx = self;

        // text input (a host's option): its typed text publishes straight to the VM's echo signal, which the echo cell
        // reads, so nothing copies the field's buffer into a signal
        self.text_input = prism.TextInput.init();
        if (opts.text_input) {
            self.text_input.setText("type here");
            self.text_input.bindOutput(&vm.text_echo_sig);
            vm.text_echo_sig.replace(self.text_input.slice());
        }

        // button row + radio row Grids
        self.btn_kids = .{ &self.btn_inc.control, &self.btn_dec.control, &self.btn_reset.control };
        self.btn_grid = try prism.Grid.init(&btn_cols, &btn_rows, &self.btn_kids, &btn_place);
        self.rb_kids = .{ &self.rb0.control, &self.rb1.control, &self.rb2.control };
        self.rb_grid = try prism.Grid.init(&rb_cols, &rb_rows, &self.rb_kids, &rb_place);
        self.rb_box = prism.GroupBox.init("Alignment", &self.rb_grid.control);

        // main form Grid: a label and a control per row
        self.form_n = 0;
        self.formRow(&self.lbl_btns, &self.btn_grid.control);
        self.formRow(&self.lbl_count, &self.v_count.control);
        self.formRow(&self.lbl_check, &self.cb_flag.control);
        self.formRow(&self.lbl_slide, &self.slider.control);
        self.formRow(&self.lbl_prog, &self.progress.control);
        self.formRow(&self.lbl_radio, &self.rb_box.control);
        if (opts.text_input) {
            self.formRow(&self.lbl_text, &self.text_input.control);
            self.formRow(&self.lbl_echo, &self.v_text_echo.control);
        }
        self.formRow(&self.lbl_combo, &self.combo.control);
        self.form = try prism.Grid.init(&form_cols, form_rows[0..self.form_n], self.form_kids[0 .. 2 * self.form_n], form_place[0 .. 2 * self.form_n]);

        // toolbar (top), tree, status (bottom)
        self.toolbar_new = prism.Button.init("[New]", &.{.{ .verb = .invoke, .handler = onToolbar }});
        self.toolbar_open = prism.Button.init("[Open]", &.{.{ .verb = .invoke, .handler = onToolbar }});
        self.toolbar_save = prism.Button.init("[Save]", &.{.{ .verb = .invoke, .handler = onToolbar }});
        self.toolbar_new.control.ctx = self;
        self.toolbar_open.control.ctx = self;
        self.toolbar_save.control.ctx = self;
        self.toolbar_kids = .{ &self.toolbar_new.control, &self.toolbar_open.control, &self.toolbar_save.control };
        self.toolbar = prism.ToolBar.init(&self.toolbar_kids);

        var tree_children = try a.alloc(prism.TreeNode, 3);
        tree_children[0] = .{ .label = "kernel", .children = &.{} };
        tree_children[1] = .{ .label = "user", .children = &.{} };
        tree_children[2] = .{ .label = "annex", .children = &.{} };
        var tree_roots = try a.alloc(prism.TreeNode, 3);
        tree_roots[0] = .{ .label = "src", .children = tree_children, .expanded = true };
        tree_roots[1] = .{ .label = "docs", .children = &.{} };
        tree_roots[2] = .{ .label = "tools", .children = &.{} };
        self.tree = try prism.TreeView.init(a, tree_roots);
        self.tree_label = prism.TextBlock.init("Files:");

        const panes = [_][]const u8{ "Ready", "Ln 1, Col 1", "UTF-8" };
        self.status_bar = prism.StatusBar.init(&panes);

        // body stack: tree label + tree + the form
        if (opts.compact) {
            self.body_kids = .{ &self.tree.control, &self.form.control, undefined, undefined };
            self.body_n = 2;
        } else {
            self.body_kids = .{ &self.tree_label.control, &self.tree.control, &self.sep0.control, &self.form.control };
            self.body_n = 4;
        }
        self.body = prism.StackPanel.init(self.body_kids[0..self.body_n]);

        // dock: toolbar top, status bottom, body centre
        self.dock_kids = .{ &self.toolbar.control, &self.status_bar.control, &self.body.control };
        self.dock = prism.DockPanel.init(&self.dock_kids);
        self.dock.docks = &.{ .top, .bottom, .top };

        // outer: heading + sub + dock
        if (opts.compact) {
            self.outer_kids = .{ &self.heading.control, &self.sub.control, &self.dock.control, undefined };
            self.outer_n = 3;
        } else {
            self.outer_kids = .{ &self.heading.control, &self.sub.control, &self.v_radio.control, &self.dock.control };
            self.outer_n = 4;
        }
        self.outer = prism.StackPanel.init(self.outer_kids[0..self.outer_n]);
        self.border = prism.Border.init(&self.outer.control);
        self.border.control.style.fg = .blue;

        // focus ring
        self.focus_n = 0;
        for (self.toolbar_kids) |c| self.focusAdd(c); // one Tab stop (ToolBar's roving focus), Left/Right among the buttons
        self.focusAdd(&self.tree.control);
        for ([_]*prism.Control{ &self.btn_inc.control, &self.btn_dec.control, &self.btn_reset.control, &self.cb_flag.control, &self.slider.control, &self.rb0.control, &self.rb1.control, &self.rb2.control }) |c| self.focusAdd(c);
        if (opts.text_input) self.focusAdd(&self.text_input.control);
        self.focusAdd(&self.combo.control);
    }

    fn bindAll(self: *GalleryView, vm: *GalleryVM, opts: Options) !void {
        try self.v_count.bindText(&vm.count_sig);
        try self.v_radio.bindText(&vm.radio_label_sig);
        try self.v_combo.bindText(&vm.combo_label_sig);
        if (opts.text_input) try self.v_text_echo.bindText(&vm.text_echo_sig);
        try self.slider.bindValue(&vm.slider_val);
        try self.progress.bindValue(&vm.slider_val);
        try self.rb0.bindGroup();
        try self.rb1.bindGroup();
        try self.rb2.bindGroup();
    }

    fn formRow(self: *GalleryView, label: *prism.TextBlock, ctl: *prism.Control) void {
        self.form_kids[2 * self.form_n] = &label.control;
        self.form_kids[2 * self.form_n + 1] = ctl;
        self.form_n += 1;
    }

    fn focusAdd(self: *GalleryView, c: *prism.Control) void {
        self.focus_items[self.focus_n] = c;
        self.focus_n += 1;
    }

    /// The interactive controls in tab order, for the host's `FocusRing`.
    pub fn focus(self: *GalleryView) []const *prism.Control {
        return self.focus_items[0..self.focus_n];
    }

    pub fn root(self: *GalleryView) *prism.Control {
        return &self.border.control;
    }

    /// Tear down: drop every bound control's subscription so the VM's signals never invalidate a freed
    /// control after the View goes away, then free the tree's row arena (views.md "View.deinit").
    pub fn deinit(self: *GalleryView) void {
        self.v_count.unbindText();
        self.v_radio.unbindText();
        self.v_combo.unbindText();
        if (self.with_text) {
            self.v_text_echo.unbindText();
            self.text_input.out_sig = null;
        }
        self.slider.unbind();
        self.progress.unbind();
        self.rb0.unbindGroup();
        self.rb1.unbindGroup();
        self.rb2.unbindGroup();
        self.arena.deinit();
    }

    // ── command handlers (ctx → GalleryView → vm) ─────────────────────────────────────────────────

    fn onInc(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.increment();
    }
    fn onDec(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.decrement();
    }
    fn onReset(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.reset();
    }
    fn onToolbar(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.toolbar_clicks += 1;
    }
    fn onFlag(_: *prism.Control, on: bool, ctx: ?*anyopaque) void {
        view(ctx).vm.setFlag(on);
    }
    fn onRadio(_: *prism.Control, idx: usize, ctx: ?*anyopaque) void {
        view(ctx).vm.setRadio(idx);
    }
    fn onCombo(_: *prism.Control, idx: usize, ctx: ?*anyopaque) void {
        view(ctx).vm.setCombo(idx, &combo_items);
    }

    inline fn view(ctx: ?*anyopaque) *GalleryView {
        return @ptrCast(@alignCast(ctx.?));
    }
};

// ── host tests (run under `zig build test` via the gallery_view test root in build.zig) ──────────

const testing = std.testing;

test "GalleryVM: a command method mutates the bound signal" {
    var vm = GalleryVM.init();
    try testing.expectEqualStrings("counter: 0", vm.count_sig.get());
    vm.increment();
    try testing.expectEqualStrings("counter: 1", vm.count_sig.get());
    vm.increment();
    vm.decrement();
    try testing.expectEqualStrings("counter: 1", vm.count_sig.get());
    vm.reset();
    try testing.expectEqualStrings("counter: 0", vm.count_sig.get());

    vm.setFlag(true);
    try testing.expectEqualStrings("flag: on", vm.flag_sig.get());
    vm.setRadio(2);
    try testing.expectEqualStrings("align: Right", vm.radio_label_sig.get());
    vm.setCombo(1, &combo_items);
    try testing.expectEqualStrings("fruit: Oranges", vm.combo_label_sig.get());
}

test "GalleryView: root() exposes the bound subtree; the bound value tracks a VM command" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.init(&vm, testing.allocator);
    defer gv.deinit();

    // root() is the bordered subtree, present()-able by any projection.
    try testing.expect(gv.root() == &gv.border.control);

    // a VM command write propagates to the bound display cell: the TextBlock reads its text THROUGH
    // the bound signal (`bindText`), so its native-widget descriptor reflects the VM's new value.
    vm.increment();
    const wgt = gv.v_count.control.nativeWidget().?;
    try testing.expectEqualStrings("counter: 1", wgt.text);
}

// REVERT-PROOF for the load-bearing binding: a command reaches the View ONLY through the opaque
// `control.ctx`. Driving the increment button's action must mutate the View's VM. If the ctx wiring
// (`self.btn_inc.control.ctx = self`) is broken, `view(ctx)` faults / the handler can't reach the VM
// and this assertion fails — exactly the "break the ctx wiring → the command misses" proof.
test "GalleryView: invoking the +button's action reaches the VM through control.ctx (revert-proof)" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.init(&vm, testing.allocator);
    defer gv.deinit();

    try testing.expectEqual(@as(i32, 0), vm.count);
    // Drive the command exactly as the projection does: invokeAction on the button's control node.
    try prism.invokeAction(&gv.btn_inc.control, .invoke, .{ .held = &.{} });
    try testing.expectEqual(@as(i32, 1), vm.count);
    try testing.expectEqualStrings("counter: 1", vm.count_sig.get());

    // The ctx the handler recovers is the View itself (the opaque-context contract).
    try testing.expect(gv.btn_inc.control.ctx == @as(?*anyopaque, &gv));
}

test "GalleryView: the toolbar buttons have live handlers" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.init(&vm, testing.allocator);
    defer gv.deinit();
    try prism.invokeAction(&gv.toolbar_new.control, .invoke, .{ .held = &.{} });
    try prism.invokeAction(&gv.toolbar_save.control, .invoke, .{ .held = &.{} });
    try testing.expectEqual(@as(u32, 2), vm.toolbar_clicks);
}

test "GalleryView: compact lays out cleanly in 24 rows with the text rows" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.initWith(&vm, testing.allocator, .{ .text_input = true, .compact = true });
    defer gv.deinit();
    var surface = try prism.Surface.init(testing.allocator, 80, 24);
    defer surface.deinit(testing.allocator);
    var sched = prism.Scheduler.init(gv.root());
    _ = sched.frame(&surface, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    var buf: [8192]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try surface.dumpPlain(&w);
    // compact leaves the status bar off the Echo row and the Fruit row
    try testing.expect(std.mem.find(u8, w.buffered(), "Echo ") != null);
    try testing.expect(std.mem.find(u8, w.buffered(), "Fruit ") != null);
}

test "GalleryView: the toolbar buttons and the tree are in the focus ring, in reading order, before the form" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.initWith(&vm, testing.allocator, .{ .text_input = true });
    defer gv.deinit();
    const f = gv.focus();
    try testing.expect(f[0] == &gv.toolbar_new.control and f[1] == &gv.toolbar_open.control and f[2] == &gv.toolbar_save.control);
    try testing.expect(f[3] == &gv.tree.control and f[4] == &gv.btn_inc.control);
}

test "GalleryView: every radio is in the focus ring" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.initWith(&vm, testing.allocator, .{ .text_input = true });
    defer gv.deinit();
    for ([_]*prism.Control{ &gv.rb0.control, &gv.rb1.control, &gv.rb2.control }) |r| {
        try testing.expect(std.mem.indexOfScalar(*prism.Control, gv.focus(), r) != null);
    }
}

test "GalleryView: a failed init frees what it allocated and leaves no subscription" {
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        var vm = GalleryVM.init();
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = i });
        var gv: GalleryView = undefined;
        if (gv.init(&vm, failing.allocator())) {
            gv.deinit();
        } else |_| {
            try testing.expectEqual(@as(usize, 0), vm.count_sig.list.n_subs);
        }
    }
}

test "GalleryView: teardown drops every subscription (no dangling sub after deinit)" {
    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    try gv.init(&vm, testing.allocator);
    // bound before teardown
    try testing.expect(vm.count_sig.list.n_subs > 0);
    try testing.expect(vm.slider_val.list.n_subs > 0);
    try testing.expect(vm.radio_sig.list.n_subs > 0);

    gv.deinit();

    // every signal the View bound to is now empty → a later `set` can't invalidate a freed control.
    try testing.expectEqual(@as(usize, 0), vm.count_sig.list.n_subs);
    try testing.expectEqual(@as(usize, 0), vm.radio_label_sig.list.n_subs);
    try testing.expectEqual(@as(usize, 0), vm.combo_label_sig.list.n_subs);
    try testing.expectEqual(@as(usize, 0), vm.slider_val.list.n_subs);
    try testing.expectEqual(@as(usize, 0), vm.radio_sig.list.n_subs);
}
