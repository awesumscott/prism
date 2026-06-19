//! Hosted-terminal backend dispatcher + the shared interactive loop. `Terminal` is comptime-selected by
//! target OS — POSIX (Linux/macOS/BSD) or Windows — and exposes one small surface (`init`/`deinit`/
//! `querySize`/`readByte`/`present` + `w`/`h`). `runLive` is platform-agnostic: it only touches that
//! surface + the (pure) library, so the demo runs unchanged on every terminal. (Enix is NOT here — it's
//! a display-server/VGA backend, see `enix.zig`.)

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

pub const Terminal = switch (builtin.os.tag) {
    .windows => @import("term_windows.zig").Terminal,
    else => @import("term_posix.zig").Terminal, // linux, macos, *bsd
};

// ── live-demo state: the buttons' action handlers are plain fn pointers, so they reach the shared
// counter + its bound signal through file-scope handles. The signal text is double-buffered because
// `Signal.set` compares by CONTENT — the previous value must stay intact across the compare.
var g_counter: i32 = 0;
var g_count_sig: ?*prism.Signal([]const u8) = null;
var g_count_buf: [2][32]u8 = undefined;
var g_count_bi: u1 = 0;
fn refreshCounter() void {
    if (g_count_sig) |s| {
        const t = std.fmt.bufPrint(&g_count_buf[g_count_bi], "counter: {d}", .{g_counter}) catch "counter";
        s.set(t);
        g_count_bi ^= 1;
    }
}
fn onInc(_: *prism.Control) void {
    g_counter += 1;
    refreshCounter();
}
fn onDec(_: *prism.Control) void {
    g_counter -= 1;
    refreshCounter();
}
fn onReset(_: *prism.Control) void {
    g_counter = 0;
    refreshCounter();
}
var g_wrap_sig: ?*prism.Signal([]const u8) = null;
fn onWrap(_: *prism.Control, on: bool) void {
    if (g_wrap_sig) |s| s.set(if (on) "wrap: on" else "wrap: off"); // distinct literals ⇒ no double-buffer
}

/// The interactive showcase: a `Border` ▸ `StackPanel` ▸ `Grid` dashboard of focusable `Button`s + a
/// `Checkbox` and a `Signal`-bound counter, with Unicode cluster text. Tab cycles focus (the focused
/// control highlights); Enter/Space activates the focused control's cap-checked action, whose handler
/// writes the bound signal, so you watch reactivity + focus + the minimal diff over a real terminal. The
/// dirty-flag `Scheduler` means an idle tick paints nothing. Re-sized each frame. `q`/Esc/Ctrl-C quits.
pub fn runLive() !void {
    const alloc = std.heap.page_allocator;
    var term = try Terminal.init();
    defer term.deinit();

    // (Glyph tier was auto-detected in Terminal.init — the controls follow it with no wiring here.)
    var count = prism.Signal([]const u8).init("counter: 0");
    g_count_sig = &count;
    var wrap = prism.Signal([]const u8).init("wrap: off");
    g_wrap_sig = &wrap;

    var title = prism.TextBlock.init("the enix annex · prism — live");
    title.fg = .green;
    var blank = prism.TextBlock.init("");

    // a Grid: column 0 = focusable controls (buttons + a checkbox), column 1 = a bound value / sample.
    var btn_inc = prism.Button.init("Increment", &.{.{ .verb = .invoke, .handler = onInc }});
    var btn_dec = prism.Button.init("Decrement", &.{.{ .verb = .invoke, .handler = onDec }});
    var btn_reset = prism.Button.init("Reset", &.{.{ .verb = .invoke, .handler = onReset }});
    var cb_wrap = prism.Checkbox.init("Wrap text", false);
    cb_wrap.on_change = onWrap;
    var v_count = prism.TextBlock.init("");
    v_count.bindText(&count);
    v_count.fg = .cyan;
    var v_uni = prism.TextBlock.init("日本 café ☕ 😀 🇺🇸");
    var v_wrap = prism.TextBlock.init("");
    v_wrap.bindText(&wrap);
    v_wrap.fg = .cyan;
    var v_hint = prism.TextBlock.init("Tab/arrows: move · Enter/Space: activate · q/Esc: quit");

    const cols = [_]prism.Track{ .{ .fixed = 16 }, .{ .star = 1 } };
    const rows = [_]prism.Track{ .auto, .auto, .auto, .auto };
    const kids = [_]*prism.Control{
        &btn_inc.control,   &v_count.control,
        &btn_dec.control,   &v_uni.control,
        &cb_wrap.control,   &v_wrap.control,
        &btn_reset.control, &v_hint.control,
    };
    const place = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
        .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
        .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
    };
    var grid = prism.Grid.init(&cols, &rows, &kids, &place);
    var stack = prism.StackPanel.init(&.{ &title.control, &blank.control, &grid.control });
    var border = prism.Border.init(&stack.control);
    border.fg = .blue;

    // explicit tab order, matching the visual top-to-bottom layout (Increment, Decrement, the checkbox,
    // then Reset — the order they sit in column 0 of the grid).
    const focus_items = [_]*prism.Control{ &btn_inc.control, &btn_dec.control, &cb_wrap.control, &btn_reset.control };
    var ring = prism.FocusRing.init(&focus_items);

    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    var force_full = true;
    var sched = prism.Scheduler.init(&border.control);
    // The last size we laid out for. We compare against THIS (not a per-iteration snapshot) so a size
    // change is caught no matter where it was applied — the POSIX poll (querySize, top of loop) or a
    // Windows resize record (in readByte, bottom of loop).
    var last_w = term.w;
    var last_h = term.h;

    while (true) {
        term.querySize();
        if (term.w != last_w or term.h != last_h) {
            front.deinit(alloc);
            back.deinit(alloc);
            front = try prism.Surface.init(alloc, term.w, term.h);
            back = try prism.Surface.init(alloc, term.w, term.h);
            last_w = term.w;
            last_h = term.h;
            sched.invalidateAll(); // resize ⇒ full relayout next frame
            force_full = true;
        }

        // The scheduler renders into `back` only if something's dirty; an idle tick paints nothing and
        // we skip the diff + present entirely (no per-tick relayout when the UI is quiescent).
        if (sched.frame(&back, .{ .x = 0, .y = 0, .w = term.w, .h = term.h }) or force_full) {
            if (force_full) {
                term.present("\x1b[2J");
                @memset(front.cells, .{}); // diff against a blank front ⇒ everything repaints
                force_full = false;
            }
            var delta = prism.AnsiBuf{};
            prism.diffToAnsi(&front, &back, &delta);
            term.present(delta.slice());

            const tmp = front; // swap (the just-presented frame becomes the new baseline)
            front = back;
            back = tmp;
        }

        if (term.readByte()) |k| {
            if (k == 'q' or k == 3) break; // q / Ctrl-C
            if (k == 27) {
                // ESC is ambiguous: a lone press is Escape (quit), but arrow/function keys arrive as a
                // VT sequence `ESC [ <params> <final>` (or `ESC O <final>`). Read the follow-on: nothing
                // ⇒ a real Escape; otherwise consume the whole sequence so its bytes never leak to the
                // screen, and map the arrows to focus movement.
                const k2 = term.readByte() orelse break; // no continuation ⇒ lone Escape ⇒ quit
                if (k2 == '[' or k2 == 'O') {
                    var fin = term.readByte() orelse 0;
                    while (fin >= 0x30 and fin <= 0x3F) fin = term.readByte() orelse 0; // skip params (e.g. 1;5)
                    switch (fin) {
                        'A', 'D' => ring.move(-1), // Up / Left ⇒ previous control
                        'B', 'C' => ring.move(1), //  Down / Right ⇒ next control
                        else => {}, // Home/End/F-keys/… ignored for now (but consumed, not leaked)
                    }
                }
                // ESC + a non-CSI byte (e.g. an Alt-combo) is consumed and ignored — neither quits nor leaks.
            } else {
                // Tab cycles focus; Enter/Space activate the focused control's cap-checked action. A
                // consumed key invalidated something (focus move or the bound signal) ⇒ next frame paints.
                _ = ring.handleKey(k);
            }
        }
    }
}
