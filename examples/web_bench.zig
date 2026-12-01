//! The browser host's per-frame cost benchmark program (`zig build web-bench-build`, `node tools/web-bench.mjs`).
//! `web_demo`'s tree (a TextInput, two Buttons, a TextBlock and a frame-rate `Image` repainted every tick),
//! optionally with the 49-control `GalleryScene` beside it. `bench_options.gallery` picks the tree; `bench_options.stub_rgba` is read by
//! `web_core.zig` (through this root's `prism_web_bench_stub_rgba`) to skip the RGBA conversion, so the
//! split between paint and conversion is a difference of two builds. Never part of the gate.

const std = @import("std");
const prism = @import("prism");
const app_module = @import("prism_app");
const web = @import("prism_web");
const bench_options = @import("bench_options");

pub const prism_web_bench_stub_rgba = bench_options.stub_rgba;

pub const std_options: std.Options = .{ .logFn = web.logFn };
pub const panic = web.panic;

const img_w = 160;
const img_h = 120;

const App = struct {
    input: prism.TextInput,
    btn: prism.Button,
    pause_btn: prism.Button,
    held_text: prism.TextBlock,
    pic: prism.Image,
    pixels: [img_w * img_h]u32 = undefined,
    scene: prism.gallery.GalleryScene = undefined,
    kids: [6]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,
    arena: std.heap.ArenaAllocator,
};

var app: *App = undefined;

fn paint(a: *App, now: prism.Instant) void {
    const t: u32 = @truncate(now.since(prism.Instant.fromMicros(0)).ms() / 16);
    var y: u32 = 0;
    while (y < img_h) : (y += 1) {
        var x: u32 = 0;
        while (x < img_w) : (x += 1) {
            a.pixels[y * img_w + x] = (((x +% t) & 0xFF) << 16) | (((y +% t *% 2) & 0xFF) << 8) | (((x ^ y) +% t *% 3) & 0xFF);
        }
    }
    a.pic.control.invalidate(.visual);
}

fn onTick(_: ?*anyopaque, tick: prism.Tick) void {
    paint(app, tick.now);
}

fn buildTree(alloc: std.mem.Allocator) anyerror!*prism.Control {
    const a = try alloc.create(App);
    app = a;
    a.arena = std.heap.ArenaAllocator.init(alloc);
    a.input = prism.TextInput.init();
    a.btn = prism.Button.init("Click me", &.{});
    a.pause_btn = prism.Button.init("Pause", &.{});
    a.held_text = prism.TextBlock.init("keys held: 0  clicks: 0  paused: 0");
    a.pic = prism.Image.init("a frame-rate picture");
    paint(a, prism.Instant.fromMicros(0));
    a.pic.bindPixels(img_w, img_h, &a.pixels);
    a.kids[0] = &a.input.control;
    a.kids[1] = &a.btn.control;
    a.kids[2] = &a.pause_btn.control;
    a.kids[3] = &a.held_text.control;
    a.kids[4] = &a.pic.control;
    var n: usize = 5;
    if (bench_options.gallery) {
        try a.scene.init(a.arena.allocator());
        a.kids[5] = a.scene.root();
        n = 6;
    }
    a.stack = prism.StackPanel.init(a.kids[0..n]);
    return &a.stack.control;
}

pub fn main(init: std.process.Init.Minimal) !void {
    try app_module.runApp(buildTree, .{ .args = init.args, .width = 60, .height = 24, .on_tick = onTick });
}
