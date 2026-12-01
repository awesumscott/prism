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

const std = @import("std");
const pointer = @import("../input/pointer.zig");
const WheelAccum = pointer.WheelAccum;
const WheelEvent = pointer.WheelEvent;

/// Shift `scroll_top` so `cursor` stays within a `viewport`-row-tall visible window: scrolls down
/// (forward) the minimum amount if the cursor fell below the window, up (back) if it fell above.
/// Callers own their own "not yet laid out" / "no selection" guards and their own viewport-row
/// computation; this is purely the two-branch adjustment once both are known.
pub fn followCursor(scroll_top: *usize, cursor: usize, viewport: usize) void {
    if (cursor >= scroll_top.* + viewport) scroll_top.* = cursor - viewport + 1;
    if (cursor < scroll_top.*) scroll_top.* = cursor;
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

/// A wheel over a row window: move `top` by the whole rows `ev.dy` comes to (a line is one row, a page the
/// viewport less a row, a pixel `px_per_row` of them), clamped to `[0, total - viewport]`. True when `top`
/// moved; at either limit it is false (and the remainder dropped) so the wheel passes outward. A delta that
/// only adds to a partial row still counts as taken (true) when the window can move that way, so it does not
/// leak out to an enclosing scroller; a horizontal-only delta is not ours. Never touches a selection.
pub fn wheelRows(top: *usize, accum: *WheelAccum, ev: WheelEvent, total: usize, viewport: usize, px_per_row: i32) bool {
    if (ev.dy == 0) return false;
    const max_top = total -| viewport;
    const rows = accum.take(ev.dy, ev.unit, .{
        .per_line = 1,
        .per_page = @intCast(@max(viewport, 2) - 1),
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

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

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
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, 1)); // a third of a row: taken
    try testing.expectEqual(@as(usize, 0), top);
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, 1));
    try testing.expect(wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, 1)); // the third completes the row
    try testing.expectEqual(@as(usize, 1), top);
    top = 0;
    acc = .{};
    try testing.expect(!wheelRows(&top, &acc, .{ .dy = -40 }, 20, 5, 1)); // a fraction upward at the top: out
    try testing.expectEqual(@as(i32, 0), acc.rem);
    top = 15;
    try testing.expect(!wheelRows(&top, &acc, .{ .dy = 40 }, 20, 5, 1)); // at the bottom: out
    try testing.expect(!wheelRows(&top, &acc, .{ .dx = 120 }, 20, 5, 1)); // horizontal only
}
