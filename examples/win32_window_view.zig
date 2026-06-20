//! The win32-window demo factored into a **View + view-model** (prism Views format, `docs/views.md`).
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
//! The host wires these after `view.init` (one line: `vm.retitle_fn = myFn; vm.retitle_ctx = &w`).
//! `vm.announce` then updates the status signal AND calls the callback if set. The VM stays typed and
//! the View stays projection-agnostic — no win32 type leaks into this file.
//!
//! This is the "handle into the VM" shape from views.md's prop-drilling model: the host passes the
//! window-specific authority (the retitle side-effect) down as a callback, not as an ambient global.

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
            .status      = prism.Signal([]const u8).init("Vertical stack (click below):"),
            .radio_group = prism.Signal(usize).init(0),
        };
    }

    /// Update the status signal and (if wired) retitle the host window.
    pub fn announce(self: *WindowVM, msg: []const u8) void {
        self.status.set(msg);
        if (self.retitle_fn) |f| f(self.retitle_ctx, msg);
    }

    pub fn onTop(self: *WindowVM)            void { self.announce("clicked: Top");       }
    pub fn onMiddle(self: *WindowVM)         void { self.announce("clicked: Middle");    }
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

const three_cols  = [_]prism.Track{ .{ .star = 1 }, .{ .star = 1 }, .{ .star = 1 } };
const one_row     = [_]prism.Track{.{ .star = 1 }};
const three_place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 },
};

// ── the View ─────────────────────────────────────────────────────────────────────────────────────

pub const WindowView = struct {
    vm: *WindowVM,

    // left cell: status label + buttons + checkbox
    l_left:   prism.TextBlock,
    b_top:    prism.Button,
    b_mid:    prism.Button,
    cb:       prism.Checkbox,
    left_kids: [4]*prism.Control,
    left:     prism.StackPanel,

    // right cell: combo + slider + radio group
    combo:    prism.ComboBox,
    slider:   prism.Slider,
    radio_a:  prism.RadioButton,
    radio_b:  prism.RadioButton,
    radios_kids: [2]*prism.Control,
    radios:   prism.StackPanel,
    group:    prism.GroupBox,
    right_kids: [3]*prism.Control,
    right:    prism.StackPanel,

    // third cell: a TextBlock placeholder (tree/table are dynamic — need an allocator; add when forced)
    third_lbl: prism.TextBlock,
    third:    prism.StackPanel,
    third_kids: [1]*prism.Control,

    // 3×1 grid + status bar + dock
    grid_kids:  [3]*prism.Control,
    grid:       prism.Grid,
    status_bar: prism.StatusBar,
    dock_kids:  [2]*prism.Control,
    dock:       prism.DockPanel,

    /// Wire the whole subtree in place over `vm`. Run ONCE; the View must not move after.
    pub fn init(self: *WindowView, vm: *WindowVM) void {
        self.vm = vm;

        // left cell
        self.l_left = prism.TextBlock.init("Vertical stack (click below):");
        self.l_left.bindText(&vm.status);
        self.b_top = prism.Button.init("Top",    &.{.{ .verb = .invoke, .handler = onTop    }});
        self.b_mid = prism.Button.init("Middle", &.{.{ .verb = .invoke, .handler = onMiddle }});
        self.cb = prism.Checkbox.init("A checkbox", false);
        self.cb.on_change = onToggle;
        self.b_top.control.ctx = self;
        self.b_mid.control.ctx = self;
        self.cb.control.ctx    = self;
        self.left_kids = .{ &self.l_left.control, &self.b_top.control, &self.b_mid.control, &self.cb.control };
        self.left = prism.StackPanel.init(&self.left_kids);

        // right cell
        self.combo = prism.ComboBox.initNamed("Color", &combo_items);
        self.combo.on_change = onCombo;
        self.combo.control.ctx = self;
        self.slider = prism.Slider.initNamed("Level", 0, 1, 0.1, 0.5);
        self.slider.on_change = onSlider;
        self.slider.control.ctx = self;
        self.radio_a = prism.RadioButton.init("Option A", 0, &vm.radio_group);
        self.radio_b = prism.RadioButton.init("Option B", 1, &vm.radio_group);
        self.radio_a.bindGroup();
        self.radio_b.bindGroup();
        self.radios_kids = .{ &self.radio_a.control, &self.radio_b.control };
        self.radios = prism.StackPanel.init(&self.radios_kids);
        self.group = prism.GroupBox.init("Pick one", &self.radios.control);
        self.right_kids = .{ &self.combo.control, &self.slider.control, &self.group.control };
        self.right = prism.StackPanel.init(&self.right_kids);

        // third cell (placeholder — TreeView/TableView are dynamic controls needing an allocator;
        // a follow-on can add `init(..., allocator)` when the first dynamic-third consumer lands)
        self.third_lbl = prism.TextBlock.init("composite (cell/fb: placeholder; native: tree+table)");
        self.third_kids = .{&self.third_lbl.control};
        self.third = prism.StackPanel.init(&self.third_kids);

        // 3×1 grid
        self.grid_kids = .{ &self.left.control, &self.right.control, &self.third.control };
        self.grid = prism.Grid.init(&three_cols, &one_row, &self.grid_kids, &three_place);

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

    /// Unbind the status label's signal subscription.
    pub fn deinit(self: *WindowView) void {
        self.l_left.unbind();
        self.vm.radio_group.unsubscribe(&self.radio_a.control);
        self.vm.radio_group.unsubscribe(&self.radio_b.control);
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
    vm.retitle_fn  = S.retitle;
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
    view.init(&vm);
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
    view.init(&vm);
    try testing.expect(vm.status.n_subs > 0);
    try testing.expect(vm.radio_group.n_subs > 0);
    view.deinit();
    try testing.expectEqual(@as(usize, 0), vm.status.n_subs);
    try testing.expectEqual(@as(usize, 0), vm.radio_group.n_subs);
}
