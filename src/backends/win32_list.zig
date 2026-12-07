//! Native list-bearing controls (LISTBOX, COMBOBOX, and the table's push bookkeeping) — the platform-free half (01M8SSJT9). Their strings live in the
//! OS control, filled once at realize; the model's items can change afterwards (`List.setItems`), so `sync` must
//! decide when the native rows are stale and which selection to push after a refill.
//!
//! "Changed" is a generation counter the control bumps in every mutator (`NativeWidget.Items.items_gen`), NOT slice
//! identity: an app may rebuild into the same buffer. Slice pointer/length ride along only to catch a direct write
//! of the public `items` field that bypassed the mutator.
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_tree.zig.

const std = @import("std");

/// What the native control was last filled from.
pub const Seen = struct {
    gen: u64 = 0,
    ptr: usize = 0,
    len: usize = 0,

    pub fn of(gen: u64, items: []const []const u8) Seen {
        return .{ .gen = gen, .ptr = @intFromPtr(items.ptr), .len = items.len };
    }
};

/// True when the native rows no longer match the model's items.
pub fn needsRefill(seen: Seen, gen: u64, items: []const []const u8) bool {
    return seen.gen != gen or seen.ptr != @intFromPtr(items.ptr) or seen.len != items.len;
}

/// The index to hand LB_SETCURSEL/CB_SETCURSEL for `n` rows: the model's selection clamped to the rows, or -1
/// (clear) when the model has no selection (null) or there are no rows. (-1 is the documented "no selection" wParam
/// for both messages.)
pub fn selectionToPush(selected: ?usize, n: usize) ?usize {
    const s = selected orelse return null;
    return if (n == 0) null else @min(s, n - 1);
}

/// The `wParam` LB_SETCURSEL / CB_SETCURSEL take for a selection: the row, or -1 (the documented "clear") for none. The one place
/// an absent selection becomes -1; everywhere else it is an optional.
pub fn indexToWParam(sel: ?usize) usize {
    return sel orelse @bitCast(@as(isize, -1));
}

/// The selection an LB_/CB_/LVM_ reply names (`GETCURSEL`, `GETNEXTITEM`): null for the -1 "none" (and any other negative).
pub fn selectionFromReply(reply: isize) ?usize {
    return if (reply < 0) null else @intCast(reply);
}

/// WM_COMMAND LBN_SELCHANGE/LBN_DBLCLK and CBN_SELCHANGE: the index the model should take, or null when the
/// notification is one of our own pushes (`echo_active`) or the control reports no selection (`native_sel` < 0).
/// Today LB_/CB_SETCURSEL and the *_RESETCONTENT messages raise no notification, but the guard keeps a refill from
/// ever reading as a user's act (a double-click on a stale row is what made this task matter).
pub fn userSelection(echo_active: bool, native_sel: isize) ?usize {
    if (echo_active) return null;
    return selectionFromReply(native_sel);
}

/// A combo's HWND height depends on its row count (win32_combo.windowHeight), so a refill that changes the count
/// needs a re-size; an unchanged count does not.
pub fn comboNeedsResize(old_len: usize, new_len: usize) bool {
    return old_len != new_len;
}

// ── native tables (SysListView32) and the shared push bookkeeping ──────────────────────────────────────────────────────────────────
// The tree (win32_tree.zig) and the table share one scheme for the cursor the model holds against the selection the OS holds: an echo
// guard around our own pushes, and the row last pushed (null for none).

/// Counts the notifications our own pushes (a refill and SETCURSEL, TVM_DELETEITEM / TVM_EXPAND / TVM_SELECTITEM, LVM_SETITEMSTATE, SetWindowTextW) provoke. Those arrive
/// synchronously inside the SendMessage that caused them, so a counter held across the push marks exactly them.
/// Nested pushes balance; the UI thread is the only caller.
pub const EchoGuard = struct {
    depth: u32 = 0,
    pub fn enter(self: *EchoGuard) void {
        self.depth += 1;
    }
    pub fn leave(self: *EchoGuard) void {
        self.depth -|= 1;
    }
    pub fn active(self: *const EchoGuard) bool {
        return self.depth != 0;
    }
};

/// The row to push to a native tree/table on a same-shape sync (01M8SF097): the model cursor, when it names a row AND differs
/// from what was last pushed (`pushed`, null for none). A cursor the model already absorbed from the user's own click equals `pushed`
/// or is re-pushed as a harmless no-op, so a sync never fights the user's native selection; a cursor the APP moved differs, so it lands.
pub fn cursorToPush(cursor: usize, rows: usize, pushed: ?usize) ?usize {
    if (cursor >= rows) return null;
    if (pushed == cursor) return null;
    return cursor;
}

/// `pushed` after the native table lost trailing rows: a selection on a deleted row is gone natively, so the next push must land.
pub fn pushedAfterRows(pushed: ?usize, rows: usize) ?usize {
    const p = pushed orelse return null;
    return if (p < rows) p else null;
}

/// LVN_ITEMCHANGED: the row the model cursor should move to, or null when the change is not a user's selecting a row (one of our own
/// pushes under `echo_active`, a change that is not a state change or does not set LVIS_SELECTED, or no item).
pub fn userTableRow(echo_active: bool, state_changed: bool, now_selected: bool, item: i32) ?usize {
    if (echo_active or !state_changed or !now_selected or item < 0) return null;
    return @intCast(item);
}

const testing = std.testing;

test "needsRefill: a bumped generation refills even with the same buffer, pointer and length" {
    const buf = [_][]const u8{ "a", "b" };
    const seen = Seen.of(1, &buf);
    try testing.expect(!needsRefill(seen, 1, &buf));
    try testing.expect(needsRefill(seen, 2, &buf)); // same slice, new contents (setItems(sameBuf))
}

test "needsRefill: a swapped slice or a different length refills without a generation bump" {
    const a = [_][]const u8{ "a", "b" };
    const b = [_][]const u8{ "x", "y" };
    const seen = Seen.of(1, &a);
    try testing.expect(needsRefill(seen, 1, &b)); // direct `items =` write
    try testing.expect(needsRefill(seen, 1, a[0..1]));
}

test "selectionToPush clamps into the rows and clears on empty" {
    try testing.expectEqual(@as(?usize, 1), selectionToPush(5, 2));
    try testing.expectEqual(@as(?usize, 0), selectionToPush(0, 3));
    try testing.expectEqual(@as(?usize, null), selectionToPush(0, 0));
}

test "selectionToPush clears for a null model selection instead of showing row 0" {
    try testing.expectEqual(@as(?usize, null), selectionToPush(null, 3));
    try testing.expectEqual(@as(?usize, null), selectionToPush(null, 0));
}

test "?usize round-trips the list boundary: a row is itself, none is -1 going out and null coming back" {
    try testing.expectEqual(@as(usize, 4), indexToWParam(4));
    try testing.expectEqual(@as(isize, -1), @as(isize, @bitCast(indexToWParam(null))));
    try testing.expectEqual(@as(?usize, 4), selectionFromReply(@as(isize, @bitCast(indexToWParam(4)))));
    try testing.expectEqual(@as(?usize, null), selectionFromReply(@as(isize, @bitCast(indexToWParam(null)))));
    try testing.expectEqual(@as(?usize, null), selectionFromReply(-2)); // any negative reply is "none", never a huge row
    try testing.expectEqual(@as(?usize, 0), selectionFromReply(0));
}

test "userSelection drops echoes and no-selection reports" {
    try testing.expectEqual(@as(?usize, 3), userSelection(false, 3));
    try testing.expectEqual(@as(?usize, null), userSelection(true, 3));
    try testing.expectEqual(@as(?usize, null), userSelection(false, -1));
}

test "comboNeedsResize only when the row count moves" {
    try testing.expect(!comboNeedsResize(3, 3));
    try testing.expect(comboNeedsResize(3, 9));
}

test "EchoGuard nests and balances" {
    var g = EchoGuard{};
    try testing.expect(!g.active());
    g.enter();
    g.enter();
    g.leave();
    try testing.expect(g.active());
    g.leave();
    try testing.expect(!g.active());
    g.leave(); // an unbalanced leave never wraps
    try testing.expect(!g.active());
}

test "cursorToPush pushes an app-moved cursor, never a repeat, never off the end" {
    try testing.expectEqual(@as(?usize, 3), cursorToPush(3, 5, 0)); // app moved the cursor
    try testing.expectEqual(@as(?usize, 0), cursorToPush(0, 5, null)); // nothing pushed yet
    try testing.expectEqual(@as(?usize, null), cursorToPush(3, 5, 3)); // already there (user click absorbed)
    try testing.expectEqual(@as(?usize, null), cursorToPush(5, 5, 0)); // names no row
    try testing.expectEqual(@as(?usize, null), cursorToPush(0, 0, null)); // no rows
}

test "pushedAfterRows forgets a selection whose row was deleted" {
    try testing.expectEqual(@as(?usize, 2), pushedAfterRows(2, 5));
    try testing.expectEqual(@as(?usize, null), pushedAfterRows(4, 4));
    try testing.expectEqual(@as(?usize, null), pushedAfterRows(null, 4));
    // after the delete, the same cursor (clamped model) is pushed again
    try testing.expectEqual(@as(?usize, 3), cursorToPush(3, 4, pushedAfterRows(4, 4)));
}

test "userTableRow: only a user's newly-selected row reaches the model" {
    try testing.expectEqual(@as(?usize, 2), userTableRow(false, true, true, 2));
    try testing.expectEqual(@as(?usize, null), userTableRow(true, true, true, 2)); // our LVM_SETITEMSTATE echo
    try testing.expectEqual(@as(?usize, null), userTableRow(false, false, true, 2));
    try testing.expectEqual(@as(?usize, null), userTableRow(false, true, false, 2)); // deselect of the old row
    try testing.expectEqual(@as(?usize, null), userTableRow(false, true, true, -1));
}

test "cursorToPush: a user's pick the app vetoes (cursor sent back) is pushed, because `pushed` records the native pick" {
    // The user selects row 5 natively; the notification records pushed = 5 before the model hears it.
    // The app's handler sends the cursor back to row 2: the native highlight must follow it.
    try testing.expectEqual(@as(?usize, 2), cursorToPush(2, 10, 5));
    // The app accepts the pick: nothing to push (no ENSUREVISIBLE/SELECTITEM churn after every click).
    try testing.expectEqual(@as(?usize, null), cursorToPush(5, 10, 5));
}
