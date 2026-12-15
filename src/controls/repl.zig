//! `Repl` — a generic command/eval pane built on `Console`.
//!
//! **Wraps**: a `ConsoleTyped` ring for display; adds command HISTORY (up/down arrow recall through
//! prior submitted lines, fixed-capacity FIFO ring) and an optional completion hook.
//!
//! **History**: up to `hist_cap` submitted command strings are remembered, each up to `hist_line_cap`
//! bytes.  Up arrow navigates older entries; Down arrow returns towards the live edit buffer.  The
//! live buffer is preserved when navigating (restored on Down past the newest entry).
//!
//! **Completion — two seams**:
//!
//!   1. **Suffix seam** (`on_complete`): a callback that receives the current input prefix and returns
//!      a suffix string to append inline.  Simple, no overlay needed.  Tab fires it.
//!
//!   2. **Popup seam** (`on_candidates` + `popup`): a callback that returns a slice
//!      of candidate strings; Tab shows a `CompletionPopup` in an `OverlayLayer` above the pane.
//!      The user navigates the popup (Up/Down/Enter/Esc); on accept, the chosen candidate replaces
//!      the current input via `applyCompletion`.  The host wires `popup` (a `PopupSeam`: the popup and its layer together) before
//!      use; the Repl drives the popup lifecycle (show on Tab, route keys while open, hide on
//!      accept/dismiss).
//!
//!   Only one seam fires per Tab press: if `on_candidates` and `popup` are both set,
//!   the popup seam takes priority; otherwise `on_complete` is tried.
//!
//! **Submit echo**: when the user submits a command, the REPL echoes it to the scrollback as
//! `<prompt><command>`, then invokes `on_eval`; the returned slice (if any) is appended to the
//! scrollback as a separate line.
//!
//! **No duplicated logic**: the scrollback ring, input line, and scroll behaviour all live in
//! `Console`.  `Repl` only adds the history ring and the eval/echo dispatch.
//!
//! **Semantic face**: `role = .region`, focusable; no native widget.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const console_mod = @import("console.zig");
const LineRing = @import("line_ring.zig").LineRing;
const unicode = @import("../text/unicode.zig");
/// The popup seam's two halves, always wired together.
pub const PopupSeam = struct { popup: *CompletionPopup, layer: *OverlayLayer };

const completion_popup_mod = @import("completion_popup.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Theme = core.Theme;
const OverlayLayer = render.OverlayLayer;
const CompletionPopup = completion_popup_mod.CompletionPopup;

/// A REPL pane wrapping a `ConsoleTyped` ring.
///
/// `max_lines`    — scrollback ring capacity (passed to Console).
/// `line_cap`     — max bytes per output line (passed to Console).
/// `input_cap`    — max bytes in the input field (passed to Console).
/// `hist_cap`     — how many submitted commands to remember (FIFO ring).
/// `hist_line_cap`— max bytes per history entry (clamped silently on overflow).
pub fn ReplTyped(
    comptime max_lines: usize,
    comptime line_cap: usize,
    comptime input_cap: usize,
    comptime hist_cap: usize,
    comptime hist_line_cap: usize,
) type {
    comptime std.debug.assert(max_lines >= 1);
    comptime std.debug.assert(line_cap >= 1);
    comptime std.debug.assert(input_cap >= 1);
    comptime std.debug.assert(hist_cap >= 1);
    comptime std.debug.assert(hist_line_cap >= 1);

    const Inner = console_mod.ConsoleTyped(max_lines, line_cap, input_cap);

    return struct {
        const Self = @This();

        /// The embedded Console — the Repl's `control` is a thin shell; the Console drives all
        /// rendering and input.  The Repl intercepts `on_submit` to inject echo + eval, and
        /// intercepts Up/Down for history before they reach Console's scroll handler.
        console: Inner,

        // ── history ring ─────────────────────────────────────────────────────────────────────────────

        hist: LineRing(hist_cap, hist_line_cap) = .{},

        // ── history navigation state ─────────────────────────────────────────────────────────────────

        /// Current position in history: 0 = live buffer, 1 = newest, hist_count = oldest.
        hist_pos: usize = 0,
        /// Saved live input for when the user navigates into history (restored on return).
        saved_input: [input_cap]u8 = undefined,
        saved_input_len: usize = 0,

        // ── callbacks ────────────────────────────────────────────────────────────────────────────────

        /// Called on each submitted command; may return a result slice to append to the scrollback.
        /// `null` return (or returning an empty slice) means no output.
        on_eval: ?*const fn (*Control, cmd: []const u8, ctx: ?*anyopaque) ?[]const u8 = null,

        /// Suffix-completion hook (seam 1): given `(*Control, prefix, ctx)` — `on_eval`'s own shape, so a
        /// C ABI trampoline can find its owning node (01M28K4A8) — return a suffix to append inline (or
        /// null / empty to do nothing).  Fires on Tab when the popup seam is not wired.  If both seams
        /// are set, the popup seam takes priority.
        on_complete: ?*const fn (*Control, prefix: []const u8, ctx: ?*anyopaque) ?[]const u8 = null,

        // ── popup-completion seam (seam 2) ───────────────────────────────────────────────────────────
        //
        // Wire both fields to enable the popup flow:
        //   repl.popup = .{ .popup = &my_completion_popup, .layer = &my_overlay_layer }; // caller-owned
        //   repl.on_candidates = &myCandidatesFn;       // returns []const []const u8 for a prefix
        //
        // On Tab: calls on_candidates(prefix), updates popup.candidates, shows + pushes the popup.
        // While the popup is open, keys are routed to it first (Up/Down navigate, Enter accepts,
        // Esc closes without accepting).  On accept, `applyCompletion` replaces the current input
        // with the chosen candidate string.  The popup is removed from the overlay on close.

        /// The popup seam: the caller-owned `CompletionPopup` to show on Tab and the caller-owned `OverlayLayer` it
        /// is pushed into, wired together (a half-wired seam cannot be written). Null = popup seam off.
        popup: ?PopupSeam = null,

        /// Returns the candidate strings for the current input prefix (popup seam) — `(*Control, prefix,
        /// ctx)`, `on_eval`'s own shape (01M28J4W2).  The returned slice must be stable for the lifetime
        /// of the popup (caller-owned, not copied).
        on_candidates: ?*const fn (*Control, prefix: []const u8, ctx: ?*anyopaque) ?[]const []const u8 = null,

        // ── out_sig (reactive output carrier) ────────────────────────────────────────────────────────
        //
        // Set by `bindOutput`.  On every command submit, the submitted command string is written into
        // `sig_buf` (clamped to `hist_line_cap` bytes) and `out_sig.setOwned` writes it
        // (compare first, then copy, then notify on a real change).  The slice is valid until the next submit.  Mirrors the TextArea / TextInput pattern
        // exactly: the control owns the buffer; the signal slice borrows from it.

        /// Optional outbound signal.  Every submit sets it to the last submitted command string.
        /// Bind via `bindOutput`.  It is a VALUE carrier, not an event stream: a submit whose text equals
        /// the current value (the same command twice in a row) does not notify.  `on_eval` is the
        /// per-submit event.
        out_sig: ?*Signal([]const u8) = null,
        /// Internal buffer for the signal value (size = hist_line_cap, matching history entry size).
        sig_buf: [hist_line_cap]u8 = undefined,
        /// Valid byte count in `sig_buf` (updated on each submit that has an out_sig).
        sig_len: usize = 0,

        // ── vtable for the outer Repl control ────────────────────────────────────────────────────────

        control: Control,

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = arrangeFn,
            .render = renderFn,
            .children = childrenFn,
            .paint = paintFn,
            .text_caret = caretFn,
            .text_preedit = preeditFn,
            // widget = null — cell-composite only
            .native = .owner_draw,
            .semanticText = semanticTextFn,
            .semanticCaret = semanticCaretFn,
            .semanticScroll = semanticScrollFn,
        };

        /// The caret is the input row's: see `Console.documentCaret`.
        fn semanticCaretFn(c: *const Control) core.SemanticCaret {
            const self: *const Self = @fieldParentPtr("control", c);
            return self.console.documentCaret(self.console.control.rect.h);
        }

        fn semanticScrollFn(c: *Control, offset: usize, align_top: bool) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.console.scrollIntoView(offset, align_top, self.console.control.rect.h);
            c.invalidate(.visual);
        }

        /// The scrollback and the input row (its own console's), for a screen reader: see `Console.writeDocument`.
        fn semanticTextFn(c: *const Control, w: *std.Io.Writer) std.Io.Writer.Error!void {
            const self: *const Self = @fieldParentPtr("control", c);
            return self.console.writeDocument(w);
        }

        pub fn init() Self {
            var self: Self = .{
                .console = Inner.init(),
                .control = .{
                    .vtable = &vtable,
                    .role = .region,
                    .on_keystroke = onKeystroke,
                    // Tab is completion's key: offered to the Repl before the ring cycles focus, and
                    // declined (focus moves on) when neither seam has anything to do (01M28T85G RISK 14).
                    .wants_tab = true,
                },
            };
            // Wire the console's on_submit back to us so we can echo + eval.
            self.console.on_submit = consoleSubmit;
            return self;
        }

        // ── public API ───────────────────────────────────────────────────────────────────────────────

        /// Wire an outbound signal: future submits write the submitted command into the internal
        /// `sig_buf` (clamped to `hist_line_cap` bytes) and call `sig.setOwned`.
        pub fn bindOutput(self: *Self, sig: *Signal([]const u8)) void {
            self.out_sig = sig;
        }

        /// Write a line to the scrollback (delegates to Console.appendLine).
        pub fn appendLine(self: *Self, text: []const u8) void {
            self.console.appendLine(text);
            self.control.invalidate(.visual);
        }

        /// Append text to the current partial head line (delegates to Console.append).
        pub fn append(self: *Self, text: []const u8) void {
            self.console.append(text);
            self.control.invalidate(.visual);
        }

        /// Number of live (committed) lines visible in the scrollback.
        pub fn lineCount(self: *const Self) usize {
            return self.console.lineCount();
        }

        /// Set the prompt string.
        pub fn setPrompt(self: *Self, p: []const u8) void {
            self.console.prompt = p;
            self.control.invalidate(.visual);
        }

        /// Number of live history entries.
        pub fn histCount(self: *const Self) usize {
            return self.hist.count();
        }

        /// History entry `i`, oldest = 0; null when out of range.
        pub fn histSlice(self: *const Self, i: usize) ?[]const u8 {
            return self.hist.get(i);
        }

        /// Replace the current input buffer with `text` (clamped to `input_cap`), moving the
        /// caret to the end.  Used by the popup seam's `on_accept` to apply the chosen candidate.
        pub fn applyCompletion(self: *Self, text: []const u8) void {
            self.console.setInput(text);
        }

        /// Is the completion popup currently open? Open-state IS overlay membership — the popup is open
        /// iff it is an entry in the seam's layer — never a flag kept beside the layer, so any close
        /// (`closePopup`, an accept, a host's generic pop, an unwire, `OverlayLayer.clear`) is a whole
        /// close and the Repl can never keep routing keys to a popup no longer on screen (01M28TBWV,
        /// rendering-projections.md §3a's invariant; 01M28T85G BUG 5 was one such close).
        pub fn isPopupOpen(self: *const Self) bool {
            const seam = self.popup orelse return false;
            return seam.layer.contains(&seam.popup.control);
        }

        /// Dismiss the popup (if open): remove it from the overlay layer. Safe to call when no popup is
        /// wired or when it is already closed.
        pub fn closePopup(self: *Self) void {
            const seam = self.popup orelse return;
            if (seam.layer.remove(&seam.popup.control)) self.control.invalidate(.visual);
        }

        /// Where the completion popup floats: directly below the input row (the Repl's last row) when it
        /// fits inside `bounds` — the area the layer is composited onto (`OverlayLayer.bounds`, published
        /// by whichever projection composites it) — else directly above the input row, so a bottom-row
        /// Repl (the usual shell layout) shows it over the scrollback instead of off the surface or over
        /// the line being completed (01M28T85G RISK 14). Neither fits whole ⇒ `rectFor`'s clamp.
        fn popupRect(pr: Rect, candidates: []const []const u8, max_visible: u16, ctx: core.LayoutContext, bounds_opt: ?core.Size) Rect {
            const bounds = bounds_opt orelse core.Size{ .w = 0xFFFF, .h = 0xFFFF };
            const lh = @max(ctx.line_height, 1);
            const input_y = pr.y +| pr.h -| lh;
            const below = CompletionPopup.rectFor(candidates, max_visible, ctx, pr.x, input_y +| lh, bounds);
            if (@as(u32, input_y) + lh + below.h <= bounds.h) return below;
            if (input_y >= below.h) return CompletionPopup.rectFor(candidates, max_visible, ctx, pr.x, input_y - below.h, bounds);
            return below;
        }

        // ── history internals ────────────────────────────────────────────────────────────────────────

        fn pushHistory(self: *Self, cmd: []const u8) void {
            if (cmd.len == 0) return; // don't store empty commands
            self.hist.push(cmd); // cut at a scalar boundary to hist_line_cap
        }

        /// Navigate into history: pos = 1 is newest, pos = histCount() is oldest.
        fn histNavigate(self: *Self, delta: i32) void {
            const count = self.histCount();
            if (count == 0) return;

            if (self.hist_pos == 0) {
                // Save live input before entering history.
                const live = self.console.inputSlice();
                @memcpy(self.saved_input[0..live.len], live);
                self.saved_input_len = live.len;
            }

            const new_pos_i: i32 = @as(i32, @intCast(self.hist_pos)) + delta;
            const new_pos: usize = if (new_pos_i <= 0) 0 else @min(@as(usize, @intCast(new_pos_i)), count);

            if (new_pos == 0) {
                // Return to live buffer.
                self.console.setInput(self.saved_input[0..self.saved_input_len]);
            } else {
                // Load the history entry at new_pos (newest = 1, oldest = histCount).
                const entry_i = count - new_pos; // oldest=0 index in histSlice
                self.console.setInput(self.histSlice(entry_i) orelse "");
            }
            self.hist_pos = new_pos;
            self.control.invalidate(.visual);
        }

        // ── Console submit callback (static, recovers Repl via @fieldParentPtr) ─────────────────────

        fn consoleSubmit(ctrl: *Control, line: []const u8, ctx: ?*anyopaque) void {
            _ = ctx;
            // Recover the Repl from the Console's control.
            const inner: *Inner = @fieldParentPtr("control", ctrl);
            const self: *Self = @fieldParentPtr("console", inner);

            // Push to history; any submit (an empty one too) ends history browsing.
            self.pushHistory(line);
            self.hist_pos = 0;

            // Notify out_sig with the submitted command (clamped to sig_buf capacity).
            // Guard: skip empty commands (mirrors pushHistory's empty-skip rule).
            if (line.len > 0) {
                if (self.out_sig) |sig| {
                    sig.setOwned(&self.sig_buf, &self.sig_len, unicode.cutScalar(line, hist_line_cap));
                }
            }

            // Echo "<prompt><cmd>" as a single scrollback line.
            // `append` writes to the partial head without committing; then `appendLine("")`
            // commits the head as-is (empty text = no new content, just flushes the partial).
            {
                const prompt = self.console.prompt;
                self.console.append(prompt);
                self.console.append(line);
                self.console.endEchoLine(); // commit the echo (an empty prompt + empty command is an empty line)
            }

            // Invoke on_eval; append result if any.
            if (self.on_eval) |eval| {
                if (eval(&self.control, line, self.control.ctx)) |result| {
                    if (result.len > 0) self.console.appendLine(result);
                }
            }

            self.control.invalidate(.visual);
        }

        // ── popup-seam accept callback (static; recovers Repl via popup.ctx) ───────────────────────
        //
        // The CompletionPopup fires on_accept(ctx, chosen_string) when the user accepts a candidate.
        // We set popup.ctx = self (the Repl) so this static fn can recover it and call applyCompletion.

        fn popupOnAccept(ctx: ?*anyopaque, chosen: []const u8) void {
            const self: *Self = @ptrCast(@alignCast(ctx.?));
            self.applyCompletion(chosen);
            self.closePopup(); // an accept closes the popup: it leaves the layer
        }

        // ── vtable ───────────────────────────────────────────────────────────────────────────────────

        fn onKeystroke(c: *Control, ks: Keystroke) bool {
            const self: *Self = @fieldParentPtr("control", c);
            self.console.dropPreedit(); // any key ends the composition, even one the popup takes

            // ── popup seam: route keys to the popup while it is open ─────────────────────────────
            if (self.isPopupOpen()) {
                const p = self.popup.?.popup;
                if (ks == .chord and ks.chord.key == .escape) { // Esc: dismiss without accepting
                    self.closePopup();
                    return true; // consumed
                }
                // Route to the popup; if it accepts, the on_accept callback already applied the
                // completion and closed the popup.
                _ = p.onKeystroke(ks);
                self.control.invalidate(.visual);
                return true; // all keys consumed while popup is open
            }

            // Intercept Up/Down for history navigation (before Console sees them as scroll).
            switch (ks) {
                .text => {},
                .chord => |ch| switch (ch.key) {
                    .arrow_up => { // older history
                        self.histNavigate(1);
                        return true;
                    },
                    .arrow_down => { // newer history (or back to live)
                        self.histNavigate(-1);
                        return true;
                    },
                    .tab => { // completion (popup seam takes priority over suffix seam); Shift+Tab is not completion
                        if (ch.mods.shift) return false;
                        // ── popup seam ────────────────────────────────────────────────────────────────
                        if (self.on_candidates) |candidates_fn| {
                            if (self.popup != null) {
                                const candidates_opt = candidates_fn(&self.control, self.console.inputSlice(), self.control.ctx);
                                // The hook is caller code and may have re-entered and unwired the seam (c-abi.md
                                // §4a lets a callback re-enter its own tree): re-read the seam AFTER it, never
                                // trust the check made before the call (01M28T85G BUG 4).
                                const seam = self.popup orelse return true;
                                const p = seam.popup;
                                const layer = seam.layer;
                                if (candidates_opt) |candidates| {
                                    // Refuse (never silently truncate the semantic face) a candidate list
                                    // longer than CompletionPopup's own bounded a11y projection can hold:
                                    // c-abi.md's Invariants ("never a silent clamp") + §9b (ContextMenu's own
                                    // C-ABI construction path refusing an over-long item list) generalize to
                                    // this seam. The whole list is discarded -- exactly as if `on_candidates`
                                    // had returned nothing -- rather than shown with a silently face-truncated
                                    // a11y projection while the visual popup scrolls through all of it
                                    // (completion_popup.zig's `semFaceFits` doc).
                                    if (candidates.len > 0 and CompletionPopup.semFaceFits(candidates)) {
                                        // Update the candidates slice and show the popup.
                                        p.candidates = candidates;
                                        p.ctx = self;
                                        p.on_accept = popupOnAccept;
                                        p.show(); // resets selected + accepted
                                        _ = layer.push(&p.control, popupRect(self.control.rect, candidates, p.max_visible, self.control.last_ctx orelse core.layout.cell, layer.bounds), &self.control) catch {};
                                        self.control.invalidate(.visual);
                                        return true; // consumed
                                    }
                                }
                                return true; // Tab consumed by the popup seam even with no candidates (or an over-long list refused)
                            }
                        }
                        // ── suffix seam ───────────────────────────────────────────────────────────────
                        if (self.on_complete) |complete| {
                            if (complete(&self.control, self.console.inputSlice(), self.control.ctx)) |suffix| {
                                if (suffix.len > 0) {
                                    // Append the suffix at the end of the input, as much as fits whole scalars.
                                    self.console.appendInput(suffix);
                                    return true; // consumed — do not forward Tab to FocusRing
                                }
                            }
                        }
                        return false; // no completion → forward to FocusRing
                    },
                    else => {},
                },
            }
            // All other keys: delegate to the Console's handler.
            return self.console.control.keystroke(ks);
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *Self = @fieldParentPtr("control", c);
            // Wire the embedded Console's `.parent` to the LIVE `c` (01KZZ6HWJ): `childrenFn` returns
            // `&.{}` (the Console is "not a separate tree node"), so the generic child-wiring loop in
            // `Control.measure`/`arrange` (`for (children(self)) |k| k.parent = self`) never reaches it —
            // a `.visual` invalidate fired on `console.control` directly (Console's own `onKeystroke` handlers
            // for typing/backspace/caret-move, which do NOT also invalidate the outer Repl control) would
            // otherwise never bubble to `self.control.needs_render`, leaving win32.zig's owner-draw
            // `subtreeNeedsRender` walk blind to it (it can only descend via `children()`). Wiring it HERE
            // (not at `init`, which only holds a stack-temporary `self` before the caller's copy settles
            // at its final address) mirrors the base walk's own "wired during the walk" convention —
            // `c` is the caller's real, stable pointer to this control.
            self.console.control.parent = c;
            return self.console.control.measure(avail, ctx);
        }

        fn arrangeFn(c: *Control, final: Rect) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.console.control.arrange(final);
        }

        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *const Self = @fieldParentPtr("control", c);
            // Propagate focus state so the Console renders the caret correctly.
            @constCast(&self.console.control).focused = c.focused;
            self.console.control.renderAs(s, c.style); // the console is a part: the Repl's style reaches it
        }

        /// The embedded Console owns the input line, so the caret is its.
        fn caretFn(c: *const Control) Rect {
            const self: *const Self = @fieldParentPtr("control", c);
            return self.console.control.vtable.text_caret.?(&self.console.control);
        }

        /// The composition belongs to the embedded Console's input row, which draws it.
        fn preeditFn(c: *Control, txt: []const u8, cursor: ?core.PreeditCursor) void {
            const self: *Self = @fieldParentPtr("control", c);
            _ = self.console.control.setPreedit(txt, cursor);
            c.invalidate(.visual);
        }

        fn childrenFn(c: *Control) []const *Control {
            _ = c;
            return &.{}; // the Console is embedded — not a separate tree node
        }

        /// Pixel-paint vtable body (rendering Projection 2). The Repl adds only history/eval STATE, no
        /// pixels of its own — the embedded `Console` owns the ENTIRE visual (scrollback + input row +
        /// caret). So, exactly as `renderFn` delegates the cell render, this delegates the pixel paint to
        /// the Console's `paintFn`. The Console is NOT a tree child (`childrenFn` returns `&.{}`), so the
        /// dispatcher never reaches it directly; we thread the outer control's focus
        /// into the embedded Console's control at paint time (the "thread owner state into the
        /// child's own fields, never via a stored back-pointer" rule).
        /// No-op fallback when not engaged (CellAdapter owns the cell projection — the dual-mode invariant).
        fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
            const self: *const Self = @fieldParentPtr("control", c);
            if (!c.paintEngages(theme)) return; // cell-only theme: leave the CellAdapter fallback
            const console_ctrl = @constCast(&self.console.control);
            console_ctrl.focused = c.focused;
            self.console.control.paintAs(painter_opaque, rect, theme, c.style);
        }
    };
}

/// Default Repl: 64 scrollback lines × 256 bytes, 256-byte input, 50 history entries × 256 bytes.
pub const Repl = ReplTyped(64, 256, 256, 50, 256);

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

// Convenience type for most tests.
const TestRepl = ReplTyped(16, 64, 64, 8, 64);

test "Repl: acceptsText comes with text_caret, the embedded Console's" {
    var r = TestRepl.init();
    try testing.expect(r.control.acceptsText());
    r.console.prompt = "% ";
    _ = r.control.keystroke(Keystroke.char('x'));
    _ = r.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    r.control.arrange(.{ .x = 1, .y = 0, .w = 20, .h = 5 });
    const c = r.control.vtable.text_caret.?(&r.control);
    try testing.expectEqual(@as(u16, 4), c.x); // 1 + "% " + "x"
    try testing.expectEqual(@as(u16, 4), c.y);
}

test "Repl: init — empty scrollback, no history, no input" {
    var r = TestRepl.init();
    try testing.expectEqual(@as(usize, 0), r.lineCount());
    try testing.expectEqual(@as(usize, 0), r.histCount());
    try testing.expectEqualStrings("", r.console.inputSlice());
}

test "Repl: appendLine writes to scrollback" {
    var r = TestRepl.init();
    r.appendLine("hello");
    try testing.expectEqual(@as(usize, 1), r.lineCount());
}

test "Repl: submit echoes '<prompt><cmd>' and pushes history" {
    var r = TestRepl.init();
    r.console.prompt = "% ";
    // Type "ls" and press Enter
    _ = r.control.keystroke(Keystroke.char('l'));
    _ = r.control.keystroke(Keystroke.char('s'));
    _ = r.control.keystroke(Keystroke.key(.enter));
    // History has "ls"
    try testing.expectEqual(@as(usize, 1), r.histCount());
    try testing.expectEqualStrings("ls", r.histSlice(0).?);
    // Scrollback has "% ls"
    var found = false;
    for (0..r.lineCount()) |i| {
        if (std.mem.eql(u8, r.console.lineSlice(i).?, "% ls")) {
            found = true;
            break;
        }
    }
    try testing.expect(found);
    // Input cleared
    try testing.expectEqualStrings("", r.console.inputSlice());
}

test "Repl: out_sig notifies for a same-length second command; an identical repeat stays silent" {
    var r = TestRepl.init();
    var sig = Signal([]const u8).init("");
    r.bindOutput(&sig);
    var sub = Control{ .vtable = &@import("../reactivity/nop_control.zig").nop_vtable };
    try sig.subscribe(&sub, .visual);
    var count: u32 = 0;
    const Counter = struct {
        fn on(c: *Control) void {
            const n: *u32 = @ptrCast(@alignCast(c.ctx.?));
            n.* += 1;
        }
    };
    sub.ctx = &count;
    sub.on_invalidate = Counter.on;
    for ("ls") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    for ("cd") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqualStrings("cd", sig.get());
    for ("cd") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(u32, 2), count); // value carrier: identical repeat does not notify
}

test "Repl: on_eval result is appended to scrollback" {
    const Ctx = struct { called: bool = false };
    var ctx_val = Ctx{};
    const evalFn = struct {
        fn f(ctrl: *Control, cmd: []const u8, ctx: ?*anyopaque) ?[]const u8 {
            _ = ctrl;
            _ = cmd;
            const p: *Ctx = @ptrCast(@alignCast(ctx.?));
            p.called = true;
            return "42";
        }
    }.f;

    var r = TestRepl.init();
    r.control.ctx = &ctx_val;
    r.on_eval = evalFn;
    _ = r.control.keystroke(Keystroke.char('x'));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expect(ctx_val.called);
    // "42" should be in the scrollback
    var found = false;
    for (0..r.lineCount()) |i| {
        if (std.mem.eql(u8, r.console.lineSlice(i).?, "42")) {
            found = true;
            break;
        }
    }
    try testing.expect(found);
}

test "Repl: history Up recalls previous commands" {
    var r = TestRepl.init();
    // Submit "aaa" then "bbb"
    inline for ("aaa") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    inline for ("bbb") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(usize, 2), r.histCount());
    // Up once → newest = "bbb"
    _ = r.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqualStrings("bbb", r.console.inputSlice());
    // Up again → older = "aaa"
    _ = r.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqualStrings("aaa", r.console.inputSlice());
}

test "Repl: history Down returns to live buffer" {
    var r = TestRepl.init();
    inline for ("cmd") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    // Type new input
    inline for ("new") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    // Up → recall "cmd" (live "new" is saved)
    _ = r.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqualStrings("cmd", r.console.inputSlice());
    // Down → restore "new"
    _ = r.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqualStrings("new", r.console.inputSlice());
}

test "Repl: history ring wraps — oldest overwritten" {
    // hist_cap = 3 for this test
    var r = ReplTyped(8, 32, 32, 3, 32).init();
    inline for (.{ "a", "b", "c", "d" }) |cmd| {
        for (cmd) |ch| _ = r.control.keystroke(Keystroke.char(ch));
        _ = r.control.keystroke(Keystroke.key(.enter));
    }
    try testing.expectEqual(@as(usize, 3), r.histCount());
    try testing.expectEqualStrings("b", r.histSlice(0).?); // oldest surviving
    try testing.expectEqualStrings("d", r.histSlice(2).?); // newest
}

test "Repl: Tab completion appends suffix" {
    const completeFn = struct {
        fn f(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const u8 {
            if (std.mem.startsWith(u8, "hello", prefix)) return "hello"[prefix.len..];
            return null;
        }
    }.f;
    var r = TestRepl.init();
    r.on_complete = completeFn;
    _ = r.control.keystroke(Keystroke.char('h'));
    _ = r.control.keystroke(Keystroke.char('e'));
    // Tab → should complete to "hello"
    _ = r.control.keystroke(Keystroke.key(.tab));
    try testing.expectEqualStrings("hello", r.console.inputSlice());
}

test "Repl: Tab with no completion returns false (forward to FocusRing)" {
    var r = TestRepl.init();
    // No on_complete set → Tab is not consumed
    try testing.expect(!r.control.keystroke(Keystroke.key(.tab)));
}

test "Repl: Escape not consumed (passes to FocusRing)" {
    var r = TestRepl.init();
    try testing.expect(!r.control.keystroke(Keystroke.key(.escape)));
}

test "Repl: render delegates to Console (ascii7 mode)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var r = TestRepl.init();
    r.console.prompt = "> ";
    r.appendLine("output");
    _ = r.control.keystroke(Keystroke.char('x'));

    _ = r.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    r.control.focused = true;
    r.control.render(&s);

    // Scrollback: "output" at row 0
    try testing.expectEqualStrings("o", s.at(0, 0).glyph());
    // Input row (row 4): "> x"
    try testing.expectEqualStrings(">", s.at(0, 4).glyph());
    try testing.expectEqualStrings(" ", s.at(1, 4).glyph());
    try testing.expectEqualStrings("x", s.at(2, 4).glyph());
}

test "Repl: a `.visual` invalidate fired directly on the embedded Console bubbles to the outer control" {
    // The children()-hiding-composite gap: Console has no Signal bindings of its own today (every
    // existing mutation site routes through a Repl wrapper method that ALSO invalidates the outer
    // control), so this simulates what a live Signal bound directly to the embedded child would do —
    // the exact "background Signal update" shape the tracker task names. `measure` must run first to
    // wire `console.control.parent` (see measureFn); a keystroke-driven mutation (below) also proves
    // the same bubbling for Console's own `onKeystroke` handlers, which do NOT separately invalidate `self.control`.
    var r = TestRepl.init();
    _ = r.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell); // wires console.control.parent
    r.control.needs_render = false;
    r.console.control.needs_render = false;

    r.console.control.invalidate(.visual); // simulated child-local Signal dirt, NOT via a Repl method
    try testing.expect(r.console.control.needs_render);
    try testing.expect(r.control.needs_render); // bubbled up the newly-wired parent spine
}

test "Repl: typing a character (no Enter) marks the outer control dirty" {
    // Console's `inputInsert` (driven by Repl's onKeystroke delegation for an ordinary printable key) invalidates
    // ONLY `console.control` — Repl's onKeystroke delegates directly with no wrapping `self.control.invalidate`.
    // Before the parent-spine fix this left the outer Repl's `needs_render` false until Enter (or another
    // Repl-wrapped mutation) happened to dirty the root — the "typed input invisible until Enter" shape.
    var r = TestRepl.init();
    _ = r.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    r.control.needs_render = false;
    r.console.control.needs_render = false;

    _ = r.control.keystroke(Keystroke.char('x')); // ordinary char, not Up/Down/Tab
    try testing.expect(r.console.control.needs_render);
    try testing.expect(r.control.needs_render); // now visible to win32.zig's subtreeNeedsRender(root)
}

test "Repl: role = .region, focusable, no native widget" {
    const r = TestRepl.init();
    try testing.expectEqual(core.Role.region, r.control.role);
    try testing.expect(r.control.takesKeys());
    try testing.expect(r.control.nativeWidget() == null);
}

test "Repl: empty command not pushed to history" {
    var r = TestRepl.init();
    _ = r.control.keystroke(Keystroke.key(.enter)); // Enter with empty input
    try testing.expectEqual(@as(usize, 0), r.histCount());
}

test "Repl: Backspace in input works through delegation" {
    var r = TestRepl.init();
    _ = r.control.keystroke(Keystroke.char('A'));
    _ = r.control.keystroke(Keystroke.char('B'));
    _ = r.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqualStrings("A", r.console.inputSlice());
}

// ── CompletionPopup seam tests ────────────────────────────────────────────────────────────────────
//
// These tests exercise the popup-seam wiring: Tab fires on_candidates, shows the CompletionPopup
// in an OverlayLayer, keys navigate and accept the popup, and the accepted candidate replaces the
// Repl's input via applyCompletion.

// Fixed candidate list stable for the lifetime of the test (satisfies the caller-owned contract).
const popup_test_candidates = [_][]const u8{ "alpha", "beta", "gamma" };

fn candidatesFn(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const []const u8 {
    _ = prefix;
    return &popup_test_candidates;
}

fn noCandidatesFn(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const []const u8 {
    _ = prefix;
    return null; // no candidates for this prefix
}

test "Repl popup seam: applyCompletion replaces the input buffer" {
    var r = TestRepl.init();
    inline for ("he") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    try testing.expectEqualStrings("he", r.console.inputSlice());
    r.applyCompletion("hello");
    try testing.expectEqualStrings("hello", r.console.inputSlice());
    try testing.expectEqual(@as(usize, 5), r.console.ed.caret); // caret at end
}

test "Repl popup seam: applyCompletion clamps to input_cap" {
    var r = ReplTyped(4, 16, 4, 2, 16).init(); // input_cap = 4
    r.applyCompletion("toolong");
    try testing.expectEqualStrings("tool", r.console.inputSlice()); // clamped to 4
}

test "Repl popup seam: isPopupOpen — false with no popup wired" {
    var r = TestRepl.init();
    try testing.expect(!r.isPopupOpen());
}

test "Repl popup seam: Tab opens popup when all seam fields are wired" {
    var r = TestRepl.init();
    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};

    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = candidatesFn;

    // Arrange the Repl so it has a rect (the popup anchors relative to it).
    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });

    // Tab should open the popup and push it into the layer.
    const consumed = r.control.keystroke(Keystroke.key(.tab));
    try testing.expect(consumed); // Tab consumed by popup seam
    try testing.expect(r.isPopupOpen()); // popup is now open
    try testing.expectEqual(@as(usize, 1), layer.count); // pushed onto the layer
}

test "Repl popup seam: Tab with no candidates does not open popup" {
    var r = TestRepl.init();
    var popup = CompletionPopup.init(&.{});
    var layer = OverlayLayer{};

    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = noCandidatesFn; // returns null

    _ = r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });
    _ = r.control.keystroke(Keystroke.key(.tab)); // Tab: candidates = null → no show
    try testing.expect(!r.isPopupOpen());
    try testing.expectEqual(@as(usize, 0), layer.count);
}

// A candidate list one past CompletionPopup.MAX_SEM_ITEMS — static storage (the popup borrows
// candidates as caller-owned, so this must outlive the callback, like `popup_test_candidates` above).
// The count is what this test exercises, not the content, so every slot is the same literal.
const too_many_candidates: [completion_popup_mod.MAX_SEM_ITEMS + 1][]const u8 = @splat("c");

fn tooManyCandidatesFn(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const []const u8 {
    _ = prefix;
    return &too_many_candidates;
}

test "Repl popup seam: an over-long candidate list is refused whole -- never a silently face-truncated popup" {
    var r = TestRepl.init();
    var popup = CompletionPopup.init(&.{});
    var layer = OverlayLayer{};

    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = tooManyCandidatesFn; // returns MAX_SEM_ITEMS + 1 candidates

    _ = r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });
    // Tab: an over-long list is discarded whole (never-clamp-silently), exactly as if `on_candidates`
    // had returned null — the popup never opens, and `popup.candidates` is untouched (still empty).
    _ = r.control.keystroke(Keystroke.key(.tab));
    try testing.expect(!r.isPopupOpen());
    try testing.expectEqual(@as(usize, 0), layer.count);
    try testing.expectEqual(@as(usize, 0), popup.candidates.len);
}

test "Repl popup seam: keys routed to popup while open; Enter accepts + replaces input" {
    var r = TestRepl.init();
    // Pre-fill input with "al" so the prefix makes semantic sense.
    inline for ("al") |ch| _ = r.control.keystroke(Keystroke.char(ch));

    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = candidatesFn;

    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });

    // Open the popup via Tab.
    _ = r.control.keystroke(Keystroke.key(.tab));
    try testing.expect(r.isPopupOpen());
    try testing.expectEqual(@as(usize, 0), popup.selected); // "alpha" is first

    // Down-arrow: move to "beta" (index 1).
    _ = r.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(usize, 1), popup.selected);

    // Enter: accept "beta" — input becomes "beta", popup closes, removed from layer.
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expect(!r.isPopupOpen());
    try testing.expectEqual(@as(usize, 0), layer.count); // removed from overlay
    try testing.expectEqualStrings("beta", r.console.inputSlice());
}

test "Repl popup seam: Esc closes popup without changing input" {
    var r = TestRepl.init();
    inline for ("ga") |ch| _ = r.control.keystroke(Keystroke.char(ch));

    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = candidatesFn;

    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });

    _ = r.control.keystroke(Keystroke.key(.tab)); // open
    try testing.expect(r.isPopupOpen());

    _ = r.control.keystroke(Keystroke.key(.escape)); // Esc: dismiss without accepting
    try testing.expect(!r.isPopupOpen());
    try testing.expectEqual(@as(usize, 0), layer.count);
    try testing.expectEqualStrings("ga", r.console.inputSlice()); // input unchanged
}

test "Repl popup seam: suffix seam still works when popup fields are not wired" {
    const completeFn = struct {
        fn f(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const u8 {
            if (std.mem.startsWith(u8, "world", prefix)) return "world"[prefix.len..];
            return null;
        }
    }.f;
    var r = TestRepl.init();
    r.on_complete = completeFn;
    // popup/on_candidates are null → suffix seam fires
    inline for ("wo") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.tab));
    try testing.expectEqualStrings("world", r.console.inputSlice());
}

test "Repl popup seam: closePopup dismisses an open popup" {
    var r = TestRepl.init();
    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = candidatesFn;

    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });

    _ = r.control.keystroke(Keystroke.key(.tab)); // open
    try testing.expect(r.isPopupOpen());

    r.closePopup(); // explicit close (e.g. outside-click handler)
    try testing.expect(!r.isPopupOpen());
    try testing.expectEqual(@as(usize, 0), layer.count);
}

test "Repl popup seam: a null seam declines Tab; a wired one consumes it" {
    var r = TestRepl.init();
    r.on_candidates = unwiringCandidatesFn;
    try testing.expect(!r.control.keystroke(Keystroke.key(.tab))); // no seam, no suffix hook: Tab goes on to the FocusRing
    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = candidatesFn;
    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });
    try testing.expect(r.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(r.isPopupOpen());
}

test "Repl popup seam: closePopup is a no-op when no popup is wired" {
    var r = TestRepl.init();
    r.closePopup(); // should not crash
}

test "Repl popup seam: popup seam takes priority over suffix seam on Tab" {
    const completeFn = struct {
        fn f(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const u8 {
            _ = prefix;
            return "suffix_result"; // would fire if popup seam is off
        }
    }.f;
    var r = TestRepl.init();
    r.on_complete = completeFn; // suffix seam set
    r.on_candidates = candidatesFn; // popup seam ALSO set → wins
    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    r.popup = .{ .popup = &popup, .layer = &layer };

    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });

    _ = r.control.keystroke(Keystroke.key(.tab));
    // Popup opened (popup seam won).
    try testing.expect(r.isPopupOpen());
    // The input was NOT changed by the suffix seam.
    try testing.expectEqualStrings("", r.console.inputSlice());
}

// 01M28T85G BUG 4: the popup seam was checked BEFORE `on_candidates` ran and force-unwrapped
// AFTER — but the hook is caller code and may unwire the seam re-entrantly (c-abi.md §4a lets a callback
// re-enter its own tree). The Tab must re-read the seam after the hook, never trust the pre-call check.
fn unwiringCandidatesFn(c: *Control, _: []const u8, _: ?*anyopaque) ?[]const []const u8 {
    const self: *TestRepl = @fieldParentPtr("control", c);
    self.popup = null; // what `prism_repl_on_candidates(repl, NULL)` does from inside the callback
    return &popup_test_candidates;
}

test "Repl popup seam: an on_candidates hook that unwires the seam re-entrantly does not crash the Tab [crash-red]" {
    var r = TestRepl.init();
    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = unwiringCandidatesFn;
    _ = r.control.measure(.{ .w = 40, .h = 8 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 8 });
    try testing.expect(r.control.keystroke(Keystroke.key(.tab))); // consumed; the unwired seam shows nothing
    try testing.expectEqual(@as(usize, 0), layer.count);
    try testing.expect(!r.isPopupOpen());
}

// ── out_sig tests ─────────────────────────────────────────────────────────────────────────────────

test "Repl: out_sig fires on submit with the submitted command" {
    var sig = Signal([]const u8).init("");
    var r = TestRepl.init();
    r.bindOutput(&sig);

    // Type "hello" and press Enter
    inline for ("hello") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));

    try testing.expectEqualStrings("hello", sig.get());
}

test "Repl: out_sig updates to each successive command" {
    var sig = Signal([]const u8).init("");
    var r = TestRepl.init();
    r.bindOutput(&sig);

    inline for ("first") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqualStrings("first", sig.get());

    inline for ("second") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqualStrings("second", sig.get());
}

test "Repl: out_sig not set — no crash on submit" {
    var r = TestRepl.init(); // out_sig = null
    inline for ("cmd") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter)); // must not panic
    try testing.expectEqual(@as(usize, 1), r.histCount());
}

test "Repl: an empty-command submit leaves out_sig untouched and is not pushed to history" {
    // pushHistory skips an empty command and `line.len == 0` makes no signal update, so out_sig keeps its value.
    var sig = Signal([]const u8).init("sentinel");
    var r = TestRepl.init();
    r.bindOutput(&sig);
    _ = r.control.keystroke(Keystroke.key(.enter)); // Enter with empty input
    // Signal unchanged — no notification for empty submit.
    try testing.expectEqual(@as(usize, 0), r.histCount());
    try testing.expectEqualStrings("sentinel", sig.get());
}

test "Repl: out_sig clamped to hist_line_cap on overflow" {
    // Use a tiny Repl: hist_line_cap = 4, so "toolong" → "tool" in the buffer.
    var sig = Signal([]const u8).init("");
    var r = ReplTyped(4, 16, 16, 2, 4).init(); // hist_line_cap = 4
    r.bindOutput(&sig);
    // Type 7 chars ("abcdefg") but only 4 fit in hist_line_cap.
    inline for ("abcdefg") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    // Signal carries the first 4 bytes (clamped).
    try testing.expectEqualStrings("abcd", sig.get());
}

// ── S5: native pixel paint — Repl (delegates its paint to the embedded Console) ──────────────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const paletteIndex = pixel_surface.paletteIndex;

test "Repl native paint: a sunken frame + the input line is legible in native mode" {
    var r = TestRepl.init();
    r.appendLine("previous output");
    inline for ("ls") |ch| _ = r.control.keystroke(Keystroke.char(ch)); // input buffer "ls"
    r.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 48 };
    r.control.focused = true;

    var ps = try PixelSurface.init(testing.allocator, 120, 48);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 48 });
    r.control.paint(&painter, r.control.rect, &pxt.native_theme);

    // Sunken frame shadow top-left (Console drew it — Repl delegated).
    const lit = pxt.rgbaOf(.cyan, false);
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0));

    // The input buffer text ("ls", fg green) is visible in the bottom input-row band — the whole point:
    // a text-heavy shell is no longer a blank hole in native mode.
    const fg = pxt.rgbaOf(.green, false);
    const pad: u32 = 6;
    const lh: u32 = 8;
    const total_rows: u32 = (48 - 2 * pad) / lh; // = 4
    const input_ty = pad + (total_rows - 1) * lh;
    var found = false;
    var x: u32 = pad;
    while (x < 120 - pad) : (x += 1) {
        var y: u32 = input_ty;
        while (y < input_ty + lh) : (y += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break;
            }
        }
        if (found) break;
    }
    try testing.expect(found); // the input line paints legibly
}

test "Repl native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var r = TestRepl.init();
    r.appendLine("data");
    r.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 48 };
    try testing.expect(!r.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 120, 48);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 48 });
    r.control.paint(&painter, r.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Repl native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var r = TestRepl.init();
    r.console.prompt = "> ";
    r.appendLine("output");
    _ = r.control.keystroke(Keystroke.char('x'));
    _ = r.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    r.control.focused = true;
    r.control.render(&s);
    // Same expectations as the pre-paint "render delegates to Console" test.
    try testing.expectEqualStrings("o", s.at(0, 0).glyph());
    try testing.expectEqualStrings(">", s.at(0, 4).glyph());
    try testing.expectEqualStrings("x", s.at(2, 4).glyph());
}

test "Repl native scroll: the painted scrollback window follows the Console's scroll offset" {
    var r = TestRepl.init();
    var buf: [8]u8 = undefined;
    for (0..10) |i| {
        const sl = std.mem.print(&buf, "line{d}", .{i}) catch unreachable;
        r.appendLine(sl);
    }
    const W: u32 = 120;
    const H: u32 = 48; // pad=6, lh=8 → inner.h=36 → total_rows=4 → sb_rows=3
    r.control.rect = .{ .x = 0, .y = 0, .w = @intCast(W), .h = @intCast(H) };
    r.console.scrollUp(2); // scroll_up = 2 → top visible line index = 10 - 2 - 3 = 5

    var ps = try PixelSurface.init(testing.allocator, W, H);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = W, .h = H });
    r.control.paint(&painter, r.control.rect, &pxt.native_theme);

    var ref = try PixelSurface.init(testing.allocator, W, H);
    defer ref.deinit(testing.allocator);
    const pad: u32 = 6;
    const lh: u32 = 8;
    ref.drawTextPixel(pad, pad, W, H, r.console.lineSlice(5).?, pxt.rgbaOf(.green, false), pxt.rgbaOf(.black, true));
    try testing.expectEqualStrings("line5", r.console.lineSlice(5).?);

    var y: u32 = pad;
    while (y < pad + lh) : (y += 1) {
        var x: u32 = pad;
        while (x < W - pad) : (x += 1) {
            try testing.expectEqual(ref.get(x, y), ps.get(x, y));
        }
    }
}

// Guards the `mods.shift` check in the Tab arm: without it Shift+Tab completes like Tab.
test "Repl: Shift+Tab is not completion" {
    const completeFn = struct {
        fn f(_: *Control, prefix: []const u8, _: ?*anyopaque) ?[]const u8 {
            if (std.mem.startsWith(u8, "hello", prefix)) return "hello"[prefix.len..];
            return null;
        }
    }.f;
    var r = TestRepl.init();
    try testing.expect(r.control.on_keystroke != null);
    r.on_complete = completeFn;
    _ = r.control.keystroke(Keystroke.char('h'));
    try testing.expect(!r.control.keystroke(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expectEqualStrings("h", r.console.inputSlice());
    try testing.expect(r.control.keystroke(Keystroke.key(.tab)));
    try testing.expectEqualStrings("hello", r.console.inputSlice());
}

test "Repl: empty prompt + empty Enter after the ring wrapped echoes an empty line" {
    var r = ReplTyped(3, 16, 16, 4, 16).init();
    r.console.prompt = "";
    r.appendLine("A");
    r.appendLine("B");
    r.appendLine("C");
    try testing.expect(r.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(usize, 3), r.lineCount());
    try testing.expectEqualStrings("", r.console.lineSlice(2).?);
    try testing.expectEqualStrings("B", r.console.lineSlice(0).?);
}

test "Repl: an empty submit while browsing history ends browsing (Up gives the newest again)" {
    var r = TestRepl.init();
    for ("one") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    for ("two") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    _ = r.control.keystroke(Keystroke.key(.enter));
    _ = r.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqualStrings("two", r.console.inputSlice());
    for (0..3) |_| _ = r.control.keystroke(Keystroke.key(.backspace));
    _ = r.control.keystroke(Keystroke.key(.enter)); // empty submit
    _ = r.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqualStrings("two", r.console.inputSlice());
}

test "Repl: applyCompletion and the suffix seam never cut a scalar at input_cap" {
    const R = ReplTyped(4, 16, 4, 2, 8);
    var r = R.init();
    r.applyCompletion("ab\u{20AC}"); // 5 bytes into 4: the euro does not fit
    try testing.expectEqualStrings("ab", r.console.inputSlice());
    try testing.expectEqual(@as(usize, 2), r.console.ed.caret);
    const completeFn = struct {
        fn f(_: *Control, _: []const u8, _: ?*anyopaque) ?[]const u8 {
            return "\u{20AC}\u{20AC}";
        }
    }.f;
    var q = R.init();
    q.on_complete = completeFn;
    _ = q.control.keystroke(Keystroke.char('x'));
    _ = q.control.keystroke(Keystroke.char('y'));
    try testing.expect(q.control.keystroke(Keystroke.key(.tab)));
    try testing.expectEqualStrings("xy", q.console.inputSlice()); // 2 bytes left: no euro fits whole
    try testing.expectEqual(@as(usize, 2), q.console.ed.caret);
}

test "Repl: a history entry and the out_sig copy are cut at a scalar" {
    const R = ReplTyped(4, 16, 8, 2, 4);
    var r = R.init();
    var sig = Signal([]const u8).init("");
    r.bindOutput(&sig);
    for ([_]u21{ 'a', 'b', 0x20AC }) |cp| _ = r.control.keystroke(Keystroke.char(cp));
    _ = r.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqualStrings("ab", r.histSlice(0).?);
    try testing.expectEqualStrings("ab", sig.get());
}

test "Repl: setPrompt invalidates" {
    var r = TestRepl.init();
    r.control.needs_render = false;
    r.setPrompt("$ ");
    try testing.expect(r.control.needs_render);
}

test "Repl popup seam: under a native pixel look the popup rect is in pixels and every candidate row paints (01M970B8R)" {
    var r = TestRepl.init();
    var popup = CompletionPopup.init(&popup_test_candidates);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 300, .h = 200 };
    r.popup = .{ .popup = &popup, .layer = &layer };
    r.on_candidates = candidatesFn;
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    _ = r.control.measure(.{ .w = 200, .h = 60 }, ctx);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 60 });
    try testing.expect(r.control.keystroke(Keystroke.key(.tab)));
    try testing.expectEqual(@as(usize, 1), layer.count);
    const rect = layer.entries[0].rect;
    const inset = ctx.boxInset();
    try testing.expect(rect.w >= ctx.textWidth("gamma") + 2 * inset);
    try testing.expectEqual(3 * ctx.line_height + 2 * inset, rect.h);

    const theme = core.Theme{ .bg = .black, .fg = .green, .accent = .yellow, .danger = .red, .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red, .pixel = pm };
    var ps = try PixelSurface.init(testing.allocator, 300, 200);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 300, .h = 200 });
    popup.control.rect = rect;
    popup.control.paint(&painter, rect, &theme);
    const ink = pixel_surface.default_palette[pixel_surface.paletteIndex(.green, false)];
    // The third candidate ("gamma") sits in the last row band; its fg ink must be there, inside the rect.
    const y0: u16 = rect.y + inset + 2 * ctx.line_height;
    var found = false;
    var y: u16 = y0;
    while (y < y0 + ctx.line_height) : (y += 1) {
        var x: u16 = rect.x;
        while (x < rect.x + rect.w) : (x += 1) {
            if (ps.get(x, y) == ink) found = true;
        }
    }
    try testing.expect(found);
}

test "Repl: a composition reaches the embedded Console's input row, is drawn there, and a key clears it" {
    var r = TestRepl.init();
    r.console.prompt = "% ";
    r.control.focused = true;
    _ = r.control.measure(.{ .w = 20, .h = 3 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 3 });
    try testing.expect(r.control.setPreedit("に", null));
    try testing.expect(r.console.preedit.active());
    var s = try core.Surface.init(testing.allocator, 20, 3);
    defer s.deinit(testing.allocator);
    r.control.render(&s);
    try testing.expectEqualStrings("に", s.at(2, 2).glyph());
    try testing.expect(s.at(2, 2).underline);
    try testing.expectEqualStrings("", r.console.inputSlice());
    _ = r.control.keystroke(Keystroke.key(.arrow_up)); // history navigation the Console never sees
    try testing.expect(!r.console.preedit.active());
}

fn docOf(r: anytype, buf: *[256]u8) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    try r.control.vtable.semanticText.?(&r.control, &w);
    return w.buffered();
}

test "Repl: the document is the scrollback then the prompt and the typed input, with the caret and selection at the input cursor" {
    var r = Repl.init();
    r.console.prompt = "% ";
    r.console.appendLine("ok");
    r.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 5 };
    r.console.control.rect = r.control.rect;
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("ok\n% ", try docOf(&r, &buf)); // an empty input: the prompt row
    var sc = r.control.vtable.semanticCaret.?(&r.control);
    try testing.expectEqual(@as(usize, 5), sc.caret);
    for ("hey") |ch| _ = r.control.keystroke(Keystroke.char(ch));
    try testing.expectEqualStrings("ok\n% hey", try docOf(&r, &buf)); // what a reader follows as it is typed
    sc = r.control.vtable.semanticCaret.?(&r.control);
    try testing.expectEqual(@as(usize, 8), sc.caret);
    try testing.expectEqual(sc.caret, sc.anchor);
    _ = r.control.keystroke(Keystroke.key(.arrow_left));
    _ = r.control.keystroke(Keystroke.key(.arrow_left));
    sc = r.control.vtable.semanticCaret.?(&r.control);
    try testing.expectEqual(@as(usize, 6), sc.caret); // between "h" and "e"
    r.console.ed.caret = 0; // a selection over "h" (the field has no shifted key; a host or a click sets it)
    r.console.ed.anchor = 1;
    sc = r.control.vtable.semanticCaret.?(&r.control);
    try testing.expectEqual(@as(usize, 5), sc.caret);
    try testing.expectEqual(@as(usize, 6), sc.anchor);
    // an open partial line is a row of its own before the input row
    r.console.append("par");
    try testing.expectEqualStrings("ok\npar\n% hey", try docOf(&r, &buf));
    sc = r.control.vtable.semanticCaret.?(&r.control);
    try testing.expectEqual(@as(usize, 9), sc.caret); // the selection is still "h": caret before it, anchor after
    try testing.expectEqual(@as(usize, 10), sc.anchor);
    // the scrollback lines drawn are the one committed line; the input row is the bottom row of the control, the partial line is not drawn
    try testing.expectEqual(@as(usize, 1), sc.view_rows.?);
    try testing.expectEqual(@as(usize, 4), sc.tail_row.?);
    try testing.expect(sc.live);
    var up = Repl.init();
    up.console.appendLine("a");
    up.console.appendLine("b");
    up.console.control.rect = r.control.rect;
    up.control.rect = r.control.rect;
    up.console.scrollUp(1);
    const usc = up.control.vtable.semanticCaret.?(&up.control);
    try testing.expectEqual(@as(usize, 1), usc.view_rows.?); // "a" only: "b" is below the view
    try testing.expectEqual(@as(usize, 4), usc.tail_row.?); // the input row is still drawn on the bottom row
}

test "Repl: semanticScroll scrolls the scrollback, and the input row's offset is the bottom" {
    var r = Repl.init();
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f" }) |l| r.console.appendLine(l);
    r.console.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 3 }; // two scrollback rows and the input row
    r.control.rect = r.console.control.rect;
    r.control.vtable.semanticScroll.?(&r.control, 0, true);
    try testing.expectEqual(@as(usize, 0), r.control.vtable.semanticCaret.?(&r.control).view);
    r.control.vtable.semanticScroll.?(&r.control, 4, true); // "c" first
    try testing.expectEqual(@as(usize, 4), r.control.vtable.semanticCaret.?(&r.control).view);
    r.control.vtable.semanticScroll.?(&r.control, 1000, true); // the input row
    try testing.expectEqual(@as(usize, 0), r.console.scroll_up);
    try testing.expectEqual(@as(usize, 8), r.control.vtable.semanticCaret.?(&r.control).view); // "e" "f"
}
