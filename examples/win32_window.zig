//! Example (Windows only): thin host over the `WindowView` + `WindowVM` pair from
//! `win32_window_view.zig` — the native-widget projection of the win32-window demo.
//!
//! This file contains ONLY the host-side wiring: open the `win32.Window`, `init` the View (passing
//! `page_allocator` for the TreeView/TableView indices), wire the retitle callback into the VM, call
//! `present(view.root())`, and pump. All control layout, event handlers, and signal bindings live in
//! `win32_window_view.zig`.
//!
//! The retitle callback is the host's only contribution beyond the window lifecycle: it calls
//! `win.setTitle(msg)` whenever the VM's `announce` method fires — so clicking a button or dragging
//! the slider retitles the window, exactly as in the original standalone version.
//!
//! Build/run on Windows: `zig build run-win32_window` (cross-compile: `zig build -Dtarget=…-windows-gnu`).

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");
const wv = @import("win32_window_view.zig");

// ── retitle callback: the only host-side side-effect ─────────────────────────────────────────────

/// Called by `vm.announce` whenever a command fires. `ctx` is `*win32.Window` (cast below).
fn doRetitle(ctx: ?*anyopaque, msg: []const u8) void {
    const win: *win32.Window = @ptrCast(@alignCast(ctx.?));
    win.setTitle(msg) catch {};
}

// ── menu callbacks (ctx = *win32.Window) ─────────────────────────────────────────────────────────

fn onMenuOpen(ctx: ?*anyopaque) void {
    const win: *win32.Window = @ptrCast(@alignCast(ctx.?));
    _ = win;
    // announce via the VM if desired; for now, a no-op menu leaf that compiles cleanly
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
    // 1. Build the VM (infallible — plain signal init).
    var vm = wv.WindowVM.init();

    // 2. Build the View in place (fallible: allocates TreeView/TableView indices from the arena).
    //    `view` must NOT move after `init` returns (self-referential pointers in the tree/table).
    var view: wv.WindowView = undefined;
    try view.init(&vm, std.heap.page_allocator);

    // 3. Open the window.
    var w = try win32.Window.open("the enix annex · prism — resize me; click the buttons", 640, 360);

    // 4. Wire the retitle callback into the VM. The Window outlives the View (both on the stack,
    //    `view.deinit()` called before `w.deinit()` below), so the ctx pointer is valid for the
    //    whole pump loop.
    vm.retitle_fn = doRetitle;
    vm.retitle_ctx = &w;

    // 5. Build and attach the menu bar (the View's content is pure data; the menu is a host concern
    //    since it pops native MessageBoxes and owns the window handle).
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
            fn open(ctx: ?*anyopaque) void {
                doRetitle(ctx, "menu: File opened");
            }
        }.open, .on_open_ctx = &w },
        .{ .label = "&Help", .children = &help_items, .on_open = struct {
            fn open(ctx: ?*anyopaque) void {
                doRetitle(ctx, "menu: Help opened");
            }
        }.open, .on_open_ctx = &w },
    };
    try w.setMenu(&menu_bar);

    // 6. Present the tree, start the reactive sync tick, and pump until the window closes.
    try w.present(view.root());
    w.startSync(); // WM_TIMER tick pushes bound-Signal changes to the HWNDs (the live MVVM loop)
    w.pumpUntilClosed();

    // 7. Tear down: deinit the View first (releases the arena + signal subscriptions), then the
    //    window (releases the accel table + menu — child HWNDs + timer die with the window).
    view.deinit();
    w.deinit();
}
