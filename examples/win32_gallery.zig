//! Example: the control gallery rendered as NATIVE win32 widgets (`zig build run-win32_gallery`,
//! Windows targets only). A thin HOST over the SHARED, platform-free **gallery scene**
//! (`prism.gallery.GalleryScene`) — the SAME 49-control, 8-page tree the Enix DualMode host
//! (`user/win/prismdemo.zig`) presents. This file just `init`s the scene and hands `scene.root()` to the
//! win32 native `Window`; the win32 backend realizes each leaf as its native widget (button → BUTTON,
//! combo → COMBOBOX, tree → SysTreeView32, tabs → SysTabControl32, …) and owner-draws the composites.
//!
//! One tree, N projections: the scene imports ONLY `prism` (no backend), so the identical Control tree
//! renders here as native win32 widgets and on Enix as the cell/pixel DualMode present — proving the
//! "author once, project everywhere" thesis across two real native backends. (MVVM data-binding is
//! demoed by the separate `win32_window` example over `win32_window_view.zig`; this gallery is the
//! breadth-of-controls showcase, mostly static.)

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");

pub fn main() !void {
    // An arena backs the scene's four allocating controls (List/TreeView/TableView/ScrollViewer); it
    // outlives the Window pump and frees them at once on exit. The scene holds no arena itself (a
    // freestanding Enix host passes a static FixedBufferAllocator instead) and has no deinit.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    var scene: prism.gallery.GalleryScene = undefined;
    try scene.init(arena.allocator());

    var w = try win32.Window.open("prism control gallery — native (win32)", 960, 680);
    try w.present(scene.root());
    w.pumpUntilClosed();
    w.deinit();
}
