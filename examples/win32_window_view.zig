//! The win32-window demo factored into a **View + view-model** (prism Views format, `views.md`).
//!
//! This file is the demo's content as a projection-agnostic unit: a `WindowVM` (typed signals + command
//! methods + a retitle-callback the host wires) and a `WindowView` (the control subtree that binds to
//! it). It imports ONLY `prism` — no win32 — so it builds + host-tests anywhere.
//!
//! ## The host-Window-into-VM problem (and the chosen resolution)
//!
//! The original `win32_window.zig` uses `ctx = &w` (the host `win32.Window`) on every interactive
//! control so that `announce(ctx, msg)` can call `win.setTitle(msg)` — the window handle lives in the
//! handlers, not in any per-View state. A View's ctx contract (`control.ctx = self`, the View) conflicts
//! with that: the View's handlers receive `ctx = self` (the View), not the host Window.
//!
//! Resolution: the Window handle is threaded into the VM as an **opaque retitle-callback** pair:
//!
//!   vm.retitle_fn: ?*const fn (?*anyopaque, []const u8) void = null
//!   vm.retitle_ctx: ?*anyopaque = null
//!
//! The host wires these after `try view.init(&vm, alloc)` (one line: `vm.retitle_fn = myFn;
//! vm.retitle_ctx = &w`). `vm.announce` then updates the status signal AND calls the callback if set.
//! The VM stays typed and the View stays projection-agnostic — no win32 type leaks into this file.
//!
//! This is the "handle into the VM" shape from views.md's prop-drilling model: the host passes the
//! window-specific authority (the retitle side-effect) down as a callback, not as an ambient global.
//!
//! ## Third-cell dynamic controls (TreeView + TableView)
//!
//! `WindowView.init` is FALLIBLE: it accepts an allocator to build the `TreeView` and `TableView` in
//! the third grid cell. The View owns an `ArenaAllocator` (stored inline) that backs these controls;
//! `deinit` releases the arena. The tree/table NODE DATA are fixed arrays stored inline in the View so
//! caller-supplied slices (required by TreeView/TableView) outlive the control without a heap trip.
//! Call `view.deinit()` before the arena backing the allocator goes away (or before the View is moved).

const std = @import("std");
const prism = @import("prism");

// ── view-model ────────────────────────────────────────────────────────────────────────────────────

pub const WindowVM = struct {
    /// Bound status line — every command writes this; the win32 sync tick pushes it to the STATIC HWND.
    status: prism.Signal([]const u8),

    /// A shared selection signal for the radio group (which option is current).
    radio_group: prism.Signal(usize),

    /// The host-Window retitle callback (null on non-win32 hosts / in unit tests).
    /// Set by the host after `view.init`:
    ///   vm.retitle_fn  = myRetitle;
    ///   vm.retitle_ctx = &w;
    retitle_fn: ?*const fn (?*anyopaque, []const u8) void = null,
    retitle_ctx: ?*anyopaque = null,

    pub fn init() WindowVM {
        return .{
            .status = prism.Signal([]const u8).init("Vertical stack (click below):"),
            .radio_group = prism.Signal(usize).init(0),
        };
    }

    /// Update the status signal and (if wired) retitle the host window.
    pub fn announce(self: *WindowVM, msg: []const u8) void {
        self.status.set(msg);
        if (self.retitle_fn) |f| f(self.retitle_ctx, msg);
    }

    pub fn onTop(self: *WindowVM) void {
        self.announce("clicked: Top");
    }
    pub fn onMiddle(self: *WindowVM) void {
        self.announce("clicked: Middle");
    }
    pub fn onToggle(self: *WindowVM, on: bool) void {
        self.announce(if (on) "checkbox: ON" else "checkbox: OFF");
    }
    pub fn onCombo(self: *WindowVM, index: usize) void {
        self.announce(switch (index) {
            0 => "combo: Red",
            1 => "combo: Green",
            else => "combo: Blue",
        });
    }
    pub fn onSlider(self: *WindowVM, value: f32) void {
        self.announce(if (value < 0.34) "slider: low" else if (value < 0.67) "slider: mid" else "slider: high");
    }
};

// ── static layout tables ─────────────────────────────────────────────────────────────────────────

const combo_items = [_][]const u8{ "Red", "Green", "Blue" };

const three_cols = [_]prism.Track{ .{ .star = 1 }, .{ .star = 1 }, .{ .star = 1 } };
const one_row = [_]prism.Track{.{ .star = 1 }};
const three_place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 },
};

// ── the View ─────────────────────────────────────────────────────────────────────────────────────

pub const WindowView = struct {
    vm: *WindowVM,

    // left cell: status label + buttons + checkbox
    l_left: prism.TextBlock,
    b_top: prism.Button,
    b_mid: prism.Button,
    cb: prism.Checkbox,
    left_kids: [4]*prism.Control,
    left: prism.StackPanel,

    // right cell: combo + slider + radio group
    combo: prism.ComboBox,
    slider: prism.Slider,
    radio_a: prism.RadioButton,
    radio_b: prism.RadioButton,
    radios_kids: [2]*prism.Control,
    radios: prism.StackPanel,
    group: prism.GroupBox,
    right_kids: [3]*prism.Control,
    right: prism.StackPanel,

    // third cell: TreeView + TableView backed by an inline arena.
    // Node DATA stored as fixed arrays in the View so the slices outlive the control without an
    // additional heap trip — the arena only backs the TreeView/TableView internal indices.
    arena: std.heap.ArenaAllocator,
    tree_kids: [2]prism.TreeNode, // children of "src" branch
    tree_roots: [2]prism.TreeNode, // the two top-level forest roots
    tree: prism.TreeView,
    table_cols: [2]prism.Column,
    table_row0: [2][]const u8,
    table_row1: [2][]const u8,
    table_rows: [2][]const []const u8,
    table: prism.TableView,
    third_kids_c: [2]*prism.Control,
    third: prism.StackPanel,

    // 3×1 grid + status bar + dock
    grid_kids: [3]*prism.Control,
    grid: prism.Grid,
    status_bar: prism.StatusBar,
    dock_kids: [2]*prism.Control,
    dock: prism.DockPanel,

    /// Wire the whole subtree in place over `vm`. Fallible: allocates the TreeView/TableView indices
    /// from `alloc` (an ArenaAllocator is stored inline; the caller owns no per-element cleanup).
    /// Run ONCE; the View MUST NOT MOVE after `init` returns (self-referential pointers inside).
    pub fn init(self: *WindowView, vm: *WindowVM, alloc: std.mem.Allocator) !void {
        try self.build(vm, alloc);
        // Binds last: a failed bind unwinds through `deinit` (unsubscribes what bound, frees the arena).
        self.bindAll(vm) catch |e| {
            self.deinit();
            return e;
        };
    }

    fn bindAll(self: *WindowView, vm: *WindowVM) !void {
        try self.l_left.bindText(&vm.status);
        try self.radio_a.bindGroup();
        try self.radio_b.bindGroup();
    }

    fn build(self: *WindowView, vm: *WindowVM, alloc: std.mem.Allocator) !void {
        self.vm = vm;
        self.arena = std.heap.ArenaAllocator.init(alloc);
        errdefer self.arena.deinit();
        const a = self.arena.allocator();

        // left cell
        self.l_left = prism.TextBlock.init("Vertical stack (click below):");
        self.b_top = prism.Button.init("Top", &.{.{ .verb = .invoke, .handler = onTop }});
        self.b_mid = prism.Button.init("Middle", &.{.{ .verb = .invoke, .handler = onMiddle }});
        self.cb = prism.Checkbox.init("A checkbox", false);
        self.cb.on_change = onToggle;
        self.b_top.control.ctx = self;
        self.b_mid.control.ctx = self;
        self.cb.control.ctx = self;
        self.left_kids = .{ &self.l_left.control, &self.b_top.control, &self.b_mid.control, &self.cb.control };
        self.left = prism.StackPanel.init(&self.left_kids);

        // right cell
        self.combo = prism.ComboBox.initNamed("Color", &combo_items);
        self.combo.on_change = onCombo;
        self.combo.control.ctx = self;
        self.slider = try prism.Slider.init(.{ .min = 0, .max = 1, .step = 0.1, .value = 0.5, .name = "Level" });
        self.slider.on_change = onSlider;
        self.slider.control.ctx = self;
        self.radio_a = prism.RadioButton.init("Option A", 0, &vm.radio_group);
        self.radio_b = prism.RadioButton.init("Option B", 1, &vm.radio_group);
        self.radios_kids = .{ &self.radio_a.control, &self.radio_b.control };
        self.radios = prism.StackPanel.init(&self.radios_kids);
        self.group = prism.GroupBox.init("Pick one", &self.radios.control);
        self.right_kids = .{ &self.combo.control, &self.slider.control, &self.group.control };
        self.right = prism.StackPanel.init(&self.right_kids);

        // third cell — TreeView + TableView, backed by the inline arena.
        // Node arrays are stored inline in the View (fixed size); the arena backs control indices only.
        self.tree_kids = .{ .{ .label = "main.zig" }, .{ .label = "prism.zig" } };
        self.tree_roots = .{
            .{ .label = "src", .children = &self.tree_kids, .expanded = true },
            .{ .label = "docs" },
        };
        self.tree = try prism.TreeView.init(a, &self.tree_roots);

        self.table_cols = .{ .{ .title = "Name", .width = 10 }, .{ .title = "Size", .width = 6 } };
        self.table_row0 = .{ "build.zig", "2 KB" };
        self.table_row1 = .{ "README", "5 KB" };
        self.table_rows = .{ &self.table_row0, &self.table_row1 };
        self.table = try prism.TableView.init(a, &self.table_cols, &self.table_rows);

        self.third_kids_c = .{ &self.tree.control, &self.table.control };
        self.third = prism.StackPanel.init(&self.third_kids_c);

        // 3×1 grid
        self.grid_kids = .{ &self.left.control, &self.right.control, &self.third.control };
        self.grid = try prism.Grid.init(&three_cols, &one_row, &self.grid_kids, &three_place);

        // status bar + dock
        const panes = [_][]const u8{ "Ready", "prism · annex", "UTF-8" };
        self.status_bar = prism.StatusBar.init(&panes);
        self.dock_kids = .{ &self.status_bar.control, &self.grid.control };
        self.dock = prism.DockPanel.init(&self.dock_kids);
        self.dock.docks = &.{.bottom};
    }

    pub fn root(self: *WindowView) *prism.Control {
        return &self.dock.control;
    }

    /// Unbind signal subscriptions and release the internal arena (frees TreeView/TableView indices).
    pub fn deinit(self: *WindowView) void {
        self.l_left.unbindText();
        self.radio_a.unbindGroup();
        self.radio_b.unbindGroup();
        self.arena.deinit();
    }

    // ── command handlers (ctx → WindowView → vm) ─────────────────────────────────────────────────

    fn onTop(_: *prism.Control, ctx: ?*anyopaque) void {
        wv(ctx).vm.onTop();
    }
    fn onMiddle(_: *prism.Control, ctx: ?*anyopaque) void {
        wv(ctx).vm.onMiddle();
    }
    fn onToggle(_: *prism.Control, on: bool, ctx: ?*anyopaque) void {
        wv(ctx).vm.onToggle(on);
    }
    fn onCombo(_: *prism.Control, index: usize, ctx: ?*anyopaque) void {
        wv(ctx).vm.onCombo(index);
    }
    fn onSlider(_: *prism.Control, value: f32, ctx: ?*anyopaque) void {
        wv(ctx).vm.onSlider(value);
    }

    inline fn wv(ctx: ?*anyopaque) *WindowView {
        return @ptrCast(@alignCast(ctx.?));
    }
};

// ── host tests ────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "WindowVM.announce: updates the status signal" {
    var vm = WindowVM.init();
    try testing.expectEqualStrings("Vertical stack (click below):", vm.status.get());
    vm.announce("clicked: Top");
    try testing.expectEqualStrings("clicked: Top", vm.status.get());
}

test "WindowVM.announce: fires the retitle callback when wired (revert-proof)" {
    // Mock: capture what the retitle fn was called with.
    const S = struct {
        var last: []const u8 = "";
        fn retitle(ctx: ?*anyopaque, msg: []const u8) void {
            _ = ctx;
            last = msg;
        }
    };

    var vm = WindowVM.init();
    // With no callback wired, announce still updates the signal (no crash).
    vm.announce("no-cb");
    try testing.expectEqualStrings("no-cb", vm.status.get());
    try testing.expectEqualStrings("", S.last); // callback NOT fired

    // Wire the callback — simulate what the win32 host does:
    //   vm.retitle_fn  = S.retitle;
    //   vm.retitle_ctx = null; // (the real host would pass &w)
    vm.retitle_fn = S.retitle;
    vm.retitle_ctx = null;
    vm.announce("clicked: Top");
    // BOTH the signal AND the callback must have been reached.
    try testing.expectEqualStrings("clicked: Top", vm.status.get());
    try testing.expectEqualStrings("clicked: Top", S.last);

    // REVERT-PROOF: if the retitle_fn field is cleared (simulating a broken wire), the callback
    // is NOT fired → S.last stays at the previous value and the test fails:
    //   vm.retitle_fn = null;   ← breaks the wire
    //   vm.announce("something");
    //   try testing.expectEqualStrings("something", S.last); ← would FAIL
    // Demonstrating by checking the current state is stable:
    const before = S.last;
    vm.retitle_fn = null; // break the wire
    vm.announce("after-break");
    // signal updated …
    try testing.expectEqualStrings("after-break", vm.status.get());
    // … callback was NOT reached — S.last unchanged:
    try testing.expectEqualStrings(before, S.last);
}

test "WindowView: root() exposes a renderable subtree; a button command reaches the VM" {
    var vm = WindowVM.init();
    var view: WindowView = undefined;
    try view.init(&vm, testing.allocator);
    defer view.deinit();

    // The root control is the DockPanel.
    try testing.expect(view.root() == &view.dock.control);

    // Invoking the Top button's action reaches the VM through control.ctx — the load-bearing binding.
    const before = vm.status.get();
    _ = before;
    try prism.invokeAction(&view.b_top.control, .invoke, .{ .held = &.{} });
    try testing.expectEqualStrings("clicked: Top", vm.status.get());
    // ctx wiring (View → VM): the control's ctx is the View.
    try testing.expect(view.b_top.control.ctx == @as(?*anyopaque, &view));
}

test "WindowView: teardown drops status binding (no dangling sub after deinit)" {
    var vm = WindowVM.init();
    var view: WindowView = undefined;
    try view.init(&vm, testing.allocator);
    try testing.expect(vm.status.list.n_subs > 0);
    try testing.expect(vm.radio_group.list.n_subs > 0);
    view.deinit();
    try testing.expectEqual(@as(usize, 0), vm.status.list.n_subs);
    try testing.expectEqual(@as(usize, 0), vm.radio_group.list.n_subs);
}

test "WindowView: a failed init frees its arena and leaves no subscription" {
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        var vm = WindowVM.init();
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = i });
        var view: WindowView = undefined;
        if (view.init(&vm, failing.allocator())) {
            view.deinit();
        } else |_| {
            try testing.expectEqual(@as(usize, 0), vm.status.list.n_subs);
        }
    }
}

test "WindowView: third cell has a TreeView with node data (revert-proof for dynamic-controls wiring)" {
    // Verifies that the third cell is populated with a real TreeView (not the old placeholder TextBlock).
    // REVERT-PROOF: removing the TreeView/TableView wiring from init() causes tree.rows.len == 0,
    // which fails the expectation below.
    var vm = WindowVM.init();
    var view: WindowView = undefined;
    try view.init(&vm, testing.allocator);
    defer view.deinit();

    // The tree was seeded with "src" (expanded, 2 children) + "docs" → 4 visible rows after expand.
    // At least the top-level roots must be visible (≥ 2 rows).
    try testing.expect(view.tree.rows.len >= 2);
    // The first root is "src" (a branch).
    try testing.expectEqualStrings("src", view.tree.rows[0].node.label);
    // "src" was seeded expanded, so children "main.zig"/"prism.zig" appear as visible rows.
    try testing.expectEqual(@as(usize, 4), view.tree.rows.len);
}

test "WindowView: third cell has a TableView with row data (revert-proof for dynamic-controls wiring)" {
    // Verifies that the third cell contains a real TableView with readable rows.
    // REVERT-PROOF: removing the TableView wiring from init() causes table.rows.len == 0.
    var vm = WindowVM.init();
    var view: WindowView = undefined;
    try view.init(&vm, testing.allocator);
    defer view.deinit();

    try testing.expectEqual(@as(usize, 2), view.table.rows.len);
    try testing.expectEqual(@as(usize, 2), view.table.columns.len);
    // Row 0, cell 0: "build.zig"
    try testing.expectEqualStrings("build.zig", view.table.rows[0][0]);
    // Row 1, cell 1: "5 KB"
    try testing.expectEqualStrings("5 KB", view.table.rows[1][1]);

    // Verify the semantic face: children() exposes one listitem per data row.
    const kids = view.table.control.vtable.children(&view.table.control);
    try testing.expectEqual(@as(usize, 2), kids.len);
    try testing.expectEqualStrings("build.zig", kids[0].name); // listitem name = first cell
}
