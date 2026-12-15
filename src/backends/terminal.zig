//! Hosted-terminal app runtime (the `prism_terminal` module). `Terminal` is comptime-selected by target
//! OS — POSIX (Linux/macOS/BSD) or Windows — and exposes one small surface (`init`/`deinit`/`querySize`/
//! `readByte`/`present` + `w`/`h`). `run` is the platform-agnostic frame loop: it owns the terminal in
//! raw mode and drives any control tree, so an app only builds the tree + focus order (see
//! `examples/dashboard.zig`). Kept OUT of the `prism` barrel so the library stays platform-free + host-
//! tested; an app imports this module separately. (Enix is NOT here: its console driver is `enix_term.zig`.)

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

pub const Terminal = switch (builtin.target.os.tag) {
    .wasi, .emscripten => @compileError("prism_terminal has no backend for " ++ @tagName(builtin.target.cpu.arch) ++ "-" ++ @tagName(builtin.target.os.tag) ++
        ": wasm has no host TTY (termios). Import the platform-free `prism` module instead and drive the Scheduler yourself (see examples/cell_gallery.zig)."),
    .freestanding => if (builtin.target.cpu.arch.isWasm())
        @compileError("prism_terminal has no backend for wasm32-freestanding: wasm has no host TTY. Import the platform-free `prism` module instead and drive the Scheduler yourself (see examples/cell_gallery.zig).")
    else
        @compileError("prism_terminal has no backend for freestanding " ++ @tagName(builtin.target.cpu.arch) ++ ": there is no host TTY. On Enix, run the program through `prism_app`'s `runApp` with `Options.enix_terminal` (the in-place diff-present driver over the caller's own `Io`)."),
    .windows => @import("term_windows.zig").Terminal,
    else => @import("term_posix.zig").Terminal, // linux, macos, *bsd
};

/// The OS monotonic clock as a frame `Instant` (hosted backends read it themselves: terminal.zig, and win32.zig through its import of this).
pub fn hostNow() prism.Instant {
    const io = std.Io.Threaded.global_single_threaded.io();
    const us = std.Io.Timestamp.now(io, .awake).toMicroseconds();
    return prism.Instant.fromMicros(@intCast(@max(us, 0)));
}

/// What `run` / `runOpts` can fail with: the terminal could not be opened, or a frame surface could not be allocated.
pub const RunError = Terminal.InitError || std.mem.Allocator.Error;

/// Options for `runOpts` — everything `run` defaults.
pub const RunOptions = struct {
    /// Called once per loop iteration (bounded by `readByte`'s ~100 ms poll window): the app's
    /// side-channel pump — poll a socket, drain a queue, refresh a status line. Mutating a control
    /// (append/invalidate) marks the next frame dirty exactly like a key would, so whatever the
    /// tick produced paints on the following iteration with no extra plumbing. The first networked
    /// consumer is commlink (the Enix repo's cross-platform chat tester).
    on_tick: ?*const fn (ctx: ?*anyopaque, tick: prism.Tick) void = null,
    tick_ctx: ?*anyopaque = null,
    /// Raw bytes that quit the loop. The default keeps `run`'s historical `q`/Ctrl-C; an app whose
    /// input line must be able to TYPE `q` (a chat, an editor) narrows this to Ctrl-C alone. A lone
    /// Escape quits UNLESS an open overlay's key owner, the host hook or the `FocusRing` claims it first (it's the decoder's
    /// no-continuation resolution, not a member of this set — RISK-4/01M0VHVAX: a control with its own
    /// reason to consume Escape, e.g. `prism.Repl.onKeystroke` dismissing an open completion popup, gets to,
    /// the same parity `run_app.zig`'s freestanding `enixRouteKey` established first).
    ///
    /// NOTE (NIT-6, 01M0VHVAX): `prism_app.runApp`'s freestanding-parity `Options.quit_keys` forwards
    /// here but defaults STRICTER than this struct's own default — `&.{}` (Escape-only), not `&.{ 'q',
    /// 3 }` — so Ctrl-C is dead by default for any `.terminal`-mode app launched through `runApp`
    /// specifically (see that field's own doc for why: parity with the freestanding arm, which cannot
    /// consult this field at all). A DIRECT `terminal.runOpts` caller (not through `runApp`) still gets
    /// this struct's own `q`/Ctrl-C default, unaffected.
    quit_keys: []const u8 = &.{ 'q', 3 },
    /// App key hook, tried for every decoded keystroke (ground bytes AND resolved VT sequences) BEFORE the
    /// loop's default routing (ring.handleKey / the arrow rule, `FocusRing.handleArrow`) — and after an open
    /// overlay's key owner, which gets keys exclusively while it floats (`prism.routeLoopKey`). Return
    /// true = consumed. This is how an app claims keys the defaults would mis-route for its shape —
    /// commlink (01KZZ6HWB): PgUp/PgDn page its read-only log (which is outside the focus ring, so
    /// no default path can ever reach it); its Left/Right-to-the-caret claim (the chat ruling, 2026-08-14)
    /// predates the arrow rule, which now gives a focused text field its caret arrows by default.
    /// A chord that carries a modifier reaches it only when no `on_key_edge` consumer took the edge.
    /// Null = the default routing alone.
    on_keystroke: ?*const fn (ctx: ?*anyopaque, ks: prism.Keystroke) bool = null,
    key_ctx: ?*anyopaque = null,
    /// `on_keystroke` with the loop's own controls: the hook also receives a `*LoopControl`, valid for that one call, to run
    /// a modal message box on the loop's terminal (`LoopControl.messageBox`) or end the loop (`LoopControl.quit`). Offered at
    /// the same place as `on_keystroke`, and first when both are set; a decline falls to `on_keystroke`.
    on_loop_keystroke: ?*const fn (ctx: ?*anyopaque, lc: *LoopControl, ks: prism.Keystroke) bool = null,
    loop_key_ctx: ?*anyopaque = null,
    /// Host-first hook for a key that arrived with modifiers (Ctrl+Right `ESC [ 1 ; 5 C`, Alt+x `ESC x`,
    /// Shift+Delete, Ctrl+F5 ...): the `KeyEdge` a pixel host delivers, `down` then a `synthetic` `up` at once
    /// (a terminal reports no release), offered here first and then to the focused control's `on_key_edge`.
    /// An open overlay's key owner suppresses it, as for any edge. A chord nobody takes as an edge is routed
    /// as the same chord (`on_keystroke`, then the focused control). Unmodified keys never arrive as edges.
    /// Null = no hook.
    on_key_edge: ?*const fn (ctx: ?*anyopaque, edge: prism.KeyEdge) bool = null,
    key_edge_ctx: ?*anyopaque = null,
    /// An arrow never moves focus (Tab/Shift-Tab do), either way. `true`: it goes to the focused control's
    /// `on_keystroke` alone like any other key and a decline is dropped (a lone Repl whose history recall owns the
    /// arrows). `false`: the text-caret and radio-group rules apply too (`FocusRing.handleArrow`). The same option
    /// `run_app.Options.raw_arrows` forwards.
    raw_arrows: bool = false,
    /// Caller-owned "please end the loop" flag, checked at the TOP of every iteration (before the
    /// next `readByte`, which otherwise blocks until a keystroke). `null` (default) = no external
    /// quit path — unchanged behavior. Lets a program's own command (a "Exit" action, invoked from a
    /// callback while `run`/`runOpts` is on the stack) end the loop without synthesizing a keystroke
    /// (the C ABI's `prism_tree_request_quit` — c-abi.md §10a).
    quit_requested: ?*const bool = null,
    /// Share the caller's OWN `FocusRing` instead of building a fresh local one from `focus_items`
    /// (BUG-2/BUG-5, cabi review 01M1SQ5S3P): the C ABI's `prism_tree_key`/`prism_tree_set_focus` operate
    /// on `Tree.ring` directly, so a `prism_tree_run` that built its own LOCAL ring here went out of sync
    /// with it — two independently-focused controls after a `SendKey(Tab)` from outside the loop, and a
    /// `set_focus` mid-run freeing the array this loop's local ring still pointed at (use-after-free).
    /// `null` (default): unchanged historical behavior — build a local ring from `focus_items`.
    ring: ?*prism.FocusRing = null,
    /// The overlay/z-layer (`render/overlay.zig`'s `OverlayLayer`) floating above the main tree — a
    /// ContextMenu cascade, a Popup, the Repl completion popup. `null` (default): no overlay support,
    /// unchanged historical behavior. When set:
    ///   - composited over the base render every frame the base repaints (the C ABI headless seam's
    ///     "main tree, then overlays on top" order, `cabi.zig`'s `prism_tree_layout`/`_frame`);
    ///   - any layer change since THIS loop last looked (`OverlayLayer.changedSince` with the loop's own
    ///     generation — a stack change or an entry's own repaint) forces a full base repaint, so an
    ///     open/close/highlight move is never left stale, and a second consumer (the headless seam) can't
    ///     consume the change out from under the loop (01M28T85G RISK 10/11);
    ///   - the loop publishes its own surface size as `OverlayLayer.bounds` every frame, so a control
    ///     opening an entry while the loop runs clamps against the live terminal, not a stale headless
    ///     layout (RISK 10);
    ///   - keys route by `prism.routeLoopKey`: the topmost entry with an `on_keystroke` owns them exclusively —
    ///     AHEAD of `on_keystroke` above and the ring, so an open menu never leaks a key and Escape never
    ///     reaches the quit path while it is up (RISK 9; the rule `prism_tree_key` applies).
    overlay: ?*prism.OverlayLayer = null,
    /// Opt-in mouse: enable button-event reporting in SGR encoding (DECSET 1002 and 1006) for the life of
    /// the loop, decode the reports into a `PointerRouter` over the tree (press, drag, release; one line
    /// per wheel detent) and disable reporting on every exit path. Off by default: reporting takes the
    /// terminal's own text selection, and nothing is touched for it. POSIX writes the DECSET enable bytes; the
    /// Windows console is switched to mouse-record input (quick-edit off) and its records are translated into
    /// the same reports (`enix_term.winMouseReport`, host-tested; the console wiring itself is compile-verified
    /// only). A terminal sends no motion without a button, so there is no hover.
    mouse: bool = false,
    /// The cap-set a pointer hook is handed (`mouse`).
    caps: prism.CapSet = .{},
    /// The theme the tree renders under. Null is `prism.theme.system`: the terminal's own colours (the default
    /// foreground and background, SGR 39 / 49, and the user's ANSI palette for the roles). `prism.theme.default`
    /// (black on green) is a theme like any other, by name.
    theme: ?prism.Theme = null,
};

/// Drive an interactive app to quit. Owns the terminal (raw mode + alt-screen), then loops:
/// lay-out→render→minimal-diff→present→swap over `root` (only when something is dirty — an idle tick
/// paints nothing), routing Tab/arrows to `focus_items` and Enter/Space to the focused control's
/// cap-checked action. Re-sized each frame. `q`/Ctrl-C quits; Esc quits too unless a control claims it
/// first (`RunOptions.quit_keys`'s doc). The caller builds the tree + the focus order (typically a
/// View's `root()` + its `focus_items`); this owns the terminal + the loop.
pub fn run(root: *prism.Control, focus_items: []const *prism.Control) RunError!void {
    return runOpts(root, focus_items, .{});
}

/// `run` with the defaults overridable (`RunOptions`): a per-iteration `on_tick` pump and a
/// configurable quit-key set. Same loop, same ownership.
pub fn runOpts(root: *prism.Control, focus_items: []const *prism.Control, opts: RunOptions) RunError!void {
    const alloc = std.heap.page_allocator;
    var term = try Terminal.init();
    defer term.deinit();
    // Declared after `term`'s defer so it runs first: reporting is off before the main screen returns.
    if (opts.mouse) term.setMouse(true);
    defer if (opts.mouse) term.setMouse(false);
    // The terminal's clipboard is OSC 52 (`core/clipboard.zig`): installed for the life of the loop, so
    // `prism.clipboard.setText` from a key or tick handler reaches the terminal emulator's clipboard.
    prism.clipboard.install(.{ .ctx = &term, .set = termClipboardSet });
    defer prism.clipboard.uninstall(&term);

    var local_ring: prism.FocusRing = undefined;
    const ring: *prism.FocusRing = if (opts.ring) |r| r else blk: {
        local_ring = prism.FocusRing.init(focus_items);
        break :blk &local_ring;
    };
    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    const run_theme = runTheme(opts);
    front.theme = &run_theme;
    back.theme = &run_theme;
    var force_full = true;
    // The frame half every loop shares: this loop's scheduler, the overlay layer and ITS OWN view of the
    // layer's generation (never a flag another consumer of the layer can clear first).
    var gate = prism.FrameGate.init(root, opts.overlay);
    // The last size we laid out for — compare against THIS so a change is caught no matter where it was
    // applied (the POSIX poll at the top, or a Windows resize record in readByte at the bottom).
    var last_w = term.w;
    var last_h = term.h;
    var input = prism.enix_term.InputState{ .dec = .{ .mouse = opts.mouse } };
    var loop_hook = LoopHook.init(opts, &term, &run_theme);
    // A terminal reports no motion without a button, so the router sends the hover `leave` itself.
    var router = prism.PointerRouter{ .buttonless_motion = false };

    while (true) {
        // NIT (cabi review 01M1SQ5S3P): quit_requested is checked AFTER on_tick (native's arm already had
        // this right) — a tick that itself calls `prism_tree_request_quit` (an app's own "Exit" firing
        // from the tick pump) then ends the loop on the SAME iteration instead of blocking on one more
        // `readByte` first.
        if (opts.on_tick) |tick| tick(opts.tick_ctx, .{ .now = hostNow() });
        if (opts.quit_requested) |qr| if (qr.*) break;
        term.querySize();
        if (term.w != last_w or term.h != last_h) {
            try resizeSurfaces(alloc, &front, &back, term.w, term.h);
            front.theme = &run_theme;
            back.theme = &run_theme;
            last_w = term.w;
            last_h = term.h;
            force_full = true;
            // A resize ends a held gesture (pointer-model.md item 5): cells moved under the pointer.
            router.release(.{ .root = root, .overlay = opts.overlay, .ring = ring, .caps = opts.caps });
        }

        // The gate publishes the live size as the overlay's bounds, folds an overlay change (01M28K3PP: an
        // entry is not one of `root`'s children, so it does not dirty the tree) and `force_full` (a resize
        // or the first frame ⇒ full relayout) into `invalidateAll`, and runs the dirty passes. An idle
        // tick paints nothing and we skip the diff + present entirely.
        const area = prism.Rect{ .x = 0, .y = 0, .w = term.w, .h = term.h };
        const painted = gate.begin(area, force_full);
        if (painted) {
            @memset(back.cells, .{});
            root.render(&back);
            // Composite the overlay stack over the freshly-rendered base — the SAME "main tree, then
            // overlays on top" order `OverlayLayer.render`'s own doc comment mandates.
            if (opts.overlay) |layer| layer.render(&back, gate.sched.ctx);
        }
        if (painted or force_full) {
            if (force_full) {
                term.present("\x1b[2J");
                @memset(front.cells, .{}); // diff against a blank front ⇒ everything repaints
                force_full = false;
            }
            // Chunked: a frame bigger than one AnsiBuf is presented whole, so the swap below is honest.
            prism.diffPresent(&front, &back, &term, Terminal.present) catch unreachable; // front/back are allocated and resized together

            const tmp = front; // swap (the just-presented frame becomes the new baseline)
            front = back;
            back = tmp;
        }

        if (prism.enix_term.pumpInput(&term, &input, inputHost(opts, loop_hook.hook(), ring, &router, root)) == .quit) break;
        if (loop_hook.lc.quit_flag) break;
        if (loop_hook.lc.repaint) { // a hook ran a modal over the app's frame
            loop_hook.lc.repaint = false;
            force_full = true;
        }
    }
}

/// `prism.clipboard`'s sink for this loop: OSC 52 through the terminal's own output path. A terminal that
/// ignores OSC 52 drops it silently, which the sequence cannot tell us; `.sent` says the bytes were written, not
/// that a clipboard took them.
fn termClipboardSet(ctx: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
    const term: *Terminal = @ptrCast(@alignCast(ctx.?));
    return prism.clipboard.setViaOsc52(std.heap.page_allocator, term, utf8);
}

/// The loop's `enix_term.InputHost`, each option forwarded from `opts` (a test reads the mapping without a TTY).
/// `hook` is the host-first hook already resolved (`LoopHook.hook`).
fn inputHost(opts: RunOptions, hook: ?prism.HostKeyHook, ring: *prism.FocusRing, router: *prism.PointerRouter, root: *prism.Control) prism.enix_term.InputHost {
    return .{
        .quit_keys = opts.quit_keys,
        .overlay = opts.overlay,
        .hook = hook,
        .edge_hook = if (opts.on_key_edge) |f| .{ .f = f, .ctx = opts.key_edge_ctx } else null,
        .ring = ring,
        .router = router,
        .root = root,
        .caps = opts.caps,
        .raw_arrows = opts.raw_arrows,
    };
}

/// What a `RunOptions.on_loop_keystroke` hook can do to the loop it runs in. A handle, not the `Terminal`: the hook
/// cannot tear the terminal out from under the loop.
pub const LoopControl = struct {
    term: *Terminal,
    /// The theme the loop renders under; the modal takes it too.
    theme: *const prism.Theme = &prism.theme.system,
    quit_flag: bool = false,
    repaint: bool = false,

    /// Run a modal message box over the loop's terminal, and repaint the app after it. A box that cannot allocate its
    /// surfaces reads as dismissed (`.closed`).
    pub fn messageBox(self: *LoopControl, req: prism.message_box.Request) prism.message_box.Result {
        const r = messageBoxModal(self.term, req, self.theme) catch .closed;
        self.repaint = true;
        return r;
    }

    /// End the loop once the hook returns.
    pub fn quit(self: *LoopControl) void {
        self.quit_flag = true;
    }
};

/// The host-first hook the pump is given: `on_loop_keystroke` (with the loop's `LoopControl`), then `on_keystroke`.
const LoopHook = struct {
    lc: LoopControl,
    loop_f: ?*const fn (ctx: ?*anyopaque, lc: *LoopControl, ks: prism.Keystroke) bool,
    loop_ctx: ?*anyopaque,
    plain: ?prism.HostKeyHook,

    fn init(opts: RunOptions, term: *Terminal, theme: *const prism.Theme) LoopHook {
        return .{
            .lc = .{ .term = term, .theme = theme },
            .loop_f = opts.on_loop_keystroke,
            .loop_ctx = opts.loop_key_ctx,
            .plain = if (opts.on_keystroke) |f| .{ .f = f, .ctx = opts.key_ctx } else null,
        };
    }

    fn hook(self: *LoopHook) ?prism.HostKeyHook {
        if (self.loop_f == null and self.plain == null) return null;
        return .{ .f = offer, .ctx = self };
    }

    fn offer(ctx: ?*anyopaque, ks: prism.Keystroke) bool {
        const self: *LoopHook = @ptrCast(@alignCast(ctx.?));
        if (self.loop_f) |f| if (f(self.loop_ctx, &self.lc, ks)) return true;
        if (self.plain) |h| return h.offer(ks);
        return false;
    }
};

/// A fresh `w`×`h` front/back pair, swapped in only once both exist: a failed allocation leaves the old pair as it was
/// (never freed), so the caller's defers never free a slice twice.
/// The theme the loop renders under: the caller's, else `prism.theme.system` (the terminal's own colours).
fn runTheme(opts: RunOptions) prism.Theme {
    return opts.theme orelse prism.theme.system;
}

fn resizeSurfaces(alloc: std.mem.Allocator, front: *prism.Surface, back: *prism.Surface, w: u16, h: u16) std.mem.Allocator.Error!void {
    var fresh_front = try prism.Surface.init(alloc, w, h);
    errdefer fresh_front.deinit(alloc);
    const fresh_back = try prism.Surface.init(alloc, w, h);
    front.deinit(alloc);
    back.deinit(alloc);
    front.* = fresh_front;
    back.* = fresh_back;
}

/// A read inside a key's sequence: the byte, or null for an idle poll or the source's end (the next top-level read
/// reports the end again).
fn readByteOrNull(term: *Terminal) ?u8 {
    return switch (term.readByte()) {
        .byte => |b| b,
        .idle, .quit => null,
    };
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
pub fn messageBoxModal(term: *Terminal, req: prism.message_box.Request, theme: *const prism.Theme) std.mem.Allocator.Error!prism.message_box.Result {
    const alloc = std.heap.page_allocator;
    const mb = prism.message_box;

    term.querySize();
    var focused: usize = 0;
    var redo: ?u8 = null;

    // Full surface for the modal render.
    var surf = try prism.Surface.init(alloc, term.w, term.h);
    defer surf.deinit(alloc);
    var prev = try prism.Surface.init(alloc, term.w, term.h);
    defer prev.deinit(alloc);
    surf.theme = theme;
    prev.theme = theme;

    // Full clear on entry so the background tree doesn't bleed through.
    term.present("\x1b[2J");

    while (true) {
        // Rerender on every frame (surface is small; diff keeps the delta minimal).
        @memset(surf.cells, .{});
        _ = mb.renderModal(&surf, req, focused);

        prism.diffPresent(&prev, &surf, term, Terminal.present) catch unreachable; // both surfaces share term.w x term.h

        // swap so next diff is against the frame we just presented
        const tmp = surf;
        surf = prev;
        prev = tmp;

        // Read next key. Drives the shared `enix_term.Decoder` for the ESC/CSI state machine (same
        // synchronous read-ahead structure the hand-rolled version used, so timing is unchanged); a
        // fresh decoder per key since state never needs to persist across `readByte` calls that return
        // null here (unlike `run()`, this loop always blocks-via-`continue` until a byte arrives).
        // A byte that broke a UTF-8 sequence (the decoder's redo) is the first byte of the next key.
        const raw = redo orelse switch (term.readByte()) {
            .byte => |b| b,
            .idle => continue,
            .quit => return .closed, // EOF or a read error: nobody is left to answer
        };
        redo = null;
        var dec: prism.enix_term.Decoder = .{};
        defer redo = dec.takeRedo();
        const key: ?prism.Keystroke = blk: {
            switch (dec.feed(raw)) {
                .keystroke => |ks| break :blk ks, // ground-state pass-through (raw != ESC)
                .pointer => break :blk null, // unreachable (`mouse` off)
                .pending => if (dec.state == .utf8) {
                    // A UTF-8 lead: assemble the scalar (a modal has no use for it, but its
                    // continuation bytes must not read as keys). Starved or broken ⇒ ignore.
                    while (true) {
                        const b = readByteOrNull(term) orelse break :blk null;
                        switch (dec.feed(b)) {
                            .pending => if (dec.state != .utf8) break :blk null, // a dropped C1 scalar
                            .pointer => break :blk null,
                            .keystroke => |ks| break :blk ks,
                        }
                    }
                } else {}, // raw == ESC — peek ahead below
            }
            const k2 = readByteOrNull(term) orelse break :blk prism.Keystroke.key(.escape);
            switch (dec.feed(k2)) {
                .keystroke => break :blk prism.Keystroke.key(.escape), // ESC + non-CSI byte ⇒ treat as lone ESC
                .pointer => break :blk null,
                .pending => {}, // CSI/SS3 opened ('[' or 'O') — drain params + final below
            }
            while (true) {
                const b = readByteOrNull(term) orelse break :blk null; // starved mid-sequence ⇒ ignore
                switch (dec.feed(b)) {
                    .pending => {
                        // `.pending` here means either "still waiting on param bytes" or "just resolved
                        // an unmodeled final back to `.ground`" — distinguish via `dec.state` (the
                        // `Result` alone can't tell the two apart).
                        if (dec.state != .csi) break :blk null; // unmodeled final ⇒ ignore
                        continue; // skip params/intermediates
                    },
                    .pointer => break :blk null,
                    .keystroke => |ks| break :blk ks, // an arrow moves, Ctrl+Left like Left; a modal reads no other chord
                }
            }
        };

        switch (mb.classifyKey(key orelse continue)) {
            .confirm => return mb.resultAt(req.buttons, focused),
            .cancel => return .closed,
            .move => |d| focused = mb.moveFocus(req.buttons, focused, d),
            .ignore => {},
        }
    }
}

const testing = std.testing;

test "inputHost: the loop hands RunOptions.raw_arrows to pumpInput, both ways (01M8Y1HC6)" {
    var a = prism.Button.init("A", &.{});
    const kids = [_]*prism.Control{&a.control};
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    try testing.expect(inputHost(.{ .raw_arrows = true }, null, &ring, &router, &a.control).raw_arrows);
    try testing.expect(!inputHost(.{ .raw_arrows = false }, null, &ring, &router, &a.control).raw_arrows);
}

test "resizeSurfaces: a failed allocation leaves the old pair whole (a failing second init must not leave freed slices for the defers)" {
    const alloc = testing.allocator;
    var front = try prism.Surface.init(alloc, 4, 2);
    defer front.deinit(alloc);
    var back = try prism.Surface.init(alloc, 4, 2);
    defer back.deinit(alloc);
    // The new front succeeds, the new back fails: the old pair stands, the new front is released (no leak).
    var failing = std.testing.FailingAllocator.init(alloc, .{ .fail_index = 1 });
    try testing.expectError(error.OutOfMemory, resizeSurfaces(failing.allocator(), &front, &back, 8, 3));
    try testing.expectEqual(@as(u16, 4), front.w);
    try testing.expectEqual(@as(u16, 4), back.w);
    front.cells[0] = .{}; // still ours to touch
    // With room it swaps both, freeing the old pair exactly once.
    try resizeSurfaces(alloc, &front, &back, 8, 3);
    try testing.expectEqual(@as(u16, 8), front.w);
    try testing.expectEqual(@as(u16, 3), back.h);
}

fn loopQuitHook(ctx: ?*anyopaque, lc: *LoopControl, ks: prism.Keystroke) bool {
    const seen: *u32 = @ptrCast(@alignCast(ctx.?));
    seen.* += 1;
    if (ks == .text) lc.quit();
    return ks == .text;
}

test "LoopHook: the loop-control hook is offered keys first, can quit the loop, and a decline falls to on_keystroke" {
    var seen: u32 = 0;
    var plain_seen: u32 = 0;
    const Plain = struct {
        fn f(ctx: ?*anyopaque, _: prism.Keystroke) bool {
            const n: *u32 = @ptrCast(@alignCast(ctx.?));
            n.* += 1;
            return true;
        }
    };
    var lh = LoopHook.init(.{ .on_loop_keystroke = loopQuitHook, .loop_key_ctx = &seen, .on_keystroke = Plain.f, .key_ctx = &plain_seen }, undefined, &prism.theme.system);
    const h = lh.hook().?;
    try testing.expect(!lh.lc.quit_flag);
    try testing.expect(h.offer(prism.Keystroke.key(.arrow_up))); // declined by the loop hook, taken by on_keystroke
    try testing.expectEqual(@as(u32, 1), plain_seen);
    try testing.expect(!lh.lc.quit_flag);
    try testing.expect(h.offer(prism.Keystroke.char('x'))); // taken by the loop hook, which quits
    try testing.expectEqual(@as(u32, 1), plain_seen);
    try testing.expectEqual(@as(u32, 2), seen);
    try testing.expect(lh.lc.quit_flag);
    var none = LoopHook.init(.{}, undefined, &prism.theme.system);
    try testing.expect(none.hook() == null); // no hook set: the pump gets none
}

test {
    // The platform backend's own host tests (`term_posix.zig`: the locale rules and the read outcomes).
    _ = Terminal;
    if (comptime builtin.target.os.tag != .windows and builtin.target.os.tag != .freestanding) _ = @import("term_posix.zig");
}

test "RunOptions.theme: null is theme.system, a given theme is kept (the terminal's own colours are the no-theme default)" {
    try testing.expect(std.meta.eql(prism.theme.system, runTheme(.{})));
    try testing.expect(std.meta.eql(prism.theme.light, runTheme(.{ .theme = prism.theme.light })));
}

test "message box modal: a null-theme run draws it in the terminal's own colours (39 / 49 only); a fixed theme draws that theme" {
    const mb = prism.message_box;
    const req = mb.Request{ .title = "t", .text = "hello", .buttons = .ok };
    var blank = try prism.Surface.init(testing.allocator, 30, 8);
    defer blank.deinit(testing.allocator);
    var surf = try prism.Surface.init(testing.allocator, 30, 8);
    defer surf.deinit(testing.allocator);
    const lc = LoopControl{ .term = undefined }; // the default theme of a loop with none given
    surf.theme = lc.theme;
    _ = mb.renderModal(&surf, req, 0);
    var out = prism.AnsiBuf{};
    _ = try prism.diffToAnsi(&blank, &surf, &out);
    const bytes = out.slice();
    try testing.expect(bytes.len > 0);
    // The modal's frame, text and buttons are the host's roles: no palette green (theme.default's ink) or fill.
    try testing.expect(std.mem.find(u8, bytes, "\x1b[32m") == null);
    try testing.expect(std.mem.find(u8, bytes, "\x1b[42m") == null);
    try testing.expect(std.mem.find(u8, bytes, "\x1b[40m") == null);
    var fixed = try prism.Surface.init(testing.allocator, 30, 8);
    defer fixed.deinit(testing.allocator);
    fixed.theme = &prism.theme.default;
    _ = mb.renderModal(&fixed, req, 0);
    var out2 = prism.AnsiBuf{};
    _ = try prism.diffToAnsi(&blank, &fixed, &out2);
    try testing.expect(std.mem.find(u8, out2.slice(), "\x1b[32m") != null); // theme.default's green ink
    try testing.expect(std.mem.find(u8, out.slice(), "\x1b[32m") == null);
}
