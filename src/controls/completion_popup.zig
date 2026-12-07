//! `CompletionPopup` — a floating candidate-list popup that wires the seam a `TextInput` or `Repl`
//! completion needs: a bordered selectable list of candidate strings, keyboard-driven (Up/Down to
//! navigate, Enter to accept, Escape to dismiss). It is the "completion widget" the REPL and any inline
//! editor wants — Popup + selectable List unified into one control (rather than a Popup wrapping a List,
//! which would need a separate selection-state layer; here the selection cursor lives in the struct itself
//! and the render draws a single highlighted row in the theme `accent` exactly as `ContextMenu` does).
//!
//! ── interaction contract ─────────────────────────────────────────────────────────────────────────────
//!   * Open-state IS overlay membership: the host calls `show` (resets the cursor) then pushes the popup
//!     into an `OverlayLayer` at the chosen anchor; any `pop`/`remove`/`clear` closes it, whoever does it.
//!     There is no flag beside the layer to drift from it (01M28TBWV).
//!   * Arrow keys: Up/Down move the selection cursor (wrapping). Enter (or Space) fires `on_accept` with
//!     the selected candidate string and sets `accepted = true` — the host then removes the popup.
//!   * Escape: the host pops on its own Escape handling; `accepted` stays false.
//!   * Outside-click: the host's light-dismiss logic (null `OverlayLayer.hitTest`) removes the popup.
//!   * Key-transparent: no generic `on_keystroke` — the control that opened it (the Repl) drives it through
//!     its own API while it floats (rendering-projections.md §3a).
//!
//! ── on_accept callback ──────────────────────────────────────────────────────────────────────────────
//! `on_accept: ?*const fn(?*anyopaque, []const u8) void` — called with the owner context + the chosen
//! candidate string. The string is a slice into `candidates` (caller-owned, stable while the popup is
//! visible). After firing, `accepted = true`; the host resets it when re-showing the popup with new
//! candidates (or simply replaces the control).
//!
//! ── sizing + scrolling ──────────────────────────────────────────────────────────────────────────────
//! `rectFor(candidates, max_visible, ctx, …)` computes an anchored rect in `ctx`'s unit: width = widest candidate +
//! 2 borders (min 4 columns), height = min of candidate count and `max_visible` (default 8) lines + 2 borders;
//! a border is one cell, or `fieldInset()` px in a pixel look. When candidates exceed `max_visible`
//! a scroll window is maintained: `scroll_offset` tracks the first visible row; `move` advances the cursor
//! and keeps it in view (mirroring the `scrollToCursor` idiom in `TableView`). Wrap-around (bottom→top or
//! top→bottom) resets the offset to follow the cursor to whichever end it landed on.
//!
//! **Semantic face**: `role = .list` (prism has no `.listbox` role — that name is `core.WidgetKind`'s
//! NATIVE-mapping tag, a different enum; `List`/`ContextMenu` are also `.list`). Each candidate projects
//! as a `.listitem` child stub — name = the candidate string, `sem_state.selected` on the cursor row —
//! derived at the popup's CURRENT address on every `children()` walk, the same "never bake in an
//! address" shape `ContextMenu.deriveSemFace` uses (01M28T85G BUG 6), bounded to `MAX_SEM_ITEMS`
//! non-surplus rows: a candidate list longer than that is dropped from the FACE past the bound (the
//! visual render is unaffected — it scrolls through every candidate regardless). No row ever carries
//! `focused`: the popup is KEY-TRANSPARENT (the file doc above, "Key-transparent") — the Repl that
//! opened it keeps the keys the whole time a popup floats over it (focus-model.md "The forest"), so
//! `selected` is the only cursor marker a row needs. `CompletionPopup.semFaceFits` is the same
//! never-clamp-silently check `ContextMenu.semFaceFits` is (c-abi.md Invariants): the Repl's popup seam
//! (`repl.zig`'s Tab handling) calls it and REFUSES (discards the whole candidate list, as if none were
//! returned) rather than accept a list whose face would be silently truncated — the boundary a host's
//! `on_candidates` callback crosses must not let a silent drop the raw Zig API tolerates reach it
//! unnoticed, exactly as ContextMenu's own C-ABI construction path already refuses an over-long item
//! list instead of dropping the surplus quietly.
//! **Native mapping**: `widget` returns `.completion_list` carrying `items`/`selected` (the existing
//! `NativeWidget` list fields — see `core.WidgetKind.completion_list`'s doc comment). The win32 backend's
//! overlay reconcile realizes a `.completion_list` entry into the SAME owned `WS_POPUP` shell the
//! `.flyout_popup` mapping uses, but hosting a native `LISTBOX` child (populated from
//! `candidates`/`selected`) instead of an arbitrary child subtree, and NON-ACTIVATING: the popup is
//! key-transparent in every projection, so Escape and Enter reach its OWNER (a Repl), never a shell that
//! took the keyboard away from the model (rendering-projections.md §3a items 2/3, which reject the
//! activating shell that used to need message-pump Escape/Enter intercepts). A POINTER choice
//! (`LBN_DBLCLK`) runs this control's own `accept`; every close is the entry leaving the layer.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const unicode = @import("../text/unicode.zig");
const followCursor = @import("scroll_cursor.zig").followCursor;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;
const OverlayLayer = render.OverlayLayer;
const box_chrome = @import("box_chrome.zig");
const box = box_chrome.box;

/// Default maximum visible rows (without scrolling). A follow-on may expose this as a field.
pub const DEFAULT_MAX_VISIBLE: u16 = 8;

/// Maximum non-surplus candidates exposed in the semantic face (the visual render is unbounded — it
/// scrolls through every candidate via `max_visible`/`scroll_offset` regardless). Mirrors
/// `ContextMenu.MAX_SEM_ITEMS`'s role for this control's own bounded scratch storage.
pub const MAX_SEM_ITEMS: usize = 64;

/// Name-arena capacity (bytes of candidate text across one popup's face). Mirrors
/// `ContextMenu.SEM_NAMES_CAP`'s sizing (`MAX_SEM_ITEMS * 64`).
pub const SEM_NAMES_CAP: usize = MAX_SEM_ITEMS * 64;

/// A dummy vtable for semantic-stub Control nodes (no layout/render; children() → &.{}) — identical in
/// shape to `context_menu.zig`'s own (each file owns its copy; these are leaf stubs the projection only
/// calls `children` on).
const stub_vtable = Control.VTable{
    .measure = stubMeasure,
    .arrange = stubArrange,
    .render = stubRender,
    .children = stubChildren,
};
fn stubMeasure(_: *Control, _: Size, _: core.LayoutContext) Size {
    return .{};
}
fn stubArrange(_: *Control, _: Rect) void {}
fn stubRender(_: *const Control, _: *Surface) void {}
fn stubChildren(_: *const Control) []const *Control {
    return &.{};
}

pub const CompletionPopup = struct {
    control: Control,
    /// The candidate strings. Caller-owned, must outlive the popup while it is visible.
    candidates: []const []const u8,
    /// Currently-selected candidate index (the keyboard cursor).
    selected: usize = 0,
    /// First visible candidate index (scroll window top). Kept in sync with `selected` by
    /// `scrollToCursor` so the selection is always within the visible `max_visible` rows.
    scroll_offset: usize = 0,
    /// Set true when `accept` fires — the host closes the popup (removes it from its overlay) and `show`
    /// resets this for the next open. There is deliberately NO open flag: a popup is open iff it is an
    /// entry in its `OverlayLayer` (`layer.contains(&popup.control)`), so no close path — the host's own,
    /// a generic pop, a clear — can leave a stale "open" behind (01M28TBWV; rendering-projections.md §3a).
    accepted: bool = false,
    /// Maximum visible rows (default `DEFAULT_MAX_VISIBLE`).
    max_visible: u16 = DEFAULT_MAX_VISIBLE,
    /// Called with `(ctx, chosen_string)` when the user accepts a candidate.
    on_accept: ?*const fn (?*anyopaque, []const u8) void = null,
    /// Opaque owner context passed to `on_accept`.
    ctx: ?*anyopaque = null,

    // ── Semantic-face backing (candidate-level projection) ─────────────────────────────────────────
    /// Per-candidate semantic stub Controls (role=.listitem, name=candidate text, `selected` on cursor).
    sem_nodes: [MAX_SEM_ITEMS]Control = undefined,
    /// Pointers into sem_nodes — what childrenFn returns.
    sem_kids: [MAX_SEM_ITEMS]*Control = undefined,
    /// Number of valid entries in sem_nodes / sem_kids (≤ MAX_SEM_ITEMS).
    sem_n: usize = 0,
    /// Name arena: candidate text for all stubbed rows, contiguous.
    sem_names: core.FixedBuf(SEM_NAMES_CAP) = .{},

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        .native = .{ .widget = widgetFn },
    };

    pub fn init(candidates: []const []const u8) CompletionPopup {
        return .{
            .control = .{ .vtable = &vtable, .role = .list },
            .candidates = candidates,
        };
    }

    /// Ready the popup for an open (the host then pushes it into the overlay at `rectFor`'s rect): the
    /// cursor, scroll window and `accepted` latch reset. Opening IS the push; closing IS the removal.
    pub fn show(self: *CompletionPopup) void {
        self.accepted = false;
        self.selected = 0; // reset cursor on each show
        self.scroll_offset = 0; // reset scroll on each show
    }

    /// The overlay rect for this popup anchored at `(ax, ay)` (e.g. the cursor position in the text
    /// input, in absolute coords), clamped within `bounds`. Width = widest candidate + 2 border cols
    /// (min 4); height = min(candidates.len, max_visible) + 2 border rows. Pure geometry, in `ctx`'s
    /// unit: under pixel the widths are `textWidth`, the rows `line_height` tall and the border is
    /// `boxInset()` per side (what `paintFn` insets by).
    pub fn rectFor(candidates: []const []const u8, max_visible: u16, ctx: core.LayoutContext, ax: u16, ay: u16, bounds: Size) Rect {
        var max_w: u16 = ctx.textWidth("  "); // minimum interior width of 2 blanks (so the popup is at least 4 wide)
        for (candidates) |c| {
            const w = ctx.textWidth(c);
            if (w > max_w) max_w = w;
        }
        const visible = @min(@as(u16, @intCast(@min(candidates.len, 0xFFFD))), max_visible);
        const b = 2 *| ctx.boxInset();
        const w = @min(max_w +| b, bounds.w);
        const h = @min(visible *| ctx.line_height +| b, bounds.h);
        var x = ax;
        var y = ay;
        if (x +| w > bounds.w) x = bounds.w -| w;
        if (y +| h > bounds.h) y = bounds.h -| h;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// Open this popup in `layer` at `(ax, ay)` (typically the anchor's bottom-left): `rectFor` against
    /// `layer.bounds` under `ctx`, pushed floating from `anchor`. Does NOT `show()` (the reset for another
    /// open is the caller's). `error.NoBounds` before the layer has bounds, `error.AlreadyOpen`, `error.Full`.
    pub fn openIn(self: *CompletionPopup, layer: *OverlayLayer, anchor: ?*const Control, ctx: core.LayoutContext, ax: u16, ay: u16) OverlayLayer.OpenError!void {
        const bounds = layer.bounds orelse return error.NoBounds;
        _ = try layer.push(&self.control, rectFor(self.candidates, self.max_visible, ctx, ax, ay, bounds), anchor);
    }

    /// Adjust `scroll_offset` so `selected` stays within the visible window of `max_visible` rows.
    /// Mirrors `TableView.scrollToCursor`. Called by `move` after each cursor update.
    fn scrollToCursor(self: *CompletionPopup) void {
        followCursor(&self.scroll_offset, self.selected, self.max_visible);
    }

    /// Move the selection cursor by `delta` (+1 down, -1 up), wrapping. No-op if no candidates.
    /// Adjusts `scroll_offset` via `scrollToCursor` so the selected row stays visible.
    pub fn move(self: *CompletionPopup, delta: isize) void {
        const n = self.candidates.len;
        if (n == 0) return;
        const idx: isize = @intCast(self.selected);
        const next: isize = @mod(idx + delta, @as(isize, @intCast(n)));
        self.selected = @intCast(next);
        self.scrollToCursor();
        self.control.invalidate(.visual);
    }

    /// Accept the currently-selected candidate: fire `on_accept(ctx, candidate)` and set `accepted =
    /// true` — the host (e.g. the Repl's accept hook) then closes the popup by removing it from its layer.
    /// No-op if no candidates.
    pub fn accept(self: *CompletionPopup) void {
        if (self.candidates.len == 0) return;
        const chosen = self.candidates[@min(self.selected, self.candidates.len - 1)];
        if (self.on_accept) |cb| cb(self.ctx, chosen);
        self.accepted = true;
    }

    /// Classify + apply a keypress:
    ///   Up/Down   — move the selection cursor (wrapping).
    ///   Enter/Spc — accept the selected candidate (fires callback; the host closes).
    ///   Escape    — returns false; the host pops on its own Escape handling.
    /// Returns true if a key was consumed and resulted in an accept (host should remove from overlay).
    /// Returns false for navigation (cursor moved, no dismiss) or unrecognised keys.
    pub fn onKeystroke(self: *CompletionPopup, ks: Keystroke) bool {
        switch (ks) {
            .chord => |ch| switch (ch.key) {
                .arrow_up => {
                    self.move(-1);
                    return false;
                },
                .arrow_down => {
                    self.move(1);
                    return false;
                },
                .enter => {
                    self.accept();
                    return self.accepted;
                },
                else => return false,
            },
            .text => |cp| {
                if (cp != ' ') return false;
                self.accept();
                return self.accepted;
            },
        }
    }

    /// Would `candidates`' semantic face fit without a drop — at most `MAX_SEM_ITEMS` rows and their
    /// text within `SEM_NAMES_CAP`? Mirrors `ContextMenu.semFaceFits` exactly: the Zig face silently
    /// drops the surplus (the visual render is unaffected — `move`/`accept`/render all still walk the
    /// full `candidates` slice), but a boundary that never clamps silently (c-abi.md Invariants) checks
    /// this FIRST and refuses instead of letting that same drop reach it unnoticed — the Repl's popup
    /// seam (`repl.zig`'s Tab handling) is that boundary here, the way ContextMenu's C-ABI construction
    /// path is for menu items.
    pub fn semFaceFits(candidates: []const []const u8) bool {
        if (candidates.len > MAX_SEM_ITEMS) return false;
        var bytes: usize = 0;
        for (candidates) |c| bytes += c.len;
        return bytes <= SEM_NAMES_CAP;
    }

    /// Derive `sem_nodes` / `sem_kids` / `sem_names` from `candidates` AT `self`'s current address —
    /// every one of them is self-referential (`sem_kids[i] = &self.sem_nodes[i]`, each stub's `name`
    /// slices into this struct), so it runs on every `childrenFn` call rather than once at construction
    /// (`ContextMenu.deriveSemFace`'s doc; 01M28T85G BUG 6). Walks `candidates` in order, up to
    /// `MAX_SEM_ITEMS`; surplus candidates (or names past the arena) are dropped from the FACE only —
    /// `semFaceFits` is what a boundary that must never do that silently checks first. Each stub gets:
    ///   role = .listitem, name = the candidate string
    ///   sem_state.selected = true for the row at `self.selected` (the combobox cursor)
    /// Deliberately NO `focused`: the popup is key-transparent (the file doc's "Key-transparent") — the
    /// Repl keeps the keys the whole time this floats over it, so there is no tree-local focus target
    /// here to mark (focus-model.md "The forest"). Also no `actions`: verbs are app/host policy, not
    /// this control's identity (`List.makeRows`'s doc states the same split for its own rows).
    /// Stubs are born CLEAN (no dirty flags): they draw nothing themselves (the popup's own render draws
    /// every row), matching `ContextMenu`'s stubs.
    fn deriveSemFace(self: *CompletionPopup) void {
        self.sem_n = 0;
        self.sem_names = .{};
        for (self.candidates, 0..) |cand, i| {
            if (self.sem_n >= MAX_SEM_ITEMS) break;
            // A candidate whose whole name the arena cannot hold ends the face: a cut or empty stub would
            // announce a row the user never saw (a candidate is its name).
            if (cand.len > SEM_NAMES_CAP - self.sem_names.len) break;
            const n = self.sem_n;
            const name_slice = self.sem_names.push(cand);
            self.sem_nodes[n] = Control{
                .vtable = &stub_vtable,
                .role = .listitem,
                .name = name_slice,
                .sem_state = .{ .selected = i == self.selected },
                .needs_measure = false,
                .needs_arrange = false,
                .needs_render = false,
            };
            self.sem_kids[n] = &self.sem_nodes[n];
            self.sem_n += 1;
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        // The semantic stubs — the candidate-level nodes the a11y projection walks: role=.listitem,
        // name=candidate text, `selected` on the cursor row. Derived HERE, at the address being walked,
        // on every call (`deriveSemFace`'s doc) — the ContextMenu/TabControl/DatePicker `children()`
        // shape, const-cast and single-threaded-walk safe. The visual render never reads them.
        const self: *CompletionPopup = @constCast(@as(*const CompletionPopup, @fieldParentPtr("control", c)));
        self.deriveSemFace();
        return self.sem_kids[0..self.sem_n];
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *CompletionPopup = @fieldParentPtr("control", c);
        const want = rectFor(self.candidates, self.max_visible, ctx, 0, 0, .{ .w = 0xFFFF, .h = 0xFFFF });
        return .{ .w = @min(want.w, avail.w), .h = @min(want.h, avail.h) };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const CompletionPopup = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const border = s.theme.color(.border);
        const bg = s.theme.color(.bg);
        const fg = s.theme.color(.fg);
        const accent = s.theme.color(.accent);
        drawBox(s, r, border, bg);
        if (r.w < 3 or r.h < 3) return;

        const interior_end = r.x + r.w - 1; // right border col (exclusive of interior text area)
        // Render the visible slice [scroll_offset .. scroll_offset + max_visible].
        const n = self.candidates.len;
        const offset = @min(self.scroll_offset, if (n > 0) n - 1 else 0);
        var row: u16 = 0;
        for (self.candidates[offset..]) |cand| {
            if (row >= self.max_visible) break;
            const ry = r.y + 1 + row;
            if (ry >= r.y + r.h - 1) break;
            const cand_idx = offset + row;
            const sel = (cand_idx == self.selected);
            const ink: Color = if (sel) accent else fg;
            // Fill the interior row
            var fx: u16 = r.x + 1;
            while (fx < interior_end) : (fx += 1) s.putCluster(fx, ry, " ", 1, ink, bg);
            _ = render.drawText(s, r.x + 1, ry, interior_end, cand, ink);
            row += 1;
        }
    }

    /// Native-widget mapping (win32 owned `WS_POPUP` shell + a native LISTBOX, see the file doc comment).
    /// Unlike `ContextMenu`/`Popup`, the candidate list IS scalar data the generic `NativeWidget` descriptor
    /// already carries (`items`/`selected` — the same fields `ComboBox`/`List` populate), so this mapping
    /// is a genuine data-bearing descriptor, not a bare tag.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const CompletionPopup = @fieldParentPtr("control", c);
        return .{ .payload = .{ .completion_list = .{ .items = self.candidates, .selected = self.selected } } };
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native autocomplete list panel). DEFINING
    /// feature: a SUNKEN panel with one text row per visible candidate and an accent-filled selection
    /// highlight on the selected row (like the LISTBOX). Rows are drawn here (the pixel backend's
    /// `paintControl` is flat). No-op fallback when not engaged. `lit_c`/`dark_c` avoid shadowing the
    /// module-level box-drawing helper.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const CompletionPopup = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) The SUNKEN panel: a recessed field fill + sunken frame (the popup border).
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        painter.sunkenFrame(r, lit_c, dark_c, m.bevel_width);

        // 2) Visible candidate rows, one line-height apart, inset by the bevel + pad. The selected row
        //    gets an accent fill with bg-inked text; others ink fg over bg.
        const fg_rgba = painter.resolveColor(theme.color(.fg), false);
        const accent_rgba = painter.resolveColor(theme.color(.accent), true);
        const sel_text_rgba = painter.resolveColor(theme.color(.bg), false);
        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const x0 = r.x +| pad;
        const inner_right = r.x +| r.w -| pad;
        const inner_bottom = r.y +| r.h -| pad;

        const n = self.candidates.len;
        if (n == 0) return;
        const offset = @min(self.scroll_offset, n - 1);

        var row: usize = 0;
        while (offset + row < n and row < self.max_visible) : (row += 1) {
            const cand_idx = offset + row;
            const ty = r.y +| pad +| @as(u32, @intCast(row)) *| lh;
            if (ty +| lh > inner_bottom) break; // past the inner field
            const is_sel = cand_idx == self.selected;
            if (is_sel) {
                const hl = PixelRect{ .x = x0, .y = ty, .w = inner_right -| x0, .h = lh };
                painter.fillRect(hl, accent_rgba);
                painter.drawText(x0, ty, self.candidates[cand_idx], sel_text_rgba, accent_rgba);
            } else {
                painter.drawText(x0, ty, self.candidates[cand_idx], fg_rgba, bg_rgba);
            }
        }
    }
};

const drawBox = box_chrome.drawBox;

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

var cp_last_chosen: []const u8 = "";
var cp_accept_count: u32 = 0;
fn cpOnAccept(_: ?*anyopaque, chosen: []const u8) void {
    cp_last_chosen = chosen;
    cp_accept_count += 1;
}

const sample_candidates = [_][]const u8{ "alpha", "beta", "gamma", "delta" };

test "CompletionPopup: init — default state" {
    const cp = CompletionPopup.init(&sample_candidates);
    try testing.expectEqual(@as(usize, 0), cp.selected);
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset);
    try testing.expect(!cp.accepted);
    try testing.expectEqual(core.Role.list, cp.control.role);
}

test "CompletionPopup: maps to WidgetKind.completion_list, descriptor carries candidates + selected" {
    var cp = CompletionPopup.init(&sample_candidates);
    try testing.expect(cp.control.hasNativeWidget());
    var wgt = cp.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.completion_list, wgt.kind());
    try testing.expectEqual(@as(usize, 4), wgt.items().len);
    try testing.expectEqualStrings("beta", wgt.items()[1]);
    try testing.expectEqual(@as(usize, 0), wgt.payload.completion_list.selected);

    cp.move(1); // select "beta"
    wgt = cp.control.nativeWidget().?;
    try testing.expectEqual(@as(usize, 1), wgt.payload.completion_list.selected);
}

test "CompletionPopup: show resets cursor and accepted; open-state is overlay membership" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.selected = 2;
    cp.scroll_offset = 1;
    cp.accepted = true;
    cp.show();
    try testing.expectEqual(@as(usize, 0), cp.selected); // reset on show
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset); // reset on show
    try testing.expect(!cp.accepted); // reset on show
    var layer = OverlayLayer{};
    try testing.expect(!layer.contains(&cp.control)); // shown-but-not-pushed is not open
    _ = try layer.push(&cp.control, CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, core.layout.cell, 0, 0, .{ .w = 40, .h = 20 }), null);
    try testing.expect(layer.contains(&cp.control)); // open = in the layer
    _ = layer.pop(); // ANY close — here a generic pop — is a whole close
    try testing.expect(!layer.contains(&cp.control));
}

test "CompletionPopup: move wraps within the candidate list" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    try testing.expectEqual(@as(usize, 0), cp.selected);
    cp.move(1); // → 1
    try testing.expectEqual(@as(usize, 1), cp.selected);
    cp.move(1);
    cp.move(1); // → 3
    try testing.expectEqual(@as(usize, 3), cp.selected);
    cp.move(1); // wrap → 0
    try testing.expectEqual(@as(usize, 0), cp.selected);
    cp.move(-1); // wrap → 3
    try testing.expectEqual(@as(usize, 3), cp.selected);
}

test "CompletionPopup: accept fires on_accept with the selected candidate and latches accepted" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.on_accept = cpOnAccept;
    cp.show();
    cp.move(1); // select "beta"
    cp_accept_count = 0;
    cp_last_chosen = "";
    cp.accept();
    try testing.expect(cp.accepted);
    try testing.expectEqual(@as(u32, 1), cp_accept_count);
    try testing.expectEqualStrings("beta", cp_last_chosen);
}

test "CompletionPopup: onKeystroke Up/Down navigate, Enter accepts" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.on_accept = cpOnAccept;
    cp.show();
    cp_accept_count = 0;

    try testing.expect(!cp.onKeystroke(Keystroke.key(.arrow_down))); // Down → selected 1, no accept
    try testing.expectEqual(@as(usize, 1), cp.selected);
    try testing.expect(!cp.onKeystroke(Keystroke.key(.arrow_up))); // Up → selected 0
    try testing.expectEqual(@as(usize, 0), cp.selected);
    try testing.expect(!cp.onKeystroke(Keystroke.key(.arrow_down))); // Down → 1
    try testing.expect(cp.onKeystroke(Keystroke.key(.enter))); // Enter → accept "beta", returns true
    try testing.expect(cp.accepted);
    try testing.expectEqual(@as(u32, 1), cp_accept_count);
    try testing.expectEqualStrings("beta", cp_last_chosen);
}

test "CompletionPopup: Escape returns false (host-driven dismiss)" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    try testing.expect(!cp.onKeystroke(Keystroke.key(.escape))); // Escape → false, popup stays until host pops
    try testing.expect(!cp.accepted);
}

test "CompletionPopup: accept with no on_accept still sets accepted" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.move(2); // select "gamma"
    cp.accept();
    try testing.expect(cp.accepted);
    // No crash even with null on_accept
}

test "CompletionPopup: rectFor sizes to widest candidate + border, clamped" {
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, core.layout.cell, 2, 3, .{ .w = 40, .h = 20 });
    // widest candidate: "alpha"/"gamma"/"delta" = 5 → w = 5 + 2 = 7
    try testing.expectEqual(@as(u16, 7), r.w);
    // 4 candidates < max_visible (8) → h = 4 + 2 = 6
    try testing.expectEqual(@as(u16, 6), r.h);
    try testing.expectEqual(@as(u16, 2), r.x);
    try testing.expectEqual(@as(u16, 3), r.y);
    // Clamped at right/bottom edge
    const clamped = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, core.layout.cell, 38, 19, .{ .w = 40, .h = 20 });
    try testing.expect(clamped.x + clamped.w <= 40);
    try testing.expect(clamped.y + clamped.h <= 20);
}

test "CompletionPopup: max_visible caps the visible rows" {
    const r = CompletionPopup.rectFor(&sample_candidates, 2, core.layout.cell, 0, 0, .{ .w = 40, .h = 20 });
    // max_visible = 2 → h = 2 + 2 = 4 (even though there are 4 candidates)
    try testing.expectEqual(@as(u16, 4), r.h);
}

test "CompletionPopup: renders a bordered list with selected row in accent (ascii7)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.move(1); // select "beta"

    var layer = OverlayLayer{};
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, core.layout.cell, 0, 0, .{ .w = 20, .h = 12 });
    _ = try layer.push(&cp.control, r, null);

    var s = try Surface.init(testing.allocator, 20, 12);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // border corner
    // Row 0 = "alpha" (not selected → fg = green)
    try testing.expectEqualStrings("a", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 1).fg);
    // Row 1 = "beta" (selected → accent = yellow)
    try testing.expectEqualStrings("b", s.at(r.x + 1, r.y + 2).glyph());
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 2).fg);
    // Row 2 = "gamma" (not selected → fg)
    try testing.expectEqualStrings("g", s.at(r.x + 1, r.y + 3).glyph());
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 3).fg);
}

test "CompletionPopup: empty candidate list — zero-size, accept is a no-op" {
    var cp = CompletionPopup.init(&.{});
    cp.show();
    cp.move(1); // no-op
    try testing.expectEqual(@as(usize, 0), cp.selected);
    cp.accept(); // no-op, no crash
    // Actually accept() checks len == 0 and returns early, so accepted stays false
    try testing.expect(!cp.accepted);
    const r = CompletionPopup.rectFor(&.{}, DEFAULT_MAX_VISIBLE, core.layout.cell, 0, 0, .{ .w = 40, .h = 20 });
    // 0 candidates → visible = 0 → h = 0 + 2 = 2; w = 2 + 2 = 4 (min interior 2)
    try testing.expectEqual(@as(u16, 4), r.w);
    try testing.expectEqual(@as(u16, 2), r.h);
}

test "CompletionPopup: in-overlay dismiss — onKeystroke Enter returns true, host removes it" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.on_accept = cpOnAccept;
    cp.show();

    var layer = OverlayLayer{};
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, core.layout.cell, 0, 0, .{ .w = 40, .h = 20 });
    _ = try layer.push(&cp.control, r, null);

    var s = try Surface.init(testing.allocator, 40, 20);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    cp_accept_count = 0;
    // Enter on "alpha" (selected = 0)
    const fired = cp.onKeystroke(Keystroke.key(.enter));
    try testing.expect(fired); // returns true → host should remove
    try testing.expect(cp.accepted);
    try testing.expectEqualStrings("alpha", cp_last_chosen);

    // Host removes the popup from the overlay
    _ = layer.remove(&cp.control);
    try testing.expectEqual(@as(usize, 0), layer.count);
}

// ── scrolling tests ──────────────────────────────────────────────────────────────────────────────

// 12 candidates: "c00".."c11". With max_visible=4 the visible window is [offset..offset+4).
const scroll_candidates = [_][]const u8{
    "c00", "c01", "c02", "c03", "c04", "c05", "c06", "c07", "c08", "c09", "c10", "c11",
};

test "CompletionPopup: scroll — fewer candidates than max_visible, offset stays 0" {
    // 4 candidates, max_visible = 8 → no scroll ever needed
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    // Move through all candidates
    cp.move(1);
    cp.move(1);
    cp.move(1);
    try testing.expectEqual(@as(usize, 3), cp.selected);
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset); // no scroll needed
    cp.move(1); // wrap back to 0
    try testing.expectEqual(@as(usize, 0), cp.selected);
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset);
}

test "CompletionPopup: scroll — exactly max_visible candidates, offset stays 0" {
    // 4 candidates, max_visible = 4 → fills exactly; still no scroll
    const exactly = [_][]const u8{ "a", "b", "c", "d" };
    var cp = CompletionPopup.init(&exactly);
    cp.max_visible = 4;
    cp.show();
    cp.move(1);
    cp.move(1);
    cp.move(1); // cursor at 3 (last)
    try testing.expectEqual(@as(usize, 3), cp.selected);
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset); // exactly full, no scroll
}

test "CompletionPopup: scroll — cursor down past visible window scrolls offset forward" {
    var cp = CompletionPopup.init(&scroll_candidates);
    cp.max_visible = 4;
    cp.show();

    // Move down to index 3 — still within first window [0..4), offset stays 0
    cp.move(1);
    cp.move(1);
    cp.move(1);
    try testing.expectEqual(@as(usize, 3), cp.selected);
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset);

    // Move to index 4 — now past the window bottom, offset must advance to 1
    cp.move(1);
    try testing.expectEqual(@as(usize, 4), cp.selected);
    try testing.expectEqual(@as(usize, 1), cp.scroll_offset);

    // Move to index 7 — offset must be 4 (7 - 4 + 1 = 4)
    cp.move(1);
    cp.move(1);
    cp.move(1);
    try testing.expectEqual(@as(usize, 7), cp.selected);
    try testing.expectEqual(@as(usize, 4), cp.scroll_offset);

    // selected is always within the visible window: [offset .. offset + max_visible)
    try testing.expect(cp.selected >= cp.scroll_offset);
    try testing.expect(cp.selected < cp.scroll_offset + cp.max_visible);
}

test "CompletionPopup: scroll — cursor up past visible window scrolls offset backward" {
    var cp = CompletionPopup.init(&scroll_candidates);
    cp.max_visible = 4;
    cp.show();

    // Manually set cursor + offset to mid-list to test upward scroll
    cp.selected = 8;
    cp.scroll_offset = 5; // window [5..9)

    // Move up to 7 — still in window
    cp.move(-1);
    try testing.expectEqual(@as(usize, 7), cp.selected);
    try testing.expectEqual(@as(usize, 5), cp.scroll_offset);

    // Move up to 4 — now above offset (4 < 5), offset must follow
    cp.move(-1);
    cp.move(-1);
    cp.move(-1);
    try testing.expectEqual(@as(usize, 4), cp.selected);
    try testing.expectEqual(@as(usize, 4), cp.scroll_offset);

    try testing.expect(cp.selected >= cp.scroll_offset);
    try testing.expect(cp.selected < cp.scroll_offset + cp.max_visible);
}

test "CompletionPopup: scroll — wrap bottom-to-top resets offset to 0" {
    var cp = CompletionPopup.init(&scroll_candidates);
    cp.max_visible = 4;
    cp.show();

    // Drive cursor to the last candidate (index 11)
    for (0..11) |_| cp.move(1);
    try testing.expectEqual(@as(usize, 11), cp.selected);
    try testing.expectEqual(@as(usize, 8), cp.scroll_offset); // 11 - 4 + 1 = 8

    // Wrap from bottom to top (index 0)
    cp.move(1);
    try testing.expectEqual(@as(usize, 0), cp.selected);
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset); // cursor at 0, offset follows
}

test "CompletionPopup: scroll — wrap top-to-bottom sets offset to show last candidate" {
    var cp = CompletionPopup.init(&scroll_candidates);
    cp.max_visible = 4;
    cp.show();

    // Wrap from top (0) to bottom (11) via Up
    cp.move(-1);
    try testing.expectEqual(@as(usize, 11), cp.selected);
    // offset must put 11 in view: 11 - 4 + 1 = 8
    try testing.expectEqual(@as(usize, 8), cp.scroll_offset);

    try testing.expect(cp.selected >= cp.scroll_offset);
    try testing.expect(cp.selected < cp.scroll_offset + cp.max_visible);
}

test "CompletionPopup: scroll — selected candidate is always within visible slice" {
    // Exhaustive walk: every step, assert selected is within [offset..offset+mv)
    var cp = CompletionPopup.init(&scroll_candidates);
    cp.max_visible = 4;
    cp.show();

    // Forward pass: walk all 12 + wrap
    for (0..15) |_| {
        cp.move(1);
        try testing.expect(cp.selected >= cp.scroll_offset);
        try testing.expect(cp.selected < cp.scroll_offset + cp.max_visible);
    }

    // Backward pass
    for (0..15) |_| {
        cp.move(-1);
        try testing.expect(cp.selected >= cp.scroll_offset);
        try testing.expect(cp.selected < cp.scroll_offset + cp.max_visible);
    }
}

test "CompletionPopup: scroll — render shows the scrolled slice, selected in accent (ascii7)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var cp = CompletionPopup.init(&scroll_candidates);
    cp.max_visible = 4;
    cp.show();

    // Advance cursor to index 5 (offset should be 2: 5 - 4 + 1 = 2)
    for (0..5) |_| cp.move(1);
    try testing.expectEqual(@as(usize, 5), cp.selected);
    try testing.expectEqual(@as(usize, 2), cp.scroll_offset);

    // Arrange + render into a surface
    var layer = OverlayLayer{};
    // max_visible=4 → height = 4 + 2 = 6
    const r = CompletionPopup.rectFor(&scroll_candidates, 4, core.layout.cell, 0, 0, .{ .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 6), r.h);
    _ = try layer.push(&cp.control, r, null);

    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // Visible rows should be candidates[2..6]: "c02", "c03", "c04", "c05"
    // Row 0 (ry = r.y+1) = "c02" — not selected → fg (green)
    try testing.expectEqualStrings("c", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 1).fg);
    // Row 1 = "c03" — not selected → fg
    try testing.expectEqualStrings("c", s.at(r.x + 1, r.y + 2).glyph());
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 2).fg);
    // Row 2 = "c04" — not selected → fg
    try testing.expectEqualStrings("c", s.at(r.x + 1, r.y + 3).glyph());
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 3).fg);
    // Row 3 = "c05" — selected (index 5 == scroll_offset 2 + row 3) → accent (yellow)
    try testing.expectEqualStrings("c", s.at(r.x + 1, r.y + 4).glyph());
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 4).fg);
}

// ── S9: native pixel paint — CompletionPopup (sunken panel + rows + selection highlight) ────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "CompletionPopup native paint: a sunken panel + an accent-filled selection-highlight row" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.move(1); // select "beta" (row 1)
    cp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };

    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    cp.control.paint(&painter, cp.control.rect, &native_test_theme);

    // Sunken frame: top-left band reads the calculated shadow.
    const lit = rgbaOf(.cyan, false); // bevel_light
    try testing.expectEqual(pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct), ps.get(0, 0));
    // The selection highlight inks accent (yellow). Row 1 sits one line height below row 0.
    const accent = rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4; // bevel_width + control_pad
    const lh: u32 = 8; // font8x8 line height
    const row1_y = pad + lh;
    var found = false;
    var x: u32 = pad;
    while (x < 110) : (x += 1) {
        if (ps.get(x, row1_y + 2) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the selection highlight is present on the selected row
}

test "CompletionPopup native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };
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
    try testing.expect(!cp.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    cp.control.paint(&painter, cp.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "CompletionPopup native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.move(1); // select "beta"

    var layer = OverlayLayer{};
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, core.layout.cell, 0, 0, .{ .w = 20, .h = 12 });
    _ = try layer.push(&cp.control, r, null);

    var s = try Surface.init(testing.allocator, 20, 12);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // Row 0 = "alpha" (not selected → fg green); Row 1 = "beta" (selected → accent yellow). Unperturbed.
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 1).fg);
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 2).fg);
}

// ── a11y / semantic projection tests ────────────────────────────────────────────────────────────

test "CompletionPopup a11y: N candidates project N .listitem rows, the cursor row selected" {
    var cp = CompletionPopup.init(&sample_candidates); // alpha/beta/gamma/delta
    const kids = cp.control.vtable.children(&cp.control);
    try testing.expectEqual(@as(usize, 4), kids.len);
    for (kids) |k| try testing.expectEqual(core.Role.listitem, k.role);
    try testing.expectEqualStrings("alpha", kids[0].name);
    try testing.expectEqualStrings("beta", kids[1].name);
    try testing.expectEqualStrings("gamma", kids[2].name);
    try testing.expectEqualStrings("delta", kids[3].name);
    // A hard-coded single-stub face would fail the count/name assertions above; this is what
    // discriminates it from a real per-candidate derivation.
    for (kids, 0..) |k, i| try testing.expectEqual(i == 0, k.sem_state.selected);

    // Move the cursor: the SAME control re-derives which row is selected on the next walk.
    cp.move(1); // → "beta"
    const kids2 = cp.control.vtable.children(&cp.control);
    for (kids2, 0..) |k, i| try testing.expectEqual(i == 1, k.sem_state.selected);
}

test "CompletionPopup a11y: rows are never focused -- the popup is key-transparent (focus-model.md 'The forest')" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.move(2); // move the cursor off row 0, so a wrong "focused == selected" impl would be visible
    const kids = cp.control.vtable.children(&cp.control);
    for (kids) |k| try testing.expect(!k.focused);
}

test "CompletionPopup a11y: a candidate list past MAX_SEM_ITEMS is bounded -- the surplus is dropped from the FACE only" {
    const n = MAX_SEM_ITEMS + 10;
    var buf: [n][]const u8 = undefined;
    var storage: [n][8]u8 = undefined;
    for (0..n) |i| buf[i] = try std.mem.print(&storage[i], "c{d}", .{i});

    var cp = CompletionPopup.init(&buf);
    const kids = cp.control.vtable.children(&cp.control);
    // FACE bounded at MAX_SEM_ITEMS even though `candidates` itself holds MAX_SEM_ITEMS + 10.
    try testing.expectEqual(MAX_SEM_ITEMS, kids.len);
    try testing.expectEqualStrings("c0", kids[0].name);
    try testing.expectEqualStrings(buf[MAX_SEM_ITEMS - 1], kids[MAX_SEM_ITEMS - 1].name);
    // The VISUAL render is unaffected by the face bound: `candidates` (what render/move/accept walk)
    // still holds every row.
    try testing.expectEqual(n, cp.candidates.len);
    // The seam-level check: this list does NOT fit the face, so a boundary that never clamps silently
    // (repl.zig's Tab handling) must refuse it whole rather than accept a silently-truncated face.
    try testing.expect(!CompletionPopup.semFaceFits(&buf));
    try testing.expect(CompletionPopup.semFaceFits(&sample_candidates));
}

test "CompletionPopup a11y: a candidate whose name overflows the arena gets no stub (never a cut or empty one)" {
    const big: [SEM_NAMES_CAP - 10]u8 = @splat('a');
    const wide: [40]u8 = @splat('b');
    var cp = CompletionPopup.init(&.{ &big, &wide, "tiny" });
    const kids = cp.control.vtable.children(&cp.control);
    // `big` fits; `wide` does not (10 bytes of room) and ends the face; `tiny` is not announced past a gap.
    try testing.expectEqual(@as(usize, 1), kids.len);
    try testing.expectEqual(big.len, kids[0].name.len);
    for (kids) |k| try testing.expect(k.name.len > 0);
    // The visual candidate list is whole.
    try testing.expectEqual(@as(usize, 3), cp.candidates.len);
}

test "CompletionPopup: Space accepts, other text does not" {
    var cp = CompletionPopup.init(&.{ "a", "b" });
    try testing.expect(!cp.onKeystroke(Keystroke.char('x')));
    try testing.expect(!cp.accepted);
    try testing.expect(cp.onKeystroke(Keystroke.char(' ')));
}

test "CompletionPopup.openIn: rectFor against layer.bounds; NoBounds, then AlreadyOpen" {
    var cp = CompletionPopup.init(&sample_candidates);
    var layer = OverlayLayer{};
    try testing.expectError(error.NoBounds, cp.openIn(&layer, null, core.layout.cell, 1, 1));
    layer.bounds = .{ .w = 40, .h = 20 };
    try cp.openIn(&layer, null, core.layout.cell, 1, 1);
    try testing.expectEqual(CompletionPopup.rectFor(&sample_candidates, cp.max_visible, core.layout.cell, 1, 1, layer.bounds.?), layer.entries[0].rect);
    try testing.expectError(error.AlreadyOpen, cp.openIn(&layer, null, core.layout.cell, 1, 1));
}
