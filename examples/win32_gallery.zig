//! Example: the control gallery rendered as NATIVE win32 widgets (`zig build run-win32_gallery`,
//! Windows targets only). Now a thin HOST over the gallery's **View + view-model** (`gallery_view.zig`,
//! the prism Views format — `docs/views.md`). The View owns the whole control subtree + binds to a typed
//! `GalleryVM`; this file just `init`s it and hands `view.root()` to the win32 native `Window`. The win32
//! backend realizes each leaf as its native widget (button → BUTTON, combo → COMBOBOX, tree →
//! SysTreeView32, …) and owner-draws the composites; the panels/grid are layout-only.
//!
//! Why a View now: the gallery's data + commands moved out of file-scope locals into the VM, so the same
//! tree is authored once, projection-agnostically, and reused by the cell/framebuffer hosts unchanged. The
//! command wiring (each interactive control's `control.ctx = self`) lives INSIDE the View, so this host
//! does no per-control plumbing — it presents the tree and pumps. `startSync` installs the WM_TIMER tick
//! that pushes bound-Signal writes to the HWNDs (the live MVVM loop).

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");
const gallery = @import("gallery_view.zig");

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var vm = gallery.GalleryVM.init();
    var view: gallery.GalleryView = undefined;
    try view.init(&vm, alloc);
    defer view.deinit();

    var w = try win32.Window.open("prism control gallery — native (win32)", 960, 680);
    try w.present(view.root());
    w.startSync(); // the WM_TIMER tick pushes bound-Signal changes to the HWNDs
    w.pumpUntilClosed();
    w.deinit();
}
