//! `TextInput` — a single-line editable text field (the WPF TextBox / win32 EDIT / GTK Entry equivalent).
//! Multi-line text is `TextArea`.
//!
//! **Buffer model**: owns a fixed-capacity inline byte buffer (`buf: [cap]u8` where `cap` is the comptime
//! parameter, default 256 via the `TextInput` alias). No heap allocation — the control is self-contained
//! and stack-placeable. A caller that needs a different capacity uses `TextInputTyped(N)` directly.
//! The buffer stores raw UTF-8; `ed` (`text/edit.zig`) holds the length, caret and selection anchor, and every
//! edit goes through the edit core, which refuses what does not fit and reports what changed.
//!
//! **Reactivity**: `on_change` callback (the same model as `Checkbox`). `TextInput` is an *output* source
//! (user types → data flows out), so a pull-side inbound `Signal` would be backwards. An outbound
//! `Signal([]const u8)` write-through is supported via `bindOutput`: a change publishes the live buffer slice
//! with `Signal.replace`, before `on_change` runs, so any control bound to that signal auto-invalidates. Both
//! hooks may coexist.
//!
//! **Semantic face**: `role = .field`, focusable (`on_keystroke` set), renders text + a visible "|" caret when
//! focused. Consumes `s.theme` for colors (fg unfocused / accent focused). Maps to `WidgetKind.edit`.
//!
//! **Key bindings**: printable Unicode scalars insert at caret (UTF-8 encoded); Backspace and Delete
//! delete one scalar left / right; Left / Right move caret; Home / End jump to bounds. The same keys with
//! Shift extend the selection. Ctrl+A selects all. Ctrl+X cuts, Ctrl+C copies, Ctrl+V pastes (exactly Ctrl).
//! Enter fires `on_submit` when set. Up, Down, Tab, Escape are NOT consumed so a FocusRing can act on them.
//!
//! **Selection model**: `ed.anchor` is set to the caret byte position when a shift-navigation key is
//! pressed; subsequent shift-navigation extends from the anchor. Plain navigation collapses the selection.
//! Selection is rendered with swapped fg/bg (inverse highlight) on the selected cells. Typing or
//! Backspace with an active selection replaces / deletes the selected range.
//!
//! **Clipboard**: the in-toolkit slot is `core.clipboard`'s (`copy` / `pasteText`), shared by every text
//! control, so text copied in one field pastes into any other; `copy` also offers the text to the host's
//! clipboard when one is installed. Cut deletes only when the copy took. A masked field copies nothing, and cut
//! only deletes.
//!
//! **IME composition**: `VTable.text_preedit` hands the field the composition in progress; it is drawn underlined at the
//! caret (`text_row`), measured, and anchors `text_caret` at its cursor, but is never in `slice()`, `widget()`, `on_change`
//! or `out_sig`. A non-empty composition over a selection deletes the selection first. A key, `setText` or a native
//! read-back ends it.
//!
//! **Horizontal view** (`first`, `pre_first`): a field wider than its rect draws from `first`, a cluster start, so the caret stays visible. Every
//! key, composition change, resize and caret placement moves it only as far as needed (`text_row.fitView`, measuring whole runs, so a face that
//! kerns agrees with measure and paint): the caret keeps its own cell free at the right and a margin of text around it (none for a pointer
//! placement, which must not move the text under the pointer), and deleting pulls the text back so no room is left empty. A composition longer
//! than the room is drawn from `pre_first` inside it, with its cursor or clause in view. The cell look counts columns, the native look pixels
//! through the same measure. The pointer maps through the view against what was last drawn (`caret_drawn`; the caret's cell and a composition
//! shift the text after them); a drag past an edge steps the caret only on the router's repeats of the held press (`PointerRouter.held`; the
//! control keeps no timer). `VTable.semanticScroll` sets the view for a client (held until a key or caret move needs the caret), `text_caret`
//! (the IME candidate position, kept inside the field) and the UI Automation text model (`SemanticCaret.hview`, `hcaret`) follow it.
//! There is no placeholder text: a TextInput draws only its text.
//!
//! **Caret render**: mid-text caret is rendered by walking grapheme clusters to find the caret column,
//! emitting "|" there, and rendering the remainder of the text shifted right by one column (`text_row.zig`).
//!
//! **Mask mode** (`mask = true`): a secret field (a passphrase). Every display face shows one `*` per
//! grapheme cluster instead of the real glyphs — the cell render, the pixel paint, AND the semantic
//! `widget()` projection (a masked field must not leak its secret into a published projection either).
//! Editing semantics are unchanged (the buffer holds the real text; `slice()` still returns it — the
//! CALLER is trusted, the screen/projection is not). Caret and selection render over the stars.
//! The win32 native EDIT is the one exception: `nativeWidget()` carries the real text in `NativeWidget.payload.edit.password_text` (`password`
//! set, `text` stays the stars) so the EDIT is realized with ES_PASSWORD, draws the mask itself and reads typing back.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const text_mod = @import("../text/text.zig");
const edit = text_mod.edit;
const unicode = @import("../text/unicode.zig");
const pointer = @import("../input/pointer.zig");
const text_row = @import("text_row.zig");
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
        /// Inline byte buffer; the text is `buf[0..ed.len]`. Always valid UTF-8 at character boundaries.
        buf: [cap]u8 = undefined,
        /// Length, caret and selection anchor over `buf` (`text/edit.zig`).
        ed: edit.State = .{},
        /// Optional callback fired on every change. Receives the current text slice.
        on_change: ?*const fn (*Control, text: []const u8, ctx: ?*anyopaque) void = null,
        /// Optional submit hook (the prompt-line contract, 01KZYVNDZ): Enter fires this with the current
        /// text and is CONSUMED (without it Enter passes through to the host, the historical behavior).
        /// The handler typically acts on the text then calls `setText("")` to clear the prompt. The win32
        /// native face honors the same hook: the message pump intercepts VK_RETURN on a focused `.edit`
        /// HWND, reads the native text back into the model (`Control.set_text`), and fires this — see
        /// `pumpUntilClosed`.
        on_submit: ?*const fn (*Control, text: []const u8, ctx: ?*anyopaque) void = null,
        /// Optional outbound signal: a change publishes `slice()` to it with `Signal.replace`, before `on_change`.
        /// The edit core reports a change before it writes, so no shadow copy of the old text is kept.
        out_sig: ?*Signal([]const u8) = null,
        /// Mask mode: display one `*` per grapheme cluster on every face (cell render, pixel paint,
        /// semantic projection). The buffer keeps the real text; `slice()` is the trusted read. Change it at
        /// runtime with `setMask`, which marks the control so the native EDIT's ES_PASSWORD follows on the next sync.
        mask: bool = false,
        /// The IME composition in progress (`VTable.text_preedit`): drawn at the caret, never in the buffer.
        preedit: edit.Preedit = .{},
        /// The first drawn byte of the text, a cluster start: the horizontal view (see the module doc).
        first: usize = 0,
        /// Where the composition is drawn from when it is longer than the room (`text_row.View`); 0 otherwise.
        pre_first: usize = 0,
        /// The room (`availOf`) the view was last fitted to the caret in.
        fit_avail: u32 = 0,
        /// A client scrolled the view (`semanticScroll`): a relayout holds it where it is; the next edit or caret move clears this.
        client_view: bool = false,
        /// The last paint drew the caret (the field was `focusLit`): what a press maps against, since the press itself focuses the field.
        caret_drawn: bool = false,
        /// A primary press in the field holds the pointer: moves extend the selection.
        dragging: bool = false,

        /// The comptime star pool mask mode slices its display text from (a cluster is ≥ 1 byte, so
        /// cluster-count ≤ cap and any masked view fits). Immutable — no per-instance mask buffer.
        const STARS: [cap]u8 = @splat('*');

        /// The DISPLAY text for `txt`: the real slice, or (mask mode) one `*` per cluster out of the
        /// comptime star pool. The semantic projection and the unfocused cell draw route through this.
        fn displayOf(self: *const Self, txt: []const u8) []const u8 {
            return if (self.mask) STARS[0..text_row.clusterCount(txt)] else txt;
        }

        fn deco(self: *const Self) text_row.Deco {
            return .{
                .caret = self.ed.caret,
                .sel = self.selRange(),
                .mask = self.mask,
                .preedit = self.preedit.slice(),
                .pre_cur = if (self.preedit.active()) self.preedit.cur else null,
            };
        }

        /// `VTable.text_preedit`: a non-empty composition over a selection first deletes the selection (one change).
        fn preeditFn(c: *Control, txt: []const u8, cursor: ?core.PreeditCursor) void {
            const self: *Self = @fieldParentPtr("control", c);
            if (txt.len > 0) if (edit.selection(self.ed) != null) self.notifyChange(edit.deleteLeft(&self.buf, &self.ed));
            self.preedit.set(txt, cursor);
            self.pre_first = 0;
            self.reveal();
            self.control.invalidate(.measure);
        }

        /// End an active composition (a key, `setText` or a native read-back replaces what it was anchored to).
        fn dropPreedit(self: *Self) void {
            if (!self.preedit.active()) return;
            self.preedit.clear();
            self.pre_first = 0;
            self.control.invalidate(.measure);
        }

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = arrangeFn,
            .render = renderFn,
            .children = core.noopChildren,
            .native = .{ .widget = widgetFn },
            .paint = paintFn,
            .text_caret = caretFn,
            .text_preedit = preeditFn,
            .semanticCaret = semanticCaretFn,
            .semanticSelect = semanticSelectFn,
            .semanticScroll = semanticScrollFn,
        };

        /// The room for text in `ctx`'s unit, from a rect `w` wide: the rect less the frame's inset (native look).
        fn availOf(ctx: core.LayoutContext, w: u16) u32 {
            return @as(u32, w) -| 2 * @as(u32, ctx.fieldInset());
        }

        fn view(self: *const Self) text_row.View {
            return .{ .first = self.first, .pre_first = self.pre_first };
        }

        fn setView(self: *Self, v: text_row.View) void {
            self.first = v.first;
            self.pre_first = v.pre_first;
        }

        /// Move the view just far enough to show the caret (and pull it back after a delete), in the unit last measured in. Nothing before
        /// the field has been measured and given a rect: the paint then shows what fits of the text from where the view stands.
        fn fit(self: *Self, mode: text_row.Fit) void {
            const ctx = self.control.last_ctx orelse return;
            if (self.control.rect.w == 0) return;
            self.fit_avail = availOf(ctx, self.control.rect.w);
            self.client_view = false;
            self.setView(text_row.fitView(ctx, self.slice(), self.deco(), self.view(), self.fit_avail, mode));
        }

        fn reveal(self: *Self) void {
            self.fit(.follow);
        }

        /// The view as drawn in `m`'s unit over `avail` room: held where it is, except that it starts no later than the point from which
        /// all of the text fills the room.
        fn viewHeld(self: *const Self, m: anytype, avail: u32) text_row.View {
            return text_row.fitView(m, self.slice(), self.deco(), self.view(), avail, .hold);
        }

        /// What the last paint drew of the row: the caret and the composition in a lit field, the text alone otherwise.
        fn drawnDeco(self: *const Self) text_row.Deco {
            return if (self.caret_drawn) self.deco() else .{ .mask = self.mask };
        }

        /// A new width re-fits the view to the caret; a view a client scrolled is held (a relayout in another unit changes the width
        /// without anything having moved the caret).
        fn arrangeFn(c: *Control, _: Rect) void {
            const self: *Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return;
            const avail = availOf(ctx, c.rect.w);
            if (self.client_view) {
                self.setView(self.viewHeld(ctx, avail));
                self.fit_avail = avail;
            } else if (avail != self.fit_avail) self.reveal();
        }

        /// Whether the row shows the caret's one-cell `|`: the field was lit when painted, nothing is selected, no composition stands in for it.
        fn glyphShown(self: *const Self) bool {
            return self.caret_drawn and self.selRange() == null and !self.preedit.active();
        }

        /// `VTable.semanticCaret`: the caret and the selection anchor, as bytes of `slice()`, and the horizontal view.
        fn semanticCaretFn(c: *const Control) core.SemanticCaret {
            const self: *const Self = @fieldParentPtr("control", c);
            const t = self.slice();
            return .{
                .caret = self.ed.caret,
                .anchor = self.ed.anchor orelse self.ed.caret,
                .hview = @min(self.first, self.ed.len),
                .hcaret = if (self.glyphShown()) text_row.floorCluster(t, self.ed.caret) else null,
            };
        }

        /// `VTable.semanticSelect`: the selection `[lo, hi)` with the caret at `hi` (UI Automation's `Select`); both ends snap down to a scalar.
        fn semanticSelectFn(c: *Control, lo: usize, hi: usize) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.dropPreedit();
            const t = self.slice();
            const a = unicode.floorScalar(t, @min(lo, t.len));
            const b = unicode.floorScalar(t, @min(hi, t.len));
            const was = self.ed;
            self.ed.caret = b;
            self.ed.anchor = if (a == b) null else a;
            if (was.caret != self.ed.caret or was.anchor != self.ed.anchor) self.control.invalidate(.visual);
            self.reveal();
        }

        /// `VTable.semanticScroll`: the view that puts the cluster holding `offset` at the left edge (`align_top`) or the right (the view a
        /// client asked for stays where it is until the next edit or caret move brings the caret back).
        fn semanticScrollFn(c: *Control, offset: usize, align_top: bool) void {
            const self: *Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return;
            if (c.rect.w == 0) return;
            const t = self.slice();
            const at = text_row.floorCluster(t, @min(offset, t.len));
            const avail = availOf(ctx, c.rect.w);
            const glyph_at: ?usize = if (self.glyphShown()) text_row.floorCluster(t, self.ed.caret) else null;
            const want = if (align_top) at else text_row.firstEndingAt(ctx, t, self.mask, at + clusterLen(t, at), avail, glyph_at);
            const was = self.view();
            self.setView(text_row.fitView(ctx, t, self.deco(), .{ .first = want }, avail, .hold));
            self.fit_avail = avail;
            self.client_view = true;
            if (self.first != was.first or self.pre_first != was.pre_first) c.invalidate(.visual);
        }

        fn clusterLen(t: []const u8, at: usize) usize {
            var it = text_mod.GraphemeIterator.init(t[at..]);
            return if (it.next()) |cl| cl.bytes.len else 0;
        }

        /// `Control.on_pointer_event`: a primary press puts the caret at the cluster boundary under it (Shift extends the selection) and holds
        /// the pointer; moves extend the selection to the nearest boundary in the room. The view moves only for a repeat of the held press
        /// (`PointerRouter.held`) while the pointer is past an edge: one cluster per repeat, which scrolls.
        fn onPointer(c: *Control, ev: pointer.PointerEvent, _: core.CapSet) bool {
            const self: *Self = @fieldParentPtr("control", c);
            switch (ev.phase) {
                .down => {
                    if (ev.button != .primary or ev.synthetic or c.sem_state.disabled) return false;
                    const ctx = c.last_ctx orelse return false;
                    const pos = self.placeAt(ctx, ev.x, true);
                    // a press in the composition leaves it standing (its session commits it); anywhere else it is gone
                    if (!(self.preedit.active() and pos == self.ed.caret)) self.dropPreedit();
                    self.dragging = true;
                    self.moveTo(pos, ev.mods.shift);
                    self.fit(.tight);
                    return true;
                },
                .move => {
                    if (!self.dragging) return false;
                    const ctx = c.last_ctx orelse return true;
                    const x = ev.x - @as(i32, ctx.fieldInset());
                    const avail: i32 = @intCast(availOf(ctx, c.rect.w));
                    if (ev.repeat and (x < 0 or x >= avail)) {
                        self.moveTo(if (x < 0) edit.left(&self.buf, self.ed) else edit.right(&self.buf, self.ed), true);
                        self.fit(.follow);
                    } else {
                        self.moveTo(self.placeAt(ctx, ev.x, false), true);
                        self.fit(.tight);
                    }
                    return true;
                },
                .up => {
                    self.dragging = false;
                    return false;
                },
                .enter, .leave => return false,
            }
        }

        /// The cluster boundary the press at the control-relative `x` puts the caret on, mapped against what was last drawn (the caret's
        /// cell, or the composition, shifts the text after it). It stays inside the room: a boundary whose caret would not fit there
        /// without moving the text is given up for the one before it, so a press never shifts the row. `exact` is a press, which takes the
        /// point as it is; a move outside the field is clamped into it first.
        fn placeAt(self: *const Self, ctx: core.LayoutContext, x: i32, exact: bool) usize {
            const avail = availOf(ctx, self.control.rect.w);
            const v = self.viewHeld(ctx, avail);
            const t = self.slice();
            const rel = x - @as(i32, ctx.fieldInset());
            const px = if (exact) rel else std.math.clamp(rel, 0, @as(i32, @intCast(avail)) - 1);
            var pos = text_row.offsetAtX(ctx, t, v.first, text_row.clipDeco(self.drawnDeco(), v.pre_first), px);
            var guard: u8 = 0;
            while (guard < 8 and pos > v.first) : (guard += 1) {
                const f = text_row.fitView(ctx, t, .{ .caret = pos, .mask = self.mask }, v, avail, .tight);
                if (f.first == v.first) break;
                pos = text_row.floorCluster(t, pos - 1);
            }
            return pos;
        }

        /// The caret's rect in the unit last measured in: the width before the caret (the same grapheme walk
        /// both faces paint), inset by the frame in the native look, and kept inside the field: a caret a client scrolled out of view
        /// is at the edge it left by (the IME candidate window and the a11y caret rect stay on the control).
        fn caretFn(c: *const Control) Rect {
            const self: *const Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return .{};
            const pad: u16 = if (ctx.pixel) |m| m.fieldInset() else 0;
            const avail = availOf(ctx, c.rect.w);
            const v = self.viewHeld(ctx, avail);
            const cw = ctx.textWidth("|");
            const adv: u32 = text_row.caretAdvance(ctx, self.slice()[v.first..], v.first, text_row.clipDeco(self.deco(), v.pre_first));
            return .{
                .x = c.rect.x +| pad +| @as(u16, @intCast(@min(adv, avail -| cw))),
                .y = c.rect.y +| pad,
                .w = cw,
                .h = ctx.line_height,
            };
        }

        /// The display width of the composition (stars when masked).
        fn preeditWidth(self: *const Self, ctx: core.LayoutContext) u16 {
            if (!self.preedit.active()) return 0;
            const p = self.preedit.slice();
            return if (self.mask) ctx.textWidth(STARS[0..@min(text_row.clusterCount(p), STARS.len)]) else ctx.textWidth(p);
        }

        fn widgetFn(c: *const Control) core.NativeWidget {
            const self: *const Self = @fieldParentPtr("control", c);
            // Masked field ⇒ masked projection: a published semantic tree must not carry the secret.
            // `text` is the stars; the real text rides `payload.edit.password_text` for the native EDIT alone (ES_PASSWORD draws the mask).
            return .{ .text = self.displayOf(self.slice()), .payload = .{ .edit = .{ .password_text = if (self.mask) self.slice() else null } } };
        }

        /// Initialise with an empty buffer.
        pub fn init() Self {
            return .{
                .control = .{
                    .vtable = &vtable,
                    .role = .field,
                    .on_keystroke = onKeystroke,
                    .on_pointer_event = onPointer,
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
            self.dropPreedit();
            if (std.mem.eql(u8, self.slice(), txt)) return false;
            self.setText(txt);
            self.notifyChange(.changed);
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
            return edit.text(&self.buf, self.ed);
        }

        /// Turn mask mode on or off. The display width changes (one `*` per cluster vs the real text), so this
        /// re-measures; it also dirties the control, which is what makes a native sync re-style its EDIT.
        pub fn setMask(self: *Self, on: bool) void {
            if (self.mask == on) return;
            self.mask = on;
            self.reveal();
            self.control.invalidate(.measure);
        }

        /// Replace the whole text, cut at a scalar boundary if longer than `cap`; silent: no callbacks. Caret to the end.
        pub fn setText(self: *Self, txt: []const u8) void {
            self.dropPreedit();
            _ = edit.load(&self.buf, &self.ed, txt);
            self.first = 0;
            self.pre_first = 0;
            self.reveal();
            // .measure, not just .visual: measureFn derives its Size from the content width, and `.measure`
            // cascades to `.arrange`/`.visual` too (Control.invalidate).
            self.control.invalidate(.measure);
        }

        /// Wire an outbound signal: later changes publish the text to it.
        pub fn bindOutput(self: *Self, sig: *Signal([]const u8)) void {
            self.out_sig = sig;
        }

        /// The normalized [lo, hi) byte range of the active selection, or null if none (a zero-width
        /// selection is none).
        pub fn selRange(self: *const Self) ?edit.Range {
            return edit.selection(self.ed);
        }

        /// What an edit did. `.rejected`: nothing happened. Otherwise the signal is written (when the edit
        /// changed the text, or the signal no longer reads this buffer: an outside writer moved it) and then
        /// `on_change` runs, so a handler that reads the signal never sees the old length over new bytes.
        fn notifyChange(self: *Self, o: edit.Outcome) void {
            if (o == .rejected) return;
            self.control.invalidate(.visual);
            const txt = self.slice();
            if (self.out_sig) |sig| {
                const cur = sig.get();
                if (o == .changed or cur.ptr != txt.ptr or cur.len != txt.len) sig.replace(txt);
            }
            if (self.on_change) |h| h(&self.control, txt, self.control.ctx);
        }

        /// Move the caret; true (and a repaint) when it or the anchor changed.
        fn moveTo(self: *Self, pos: usize, extend: bool) void {
            if (edit.moveTo(&self.ed, pos, extend)) self.control.invalidate(.visual);
        }

        // ── vtable implementations ──────────────────────────────────────────────────────────────────

        fn onKeystroke(c: *Control, ks: Keystroke) bool {
            const self: *Self = @fieldParentPtr("control", c);
            const took = self.keystroke(ks);
            self.reveal();
            return took;
        }

        fn keystroke(self: *Self, ks: Keystroke) bool {
            self.dropPreedit();
            return switch (ks) {
                .text => |cp| blk: {
                    if (!core.isTextScalar(cp)) break :blk false;
                    var enc: [4]u8 = undefined;
                    const bytes = edit.encode(cp, &enc);
                    if (bytes.len == 0) break :blk false;
                    self.notifyChange(edit.insert(&self.buf, &self.ed, bytes));
                    break :blk true;
                },
                .chord => |ch| switch (ch.key) {
                    .backspace => blk: {
                        self.notifyChange(edit.deleteLeft(&self.buf, &self.ed));
                        break :blk true;
                    },
                    .delete => blk: {
                        self.notifyChange(edit.deleteRight(&self.buf, &self.ed));
                        break :blk true;
                    },
                    // ── navigation: Shift extends the selection, otherwise it collapses ────────────────
                    .arrow_left => blk: {
                        if (ch.mods.shift) {
                            self.moveTo(edit.left(&self.buf, self.ed), true);
                        } else if (edit.selection(self.ed)) |r| {
                            self.moveTo(r.lo, false);
                        } else if (self.ed.caret == 0) {
                            break :blk false;
                        } else self.moveTo(edit.left(&self.buf, self.ed), false);
                        break :blk true;
                    },
                    .arrow_right => blk: {
                        if (ch.mods.shift) {
                            self.moveTo(edit.right(&self.buf, self.ed), true);
                        } else if (edit.selection(self.ed)) |r| {
                            self.moveTo(r.hi, false);
                        } else if (self.ed.caret >= self.ed.len) {
                            break :blk false;
                        } else self.moveTo(edit.right(&self.buf, self.ed), false);
                        break :blk true;
                    },
                    .home => blk: {
                        self.moveTo(0, ch.mods.shift);
                        break :blk true;
                    },
                    .end => blk: {
                        self.moveTo(self.ed.len, ch.mods.shift);
                        break :blk true;
                    },
                    // ── select all, clipboard (exactly Ctrl) ────────────────────────────────────────────
                    .a => blk: {
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        self.moveTo(0, false);
                        self.moveTo(self.ed.len, true);
                        break :blk true;
                    },
                    .c => blk: { // copy (terminal backend intercepts this; reachable in tests + native backends)
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        if (!self.mask) if (self.selRange()) |r| {
                            _ = core.clipboard.copy(self.buf[r.lo..r.hi]);
                        };
                        break :blk true;
                    },
                    .x => blk: { // cut: a masked field only deletes; otherwise delete when the copy took
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        if (self.selRange()) |r| {
                            if (self.mask or core.clipboard.copy(self.buf[r.lo..r.hi]))
                                self.notifyChange(edit.deleteLeft(&self.buf, &self.ed));
                        }
                        break :blk true;
                    },
                    .v => blk: { // paste
                        if (!ch.mods.eql(.{ .ctrl = true })) break :blk false;
                        const clip = core.clipboard.pasteText();
                        if (clip.len > 0) self.notifyChange(edit.insert(&self.buf, &self.ed, clip));
                        break :blk true;
                    },
                    .enter => blk: { // submit when `on_submit` is set; otherwise pass through to the host
                        if (self.on_submit) |h| {
                            h(&self.control, self.slice(), self.control.ctx);
                            break :blk true; // consumed — the prompt-line contract (01KZYVNDZ)
                        }
                        break :blk false;
                    },
                    // Up, Down, Tab, Escape: always pass through to the caller.
                    else => false,
                },
            };
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *Self = @fieldParentPtr("control", c);
            if (avail.h == 0) return .{ .w = 0, .h = 0 };
            // Width = content width + the caret's cell (+ the frame's inset on both sides, native look); minimum 2 so an empty field is visible.
            const content_w = ctx.textWidth(self.displayOf(self.slice())) +| self.preeditWidth(ctx);
            const w: u16 = @min(@max(content_w +| ctx.textWidth("|") +| 2 *| ctx.fieldInset(), 2), avail.w);
            // Native: add bevel + control_pad so the sunken frame doesn't eat into the text area.
            // Cell: line_height unchanged.
            return .{ .w = w, .h = ctx.nativeControlH(avail.h) };
        }

        /// Render the text + caret + selection highlight into the surface. Unfocused: the text in the base fg
        /// color, no caret. Focused: `text_row.renderRow` (a `|` caret mid-text, or inverted selected cells).
        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *const Self = @fieldParentPtr("control", c);
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;
            const end = r.x +| r.w;
            const base: Color = s.theme.ink(.{});
            const focused = c.focusLit(s.host_focused);
            const col: Color = if (focused) s.theme.color(.accent) else base;

            @constCast(self).caret_drawn = focused; // what a press maps against: the paint's own record, as `List` keeps its selection mirror
            const v = self.viewHeld(core.layout.cell, r.w);
            if (!focused) {
                // Mask mode draws the star view, never the secret.
                _ = render.drawText(s, r.x, r.y, end, self.displayOf(self.slice()[v.first..]), col);
                return;
            }
            text_row.renderRow(s, r.x, r.y, end, col, self.slice()[v.first..], v.first, text_row.clipDeco(self.deco(), v.pre_first));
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

            // 1+2) The recessed field: flat bg fill + SUNKEN frame; `inner` is the content rect inside the
            //      bevel + control pad.
            const inner = painter.sunkenField(r, theme, m, c.style.elevationOr(.recessed));
            const bg_rgba = painter.fill(theme, .bg);

            // 3) Text + caret/selection, inset by the bevel + control pad. fg unfocused, accent focused.
            //    Mask mode paints the star view (the native face must not leak the secret).
            const base: Color = theme.ink(.{});
            const focused = c.focusLit(painter.ps.host_focused);
            const text_color: Color = if (focused) theme.color(.accent) else base;
            const text_rgba = painter.resolveColor(text_color, false);
            const ink = text_row.Ink{
                .text = text_rgba,
                .bg = bg_rgba,
                .sel_fg = painter.ink(theme, .bg),
                .sel_bg = painter.fill(theme, .accent),
                .caret = text_rgba,
            };
            // The text keeps to the field's content rect: the view starts at `first`, and what does not fit is cut at the inset, not the bevel.
            @constCast(self).caret_drawn = focused;
            const v = self.viewHeld(painter.ps.metrics, inner.w);
            var inner_painter = painter.*;
            inner_painter.clip = pixel_surface.intersectRect(painter.clip, inner);
            text_row.paintRow(&inner_painter, inner.x, inner.y, self.slice()[v.first..], v.first, if (focused) text_row.clipDeco(self.deco(), v.pre_first) else .{ .mask = self.mask }, ink);

            // 4) Focus ring — keyboard-focus affordance, inset by the theme's focus_ring metrics.
            painter.focusCue(c, theme, r, m);
        }
    };
}

/// Default TextInput with a 256-byte inline buffer.
pub const TextInput = TextInputTyped(256);

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TextInput: acceptsText comes with text_caret" {
    var ti = TextInput.init();
    try testing.expect(ti.control.acceptsText());
}

test "TextInput: maps to WidgetKind.edit" {
    var ti = TextInput.init();
    const wgt = ti.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.edit, wgt.kind());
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
    const w = ti.control.nativeWidget().?;
    try testing.expect(w.isPassword());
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
    const wgt = ti.control.nativeWidget().?;
    try testing.expectEqualStrings("********", wgt.text);
    ti.mask = false; // an unmasked field still projects its real text
    const plain = ti.control.nativeWidget().?;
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
    try testing.expectEqual(@as(usize, 3), ti.ed.caret);
}

test "TextInput: inserts printable chars at caret, caret advances" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('H'));
    _ = ti.control.keystroke(Keystroke.char('i'));
    try testing.expectEqualStrings("Hi", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
}

test "TextInput: Backspace deletes the char left of caret" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    _ = ti.control.keystroke(Keystroke.char('C'));
    _ = ti.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
}

test "TextInput: Left/Right move caret; Home/End jump to bounds" {
    var ti = TextInput.init();
    _ = ti.control.keystroke(Keystroke.char('A'));
    _ = ti.control.keystroke(Keystroke.char('B'));
    _ = ti.control.keystroke(Keystroke.char('C'));
    // caret == 3
    try testing.expect(ti.control.keystroke(Keystroke.key(.arrow_left))); // Left: consumed, caret=2
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    try testing.expect(ti.control.keystroke(Keystroke.key(.arrow_right))); // Right: consumed, caret=3
    try testing.expectEqual(@as(usize, 3), ti.ed.caret);
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → caret=len
    try testing.expectEqual(@as(usize, 3), ti.ed.caret);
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
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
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
    // Enter never inserts.
    try testing.expectEqualStrings("hey", ti.slice());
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
    try testing.expectEqual(@as(usize, 5), ti.ed.caret);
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
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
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
    ti.ed.anchor = ti.ed.caret; // both = 2
    try testing.expect(ti.selRange() == null);
}

test "TextInput: Shift-Right extends selection forward" {
    var ti = TextInput.init();
    ti.setText("ABCD");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: anchor=0, caret=1
    try testing.expectEqual(@as(usize, 0), ti.ed.anchor.?);
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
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
    try testing.expectEqual(@as(usize, 3), ti.ed.anchor.?);
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 1), rng.lo);
    try testing.expectEqual(@as(usize, 3), rng.hi);
}

test "TextInput: Shift-Home selects from caret to start" {
    var ti = TextInput.init();
    ti.setText("HELLO");
    // caret=5 (end), shift-home → select all (0..5)
    _ = ti.control.keystroke(Keystroke.with(.home, .{ .shift = true })); // Shift-Home
    try testing.expectEqual(@as(usize, 5), ti.ed.anchor.?);
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    const rng = ti.selRange().?;
    try testing.expectEqual(@as(usize, 0), rng.lo);
    try testing.expectEqual(@as(usize, 5), rng.hi);
}

test "TextInput: Shift-End selects from caret to end" {
    var ti = TextInput.init();
    ti.setText("HELLO");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.end, .{ .shift = true })); // Shift-End: anchor=0, caret=5
    try testing.expectEqual(@as(usize, 0), ti.ed.anchor.?);
    try testing.expectEqual(@as(usize, 5), ti.ed.caret);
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
    try testing.expect(ti.ed.anchor == null);
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
}

test "TextInput: plain Right collapses selection to right end" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.key(.arrow_right)); // Right → collapse to hi=1
    try testing.expect(ti.ed.anchor == null);
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
}

test "TextInput: plain Home collapses selection, caret to 0" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right from end → sel 2..3
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → collapse, caret=0
    try testing.expect(ti.ed.anchor == null);
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
}

test "TextInput: plain End collapses selection, caret to len" {
    var ti = TextInput.init();
    ti.setText("ABC");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → collapse, caret=3
    try testing.expect(ti.ed.anchor == null);
    try testing.expectEqual(@as(usize, 3), ti.ed.caret);
}

test "TextInput: typing replaces selection" {
    var ti = TextInput.init();
    ti.setText("ABCDE");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..1
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: sel 0..2
    _ = ti.control.keystroke(Keystroke.char('X')); // replace AB with X
    try testing.expectEqualStrings("XCDE", ti.slice());
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
    try testing.expect(ti.ed.anchor == null);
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
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    try testing.expect(ti.ed.anchor == null);
}

test "TextInput: Shift-Left at caret=0 is consumed (sets anchor) but caret stays 0" {
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    const consumed = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .shift = true })); // Shift-Left at start
    try testing.expect(consumed); // key consumed (anchor was set)
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    try testing.expect(ti.selRange() == null); // anchor==caret → zero-width → no range
}

test "TextInput: Shift-Right at caret=len is consumed (sets anchor) but caret stays" {
    var ti = TextInput.init();
    ti.setText("AB");
    // caret=2=len
    const consumed = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right at end
    try testing.expect(consumed);
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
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
    core.clipboard.clearSlot();
    var ti = TextInput.init();
    ti.setText("HELLO");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → 0
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right ×2 → sel 0..2 (HE)
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true })); // Ctrl-C: copy "HE"

    try testing.expectEqual(@as(usize, 2), core.clipboard.pasteText().len);
    try testing.expectEqualStrings("HE", core.clipboard.pasteText());

    // Move to end, paste
    _ = ti.control.keystroke(Keystroke.key(.end)); // End → caret=5, sel cleared
    _ = ti.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // Ctrl-V: paste "HE"
    try testing.expectEqualStrings("HELLOHE", ti.slice());
    try testing.expectEqual(@as(usize, 7), ti.ed.caret);
}

test "TextInput: Ctrl-X cuts selection to clipboard" {
    core.clipboard.clearSlot();
    var ti = TextInput.init();
    ti.setText("ABCDE");
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right ×3 → sel 0..3 (ABC)
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.x, .{ .ctrl = true })); // Ctrl-X: cut

    try testing.expectEqualStrings("ABC", core.clipboard.pasteText());
    try testing.expectEqualStrings("DE", ti.slice());
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    try testing.expect(ti.ed.anchor == null);
}

test "TextInput: Ctrl-V with selection replaces selection with clipboard" {
    core.clipboard.clearSlot();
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
    try testing.expectEqual(@as(usize, 3), ti2.ed.caret);
}

test "TextInput: Ctrl-V no-op when clipboard is empty" {
    core.clipboard.clearSlot();
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // Ctrl-V with empty clipboard
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
}

test "TextInput: Ctrl-C no-op when no selection (clipboard unchanged)" {
    core.clipboard.clearSlot();
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true })); // Ctrl-C with no selection
    try testing.expectEqual(@as(usize, 0), core.clipboard.pasteText().len);
}

test "TextInput: Ctrl-X no-op when no selection (text unchanged)" {
    core.clipboard.clearSlot();
    var ti = TextInput.init();
    ti.setText("AB");
    _ = ti.control.keystroke(Keystroke.with(.x, .{ .ctrl = true })); // Ctrl-X with no selection
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 0), core.clipboard.pasteText().len);
}

// ── S5: native pixel paint — TextBox (the USER32 EDIT: sunken frame + text + caret) ────────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;

// Distinct bevel/accent/fg colors so each pixel edge is identifiable; pixel metrics enabled.
test "TextInput native paint: a SUNKEN frame — shadow top/left, lit bottom/right (recessed)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("Hi");
    ti.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &pxt.native_theme);

    // SUNKEN: top/left reads the calculated shadow (a darken of the lit edge), bottom/right the lit edge — the inverse of a raised button.
    const light = pxt.rgbaOf(.cyan, false); // bevel_light (the LIT edge)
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
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &pxt.native_theme);

    // The focus ring inks the accent (yellow) at focus_ring_inset (=1). Scan the inset top row.
    const accent = pxt.rgbaOf(.yellow, false);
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
    ti.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    try testing.expect(!ti.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TextInput native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var ti = TextInput.init();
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
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 24 };

    // Paint with caret at end (2): layout is A B | — 'A' occupies the first cell at x=6.
    var p1 = PixelPainter.init(&ps_end, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    ti.control.paint(&p1, ti.control.rect, &pxt.native_theme);

    // Paint with caret at 0 (Home): layout is | A B — '|' occupies the first cell at x=6.
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    var p2 = PixelPainter.init(&ps_home, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    ti.control.paint(&p2, ti.control.rect, &pxt.native_theme);

    // Pixel (tx, ty+2) = (6, 8): col 0 of the first 8-px glyph cell, row 2.
    //   Caret at end: 'A' is at x=6 → 'A' col-0 IS lit → accent (yellow).
    //   Caret at home: '|' is at x=6 → '|' col-0 NOT lit → bg (black).
    const accent_rgba: Rgba = pxt.rgbaOf(.yellow, false);
    const bg_rgba: Rgba = 0x000000;
    try testing.expectEqual(accent_rgba, ps_end.get(6, 8)); // 'A' at x=6, col 0 row 2 lit
    try testing.expectEqual(bg_rgba, ps_home.get(6, 8)); // '|' at x=6, col 0 row 2 NOT lit
}

test "TextInput native paint: selection range is highlighted with accent fill" {
    var ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("ABC");
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 24 };

    // Select B (bytes 1..2): Home → Right → Shift-Right.
    _ = ti.control.keystroke(Keystroke.key(.home)); // Home → caret=0
    _ = ti.control.keystroke(Keystroke.key(.arrow_right)); // Right → caret=1
    _ = ti.control.keystroke(Keystroke.with(.arrow_right, .{ .shift = true })); // Shift-Right: anchor=1, caret=2 (B selected)
    try testing.expectEqual(@as(usize, 1), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.hi);

    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &pxt.native_theme);

    // 'A' at x=6 (pre-sel, normal text): 'A' col 0 row 2 IS lit → accent (yellow). ✓
    // 'B' at x=14 (selected): painted with sel_fg=black on accent_fill=yellow.
    //   'B' col 0 row 2 NOT lit → background = accent_fill (yellow). ✓
    // 'C' at x=22 (post-sel, normal text): 'C' glyph row 2 = 0xC0 → col 0 IS lit → accent. ✓
    const accent: Rgba = pxt.rgbaOf(.yellow, false); // = 0xAA5500 both as ink and as fill in default palette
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
        try testing.expectEqual(@as(usize, 2 + n), ti.ed.caret);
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
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 3), ti.selRange().?.hi);
    _ = ti.control.keystroke(Keystroke.key(.arrow_left));
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    try testing.expect(ti.selRange() == null);
    _ = ti.control.keystroke(Keystroke.with(.home, .{ .shift = true }));
    try testing.expectEqual(@as(usize, 0), ti.selRange().?.lo);
    try testing.expectEqual(@as(usize, 2), ti.selRange().?.hi);
    _ = ti.control.keystroke(Keystroke.key(.end));
    _ = ti.control.keystroke(Keystroke.with(.arrow_left, .{ .ctrl = true }));
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
}

// ── single-line editor on the shared edit core ───────────────────────────────────────────────────

fn typeText(ti: anytype, txt: []const u8) void {
    var it = std.unicode.Utf8View.initUnchecked(txt).iterator();
    while (it.nextCodepoint()) |cp| _ = ti.control.keystroke(Keystroke.char(cp));
}

fn selectBytes(ti: anytype, lo: usize, hi: usize) void {
    _ = edit.moveTo(&ti.ed, lo, false);
    _ = edit.moveTo(&ti.ed, hi, true);
}

test "TextInput: replacing a selection in a full field changes nothing" {
    var ti = TextInputTyped(4).init();
    test_change_count = 0;
    ti.on_change = testOnChange;
    ti.setText("abcd");
    selectBytes(&ti, 1, 2);
    try testing.expect(ti.control.keystroke(Keystroke.char(0x20AC)));
    try testing.expectEqualStrings("abcd", ti.slice());
    try testing.expectEqual(edit.Range{ .lo = 1, .hi = 2 }, ti.selRange().?);
    try testing.expectEqual(@as(u32, 0), test_change_count);
}

test "TextInput: out_sig notifies a same-length replacement, not an identical one" {
    var sig = Signal([]const u8).init("");
    var probe = TextInput.init();
    try sig.subscribe(&probe.control, .visual);
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    typeText(&ti, "ab");
    selectBytes(&ti, 1, 2);
    probe.control.needs_render = false;
    _ = ti.control.keystroke(Keystroke.char('c'));
    try testing.expect(probe.control.needs_render); // exactly the one write
    try testing.expectEqualStrings("ac", sig.get());
    selectBytes(&ti, 1, 2);
    core.clipboard.clearSlot();
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true }));
    probe.control.needs_render = false;
    _ = ti.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // pastes "c" over "c"
    try testing.expect(!probe.control.needs_render);
    try testing.expectEqualStrings("ac", sig.get());
}

var test_seen_sig: [16]u8 = undefined;
var test_seen_len: usize = 0;
fn seeSignal(c: *Control, _: []const u8, _: ?*anyopaque) void {
    const sig: *Signal([]const u8) = @ptrCast(@alignCast(c.ctx.?));
    test_seen_len = sig.get().len;
    @memcpy(test_seen_sig[0..test_seen_len], sig.get());
}

test "TextInput: out_sig is current when on_change runs" {
    var sig = Signal([]const u8).init("");
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    ti.control.ctx = &sig;
    ti.on_change = seeSignal;
    test_seen_len = 0;
    _ = ti.control.keystroke(Keystroke.char('x'));
    try testing.expectEqualStrings("x", test_seen_sig[0..test_seen_len]);
}

test "TextInput: out_sig reconciles an external write even for an unchanged edit" {
    var sig = Signal([]const u8).init("");
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    typeText(&ti, "abc");
    sig.set("zzz"); // an outside writer
    _ = ti.control.keystroke(Keystroke.with(.a, .{ .ctrl = true }));
    typeText(&ti, "abc"); // select-all, retype the same text char by char; the first key is .changed
    try testing.expectEqualStrings("abc", sig.get());
    // The same-text replace itself (.unchanged) must still repair the signal.
    sig.set("zzz");
    _ = ti.control.keystroke(Keystroke.with(.a, .{ .ctrl = true }));
    core.clipboard.clearSlot();
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true }));
    _ = ti.control.keystroke(Keystroke.with(.v, .{ .ctrl = true })); // select-all, paste the same text
    try testing.expectEqualStrings("abc", ti.slice());
    try testing.expectEqualStrings("abc", sig.get());
}

test "TextInput: Delete removes the scalar to the right" {
    var ti = TextInput.init();
    ti.setText("a€b");
    _ = ti.control.keystroke(Keystroke.key(.home));
    try testing.expect(ti.control.keystroke(Keystroke.key(.delete)));
    try testing.expectEqualStrings("€b", ti.slice());
    _ = ti.control.keystroke(Keystroke.key(.delete));
    try testing.expectEqualStrings("b", ti.slice());
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    _ = ti.control.keystroke(Keystroke.key(.end));
    try testing.expect(ti.control.keystroke(Keystroke.key(.delete))); // at the end: consumed, nothing to do
    try testing.expectEqualStrings("b", ti.slice());
}

test "TextInput: Ctrl+A selects everything" {
    var ti = TextInput.init();
    ti.setText("hello");
    _ = ti.control.keystroke(Keystroke.key(.home));
    try testing.expect(ti.control.keystroke(Keystroke.with(.a, .{ .ctrl = true })));
    try testing.expectEqual(edit.Range{ .lo = 0, .hi = 5 }, ti.selRange().?);
    try testing.expect(!ti.control.keystroke(Keystroke.with(.a, .{ .ctrl = true, .shift = true })));
}

test "TextInput: Up and Down are declined" {
    var ti = TextInput.init();
    ti.setText("hello");
    try testing.expect(!ti.control.keystroke(Keystroke.key(.arrow_up)));
    try testing.expect(!ti.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(usize, 5), ti.ed.caret);
}

test "TextInput: Enter never inserts" {
    var ti = TextInput.init();
    ti.setText("ab");
    try testing.expect(!ti.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqualStrings("ab", ti.slice());
}

test "TextInput: a masked field copies nothing and cut only deletes" {
    var ti = TextInput.init();
    ti.mask = true;
    ti.setText("secret");
    _ = core.clipboard.copy("old");
    _ = ti.control.keystroke(Keystroke.with(.home, .{ .shift = true }));
    _ = ti.control.keystroke(Keystroke.with(.c, .{ .ctrl = true }));
    try testing.expectEqualStrings("old", core.clipboard.pasteText());
    _ = ti.control.keystroke(Keystroke.with(.x, .{ .ctrl = true }));
    try testing.expectEqualStrings("", ti.slice());
    try testing.expectEqualStrings("old", core.clipboard.pasteText());
}

test "TextInput: copy in one field pastes in another type's field" {
    core.clipboard.clearSlot();
    var a = TextInputTyped(16).init();
    a.setText("shared");
    _ = a.control.keystroke(Keystroke.with(.a, .{ .ctrl = true }));
    _ = a.control.keystroke(Keystroke.with(.c, .{ .ctrl = true }));
    var b = TextInputTyped(64).init();
    _ = b.control.keystroke(Keystroke.with(.v, .{ .ctrl = true }));
    try testing.expectEqualStrings("shared", b.slice());
}

test "TextInput: setText cuts at a scalar boundary" {
    var ti = TextInput.init();
    var src: [257]u8 = undefined;
    @memset(src[0..255], 'a');
    @memcpy(src[255..], "é");
    ti.setText(&src);
    try testing.expectEqual(@as(usize, 255), ti.slice().len);
    try testing.expectEqual(@as(usize, 255), ti.ed.caret);
}

// ── IME composition (01M972P6X) ──────────────────────────────────────────────────────────────────

var pre_changes: u32 = 0;
fn countPre(_: *Control, _: []const u8, _: ?*anyopaque) void {
    pre_changes += 1;
}

fn preField(txt: []const u8, caret: usize, w: u16) TextInput {
    var ti = TextInput.init();
    ti.setText(txt);
    _ = edit.moveTo(&ti.ed, caret, false);
    ti.control.focused = true;
    ti.control.last_ctx = core.layout.cell;
    ti.control.rect = .{ .x = 0, .y = 0, .w = w, .h = 1 };
    return ti;
}

fn cellsOf(ti: *const TextInput, w: u16) !Surface {
    var s = try Surface.init(testing.allocator, w, 1);
    ti.control.render(&s);
    return s;
}

test "the preedit is drawn at the caret, underlined, and is not in the text" {
    pre_changes = 0;
    var sig = Signal([]const u8).init("zz"); // a write-through would replace this with "ab"
    var ti = preField("ab", 1, 12);
    ti.on_change = countPre;
    ti.bindOutput(&sig);
    try testing.expect(ti.control.setPreedit("にほ", .{ .start = 6, .end = 6 }));
    var s = try cellsOf(&ti, 12);
    defer s.deinit(testing.allocator);
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqualStrings("に", s.at(1, 0).glyph());
    try testing.expectEqualStrings("ほ", s.at(3, 0).glyph());
    try testing.expectEqualStrings("|", s.at(5, 0).glyph());
    try testing.expectEqualStrings("b", s.at(6, 0).glyph());
    for ([_]u16{ 1, 2, 3, 4 }) |x| try testing.expect(s.at(x, 0).underline);
    for ([_]u16{ 0, 5, 6 }) |x| try testing.expect(!s.at(x, 0).underline);
    try testing.expectEqualStrings("ab", ti.slice());
    try testing.expectEqualStrings("ab", ti.control.nativeWidget().?.text);
    try testing.expectEqual(@as(u32, 0), pre_changes);
    try testing.expectEqualStrings("zz", sig.get());
}

test "the caret rect follows the preedit cursor" {
    var ti = preField("ab", 1, 12);
    _ = ti.control.setPreedit("にほ", .{ .start = 3, .end = 3 });
    const m = core.layout.cell;
    try testing.expectEqual(m.textWidth("a") + m.textWidth("に"), ti.control.vtable.text_caret.?(&ti.control).x);
    _ = ti.control.setPreedit("にほ", .{ .start = 0, .end = 0 });
    try testing.expectEqual(m.textWidth("a"), ti.control.vtable.text_caret.?(&ti.control).x);
}

test "a clause range is drawn inverted and there is no | caret" {
    var ti = preField("ab", 1, 12);
    _ = ti.control.setPreedit("にほ", .{ .start = 0, .end = 3 });
    var s = try cellsOf(&ti, 12);
    defer s.deinit(testing.allocator);
    const accent = s.theme.color(.accent);
    try testing.expectEqual(accent, s.at(1, 0).bg); // に: the clause
    try testing.expect(s.at(3, 0).bg != accent); // ほ: not
    try testing.expect(s.at(1, 0).underline and s.at(3, 0).underline);
    for (0..12) |x| try testing.expect(!std.mem.eql(u8, "|", s.at(@intCast(x), 0).glyph()));
}

test "a preedit over a selection deletes the selection first, once" {
    pre_changes = 0;
    var ti = preField("ab", 1, 12);
    ti.on_change = countPre;
    _ = edit.moveTo(&ti.ed, 2, true); // selects "b"
    _ = ti.control.setPreedit("x", null);
    try testing.expectEqualStrings("a", ti.slice());
    try testing.expectEqual(@as(u32, 1), pre_changes);
    _ = ti.control.setPreedit("xy", null); // no selection left: no second change
    try testing.expectEqual(@as(u32, 1), pre_changes);
}

test "a key, setText, and an empty preedit each clear it" {
    var ti = preField("ab", 1, 12);
    _ = ti.control.setPreedit("に", null);
    try testing.expect(ti.preedit.active());
    _ = ti.control.keystroke(Keystroke.key(.arrow_left));
    try testing.expect(!ti.preedit.active());
    _ = ti.control.setPreedit("に", null);
    ti.setText("zz");
    try testing.expect(!ti.preedit.active());
    _ = ti.control.setPreedit("に", null);
    _ = ti.control.setPreedit("", null);
    try testing.expect(!ti.preedit.active());
    _ = ti.control.setPreedit("に", null);
    try testing.expect(ti.control.native_edit.?(&ti.control, "zz") == false);
    try testing.expect(!ti.preedit.active());
}

test "a masked field stars the preedit" {
    var ti = preField("ab", 1, 12);
    ti.mask = true;
    _ = ti.control.setPreedit("にほ", .{ .start = 6, .end = 6 });
    var s = try cellsOf(&ti, 12);
    defer s.deinit(testing.allocator);
    try testing.expectEqualStrings("*", s.at(0, 0).glyph());
    try testing.expectEqualStrings("*", s.at(1, 0).glyph());
    try testing.expectEqualStrings("*", s.at(2, 0).glyph());
    try testing.expectEqualStrings("|", s.at(3, 0).glyph());
    try testing.expectEqualStrings("*", s.at(4, 0).glyph());
    try testing.expect(s.at(1, 0).underline and s.at(2, 0).underline and !s.at(0, 0).underline);
}

test "TextInput native paint: the preedit's underline covers exactly its advance, in the text colour" {
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var ti = TextInput.init();
    ti.setText("ab");
    _ = edit.moveTo(&ti.ed, 1, false);
    ti.control.focused = true;
    ti.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    _ = ti.control.setPreedit("xyz", null);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    ti.control.paint(&painter, ti.control.rect, &pxt.native_theme);
    const m = ps.metrics;
    const pad: u32 = 6; // bevel + control_pad of the default pixel metrics, as the tests above probe
    const y = pad + @as(u32, m.line_height) - 1;
    const x0 = pad + m.textWidth("a");
    const w = m.textWidth("xyz");
    const ink = pxt.rgbaOf(.yellow, false);
    try testing.expect(ps.get(x0 - 1, y) != ink);
    var x = x0;
    while (x < x0 + w) : (x += 1) try testing.expectEqual(ink, ps.get(x, y));
    try testing.expect(ps.get(x0 + w, y) != ink);
}

// ── the horizontal view (01M9XJFQ0) ──────────────────────────────────────────────────────────────

/// A focused field `w` columns wide, laid out in the cell look, holding `txt` with the caret at its end.
fn hField(txt: []const u8, w: u16) TextInput {
    var ti = TextInput.init();
    ti.setText(txt);
    _ = ti.control.measure(.{ .w = w, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = 1 });
    ti.control.focused = true;
    return ti;
}

/// The glyphs of the cell row, joined (a blank cell is a space).
fn rowOf(ti: *const TextInput, w: u16, buf: []u8) ![]const u8 {
    var s = try Surface.init(testing.allocator, w, 1);
    defer s.deinit(testing.allocator);
    ti.control.render(&s);
    var n: usize = 0;
    for (0..w) |x| {
        const g = s.at(@intCast(x), 0).glyph();
        @memcpy(buf[n..][0..g.len], g);
        n += g.len;
    }
    return buf[0..n];
}

fn typeAll(ti: *TextInput, txt: []const u8) void {
    var it = std.unicode.Utf8View.initUnchecked(txt).iterator();
    while (it.nextCodepoint()) |cp| _ = ti.control.keystroke(Keystroke.char(cp));
}

test "hscroll: typing past the width keeps the caret in view and shows the tail, in the cell look" {
    var ti = hField("", 10);
    var buf: [128]u8 = undefined;
    const text = "abcdefghijklmno";
    for (text, 0..) |ch, i| {
        _ = ti.control.keystroke(Keystroke.char(ch));
        const row = try rowOf(&ti, 10, &buf);
        const bar = std.mem.indexOfScalar(u8, row, '|') orelse return error.CaretOffScreen; // the caret is always drawn
        try testing.expect(bar <= 9);
        try testing.expectEqual(@as(u8, ch), row[bar - 1]); // the char just typed is left of the caret
        if (i + 1 > 9) try testing.expectEqualStrings("|", row[9..10]); // past the width the caret sits in the last cell
    }
    try testing.expectEqualStrings("ghijklmno|", try rowOf(&ti, 10, &buf));
    try testing.expectEqual(@as(usize, 6), ti.first);
    // the unfocused field keeps the view (the tail, no caret)
    ti.control.focused = false;
    try testing.expectEqualStrings("ghijklmno ", try rowOf(&ti, 10, &buf));
}

test "hscroll: the caret keeps a margin of text when it moves back, and the view follows it left" {
    var ti = hField("abcdefghijklmno", 10);
    var buf: [128]u8 = undefined;
    for (0..6) |_| _ = ti.control.keystroke(Keystroke.key(.arrow_left)); // caret 9: 3 columns right of the view's start, inside
    try testing.expectEqual(@as(usize, 6), ti.first);
    try testing.expectEqualStrings("ghi|jklmno", try rowOf(&ti, 10, &buf));
    _ = ti.control.keystroke(Keystroke.key(.arrow_left)); // caret 8: two columns of margin left of it
    try testing.expectEqual(@as(usize, 6), ti.first);
    _ = ti.control.keystroke(Keystroke.key(.arrow_left)); // caret 7: one column of margin: the view steps back
    try testing.expectEqual(@as(usize, 5), ti.first);
    // and right again: the caret leaves two characters after it, the view moves only when it must
    for (0..4) |_| _ = ti.control.keystroke(Keystroke.key(.arrow_right));
    try testing.expect(ti.first >= 5 and ti.first <= 6);
}

test "hscroll: deleting pulls the view back so no room is left empty while text exists to the left" {
    var ti = hField("abcdefghijklmno", 10);
    var buf: [128]u8 = undefined;
    var buf2: [128]u8 = undefined;
    var n: usize = 15;
    while (n > 2) : (n -= 1) {
        _ = ti.control.keystroke(Keystroke.key(.backspace));
        var ref = hField(ti.slice(), 10); // a field loaded with this text: its caret at the end, laid out from nothing
        try testing.expectEqualStrings(try rowOf(&ref, 10, &buf2), try rowOf(&ti, 10, &buf));
        // the row is full to the right edge whenever something is hidden at the left
        if (ti.first > 0) try testing.expectEqualStrings("|", (try rowOf(&ti, 10, &buf))[9..10]);
    }
    try testing.expectEqual(@as(usize, 0), ti.first);
    try testing.expectEqualStrings("ab|", (try rowOf(&ti, 10, &buf))[0..3]);
}

test "hscroll: Home and End take the view to either end; Shift+Home selects from the caret to the start" {
    var ti = hField("abcdefghijklmno", 10);
    var buf: [128]u8 = undefined;
    _ = ti.control.keystroke(Keystroke.key(.home));
    try testing.expectEqual(@as(usize, 0), ti.first);
    try testing.expectEqualStrings("|abcdefghi", try rowOf(&ti, 10, &buf));
    _ = ti.control.keystroke(Keystroke.key(.end));
    try testing.expectEqualStrings("ghijklmno|", try rowOf(&ti, 10, &buf));
    _ = ti.control.keystroke(Keystroke{ .chord = .{ .key = .home, .mods = .{ .shift = true } } });
    try testing.expectEqual(@as(usize, 0), ti.first);
    try testing.expectEqual(@as(usize, 15), ti.ed.anchor.?);
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.render(&s);
    try testing.expectEqual(s.theme.color(.accent), s.at(0, 0).bg); // the selection is drawn from the start
}

test "hscroll: wide and combining characters scroll by whole clusters, never inside one" {
    var ti = hField("日本語日本語日本語", 10); // nine wide chars: 18 columns
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("語日本語| ", try rowOf(&ti, 10, &buf));
    try testing.expectEqual(@as(usize, 15), ti.first);
    var ref = hField("語日本語", 10);
    var buf2: [128]u8 = undefined;
    try testing.expectEqualStrings("語日本語| ", try rowOf(&ref, 10, &buf2));
    // combining marks: the view always starts on a cluster
    var t2 = hField("", 6);
    for (0..8) |_| typeAll(&t2, "e\u{301}x");
    try testing.expect(t2.first > 0);
    try testing.expectEqual(t2.first, text_row.floorCluster(t2.slice(), t2.first));
    for (0..20) |_| {
        _ = t2.control.keystroke(Keystroke.key(.arrow_left));
        try testing.expectEqual(t2.first, text_row.floorCluster(t2.slice(), t2.first));
        const row = try rowOf(&t2, 6, &buf);
        try testing.expect(std.mem.indexOfScalar(u8, row, '|') != null);
    }
}

test "hscroll: a masked field scrolls over its stars and never shows the text" {
    var ti = hField("", 10);
    ti.mask = true;
    var buf: [128]u8 = undefined;
    typeAll(&ti, "hunter2-hunter2");
    try testing.expectEqualStrings("*********|", try rowOf(&ti, 10, &buf));
    ti.control.focused = false;
    try testing.expectEqualStrings("********* ", try rowOf(&ti, 10, &buf));
    ti.control.focused = true;
    _ = ti.control.keystroke(Keystroke.key(.home));
    try testing.expectEqualStrings("|*********", try rowOf(&ti, 10, &buf));
    try testing.expectEqualStrings("hunter2-hunter2", ti.slice());
    // wide characters star as one column each
    var w = hField("", 6);
    w.mask = true;
    typeAll(&w, "日本語日本語日本語");
    try testing.expectEqualStrings("*****|", try rowOf(&w, 6, &buf));
}

test "hscroll: a click maps through the offset, Shift extends, and a drag past an edge steps the caret and scrolls" {
    var ti = hField("abcdefghijklmno", 10); // shows "ghijklmno|": view starts at byte 6
    const down = pointer.PointerEvent{ .phase = .down, .x = 3, .y = 0 };
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, down, .{}));
    try testing.expectEqual(@as(usize, 9), ti.ed.caret); // column 3 is the 4th shown char: 'j'
    try testing.expectEqual(@as(usize, 6), ti.first);
    // the left half of a cell is the boundary before it, the right half the one after
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 0, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 6), ti.ed.caret);
    // a click right of the text is the end
    _ = ti.control.keystroke(Keystroke.key(.end));
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 9, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 15), ti.ed.caret);
    // Shift-click extends from the caret
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 2, .y = 0, .mods = .{ .shift = true } }, .{}));
    try testing.expectEqual(@as(usize, 8), ti.ed.caret);
    try testing.expectEqual(@as(usize, 15), ti.ed.anchor.?);
    // a drag past an edge does not scroll on plain moves: they clamp the caret to the edge of what is shown
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .up, .x = 2, .y = 0 }, .{});
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 4, .y = 0 }, .{}); // caret 10
    const first0 = ti.first;
    for (0..8) |_| _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = -3, .y = 0 }, .{});
    try testing.expectEqual(first0, ti.first);
    try testing.expectEqual(first0, ti.ed.caret);
    try testing.expectEqual(@as(usize, 10), ti.ed.anchor.?);
    for (0..8) |_| _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = 40, .y = 0 }, .{});
    try testing.expectEqual(first0, ti.first);
    try testing.expect(ti.ed.caret > 10 and ti.ed.caret <= 15);
    // the router's repeats of the held press step one cluster per repeat and scroll the view
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = -3, .y = 0 }, .{}); // back to the left edge
    for (0..8) |_| _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = -3, .y = 0, .repeat = true }, .{});
    try testing.expectEqual(@as(usize, 0), ti.ed.caret);
    try testing.expectEqual(@as(usize, 10), ti.ed.anchor.?);
    try testing.expectEqual(@as(usize, 0), ti.first);
    for (0..12) |_| _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = 14, .y = 0, .repeat = true }, .{});
    try testing.expectEqual(@as(usize, 12), ti.ed.caret);
    try testing.expect(ti.first > 0); // it scrolled to follow
    // a repeat with the pointer inside the field is no step
    const at = ti.ed.caret;
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = 3, .y = 0 }, .{});
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = 3, .y = 0, .repeat = true }, .{});
    try testing.expect(ti.ed.caret <= at and ti.ed.caret >= ti.first);
    // no drag after the release; a move is declined
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .up, .x = 4, .y = 0 }, .{});
    const stay = ti.ed.caret;
    try testing.expect(!ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = 1, .y = 0 }, .{}));
    try testing.expectEqual(stay, ti.ed.caret);
    // a secondary press is not the field's
    try testing.expect(!ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 1, .y = 0, .button = .secondary }, .{}));
}

test "hscroll: the caret rect, the IME anchor, follows the view and the composition" {
    var ti = hField("abcdefghijklmno", 10);
    const caret = ti.control.vtable.text_caret.?;
    try testing.expectEqual(@as(u16, 9), caret(&ti.control).x); // the last cell, not 15
    _ = ti.control.keystroke(Keystroke.key(.home));
    try testing.expectEqual(@as(u16, 0), caret(&ti.control).x);
    _ = ti.control.keystroke(Keystroke.key(.end));
    // a composition at the end: the caret rect is at its cursor, inside the field, where the "|" is drawn
    _ = ti.control.setPreedit("にほ", .{ .start = 6, .end = 6 });
    var buf: [128]u8 = undefined;
    const row = try rowOf(&ti, 10, &buf);
    const bar = std.mem.indexOfScalar(u8, row, '|').?;
    const cols = unicode.displayWidth(row[0..bar]);
    try testing.expectEqual(@as(u16, @intCast(cols)), caret(&ti.control).x);
    try testing.expect(caret(&ti.control).x <= 9);
    try testing.expect(ti.preedit.active());
}

/// A native-look field, `rw` pixels wide, with metrics from the 8x8 face, laid out and focused.
fn pxField(ps: *PixelSurface, pm: *const core.PixelMetrics, txt: []const u8, rw: u16) TextInput {
    var ti = TextInput.init();
    ti.setText(txt);
    const ctx = pixel_surface.layoutContextNative(ps.metrics, pm);
    _ = ti.control.measure(.{ .w = rw, .h = 24 }, ctx);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = rw, .h = 24 });
    ti.control.focused = true;
    return ti;
}

fn paintField(ps: *PixelSurface, ti: *const TextInput) void {
    @memset(ps.pixels, 0);
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = ti.control.rect.w, .h = ti.control.rect.h });
    ti.control.paint(&painter, ti.control.rect, &pxt.native_theme);
}

test "hscroll native paint: typing past the width scrolls in pixels, keeps the caret in view and the tail inside the bevel" {
    var ps = try PixelSurface.init(testing.allocator, 100, 24);
    defer ps.deinit(testing.allocator);
    var ref_ps = try PixelSurface.init(testing.allocator, 100, 24);
    defer ref_ps.deinit(testing.allocator);
    const pm = pxt.native_theme.pixel.?;
    const inset: u32 = pm.fieldInset();
    // 12 px of frame + 64 px of text: eight 8-px cells
    var ti = pxField(&ps, &pm, "", 76);
    typeAll(&ti, "abcdefghijklmno");
    try testing.expectEqual(@as(usize, 8), ti.first); // seven chars and the caret
    paintField(&ps, &ti);
    // a field holding exactly the visible tail paints the same pixels: the tail is shown, the caret after it
    var ref = pxField(&ref_ps, &pm, "ijklmno", 76);
    paintField(&ref_ps, &ref);
    try testing.expectEqualSlices(Rgba, ref_ps.pixels, ps.pixels);
    // the caret rect is in the last cell of the content rect; nothing is inked right of it (the content is clipped to the inset)
    const caret = ti.control.vtable.text_caret.?(&ti.control);
    try testing.expectEqual(@as(u16, @intCast(inset + 7 * 8)), caret.x);
    var y: u32 = inset;
    while (y < 24 - inset) : (y += 1) {
        var x: u32 = 76 - inset;
        while (x < 76 - 2) : (x += 1) try testing.expect(ps.get(x, y) != pxt.rgbaOf(.yellow, false));
    }
    // Home shows the head
    _ = ti.control.keystroke(Keystroke.key(.home));
    try testing.expectEqual(@as(usize, 0), ti.first);
    try testing.expectEqual(@as(u16, @intCast(inset)), ti.control.vtable.text_caret.?(&ti.control).x);
}

test "hscroll: semanticScroll puts an offset at the left or the right edge, as far as the text allows, and a key brings the caret back" {
    var ti = hField("abcdefghijklmno", 10);
    const f = ti.control.vtable.semanticScroll.?;
    const hv = struct {
        fn of(t: *const TextInput) usize {
            return t.control.vtable.semanticCaret.?(&t.control).hview.?;
        }
    }.of;
    try testing.expectEqual(@as(usize, 6), hv(&ti));
    f(&ti.control, 0, true);
    try testing.expectEqual(@as(usize, 0), hv(&ti));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("abcdefghij", try rowOf(&ti, 10, &buf)); // the caret is out of view at the end, not drawn
    f(&ti.control, 3, true);
    try testing.expectEqual(@as(usize, 3), hv(&ti));
    f(&ti.control, 14, true); // the last char at the left edge is not allowed to leave the room empty: it stops where the tail fits
    try testing.expectEqual(@as(usize, 6), hv(&ti));
    f(&ti.control, 4, false); // 'e' as the last shown char
    try testing.expectEqual(@as(usize, 0), hv(&ti));
    f(&ti.control, 12, false); // 'm' as the last: columns 4..12
    try testing.expectEqual(@as(usize, 3), hv(&ti));
    // the caret is still at the end; the next key shows it
    _ = ti.control.keystroke(Keystroke.char('p'));
    try testing.expectEqual(@as(usize, 7), hv(&ti));
    // an unmeasured field cannot scroll (no room known)
    var cold = TextInput.init();
    cold.setText("abcdefghijklmno");
    cold.control.vtable.semanticScroll.?(&cold.control, 3, true);
    try testing.expectEqual(@as(usize, 0), cold.first);
}

test "hscroll: a resize keeps the caret in view, widening shows more text, and a short text never scrolls" {
    var ti = hField("abcdefghijklmno", 10);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("klmno|", try rowOf(&ti, 6, &buf));
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    try testing.expectEqual(@as(usize, 0), ti.first);
    const short = hField("abc", 10);
    try testing.expectEqual(@as(usize, 0), short.first);
    const c = short.control.vtable.semanticCaret.?(&short.control);
    try testing.expectEqual(@as(?usize, 0), c.hview);
}

// ── review fixes (01M9XJFQ0) ─────────────────────────────────────────────────────────────────────

/// A face where every scalar is 4 units wide and the pair "AV" kerns 2 units in: whole runs measure less than the sum of their clusters.
fn kernWidth(_: ?*const anyopaque, str: []const u8) u16 {
    var w: u16 = 0;
    for (str) |b| w +|= if (b < 0x80) 4 else 0;
    var i: usize = 0;
    while (i + 1 < str.len) : (i += 1) if (str[i] == 'A' and str[i + 1] == 'V') {
        w -= 2;
    };
    return w;
}
const kern_ctx = core.LayoutContext{ .textWidthFn = kernWidth };

test "hscroll: a face that kerns is measured as whole runs: a content-sized field keeps its first glyph and a click lands on the kerned boundary" {
    var ti = TextInput.init();
    ti.setText("AVA"); // 4 + 4 - 2 + 4 = 10, and the caret's cell is 4 more
    const d = ti.control.measure(.{ .w = 100, .h = 1 }, kern_ctx);
    try testing.expectEqual(@as(u16, 14), d.w);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = 1 });
    try testing.expectEqual(@as(usize, 0), ti.first); // the sum of the clusters is 12 + 4 > 14: it would have dropped the 'A'
    // boundaries sit at 0, 4, 6, 10: a point at 5 is nearer 6 (after "AV") than 4
    ti.control.focused = false;
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 5, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 3, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
    // a longer text scrolls by the real width: "AVAVAV" is 4+4-2 repeated: 6 + 6 + 6 = 18 less 0, in a room of 14 with the caret's 4
    ti.setText("AVAVAV");
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 14, .h = 1 });
    try testing.expectEqual(@as(usize, 3), ti.first); // "AVAV" is 12 > 10; "VAV" is 4+4+4-2 = 10 and fits beside the caret (per cluster it would be 12 and drop another)
}

test "hscroll: a press maps against what was drawn: an unfocused field draws no caret to shift the text" {
    var ti = hField("abcdefghij", 12);
    _ = edit.moveTo(&ti.ed, 2, false);
    ti.control.focused = false;
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    ti.control.render(&s);
    try testing.expectEqualStrings("f", s.at(5, 0).glyph());
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 5, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 5), ti.ed.caret); // before the 'f' at column 5
    // lit, the caret's cell is at column 2 and the 'f' is at column 6
    ti.control.focused = true;
    ti.control.render(&s);
    try testing.expectEqualStrings("|", s.at(5, 0).glyph());
    try testing.expectEqualStrings("f", s.at(6, 0).glyph());
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 6, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 5), ti.ed.caret);
    // the host window unfocused is no lit caret either
    ti.control.focused = true;
    s.host_focused = false;
    ti.control.render(&s);
    try testing.expect(!ti.caret_drawn);
}

test "hscroll: a press with a composition maps with the composition counted; a press inside it is the caret" {
    var ti = hField("abcdefgh", 16);
    _ = edit.moveTo(&ti.ed, 2, false);
    _ = ti.control.setPreedit("にほ", .{ .start = 6, .end = 6 }); // "ab" + 4 columns + "|" + "cdefgh"
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("abにほ|cdefgh   ", try rowOf(&ti, 16, &buf));
    const down = struct {
        fn at(t: *TextInput, x: i32) void {
            _ = t.control.on_pointer_event.?(&t.control, .{ .phase = .down, .x = x, .y = 0 }, .{});
        }
    }.at;
    down(&ti, 3); // inside the composition: the caret, composition kept
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    try testing.expect(ti.preedit.active());
    down(&ti, 7); // the 'c' at column 7 (after the composition and its cursor)
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    try testing.expect(ti.preedit.active() or ti.ed.caret == 2);
    _ = ti.control.setPreedit("にほ", .{ .start = 6, .end = 6 });
    down(&ti, 9); // the 'e' at column 9: not in the composition, so it is dropped (no session to commit it)
    try testing.expectEqual(@as(usize, 4), ti.ed.caret);
    try testing.expect(!ti.preedit.active());
}

test "hscroll: a press in the last columns does not shift the row; neither does a drag inside the field" {
    var ti = hField("abcdefghijklmno", 10);
    _ = ti.control.keystroke(Keystroke.key(.home));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("|abcdefghi", try rowOf(&ti, 10, &buf));
    // column 9 is the 'i'; the caret before it would leave two margin cells right of it, which the row has no room for
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 9, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 0), ti.first);
    try testing.expectEqual(@as(usize, 8), ti.ed.caret);
    try testing.expectEqualStrings("abcdefgh|i", try rowOf(&ti, 10, &buf));
    for ([_]i32{ 8, 9, 7, 9, 12 }) |x| {
        _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .move, .x = x, .y = 0 }, .{});
        try testing.expectEqual(@as(usize, 0), ti.first);
    }
    // scrolled to the tail, a press at the left margin does not move the view either
    _ = ti.control.on_pointer_event.?(&ti.control, .{ .phase = .up, .x = 0, .y = 0 }, .{});
    _ = ti.control.keystroke(Keystroke.key(.end));
    const f = ti.first;
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 0, .y = 0 }, .{}));
    try testing.expectEqual(f, ti.first);
    try testing.expectEqual(f, ti.ed.caret);
}

test "hscroll: a composition longer than the room is drawn from inside, with its cursor in view, and the caret rect stays on the field" {
    var ti = hField("abc", 10);
    const caret = ti.control.vtable.text_caret.?;
    var buf: [128]u8 = undefined;
    // six wide characters: twelve columns, cursor after them: the view starts two characters in
    _ = ti.control.setPreedit("にほんごにほ", .{ .start = 18, .end = 18 });
    try testing.expectEqualStrings("んごにほ| ", try rowOf(&ti, 10, &buf));
    try testing.expectEqual(@as(usize, 6), ti.pre_first);
    try testing.expectEqual(@as(u16, 8), caret(&ti.control).x);
    try testing.expect(caret(&ti.control).x + caret(&ti.control).w <= 10);
    // the cursor back at the start of the third character: the view follows it
    _ = ti.control.setPreedit("にほんごにほ", .{ .start = 6, .end = 6 });
    try testing.expectEqual(@as(usize, 0), ti.pre_first);
    try testing.expectEqualStrings("bcにほ|ん ", try rowOf(&ti, 10, &buf)); // the view comes back from the caret to leave two cells of text before it
    // a clause that fits is shown whole, with what room is left before it
    _ = ti.control.setPreedit("にほんごにほんご", .{ .start = 12, .end = 24 });
    try testing.expectEqual(@as(usize, 9), ti.pre_first);
    // a clause wider than the room is shown from its start (inverted), cut at the right edge
    _ = ti.control.setPreedit("にほんごにほんご", .{ .start = 6, .end = 24 });
    try testing.expectEqual(@as(usize, 6), ti.pre_first);
    try testing.expectEqual(@as(u16, 0), caret(&ti.control).x);
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    ti.control.render(&s);
    try testing.expectEqualStrings("ん", s.at(0, 0).glyph());
    try testing.expectEqual(s.theme.color(.accent), s.at(0, 0).bg);
    // ending it brings the text back
    _ = ti.control.setPreedit("", null);
    try testing.expectEqual(@as(usize, 0), ti.pre_first);
    try testing.expectEqualStrings("abc|", (try rowOf(&ti, 10, &buf))[0..4]);
}

test "hscroll: the caret rect of a caret a client scrolled out of view stays on the field, at the edge it left by" {
    var ti = hField("abcdefghijklmno", 10);
    const caret = ti.control.vtable.text_caret.?;
    ti.control.vtable.semanticScroll.?(&ti.control, 0, true); // the view at the head; the caret is at the end
    try testing.expectEqual(@as(usize, 0), ti.first);
    var r = caret(&ti.control);
    try testing.expectEqual(@as(u16, 9), r.x); // the last cell, not column 15
    try testing.expect(r.x + r.w <= 10);
    ti.control.vtable.semanticScroll.?(&ti.control, 8, true); // a view that starts past a caret at the head
    _ = edit.moveTo(&ti.ed, 0, false);
    r = caret(&ti.control);
    try testing.expectEqual(@as(u16, 0), r.x);
    // the anchor the host takes is never empty for a measured field
    try testing.expect(r.w > 0 and r.h > 0);
}

test "hscroll: semanticScroll right-aligned counts the caret glyph the row draws" {
    var ti = hField("abcdefghijklmno", 10);
    _ = ti.control.keystroke(Keystroke.key(.home));
    var buf: [128]u8 = undefined;
    _ = try rowOf(&ti, 10, &buf); // lit: the glyph is drawn
    const c0 = ti.control.vtable.semanticCaret.?(&ti.control);
    try testing.expectEqual(@as(?usize, 0), c0.hcaret);
    // 'j' (byte 9) as the last shown character: the glyph takes the first cell, so the view starts at 1, not 0
    ti.control.vtable.semanticScroll.?(&ti.control, 9, false);
    try testing.expectEqual(@as(usize, 1), ti.first);
    try testing.expectEqualStrings("bcdefghijk", try rowOf(&ti, 10, &buf)); // no glyph now: the caret at 0 is left of the view
    // unlit, no glyph is published and none counted
    ti.control.focused = false;
    _ = try rowOf(&ti, 10, &buf);
    try testing.expectEqual(@as(?usize, null), ti.control.vtable.semanticCaret.?(&ti.control).hcaret);
    ti.control.vtable.semanticScroll.?(&ti.control, 9, false);
    try testing.expectEqual(@as(usize, 0), ti.first);
}

test "hscroll: a relayout in another unit holds a view a client scrolled, until a key needs the caret" {
    var ti = hField("abcdefghijklmno", 10);
    ti.control.vtable.semanticScroll.?(&ti.control, 0, true);
    try testing.expectEqual(@as(usize, 0), ti.first);
    // a measure-invalidating relayout in a unit twice as wide (the island's pixel pass), with the field's width in that unit
    var wide = core.layout.cell;
    wide.textWidthFn = struct {
        fn f(_: ?*const anyopaque, s: []const u8) u16 {
            return core.layout.cell.textWidth(s) *| 2;
        }
    }.f;
    ti.control.invalidate(.measure);
    _ = ti.control.measure(.{ .w = 20, .h = 1 }, wide);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    try testing.expectEqual(@as(usize, 0), ti.first);
    ti.control.invalidate(.measure);
    _ = ti.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    try testing.expectEqual(@as(usize, 0), ti.first);
    // a key brings the caret back
    _ = ti.control.keystroke(Keystroke.char('p'));
    try testing.expectEqual(@as(usize, 7), ti.first);
    try testing.expect(!ti.client_view);
}

test "hscroll: a disabled field takes no press" {
    var ti = hField("abcdef", 10);
    ti.control.sem_state.disabled = true;
    try testing.expect(!ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 2, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 6), ti.ed.caret);
    try testing.expect(!ti.dragging);
    ti.control.sem_state.disabled = false;
    try testing.expect(ti.control.on_pointer_event.?(&ti.control, .{ .phase = .down, .x = 2, .y = 0 }, .{}));
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
}
