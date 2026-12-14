//! `followCursor` — the discrete cursor-follow scroll adjustment shared by every virtualized,
//! single-cursor list-shaped control (`List`, `TreeView`, `TableView`, `CompletionPopup`): given a
//! cursor position and a viewport height (in rows), shift `scroll_top` the minimum amount needed to
//! keep the cursor inside the visible window.
//!
//! Extracted 2026-08-03 (reuse sweep) from four call sites whose two-branch arithmetic was
//! byte-identical modulo field names. Deliberately NOT extracted alongside it: each control's own
//! "how many rows fit" computation (`List.viewportRows`, `TreeView.viewportRows`,
//! `TableView.dataViewportRows`) — read line-by-line, these three genuinely differ in their
//! cell-mode branch (List returns the full unvirtualized row count; TreeView returns the raw cell
//! rect height; TableView subtracts one row for its header band in BOTH cell and native mode), so a
//! merged `viewportRows` would either be wrong for at least one caller or need per-caller mode flags
//! that just re-encode the existing logic behind an indirection. Also NOT touched:
//! `ScrollViewer.ensureVisible`, which follows a continuous pixel/cell RANGE rather than a discrete
//! row cursor — a different algorithm, not a copy of this one.
//!
//! `RowStack` (below) is the shared row GEOMETRY: the captured pitch, inset and header from which paint,
//! hit-test and arranged/semantic rects of every list-shaped control derive a row's band. It keeps the above
//! deliberately explicit: it answers "how many rows fit" only from a captured pitch.

const std = @import("std");
const pointer = @import("../input/pointer.zig");
const WheelAccum = pointer.WheelAccum;
const WheelEvent = pointer.WheelEvent;
const core = @import("../core/core.zig");
const Rect = core.Rect;
const Keystroke = core.Keystroke;

/// Shift `scroll_top` so `cursor` stays within a `viewport`-row-tall visible window: scrolls down
/// (forward) the minimum amount if the cursor fell below the window, up (back) if it fell above.
/// Callers own their own "not yet laid out" / "no selection" guards and their own viewport-row
/// computation; this is purely the two-branch adjustment once both are known.
pub fn followCursor(scroll_top: *usize, cursor: usize, viewport: usize) void {
    if (cursor >= scroll_top.* + viewport) scroll_top.* = cursor - viewport + 1;
    if (cursor < scroll_top.*) scroll_top.* = cursor;
}

/// The row-cursor keys every list-shaped control shares: Up/Down and `k`/`j` (one row), Home/End (first/last),
/// PgUp/PgDn (`pageRows(viewport)` rows). Returns where `ks` puts the cursor (clamped, no wrap; it may equal
/// `cursor` at an edge, which the key still consumes), or null when `ks` is not a row key or there are no rows.
/// With no cursor (`null`), a forward key (Down, PgDn, Home) lands on the first row and a backward one (Up,
/// PgUp, End) on the last. Shift+Down steps as Down does; a chord with Ctrl or Alt is not a row key (null), so it
/// reaches an enclosing handler. `viewport == 0` means the control has no window of its own (a cell-look List
/// is painted whole inside a ScrollViewer): PgUp/PgDn are then null, so the enclosing scroller pages.
pub fn stepRow(ks: Keystroke, cursor: ?usize, len: usize, viewport: usize) ?usize {
    if (len == 0) return null;
    const Step = enum { up, down, home, end, pgup, pgdn };
    const step: Step = switch (ks) {
        .text => |cp| switch (cp) {
            'k' => .up,
            'j' => .down,
            else => return null,
        },
        .chord => |ch| if (ch.mods.ctrl or ch.mods.alt) return null else switch (ch.key) {
            .arrow_up => .up,
            .arrow_down => .down,
            .home => .home,
            .end => .end,
            .page_up => .pgup,
            .page_down => .pgdn,
            else => return null,
        },
    };
    if (viewport == 0 and (step == .pgup or step == .pgdn)) return null;
    const last = len - 1;
    const cur = cursor orelse return switch (step) {
        .down, .home, .pgdn => 0,
        .up, .end, .pgup => last,
    };
    const page = pageRows(viewport);
    return switch (step) {
        .up => cur -| 1,
        .down => @min(cur +| 1, last),
        .home => 0,
        .end => last,
        .pgup => cur -| page,
        .pgdn => @min(cur +| page, last),
    };
}

/// Where a keyboard context request anchors: the bottom-left of the cursor row's shown rect, saturated to
/// the u16 point an overlay push takes. With no shown rect (the row is clipped away) the request's own
/// point stands.
pub fn contextAnchor(row_shown: ?Rect, req: core.ContextRequest) struct { x: u16, y: u16 } {
    const r = row_shown orelse return .{ .x = req.x, .y = req.y };
    const sat = std.math.maxInt(u16);
    return .{
        .x = @intCast(@min(@as(i32, r.x), sat)),
        .y = @intCast(@min(@as(i32, r.y) + r.h, sat)),
    };
}

/// What `followCursor` last saw: the cursor and the viewport height. A control re-follows its cursor in
/// `arrange` only when one of them changed, so a wheel that moved `scroll_top` away from the cursor is not
/// snapped back by the next layout pass; a cursor move re-follows at the move.
pub const Follow = struct {
    cursor: ?usize = null,
    rows: usize = 0,

    /// Follow now (a cursor move, a click), and remember what was followed.
    pub fn apply(self: *Follow, scroll_top: *usize, cursor: usize, viewport: usize) void {
        followCursor(scroll_top, cursor, viewport);
        self.cursor = cursor;
        self.rows = viewport;
    }

    /// Follow only when the cursor or the viewport differs from the last follow (an arrange pass: the first
    /// layout, a resized viewport, a cursor a signal moved).
    pub fn applyIfChanged(self: *Follow, scroll_top: *usize, cursor: usize, viewport: usize) void {
        if (self.cursor == cursor and self.rows == viewport) return;
        self.apply(scroll_top, cursor, viewport);
    }
};

/// The rows a wheel page moves over a `viewport`-row window: the viewport less a row, at least one.
pub fn pageRows(viewport: usize) usize {
    return @max(viewport, 2) - 1;
}

/// A wheel over a row window: move `top` by the whole rows `ev.dy` comes to (a line is one row, a page
/// `page_rows` of them (`pageRows(viewport)` for the usual viewport less a row; a console that keeps context
/// lines passes its own), a pixel `px_per_row` of them), clamped to `[0, total - viewport]`. True when `top`
/// moved; at either limit it is false (and the remainder dropped) so the wheel passes outward. A delta that
/// only adds to a partial row still counts as taken (true) when the window can move that way, so it does not
/// leak out to an enclosing scroller; a horizontal-only delta is not ours. Never touches a selection.
pub fn wheelRows(top: *usize, accum: *WheelAccum, ev: WheelEvent, total: usize, viewport: usize, page_rows: usize, px_per_row: i32) bool {
    if (ev.dy == 0) return false;
    const max_top = total -| viewport;
    const rows = accum.take(ev.dy, ev.unit, .{
        .per_line = 1,
        .per_page = @intCast(@min(page_rows, std.math.maxInt(i32))),
        .px_per_unit = px_per_row,
    });
    if (rows == 0) {
        // A fraction of a row, kept for the next delta: taken, unless the window cannot move that way.
        const at_limit = if (ev.dy > 0) top.* >= max_top else top.* == 0;
        if (at_limit) accum.reset();
        return !at_limit;
    }
    const cur: i64 = @intCast(@min(top.*, std.math.maxInt(i32)));
    const next: usize = @intCast(std.math.clamp(cur + rows, 0, @as(i64, @intCast(@min(max_top, std.math.maxInt(i32))))));
    if (next == top.*) {
        accum.reset();
        return false;
    }
    top.* = next;
    return true;
}

/// The row-window state every virtualized list-shaped control keeps: the first shown row (`top`), the follow and
/// wheel bookkeeping, and `[lo, hi)`, the rows currently arranged at a real rect (every other row's rect is
/// empty, so a row scrolled out never wins a hit-test over the row now shown there). One struct so `List`,
/// `TableView` and `TreeView` share the machinery instead of three copies of it.
pub const RowWindow = struct {
    top: usize = 0,
    follow: Follow = .{},
    wheel_acc: WheelAccum = .{},
    lo: usize = 0,
    hi: usize = 0,

    /// Follow `cursor` now (a cursor move, a click) and remember what was followed.
    pub fn followNow(self: *RowWindow, cursor: usize, viewport: usize) void {
        self.follow.apply(&self.top, cursor, viewport);
    }

    /// Follow only when the cursor or the viewport changed since the last follow (an arrange pass).
    pub fn followIfChanged(self: *RowWindow, cursor: usize, viewport: usize) void {
        self.follow.applyIfChanged(&self.top, cursor, viewport);
    }

    /// The wheel: scroll `top` by whole rows (page = `pageRows(viewport)`); see `wheelRows`.
    pub fn wheel(self: *RowWindow, ev: WheelEvent, total: usize, viewport: usize, px_per_row: i32) bool {
        return wheelRows(&self.top, &self.wheel_acc, ev, total, viewport, pageRows(viewport), px_per_row);
    }

    /// Record the window now arranged as `[lo, hi)`, first calling `emptyFn(ctx, i)` for every row of the OLD
    /// window outside it (the caller gives those an empty rect). Only the old window is walked, so a scroll
    /// is O(window).
    pub fn relayout(self: *RowWindow, lo: usize, hi: usize, ctx: anytype, comptime emptyFn: fn (@TypeOf(ctx), usize) void) void {
        var i = self.lo;
        while (i < self.hi) : (i += 1) {
            if (i < lo or i >= hi) emptyFn(ctx, i);
        }
        self.lo = lo;
        self.hi = hi;
    }

    /// Forget the arranged window (fresh rows, unarranged): the next layout starts from scratch.
    pub fn forget(self: *RowWindow) void {
        self.lo = 0;
        self.hi = 0;
    }
};

/// A pixel painter's rect (wider integers) as the saturated `Rect` a `RowStack` takes: a surface fits the u16 range.
pub fn rectOf(r: anytype) Rect {
    const max = std.math.maxInt(u16);
    return .{ .x = @intCast(@min(r.x, max)), .y = @intCast(@min(r.y, max)), .w = @intCast(@min(r.w, max)), .h = @intCast(@min(r.h, max)) };
}

/// The geometry of a vertical stack of equal-pitch rows inside a framed field, CAPTURED at measure time from the
/// layout context (an atlas context's line height is not the painter font's), so every consumer of row `i`
/// (the paint, the hit-test, the arranged or semantic rect) derives its band from the same three numbers
/// and cannot drift. All values are in the control's own unit.
///   * `pitch`  — the row height; 0 means CELL mode / never captured (`native()` false), where rows are one unit.
///   * `inset`  — the frame inset, each side (the sunken bevel + pad; a menu's `boxInset`).
///   * `header` — extra height before the first row, inside the inset (a TableView's header band).
/// A window of rows starts at some `top` row; row `i`'s `slot` is `i - top`. What stays per control, on purpose:
/// how many rows the window shows when NOT native (List paints every row, TreeView uses the raw cell height,
/// TableView `rect.h - 1`; see the header comment) and how a row is indented or divided into columns.
/// A ContextMenu's separators are rows like any other (they keep their pitch; only their ink differs), so its
/// row index is its item index.
pub const RowStack = struct {
    pitch: u16 = 0,
    inset: u16 = 0,
    header: u16 = 0,

    /// A framed field (List, TreeView): the line height as the pitch and `fieldInset` as the inset under a pixel
    /// look; the cell look has no captured geometry.
    pub fn field(ctx: core.LayoutContext) RowStack {
        const m = ctx.pixel orelse return .{};
        return .{ .pitch = ctx.line_height, .inset = m.fieldInset() };
    }

    /// A bordered box (ContextMenu, CompletionPopup) in either look: `line_height` rows inside `boxInset`.
    pub fn box(ctx: core.LayoutContext) RowStack {
        return .{ .pitch = @max(ctx.line_height, 1), .inset = ctx.boxInset() };
    }

    /// The same rows seen from the control's content space, whose origin is already inside the frame (a
    /// `ContentView` offsets by the inset): the inset and the header are gone, the pitch stays.
    pub fn content(self: RowStack) RowStack {
        return .{ .pitch = self.pitch };
    }

    /// Whether a pixel pitch was captured (false before measure and in the cell look).
    pub fn native(self: RowStack) bool {
        return self.pitch != 0;
    }

    /// The step between rows: the pitch, or one unit when none was captured.
    pub fn step(self: RowStack) usize {
        return @max(self.pitch, 1);
    }

    /// Units from the control's top edge to the first row.
    pub fn lead(self: RowStack) usize {
        return @as(usize, self.inset) + self.header;
    }

    /// Whole rows that fit a field `rect_h` tall (frame and header taken off); at least 1.
    pub fn rowsFit(self: RowStack, rect_h: u16) usize {
        const inner = @as(usize, rect_h) -| 2 *| @as(usize, self.inset) -| self.header;
        return @max(inner / self.step(), 1);
    }

    /// Where window slot `slot` begins, with no fit check (the arrange pass places the rows `rowsFit` admits, which
    /// is at least one even in a field too short for it).
    pub fn bandTop(self: RowStack, rect: Rect, slot: usize) usize {
        return @as(usize, rect.y) +| self.lead() +| slot *| self.step();
    }

    /// The band of window slot `slot` in a control arranged at `rect`: inside the inset, `pitch` tall, from the
    /// frame's left to its right. Null when the band does not fit above the bottom inset: the row is not painted.
    pub fn rowRect(self: RowStack, rect: Rect, slot: usize) ?Rect {
        const top = self.bandTop(rect, slot);
        const limit = @as(usize, rect.y) +| rect.h -| self.inset;
        if (top +| self.step() > limit) return null;
        return .{
            .x = rect.x +| self.inset,
            .y = @intCast(@min(top, std.math.maxInt(u16))),
            .w = rect.w -| 2 *| self.inset,
            .h = @intCast(@min(self.step(), std.math.maxInt(u16))),
        };
    }

    /// The row under a point `rel` units below the control's top edge: the window shows `viewport` rows from
    /// `top`, `total` rows exist. Null in the lead, past the viewport, past the last row, or with no rows.
    pub fn rowAtOffset(self: RowStack, rel: usize, top: usize, viewport: usize, total: usize) ?usize {
        const lead_ = self.lead();
        if (total == 0 or rel < lead_) return null;
        const slot = (rel - lead_) / self.step();
        if (slot >= viewport) return null;
        const row = top +| slot;
        return if (row < total) row else null;
    }

    /// `rowAtOffset` for a click: `y` is in the control's own (arranged-rect) space, as `activate_at` hands it.
    /// Null above the rect or before layout (`rect.h == 0`).
    pub fn rowAt(self: RowStack, rect: Rect, y: u16, win: *const RowWindow, viewport: usize, total: usize) ?usize {
        if (rect.h == 0 or y < rect.y) return null;
        return self.rowAtOffset(y - rect.y, win.top, viewport, total);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "stepRow: Up/Down/j/k clamp, Home/End jump, PgUp/PgDn move a viewport less a row; empty and non-row keys are null" {
    const down = Keystroke.key(.arrow_down);
    const up = Keystroke.key(.arrow_up);
    try testing.expectEqual(@as(?usize, 3), stepRow(down, 2, 10, 4));
    try testing.expectEqual(@as(?usize, 9), stepRow(down, 9, 10, 4)); // consumed at the edge
    try testing.expectEqual(@as(?usize, 0), stepRow(up, 0, 10, 4));
    try testing.expectEqual(@as(?usize, 4), stepRow(Keystroke.char('j'), 3, 10, 4));
    try testing.expectEqual(@as(?usize, 2), stepRow(Keystroke.char('k'), 3, 10, 4));
    try testing.expectEqual(@as(?usize, 0), stepRow(Keystroke.key(.home), 7, 10, 4));
    try testing.expectEqual(@as(?usize, 9), stepRow(Keystroke.key(.end), 2, 10, 4));
    try testing.expectEqual(@as(?usize, 5), stepRow(Keystroke.key(.page_down), 2, 10, 4)); // 4 - 1 rows
    try testing.expectEqual(@as(?usize, 9), stepRow(Keystroke.key(.page_down), 8, 10, 4));
    try testing.expectEqual(@as(?usize, 2), stepRow(Keystroke.key(.page_up), 5, 10, 4));
    try testing.expectEqual(@as(?usize, 0), stepRow(Keystroke.key(.page_up), 1, 10, 4));
    try testing.expectEqual(@as(?usize, 1), stepRow(Keystroke.key(.page_down), 0, 10, 1)); // a one-row viewport still moves
    // No cursor: forward keys land on the first row, backward keys on the last.
    try testing.expectEqual(@as(?usize, 0), stepRow(down, null, 10, 4));
    try testing.expectEqual(@as(?usize, 0), stepRow(Keystroke.key(.page_down), null, 10, 4));
    try testing.expectEqual(@as(?usize, 9), stepRow(up, null, 10, 4));
    try testing.expectEqual(@as(?usize, 9), stepRow(Keystroke.key(.end), null, 10, 4));
    // Empty list and keys that are not row keys.
    try testing.expectEqual(@as(?usize, null), stepRow(down, null, 0, 4));
    try testing.expectEqual(@as(?usize, null), stepRow(Keystroke.key(.end), 0, 0, 4));
    try testing.expectEqual(@as(?usize, null), stepRow(Keystroke.key(.enter), 2, 10, 4));
    try testing.expectEqual(@as(?usize, null), stepRow(Keystroke.char('x'), 2, 10, 4));
    // Ctrl/Alt chords are not row keys; Shift is.
    try testing.expectEqual(@as(?usize, null), stepRow(Keystroke.with(.end, .{ .ctrl = true }), 2, 10, 4));
    try testing.expectEqual(@as(?usize, null), stepRow(Keystroke.with(.arrow_down, .{ .alt = true }), 2, 10, 4));
    try testing.expectEqual(@as(?usize, 3), stepRow(Keystroke.with(.arrow_down, .{ .shift = true }), 2, 10, 4));
    // No window of its own (viewport 0): paging is the enclosing scroller's, Home/End stay ours.
    try testing.expectEqual(@as(?usize, null), stepRow(Keystroke.key(.page_down), 2, 10, 0));
    try testing.expectEqual(@as(?usize, 9), stepRow(Keystroke.key(.end), 2, 10, 0));
}

test "contextAnchor: the bottom-left of the shown rect, the request's point when nothing shows" {
    const req = core.ContextRequest{ .x = 7, .y = 8, .source = .keyboard };
    const a = contextAnchor(.{ .x = 3, .y = 4, .w = 5, .h = 2 }, req);
    try testing.expectEqual(@as(u16, 3), a.x);
    try testing.expectEqual(@as(u16, 6), a.y);
    const b = contextAnchor(null, req);
    try testing.expectEqual(@as(u16, 7), b.x);
    try testing.expectEqual(@as(u16, 8), b.y);
    const c = contextAnchor(.{ .x = 0, .y = 65535, .w = 1, .h = 3 }, req);
    try testing.expectEqual(@as(u16, 65535), c.y);
}

test "followCursor: cursor inside the window ⇒ no change" {
    var top: usize = 2;
    followCursor(&top, 3, 5); // window is [2, 7)
    try testing.expectEqual(@as(usize, 2), top);
}

test "followCursor: cursor below the window ⇒ scrolls down the minimum amount" {
    var top: usize = 0;
    followCursor(&top, 10, 5); // window [0,5) doesn't cover 10 ⇒ top becomes 10-5+1=6, window [6,11)
    try testing.expectEqual(@as(usize, 6), top);
}

test "followCursor: cursor above the window ⇒ scrolls up to the cursor" {
    var top: usize = 10;
    followCursor(&top, 3, 5); // cursor above top ⇒ top snaps to the cursor
    try testing.expectEqual(@as(usize, 3), top);
}

test "followCursor: cursor exactly at the last visible row is not disturbed" {
    var top: usize = 0;
    followCursor(&top, 4, 5); // window [0,5): row 4 is the last visible row
    try testing.expectEqual(@as(usize, 0), top);
}

test "wheelRows: a partial row is taken (it does not leak to an enclosing scroller); at a limit it passes out; a dx-only delta is not ours" {
    var top: usize = 0;
    var acc = WheelAccum{};
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, pageRows(5), 1)); // a third of a row: taken
    try testing.expectEqual(@as(usize, 0), top);
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, pageRows(5), 1));
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, pageRows(5), 1)); // the third completes the row
    try testing.expectEqual(@as(usize, 1), top);
    top = 0;
    acc = .{};
    try testing.expect(!wheelRows(&top, &acc, .{ .dy = -40 }, 20, 5, pageRows(5), 1)); // a fraction upward at the top: out
    try testing.expectEqual(@as(i32, 0), acc.rem);
    top = 15;
    try testing.expect(!wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, pageRows(5), 1)); // at the bottom: out
    try testing.expect(!wheelRows(&top, &acc, .{ .dx = 120 }, 20, 5, pageRows(5), 1)); // horizontal only
}

test "wheelRows: the page size is the caller's (a console keeping context lines passes rows - 2)" {
    var top: usize = 0;
    var acc = WheelAccum{};
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 120, .unit = .page }, 100, 10, 8, 1));
    try testing.expectEqual(@as(usize, 8), top);
    top = 0;
    acc = .{};
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 120, .unit = .page }, 100, 10, pageRows(10), 1));
    try testing.expectEqual(@as(usize, 9), top);
}

test "RowWindow.relayout: only the old window's rows outside the new one are emptied" {
    const Log = struct {
        emptied: [8]bool = std.mem.zeroes([8]bool),
        fn empty(self: *@This(), i: usize) void {
            self.emptied[i] = true;
        }
    };
    var log = Log{};
    var win = RowWindow{};
    win.relayout(2, 5, &log, Log.empty); // first layout: nothing to empty
    try testing.expect(!std.mem.containsAtLeast(bool, &log.emptied, 1, &.{true}));
    win.relayout(4, 7, &log, Log.empty); // 2, 3 left; 4 stays
    try testing.expectEqualSlices(bool, &.{ false, false, true, true, false, false, false, false }, &log.emptied);
    try testing.expectEqual(@as(usize, 4), win.lo);
    try testing.expectEqual(@as(usize, 7), win.hi);
    win.forget();
    log = .{};
    win.relayout(0, 1, &log, Log.empty); // forgotten: no old rows to empty
    try testing.expect(!log.emptied[4]);
}

test "RowStack.rowsFit: inner height over the pitch, at least one; a header band is taken off" {
    const rs = RowStack{ .pitch = 8, .inset = 6 };
    try testing.expectEqual(@as(usize, 3), rs.rowsFit(40)); // (40 - 12) / 8
    try testing.expectEqual(@as(usize, 1), rs.rowsFit(10)); // nothing fits: still one
    try testing.expectEqual(@as(usize, 1), rs.rowsFit(0));
    const t = RowStack{ .pitch = 8, .inset = 6, .header = 8 };
    try testing.expectEqual(@as(usize, 2), t.rowsFit(40)); // the header takes one of the three bands
    try testing.expectEqual(@as(usize, 4), (RowStack{ .header = 1 }).rowsFit(5)); // cell TableView: rect.h - 1
}

test "RowStack.rowRect: the band of a slot, null once it no longer fits above the bottom inset" {
    const rs = RowStack{ .pitch = 8, .inset = 6 };
    const rect = Rect{ .x = 10, .y = 4, .w = 50, .h = 40 };
    const r1 = rs.rowRect(rect, 1).?;
    try testing.expectEqual(Rect{ .x = 16, .y = 4 + 6 + 8, .w = 38, .h = 8 }, r1);
    try testing.expect(rs.rowRect(rect, 2) != null); // 4+6+16+8 = 34 <= 4+40-6
    try testing.expect(rs.rowRect(rect, 3) == null);
}

test "RowStack: rowAt inverts rowRect for every slot of the window, and the lead, the end and the frame are null" {
    const rs = RowStack{ .pitch = 8, .inset = 6, .header = 8 };
    const rect = Rect{ .x = 0, .y = 4, .w = 50, .h = 60 };
    var win = RowWindow{ .top = 3 };
    const fit = rs.rowsFit(rect.h);
    for (0..fit) |slot| {
        const band = rs.rowRect(rect, slot).?;
        try testing.expectEqual(@as(?usize, 3 + slot), rs.rowAt(rect, band.y, &win, fit, 10));
        try testing.expectEqual(@as(?usize, 3 + slot), rs.rowAt(rect, band.y + band.h - 1, &win, fit, 10));
    }
    try testing.expectEqual(@as(?usize, null), rs.rowAt(rect, 4 + 6 + 7, &win, fit, 10)); // in the header band
    try testing.expectEqual(@as(?usize, null), rs.rowAt(rect, 3, &win, fit, 10)); // above the rect
    win.top = 9;
    try testing.expectEqual(@as(?usize, null), rs.rowAt(rect, 4 + 6 + 8 + 8, &win, fit, 10)); // past the last row
    try testing.expectEqual(@as(?usize, null), rs.rowAt(.{}, 0, &win, fit, 10)); // not laid out
}
