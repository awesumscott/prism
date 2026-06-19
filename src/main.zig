//! prism demo. Slice 1: build a tree, Measure → Arrange, render to a cell Surface, dump it. Slice 2:
//! a `Signal`-bound TextBlock — change the signal, observe the invalidation, re-render, and emit the
//! MINIMAL ANSI delta between frames (shown escaped so it's legible, not interpreted). Headless: no
//! live TTY needed (the interactive raw-mode loop + resize is slice 3). `zig build run`.

const std = @import("std");
const prism = @import("prism");

fn printEscaped(s: []const u8) void {
    for (s) |b| {
        if (b == 0x1b) std.debug.print("\\e", .{}) else std.debug.print("{c}", .{b});
    }
    std.debug.print("\n", .{});
}

pub fn main() !void {
    // `zig build run -Dlive` drives the interactive raw-mode loop (a real TTY); the default is the
    // headless dump (verifiable without a TTY).
    if (@import("build_options").live) {
        return @import("term.zig").runLive();
    }

    const alloc = std.heap.page_allocator;
    const W: u16 = 44;
    const H: u16 = 6;

    // A data signal bound into the view (explicit-deps: bindText subscribes the TextBlock).
    var status = prism.Signal([]const u8).init("status: idle");

    var title = prism.TextBlock.init("the enix annex");
    title.fg = .green;
    var blank = prism.TextBlock.init("");
    var sub = prism.TextBlock.init("prism - signal -> invalidate -> diff");
    var line = prism.TextBlock.init("");
    line.bindText(&status); // <-- the binding

    var panel = prism.StackPanel.init(&.{ &title.control, &blank.control, &sub.control, &line.control });

    // A minimal "frame": lay out + render into `dst`. (The dirty-flag-driven scheduler that skips
    // unchanged work is slice 3; here we always lay out so the diff is the star.)
    const frame = struct {
        fn render(root: *prism.Control, dst: *prism.Surface, w: u16, h: u16) void {
            _ = root.measure(.{ .w = w, .h = h });
            root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
            @memset(dst.cells, .{});
            root.render(dst);
        }
    }.render;

    var front = try prism.Surface.init(alloc, W, H);
    defer front.deinit(alloc);
    var back = try prism.Surface.init(alloc, W, H);
    defer back.deinit(alloc);

    // Frame 1.
    frame(&panel.control, &front, W, H);
    std.debug.print("frame 1:\n", .{});
    front.dumpPlain();

    // A data change. Note the binding invalidates the bound node's measure (its width may change).
    line.control.needs_measure = false; // clear to observe the effect
    status.set("status: 3 windows, 1 agent attached");
    std.debug.print("\nafter status.set(): line.needs_measure = {}\n", .{line.control.needs_measure});

    // Frame 2 + the minimal delta between them.
    frame(&panel.control, &back, W, H);
    std.debug.print("\nframe 2:\n", .{});
    back.dumpPlain();

    var delta = prism.AnsiBuf{};
    prism.diffToAnsi(&front, &back, &delta);
    std.debug.print("\nminimal ANSI delta ({d} cells, {d} bytes):\n", .{ delta.changed, delta.slice().len });
    printEscaped(delta.slice());

    // --- slice 3: the semantic projection — the SAME tree seen through two cap-sets --------------
    const ADMIN: prism.Cap = 1;
    const SECRET: prism.Cap = 2;
    var save = prism.TextBlock.init("Save");
    save.control.role = .button;
    save.control.name = "Save";
    save.control.actions = &.{.{ .verb = .invoke }}; // public
    var del = prism.TextBlock.init("Delete");
    del.control.role = .button;
    del.control.name = "Delete";
    del.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN }}; // gated
    var key = prism.TextBlock.init("k");
    key.control.role = .field;
    key.control.name = "API key";
    key.control.observe_cap = SECRET;
    key.control.tombstone = true; // sealed, not omitted
    var form = prism.StackPanel.init(&.{ &save.control, &del.control, &key.control });
    form.control.role = .group;
    form.control.name = "settings";

    std.debug.print("\nsemantic view - untrusted agent (caps: none):\n", .{});
    var agent = prism.SemanticText{};
    prism.semanticView(&form.control, .{}, &agent);
    std.debug.print("{s}", .{agent.slice()});

    std.debug.print("\nsemantic view - the user (caps: admin + secret):\n", .{});
    var owner = prism.SemanticText{};
    prism.semanticView(&form.control, .{ .held = &.{ ADMIN, SECRET } }, &owner);
    std.debug.print("{s}", .{owner.slice()});
}
