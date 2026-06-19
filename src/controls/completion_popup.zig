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
//! ── sizing ──────────────────────────────────────────────────────────────────────────────────────────
//! `rectFor` computes an anchored rect: width = widest candidate + 2 border cols (min 4), height = min
//! of candidate count and `max_visible` (default 8) + 2 border rows. Scrolling is a follow-on (see TODO).
//!
//! **Semantic face**: `role = .listbox` (an interactive selection list). `widget = null` (a native
//! dropdown/autocomplete mapping is a later track — TTM_*/layered-window follow-on).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const unicode = @import("../text/unicode.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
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
    /// Whether the popup is currently shown (the host consults this for its dismiss loop).
    open: bool = false,
    /// Set true when `accept` fires — the host hides the popup and resets this for the next show.
    accepted: bool = false,
    /// Maximum visible rows (default `DEFAULT_MAX_VISIBLE`). Scrolling is a follow-on.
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
        // widget = null — native dropdown/autocomplete mapping is a later track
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

    /// Move the selection cursor by `delta` (+1 down, -1 up), wrapping. No-op if no candidates.
    pub fn move(self: *CompletionPopup, delta: isize) void {
        const n = self.candidates.len;
        if (n == 0) return;
        const idx: isize = @intCast(self.selected);
        const next: isize = @mod(idx + delta, @as(isize, @intCast(n)));
        self.selected = @intCast(next);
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
            0xF002 => { self.move(-1); return false; }, // Up
            0xF003 => { self.move(1);  return false; }, // Down
            '\r', '\n', ' ' => { self.accept(); return self.accepted; },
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
        var row: u16 = 0;
        for (self.candidates) |cand| {
            if (row >= self.max_visible) break;
            const ry = r.y + 1 + row;
            if (ry >= r.y + r.h - 1) break;
            const sel = (row == @as(u16, @intCast(@min(self.selected, 0xFFFF))));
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
    try testing.expect(!cp.open);
    try testing.expect(!cp.accepted);
    try testing.expectEqual(core.Role.list, cp.control.role);
    try testing.expect(cp.control.vtable.widget == null);
}

test "CompletionPopup: show resets cursor and accepted, hide closes" {
    var cp = CompletionPopup.init(&sample_candidates);
    cp.selected = 2;
    cp.accepted = true;
    cp.show();
    try testing.expect(cp.open);
    try testing.expectEqual(@as(usize, 0), cp.selected); // reset on show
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
    cp.move(1); cp.move(1); // → 3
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
    try testing.expect(cp.onKey('\r'));    // Enter → accept "beta", returns true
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
    try testing.expect(!cp.accepted); // no candidates → accepted stays false... wait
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
