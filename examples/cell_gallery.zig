//! Example: the control gallery hosted through the **cell** projection (`zig build run-cell_gallery`,
//! runs anywhere, no TTY). A thin host over `gallery_view.zig`'s `GalleryView`/`GalleryVM` pair —
//! identical in shape to `win32_gallery.zig` on the win32 side and `fb_gallery.zig` on the pixel side.
//!
//! One View, three hosts: this file proves `GalleryView.root()` passes through the cell projection
//! (`Surface` + `Scheduler`) unchanged — no per-control plumbing here, just `init` + `root()` + `frame`.

const std = @import("std");
const prism = @import("prism");
const gallery = @import("gallery_view.zig");

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const W: u16 = 80;
    const H: u16 = 50;

    var vm = gallery.GalleryVM.init();
    var view: gallery.GalleryView = undefined;
    try view.init(&vm, alloc);
    defer view.deinit();

    var surface = try prism.Surface.init(alloc, W, H);
    defer surface.deinit(alloc);
    var sched = prism.Scheduler.init(view.root());
    const area = prism.Rect{ .x = 0, .y = 0, .w = W, .h = H };

    // First frame: the View starts dirty → layout + paint.
    _ = sched.frame(&surface, area);
    std.debug.print("GalleryView → cell render ({d}×{d})\n", .{ W, H });
    dump(&surface);

    // Drive a command through the VM → signal update → reactive repaint.
    vm.increment();
    const painted = sched.frame(&surface, area);
    std.debug.print("\n[after vm.increment(); reactive repaint: {}]\n", .{painted});
    dump(&surface);
}

/// Prints a surface's plain dump to stderr (the example's verifiable output).
fn dump(s: *const prism.Surface) void {
    var buf: [256]u8 = undefined;
    const stderr = std.debug.lockStderr(&buf);
    defer std.debug.unlockStderr();
    const w = &stderr.file_writer.interface;
    s.dumpPlain(w) catch return;
    w.flush() catch return;
}
