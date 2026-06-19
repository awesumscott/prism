//! Example: the projections tour (headless — `zig build run`, runs anywhere, no TTY). Builds ONE
//! dashboard tree out of every control — `Border` ▸ `StackPanel` ▸ `Grid` of `TextBlock`/`Button`/
//! `Checkbox` rows, with a `Signal`-bound value and Unicode cluster text — and shows the tree's
//! projections: the cell render (dumped), the minimal ANSI diff after a reactive change (the scheduler
//! skips an idle frame), display-width measurement, and the capability-shaped semantic view +
//! drive-by-verb. For the interactive version see `dashboard.zig` (`zig build run-dashboard`).

const std = @import("std");
const prism = @import("prism");

const ADMIN: prism.Cap = 1; // a held cap that gates Delete + the API-key field
const SECRET: prism.Cap = 2;

// An action handler reaches its effect through the control's `ctx` (set at wire time) — here the status
// signal a button's verb writes. No file-scope handle.
fn onSave(_: *prism.Control, ctx: ?*anyopaque) void {
    const s: *prism.Signal([]const u8) = @ptrCast(@alignCast(ctx.?));
    s.set("status: saved by the agent (verb invoke)");
}

fn printEscaped(s: []const u8) void {
    for (s) |b| {
        if (b == 0x1b) std.debug.print("\\e", .{}) else std.debug.print("{c}", .{b});
    }
    std.debug.print("\n", .{});
}

/// A label cell — a `.label`-role TextBlock that also names itself in the semantic tree.
fn label(text: []const u8) prism.TextBlock {
    var t = prism.TextBlock.init(text);
    t.control.role = .label;
    t.control.name = text;
    return t;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const W: u16 = 52;
    const H: u16 = 10;

    // (No glyph wiring: Checkbox follows prism.glyphs, which defaults to Unicode. A terminal app gets
    // auto-detection via Terminal.init; to force ASCII anywhere, call prism.glyphs.force(.ascii7).)
    var status = prism.Signal([]const u8).init("status: idle");

    // ── the dashboard tree: Border ▸ StackPanel ▸ [ title, Grid form ] ──────────────────────────────
    var title = prism.TextBlock.init("the enix annex · prism");
    title.fg = .green;

    // a label/value form as a Grid: col 0 = fixed-width labels, col 1 = star (fills the rest).
    var l_status = label("status");
    var v_status = prism.TextBlock.init("");
    v_status.bindText(&status); // the bound value (explicit-deps)

    var l_uni = label("unicode");
    var v_uni = prism.TextBlock.init("日本 café ☕ 😀 🇺🇸"); // wide CJK + combining + emoji + a flag
    v_uni.fg = .cyan;

    var l_save = label("save");
    var btn_save = prism.Button.init("Save", &.{.{ .verb = .invoke, .handler = onSave }}); // public
    btn_save.control.ctx = &status; // onSave reaches the status signal through ctx (no global)
    var l_del = label("delete");
    var btn_del = prism.Button.init("Delete", &.{.{ .verb = .invoke, .cap = ADMIN }}); // gated

    var l_key = label("api key");
    var v_key = prism.TextBlock.init("sk-•••");
    v_key.control.role = .field;
    v_key.control.name = "API key";
    v_key.control.observe_cap = SECRET; // unobservable without SECRET…
    v_key.control.tombstone = true; // …but sealed (disclosed as existing), not silently omitted

    var l_opt = label("options");
    var cb_wrap = prism.Checkbox.init("wrap text", false); // a toggle: role .toggle, verb .toggle

    const cols = [_]prism.Track{ .{ .fixed = 9 }, .{ .star = 1 } };
    const rows = [_]prism.Track{ .auto, .auto, .auto, .auto, .auto, .auto };
    const kids = [_]*prism.Control{
        &l_status.control, &v_status.control,
        &l_uni.control,    &v_uni.control,
        &l_save.control,   &btn_save.control,
        &l_del.control,    &btn_del.control,
        &l_key.control,    &v_key.control,
        &l_opt.control,    &cb_wrap.control,
    };
    const place = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
        .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
        .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
        .{ .row = 4, .col = 0 }, .{ .row = 4, .col = 1 },
        .{ .row = 5, .col = 0 }, .{ .row = 5, .col = 1 },
    };
    var form = prism.Grid.init(&cols, &rows, &kids, &place);
    form.control.role = .group;
    form.control.name = "settings";

    var stack = prism.StackPanel.init(&.{ &title.control, &form.control });
    var border = prism.Border.init(&stack.control);
    border.fg = .blue;

    // ── projection 1: the cell render (driven by the dirty-flag Scheduler) ───────────────────────────
    var front = try prism.Surface.init(alloc, W, H);
    defer front.deinit(alloc);
    var back = try prism.Surface.init(alloc, W, H);
    defer back.deinit(alloc);
    var sched = prism.Scheduler.init(&border.control);
    const area = prism.Rect{ .x = 0, .y = 0, .w = W, .h = H };

    _ = sched.frame(&front, area); // first frame: the tree starts dirty ⇒ lays out + paints
    std.debug.print("one tree → cell render (Border ▸ StackPanel ▸ Grid; Button + Unicode clusters):\n", .{});
    front.dumpPlain();

    // ── projection 1b: a reactive change → the minimal ANSI diff; then an idle frame is skipped ──────
    status.set("status: 3 windows · 1 agent attached"); // changing the bound signal invalidates v_status
    const painted = sched.frame(&back, area);
    var delta = prism.AnsiBuf{};
    prism.diffToAnsi(&front, &back, &delta);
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
    prism.semanticView(&form.control, .{}, &agent);
    std.debug.print("{s}", .{agent.slice()});

    std.debug.print("\nsemantic view — the user (caps: admin + secret):\n", .{});
    var owner = prism.SemanticText{};
    prism.semanticView(&form.control, .{ .held = &.{ ADMIN, SECRET } }, &owner);
    std.debug.print("{s}", .{owner.slice()});

    // ── projection 2b: an agent DRIVES the tree by verb, cap-checked ─────────────────────────────────
    std.debug.print("\nagent drives the UI by verb (caps: none):\n", .{});
    prism.invokeAction(&btn_save.control, .invoke, .{}) catch |e| std.debug.print("  invoke(Save): {s}\n", .{@errorName(e)});
    std.debug.print("  invoke(Save) → status is now \"{s}\"\n", .{status.get()});
    if (prism.invokeAction(&btn_del.control, .invoke, .{})) {
        std.debug.print("  invoke(Delete) → invoked\n", .{});
    } else |e| {
        std.debug.print("  invoke(Delete) → {s} (no ADMIN cap; same gate that hid it above)\n", .{@errorName(e)});
    }
    prism.invokeAction(&cb_wrap.control, .toggle, .{}) catch {}; // the same verb the keyboard's Space uses
    std.debug.print("  toggle(wrap text) → checked = {}\n", .{cb_wrap.checked});

    // the toggle invalidated the checkbox ⇒ re-render the tree (the box flips to [x] in place).
    std.debug.print("\nre-render after the agent's edits (status + the checkbox flip):\n", .{});
    _ = sched.frame(&front, area);
    front.dumpPlain();
}
