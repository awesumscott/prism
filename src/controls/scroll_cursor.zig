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

/// Shift `scroll_top` so `cursor` stays within a `viewport`-row-tall visible window: scrolls down
/// (forward) the minimum amount if the cursor fell below the window, up (back) if it fell above.
/// Callers own their own "not yet laid out" / "no selection" guards and their own viewport-row
/// computation; this is purely the two-branch adjustment once both are known.
pub fn followCursor(scroll_top: *usize, cursor: usize, viewport: usize) void {
    if (cursor >= scroll_top.* + viewport) scroll_top.* = cursor - viewport + 1;
    if (cursor < scroll_top.*) scroll_top.* = cursor;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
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
