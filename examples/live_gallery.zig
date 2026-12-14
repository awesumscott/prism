//! Example: the interactive terminal gallery (`zig build run-live_gallery`).
//!
//! The shared `GalleryView` (`gallery_view.zig`, with its TextInput row) on the hosted terminal loop,
//! `terminal.runOpts`: buttons, a checkbox, a slider driving a progress bar, a radio group, a text field whose
//! text echoes into a bound cell, a combo box, the toolbar, the tree and the status bar. The mouse is on (click to focus and press).
//!
//! Tab/Shift-Tab move focus; arrows never do, they act inside the focused control (adjust the Slider, move the
//! caret in the text field, select within the radio group, which is one Tab stop, or step among the toolbar's
//! buttons, which are one Tab stop too, with Home/End); Enter/Space drive the focused control. `m` pops a MessageBox modal and `q` quits,
//! both only while the focused control is not a text field, where they type. Esc / Ctrl-C quit from anywhere.
//!
//! The two keys are one `RunOptions.on_loop_keystroke` hook, offered every key before the focus ring; the loop,
//! the resize and the input pump are the terminal host's own.

const std = @import("std");
const prism = @import("prism");
const terminal = @import("prism_terminal");
const gallery = @import("gallery_view.zig");

/// The View, its focus ring and the hook's state. The hook reaches it through `RunOptions.loop_key_ctx`.
const App = struct {
    vm: gallery.GalleryVM,
    view: gallery.GalleryView,
    ring: prism.FocusRing,

    fn init(self: *App, alloc: std.mem.Allocator) !void {
        self.vm = gallery.GalleryVM.initSeeded(0.3);
        try self.view.initWith(&self.vm, alloc, .{
            .text_input = true,
            .compact = true, // the full View is 26 rows; a 24-row terminal clips the status bar
            .sub = "Tab: move  Enter/Space: activate  m: MessageBox  q: quit",
        });
        self.ring = prism.FocusRing.init(self.view.focus());
    }
};

const message_box = prism.message_box.Request{
    .title = "Gallery MessageBox",
    .text = "This is a modal message box. Choose an option.",
    .buttons = .yes_no_cancel,
    .icon = .info,
};

/// `m` and `q` while the focused control is not a text field. `lc` is the loop's `LoopControl` (anything with
/// `messageBox(Request)` and `quit()`).
fn handleKey(app: *const App, lc: anytype, ks: prism.Keystroke) bool {
    if (app.ring.focused()) |f| if (f.acceptsText()) return false; // a text field takes every character
    const c = switch (ks) {
        .text => |c| c,
        .chord => return false,
    };
    switch (c) {
        'q' => lc.quit(),
        'm' => _ = lc.messageBox(message_box), // the gallery only demonstrates the modal; the answer is dropped
        else => return false,
    }
    return true;
}

fn onLoopKey(ctx: ?*anyopaque, lc: *terminal.LoopControl, ks: prism.Keystroke) bool {
    return handleKey(@ptrCast(@alignCast(ctx.?)), lc, ks);
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var app: App = undefined;
    try app.init(alloc);
    defer app.view.deinit();

    try terminal.runOpts(app.view.root(), app.view.focus(), .{
        .ring = &app.ring,
        .quit_keys = &.{3}, // Ctrl-C only: `q` is the hook's, so a text field can type it
        .on_loop_keystroke = onLoopKey,
        .loop_key_ctx = &app,
        .mouse = true,
    });
}

// ── host tests: the pump over a byte script, no terminal ─────────────────────────────────────────

const testing = std.testing;

const FakeLoop = struct {
    quits: u32 = 0,
    boxes: u32 = 0,
    pub fn quit(self: *FakeLoop) void {
        self.quits += 1;
    }
    pub fn messageBox(self: *FakeLoop, _: prism.message_box.Request) prism.message_box.Result {
        self.boxes += 1;
        return .closed;
    }
};

const Script = struct {
    bytes: []const u8,
    idx: usize = 0,
    pub fn readByte(self: *Script) prism.enix_term.ReadOutcome {
        if (self.idx >= self.bytes.len) return .idle;
        self.idx += 1;
        return .{ .byte = self.bytes[self.idx - 1] };
    }
};

const Hook = struct {
    app: *const App,
    lc: FakeLoop = .{},
    fn offer(ctx: ?*anyopaque, ks: prism.Keystroke) bool {
        const self: *Hook = @ptrCast(@alignCast(ctx.?));
        return handleKey(self.app, &self.lc, ks);
    }
};

/// Feed `bytes` through the pump with the terminal's options (Ctrl-C the only quit byte), then an idle poll.
fn feed(app: *App, hook: *Hook, bytes: []const u8) prism.enix_term.PumpResult {
    var script = Script{ .bytes = bytes };
    var st = prism.enix_term.InputState{};
    var router = prism.PointerRouter{ .buttonless_motion = false };
    const host: prism.enix_term.InputHost = .{
        .quit_keys = &.{3},
        .hook = .{ .f = Hook.offer, .ctx = hook },
        .ring = &app.ring,
        .router = &router,
        .root = app.view.root(),
    };
    var last: prism.enix_term.PumpResult = .idle;
    while (script.idx < bytes.len) last = prism.enix_term.pumpInput(&script, &st, host);
    return last;
}

fn fixture(app: *App) !void {
    try app.init(testing.allocator);
    _ = app.view.root().measure(.{ .w = 80, .h = 60 }, prism.layout.cell);
    app.view.root().arrange(.{ .x = 0, .y = 0, .w = 80, .h = 60 });
}

test "live_gallery: an arrow reaches the focused Slider, and q types into the TextInput" {
    var app: App = undefined;
    try fixture(&app);
    defer app.view.deinit();
    var hook = Hook{ .app = &app };

    // Focus the Slider (a ring focus, as Tab would), then Right: the slider takes it.
    try testing.expect(app.ring.focus(&app.view.slider.control));
    const before = app.vm.slider_val.get();
    _ = feed(&app, &hook, "\x1b[C");
    try testing.expect(app.vm.slider_val.get() > before);
    try testing.expect(app.ring.focused().? == &app.view.slider.control); // the arrow did not move focus

    // Focus the TextInput: q and m type, quit nothing, open no box; the echo cell follows.
    try testing.expect(app.ring.focus(&app.view.text_input.control));
    try testing.expectEqual(prism.enix_term.PumpResult.more, feed(&app, &hook, "qm"));
    try testing.expectEqual(@as(u32, 0), hook.lc.quits);
    try testing.expectEqual(@as(u32, 0), hook.lc.boxes);
    try testing.expectEqualStrings("type hereqm", app.view.text_input.slice());
    try testing.expectEqualStrings("type hereqm", app.vm.text_echo_sig.get());
}

test "live_gallery: q quits and m opens the modal off a text field; Shift-Tab moves focus back" {
    var app: App = undefined;
    try fixture(&app);
    defer app.view.deinit();
    var hook = Hook{ .app = &app };

    try testing.expect(app.ring.focus(&app.view.cb_flag.control));
    _ = feed(&app, &hook, "m");
    try testing.expectEqual(@as(u32, 1), hook.lc.boxes);
    _ = feed(&app, &hook, "q");
    try testing.expectEqual(@as(u32, 1), hook.lc.quits);

    _ = feed(&app, &hook, "\x1b[Z"); // Shift-Tab
    try testing.expect(app.ring.focused().? == &app.view.btn_reset.control);
    // Ctrl-C quits from anywhere, a text field included.
    try testing.expect(app.ring.focus(&app.view.text_input.control));
    try testing.expectEqual(prism.enix_term.PumpResult.quit, feed(&app, &hook, "\x03"));
}

test "live_gallery: Tab reaches [New], Right moves to [Open], Enter counts a toolbar click" {
    var app: App = undefined;
    try fixture(&app);
    defer app.view.deinit();
    var hook = Hook{ .app = &app };

    try testing.expect(app.ring.focused().? == &app.view.toolbar_new.control); // the first stop
    _ = feed(&app, &hook, "\x1b[C"); // Right
    try testing.expect(app.ring.focused().? == &app.view.toolbar_open.control);
    _ = feed(&app, &hook, "\r");
    try testing.expectEqual(@as(u32, 1), app.vm.toolbar_clicks);
    _ = feed(&app, &hook, "\t"); // Tab leaves the toolbar for the tree
    try testing.expect(app.ring.focused().? == &app.view.tree.control);
    _ = feed(&app, &hook, "\x1b[Z"); // Shift-Tab: back onto [Open], the last-focused button
    try testing.expect(app.ring.focused().? == &app.view.toolbar_open.control);
}

test "live_gallery: the echo cell is in the tree and the TextInput's text is the signal's, not a copy to alias" {
    var app: App = undefined;
    try fixture(&app);
    defer app.view.deinit();
    var found = false;
    for (app.view.form_kids[0 .. 2 * app.view.form_n]) |c| {
        if (c == &app.view.v_text_echo.control) found = true;
    }
    try testing.expect(found);
    try testing.expectEqualStrings("type here", app.vm.text_echo_sig.get());
}
