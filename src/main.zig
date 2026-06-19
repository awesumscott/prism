//! prism demo (slice 1): build a tree, Measure → Arrange against a fixed viewport, render to a cell
//! Surface, and dump it. Proves the layout keystone without needing a live TTY (the interactive
//! ANSI-diff loop + resize handling are slice 2). `zig build run`.

const std = @import("std");
const prism = @import("prism");

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var title = prism.TextBlock.init("the enix annex");
    title.fg = .green;
    var blank = prism.TextBlock.init("");
    var sub = prism.TextBlock.init("prism - one tree, many faces");
    var rule = prism.TextBlock.init("------------------------------");
    var l1 = prism.TextBlock.init("Measure -> Arrange -> render to cells.");
    var l2 = prism.TextBlock.init("(reactivity + ANSI-diff are slice 2)");

    var panel = prism.StackPanel.init(&.{
        &title.control, &blank.control, &sub.control,
        &rule.control,  &l1.control,    &l2.control,
    });

    const W: u16 = 44;
    const H: u16 = 8;
    _ = panel.control.measure(.{ .w = W, .h = H });
    panel.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    var surface = try prism.Surface.init(alloc, W, H);
    defer surface.deinit(alloc);
    panel.control.render(&surface);

    std.debug.print("prism slice 1 - laid out {d}x{d}, desired {d}x{d}:\n", .{
        W, H, panel.control.desired.w, panel.control.desired.h,
    });
    surface.dumpPlain();
}
