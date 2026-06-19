//! Example (Windows only): the win32 native-widget projection — resize + orientation + commands. A 2×1
//! `Grid` (two equal star columns) holds two `StackPanel`s: a VERTICAL stack (label + buttons + a
//! checkbox) on the left, a HORIZONTAL stack (three buttons) on the right. `present` maps each leaf to a
//! real USER32 widget; the panels/grid are layout-only (no HWND) and just position them. Resizing the
//! window reflows the whole tree (WM_SIZE → relayout → MoveWindow), and clicking a button / toggling the
//! checkbox routes a WM_COMMAND back through the control's cap-checked action — here retitling the window.
//! Build/run on Windows: `zig build run-win32_window` (cross-compile: `zig build -Dtarget=…-windows-gnu`).

const prism = @import("prism");
const win32 = @import("prism_win32");

fn retitle(ctx: ?*anyopaque, msg: []const u8) void {
    const win: *win32.Window = @ptrCast(@alignCast(ctx.?)); // ctx = the Window (wired below)
    win.setTitle(msg) catch {};
}
fn onTop(_: *prism.Control, ctx: ?*anyopaque) void {
    retitle(ctx, "clicked: Top");
}
fn onMiddle(_: *prism.Control, ctx: ?*anyopaque) void {
    retitle(ctx, "clicked: Middle");
}
fn onA(_: *prism.Control, ctx: ?*anyopaque) void {
    retitle(ctx, "clicked: A");
}
fn onB(_: *prism.Control, ctx: ?*anyopaque) void {
    retitle(ctx, "clicked: B");
}
fn onC(_: *prism.Control, ctx: ?*anyopaque) void {
    retitle(ctx, "clicked: C");
}
fn onToggle(_: *prism.Control, on: bool, ctx: ?*anyopaque) void {
    retitle(ctx, if (on) "checkbox: ON" else "checkbox: OFF");
}

pub fn main() !void {
    // left cell — a VERTICAL StackPanel (the default orientation)
    var l_left = prism.TextBlock.init("Vertical stack:");
    var b_top = prism.Button.init("Top", &.{.{ .verb = .invoke, .handler = onTop }});
    var b_mid = prism.Button.init("Middle", &.{.{ .verb = .invoke, .handler = onMiddle }});
    var cb = prism.Checkbox.init("A checkbox", false);
    cb.on_change = onToggle;
    var left = prism.StackPanel.init(&.{ &l_left.control, &b_top.control, &b_mid.control, &cb.control });

    // right cell — a HORIZONTAL StackPanel
    var b_a = prism.Button.init("A", &.{.{ .verb = .invoke, .handler = onA }});
    var b_b = prism.Button.init("B", &.{.{ .verb = .invoke, .handler = onB }});
    var b_c = prism.Button.init("C", &.{.{ .verb = .invoke, .handler = onC }});
    var right = prism.StackPanel.init(&.{ &b_a.control, &b_b.control, &b_c.control });
    right.orientation = .horizontal;

    // a 2×1 Grid: two equal star columns, one star row — each cell holds a StackPanel
    const cols = [_]prism.Track{ .{ .star = 1 }, .{ .star = 1 } };
    const rows = [_]prism.Track{.{ .star = 1 }};
    const kids = [_]*prism.Control{ &left.control, &right.control };
    const place = [_]prism.GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 } };
    var grid = prism.Grid.init(&cols, &rows, &kids, &place);

    var w = try win32.Window.open("the enix annex · prism — resize me; click the buttons", 640, 360);
    // wire each interactive control's command context to the window (so handlers can retitle it)
    for ([_]*prism.Control{ &b_top.control, &b_mid.control, &cb.control, &b_a.control, &b_b.control, &b_c.control }) |c| c.ctx = &w;
    try w.present(&grid.control);
    w.pumpUntilClosed();
}
