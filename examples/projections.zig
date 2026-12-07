//! Example: the projections tour (headless — `zig build run`, runs anywhere, no TTY). Builds the SAME
//! tree `dashboard.zig`/`a11y_reader.zig`/`runapp_demo.zig` share (`app_tree.zig`'s `buildTree` — Border
//! ▸ StackPanel ▸ Grid of `TextBlock`/`Button`/`Checkbox` rows, a `Signal`-bound value, Unicode cluster
//! text) and shows the tree's projections: the cell render (dumped), the minimal ANSI diff after a
//! reactive change (the scheduler skips an idle frame), display-width measurement, and the
//! capability-shaped semantic view + drive-by-verb. For the interactive version see `dashboard.zig`
//! (`zig build run-dashboard`).
//!
//! Extracted onto the shared tree 2026-08-11 (reuse-sweep followups, Enix's prism-core-render.md finding 3a)
//! — this file used to inline its own byte-for-byte copy of `app_tree.zig`'s tree; converging it here
//! closes the last standalone example (`dashboard.zig`/`a11y_reader.zig`/`runapp_demo.zig` already
//! shared the tree — see `app_tree.zig`'s own doc comment for the founding thesis this demonstrates).

const std = @import("std");
const prism = @import("prism");
const app_tree = @import("app_tree.zig");

fn printEscaped(s: []const u8) void {
    for (s) |b| {
        if (b == 0x1b) std.debug.print("\\e", .{}) else std.debug.print("{c}", .{b});
    }
    std.debug.print("\n", .{});
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const W: u16 = 52;
    const H: u16 = 10;

    const root = try app_tree.buildTree(alloc);
    const a = app_tree.app(root);

    // ── projection 1: the cell render (driven by the dirty-flag Scheduler) ───────────────────────────
    var front = try prism.Surface.init(alloc, W, H);
    defer front.deinit(alloc);
    var back = try prism.Surface.init(alloc, W, H);
    defer back.deinit(alloc);
    var sched = prism.Scheduler.init(root);
    const area = prism.Rect{ .x = 0, .y = 0, .w = W, .h = H };

    _ = sched.frame(&front, area); // first frame: the tree starts dirty ⇒ lays out + paints
    std.debug.print("one tree → cell render (Border ▸ StackPanel ▸ Grid; Button + Unicode clusters):\n", .{});
    dump(&front);

    // ── projection 1b: a reactive change → the minimal ANSI diff; then an idle frame is skipped ──────
    a.status.set("status: 3 windows · 1 agent attached"); // changing the bound signal invalidates v_status
    const painted = sched.frame(&back, area);
    var delta = prism.AnsiBuf{};
    std.debug.assert(try prism.diffToAnsi(&front, &back, &delta)); // a status-line change fits one buffer
    std.debug.print("\nstatus signal changed → painted={}, minimal delta ({d} cells, {d} bytes):\n", .{ painted, delta.changed, delta.slice().len });
    printEscaped(delta.slice());
    std.debug.print("next frame with no change → scheduler paints? {} (idle ⇒ skipped)\n", .{sched.frame(&back, area)});

    // ── projection 1c: column-accurate measurement (display width, not byte length) ──────────────────
    std.debug.print("\ndisplay width (columns, not bytes):\n", .{});
    inline for (.{ "café", "日本", "😀", "🇺🇸", "e\u{0301}" }) |sample| {
        std.debug.print("  \"{s}\"  bytes={d}  columns={d}\n", .{ sample, sample.len, prism.unicode.displayWidth(sample) });
    }

    // ── projection 2: the capability-shaped semantic view — the SAME tree, two cap-sets ──────────────
    std.debug.print("\nsemantic view — untrusted agent (caps: none):\n", .{});
    var agent = prism.SemanticText{};
    prism.semanticView(&a.grid.control, .{ .host_focused = true, .overlay = null }, &agent);
    var agent_out: [prism.SemanticText.REPORT_CAP]u8 = undefined;
    std.debug.print("{s}", .{agent.report(&agent_out)});

    std.debug.print("\nsemantic view — the user (caps: admin + secret):\n", .{});
    var owner = prism.SemanticText{};
    prism.semanticView(&a.grid.control, .{ .caps = .{ .held = &.{ app_tree.ADMIN, app_tree.SECRET } }, .host_focused = true, .overlay = null }, &owner);
    var owner_out: [prism.SemanticText.REPORT_CAP]u8 = undefined;
    std.debug.print("{s}", .{owner.report(&owner_out)});

    // ── projection 2b: an agent DRIVES the tree by verb, cap-checked ─────────────────────────────────
    std.debug.print("\nagent drives the UI by verb (caps: none):\n", .{});
    prism.invokeAction(&a.btn_save.control, .invoke, .{}) catch |e| std.debug.print("  invoke(Save): {s}\n", .{@errorName(e)});
    std.debug.print("  invoke(Save) → status is now \"{s}\"\n", .{a.status.get()});
    if (prism.invokeAction(&a.btn_del.control, .invoke, .{})) {
        std.debug.print("  invoke(Delete) → invoked\n", .{});
    } else |e| {
        std.debug.print("  invoke(Delete) → {s} (no ADMIN cap; same gate that hid it above)\n", .{@errorName(e)});
    }
    prism.invokeAction(&a.cb_wrap.control, .toggle, .{}) catch {}; // the same verb the keyboard's Space uses
    std.debug.print("  toggle(wrap text) → checked = {}\n", .{a.cb_wrap.isChecked()});

    // the toggle invalidated the checkbox ⇒ re-render the tree (the box flips to [x] in place).
    std.debug.print("\nre-render after the agent's edits (status + the checkbox flip):\n", .{});
    _ = sched.frame(&front, area);
    dump(&front);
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
