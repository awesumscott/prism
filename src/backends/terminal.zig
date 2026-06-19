//! Hosted-terminal app runtime (the `prism_terminal` module). `Terminal` is comptime-selected by target
//! OS — POSIX (Linux/macOS/BSD) or Windows — and exposes one small surface (`init`/`deinit`/`querySize`/
//! `readByte`/`present` + `w`/`h`). `run` is the platform-agnostic frame loop: it owns the terminal in
//! raw mode and drives any control tree, so an app only builds the tree + focus order (see
//! `examples/dashboard.zig`). Kept OUT of the `prism` barrel so the library stays platform-free + host-
//! tested; an app imports this module separately. (Enix is NOT here — it's a display-server/VGA backend,
//! see `enix.zig`.)

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

pub const Terminal = switch (builtin.os.tag) {
    .windows => @import("term_windows.zig").Terminal,
    else => @import("term_posix.zig").Terminal, // linux, macos, *bsd
};

/// Drive an interactive app to quit. Owns the terminal (raw mode + alt-screen), then loops:
/// lay-out→render→minimal-diff→present→swap over `root` (only when something is dirty — an idle tick
/// paints nothing), routing Tab/arrows to `focus_items` and Enter/Space to the focused control's
/// cap-checked action. Re-sized each frame. `q`/Esc/Ctrl-C quits. The caller builds the tree + the focus
/// order (typically a View's `root()` + its `focus_items`); this owns the terminal + the loop.
pub fn run(root: *prism.Control, focus_items: []const *prism.Control) !void {
    const alloc = std.heap.page_allocator;
    var term = try Terminal.init();
    defer term.deinit();

    var ring = prism.FocusRing.init(focus_items);
    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    var force_full = true;
    var sched = prism.Scheduler.init(root);
    // The last size we laid out for — compare against THIS so a change is caught no matter where it was
    // applied (the POSIX poll at the top, or a Windows resize record in readByte at the bottom).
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

/// Run a self-contained modal message-box loop over an already-open terminal.
/// Renders the modal onto the terminal's current size, focuses the first button, and loops until the
/// user presses Enter/Space (confirm focused button), Esc (closed), or Left/Right/Tab/Shift-Tab
/// (move focus). Returns the neutral `Result`. The terminal must already be in raw mode (i.e. this
/// is called from inside `run`'s outer scope, or the caller has already called `Terminal.init`).
///
/// Layout strategy: the loop allocates a scratch `Surface` the size of the terminal, renders the
/// modal centred on it via `message_box.renderModal`, then presents it as a full repaint on entry
/// and a redraw-only-focused-button-row on each focus move. A simple full repaint per event is fine
/// for a modal (it's not in the hot path).
pub fn messageBoxModal(term: *Terminal, req: prism.message_box.Request) !prism.message_box.Result {
    const alloc = std.heap.page_allocator;
    const mb = prism.message_box;

    term.querySize();
    var focused: usize = 0;

    // Full surface for the modal render.
    var surf = try prism.Surface.init(alloc, term.w, term.h);
    defer surf.deinit(alloc);
    var prev = try prism.Surface.init(alloc, term.w, term.h);
    defer prev.deinit(alloc);

    // Full clear on entry so the background tree doesn't bleed through.
    term.present("\x1b[2J");

    while (true) {
        // Rerender on every frame (surface is small; diff keeps the delta minimal).
        @memset(surf.cells, .{});
        _ = mb.renderModal(&surf, req, focused);

        var delta = prism.AnsiBuf{};
        prism.diffToAnsi(&prev, &surf, &delta);
        term.present(delta.slice());

        // swap so next diff is against the frame we just presented
        const tmp = surf;
        surf = prev;
        prev = tmp;

        // Read next key.
        const raw = term.readByte() orelse continue;
        const key: u21 = blk: {
            if (raw == 27) {
                // ESC or VT arrow sequence — peek ahead.
                const k2 = term.readByte() orelse break :blk 0x1B;
                if (k2 == '[' or k2 == 'O') {
                    var fin = term.readByte() orelse 0;
                    while (fin >= 0x30 and fin <= 0x3F) fin = term.readByte() orelse 0;
                    break :blk switch (fin) {
                        'A' => @as(u21, 0xF002), // Up
                        'B' => @as(u21, 0xF003), // Down
                        'C' => @as(u21, 0xF005), // Right
                        'D' => @as(u21, 0xF004), // Left
                        else => 0, // unknown sequence ⇒ ignore
                    };
                }
                // ESC + something not CSI ⇒ treat as lone ESC
                break :blk 0x1B;
            }
            break :blk @as(u21, raw);
        };

        switch (mb.classifyKey(key)) {
            .confirm => return mb.resultAt(req.buttons, focused),
            .cancel  => return .closed,
            .move    => |d| focused = mb.moveFocus(req.buttons, focused, d),
            .ignore  => {},
        }
    }
}
