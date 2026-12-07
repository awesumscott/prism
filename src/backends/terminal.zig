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

pub const Terminal = switch (builtin.target.os.tag) {
    .wasi, .emscripten => @compileError("prism_terminal has no backend for " ++ @tagName(builtin.target.cpu.arch) ++ "-" ++ @tagName(builtin.target.os.tag) ++
        ": wasm has no host TTY (termios). Import the platform-free `prism` module instead and drive the Scheduler yourself (see examples/cell_gallery.zig)."),
    .freestanding => if (builtin.target.cpu.arch.isWasm())
        @compileError("prism_terminal has no backend for wasm32-freestanding: wasm has no host TTY. Import the platform-free `prism` module instead and drive the Scheduler yourself (see examples/cell_gallery.zig).")
    else
        @import("term_posix.zig").Terminal,
    .windows => @import("term_windows.zig").Terminal,
    else => @import("term_posix.zig").Terminal, // linux, macos, *bsd
};

/// The OS monotonic clock as a frame `Instant` (hosted backends read it themselves).
fn hostNow() prism.Instant {
    const io = std.Io.Threaded.global_single_threaded.io();
    const us = std.Io.Timestamp.now(io, .awake).toMicroseconds();
    return prism.Instant.fromMicros(@intCast(@max(us, 0)));
}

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
    /// reason to consume Escape, e.g. `prism.Repl.onKey` dismissing an open completion popup, gets to,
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
    /// LEGACY (deleted by keystrokes 11/11): `on_keystroke` with the keystroke read as a `u21`
    /// (`Keystroke.toLegacy`; a key with no such code is not offered). Ignored when `on_keystroke` is set.
    on_key: ?*const fn (ctx: ?*anyopaque, key: u21) bool = null,
    key_ctx: ?*anyopaque = null,
    /// Host-first hook for a key that arrived with modifiers (Ctrl+Right `ESC [ 1 ; 5 C`, Alt+x `ESC x`,
    /// Shift+Delete, Ctrl+F5 ...): the `KeyEdge` a pixel host delivers, `down` then a `synthetic` `up` at once
    /// (a terminal reports no release), offered here first and then to the focused control's `on_key_edge`.
    /// An open overlay's key owner suppresses it, as for any edge. A chord nobody takes as an edge is routed
    /// as the same chord (`on_keystroke`, then the focused control). Unmodified keys never arrive as edges.
    /// Null = no hook.
    on_key_edge: ?*const fn (ctx: ?*anyopaque, edge: prism.KeyEdge) bool = null,
    key_edge_ctx: ?*anyopaque = null,
    /// An arrow never moves focus: it goes to the focused control's `on_key` like any other key and a
    /// decline is dropped (a lone Repl whose history recall owns the arrows). `false`: an arrow the
    /// focused control declines moves the ring. The twin of `run_app.Options.enix_raw_arrows`.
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
    ///   - keys route by `prism.routeLoopKey`: the topmost entry with an `on_key` owns them exclusively —
    ///     AHEAD of `on_key` above and the ring, so an open menu never leaks a key and Escape never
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
};

/// Drive an interactive app to quit. Owns the terminal (raw mode + alt-screen), then loops:
/// lay-out→render→minimal-diff→present→swap over `root` (only when something is dirty — an idle tick
/// paints nothing), routing Tab/arrows to `focus_items` and Enter/Space to the focused control's
/// cap-checked action. Re-sized each frame. `q`/Ctrl-C quits; Esc quits too unless a control claims it
/// first (`RunOptions.quit_keys`'s doc). The caller builds the tree + the focus order (typically a
/// View's `root()` + its `focus_items`); this owns the terminal + the loop.
pub fn run(root: *prism.Control, focus_items: []const *prism.Control) !void {
    return runOpts(root, focus_items, .{});
}

/// `run` with the defaults overridable (`RunOptions`): a per-iteration `on_tick` pump and a
/// configurable quit-key set. Same loop, same ownership.
pub fn runOpts(root: *prism.Control, focus_items: []const *prism.Control, opts: RunOptions) !void {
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
    var force_full = true;
    // The frame half every loop shares: this loop's scheduler, the overlay layer and ITS OWN view of the
    // layer's generation (never a flag another consumer of the layer can clear first).
    var gate = prism.FrameGate.init(root, opts.overlay);
    // The last size we laid out for — compare against THIS so a change is caught no matter where it was
    // applied (the POSIX poll at the top, or a Windows resize record in readByte at the bottom).
    var last_w = term.w;
    var last_h = term.h;
    var input = InputState{ .dec = .{ .mouse = opts.mouse } };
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
            front.deinit(alloc);
            back.deinit(alloc);
            front = try prism.Surface.init(alloc, term.w, term.h);
            back = try prism.Surface.init(alloc, term.w, term.h);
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
            prism.diffPresent(&front, &back, &term, Terminal.present);

            const tmp = front; // swap (the just-presented frame becomes the new baseline)
            front = back;
            back = tmp;
        }

        if (pumpInput(&term, &input, inputHost(opts, ring, &router, root)) == .quit) break;
    }
}

/// `prism.clipboard`'s sink for this loop: OSC 52 through the terminal's own output path. A terminal that
/// ignores OSC 52 drops it silently, which the sequence cannot tell us; `.sent` says the bytes were written, not
/// that a clipboard took them.
fn termClipboardSet(ctx: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
    const term: *Terminal = @ptrCast(@alignCast(ctx.?));
    return prism.clipboard.setViaOsc52(std.heap.page_allocator, term, utf8);
}

/// What `pumpInput` needs from the loop.
const InputHost = struct {
    quit_keys: []const u8,
    overlay: ?*prism.OverlayLayer,
    hook: ?prism.HostKeyHook,
    edge_hook: ?prism.HostEdgeHook = null,
    ring: *prism.FocusRing,
    router: *prism.PointerRouter,
    root: *prism.Control,
    caps: prism.CapSet,
    raw_arrows: bool = false,
};

/// The loop's `InputHost`, each option forwarded from `opts` (a test reads the mapping without a TTY).
fn inputHost(opts: RunOptions, ring: *prism.FocusRing, router: *prism.PointerRouter, root: *prism.Control) InputHost {
    return .{
        .quit_keys = opts.quit_keys,
        .overlay = opts.overlay,
        .hook = if (opts.on_keystroke) |f| .{ .f = f, .ctx = opts.key_ctx } else if (opts.on_key) |f| .{ .legacy = f, .ctx = opts.key_ctx } else null,
        .edge_hook = if (opts.on_key_edge) |f| .{ .f = f, .ctx = opts.key_edge_ctx } else null,
        .ring = ring,
        .router = router,
        .root = root,
        .caps = opts.caps,
        .raw_arrows = opts.raw_arrows,
    };
}

/// The input half of the loop's state: ONE decoder for the whole run, so a mouse report split across two
/// reads continues instead of its tail being typed as text, and the byte that broke a sequence.
const InputState = struct {
    dec: prism.enix_term.Decoder,
    redo: ?u8 = null,
    /// The pairing table the modified-key edges route through (`KeyEdges.tap`; empty between keys).
    edges: prism.KeyEdges = .{},
};

/// Take input for one loop iteration: one top-level byte, then whatever its sequence needs (a key, a
/// pointer report, an arrow). Every decoded key goes through `prism.routeLoopKey`, every pointer report
/// to the `PointerRouter`. `term` is any value with `readByte() ?u8` (the real terminal, or a script).
///
/// A sequence the poll window cuts off (a CSI or report still open) stays open in `st.dec` and the next
/// byte continues it; an idle poll while one is open abandons it, so a stray prefix cannot swallow a later
/// key. A cut-off lone Escape or UTF-8 lead resolves at once (Escape, U+FFFD).
fn pumpInput(term: anytype, st: *InputState, h: InputHost) enum { more, quit } {
    const dec = &st.dec;
    const k = st.redo orelse term.readByte() orelse {
        // An idle poll: a sequence left open by an earlier read is not coming back.
        if (dec.inSequence()) dec.* = .{ .mouse = dec.mouse };
        return .more;
    };
    st.redo = null;
    // Quit keys are raw bytes at the top level only, never inside a sequence.
    if (dec.state == .ground and std.mem.findScalar(u8, h.quit_keys, k) != null) return .quit;
    var res = dec.feed(k);
    while (true) {
        switch (res) {
            .keystroke => |ks| {
                // ESC then a byte the decoder cannot read as Alt+key (a UTF-8 lead) is dropped, no Escape. ESC ESC is an Escape
                // press (the second ESC is kept in the decoder's redo and opens the next sequence).
                const dropped = ks == .chord and ks.chord.key == .escape and ks.chord.mods.isNone() and dec.redo == null;
                st.redo = dec.takeRedo();
                if (dropped) return .more;
                // A chord with a modifier is offered as an edge first, then routed as the same chord.
                if (ks == .chord and !ks.chord.mods.isNone() and st.edges.tap(h.overlay, h.edge_hook, h.ring, ks.chord.key, ks.chord.mods)) return .more;
                // A key goes through the one shared rule (overlay key owner, app hook, ring). An Escape
                // nobody claims quits.
                return switch (prism.routeLoopKey(h.overlay, h.hook, h.ring, ks, h.raw_arrows)) {
                    .handled => .more,
                    .quit => .quit,
                };
            },
            .pointer => |p| {
                _ = h.router.input(.{ .root = h.root, .overlay = h.overlay, .ring = h.ring, .caps = h.caps }, p);
                st.redo = dec.takeRedo();
                return .more;
            },
            .pending => {
                if (!dec.inSequence() and dec.state == .ground) { // an unmodeled final, or a cut-off report
                    st.redo = dec.takeRedo();
                    return .more;
                }
                const b = term.readByte() orelse {
                    // The poll window passed mid-sequence.
                    if (dec.flush()) |key| { // a lone ESC, or a truncated UTF-8 scalar
                        return switch (prism.routeLoopKey(h.overlay, h.hook, h.ring, key, h.raw_arrows)) {
                            .handled => .more,
                            .quit => .quit,
                        };
                    }
                    return .more; // a CSI or report stays open for the next read
                };
                res = dec.feed(b);
            },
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
    var redo: ?u8 = null;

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

        prism.diffPresent(&prev, &surf, term, Terminal.present);

        // swap so next diff is against the frame we just presented
        const tmp = surf;
        surf = prev;
        prev = tmp;

        // Read next key. Drives the shared `enix_term.Decoder` for the ESC/CSI state machine (same
        // synchronous read-ahead structure the hand-rolled version used, so timing is unchanged); a
        // fresh decoder per key since state never needs to persist across `readByte` calls that return
        // null here (unlike `run()`, this loop always blocks-via-`continue` until a byte arrives).
        // A byte that broke a UTF-8 sequence (the decoder's redo) is the first byte of the next key.
        const raw = redo orelse (term.readByte() orelse continue);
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
                        const b = term.readByte() orelse break :blk null;
                        switch (dec.feed(b)) {
                            .pending => if (dec.state != .utf8) break :blk null, // a dropped C1 scalar
                            .pointer => break :blk null,
                            .keystroke => |ks| break :blk ks,
                        }
                    }
                } else {}, // raw == ESC — peek ahead below
            }
            const k2 = term.readByte() orelse break :blk prism.Keystroke.key(.escape);
            switch (dec.feed(k2)) {
                .keystroke => break :blk prism.Keystroke.key(.escape), // ESC + non-CSI byte ⇒ treat as lone ESC
                .pointer => break :blk null,
                .pending => {}, // CSI/SS3 opened ('[' or 'O') — drain params + final below
            }
            while (true) {
                const b = term.readByte() orelse break :blk null; // starved mid-sequence ⇒ ignore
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

// ── pumpInput over a scripted terminal ──────────────────────────────────────────────────────────────

const testing = std.testing;

/// A terminal whose reads are `plan` in order (a null entry is an idle poll), then idle forever.
const ScriptTerm = struct {
    plan: []const ?u8,
    idx: usize = 0,
    fn readByte(self: *ScriptTerm) ?u8 {
        if (self.idx >= self.plan.len) return null;
        self.idx += 1;
        return self.plan[self.idx - 1];
    }
};

var keys_claimed: u32 = 0;
fn claimKey(_: *prism.Control, _: prism.Keystroke) bool {
    keys_claimed += 1;
    return true;
}
var clicks_seen: u32 = 0;
fn countClick(_: *prism.Control, _: ?*anyopaque) void {
    clicks_seen += 1;
}

const PumpFixture = struct {
    btn: prism.Button,
    kids: [1]*prism.Control = undefined,
    panel: prism.StackPanel = undefined,
    ring: prism.FocusRing = undefined,
    router: prism.PointerRouter = .{ .buttonless_motion = false },
    st: InputState = .{ .dec = .{ .mouse = true } },

    fn init(self: *PumpFixture) void {
        self.btn = prism.Button.init("Go", &.{.{ .verb = .invoke, .handler = countClick }});
        self.btn.control.on_keystroke = claimKey;
        self.kids = .{&self.btn.control};
        self.panel = prism.StackPanel.init(&self.kids);
        _ = self.panel.control.measure(.{ .w = 12, .h = 2 }, prism.layout.cell);
        self.panel.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 2 });
        self.ring = prism.FocusRing.init(&self.kids);
        self.router = .{ .buttonless_motion = false };
        self.st = .{ .dec = .{ .mouse = true } };
        keys_claimed = 0;
        clicks_seen = 0;
    }
    fn host(self: *PumpFixture) InputHost {
        return .{ .quit_keys = &.{ 'q', 3 }, .overlay = null, .hook = null, .ring = &self.ring, .router = &self.router, .root = &self.panel.control, .caps = .{} };
    }
    /// Run the script to its end (every byte, then one idle poll).
    fn run(self: *PumpFixture, plan: []const ?u8) void {
        var t = ScriptTerm{ .plan = plan };
        while (t.idx < plan.len) _ = pumpInput(&t, &self.st, self.host());
    }
};

fn bytesPlan(comptime s: []const u8) [s.len]?u8 {
    var out: [s.len]?u8 = undefined;
    for (s, 0..) |c, i| out[i] = c;
    return out;
}

test "pumpInput: an Escape directly before a report routes the Escape and decodes the report, typing nothing" {
    var f: PumpFixture = undefined;
    f.init();
    const plan = bytesPlan("\x1b\x1b[<0;2;1M\x1b[<0;2;1m");
    f.run(&plan);
    try testing.expectEqual(@as(u32, 1), keys_claimed); // the Escape alone, claimed by the focused control
    try testing.expectEqual(@as(u32, 1), clicks_seen); // and the click after it still happened
    try testing.expect(!f.btn.control.sem_state.hovered); // a terminal sends no leave: the router did
}

test "pumpInput: a report split across two reads continues, and is not typed as text" {
    var f: PumpFixture = undefined;
    f.init();
    const plan = [_]?u8{ 0x1b, '[', '<', '0', ';', '2', ';', null, '1', 'M' } ++ bytesPlan("\x1b[<0;2;1m");
    f.run(&plan);
    try testing.expectEqual(@as(u32, 0), keys_claimed);
    try testing.expectEqual(@as(u32, 1), clicks_seen);
}

test "pumpInput: a sequence left open is abandoned by a whole idle poll, so a later key is not swallowed" {
    var f: PumpFixture = undefined;
    f.init();
    const plan = [_]?u8{ 0x1b, '[', '<', '0', null, null, 'a' };
    f.run(&plan);
    try testing.expectEqual(@as(u32, 1), keys_claimed); // the 'a'
}

test "pumpInput: a lone Escape quits unclaimed, quit keys quit at the top level only, an Alt-combo is no Escape" {
    var f: PumpFixture = undefined;
    f.init();
    f.btn.control.on_keystroke = null;
    var t = ScriptTerm{ .plan = &.{ 0x1b, null } };
    try testing.expectEqual(.quit, pumpInput(&t, &f.st, f.host()));
    f.init();
    var t2 = ScriptTerm{ .plan = &.{'q'} };
    try testing.expectEqual(.quit, pumpInput(&t2, &f.st, f.host()));
    // A 'q' that ends a CSI is its final byte, not a quit key.
    var t3 = ScriptTerm{ .plan = &.{ 0x1b, '[', '1', 'q' } };
    try testing.expectEqual(.more, pumpInput(&t3, &f.st, f.host()));
    // Alt-x: a chord no edge hook takes is routed as the same chord (to the focused control), and is no Escape.
    var t4 = ScriptTerm{ .plan = &.{ 0x1b, 'x' } };
    try testing.expectEqual(.more, pumpInput(&t4, &f.st, f.host()));
    try testing.expectEqual(@as(u32, 1), keys_claimed);
}

var edge_log: [8]prism.KeyEdge = undefined;
var edge_n: usize = 0;
var edge_take: bool = true;
fn takeEdge(_: ?*anyopaque, e: prism.KeyEdge) bool {
    if (edge_n < edge_log.len) edge_log[edge_n] = e;
    edge_n += 1;
    return edge_take;
}

test "pumpInput: a modified key reaches the edge hook as a down and a synthetic up; an app tells Ctrl+Right from Right (01M93SW0Q)" {
    var f: PumpFixture = undefined;
    f.init();
    f.btn.control.on_keystroke = null;
    edge_n = 0;
    edge_take = true;
    var h = f.host();
    h.edge_hook = .{ .f = takeEdge };
    // Ctrl+Right (CSI), Alt+x (ESC x), Ctrl+Right (SS3), then a plain Right.
    const plan = bytesPlan("\x1b[1;5C\x1bx\x1bO5C\x1b[C");
    var t = ScriptTerm{ .plan = &plan };
    while (t.idx < plan.len) _ = pumpInput(&t, &f.st, h);
    try testing.expectEqual(@as(usize, 6), edge_n); // three chords, a down and an up each; the plain Right is no edge
    try testing.expectEqual(prism.Key.arrow_right, edge_log[0].key);
    try testing.expectEqual(prism.KeyAction.down, edge_log[0].action);
    try testing.expect(edge_log[0].mods.ctrl and !edge_log[0].mods.shift and !edge_log[0].mods.alt);
    try testing.expect(edge_log[1].action == .up and edge_log[1].synthetic);
    try testing.expectEqual(prism.Key.x, edge_log[2].key);
    try testing.expect(edge_log[2].mods.alt and !edge_log[2].mods.ctrl);
    try testing.expect(edge_log[4].mods.ctrl and edge_log[4].key == .arrow_right);
    try testing.expectEqual(@as(usize, 0), f.st.edges.heldCount()); // nothing stays recorded
}

test "pumpInput: a chord no hook takes is routed as itself: Ctrl+Down moves focus like Down, Alt+x a Button declines (01M93SW0Q)" {
    var a = prism.Button.init("A", &.{});
    var b = prism.Button.init("B", &.{});
    const kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    var st: InputState = .{ .dec = .{} };
    edge_n = 0;
    edge_take = false;
    const h: InputHost = .{ .quit_keys = &.{}, .overlay = null, .hook = null, .edge_hook = .{ .f = takeEdge }, .ring = &ring, .router = &router, .root = &panel.control, .caps = .{} };
    const plan = bytesPlan("\x1b[1;5B\x1bx");
    var t = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t, &st, h); // Ctrl+Down, declined: moves focus exactly as Down does
    try testing.expectEqual(@as(usize, 1), ring.idx);
    _ = pumpInput(&t, &st, h); // Alt+x, declined by the Button: nothing moves
    try testing.expectEqual(@as(usize, 1), ring.idx);
    try testing.expectEqual(@as(usize, 2), edge_n); // each offered once (a declined down has no up)
}

test "pumpInput: raw_arrows keeps a declined arrow from moving focus; without it the arrow moves the ring (01M8Y1HC6)" {
    var a = prism.Button.init("A", &.{});
    var b = prism.Button.init("B", &.{});
    const kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    var st: InputState = .{ .dec = .{} };
    var h: InputHost = .{ .quit_keys = &.{}, .overlay = null, .hook = null, .ring = &ring, .router = &router, .root = &panel.control, .caps = .{} };
    const plan = bytesPlan("\x1b[B\x1b[B");
    var t = ScriptTerm{ .plan = &plan };
    h.raw_arrows = true;
    _ = pumpInput(&t, &st, h); // Down, declined by the Button, never moves focus
    try testing.expectEqual(@as(usize, 0), ring.idx);
    h.raw_arrows = false;
    _ = pumpInput(&t, &st, h);
    try testing.expectEqual(@as(usize, 1), ring.idx);
}

test "pumpInput: ESC [ B on a focused List selects the next row and leaves focus on the List (01M8Y1HC4)" {
    const rows = [_][]const u8{ "a", "b", "c" };
    var fba_buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
    var b1 = prism.Button.init("1", &.{});
    var list = try prism.List.init(fba.allocator(), &rows);
    var b2 = prism.Button.init("2", &.{});
    const kids = [_]*prism.Control{ &b1.control, &list.control, &b2.control };
    var panel = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    var st: InputState = .{ .dec = .{} };
    const h: InputHost = .{ .quit_keys = &.{}, .overlay = null, .hook = null, .ring = &ring, .router = &router, .root = &panel.control, .caps = .{} };
    const down = bytesPlan("\x1b[B");
    // Paired positive: the same bytes on a Button move the ring, so "focus stayed" is over a ring that can move.
    _ = ring.focus(&b1.control);
    var t0 = ScriptTerm{ .plan = &down };
    _ = pumpInput(&t0, &st, h);
    try testing.expect(ring.focused().? == &list.control);
    // On the List they select the next row and focus stays.
    list.setSelected(0, false);
    var t = ScriptTerm{ .plan = &down };
    _ = pumpInput(&t, &st, h);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    try testing.expect(ring.focused().? == &list.control);
}

test "pumpInput: Shift-Tab (ESC [ Z) moves focus back through the ring (01M8SVY7H)" {
    var a = prism.Button.init("A", &.{});
    var b = prism.Button.init("B", &.{});
    var c = prism.Button.init("C", &.{});
    const kids = [_]*prism.Control{ &a.control, &b.control, &c.control };
    var panel = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    var st: InputState = .{ .dec = .{} };
    const h: InputHost = .{ .quit_keys = &.{}, .overlay = null, .hook = null, .ring = &ring, .router = &router, .root = &panel.control, .caps = .{} };
    const plan = bytesPlan("\t\x1b[Z\x1b[Z");
    var t = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t, &st, h); // Tab
    try testing.expectEqual(@as(usize, 1), ring.idx);
    _ = pumpInput(&t, &st, h); // Shift-Tab
    try testing.expectEqual(@as(usize, 0), ring.idx);
    _ = pumpInput(&t, &st, h); // Shift-Tab wraps
    try testing.expectEqual(@as(usize, 2), ring.idx);
}

test "inputHost: the loop hands RunOptions.raw_arrows to pumpInput, both ways (01M8Y1HC6)" {
    var a = prism.Button.init("A", &.{});
    const kids = [_]*prism.Control{&a.control};
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    try testing.expect(inputHost(.{ .raw_arrows = true }, &ring, &router, &a.control).raw_arrows);
    try testing.expect(!inputHost(.{ .raw_arrows = false }, &ring, &router, &a.control).raw_arrows);
}

var got_ks: [8]prism.Keystroke = undefined;
var got_n: usize = 0;
fn recordKs(_: *prism.Control, ks: prism.Keystroke) bool {
    if (got_n < got_ks.len) got_ks[got_n] = ks;
    got_n += 1;
    return true;
}
fn recordHook(_: ?*anyopaque, ks: prism.Keystroke) bool {
    return recordKs(undefined, ks);
}
var hook_legacy: ?u21 = null;
fn legacyHook(_: ?*anyopaque, key: u21) bool {
    hook_legacy = key;
    return true;
}

test "pumpInput: pasted PUA text reaches a text control as text" {
    var a = prism.Button.init("A", &.{});
    var b = prism.Button.init("B", &.{});
    a.control.on_keystroke = recordKs;
    const kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    var router: prism.PointerRouter = .{ .buttonless_motion = false };
    var st: InputState = .{ .dec = .{} };
    const h: InputHost = .{ .quit_keys = &.{}, .overlay = null, .hook = null, .ring = &ring, .router = &router, .root = &panel.control, .caps = .{} };
    const plan = [_]?u8{ 0xEF, 0x80, 0x83 }; // U+F003
    got_n = 0;
    var t = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t, &st, h);
    try testing.expectEqual(@as(usize, 1), got_n);
    try testing.expectEqual(prism.Keystroke.char(0xF003), got_ks[0]);
    try testing.expectEqual(@as(usize, 0), ring.idx);
    // Two Buttons: the text is declined and focus does not move (U+F003 used to be Down).
    var c = prism.Button.init("C", &.{});
    var d = prism.Button.init("D", &.{});
    const kids2 = [_]*prism.Control{ &c.control, &d.control };
    var ring2 = prism.FocusRing.init(&kids2);
    const h2: InputHost = .{ .quit_keys = &.{}, .overlay = null, .hook = null, .ring = &ring2, .router = &router, .root = &panel.control, .caps = .{} };
    var t2 = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t2, &st, h2);
    try testing.expectEqual(@as(usize, 0), ring2.idx);
}

test "pumpInput: Shift+Right reaches on_keystroke with Shift" {
    var f: PumpFixture = undefined;
    f.init();
    got_n = 0;
    var h = f.host();
    h.hook = .{ .f = recordHook };
    const plan = bytesPlan("\x1b[1;2C");
    var t = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t, &f.st, h);
    try testing.expectEqual(@as(usize, 1), got_n);
    try testing.expectEqual(prism.Keystroke.with(.arrow_right, .{ .shift = true }), got_ks[0]);
}

test "pumpInput: a modified chord is an edge first" {
    var f: PumpFixture = undefined;
    f.init();
    got_n = 0;
    edge_n = 0;
    edge_take = true;
    var h = f.host();
    h.hook = .{ .f = recordHook };
    h.edge_hook = .{ .f = takeEdge };
    const plan = [_]?u8{0x03}; // Ctrl+C
    var t = ScriptTerm{ .plan = &plan };
    var h_noquit = h;
    h_noquit.quit_keys = &.{};
    _ = pumpInput(&t, &f.st, h_noquit);
    try testing.expectEqual(@as(usize, 2), edge_n);
    try testing.expectEqual(prism.Key.c, edge_log[0].key);
    try testing.expect(edge_log[0].mods.ctrl and edge_log[0].action == .down);
    try testing.expect(edge_log[1].action == .up);
    try testing.expectEqual(@as(usize, 0), got_n);
    // No edge consumer: the same chord reaches the hook.
    h_noquit.edge_hook = null;
    var t2 = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t2, &f.st, h_noquit);
    try testing.expectEqual(@as(usize, 1), got_n);
    try testing.expectEqual(prism.Keystroke.with(.c, .{ .ctrl = true }), got_ks[0]);
}

test "RunOptions: a legacy on_key hook still sees arrows" {
    var f: PumpFixture = undefined;
    f.init();
    hook_legacy = null;
    var ring = f.ring;
    var router = f.router;
    const h = inputHost(.{ .on_key = legacyHook, .quit_keys = &.{} }, &ring, &router, &f.panel.control);
    const plan = bytesPlan("\x1b[A");
    var t = ScriptTerm{ .plan = &plan };
    _ = pumpInput(&t, &f.st, h);
    try testing.expectEqual(@as(?u21, 0xF002), hook_legacy);
}
