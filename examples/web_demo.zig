//! Example: the browser host's program. One tree: a TextInput, a Button, a Pause button (stops the
//! picture, so the host sees idle frames), a TextBlock bound to a held-key count, and an `Image` bound to a
//! 160x120 buffer the tick repaints from the frame time. The image takes
//! focus and a physical-key `on_key_edge`, so the count follows real key-downs and key-ups. Below the
//! picture sit a Slider and a ScrollViewer over ten rows; their value and offset join the status line, so a
//! page-side test reads a drag and a wheel back from the semantic bytes. A three-row TableView takes the
//! context request (a right-click, the Menu key, Shift+F10) through `on_context`: it counts the requests and
//! the row they named into the status line, and opens a ContextMenu whose "Copy ID" puts the row's id on the
//! clipboard.
//!
//! Built for wasm32-freestanding and wasm32-wasi (reactor) by `zig build web` into `zig-out/web/`, where a
//! page drives it through the `prism_web` exports. The same file runs unchanged on a hosted target:
//!
//!   zig build run-web_demo -- --mode terminal   # the tree in a TTY (no key edges there: the count stays 0)
//!   zig build run-web_demo -- --mode semantic   # the agent projection to stderr
//!   zig build run-web_demo -Ddesktop=wgz -- --mode window   # a desktop window over wgz (desktop-host.md); without
//!                                                            # the option, `--mode window` prints a one-line summary

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");
const util = @import("example_util.zig");
const app_module = @import("prism_app");

const is_wasm = builtin.target.cpu.arch.isWasm();
const web = if (is_wasm) @import("prism_web") else void;

// A wasm program has no stderr: its log and panic go to the page.
pub const std_options: std.Options = if (is_wasm) .{ .logFn = web.logFn } else .{};
pub const panic = if (is_wasm) web.panic else std.debug.FullPanic(std.debug.defaultPanic);

const img_w = 160;
const img_h = 120;

const App = struct {
    input: prism.TextInput,
    btn: prism.Button,
    pause_btn: prism.Button,
    paused: bool = false,
    held_text: prism.TextBlock,
    held_sig: prism.Signal([]const u8),
    /// Two buffers, flipped per update: `held_sig` holds a slice of the last one written, so rewriting that buffer in place
    /// would make `Signal.set` compare the new bytes with themselves, see no change, and never repaint a same-length line.
    held_buf: [2][96]u8 = undefined,
    held_bi: u1 = 0,
    pic: prism.Image,
    pixels: [img_w * img_h]u32 = undefined,
    held: [prism.Key.count]bool = @splat(false),
    held_n: u32 = 0,
    clicks: u32 = 0,
    slider: prism.Slider,
    slider_val: u32 = 0,
    rows: [row_n]prism.TextBlock = undefined,
    row_names: [row_n][8]u8 = undefined,
    row_kids: [row_n]*prism.Control = undefined,
    row_stack: prism.StackPanel = undefined,
    viewer: prism.ScrollViewer = undefined,
    scroll_y: u32 = 0,
    table: prism.TableView = undefined,
    /// The context requests the table's hook has seen, and the data row the last one named (-1 = none).
    ctx_n: u32 = 0,
    ctx_row: i32 = -1,
    /// How many times "Copy ID" has fired (the web check tells a keyboard-opened menu's Enter from a pointer-opened one's).
    copies: u32 = 0,
    /// A radio group (three radios sharing `radio_sig`) and a toolbar (two buttons): each is one Tab stop with arrows inside.
    radio_sig: prism.Signal(usize) = prism.Signal(usize).init(1),
    radios: [3]prism.RadioButton = undefined,
    radio_kids: [3]*prism.Control = undefined,
    radio_row: prism.StackPanel = undefined,
    tool_btns: [2]prism.Button = undefined,
    tool_kids: [2]*prism.Control = undefined,
    toolbar: prism.ToolBar = undefined,
    kids: [10]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,
    focus: [12]*prism.Control = undefined,
};

const row_n = 10;

const tbl_cols = [_]prism.Column{ .{ .title = "ID", .width = 7 }, .{ .title = "Name", .width = 8 } };
const tbl_r0 = [_][]const u8{ "A-101", "alpha" };
const tbl_r1 = [_][]const u8{ "B-202", "beta" };
const tbl_r2 = [_][]const u8{ "C-303", "gamma" };
const tbl_rows = [_][]const []const u8{ &tbl_r0, &tbl_r1, &tbl_r2 };

/// The overlay the context menu is pushed into: static, because on wasm it outlives `runApp`.
var layer: prism.OverlayLayer = .{};
const menu_items = [_]prism.ContextMenuItem{
    .{ .menu_item = .{ .label = "Copy &ID", .action = copyId } },
};
var menu = prism.ContextMenu.init(&menu_items);

var app: *App = undefined;

fn showHeld(a: *App) void {
    a.held_bi ^= 1;
    const msg = std.mem.print(&a.held_buf[a.held_bi], "keys held: {d}  clicks: {d}  paused: {d}  slider: {d}  scroll: {d}  ctx: {d}  ctx_row: {d}  copies: {d}", .{ a.held_n, a.clicks, @intFromBool(a.paused), a.slider_val, a.scroll_y, a.ctx_n, a.ctx_row, a.copies }) catch "keys held";
    a.held_sig.set(msg);
    a.held_text.control.name = msg; // the semantic face names the counters too, so a page-side reader sees them
}

fn onClick(_: *prism.Control, ctx: ?*anyopaque) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    a.clicks += 1;
    showHeld(a);
}

fn onSlide(_: *prism.Control, v: f32, ctx: ?*anyopaque) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    a.slider_val = @intFromFloat(@round(v));
    showHeld(a);
}

fn onPause(_: *prism.Control, ctx: ?*anyopaque) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    a.paused = !a.paused;
    showHeld(a);
}

fn copyId(_: ?*anyopaque) void {
    if (app.ctx_row < 0) return;
    _ = prism.clipboard.setText(tbl_rows[@intCast(app.ctx_row)][0]);
    app.copies += 1;
    showHeld(app);
}

fn onContext(c: *prism.Control, row: ?prism.DataRow, x: u16, y: u16, source: prism.ContextRequest.Source, ctx: ?*anyopaque) void {
    const a: *App = @ptrCast(@alignCast(ctx.?));
    a.ctx_n += 1;
    a.ctx_row = if (row) |r| @intCast(r.index()) else -1;
    showHeld(a);
    if (row == null) return;
    menu.close(); // a request while it is up moves it: close, then open at the new point
    menu.resetForOpen();
    menu.openFor(&layer, c, .{ .x = x, .y = y, .source = source }) catch {}; // NoBounds before the first composite: nothing to show yet
}

fn onEdge(_: *prism.Control, edge: prism.KeyEdge) bool {
    if (edge.key == .tab) return false; // Tab is focus movement: a control that takes every key must still let it pass
    const i = @backingInt(edge.key);
    switch (edge.action) {
        .down => if (!app.held[i]) {
            app.held[i] = true;
            app.held_n += 1;
        },
        .up => if (app.held[i]) {
            app.held[i] = false;
            app.held_n -= 1;
        },
        .repeat => return true,
    }
    showHeld(app);
    return true;
}

/// A moving plasma, a function of frame time alone.
fn paint(a: *App, now: prism.Instant) void {
    util.plasma(&a.pixels, img_w, img_h, now);
    a.pic.control.invalidate(.visual);
}

fn onTick(_: ?*anyopaque, tick: prism.Tick) void {
    if (!app.paused) paint(app, tick.now);
    // The viewer has no change callback: the tick reads its offset.
    if (app.viewer.scroll_y != app.scroll_y) {
        app.scroll_y = app.viewer.scroll_y;
        showHeld(app);
    }
}

fn buildTree(alloc: std.mem.Allocator) anyerror!*prism.Control {
    const a = try alloc.create(App);
    app = a;
    a.* = .{
        .input = prism.TextInput.init(),
        .btn = prism.Button.init("Click me", &.{.{ .verb = .invoke, .handler = onClick }}),
        .pause_btn = prism.Button.init("&Pause", &.{.{ .verb = .invoke, .handler = onPause }}),
        .held_text = prism.TextBlock.init(""),
        .held_sig = prism.Signal([]const u8).init(""),
        .pic = prism.Image.init("a frame-rate picture"),
        .slider = try prism.Slider.init(.{ .min = 0, .max = 100, .step = 5, .value = 0, .name = "level" }),
    };
    a.input.control.name = "your name";
    a.slider.on_change = onSlide;
    a.slider.control.ctx = a;
    for (&a.rows, 0..) |*r, i| {
        const name = std.mem.print(&a.row_names[i], "row {d}", .{i}) catch "row";
        r.* = prism.TextBlock.init(name);
        r.control.role = .label; // the semantic face names what a reader is to hear
        r.control.name = name;
        a.row_kids[i] = &r.control;
    }
    a.row_stack = prism.StackPanel.init(&a.row_kids);
    a.viewer = prism.ScrollViewer.init(alloc, &a.row_stack.control);
    a.viewer.show_scrollbar = true;
    a.viewer.control.name = "demo rows"; // the normal accessible name; the page's fallback shows only for an unnamed Viewer
    a.table = try prism.TableView.init(alloc, &tbl_cols, &tbl_rows);
    a.table.on_context = onContext;
    a.table.control.ctx = a;
    a.btn.control.ctx = a;
    a.pause_btn.control.ctx = a;
    a.held_text.control.role = .label;
    try a.held_text.bindText(&a.held_sig);
    showHeld(a);
    paint(a, prism.Instant.fromMicros(0));
    a.pic.bindPixels(img_w, img_h, &a.pixels);
    a.pic.control.on_key_edge = onEdge;
    const radio_labels = [3][]const u8{ "Small", "Medium", "Large" };
    for (&a.radios, &a.radio_kids, radio_labels, 0..) |*r, *k, label, i| {
        r.* = prism.RadioButton.init(label, i, &a.radio_sig);
        k.* = &r.control;
    }
    a.radio_row = prism.StackPanel.init(&a.radio_kids);
    a.radio_row.orientation = .horizontal;
    a.radio_row.control.name = "Size";
    const tool_labels = [2][]const u8{ "Bold", "Italic" };
    for (&a.tool_btns, &a.tool_kids, tool_labels) |*b, *k, label| {
        b.* = prism.Button.init(label, &.{.{ .verb = .invoke }});
        k.* = &b.control;
    }
    a.toolbar = prism.ToolBar.init(&a.tool_kids);
    a.kids = .{ &a.input.control, &a.btn.control, &a.pause_btn.control, &a.held_text.control, &a.pic.control, &a.slider.control, &a.viewer.control, &a.table.control, &a.radio_row.control, &a.toolbar.control };
    a.stack = prism.StackPanel.init(&a.kids);
    a.focus = .{
        &a.input.control,     &a.btn.control,       &a.pause_btn.control, &a.pic.control,          &a.slider.control,       &a.viewer.control, &a.table.control,
        &a.radios[0].control, &a.radios[1].control, &a.radios[2].control, &a.tool_btns[0].control, &a.tool_btns[1].control,
    };
    return &a.stack.control;
}

fn focusItems(_: *prism.Control) []const *prism.Control {
    return &app.focus;
}

pub fn main(init: std.process.Init.Minimal) !void {
    try app_module.runApp(buildTree, .{
        .args = init.args,
        .width = 60,
        .height = 24,
        .focus_from = focusItems,
        .overlay = &layer,
        .on_tick = onTick,
    });
}
