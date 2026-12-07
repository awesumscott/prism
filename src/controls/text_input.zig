//! `TextInput` — a single-line editable text field (the WPF TextBox / win32 EDIT / GTK Entry equivalent).
//!
//! **Buffer model**: owns a fixed-capacity inline byte buffer (`buf: [cap]u8` where `cap` is the comptime
//! parameter, default 256 via the `TextInput` alias). No heap allocation — the control is self-contained
//! and stack-placeable. A caller that needs a different capacity uses `TextInputTyped(N)` directly.
//! The buffer stores raw UTF-8; edits maintain byte alignment at the caret.
//!
//! **Reactivity**: `on_change` callback (the same model as `Checkbox`). `TextInput` is an *output* source
//! (user types → data flows out), so a pull-side inbound `Signal` would be backwards. An outbound
//! `Signal([]const u8)` write-through is supported via `bindOutput`: every edit calls `sig.set(text)`,
//! so any control bound to that signal auto-invalidates. Both hooks may coexist.
//!
//! **Semantic face**: `role = .field`, focusable (`on_keystroke` set), renders text + a visible "|" caret when
//! focused. Consumes `s.theme` for colors (fg unfocused / accent focused). Maps to `WidgetKind.edit`.
//!
//! **Key bindings**: printable Unicode scalars insert at caret (UTF-8 encoded); Backspace
//! deletes one scalar left; Left / Right move caret; Home / End jump to bounds. The same keys with
//! Shift extend the selection. Ctrl+X cuts, Ctrl+C copies, Ctrl+V pastes (exactly Ctrl) from the in-toolkit clipboard slot.
//! Enter, Tab, Escape are NOT consumed so a FocusRing can act on them.
//!
//! **Selection model**: `sel_anchor` is set to the caret byte position when a shift-navigation key is
//! pressed; subsequent shift-navigation extends from the anchor. Plain navigation collapses the selection.
//! Selection is rendered with swapped fg/bg (inverse highlight) on the selected cells. Typing or
//! Backspace with an active selection replaces / deletes the selected range.
//!
//! **Clipboard**: a static per-type buffer (`clipboard_buf` / `clipboard_len`). Shared across all
//! instances of the same `TextInputTyped(N)` in the process — a single in-toolkit slot, no OS clipboard
//! integration at this layer. Cut / Copy write to it; Paste reads from it. The OS clipboard is a separate,
//! host-level service an app calls (`prism.clipboard.setText`, `core/clipboard.zig`); this slot does not use it.
//!
//! **Caret render**: mid-text caret is rendered by walking grapheme clusters to find the caret column,
//! emitting "|" there, and rendering the remainder of the text shifted right by one column.
//!
//! **Mask mode** (`mask = true`): a secret field (a passphrase). Every display face shows one `*` per
//! grapheme cluster instead of the real glyphs — the cell render, the pixel paint, AND the semantic
//! `widget()` projection (a masked field must not leak its secret into a published projection either).
//! Editing semantics are unchanged (the buffer holds the real text; `slice()` still returns it — the
//! CALLER is trusted, the screen/projection is not). Caret and selection render over the stars.
//! The win32 native EDIT is the one exception: `widget()` carries the real text in `NativeWidget.native_text` (`password`
//! set, `text` stays the stars) so the EDIT is realized with ES_PASSWORD, draws the mask itself and reads typing back.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const text_mod = @import("../text/text.zig");
const unicode = @import("../text/unicode.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// A single-line editable text field with an inline fixed-capacity UTF-8 buffer.
/// Use the `TextInput` alias for the common 256-byte case.
pub fn TextInputTyped(comptime cap: usize) type {
    return struct {
        const Self = @This();

        control: Control,
        /// Inline byte buffer. Always valid UTF-8 at character boundaries.
        buf: [cap]u8 = undefined,
        /// Number of valid bytes currently in `buf`.
        len: usize = 0,
        /// Caret byte position (0 ≤ caret ≤ len). Always at a UTF-8 sequence boundary.
        caret: usize = 0,
        /// Selection anchor byte position. Non-null while a selection is active.
        /// The selected range is `[min(sel_anchor, caret), max(sel_anchor, caret))`.
        /// Null means no selection.
        sel_anchor: ?usize = null,
        /// Per-instance foreground override; `.default` ⇒ use `s.theme.color(.fg)`.
        fg: Color = .default,
        /// Optional callback fired on every edit. Receives the current text slice.
        on_change: ?*const fn (*Control, text: []const u8, ctx: ?*anyopaque) void = null,
        /// Optional submit hook (the prompt-line contract, 01KZYVNDZ): in SINGLE-LINE mode Enter
        /// fires this with the current text and is CONSUMED (without it Enter passes through to the
        /// host, the historical behavior — unchanged when unset, and unchanged in multiline mode,
        /// where Enter keeps inserting '\n'). The handler typically acts on the text then calls
        /// `setText("")` to clear the prompt. The win32 native face honors the same hook: the
        /// message pump intercepts VK_RETURN on a focused `.edit` HWND, reads the native text back
        /// into the model (`Control.set_text`), and fires this — see `pumpUntilClosed`.
        on_submit: ?*const fn (*Control, text: []const u8, ctx: ?*anyopaque) void = null,
        /// Optional outbound signal. Every edit calls `out_sig.set(current_text)`.
        out_sig: ?*Signal([]const u8) = null,
        /// The content last delivered to `out_sig` (01M1T5HZV item 1, BUG mirroring cabi.zig's BUG-1):
        /// `self.buf` is mutated IN PLACE by the editing primitives (insertAt/deleteLeft/…) BEFORE
        /// `notifyChange` ever runs, so by the time `notifyChange` calls `out_sig.set(self.slice())`,
        /// `sig.value` (once it aliases `self.buf`, which it does from the first successful set on)
        /// would have `Signal.set`'s own `contentEql` compare `self.buf` against itself -- a
        /// same-length edit that changes CONTENT (e.g. replacing a one-char selection with a
        /// different char) always reads as "unchanged" and never notifies. Unlike TextArea's `sig_buf`
        /// (built from a SEPARATE source, `self.lines[]`, so the old bytes are still readable just
        /// ahead of the overwrite), TextInput's edit primitives destroy the old content before
        /// `notifyChange` gets a look -- so instead this is a dedicated shadow copy, populated ONLY by
        /// this write-through path, that the edit primitives never touch; the comparison against it is
        /// sound regardless of what `out_sig.value` aliases.
        out_prev: [cap]u8 = undefined,
        out_prev_len: usize = 0,
        /// Multi-line mode. When false (default), Enter passes through; the control is a single visual
        /// row. When true, Enter inserts `\n`; Up/Down navigate across lines; the
        /// render lays out one cell row per text line; selection naturally spans lines (same byte model).
        /// Home/End in multiline mode move to the current line's start/end (not the buffer's bounds).
        multiline: bool = false,
        /// Mask mode: display one `*` per grapheme cluster on every face (cell render, pixel paint,
        /// semantic projection). The buffer keeps the real text; `slice()` is the trusted read. Change it at
        /// runtime with `setMask`, which marks the control so the native EDIT's ES_PASSWORD follows on the next sync.
        mask: bool = false,

        /// In-toolkit clipboard: a static slot shared across all `TextInputTyped(cap)` instances.
        /// Cut/copy write here; paste reads from here. No heap, no OS clipboard at this layer.
        /// The OS clipboard is the host service `prism.clipboard.setText`; this slot is the in-toolkit primitive.
        var clipboard_buf: [cap]u8 = undefined;
        var clipboard_len: usize = 0;

        /// The comptime star pool mask mode slices its display text from (a cluster is ≥ 1 byte, so
        /// cluster-count ≤ cap and any masked view fits). Immutable — no per-instance mask buffer.
        const STARS: [cap]u8 = @splat('*');

        /// Grapheme-cluster count of `txt` — the masked display width (one `*` per cluster).
        fn clusterCount(txt: []const u8) usize {
            var it = text_mod.GraphemeIterator.init(txt);
            var n: usize = 0;
            while (it.next()) |_| n += 1;
            return n;
        }

        /// The DISPLAY text for `txt`: the real slice, or (mask mode) one `*` per cluster out of the
        /// comptime star pool. Every render/projection face routes through this.
        fn displayOf(self: *const Self, txt: []const u8) []const u8 {
            return if (self.mask) STARS[0..clusterCount(txt)] else txt;
        }

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = core.noopArrange,
            .render = renderFn,
            .children = core.noopChildren,
            .widget = widgetFn,
            .paint = paintFn,
            .text_caret = caretFn,
            .text_multiline = multilineFn,
        };

        fn multilineFn(c: *const Control) bool {
            const self: *const Self = @fieldParentPtr("control", @constCast(c));
            return self.multiline;
        }

        /// The caret's rect in the unit last measured in: the first line's width before the caret
        /// (the same grapheme walk both faces paint), inset by the frame in the native look.
        fn caretFn(c: *const Control) Rect {
            const self: *const Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return .{};
            const pad: u16 = if (ctx.pixel) |m| m.bevel_width +| m.control_pad else 0;
            const buf = self.slice();
            var line_end: usize = 0;
            while (line_end < buf.len and buf[line_end] != '\n') line_end += 1;
            const before = self.displayOf(buf[0..@min(self.caret, line_end)]);
            return .{
                .x = c.rect.x +| pad +| ctx.textWidth(before),
                .y = c.rect.y +| pad,
                .w = ctx.textWidth("|"),
                .h = ctx.line_height,
            };
        }

        fn widgetFn(c: *const Control) core.NativeWidget {
            const self: *const Self = @fieldParentPtr("control", c);
            // Masked field ⇒ masked projection: a published semantic tree must not carry the secret.
            // `text` is the stars; the real text rides `native_text` for the native EDIT alone (ES_PASSWORD draws the mask).
            return .{ .kind = .edit, .text = self.displayOf(self.slice()), .password = self.mask, .native_text = if (self.mask) self.slice() else "" };
        }

        /// Initialise with an empty buffer.
        pub fn init() Self {
            return .{
                .control = .{
                    .vtable = &vtable,
                    .role = .field,
                    .on_keystroke = onKeystroke,
                    .accepts_text = true,
                    .set_text = setTextHook,
                    .native_edit = nativeEditHook,
                },
            };
        }

        /// `Control.native_edit` adapter: the native EDIT's user-typed text becomes the model's through
        /// the typed-edit path (`on_change` + `out_sig` fire, caret to the end, selection cleared). A
        /// masked field's EDIT is realized with ES_PASSWORD and holds the REAL text (the OS draws the
        /// mask), so it reads back like any field. Returns false when nothing was taken (unchanged).
        fn nativeEditHook(c: *Control, txt: []const u8) bool {
            const self: *Self = @fieldParentPtr("control", c);
            if (std.mem.eql(u8, self.slice(), txt)) return false;
            self.setText(txt);
            self.notifyChange();
            return true;
        }

        /// `Control.set_text` adapter — the native-backend readback seam (a win32 EDIT owns its
        /// live text; the pump injects it here before synthesizing Enter through `onKeystroke`).
        fn setTextHook(c: *Control, txt: []const u8) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.setText(txt);
        }

        /// Current text content as a const slice into the inline buffer.
        pub fn slice(self: anytype) []const u8 {
            return self.buf[0..self.len];
        }

        /// Replace the whole text (silent load — no callbacks fired). Clamps to `cap`. Caret → end.
        /// Turn mask mode on or off. The display width changes (one `*` per cluster vs the real text), so this
        /// re-measures; it also dirties the control, which is what makes a native sync re-style its EDIT.
        pub fn setMask(self: *Self, on: bool) void {
            if (self.mask == on) return;
            self.mask = on;
            self.control.invalidate(.measure);
        }

        pub fn setText(self: *Self, txt: []const u8) void {
            self.len = @min(txt.len, cap);
            @memcpy(self.buf[0..self.len], txt[0..self.len]);
            self.caret = self.len;
            self.sel_anchor = null;
            // .measure, not just .visual (01M1T5HZV item 2): measureFn derives its Size from the
            // CONTENT -- width from content width in either mode, height from LINE COUNT in multiline
            // mode -- so a set_text that changes width (either mode) or line count (multiline) left the
            // control at its stale measured size until some unrelated invalidation happened to touch
            // .measure. `.measure` cascades to `.arrange`/`.visual` too (Control.invalidate), so this
            // is strictly more correct than the `.visual`-only call it replaces, not just an addition.
            self.control.invalidate(.measure);
        }

        /// Wire an outbound signal: future edits call `sig.set(current_text)`. Seeds `out_prev` from
        /// the signal's CURRENT value so the very first post-bind edit compares against the true prior
        /// content (see `out_prev`'s doc comment) rather than an empty shadow.
        pub fn bindOutput(self: *Self, sig: *Signal([]const u8)) void {
            self.out_sig = sig;
            const cur = sig.get();
            self.out_prev_len = @min(cur.len, cap);
            @memcpy(self.out_prev[0..self.out_prev_len], cur[0..self.out_prev_len]);
        }

        // ── selection helpers ───────────────────────────────────────────────────────────────────────

        /// Returns the normalized [lo, hi) byte range of the active selection, or null if none.
        /// A zero-width selection (anchor == caret) returns null.
        pub fn selRange(self: *const Self) ?struct { lo: usize, hi: usize } {
            const anchor = self.sel_anchor orelse return null;
            if (anchor == self.caret) return null;
            const lo = @min(anchor, self.caret);
            const hi = @max(anchor, self.caret);
            return .{ .lo = lo, .hi = hi };
        }

        /// Set the selection anchor to the current caret if not already in shift-select mode.
        fn startOrExtendSel(self: *Self) void {
            if (self.sel_anchor == null) self.sel_anchor = self.caret;
        }

        /// Collapse the selection: clear the anchor, leave caret where it is.
        fn collapseSel(self: *Self) void {
            self.sel_anchor = null;
        }

        // ── editing primitives ──────────────────────────────────────────────────────────────────────

        /// Insert UTF-8 encoded bytes at the caret. Clamps silently when the buffer is full.
        fn insertAt(self: *Self, encoded: []const u8) void {
            if (self.len + encoded.len > cap) return;
            if (self.caret < self.len) {
                const tail = self.len - self.caret;
                @memmove(self.buf[self.caret + encoded.len ..][0..tail], self.buf[self.caret..][0..tail]);
            }
            @memcpy(self.buf[self.caret..][0..encoded.len], encoded);
            self.len += encoded.len;
            self.caret += encoded.len;
            self.notifyChange();
        }

        /// Delete the active selection range and move caret to the left end. No-op if no selection.
        /// Does NOT call notifyChange — callers handle that themselves.
        fn deleteSelection(self: *Self) void {
            const rng = self.selRange() orelse return;
            const tail = self.len - rng.hi;
            if (tail > 0)
                @memmove(self.buf[rng.lo..][0..tail], self.buf[rng.hi..][0..tail]);
            self.len -= (rng.hi - rng.lo);
            self.caret = rng.lo;
            self.sel_anchor = null;
        }

        /// Replace the active selection (if any) with `encoded`, or insert at caret if none.
        fn replaceSelection(self: *Self, encoded: []const u8) void {
            if (self.selRange() != null) self.deleteSelection();
            self.insertAt(encoded); // insertAt calls notifyChange
        }

        /// Delete one UTF-8 scalar immediately left of the caret (Backspace), or delete the
        /// selection if one is active.
        fn deleteLeft(self: *Self) void {
            if (self.selRange() != null) {
                self.deleteSelection();
                self.notifyChange();
                return;
            }
            if (self.caret == 0) return;
            const pos = unicode.prevScalar(&self.buf, self.caret);
            const seq_len = self.caret - pos;
            const tail = self.len - self.caret;
            if (tail > 0)
                @memmove(self.buf[pos..][0..tail], self.buf[self.caret..][0..tail]);
            self.len -= seq_len;
            self.caret = pos;
            self.notifyChange();
        }

        /// Move caret one scalar left. Collapses any active selection to its left end.
        /// Returns false if at start with no selection (key not consumed).
        fn caretLeft(self: *Self) bool {
            if (self.selRange()) |rng| {
                self.caret = rng.lo;
                self.sel_anchor = null;
                self.control.invalidate(.visual);
                return true;
            }
            if (self.caret == 0) return false;
            self.caret = unicode.prevScalar(&self.buf, self.caret);
            self.control.invalidate(.visual);
            return true;
        }

        /// Move caret one scalar right. Collapses any active selection to its right end.
        /// Returns false if at end with no selection (key not consumed).
        fn caretRight(self: *Self) bool {
            if (self.selRange()) |rng| {
                self.caret = rng.hi;
                self.sel_anchor = null;
                self.control.invalidate(.visual);
                return true;
            }
            if (self.caret >= self.len) return false;
            self.caret = unicode.nextScalar(&self.buf, self.caret, self.len);
            self.control.invalidate(.visual);
            return true;
        }

        /// Extend selection one scalar left (Shift-Left). Always consumed.
        fn selLeft(self: *Self) bool {
            self.startOrExtendSel();
            if (self.caret == 0) {
                self.control.invalidate(.visual);
                return true;
            }
            self.caret = unicode.prevScalar(&self.buf, self.caret);
            self.control.invalidate(.visual);
            return true;
        }

        /// Extend selection one scalar right (Shift-Right). Always consumed.
        fn selRight(self: *Self) bool {
            self.startOrExtendSel();
            if (self.caret >= self.len) {
                self.control.invalidate(.visual);
                return true;
            }
            self.caret = unicode.nextScalar(&self.buf, self.caret, self.len);
            self.control.invalidate(.visual);
            return true;
        }

        // ── multi-line navigation ───────────────────────────────────────────────────────────────────

        /// Return the byte offset of the first byte of the line that contains `pos`.
        /// A line starts at byte 0 or at the byte after a `\n`.
        fn lineStart(self: *const Self, pos: usize) usize {
            if (pos == 0) return 0;
            var p = pos;
            // Walk backward past non-newline bytes (i.e., past the current line's content)
            // but stop at p=0 or when we find a '\n' (that '\n' belongs to the previous line).
            while (p > 0) {
                p -= 1;
                if (self.buf[p] == '\n') return p + 1;
            }
            return 0;
        }

        /// Return the byte offset of the `\n` terminator of the line containing `pos` (or `self.len`
        /// if the line has no terminator, i.e. it is the last line).
        fn lineEnd(self: *const Self, pos: usize) usize {
            var p = pos;
            while (p < self.len and self.buf[p] != '\n') p += 1;
            return p;
        }

        /// The visual column (byte offset from the line start) of `caret`.
        fn caretCol(self: *const Self) usize {
            return self.caret - self.lineStart(self.caret);
        }

        /// Move caret Up one line, preserving the visual column as closely as possible (byte clamped).
        /// Returns false if already on the first line (not consumed).
        fn caretUp(self: *Self) bool {
            const ls = self.lineStart(self.caret);
            if (ls == 0) return false; // already on line 0
            // `ls - 1` is the '\n' that ends the previous line.
            const prev_ls = self.lineStart(ls - 1);
            const prev_le = ls - 1; // the '\n' IS the end of the prev line
            const col = self.caret - ls; // desired col in previous line
            // Clamp to the previous line's length
            const prev_len = prev_le - prev_ls;
            const new_col = @min(col, prev_len);
            // Walk forward in the previous line to find a valid UTF-8 boundary ≤ new_col
            self.caret = self.clampToUtf8Boundary(prev_ls, prev_le, prev_ls + new_col);
            self.collapseSel();
            self.control.invalidate(.visual);
            return true;
        }

        /// Move caret Down one line, preserving the visual column as closely as possible.
        /// Returns false if already on the last line (not consumed).
        fn caretDown(self: *Self) bool {
            const le = self.lineEnd(self.caret);
            if (le >= self.len) return false; // no '\n' after current position → last line
            const next_ls = le + 1; // first byte of the next line
            const next_le = self.lineEnd(next_ls);
            const col = self.caret - self.lineStart(self.caret); // desired col
            const next_len = next_le - next_ls;
            const new_col = @min(col, next_len);
            self.caret = self.clampToUtf8Boundary(next_ls, next_le, next_ls + new_col);
            self.collapseSel();
            self.control.invalidate(.visual);
            return true;
        }

        /// Clamp `desired` to a valid UTF-8 sequence start in `buf[ls..le]`, returning a byte offset
        /// in [ls, le]. Walks forward from `ls` to find the largest valid start ≤ desired.
        fn clampToUtf8Boundary(self: *const Self, ls: usize, le: usize, desired: usize) usize {
            if (desired >= le) return le;
            var pos = ls;
            while (pos < desired) {
                const next = unicode.nextScalar(&self.buf, pos, le);
                if (next > desired) break;
                pos = next;
            }
            return pos;
        }

        // ── clipboard operations ────────────────────────────────────────────────────────────────────

        /// Copy the active selection into the clipboard slot. No-op if no selection.
        fn clipboardCopy(self: *const Self) void {
            const rng = self.selRange() orelse return;
            const n = @min(rng.hi - rng.lo, cap);
            @memcpy(clipboard_buf[0..n], self.buf[rng.lo..][0..n]);
            clipboard_len = n;
        }

        /// Cut: copy selection to clipboard, then delete it. No-op if no selection.
        fn clipboardCut(self: *Self) void {
            self.clipboardCopy();
            if (self.selRange() != null) {
                self.deleteSelection();
                self.notifyChange();
            }
        }

        /// Paste: replace selection (if any) with clipboard content, or insert at caret.
        /// No-op if clipboard is empty.
        fn clipboardPaste(self: *Self) void {
            if (clipboard_len == 0) return;
            self.replaceSelection(clipboard_buf[0..clipboard_len]);
        }

        fn notifyChange(self: *Self) void {
            self.control.invalidate(.visual);
            const txt = self.slice();
            if (self.on_change) |h| h(&self.control, txt, self.control.ctx);
            if (self.out_sig) |s| {
                // Compare against the shadow `out_prev` (see its doc comment), NOT `s.set(txt)`'s own
                // `contentEql` -- `s.value` may alias `self.buf`, which is already mutated by the time
                // we get here, so that compare would be comparing the new content against itself.
                const same = self.out_prev_len == txt.len and std.mem.eql(u8, self.out_prev[0..self.out_prev_len], txt);
                // BUG-5 (01M1TAHM6C): `same` only proves the text is unchanged from what THIS control
                // last PUSHED -- it says nothing about the signal's CURRENT value, which an external
                // writer (prism_signal_str_set) or a silent `setText` (never touches out_prev/sig_len by
                // design) may have moved out from under the shadow. OR the real signal compare back in:
                // even a "same as last push" edit must still push if the signal has since diverged.
                if (!same or !std.mem.eql(u8, s.get(), txt)) {
                    @memcpy(self.out_prev[0..txt.len], txt);
                    self.out_prev_len = txt.len;
                    s.value = txt; // bypass Signal.set's now-unsound self-compare (mirrors BUG-1's fix)
                    s.list.notify();
                }
            }
        }

        // ── vtable implementations ──────────────────────────────────────────────────────────────────

        fn onKeystroke(c: *Control, ks: Keystroke) bool {
            const self: *Self = @fieldParentPtr("control", c);
            return switch (ks) {
                .text => |cp| blk: {
                    if (!core.isTextScalar(cp)) break :blk false;
                    var enc: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &enc) catch break :blk false;
                    self.replaceSelection(enc[0..n]);
                    break :blk true;
                },
                .chord => |ch| switch (ch.key) {
                    .backspace => blk: {
                        self.deleteLeft();
                        break :blk true;
                    },
                    // ── navigation: Shift extends the selection, otherwise it collapses ────────────────
                    .arrow_left => if (ch.mods.shift) self.selLeft() else self.caretLeft(),
                    .arrow_right => if (ch.mods.shift) self.selRight() else self.caretRight(),
                    .home => blk: { // start of buffer in single-line; start of current line in multi-line
                        if (ch.mods.shift) self.startOrExtendSel();
                        self.caret = if (self.multiline) self.lineStart(self.caret) else 0;
                        if (!ch.mods.shift) self.collapseSel();
                        self.control.invalidate(.visual);
                        break :blk true;
                    },
                    .end => blk: { // end of buffer in single-line; end of current line in multi-line
                        if (ch.mods.shift) self.startOrExtendSel();
                        self.caret = if (self.multiline) self.lineEnd(self.caret) else self.len;
                        if (!ch.mods.shift) self.collapseSel();
                        self.control.invalidate(.visual);
                        break :blk true;
                    },
                    // ── multi-line navigation (only consumed when multiline = true) ─────────────────────
                    .arrow_up => blk: {
                        if (!self.multiline) break :blk false;
                        break :blk self.caretUp();
                    },
                    .arrow_down => blk: {
                        if (!self.multiline) break :blk false;
                        break :blk self.caretDown();
                    },
                    // ── clipboard (exactly Ctrl) ───────────────────────────────────────────────────────
                    .x => blk: { // cut
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        self.clipboardCut();
                        break :blk true;
                    },
                    .c => blk: { // copy (terminal backend intercepts this; reachable in tests + native backends)
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        self.clipboardCopy();
                        break :blk true;
                    },
                    .v => blk: { // paste
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        self.clipboardPaste();
                        break :blk true;
                    },
                    .enter => blk: { // Enter: submit (single-line + on_submit) / pass through / insert '\n' (multiline)
                        if (self.multiline) {
                            self.replaceSelection("\n");
                            break :blk true;
                        }
                        if (self.on_submit) |h| {
                            h(&self.control, self.slice(), self.control.ctx);
                            break :blk true; // consumed — the prompt-line contract (01KZYVNDZ)
                        }
                        break :blk false; // no hook: pass through to the host (historical behavior)
                    },
                    .tab, .escape => false, // Tab/Escape: always pass through to caller
                    else => false,
                },
            };
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *Self = @fieldParentPtr("control", c);
            if (avail.h == 0) return .{ .w = 0, .h = 0 };
            if (self.multiline) {
                // Width = widest line + 1 (caret); minimum 2. Height = line_count * line_height.
                const txt = self.slice();
                var max_line_w: u16 = 0;
                var line_count: u16 = 1; // at least one line even for empty text
                var line_start_b: usize = 0;
                for (0..txt.len + 1) |i| {
                    if (i == txt.len or txt[i] == '\n') {
                        const lw = ctx.textWidth(self.displayOf(txt[line_start_b..i]));
                        if (lw > max_line_w) max_line_w = lw;
                        if (i < txt.len) line_count +|= 1;
                        line_start_b = i + 1;
                    }
                }
                const w: u16 = @min(@max(max_line_w +| 1, 2), avail.w);
                const h: u16 = @min(line_count *| ctx.line_height, avail.h);
                return .{ .w = w, .h = h };
            }
            // Single-line: width = content width + 1 (caret); minimum 2 so an empty field is visible.
            const content_w = ctx.textWidth(self.displayOf(self.slice()));
            const w: u16 = @min(@max(content_w +| 1, 2), avail.w);
            // Native: add bevel + control_pad so the sunken frame doesn't eat into the text area.
            // Cell: line_height unchanged.
            return .{ .w = w, .h = ctx.nativeControlH(avail.h) };
        }

        /// Render the text + caret + selection highlight into the surface.
        ///
        /// When unfocused: render all text in the base fg color, no caret.
        ///
        /// When focused with an active selection: walk clusters, render pre-selection and
        /// post-selection in the normal color, and selected cells with inverted colors
        /// (fg = theme.bg, bg = theme.accent). No "|" caret while a selection is active.
        ///
        /// When focused without a selection: walk clusters up to the caret position, inject "|"
        /// there, then continue rendering the rest. This places the caret mid-text correctly.
        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *const Self = @fieldParentPtr("control", c);
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;
            const end = r.x +| r.w;
            const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
            const focused = c.focused and s.host_focused;
            const col: Color = if (focused) s.theme.color(.accent) else base;

            if (self.multiline) {
                self.renderMultiLine(c, s, r, end, col);
                return;
            }

            if (!focused) {
                // Unfocused: single-pass, no caret. Mask mode draws the star view, never the secret.
                _ = render.drawText(s, r.x, r.y, end, self.displayOf(self.slice()), col);
                return;
            }

            // Focused — walk grapheme clusters to place caret mid-text or render selection.
            self.renderSingleRow(s, r.x, r.y, end, col);
        }

        /// Render one text row (a line in multiline; the whole buffer in single-line focused mode).
        /// `byte_start`/`byte_end` delimit the slice into `buf` for this row (excluding the '\n').
        /// `row_byte_offset` is the byte offset of `byte_start` from the buffer start, used to
        /// compare against `caret` and `sel_anchor` for per-row caret/selection placement.
        /// Only called when `c.focused = true`.
        fn renderRow(
            self: *const Self,
            s: *Surface,
            x0: u16,
            y: u16,
            end: u16,
            col: Color,
            byte_start: usize,
            byte_end: usize,
        ) void {
            const accent = s.theme.color(.accent);
            const bg_col = s.theme.color(.bg);
            const sel_rng = self.selRange();
            const line_slice = self.buf[byte_start..byte_end];
            var it = text_mod.GraphemeIterator.init(line_slice);
            var rel_pos: usize = 0; // byte offset within `line_slice`
            var x: u16 = x0;
            var caret_drawn = false;

            while (it.next()) |cl| {
                const abs_pos = byte_start + rel_pos;
                // Inject caret BEFORE this cluster if needed (no selection).
                if (sel_rng == null and !caret_drawn and abs_pos == self.caret) {
                    if (x < end) {
                        s.putCluster(x, y, "|", 1, accent, .default);
                        x +|= 1;
                        caret_drawn = true;
                    }
                }
                // Mask mode: every cluster displays as one width-1 `*` (caret/selection walk unchanged —
                // they key on BYTE positions; only the drawn glyph and its column width differ).
                const disp_bytes: []const u8 = if (self.mask) "*" else cl.bytes;
                const disp_width: u8 = if (self.mask) 1 else cl.width;
                if (x + disp_width > end) break;
                if (sel_rng) |rng| {
                    const in_sel = (abs_pos >= rng.lo and abs_pos < rng.hi);
                    if (in_sel) {
                        s.putCluster(x, y, disp_bytes, disp_width, bg_col, accent);
                    } else {
                        s.putCluster(x, y, disp_bytes, disp_width, col, .default);
                    }
                } else {
                    s.putCluster(x, y, disp_bytes, disp_width, col, .default);
                }
                x +|= disp_width;
                rel_pos += cl.bytes.len;
            }

            // Caret at end-of-line — only when caret is exactly at byte_end (end of this line,
            // before the '\n' or EOF) and it has not been drawn yet.
            if (sel_rng == null and !caret_drawn and self.caret == byte_end and x < end) {
                s.putCluster(x, y, "|", 1, accent, .default);
            }
        }

        /// Single-row focused render (single-line mode). Delegates to `renderRow` for the whole buffer.
        fn renderSingleRow(self: *const Self, s: *Surface, x0: u16, y: u16, end: u16, col: Color) void {
            self.renderRow(s, x0, y, end, col, 0, self.len);
        }

        /// Multi-line render: split on '\n', render each line on a separate cell row.
        /// Unfocused: use `drawText` per row (no caret).
        /// Focused: delegate to `renderRow` per line so the caret + selection land on the right row.
        /// Each line occupies exactly 1 cell row (the layout system has already sized us via measureFn
        /// using `ctx.line_height`; for cell surfaces `line_height = 1`, so we step y by 1 per line).
        fn renderMultiLine(self: *const Self, c: *const Control, s: *Surface, r: Rect, end: u16, col: Color) void {
            const txt = self.slice();
            var line_start_b: usize = 0;
            var row: u16 = r.y;
            const row_max = r.y +| r.h;

            var i: usize = 0;
            while (i <= txt.len and row < row_max) : (i += 1) {
                const at_end = (i == txt.len);
                if (at_end or txt[i] == '\n') {
                    if (c.focused and s.host_focused) {
                        self.renderRow(s, r.x, row, end, col, line_start_b, i);
                    } else {
                        _ = render.drawText(s, r.x, row, end, self.displayOf(txt[line_start_b..i]), col);
                    }
                    row +|= 1; // each text line = 1 cell row (line_height=1 in cell surface)
                    line_start_b = i + 1;
                }
            }
        }

        /// Pixel-paint vtable body (rendering Projection 2 — the native USER32 EDIT). DEFINING feature: a
        /// SUNKEN (recessed) frame — the recessed input-field affordance. Drawn as: a sunken bg fill, the
        /// `sunkenFrame` bevel (shadow top/left, lit bottom/right), the text content inset by the bevel +
        /// pad, a `|` caret at the actual cursor byte position when focused (matching the cell path), a
        /// selection highlight (accent fill + inverted text) over the selected range, and a focus ring.
        /// Falls back (no-op) when not engaged so the cell path is never regressed and
        /// `Theme.pixel == null` can't reach a primitive.
        fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
            const self: *const Self = @fieldParentPtr("control", c);
            const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
            const painter = pc.painter;
            const m = pc.m;
            const r = pc.r;

            // 1) Sunken field fill — a flat bg (an input field is recessed, not gradient-faced).
            const bg_rgba = painter.resolveColor(theme.color(.bg), true);
            painter.fillRect(r, bg_rgba);

            // 2) The SUNKEN frame: `sunkenFrame` places the SHADOW on top/left and the LIT edge on
            //    bottom/right — the concave input-field look. Colors are the theme's raised tokens
            //    (the primitive does the geometric inversion).
            const bevel = painter.bevelPairPx(theme, .raised);
            const light = bevel.light;
            const dark = bevel.dark; // calculated shadow
            painter.sunkenFrame(r, light, dark, m.bevel_width);

            // 3) Text + caret/selection, inset by the bevel + control pad. fg unfocused, accent focused.
            //    Single visual row (first line) — the native multiline EDIT layout is a follow-on.
            //    Mask mode paints the star view (the native face must not leak the secret).
            const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
            const focused = c.focused and painter.ps.host_focused;
            const text_color: Color = if (focused) theme.color(.accent) else base;
            const text_rgba = painter.resolveColor(text_color, false);
            const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
            const tx = r.x +| pad;
            const ty = r.y +| pad;
            // First line only (up to a '\n' or end of buffer).
            const buf = self.slice();
            var line_end: usize = 0;
            while (line_end < buf.len and buf[line_end] != '\n') line_end += 1;

            if (!focused) {
                // Unfocused: plain text draw, no caret or selection.
                painter.drawText(tx, ty, self.displayOf(buf[0..line_end]), text_rgba, bg_rgba);
            } else if (self.selRange()) |rng| {
                // Focused + active selection: pre-selection text, accent-filled selected region with
                // inverted text, post-selection text. No `|` caret while selection is active — mirrors
                // the cell render's renderRow logic.
                const sel_lo = @min(rng.lo, line_end);
                const sel_hi = @min(rng.hi, line_end);
                const lh = @as(u32, painter.ps.metrics.line_height);

                const pre_disp = self.displayOf(buf[0..sel_lo]);
                const pre_w = @as(u32, painter.ps.metrics.textWidth(pre_disp));
                if (pre_disp.len > 0) painter.drawText(tx, ty, pre_disp, text_rgba, bg_rgba);

                const sel_disp = self.displayOf(buf[sel_lo..sel_hi]);
                const sel_w = @as(u32, painter.ps.metrics.textWidth(sel_disp));
                if (sel_disp.len > 0) {
                    // Fill the selection region first so line_height gaps (atlas fonts) are covered.
                    const accent_fill = painter.resolveColor(theme.color(.accent), true);
                    const sel_fg = painter.resolveColor(theme.color(.bg), false);
                    painter.fillRect(.{ .x = tx +| pre_w, .y = ty, .w = sel_w, .h = lh }, accent_fill);
                    painter.drawText(tx +| pre_w, ty, sel_disp, sel_fg, accent_fill);
                }

                const post_disp = self.displayOf(buf[sel_hi..line_end]);
                if (post_disp.len > 0)
                    painter.drawText(tx +| pre_w +| sel_w, ty, post_disp, text_rgba, bg_rgba);
            } else {
                // Focused + no selection: pre-caret text, `|` caret at the cursor byte position,
                // post-caret text shifted right. The caret x is derived from the display-width of
                // the text BEFORE the caret — mirrors how the cell path walks grapheme clusters.
                // `caret_in_line` clamps to line_end so a multiline caret on a later line appears
                // after the first-line text (no mid-text caret on a line the caret isn't on).
                const caret_in_line = @min(self.caret, line_end);

                const pre_disp = self.displayOf(buf[0..caret_in_line]);
                const pre_w = @as(u32, painter.ps.metrics.textWidth(pre_disp));
                if (pre_disp.len > 0) painter.drawText(tx, ty, pre_disp, text_rgba, bg_rgba);

                painter.drawText(tx +| pre_w, ty, "|", text_rgba, bg_rgba);

                const post_disp = self.displayOf(buf[caret_in_line..line_end]);
                if (post_disp.len > 0) {
                    const caret_w = @as(u32, painter.ps.metrics.textWidth("|"));
                    painter.drawText(tx +| pre_w +| caret_w, ty, post_disp, text_rgba, bg_rgba);
                }
            }

            // 4) Focus ring — keyboard-focus affordance, inset by the theme's focus_ring metrics.
            if (focused) {
                const ring = painter.resolveColor(theme.color(.accent), false);
                painter.focusRing(r, ring, m.focus_ring_inset);
            }
        }
    };
}

/// Default TextInput with a 256-byte inline buffer.
pub const TextInput = TextInputTyped(256);

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TextInput: accepts_text comes with text_caret" {
    var ti = TextInput.init();
    try Control.expectTextCaret(&ti.control);
    try testing.expect(ti.control.accepts_text);
}

test "TextInput: maps to WidgetKind.edit" {
    var ti = TextInput.init();
    const wgt = ti.control.vtable.widget.?(&ti.control);
    try testing.expectEqual(core.WidgetKind.edit, wgt.kind);
}

test "TextInput mask: cell render shows one star per cluster, never the secret; buffer keeps the real text" {
    var ti = TextInput.init();
    ti.mask = true;
    ti.setText("hunter2");
    try testing.expectEqualStrings("hunter2", ti.slice()); // the trusted read is unmasked
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 1 });
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    // Unfocused: the single-pass draw path.
    ti.control.render(&s);
    for (0..7) |x| try testing.expectEqualStrings("*", s.at(@intCast(x), 0).glyph());
    try testing.expectEqualStrings(" ", s.at(7, 0).glyph()); // exactly cluster-count stars, no more
    // Focused: the caret walk path — caret at end after setText, so 7 stars then "|".
    ti.control.focused = true;
    ti.control.render(&s);
    for (0..7) |x| try testing.expectEqualStrings("*", s.at(@intCast(x), 0).glyph());
    try testing.expectEqualStrings("|", s.at(7, 0).glyph());
}

test "TextInput.setMask dirties the control (a runtime toggle reaches the native sync) and the projection follows" {
    var ti = TextInput.init();
    ti.setText("hunter2");
    ti.control.needs_render = false;
    ti.setMask(true);
    try testing.expect(ti.control.needs_render);
    const w = ti.control.vtable.widget.?(&ti.control);
    try testing.expect(w.password);
    try testing.expectEqualStrings("*******", w.text);
    ti.control.needs_render = false;
    ti.setMask(true); // no change: stays clean
    try testing.expect(!ti.control.needs_render);
}

test "TextInput mask: a multi-byte cluster masks to ONE star (cluster count, not byte count)" {
    var ti = TextInput.init();
    ti.mask = true;
    ti.setText("日本"); // 2 clusters, 6 bytes
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    ti.control.render(&s);
    try testing.expectEqualStrings("*", s.at(0, 0).glyph());
    try testing.expectEqualStrings("*", s.at(1, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(2, 0).glyph());
}

test "TextInput mask: the semantic widget projection is masked (no secret in a published tree)" {
    var ti = TextInput.init();
    ti.mask = true;
    ti.setText("s3cret!!");
    const wgt = ti.control.vtable.widget.?(&ti.control);
    try testing.expectEqualStrings("********", wgt.text);
    ti.mask = false; // an unmasked field still projects its real text
    const plain = ti.control.vtable.widget.?(&ti.control);
    try testing.expectEqualStrings("s3cret!!", plain.text);
}

test "TextInput mask: editing semantics unchanged (insert/backspace/caret operate on the real buffer)" {
    var ti = TextInput.init();
    ti.mask = true;
    _ = ti.control.keystroke(Keystroke.char('a'));
    _ = ti.control.keystroke(Keystroke.char('b'));
    _ = ti.control.keystroke(Keystroke.char(' ')); // spaces are legal in a WPA2 passphrase
    _ = ti.control.keystroke(Keystroke.char('c'));
    _ = ti.control.keystroke(Keystroke.key(.backspace)); // backspace
    try testing.expectEqualStrings("ab ", ti.slice());
    try testing.expectEqual(@as(usize, 3), ti.caret);
}

test "TextInput: inserts printable chars at caret, caret advances" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('H'));
    _ = ti.control.keystroke(Keystroke.char('i'));
    try testing.expectEqualStrings("Hi", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Backspace deletes the char left of caret" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    _ = ti.control.keystroke(Keystroke.char('C'));
    _ = ti.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Left/Right move caret; Home/End jump to bounds" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    _ = ti.control.keystroke(Keystroke.char('C'));
    // caret == 3
    try testing.expect(ti.control.keystroke(Keystroke.key(.arrow_left))); // Left: consumed, caret=2
    try testing.expectEqual(@as(usize, 2), ti.caret);
    try testing.expect(ti.control.keystroke(Keystroke.key(.arrow_right))); // Right: consumed, caret=3
    try testing.expectEqual(@as(usize, 3), ti.caret);
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    try testing.expectEqual(@as(usize, 0), ti.caret);
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → caret=len
    try testing.expectEqual(@as(usize, 3), ti.caret);
}

test "TextInput: Left at start returns false (not consumed)" {
    var ti = TextInput.init();
    // caret=0, no selection → Left not consumed
    try testing.expect(!ti.control.keystroke(Keystroke.key(.arrow_left)));
}

test "TextInput: Right at end returns false (not consumed)" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    // caret=1=len, no selection → Right not consumed
    try testing.expect(!ti.control.keystroke(Keystroke.key(.arrow_right)));
}

test "TextInput: insert in the middle (non-end caret)" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('C'));
    _ = ti.control.keystroke(Keystroke.key(.arrow_left)); // Left → caret=1
    _ = ti.control.keystroke(Keystroke.char('B')); // insert 'B' at 1
    try testing.expectEqualStrings("ABC", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Enter and Tab are not consumed" {
    var ti = TextInput.init();
    try testing.expect(!ti.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(!ti.control.keystroke(Keystroke.key(.tab)));
}

var test_submit_buf: [256]u8 = undefined;
var test_submit_len: usize = 0;
var test_submit_count: u32 = 0;
fn testOnSubmit(_: *Control, txt: []const u8, _: ?*anyopaque) void {
    test_submit_count += 1;
    test_submit_len = txt.len;
    @memcpy(test_submit_buf[0..txt.len], txt);
}

test "TextInput: on_submit consumes Enter in single-line mode and carries the text; unset passes through" {
    var ti = TextInput.init();
    inline for ("hey") |ch| _ = ti.control.keystroke(Keystroke.char(ch));
    // Unset: Enter passes through (the historical single-line behavior — a FocusRing/host acts on it).
    try testing.expect(!ti.control.keystroke(Keystroke.key(.enter)));
    // Set: Enter fires the hook with the current text and is CONSUMED (the prompt-line contract).
    test_submit_count = 0;
    ti.on_submit = testOnSubmit;
    try testing.expect(ti.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), test_submit_count);
    try testing.expectEqualStrings("hey", test_submit_buf[0..test_submit_len]);
    // Multiline mode is untouched by the hook: Enter still inserts '\n', never submits.
    ti.multiline = true;
    try testing.expect(ti.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), test_submit_count);
}

test "TextInput: Control.set_text injects text through the native-readback seam" {
    var ti = TextInput.init();
    ti.control.set_text.?(&ti.control, "from-native");
    try testing.expectEqualStrings("from-native", ti.slice());
}

var test_change_text_buf: [256]u8 = undefined;
var test_change_text_len: usize = 0;
var test_change_count: u32 = 0;
fn testOnChange(_: *Control, txt: []const u8, _: ?*anyopaque) void {
    test_change_count += 1;
    test_change_text_len = txt.len;
    @memcpy(test_change_text_buf[0..txt.len], txt);
}
fn lastChangeText() []const u8 {
    return test_change_text_buf[0..test_change_text_len];
}

test "TextInput: on_change fires on insert and delete, carries current text" {
    test_change_count = 0;
    var ti = TextInput.init();
    ti.on_change = testOnChange;
    _ = ti.control.keystroke(Keystroke.char('X'));
    try testing.expectEqual(@as(u32, 1), test_change_count);
    try testing.expectEqualStrings("X", lastChangeText());
    _ = ti.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqual(@as(u32, 2), test_change_count);
    try testing.expectEqualStrings("", lastChangeText());
}

test "TextInput: out_sig write-through fires on edit" {
    var sig = Signal([]const u8).init("");
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    _ = ti.control.keystroke(Keystroke.char('Z'));
    try testing.expectEqualStrings("Z", sig.get());
    _ = ti.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqualStrings("", sig.get());
}

test "TextInput: out_sig notifies on a SAME-LENGTH edit that changes content" {
    // Replacing a selection with different text of the SAME width is exactly "same length, different
    // content": the buffer is mutated in place before notifyChange runs, so a naive `sig.set` (once
    // `sig.value` aliases `self.buf`) would compare the new bytes against themselves and never notify.
    // Revert-proof: without the fix, `sig.get()` still reads the STALE "ab" after the replace.
    var sig = Signal([]const u8).init("");
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    _ = ti.control.keystroke(Keystroke.char('a'));
    _ = ti.control.keystroke(Keystroke.char('b'));
    try testing.expectEqualStrings("ab", sig.get());
    _ = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .shift = true })); // Shift-Left: select "b"
    _ = ti.control.keystroke(Keystroke.char('c')); // replaces selection with 'c' -- "ab" -> "ac"
    try testing.expectEqualStrings("ac", ti.slice());
    try testing.expectEqualStrings("ac", sig.get());
}

test "TextInput: BUG-5 -- an external signal write behind setText's back is still reconciled on the next edit" {
    // The exact reviewer sequence: bind, type "ab" (out_prev="ab"), an EXTERNAL write re-points the
    // signal to "zzz" (setText/out_prev never see it), setText("abc") (silent load -- never touches
    // out_prev, per its own doc), Backspace -> "ab". The shadow (`out_prev`) says "unchanged from ab" --
    // but the signal's REAL value ("zzz") still differs, so the write-through must still happen.
    // Revert-check: with only the `same`-against-`out_prev` compare, this Backspace is a silent no-op
    // and `sig.get()` stays "zzz" forever.
    var sig = Signal([]const u8).init("");
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    _ = ti.control.keystroke(Keystroke.char('a'));
    _ = ti.control.keystroke(Keystroke.char('b'));
    try testing.expectEqualStrings("ab", sig.get());
    sig.value = "zzz"; // external writer moves the signal without going through TextInput at all
    ti.setText("abc"); // silent load -- does not touch out_prev/notify
    _ = ti.control.keystroke(Keystroke.key(.backspace)); // Backspace: "abc" -> "ab"
    try testing.expectEqualStrings("ab", ti.slice());
    try testing.expectEqualStrings("ab", sig.get()); // the signal MUST catch up, not stay "zzz"
}

test "TextInput: renders text, caret visible when focused" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    _ = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    // unfocused: text only, no caret
    ti.control.focused = false;
    ti.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    // focused: caret "|" appears after text (caret = 2 = len)
    ti.control.focused = true;
    ti.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqualStrings("|", s.at(2, 0).glyph());
}

test "TextInput: setText replaces content, caret moves to end" {
    var ti = TextInput.init();
    ti.setText("hello");
    try testing.expectEqualStrings("hello", ti.slice());
    try testing.expectEqual(@as(usize, 5), ti.caret);
}

test "TextInput: measures width = content + 1 caret, minimum 2" {
    var ti = TextInput.init(); // empty
    const d = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.w); // min 2 (caret room)
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    const d2 = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d2.w); // "AB" (2) + 1 caret = 3
}

test "TextInput: theme drives colors — focused ⇒ accent, unfocused ⇒ fg" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = false;
    ti.control.render(&s);
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // default theme fg = green
    ti.control.focused = true;
    ti.control.render(&s);
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // default theme accent = yellow
}

// ── mid-text caret render tests ──────────────────────────────────────────────────────────────────

test "TextInput: caret renders at mid-text position (not always at end)" {
    // "ABC", caret at 1 (after A, before B): focused render → A | B C
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.key(.arrow_right)); // Right → caret=1
    try testing.expectEqual(@as(usize, 1), ti.caret);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = true;
    ti.control.render(&s);
    // col 0 = A, col 1 = | (caret), col 2 = B, col 3 = C
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("|", s.at(1, 0).glyph());
    try testing.expectEqualStrings("B", s.at(2, 0).glyph());
    try testing.expectEqualStrings("C", s.at(3, 0).glyph());
}

test "TextInput: caret at start (position 0) renders | before all text" {
    var ti = TextInput.init();
    ti.setText("XY");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = true;
    ti.control.render(&s);
    try testing.expectEqualStrings("|", s.at(0, 0).glyph());
    try testing.expectEqualStrings("X", s.at(1, 0).glyph());
    try testing.expectEqualStrings("Y", s.at(2, 0).glyph());
}

test "TextInput: caret at end renders | after all text (preserved behavior)" {
    var ti = TextInput.init();
    ti.setText("AB");
    // caret = 2 = len after setText
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = true;
    ti.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqualStrings("|", s.at(2, 0).glyph());
}

// ── selection logic tests ────────────────────────────────────────────────────────────────────────

test "TextInput: selRange null when no anchor" {
    var ti = TextInput.init();
    ti.setText("AB");
    try testing.expect(ti.selRange() == null);
}

test "TextInput: selRange null when anchor == caret (zero-width)" {
    var ti = TextInput.init();
    ti.setText("AB");
    ti.sel_anchor = ti.caret; // both = 2
    try testing.expect(ti.selRange() == null);
}

test "TextInput: Shift-Right extends selection forward" {
    var ti = TextInput.init();
    ti.setText("ABCD");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: anchor=0, caret=1
    try testing.expectEqual(@as(usize, 0), ti.sel_anchor.?);
    try testing.expectEqual(@as(usize, 1), ti.caret);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 0), rng.lo);
    try testing.expectEqual(@as(usize, 1), rng.hi);
}

test "TextInput: Shift-Left extends selection backward" {
    var ti = TextInput.init();
    ti.setText("ABC");
    // caret at end (3), shift-left twice → select BC (1..3)
    _ = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .shift = true })); // Shift-Left: anchor=3, caret=2
    _ = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .shift = true })); // Shift-Left: caret=1
    try testing.expectEqual(@as(usize, 3), ti.sel_anchor.?);
    try testing.expectEqual(@as(usize, 1), ti.caret);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 1), rng.lo);
    try testing.expectEqual(@as(usize, 3), rng.hi);
}

test "TextInput: Shift-Home selects from caret to start" {
    var ti = TextInput.init();
    ti.setText("HELLO");
    // caret=5 (end), shift-home → select all (0..5)
    _ = ti.control.keystroke(Keystroke.with(.home, .{ .shift = true })); // Shift-Home
    try testing.expectEqual(@as(usize, 5), ti.sel_anchor.?);
    try testing.expectEqual(@as(usize, 0), ti.caret);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 0), rng.lo);
    try testing.expectEqual(@as(usize, 5), rng.hi);
}

test "TextInput: Shift-End selects from caret to end" {
    var ti = TextInput.init();
    ti.setText("HELLO");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.end, .{ .shift = true })); // Shift-End: anchor=0, caret=5
    try testing.expectEqual(@as(usize, 0), ti.sel_anchor.?);
    try testing.expectEqual(@as(usize, 5), ti.caret);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 0), rng.lo);
    try testing.expectEqual(@as(usize, 5), rng.hi);
}

test "TextInput: plain Left collapses selection to left end" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..2
    _ = ti.control.keystroke(Keystroke.key(.arrow_left)); // Left → collapse to lo=0
    try testing.expect(ti.sel_anchor == null);
    try testing.expectEqual(@as(usize, 0), ti.caret);
}

test "TextInput: plain Right collapses selection to right end" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.key(.arrow_right)); // Right → collapse to hi=1
    try testing.expect(ti.sel_anchor == null);
    try testing.expectEqual(@as(usize, 1), ti.caret);
}

test "TextInput: plain Home collapses selection, caret to 0" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right from end → sel 2..3
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → collapse, caret=0
    try testing.expect(ti.sel_anchor == null);
    try testing.expectEqual(@as(usize, 0), ti.caret);
}

test "TextInput: plain End collapses selection, caret to len" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → collapse, caret=3
    try testing.expect(ti.sel_anchor == null);
    try testing.expectEqual(@as(usize, 3), ti.caret);
}

test "TextInput: typing replaces selection" {
    var ti = TextInput.init();
    ti.setText("ABCDE");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..2
    _ = ti.control.keystroke(Keystroke.char('X')); // replace AB with X
    try testing.expectEqualStrings("XCDE", ti.slice());
    try testing.expectEqual(@as(usize, 1), ti.caret);
    try testing.expect(ti.sel_anchor == null);
}

test "TextInput: Backspace with selection deletes selection" {
    var ti = TextInput.init();
    ti.setText("12345");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right ×3 → sel 0..3 (123)
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.key(.backspace)); // Backspace → delete selection
    try testing.expectEqualStrings("45", ti.slice());
    try testing.expectEqual(@as(usize, 0), ti.caret);
    try testing.expect(ti.sel_anchor == null);
}

test "TextInput: Shift-Left at caret=0 is consumed (sets anchor) but caret stays 0" {
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    const consumed = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .shift = true })); // Shift-Left at start
    try testing.expect(consumed); // key consumed (anchor was set)
    try testing.expectEqual(@as(usize, 0), ti.caret);
    try testing.expect(ti.selRange() == null); // anchor==caret → zero-width → no range
}

test "TextInput: Shift-Right at caret=len is consumed (sets anchor) but caret stays" {
    var ti = TextInput.init();
    ti.setText("AB");
    // caret=2=len
    const consumed = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right at end
    try testing.expect(consumed);
    try testing.expectEqual(@as(usize, 2), ti.caret);
    try testing.expect(ti.selRange() == null); // anchor==caret → zero-width
}

// ── selection render tests ───────────────────────────────────────────────────────────────────────

test "TextInput: selected cells have inverted colors (accent bg, bg-color fg)" {
    var ti = TextInput.init();
    ti.setText("ABC");
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = true;

    // Position caret at 1, then Shift-Right → select B (bytes 1..2)
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → 0
    _ = ti.control.keystroke(Keystroke.key(.arrow_right)); // Right → caret=1
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: anchor=1, caret=2 (B selected)
    try testing.expectEqual(@as(usize, 1), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.hi);

    @memset(s.cells, .{});
    ti.control.render(&s);

    // A (col 0): not selected, focused → fg = accent (yellow), bg = default
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);

    // B (col 1): selected → fg = bg-color (black), bg = accent (yellow)
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqual(core.Color.black, s.at(1, 0).fg);
    try testing.expectEqual(core.Color.yellow, s.at(1, 0).bg);

    // C (col 2): not selected, focused → fg = accent (yellow)
    try testing.expectEqualStrings("C", s.at(2, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(2, 0).fg);
}

test "TextInput: no caret shown when selection is active" {
    var ti = TextInput.init();
    ti.setText("AB");
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = true;
    // Select all (0..2)
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.end, .{ .shift = true })); // Shift-End → sel 0..2
    @memset(s.cells, .{});
    ti.control.render(&s);
    // Verify no "|" appears anywhere in the 10-col surface
    var found_caret = false;
    var i: u16 = 0;
    while (i < 10) : (i += 1) {
        if (std.mem.eql(u8, s.at(i, 0).glyph(), "|")) found_caret = true;
    }
    try testing.expect(!found_caret);
}

// ── clipboard tests ──────────────────────────────────────────────────────────────────────────────

test "TextInput: Ctrl-C copies selection; Ctrl-V pastes" {
    TextInput.clipboard_len = 0;
    var ti = TextInput.init();
    ti.setText("HELLO");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → 0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right ×2 → sel 0..2 (HE)
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true })); // Ctrl-C: copy "HE"

    try testing.expectEqual(@as(usize, 2), TextInput.clipboard_len);
    try testing.expectEqualStrings("HE", TextInput.clipboard_buf[0..TextInput.clipboard_len]);

    // Move to end, paste
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → caret=5, sel cleared
    _ = ti.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // Ctrl-V: paste "HE"
    try testing.expectEqualStrings("HELLOHE", ti.slice());
    try testing.expectEqual(@as(usize, 7), ti.caret);
}

test "TextInput: Ctrl-X cuts selection to clipboard" {
    TextInput.clipboard_len = 0;
    var ti = TextInput.init();
    ti.setText("ABCDE");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right ×3 → sel 0..3 (ABC)
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.x, .{ .ctrl = true })); // Ctrl-X: cut

    try testing.expectEqualStrings("ABC", TextInput.clipboard_buf[0..TextInput.clipboard_len]);
    try testing.expectEqualStrings("DE", ti.slice());
    try testing.expectEqual(@as(usize, 0), ti.caret);
    try testing.expect(ti.sel_anchor == null);
}

test "TextInput: Ctrl-V with selection replaces selection with clipboard" {
    TextInput.clipboard_len = 0;
    var ti = TextInput.init();
    ti.setText("ZZZ");
    // Copy ZZ (0..2)
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right ×2
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true })); // Ctrl-C: clipboard = "ZZ"

    // In a fresh input, select the middle char and paste
    var ti2 = TextInput.init();
    ti2.setText("ABC");
    _ = ti2.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti2.control.keystroke(Keystroke.key(.arrow_right)); // Right → caret=1
    _ = ti2.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 1..2 (B)
    _ = ti2.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // Ctrl-V: replace B with "ZZ"
    try testing.expectEqualStrings("AZZC", ti2.slice());
    try testing.expectEqual(@as(usize, 3), ti2.caret);
}

test "TextInput: Ctrl-V no-op when clipboard is empty" {
    TextInput.clipboard_len = 0;
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // Ctrl-V with empty clipboard
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Ctrl-C no-op when no selection (clipboard unchanged)" {
    TextInput.clipboard_len = 0;
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true })); // Ctrl-C with no selection
    try testing.expectEqual(@as(usize, 0), TextInput.clipboard_len);
}

test "TextInput: Ctrl-X no-op when no selection (text unchanged)" {
    TextInput.clipboard_len = 0;
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.with(.x, .{ .ctrl = true })); // Ctrl-X with no selection
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 0), TextInput.clipboard_len);
}

// ── multi-line tests ─────────────────────────────────────────────────────────────────────────────

test "TextInput multiline: Enter inserts newline; single-line Enter passes through" {
    // Single-line (default): Enter is NOT consumed.
    {
        var ti = TextInput.init();
        ti.setText("AB");
        const consumed = ti.control.keystroke(Keystroke.key(.enter));
        try testing.expect(!consumed);
        try testing.expectEqualStrings("AB", ti.slice()); // unchanged
    }
    // Multiline: Enter is consumed and inserts '\n'.
    {
        var ti = TextInput.init();
        ti.multiline = true;
        ti.setText("AB");
        const consumed = ti.control.keystroke(Keystroke.key(.enter));
        try testing.expect(consumed);
        try testing.expectEqualStrings("AB\n", ti.slice());
        try testing.expectEqual(@as(usize, 3), ti.caret);
    }
}

test "TextInput multiline: newline at mid-text splits content across lines" {
    var ti = TextInput.init();
    ti.multiline = true;
    // Type "AB", move home, then enter → newline at start, creating two lines
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home (line-start in multiline) → caret=0
    _ = ti.control.keystroke(Keystroke.key(.enter)); // insert '\n' at 0
    try testing.expectEqualStrings("\nAB", ti.slice()); // line 0 = "", line 1 = "AB"
    try testing.expectEqual(@as(usize, 1), ti.caret);
}

test "TextInput multiline: Up/Down caret navigation across lines" {
    // Buffer: "Hello\nWorld\nEnd"
    // Lines:  0="Hello" (0..5), 1="World" (6..11), 2="End" (12..15)
    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("Hello\nWorld\nEnd");
    // Start at end of buffer (caret=15)
    try testing.expectEqual(@as(usize, 15), ti.caret);

    // Up from "End" → should land on "World" at col=3 (min(3, 5))
    _ = ti.control.keystroke(Keystroke.key(.arrow_up)); // Up
    try testing.expectEqual(@as(usize, 6 + 3), ti.caret); // "Worl" → offset 9 from start

    // Up again from "World" (col was 3, now we're at 9 = "Worl|d") → land on "Hello" at col=3
    _ = ti.control.keystroke(Keystroke.key(.arrow_up)); // Up
    try testing.expectEqual(@as(usize, 3), ti.caret); // "Hel|lo" col=3

    // Down from "Hello" col=3 → "World" col=3 → byte 6+3=9
    _ = ti.control.keystroke(Keystroke.key(.arrow_down)); // Down
    try testing.expectEqual(@as(usize, 9), ti.caret);

    // Down from "World" col=3 → "End" col=min(3,3)=3 → byte 12+3=15
    _ = ti.control.keystroke(Keystroke.key(.arrow_down)); // Down
    try testing.expectEqual(@as(usize, 15), ti.caret);

    // Down from last line → NOT consumed, caret unchanged
    const consumed = ti.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expect(!consumed);
    try testing.expectEqual(@as(usize, 15), ti.caret);
}

test "TextInput multiline: Up caret clamps column to shorter prev line" {
    // Buffer: "Hi\nLongerLine"
    // Lines:  0="Hi" (0..2), 1="LongerLine" (3..13)
    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("Hi\nLongerLine");
    // caret at end of "LongerLine" = 13
    try testing.expectEqual(@as(usize, 13), ti.caret);

    // Up: col=10 in "LongerLine"; "Hi" has len=2 → clamp to 2
    _ = ti.control.keystroke(Keystroke.key(.arrow_up)); // Up
    try testing.expectEqual(@as(usize, 2), ti.caret); // end of "Hi"

    // Up from line 0 → NOT consumed, caret unchanged
    const consumed = ti.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expect(!consumed);
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput multiline: Home/End are line-scoped in multiline mode" {
    // Buffer: "AB\nCD"
    // Line 0 = "AB" (bytes 0..2), '\n' at 2, line 1 = "CD" (bytes 3..5)
    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("AB\nCD");
    // caret at end (5)
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → line start of "CD" = 3
    try testing.expectEqual(@as(usize, 3), ti.caret);
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → line end of "CD" = 5
    try testing.expectEqual(@as(usize, 5), ti.caret);
}

test "TextInput multiline: selection spanning lines via Shift-Home/End still works" {
    // Selection is flat byte-range; spanning a '\n' is legal (the '\n' is in the selected range).
    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("AB\nCD");
    // caret at end (5); Shift-Home → anchor=5, caret=3 (line start)
    _ = ti.control.keystroke(Keystroke.with(.home, .{ .shift = true })); // Shift-Home
    try testing.expectEqual(@as(usize, 3), ti.caret);
    try testing.expectEqual(@as(usize, 5), ti.sel_anchor.?);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 3), rng.lo);
    try testing.expectEqual(@as(usize, 5), rng.hi);
}

test "TextInput multiline: measure returns height = line_count * line_height" {
    // With line_count = 3 and cell line_height = 1, measure should return h = 3.
    const ctx = core.layout.cell; // line_height = 1, textWidth = unicode display width
    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("A\nB\nC"); // 3 lines
    const sz = ti.control.vtable.measure(&ti.control, .{ .w = 80, .h = 40 }, ctx);
    try testing.expectEqual(@as(u16, 3), sz.h);
    try testing.expectEqual(@as(u16, 2), sz.w); // widest line = "A" or "B" or "C" = 1; +1 caret = 2
}

test "TextInput multiline: render lays out N lines — each line appears on its own surface row" {
    // A 40×5 surface; fill a 3-line multiline control and check that each line's chars land on
    // the expected row (y=0, y=1, y=2).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var s = try core.Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);

    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("Foo\nBar\nBaz");
    ti.control.rect = .{ .x = 0, .y = 0, .w = 40, .h = 5 };
    ti.control.focused = false; // unfocused: no caret, simplest render path
    ti.control.vtable.render(&ti.control, &s);

    // Row 0 should have 'F', 'o', 'o' at x=0,1,2
    try testing.expectEqualStrings("F", s.at(0, 0).glyph());
    try testing.expectEqualStrings("o", s.at(1, 0).glyph());
    try testing.expectEqualStrings("o", s.at(2, 0).glyph());
    // Row 1 should have 'B', 'a', 'r'
    try testing.expectEqualStrings("B", s.at(0, 1).glyph());
    try testing.expectEqualStrings("a", s.at(1, 1).glyph());
    try testing.expectEqualStrings("r", s.at(2, 1).glyph());
    // Row 2 should have 'B', 'a', 'z'
    try testing.expectEqualStrings("B", s.at(0, 2).glyph());
    try testing.expectEqualStrings("a", s.at(1, 2).glyph());
    try testing.expectEqualStrings("z", s.at(2, 2).glyph());
    // Row 3 should be blank (no 4th line)
    try testing.expectEqualStrings(" ", s.at(0, 3).glyph());
}

test "TextInput multiline: caret bounds — empty last line after trailing newline" {
    // "AB\n" has two lines: line 0="AB", line 1="" (empty after trailing '\n').
    // Down from line 0 should land at the empty line (caret = 3 = len).
    // Up from empty line should return to line 0 at col 0 (empty line → col=0 clamps to 0).
    var ti = TextInput.init();
    ti.multiline = true;
    ti.setText("AB\n");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home (line-start of line 1, the empty one) → 3
    try testing.expectEqual(@as(usize, 3), ti.caret); // already at 3 (setText → caret=end=3)
    _ = ti.control.keystroke(Keystroke.key(.arrow_up)); // Up → land on "AB" at col min(0, 2) = 0
    try testing.expectEqual(@as(usize, 0), ti.caret);
    _ = ti.control.keystroke(Keystroke.key(.arrow_down)); // Down → back to empty line, caret = 3
    try testing.expectEqual(@as(usize, 3), ti.caret);
}

// ── S5: native pixel paint — TextBox (the USER32 EDIT: sunken frame + text + caret) ────────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

// Distinct bevel/accent/fg colors so each pixel edge is identifiable; pixel metrics enabled.
const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

test "TextInput native paint: a SUNKEN frame — shadow top/left, lit bottom/right (recessed)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("Hi");
    ti.control.native_paint = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &native_test_theme);

    // SUNKEN: top/left reads the calculated shadow (a darken of the lit edge), bottom/right the lit edge — the inverse of a raised button.
    const light = rgbaOf(.cyan); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(light, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0)); // top-left → shadow (sunken)
    try testing.expectEqual(shadow, ps.get(0, 5)); // left edge → shadow
    try testing.expectEqual(light, ps.get(63, 23)); // bottom-right → lit
    try testing.expectEqual(light, ps.get(63, 18)); // right edge → lit
}

test "TextInput native paint: focused draws a focus ring + caret in the accent color" {
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("Hi");
    ti.control.native_paint = true;
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &native_test_theme);

    // The focus ring inks the accent (yellow) at focus_ring_inset (=1). Scan the inset top row.
    const accent = rgbaOf(.yellow);
    var found = false;
    var x: u32 = 1;
    while (x <= 62) : (x += 1) {
        if (ps.get(x, 1) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found);
}

test "TextInput native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("Hi");
    ti.control.native_paint = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!ti.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TextInput native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var ti = TextInput.init(); // native_paint = false (default)
    ti.setText("AB");
    _ = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    ti.control.focused = true;
    ti.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqualStrings("|", s.at(2, 0).glyph()); // caret unperturbed by the paint slot
}

// ── S5 caret-position + selection tests (native paint) ──────────────────────────────────────────
//
// Geometry: default PixelMetrics (bevel_width=2, control_pad=4) → pad=6 → tx=6, ty=6.
// Font: font8x8, cell_w=8. Accent = .yellow → palette[3] = 0xAA5500; bg = .black → 0x000000.
//
// Pixel identity probes use row 2 (y = ty+2 = 8) of a glyph cell:
//   'A' glyph row 2 = 0xCC → col 0 (MSB) IS lit   → accent (yellow) when text_rgba = accent.
//   '|' glyph row 2 = 0x18 → col 0 (MSB) NOT lit  → bg (black).
//   'B' glyph row 2 = 0x66 → col 0 (MSB) NOT lit  → bg color (whatever the bg is for that region).

test "TextInput native paint: caret x tracks cursor index (not always end-of-text)" {
    // Two surfaces: one with caret at 2 (end of "AB"), one with caret at 0 (Home).
    var ps_end = try PixelSurface.init(testing.allocator, 80, 24);
    defer ps_end.deinit(testing.allocator);
    var ps_home = try PixelSurface.init(testing.allocator, 80, 24);
    defer ps_home.deinit(testing.allocator);

    var ti = TextInput.init();
    ti.setText("AB"); // caret = 2 (end)
    ti.control.native_paint = true;
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 24 };

    // Paint with caret at end (2): layout is A B | — 'A' occupies the first cell at x=6.
    var p1 = PixelPainter.init(&ps_end, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    ti.control.paint(&p1, ti.control.rect, &native_test_theme);

    // Paint with caret at 0 (Home): layout is | A B — '|' occupies the first cell at x=6.
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    try testing.expectEqual(@as(usize, 0), ti.caret);
    var p2 = PixelPainter.init(&ps_home, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    ti.control.paint(&p2, ti.control.rect, &native_test_theme);

    // Pixel (tx, ty+2) = (6, 8): col 0 of the first 8-px glyph cell, row 2.
    //   Caret at end: 'A' is at x=6 → 'A' col-0 IS lit → accent (yellow).
    //   Caret at home: '|' is at x=6 → '|' col-0 NOT lit → bg (black).
    const accent_rgba: Rgba = rgbaOf(.yellow);
    const bg_rgba: Rgba = 0x000000;
    try testing.expectEqual(accent_rgba, ps_end.get(6, 8)); // 'A' at x=6, col 0 row 2 lit
    try testing.expectEqual(bg_rgba, ps_home.get(6, 8)); // '|' at x=6, col 0 row 2 NOT lit
}

test "TextInput native paint: selection range is highlighted with accent fill" {
    var ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("ABC");
    ti.control.native_paint = true;
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 24 };

    // Select B (bytes 1..2): Home → Right → Shift-Right.
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.key(.arrow_right)); // Right → caret=1
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: anchor=1, caret=2 (B selected)
    try testing.expectEqual(@as(usize, 1), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.hi);

    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &native_test_theme);

    // 'A' at x=6 (pre-sel, normal text): 'A' col 0 row 2 IS lit → accent (yellow). ✓
    // 'B' at x=14 (selected): painted with sel_fg=black on accent_fill=yellow.
    //   'B' col 0 row 2 NOT lit → background = accent_fill (yellow). ✓
    // 'C' at x=22 (post-sel, normal text): 'C' glyph row 2 = 0xC0 → col 0 IS lit → accent. ✓
    const accent: Rgba = rgbaOf(.yellow); // = 0xAA5500 both as ink and as fill in default palette
    try testing.expectEqual(accent, ps.get(6, 8)); // 'A' col 0 row 2 lit (pre-sel, accent ink)
    try testing.expectEqual(accent, ps.get(14, 8)); // 'B' col 0 row 2 NOT lit → accent_fill bg
    try testing.expectEqual(accent, ps.get(22, 8)); // 'C' col 0 row 2 lit (post-sel, accent ink)

    // Without the selection fix, 'B' at x=14 would be drawn on bg_rgba (black), so ps.get(14, 8)
    // would be 0x000000. The expectEqual above confirms selection IS being painted.
}

test "TextInput: a Private Use scalar is text" {
    inline for (.{ 0xF004, 0xF00E, 0xE0A0 }) |cp| {
        var ti = TextInput.init();
        ti.setText("ab");
        try testing.expect(ti.control.keystroke(Keystroke.char(cp)));
        var want: [8]u8 = undefined;
        @memcpy(want[0..2], "ab");
        const n = try std.unicode.utf8Encode(cp, want[2..]);
        try testing.expectEqualStrings(want[0 .. 2 + n], ti.slice());
        try testing.expectEqual(@as(usize, 2 + n), ti.caret);
    }
    try testing.expect(TextInput.init().control.takesKeys());
    try testing.expect(TextInput.init().control.on_keystroke != null);
}

test "TextInput: Ctrl with a letter is only the clipboard chords" {
    var ti = TextInput.init();
    ti.on_submit = testOnSubmit;
    ti.setText("abc");
    test_submit_count = 0;
    try testing.expect(!ti.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expectEqual(@as(u32, 0), test_submit_count);
    _ = ti.control.keystroke(Keystroke.with(.h, .{ .ctrl = true }));
    try testing.expectEqualStrings("abc", ti.slice());
    try testing.expect(!ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true, .shift = true })));
}

test "TextInput: Shift is read on the key, not a separate code" {
    var ti = TextInput.init();
    ti.setText("abc");
    _ = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .shift = true }));
    try testing.expectEqual(@as(usize, 2), ti.caret);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 3), ti.selRange().?.hi);
    _ = ti.control.keystroke(Keystroke.key(.arrow_left));
    try testing.expectEqual(@as(usize, 2), ti.caret);
    try testing.expect(ti.selRange() == null);
    _ = ti.control.keystroke(Keystroke.with(.home, .{ .shift = true }));
    try testing.expectEqual(@as(usize, 0), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.hi);
    _ = ti.control.keystroke(Keystroke.key(.end));
    _ = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .ctrl = true }));
    try testing.expectEqual(@as(usize, 2), ti.caret);
}
