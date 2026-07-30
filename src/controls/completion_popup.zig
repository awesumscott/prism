//! `CompletionPopup` — a floating candidate-list popup that wires the seam a `TextInput` or `Repl`
//! completion needs: a bordered selectable list of candidate strings, keyboard-driven (Up/Down to
//! navigate, Enter to accept, Escape to dismiss). It is the "completion widget" the REPL and any inline
//! editor wants — Popup + selectable List unified into one control (rather than a Popup wrapping a List,
//! which would need a separate selection-state layer; here the selection cursor lives in the struct itself
//! and the render draws a single highlighted row in the theme `accent` exactly as `ContextMenu` does).
//!
//! ── interaction contract ─────────────────────────────────────────────────────────────────────────────
//!   * The host calls `show` to display (push into an `OverlayLayer` at the chosen anchor) and `hide` /
//!     the overlay's `pop`/`remove` to close.
//!   * Arrow keys: Up/Down move the selection cursor (wrapping). Enter (or Space) fires `on_accept` with
//!     the selected candidate string and sets `accepted = true` — the host then hides the popup.
//!   * Escape: the host pops on its own Escape handling; `accepted` stays false.
//!   * Outside-click: the host's light-dismiss logic (null `OverlayLayer.hitTest`) hides the popup.
//!
//! ── on_accept callback ──────────────────────────────────────────────────────────────────────────────
//! `on_accept: ?*const fn(?*anyopaque, []const u8) void` — called with the owner context + the chosen
//! candidate string. The string is a slice into `candidates` (caller-owned, stable while the popup is
//! visible). After firing, `accepted = true`; the host resets it when re-showing the popup with new
//! candidates (or simply replaces the control).
//!
//! ── sizing + scrolling ──────────────────────────────────────────────────────────────────────────────
//! `rectFor` computes an anchored rect: width = widest candidate + 2 border cols (min 4), height = min
//! of candidate count and `max_visible` (default 8) + 2 border rows. When candidates exceed `max_visible`
//! a scroll window is maintained: `scroll_offset` tracks the first visible row; `move` advances the cursor
//! and keeps it in view (mirroring the `scrollToCursor` idiom in `TableView`). Wrap-around (bottom→top or
//! top→bottom) resets the offset to follow the cursor to whichever end it landed on.
//!
//! **Semantic face**: `role = .listbox` (an interactive selection list).
//! **Native mapping**: `widget` returns `.completion_list` carrying `items`/`selected` (the existing
//! `NativeWidget` list fields — see `core.WidgetKind.completion_list`'s doc comment). The win32 backend's
//! `showCompletionPopup` shares the SAME owned `WS_POPUP` shell `Popup`'s `.flyout_popup` mapping uses, but
//! hosts a native `LISTBOX` child (populated from `candidates`/`selected`) instead of realizing an
//! arbitrary child subtree. Accepts on `LBN_DBLCLK` (the listbox forwards it to the shell as `WM_COMMAND`)
//! or Enter (intercepted in the message loop — a plain `LISTBOX` fires no notification for Enter); dismiss
//! on focus loss reuses the shell's shared `WM_ACTIVATE(WA_INACTIVE)` handling.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const unicode = @import("../text/unicode.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;
const OverlayLayer = render.OverlayLayer;

fn box(unicode_form: []const u8, ascii_form: []const u8) []const u8 {
    return switch (glyphs.current()) {
        .ascii7 => ascii_form,
        .cp437, .unicode => unicode_form,
    };
}

/// Default maximum visible rows (without scrolling). A follow-on may expose this as a field.
pub const DEFAULT_MAX_VISIBLE: u16 = 8;

pub const CompletionPopup = struct {
    control: Control,
    /// The candidate strings. Caller-owned, must outlive the popup while it is visible.
    candidates: []const []const u8,
    /// Currently-selected candidate index (the keyboard cursor).
    selected: usize = 0,
    /// First visible candidate index (scroll window top). Kept in sync with `selected` by
    /// `scrollToCursor` so the selection is always within the visible `max_visible` rows.
    scroll_offset: usize = 0,
    /// Whether the popup is currently shown (the host consults this for its dismiss loop).
    open: bool = false,
    /// Set true when `accept` fires — the host hides the popup and resets this for the next show.
    accepted: bool = false,
    /// Maximum visible rows (default `DEFAULT_MAX_VISIBLE`).
    max_visible: u16 = DEFAULT_MAX_VISIBLE,
    /// Called with `(ctx, chosen_string)` when the user accepts a candidate.
    on_accept: ?*const fn (?*anyopaque, []const u8) void = null,
    /// Opaque owner context passed to `on_accept`.
    ctx: ?*anyopaque = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        .widget = widgetFn,
    };

    pub fn init(candidates: []const []const u8) CompletionPopup {
        return .{
            .control = .{ .vtable = &vtable, .role = .list },
            .candidates = candidates,
        };
    }

    /// Mark shown (the host then pushes into the overlay at `rectFor`'s rect). Resets `accepted`.
    pub fn show(self: *CompletionPopup) void {
        self.open = true;
        self.accepted = false;
        self.selected = 0; // reset cursor on each show
        self.scroll_offset = 0; // reset scroll on each show
    }

    /// Mark hidden (the host then removes from the overlay).
    pub fn hide(self: *CompletionPopup) void {
        self.open = false;
    }

    /// The overlay rect for this popup anchored at `(ax, ay)` (e.g. the cursor position in the text
    /// input, in absolute coords), clamped within `bounds`. Width = widest candidate + 2 border cols
    /// (min 4); height = min(candidates.len, max_visible) + 2 border rows. Pure geometry.
    pub fn rectFor(candidates: []const []const u8, max_visible: u16, ax: u16, ay: u16, bounds: Size) Rect {
        var max_w: u16 = 2; // minimum interior width 2 (so the popup is at least 4 wide)
        for (candidates) |c| {
            const w = unicode.displayWidth(c);
            if (w > max_w) max_w = w;
        }
        const visible = @min(@as(u16, @intCast(@min(candidates.len, 0xFFFD))), max_visible);
        const w = @min(max_w +| 2, bounds.w);
        const h = @min(visible +| 2, bounds.h);
        var x = ax;
        var y = ay;
        if (x +| w > bounds.w) x = bounds.w -| w;
        if (y +| h > bounds.h) y = bounds.h -| h;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// Adjust `scroll_offset` so `selected` stays within the visible window of `max_visible` rows.
    /// Mirrors `TableView.scrollToCursor`. Called by `move` after each cursor update.
    fn scrollToCursor(self: *CompletionPopup) void {
        const mv: usize = self.max_visible;
        // Scroll down: cursor is below the bottom of the visible window.
        if (self.selected >= self.scroll_offset + mv) {
            self.scroll_offset = self.selected - mv + 1;
        }
        // Scroll up: cursor is above the top of the visible window.
        if (self.selected < self.scroll_offset) {
            self.scroll_offset = self.selected;
        }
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

    /// Accept the currently-selected candidate: fire `on_accept(ctx, candidate)`, set `accepted = true`,
    /// and hide the popup. No-op if no candidates.
    pub fn accept(self: *CompletionPopup) void {
        if (self.candidates.len == 0) return;
        const chosen = self.candidates[@min(self.selected, self.candidates.len - 1)];
        if (self.on_accept) |cb| cb(self.ctx, chosen);
        self.accepted = true;
        self.hide();
    }

    /// Classify + apply a keypress:
    ///   Up/Down   — move the selection cursor (wrapping).
    ///   Enter/Spc — accept the selected candidate (fires callback, hides).
    ///   Escape    — returns false; the host pops on its own Escape handling.
    /// Returns true if a key was consumed and resulted in an accept (host should remove from overlay).
    /// Returns false for navigation (cursor moved, no dismiss) or unrecognised keys.
    pub fn onKey(self: *CompletionPopup, key: u21) bool {
        switch (key) {
            0xF002 => {
                self.move(-1);
                return false;
            }, // Up
            0xF003 => {
                self.move(1);
                return false;
            }, // Down
            '\r', '\n', ' ' => {
                self.accept();
                return self.accepted;
            },
            else => return false,
        }
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *CompletionPopup = @fieldParentPtr("control", c);
        _ = ctx;
        const want = rectFor(self.candidates, self.max_visible, 0, 0, .{ .w = 0xFFFF, .h = 0xFFFF });
        return .{ .w = @min(want.w, avail.w), .h = @min(want.h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // rows drawn directly in render; no retained child controls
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

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const CompletionPopup, theme: *const Theme) bool {
        return self.control.paintEngages(theme);
    }

    /// Native-widget mapping (win32 owned `WS_POPUP` shell + a native LISTBOX, see the file doc comment).
    /// Unlike `ContextMenu`/`Popup`, the candidate list IS scalar data the generic `NativeWidget` descriptor
    /// already carries (`items`/`selected` — the same fields `ComboBox`/`List` populate), so this mapping
    /// is a genuine data-bearing descriptor, not a bare tag.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const CompletionPopup = @fieldParentPtr("control", c);
        return .{ .kind = .completion_list, .items = self.candidates, .selected = self.selected };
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

fn drawBox(s: *Surface, r: Rect, border: Color, bg: Color) void {
    if (r.w < 2 or r.h < 2) return;
    const tl = box("┌", "+");
    const tr = box("┐", "+");
    const bl = box("└", "+");
    const br = box("┘", "+");
    const hh = box("─", "-");
    const vv = box("│", "|");
    const x1 = r.x + r.w - 1;
    const y1 = r.y + r.h - 1;
    var yy: u16 = r.y + 1;
    while (yy < y1) : (yy += 1) {
        var xx: u16 = r.x + 1;
        while (xx < x1) : (xx += 1) s.putCluster(xx, yy, " ", 1, border, bg);
    }
    s.putCluster(r.x, r.y, tl, 1, border, bg);
    s.putCluster(x1, r.y, tr, 1, border, bg);
    s.putCluster(r.x, y1, bl, 1, border, bg);
    s.putCluster(x1, y1, br, 1, border, bg);
    var x: u16 = r.x + 1;
    while (x < x1) : (x += 1) {
        s.putCluster(x, r.y, hh, 1, border, bg);
        s.putCluster(x, y1, hh, 1, border, bg);
    }
    var y: u16 = r.y + 1;
    while (y < y1) : (y += 1) {
        s.putCluster(r.x, y, vv, 1, border, bg);
        s.putCluster(x1, y, vv, 1, border, bg);
    }
}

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
    try testing.expect(!cp.open);
    try testing.expect(!cp.accepted);
    try testing.expectEqual(core.Role.list, cp.control.role);
}

test "CompletionPopup: maps to WidgetKind.completion_list, descriptor carries candidates + selected" {
    var cp = CompletionPopup.init(&sample_candidates);
    try testing.expect(cp.control.vtable.widget != null);
    var wgt = cp.control.vtable.widget.?(&cp.control);
    try testing.expectEqual(core.WidgetKind.completion_list, wgt.kind);
    try testing.expectEqual(@as(usize, 4), wgt.items.len);
    try testing.expectEqualStrings("beta", wgt.items[1]);
    try testing.expectEqual(@as(usize, 0), wgt.selected);

    cp.move(1); // select "beta"
    wgt = cp.control.vtable.widget.?(&cp.control);
    try testing.expectEqual(@as(usize, 1), wgt.selected);
}

test "CompletionPopup: show resets cursor and accepted, hide closes" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.selected = 2;
    cp.scroll_offset = 1;
    cp.accepted = true;
    cp.show();
    try testing.expect(cp.open);
    try testing.expectEqual(@as(usize, 0), cp.selected); // reset on show
    try testing.expectEqual(@as(usize, 0), cp.scroll_offset); // reset on show
    try testing.expect(!cp.accepted); // reset on show
    cp.hide();
    try testing.expect(!cp.open);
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

test "CompletionPopup: accept fires on_accept with the selected candidate and hides" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.on_accept = cpOnAccept;
    cp.show();
    cp.move(1); // select "beta"
    cp_accept_count = 0;
    cp_last_chosen = "";
    cp.accept();
    try testing.expect(cp.accepted);
    try testing.expect(!cp.open); // hidden after accept
    try testing.expectEqual(@as(u32, 1), cp_accept_count);
    try testing.expectEqualStrings("beta", cp_last_chosen);
}

test "CompletionPopup: onKey Up/Down navigate, Enter accepts" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.on_accept = cpOnAccept;
    cp.show();
    cp_accept_count = 0;

    try testing.expect(!cp.onKey(0xF003)); // Down → selected 1, no accept
    try testing.expectEqual(@as(usize, 1), cp.selected);
    try testing.expect(!cp.onKey(0xF002)); // Up → selected 0
    try testing.expectEqual(@as(usize, 0), cp.selected);
    try testing.expect(!cp.onKey(0xF003)); // Down → 1
    try testing.expect(cp.onKey('\r')); // Enter → accept "beta", returns true
    try testing.expect(cp.accepted);
    try testing.expectEqual(@as(u32, 1), cp_accept_count);
    try testing.expectEqualStrings("beta", cp_last_chosen);
}

test "CompletionPopup: Escape returns false (host-driven dismiss)" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    try testing.expect(!cp.onKey(27)); // Escape → false, popup stays until host pops
    try testing.expect(cp.open); // still open
}

test "CompletionPopup: accept with no on_accept still sets accepted + hides" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.move(2); // select "gamma"
    cp.accept();
    try testing.expect(cp.accepted);
    try testing.expect(!cp.open);
    // No crash even with null on_accept
}

test "CompletionPopup: rectFor sizes to widest candidate + border, clamped" {
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, 2, 3, .{ .w = 40, .h = 20 });
    // widest candidate: "alpha"/"gamma"/"delta" = 5 → w = 5 + 2 = 7
    try testing.expectEqual(@as(u16, 7), r.w);
    // 4 candidates < max_visible (8) → h = 4 + 2 = 6
    try testing.expectEqual(@as(u16, 6), r.h);
    try testing.expectEqual(@as(u16, 2), r.x);
    try testing.expectEqual(@as(u16, 3), r.y);
    // Clamped at right/bottom edge
    const clamped = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, 38, 19, .{ .w = 40, .h = 20 });
    try testing.expect(clamped.x + clamped.w <= 40);
    try testing.expect(clamped.y + clamped.h <= 20);
}

test "CompletionPopup: max_visible caps the visible rows" {
    const r = CompletionPopup.rectFor(&sample_candidates, 2, 0, 0, .{ .w = 40, .h = 20 });
    // max_visible = 2 → h = 2 + 2 = 4 (even though there are 4 candidates)
    try testing.expectEqual(@as(u16, 4), r.h);
}

test "CompletionPopup: renders a bordered list with selected row in accent (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var cp = CompletionPopup.init(&sample_candidates);
    cp.show();
    cp.move(1); // select "beta"

    var layer = OverlayLayer{};
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, 0, 0, .{ .w = 20, .h = 12 });
    _ = try layer.push(&cp.control, r);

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
    const r = CompletionPopup.rectFor(&.{}, DEFAULT_MAX_VISIBLE, 0, 0, .{ .w = 40, .h = 20 });
    // 0 candidates → visible = 0 → h = 0 + 2 = 2; w = 2 + 2 = 4 (min interior 2)
    try testing.expectEqual(@as(u16, 4), r.w);
    try testing.expectEqual(@as(u16, 2), r.h);
}

test "CompletionPopup: in-overlay dismiss — onKey Enter returns true, host removes it" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.on_accept = cpOnAccept;
    cp.show();

    var layer = OverlayLayer{};
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, 0, 0, .{ .w = 40, .h = 20 });
    _ = try layer.push(&cp.control, r);

    var s = try Surface.init(testing.allocator, 40, 20);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    cp_accept_count = 0;
    // Enter on "alpha" (selected = 0)
    const fired = cp.onKey('\r');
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
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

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
    const r = CompletionPopup.rectFor(&scroll_candidates, 4, 0, 0, .{ .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 6), r.h);
    _ = try layer.push(&cp.control, r);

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
    cp.control.native_paint = true;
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
    cp.control.native_paint = true;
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
    try testing.expect(!cp.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    cp.control.paint(&painter, cp.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "CompletionPopup native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var cp = CompletionPopup.init(&sample_candidates); // native_paint = false (default)
    cp.show();
    cp.move(1); // select "beta"

    var layer = OverlayLayer{};
    const r = CompletionPopup.rectFor(&sample_candidates, DEFAULT_MAX_VISIBLE, 0, 0, .{ .w = 20, .h = 12 });
    _ = try layer.push(&cp.control, r);

    var s = try Surface.init(testing.allocator, 20, 12);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // Row 0 = "alpha" (not selected → fg green); Row 1 = "beta" (selected → accent yellow). Unperturbed.
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 1).fg);
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 2).fg);
}
