//! Example: the control gallery rendered as NATIVE win32 widgets (`zig build run-win32_gallery`,
//! Windows targets only). A thin HOST over the SHARED, platform-free **gallery scene**
//! (`prism.gallery.GalleryScene`) — the SAME 49-control, 8-page tree the Enix DualMode host
//! (`user/win/prismdemo.zig`) presents. This file just `init`s the scene and hands its root to the
//! win32 native `Window`; the win32 backend realizes each leaf as its native widget (button → BUTTON,
//! combo → COMBOBOX, tree → SysTreeView32, tabs → SysTabControl32, …) and owner-draws the composites.
//!
//! After the 8 scene pages the tab strip carries five "W32 …" pages (`win32_checks_view.zig`): the
//! real-Windows validation checklist (tracker 01M8QEP4K) as a prism program, each check with its
//! instruction and an on-screen event log (the pane under the tabs). The pages' two host seams are wired
//! here: the overlay layer (menus/popups/the Repl's completion popup) and the per-tick hook (timed menu
//! close, overlay/cursor transition logging). `prism-win32_gallery_nomanifest` is this same program built
//! WITHOUT the comctl32-v6 manifest (checklist 17).
//!
//! One tree, N projections: the scene imports ONLY `prism` (no backend), so the identical Control tree
//! renders here as native win32 widgets and on Enix as the cell/pixel DualMode present. (MVVM data-binding
//! is demoed by the separate `win32_window` example over `win32_window_view.zig`.)

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");
const checks = @import("win32_checks_view.zig");

/// `--theme NAME` (`system`, the default: the OS's own colours, live; or a `prism.theme` preset) and `--scheme light|dark` (the
/// native light / dark look the theme asks of the OS's controls and title bar) pick the window's theme (W1, `win32.Window.setTheme`).
pub fn main(init: std.process.Init.Minimal) !void {
    var theme: prism.Theme = prism.theme.system;
    {
        var it = try init.args.iterateAllocator(std.heap.page_allocator);
        defer it.deinit();
        while (it.next()) |arg| {
            if (std.mem.eql(u8, arg, "--theme")) {
                const name = it.next() orelse return error.MissingThemeName;
                theme = if (std.mem.eql(u8, name, "system")) prism.theme.system else prism.theme.presetByName(name) orelse return error.UnknownTheme;
            } else if (std.mem.eql(u8, arg, "--scheme")) {
                const name = it.next() orelse return error.MissingSchemeName;
                theme.native_hints.scheme = if (std.mem.eql(u8, name, "dark")) .dark else if (std.mem.eql(u8, name, "light")) .light else return error.UnknownScheme;
            }
        }
    }

    // An arena backs the scene's allocating controls (List/TreeView/TableView/ScrollViewer) and the checks
    // pages'; it outlives the Window pump and frees them at once on exit. The scene holds no arena itself (a
    // freestanding Enix host passes a static FixedBufferAllocator instead) and has no deinit.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var scene: prism.gallery.GalleryScene = undefined;
    try scene.init(alloc);

    // The checks view is large (menus, Repl, several text areas): heap, never moved after init.
    const view = try alloc.create(checks.ChecksView);
    try view.init(alloc);
    for (view.tabs()) |t| try scene.addPage(t.title, t.content);

    // Tabs on top (80%), the event log underneath (a stacked split: drag the sash to resize the log).
    var root = prism.SplitView.init(scene.root(), &view.log_area.control);
    root.orientation = .vertical;
    root.ratio = 0.8;
    root.min_pane = 4;

    var w = try win32.Window.open("prism control gallery — native (win32) + Win32 checks", 1040, 880);
    defer w.deinit();
    w.setTheme(&theme);
    w.setOverlay(&view.layer); // menus / popups / the Repl completion popup are pushed here
    w.on_tick = checks.ChecksView.tickHook; // the timed menu close + transition logging ride the sync tick
    w.tick_ctx = view;
    try w.present(&root.control);
    w.startSync();
    w.pumpUntilClosed();
}
