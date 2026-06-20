//! Example (Windows only): the win32 native-widget projection — resize + orientation + commands +
//! REACTIVE SYNC. A 3×1 `Grid` (three equal star columns) holds three `StackPanel`s: a VERTICAL stack
//! (a bound status label + buttons + a checkbox) on the left, a middle stack of the richer native kinds —
//! a `ComboBox` (COMBOBOX), a `Slider` (trackbar), and a `GroupBox` (BS_GROUPBOX) framing two auto-radio
//! buttons — and a third COMPOSITE stack: a `TreeView` (native SysTreeView32), a `TableView` (native
//! SysListView32 report mode), and an owner-drawn `Card` (its cell render rasterized to pixels — the
//! "native where mapped, DRAWN where not" fallback). `present` maps each mapped leaf to a real USER32
//! widget, owner-draws each composite, and the panels/grid are layout-only (no HWND) and
//! just position them. Resizing the window reflows the whole tree (WM_SIZE → relayout → MoveWindow), and
//! clicking a button / toggling the checkbox routes a WM_COMMAND back through the control's cap-checked
//! action — which here writes a `Signal`. The status label is BOUND to that signal, so the write marks it
//! dirty and the `WM_TIMER`-driven `sync()` tick (`startSync`) pushes the new caption to the STATIC HWND
//! live — the MVVM loop closed natively, no manual per-widget update. (It also retitles the window.)
//!
//! INTERACTION wiring: picking from the combo (CBN_SELCHANGE) and dragging the slider (WM_HSCROLL) fire
//! their `on_change` → announce; the menu's mnemonics build an accelerator table (Alt-O fires File▸Open);
//! and the status bar uses per-pane widths (`initWidths`) that re-divide on resize.
//! Build/run on Windows: `zig build run-win32_window` (cross-compile: `zig build -Dtarget=…-windows-gnu`).

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");

// The view-model: one signal for the status line. Handlers write it; the bound label tracks it via sync.
var status = prism.Signal([]const u8).init("Vertical stack (click below):");
// A shared selection signal for the radio group (which option is current).
var radio_group = prism.Signal(usize).init(0);

const combo_items = [_][]const u8{ "Red", "Green", "Blue" };

fn announce(ctx: ?*anyopaque, msg: []const u8) void {
    status.set(msg); // VM write ⇒ invalidates the bound status label ⇒ next sync() pushes it to the HWND
    const win: *win32.Window = @ptrCast(@alignCast(ctx.?)); // ctx = the Window (wired below)
    win.setTitle(msg) catch {};
}
fn onTop(_: *prism.Control, ctx: ?*anyopaque) void {
    announce(ctx, "clicked: Top");
}
fn onMiddle(_: *prism.Control, ctx: ?*anyopaque) void {
    announce(ctx, "clicked: Middle");
}
fn onToggle(_: *prism.Control, on: bool, ctx: ?*anyopaque) void {
    announce(ctx, if (on) "checkbox: ON" else "checkbox: OFF");
}
// The combo's selection changed (driven by CBN_SELCHANGE from the native dropdown) — announce the pick.
fn onCombo(_: *prism.Control, index: usize, ctx: ?*anyopaque) void {
    announce(ctx, switch (index) {
        0 => "combo: Red",
        1 => "combo: Green",
        else => "combo: Blue",
    });
}
// The slider's value changed (driven by WM_HSCROLL from the trackbar) — announce low/mid/high.
fn onSlider(_: *prism.Control, value: f32, ctx: ?*anyopaque) void {
    announce(ctx, if (value < 0.34) "slider: low" else if (value < 0.67) "slider: mid" else "slider: high");
}

// Menu actions (ctx = the Window, wired below). File▸Exit shows a native confirm MessageBox; the others
// announce via the status signal, proving menu WM_COMMANDs route to the neutral item action.
fn onMenuOpen(ctx: ?*anyopaque) void {
    announce(ctx, "menu: File ▸ Open");
}
fn onMenuExit(ctx: ?*anyopaque) void {
    const win: *win32.Window = @ptrCast(@alignCast(ctx.?));
    const r = win32.messageBox(win, .{ .title = "Quit", .text = "Close the window?", .buttons = .yes_no, .icon = .warning });
    if (r == .yes) win.close();
}
fn onMenuAbout(ctx: ?*anyopaque) void {
    const win: *win32.Window = @ptrCast(@alignCast(ctx.?));
    _ = win32.messageBox(win, .{ .title = "About", .text = "the enix annex · prism", .buttons = .ok, .icon = .info });
}

pub fn main() !void {
    // left cell — a VERTICAL StackPanel (the default orientation). Its first child is a status label
    // BOUND to `status`, so the timer-driven sync() pushes signal writes to its STATIC HWND live.
    var l_left = prism.TextBlock.init("Vertical stack (click below):");
    l_left.bindText(&status);
    var b_top = prism.Button.init("Top", &.{.{ .verb = .invoke, .handler = onTop }});
    var b_mid = prism.Button.init("Middle", &.{.{ .verb = .invoke, .handler = onMiddle }});
    var cb = prism.Checkbox.init("A checkbox", false);
    cb.on_change = onToggle;
    var left = prism.StackPanel.init(&.{ &l_left.control, &b_top.control, &b_mid.control, &cb.control });

    // right cell — a VERTICAL StackPanel exercising the new native widget kinds: a combo (COMBOBOX),
    // a slider (trackbar), and a groupbox (BS_GROUPBOX) framing two auto-radio buttons.
    var combo = prism.ComboBox.initNamed("Color", &combo_items);
    combo.on_change = onCombo; // fires on a native CBN_SELCHANGE (the user picked from the dropdown)
    var slider = prism.Slider.initNamed("Level", 0, 1, 0.1, 0.5);
    slider.on_change = onSlider; // fires on a native WM_HSCROLL (the user dragged the trackbar thumb)
    var radio_a = prism.RadioButton.init("Option A", 0, &radio_group);
    var radio_b = prism.RadioButton.init("Option B", 1, &radio_group);
    var radios = prism.StackPanel.init(&.{ &radio_a.control, &radio_b.control });
    var group = prism.GroupBox.init("Pick one", &radios.control);
    var right = prism.StackPanel.init(&.{ &combo.control, &slider.control, &group.control });

    // third cell — the COMPOSITE projections: a native TreeView (SysTreeView32) + TableView (SysListView32
    // report mode), and an owner-drawn Card (its cell render rasterized to pixels — "drawn where not mapped").
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    var tree_kids = [_]prism.TreeNode{ .{ .label = "main.zig" }, .{ .label = "prism.zig" } };
    var tree_roots = [_]prism.TreeNode{
        .{ .label = "src", .children = &tree_kids, .expanded = true },
        .{ .label = "docs" },
    };
    var tree = try prism.TreeView.init(a, &tree_roots);
    const table_cols = [_]prism.Column{ .{ .title = "Name", .width = 10 }, .{ .title = "Size", .width = 6 } };
    const table_rows = [_][]const []const u8{
        &.{ "build.zig", "2 KB" },
        &.{ "README", "5 KB" },
    };
    var table = try prism.TableView.init(a, &table_cols, &table_rows);
    // ASCII arrow: the owner-draw rasterizer uses the 8x8 ASCII+box font (no U+2192), so "->" renders
    // identically across every projection (a Unicode arrow tofus in the framebuffer/owner-draw font).
    var card_body = prism.TextBlock.init("owner-drawn (cell->DIB)");
    var card = prism.Card.init("Composite", &card_body.control);
    var third = prism.StackPanel.init(&.{ &tree.control, &table.control, &card.control });

    // a 3×1 Grid: three equal star columns, one star row — each cell holds a StackPanel
    const cols = [_]prism.Track{ .{ .star = 1 }, .{ .star = 1 }, .{ .star = 1 } };
    const rows = [_]prism.Track{.{ .star = 1 }};
    const kids = [_]*prism.Control{ &left.control, &right.control, &third.control };
    const place = [_]prism.GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 } };
    var grid = prism.Grid.init(&cols, &rows, &kids, &place);

    // a StatusBar (msctls_statusbar32) bottom-docked with three panes; a DockPanel docks it under the grid
    // (win32 auto-docks the bar via CCS_BOTTOM too — the DockPanel keeps the cell projection consistent).
    const panes = [_][]const u8{ "Ready", "prism · annex", "UTF-8" };
    const pane_widths = [_]u16{ 120, 220, 0 }; // first two panes fixed-width (px); the last fills the rest
    var status_bar = prism.StatusBar.initWidths(&panes, &pane_widths);
    var dock = prism.DockPanel.init(&.{ &status_bar.control, &grid.control });
    dock.docks = &.{.bottom}; // first child docks bottom; the grid (last) fills the rest

    var w = try win32.Window.open("the enix annex · prism — resize me; click the buttons", 640, 360);
    // wire each interactive control's command context to the window (so handlers can retitle it). The
    // combo + slider are wired too, so their CBN_SELCHANGE / WM_HSCROLL on_change handlers reach the window.
    for ([_]*prism.Control{ &b_top.control, &b_mid.control, &cb.control, &combo.control, &slider.control }) |c| c.ctx = &w;

    // a native menu bar: File ▸ {Open, ─, Exit}, Help ▸ About. Mnemonics via `&` (Alt-F / Alt-H). Each
    // leaf's action routes back through WM_COMMAND (menu ids namespaced at 0x8000+, never colliding with
    // the child-control ids). Exit + About pop a native MessageBox.
    const file_items = [_]prism.menu.MenuItem{
        .{ .label = "&Open", .action = onMenuOpen, .ctx = &w },
        .{ .separator = true },
        .{ .label = "E&xit", .action = onMenuExit, .ctx = &w },
    };
    const help_items = [_]prism.menu.MenuItem{
        .{ .label = "&About", .action = onMenuAbout, .ctx = &w },
    };
    const menu_bar = [_]prism.menu.MenuItem{
        // on_open fires via WM_INITMENUPOPUP when the branch popup opens (a11y + binding notification).
        .{ .label = "&File", .children = &file_items, .on_open = struct {
            fn open(ctx: ?*anyopaque) void { announce(ctx, "menu: File opened"); }
        }.open, .on_open_ctx = &w },
        .{ .label = "&Help", .children = &help_items, .on_open = struct {
            fn open(ctx: ?*anyopaque) void { announce(ctx, "menu: Help opened"); }
        }.open, .on_open_ctx = &w },
    };
    try w.setMenu(&menu_bar);

    try w.present(&dock.control);
    w.startSync(); // install the WM_TIMER tick that pushes Signal changes to the HWNDs — the live MVVM loop
    w.pumpUntilClosed();
    w.deinit(); // release the accelerator table + menu (child HWNDs + timer die with the window)
}
