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

/// Options for `runOpts` — everything `run` defaults.
pub const RunOptions = struct {
    /// Called once per loop iteration (bounded by `readByte`'s ~100 ms poll window): the app's
    /// side-channel pump — poll a socket, drain a queue, refresh a status line. Mutating a control
    /// (append/invalidate) marks the next frame dirty exactly like a key would, so whatever the
    /// tick produced paints on the following iteration with no extra plumbing. The first networked
    /// consumer is commlink (the Enix repo's cross-platform chat tester).
    on_tick: ?*const fn (ctx: ?*anyopaque) void = null,
    tick_ctx: ?*anyopaque = null,
    /// Raw bytes that quit the loop. The default keeps `run`'s historical `q`/Ctrl-C; an app whose
    /// input line must be able to TYPE `q` (a chat, an editor) narrows this to Ctrl-C alone. A lone
    /// Escape quits UNLESS the host hook or the `FocusRing` claims it first (it's the decoder's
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
    /// Host-first key hook, tried for EVERY decoded key (ground bytes AND resolved VT sequences)
    /// BEFORE the loop's default routing (ring.handleKey / the arrows→focus-move mapping). Return
    /// true = consumed. This is how an app claims keys the defaults would mis-route for its shape —
    /// commlink (01KZZ6HWB): PgUp/PgDn page its read-only log (which is outside the focus ring, so
    /// no default path can ever reach it), and Left/Right go to the focused input's CARET instead
    /// of the focus-move default (a one-focusable chat has nothing to move focus to; arrows-edit
    /// is the chat ruling, 2026-08-14). Null = the historical behavior, untouched.
    on_key: ?*const fn (ctx: ?*anyopaque, key: u21) bool = null,
    key_ctx: ?*anyopaque = null,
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
    ///   - composited over the base render every frame the base repaints (mirrors the C ABI headless
    ///     seam's "main tree, then overlays on top" order, `cabi.zig`'s `prism_tree_layout`/`_frame`);
    ///   - `OverlayLayer.dirty` (set by `push`/`pop`/`remove`/`clear`) forces a full base repaint even
    ///     when the main tree is otherwise idle, so an open/close is never left with stale pixels — the
    ///     exact `overlay_dirty` → `Scheduler.invalidateAll` fold `01M1TT62Z` established in `cabi.zig`,
    ///     read-and-cleared here the same way;
    ///   - the topmost entry's `Control.on_key` (when wired) gets first crack at every key BEFORE this
    ///     loop's own default routing (`ring.handleKey` / the arrows→focus-move mapping) — mirrors
    ///     `prism_tree_key`'s "overlay top first" rule, and sits AFTER `RunOptions.on_key` (the host's
    ///     own highest-priority hook, unaffected by this field) — additive/inert for any overlay entry
    ///     that doesn't wire a generic `on_key` (ContextMenu/Popup/CompletionPopup drive their own
    ///     bespoke key API from the HOST's `on_key` hook instead, same as the C ABI's own comment notes).
    /// (01M28K3PP: `prism_tree_run` never composited `tree.overlay` before this — an overlay pushed
    /// through the C ABI rendered only in the headless seam, never in a real terminal run.)
    overlay: ?*prism.OverlayLayer = null,
};

/// Topmost-overlay-first key routing (mirrors `cabi.zig`'s `prism_tree_key`): if `overlay` is set, has
/// an open entry, and that entry wired a generic `Control.on_key`, offer it the key first. Returns
/// true iff consumed. A no-op (`false`) when `overlay` is null, empty, or the top entry doesn't wire
/// `on_key` (ContextMenu et al. route through the host's own `RunOptions.on_key` instead — see that
/// field's doc).
fn overlayFirst(overlay: ?*prism.OverlayLayer, key: u21) bool {
    const layer = overlay orelse return false;
    const top = layer.top() orelse return false;
    const h = top.on_key orelse return false;
    return h(top, key);
}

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
    var sched = prism.Scheduler.init(root);
    // The last size we laid out for — compare against THIS so a change is caught no matter where it was
    // applied (the POSIX poll at the top, or a Windows resize record in readByte at the bottom).
    var last_w = term.w;
    var last_h = term.h;

    while (true) {
        // NIT (cabi review 01M1SQ5S3P): quit_requested is checked AFTER on_tick (native's arm already had
        // this right) — a tick that itself calls `prism_tree_request_quit` (an app's own "Exit" firing
        // from the tick pump) then ends the loop on the SAME iteration instead of blocking on one more
        // `readByte` first.
        if (opts.on_tick) |tick| tick(opts.tick_ctx);
        if (opts.quit_requested) |qr| if (qr.*) break;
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

        // 01M28K3PP: an overlay push/pop/remove/clear since the last frame does NOT dirty the main
        // tree (the entry isn't one of `root`'s children), so left alone it would leave STALE overlay
        // pixels in `back` (open: never painted; close: never erased) — fold it into the SAME
        // dirty-frame contract instead of a second repaint path, exactly like `cabi.zig`'s
        // `prism_tree_frame` does for the headless seam: force a full repaint, and the composite below
        // then always fires exactly when it needs to.
        if (opts.overlay) |layer| {
            if (layer.dirty) {
                sched.invalidateAll();
                layer.dirty = false;
            }
        }

        // The scheduler renders into `back` only if something's dirty; an idle tick paints nothing and
        // we skip the diff + present entirely (no per-tick relayout when the UI is quiescent).
        const painted = sched.frame(&back, .{ .x = 0, .y = 0, .w = term.w, .h = term.h });
        // Composite the overlay stack (if any) over the freshly-rendered base — the SAME "main tree,
        // then overlays on top" order `OverlayLayer.render`'s own doc comment mandates, and only when
        // `back` was actually just (re)rendered (a `force_full`-without-`painted` present below reuses
        // whatever `back` already held from the LAST successful frame, overlay pixels included).
        if (painted) if (opts.overlay) |layer| layer.render(&back, sched.ctx);
        if (painted or force_full) {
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
            if (std.mem.indexOfScalar(u8, opts.quit_keys, k) != null) break; // default: q / Ctrl-C
            // Drive the shared `enix_term.Decoder` for the ESC/CSI state machine instead of hand-rolling
            // it here. A fresh decoder per top-level key (not persisted across outer-loop iterations)
            // keeps the exact same SYNCHRONOUS read-ahead timing the hand-rolled version had — draining
            // the whole VT sequence within this one iteration rather than waiting a full render tick per
            // byte (which would add up to ~400ms of input latency to arrows/Escape).
            var dec: prism.enix_term.Decoder = .{};
            switch (dec.feed(k)) {
                .key => |key| {
                    // Ground-state pass-through (k != ESC). The host hook goes first (RunOptions.on_key);
                    // unconsumed: Tab cycles focus; Enter/Space activate the focused control's
                    // cap-checked action. A consumed key invalidated something ⇒ next frame paints.
                    if (opts.on_key) |hk| {
                        if (hk(opts.key_ctx, key)) continue;
                    }
                    if (overlayFirst(opts.overlay, key)) continue; // 01M28K3PP: overlay top before the ring
                    _ = ring.handleKey(key);
                },
                .pending => {
                    // k == ESC, ambiguous: a lone press is Escape (quit), but arrow/function keys arrive
                    // as a VT sequence `ESC [ <params> <final>` (or `ESC O <final>`). Read the follow-on:
                    // nothing ⇒ a real Escape; otherwise consume the whole sequence so its bytes never
                    // leak to the screen, and map the arrows to focus movement.
                    const k2 = term.readByte() orelse {
                        // No continuation ⇒ a genuine lone Escape. RISK-4/01M0VHVAX (Escape PARITY with
                        // the freestanding arm's `enixRouteKey`, run_app.zig): offer it to the host hook
                        // then the FocusRing FIRST — a control with its own reason to consume Escape
                        // (e.g. `prism.Repl.onKey` dismissing an open completion popup, repl.zig:353)
                        // gets to, exactly like the freestanding arm already does. Only an UNCONSUMED
                        // Escape quits; this is what makes the module doc's "Escape quits on BOTH arms
                        // unless claimed" claim (run_app.zig `Options.quit_keys`) actually true again.
                        if (opts.on_key) |hk| {
                            if (hk(opts.key_ctx, prism.enix_term.Key.esc)) continue;
                        }
                        if (overlayFirst(opts.overlay, prism.enix_term.Key.esc)) continue; // 01M28K3PP
                        if (ring.handleKey(prism.enix_term.Key.esc)) continue;
                        break; // nothing claimed it ⇒ quit
                    };
                    switch (dec.feed(k2)) {
                        .key => {}, // ESC + a non-CSI byte (e.g. an Alt-combo): consumed and ignored.
                        .pending => { // CSI/SS3 opened — drain params + final.
                            while (true) {
                                const b = term.readByte() orelse break; // starved mid-sequence: consumed, ignored
                                switch (dec.feed(b)) {
                                    .pending => {
                                        // The decoder's `.csi` state returns `.pending` both while still
                                        // waiting on param bytes AND once it has silently resolved an
                                        // unmodeled final (Home/End/F-keys) back to `.ground` — the two
                                        // are distinguished by `dec.state`, not the `Result` alone.
                                        if (dec.state != .csi) break; // unmodeled final: consumed, ignored
                                        continue; // skip params (e.g. 1;5)
                                    },
                                    .key => |key| {
                                        // The host hook first (RunOptions.on_key) — this is where a
                                        // PgUp/PgDn (Key.pgup/pgdn) or a hook-claimed arrow lands.
                                        if (opts.on_key) |hk| {
                                            if (hk(opts.key_ctx, key)) break;
                                        }
                                        if (overlayFirst(opts.overlay, key)) break; // 01M28K3PP
                                        if (key == prism.enix_term.Key.up or key == prism.enix_term.Key.left) {
                                            ring.move(-1); // Up / Left ⇒ previous control
                                        } else if (key == prism.enix_term.Key.down or key == prism.enix_term.Key.right) {
                                            ring.move(1); // Down / Right ⇒ next control
                                        }
                                        break;
                                    },
                                }
                            }
                        },
                    }
                },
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

        // Read next key. Drives the shared `enix_term.Decoder` for the ESC/CSI state machine (same
        // synchronous read-ahead structure the hand-rolled version used, so timing is unchanged); a
        // fresh decoder per key since state never needs to persist across `readByte` calls that return
        // null here (unlike `run()`, this loop always blocks-via-`continue` until a byte arrives).
        const raw = term.readByte() orelse continue;
        var dec: prism.enix_term.Decoder = .{};
        const key: u21 = blk: {
            switch (dec.feed(raw)) {
                .key => |k| break :blk k, // ground-state pass-through (raw != ESC)
                .pending => {}, // raw == ESC — peek ahead below
            }
            const k2 = term.readByte() orelse break :blk prism.enix_term.Key.esc;
            switch (dec.feed(k2)) {
                .key => break :blk prism.enix_term.Key.esc, // ESC + non-CSI byte ⇒ treat as lone ESC
                .pending => {}, // CSI/SS3 opened ('[' or 'O') — drain params + final below
            }
            while (true) {
                const b = term.readByte() orelse break :blk 0; // starved mid-sequence ⇒ ignore
                switch (dec.feed(b)) {
                    .pending => {
                        // `.pending` here means either "still waiting on param bytes" or "just resolved
                        // an unmodeled final (Home/End/F-keys) back to `.ground`" — distinguish via
                        // `dec.state` (the `Result` alone can't tell the two apart).
                        if (dec.state != .csi) break :blk 0; // unmodeled final ⇒ ignore, same as original
                        continue; // skip params/intermediates
                    },
                    .key => |k| break :blk k, // an arrow — the only `.key` this state yields
                }
            }
        };

        switch (mb.classifyKey(key)) {
            .confirm => return mb.resultAt(req.buttons, focused),
            .cancel => return .closed,
            .move => |d| focused = mb.moveFocus(req.buttons, focused, d),
            .ignore => {},
        }
    }
}
