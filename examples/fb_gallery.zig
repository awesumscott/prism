//! Example: the control gallery hosted through the **framebuffer** projection (`zig build run-fb_gallery`,
//! runs anywhere, no display). A thin host over `gallery_view.zig`'s `GalleryView`/`GalleryVM` pair —
//! the pixel sibling of `cell_gallery.zig` (cell) and `win32_gallery.zig` (native).
//!
//! One View, three hosts: this file proves `GalleryView.root()` passes through the framebuffer projection
//! (`Surface` → `prism.framebuffer.present` → pixel buffer) unchanged — no per-control plumbing here.
//!
//! In a real Enix graphical console the `*fb.pixels` slice points at the mapped GOP/VESA framebuffer;
//! here we allocate a heap buffer and report statistics (non-zero pixel count) to prove it painted.

const std = @import("std");
const prism = @import("prism");
const gallery = @import("gallery_view.zig");

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    // Cell dimensions — the framebuffer will be cell_w * cell_h pixels per cell.
    const COLS: u16 = 80;
    const ROWS: u16 = 50;
    const FONT = prism.framebuffer.font8x8; // the built-in 8×8 ASCII bitmap font
    const PW: u32 = @as(u32, COLS) * FONT.cellW();
    const PH: u32 = @as(u32, ROWS) * FONT.cellH();

    var vm = gallery.GalleryVM.init();
    var view: gallery.GalleryView = undefined;
    try view.init(&vm, alloc);
    defer view.deinit();

    // Cell render pass (the intermediate step the framebuffer path builds on).
    var surface = try prism.Surface.init(alloc, COLS, ROWS);
    defer surface.deinit(alloc);
    var sched = prism.Scheduler.init(view.root());
    const area = prism.Rect{ .x = 0, .y = 0, .w = COLS, .h = ROWS };
    _ = sched.frame(&surface, area);

    // Pixel buffer — 32-bit RGBX, pitch == width (packed rows).
    const pixels = try alloc.alloc(u32, PW * PH);
    defer alloc.free(pixels);
    @memset(pixels, 0);

    const fb = prism.framebuffer.Framebuffer{
        .pixels = pixels,
        .width = PW,
        .height = PH,
        .pitch = PW,
    };
    prism.framebuffer.present(&surface, fb, FONT, &prism.framebuffer.default_palette);

    // Count non-zero pixels to prove the tree actually painted something.
    var nonzero: usize = 0;
    for (pixels) |p| if (p != 0) {
        nonzero += 1;
    };

    std.debug.print(
        "GalleryView → framebuffer render: {d}×{d} cells → {d}×{d} px ({d} non-zero pixels)\n",
        .{ COLS, ROWS, PW, PH, nonzero },
    );

    // Drive a VM command → signal update → reactive repaint → re-blit.
    vm.increment();
    _ = sched.frame(&surface, area);
    @memset(pixels, 0);
    prism.framebuffer.present(&surface, fb, FONT, &prism.framebuffer.default_palette);
    var nonzero2: usize = 0;
    for (pixels) |p| if (p != 0) {
        nonzero2 += 1;
    };
    std.debug.print(
        "[after vm.increment(); re-blit: {d} non-zero pixels]\n",
        .{nonzero2},
    );
}
