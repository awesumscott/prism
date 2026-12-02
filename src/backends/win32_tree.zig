//! Native TreeView decisions — the platform-free half (01M8SVY7H). The model projects only the VISIBLE rows to a
//! SysTreeView32 (a collapsed branch arrives as `cChildren = 1` with nothing under it), so three things the OS
//! would otherwise own must be decided from the model: what a native expand/collapse notification means, which
//! items a rebuilt forest opens, and which selection notifications are our own pushes echoing back.
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_combo.zig.

const std = @import("std");

/// NMTREEVIEW.action values (commctrl.h). Flags ride above the low two bits (`TVE_COLLAPSERESET` 0x8000, `TVE_EXPANDPARTIAL` 0x4000);
/// the low two bits decide.
pub const TVE_COLLAPSE: u32 = 0x0001;
pub const TVE_EXPAND: u32 = 0x0002;
pub const TVE_TOGGLE: u32 = 0x0003;

/// Counts the notifications our own pushes (TVM_DELETEITEM, TVM_EXPAND, TVM_SELECTITEM) provoke. Those arrive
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

/// A row index from an item's stored `lParam`, or null when it is not a row of the `n` projected rows.
pub fn rowFromParam(lparam: isize, n: usize) ?usize {
    if (lparam < 0) return null;
    const r: usize = @intCast(lparam);
    return if (r < n) r else null;
}

pub const Expanding = union(enum) {
    /// Not ours (an echo of our own push, or an unusable row): let the OS carry on.
    allow,
    /// A user expand/collapse: hand it to the model, and veto the OS's own change. The model re-projects, and the
    /// next sync rebuilds the forest with the branch open (or shut) and its children present.
    route: struct { row: usize, expand: bool },
};

/// TVN_ITEMEXPANDING: what to do with it. `currently_expanded` is the model's state for `lparam`'s row (it
/// resolves TVE_TOGGLE).
pub fn decideExpanding(echo_active: bool, action: u32, lparam: isize, rows: usize, currently_expanded: bool) Expanding {
    if (echo_active) return .allow;
    const row = rowFromParam(lparam, rows) orelse return .allow;
    const expand = switch (action & 0x0003) {
        TVE_EXPAND => true,
        TVE_COLLAPSE => false,
        TVE_TOGGLE => !currently_expanded,
        else => return .allow,
    };
    return .{ .route = .{ .row = row, .expand = expand } };
}

/// TVN_SELCHANGED: the row the model cursor should move to, or null when the change is not a user's — one of our
/// own pushes (`echo_active`), or a selection that names no item (`has_item` false: deleting the selected item
/// reports a null new item, which must not read as row 0 and jump the app's selection to the first root).
pub fn userSelection(echo_active: bool, has_item: bool, lparam: isize, rows: usize) ?usize {
    if (echo_active or !has_item) return null;
    return rowFromParam(lparam, rows);
}

/// Whether the projected row `i` is an OPEN branch. The projection lists children only under an expanded node,
/// so a branch is open exactly when the next row is deeper. `nodes` is any slice of `{depth, has_children}`.
pub fn isOpen(nodes: anytype, i: usize) bool {
    if (i >= nodes.len or !nodes[i].has_children) return false;
    return i + 1 < nodes.len and nodes[i + 1].depth > nodes[i].depth;
}

/// The row to select after a rebuild: the model cursor, when it names a row.
pub fn selectionAfterRebuild(cursor: usize, rows: usize) ?usize {
    return if (cursor < rows) cursor else null;
}

/// The row to push to a native tree/table on a same-shape sync (01M8SF097): the model cursor, when it names a row AND differs
/// from what was last pushed (`pushed`, -1 for none). A cursor the model already absorbed from the user's own click equals `pushed`
/// or is re-pushed as a harmless no-op, so a sync never fights the user's native selection; a cursor the APP moved differs, so it lands.
pub fn cursorToPush(cursor: usize, rows: usize, pushed: isize) ?usize {
    if (cursor >= rows) return null;
    if (pushed >= 0 and @as(usize, @intCast(pushed)) == cursor) return null;
    return cursor;
}

/// `pushed` after the native table lost trailing rows: a selection on a deleted row is gone natively, so the next push must land.
pub fn pushedAfterRows(pushed: isize, rows: usize) isize {
    if (pushed < 0) return -1;
    return if (@as(usize, @intCast(pushed)) < rows) pushed else -1;
}

/// LVN_ITEMCHANGED: the row the model cursor should move to, or null when the change is not a user's selecting a row (one of our own
/// pushes under `echo_active`, a change that is not a state change or does not set LVIS_SELECTED, or no item).
pub fn userTableRow(echo_active: bool, state_changed: bool, now_selected: bool, item: i32) ?usize {
    if (echo_active or !state_changed or !now_selected or item < 0) return null;
    return @intCast(item);
}

const T = struct { depth: u16, has_children: bool };

test "decideExpanding routes a user expand to the model and vetoes the OS change" {
    const d = decideExpanding(false, TVE_EXPAND, 3, 10, false);
    try std.testing.expectEqual(@as(usize, 3), d.route.row);
    try std.testing.expect(d.route.expand);
}

test "decideExpanding: collapse, collapse-reset and toggle resolve against the model state" {
    try std.testing.expect(!decideExpanding(false, TVE_COLLAPSE, 0, 4, true).route.expand);
    try std.testing.expect(!decideExpanding(false, 0x8000 | TVE_COLLAPSE, 0, 4, true).route.expand);
    try std.testing.expect(decideExpanding(false, 0x4000 | TVE_EXPAND, 0, 4, false).route.expand); // TVE_EXPANDPARTIAL
    try std.testing.expect(decideExpanding(false, TVE_TOGGLE, 0, 4, false).route.expand);
    try std.testing.expect(!decideExpanding(false, TVE_TOGGLE, 0, 4, true).route.expand);
}

test "decideExpanding lets our own pushes and unusable rows through untouched" {
    try std.testing.expect(decideExpanding(true, TVE_EXPAND, 1, 4, false) == .allow);
    try std.testing.expect(decideExpanding(false, TVE_EXPAND, -1, 4, false) == .allow);
    try std.testing.expect(decideExpanding(false, TVE_EXPAND, 4, 4, false) == .allow);
    try std.testing.expect(decideExpanding(false, 0, 1, 4, false) == .allow);
}

test "userSelection suppresses echoes and the null-item selection a delete reports" {
    try std.testing.expectEqual(@as(?usize, 2), userSelection(false, true, 2, 5));
    try std.testing.expectEqual(@as(?usize, null), userSelection(true, true, 2, 5)); // our TVM_SELECTITEM
    try std.testing.expectEqual(@as(?usize, null), userSelection(false, false, 0, 5)); // delete: lParam 0, no item
    try std.testing.expectEqual(@as(?usize, null), userSelection(false, true, 9, 5)); // stale row
}

test "EchoGuard nests and balances" {
    var g = EchoGuard{};
    try std.testing.expect(!g.active());
    g.enter();
    g.enter();
    g.leave();
    try std.testing.expect(g.active());
    g.leave();
    try std.testing.expect(!g.active());
    g.leave(); // an unbalanced leave never wraps
    try std.testing.expect(!g.active());
}

test "isOpen: a branch is open exactly when its children are projected under it" {
    const nodes = [_]T{
        .{ .depth = 0, .has_children = true }, // open: next is deeper
        .{ .depth = 1, .has_children = true }, // collapsed: next is shallower
        .{ .depth = 0, .has_children = true }, // collapsed, followed by a sibling root
        .{ .depth = 0, .has_children = false }, // leaf
        .{ .depth = 0, .has_children = true }, // collapsed, last row
    };
    try std.testing.expect(isOpen(&nodes, 0));
    try std.testing.expect(!isOpen(&nodes, 1));
    try std.testing.expect(!isOpen(&nodes, 2));
    try std.testing.expect(!isOpen(&nodes, 3));
    try std.testing.expect(!isOpen(&nodes, 4));
    try std.testing.expect(!isOpen(&nodes, 99));
}

test "selectionAfterRebuild pushes the model cursor when it names a row" {
    try std.testing.expectEqual(@as(?usize, 2), selectionAfterRebuild(2, 5));
    try std.testing.expectEqual(@as(?usize, null), selectionAfterRebuild(5, 5));
    try std.testing.expectEqual(@as(?usize, null), selectionAfterRebuild(0, 0));
}

test "cursorToPush pushes an app-moved cursor, never a repeat, never off the end" {
    try std.testing.expectEqual(@as(?usize, 3), cursorToPush(3, 5, 0)); // app moved the cursor
    try std.testing.expectEqual(@as(?usize, 0), cursorToPush(0, 5, -1)); // nothing pushed yet
    try std.testing.expectEqual(@as(?usize, null), cursorToPush(3, 5, 3)); // already there (user click absorbed)
    try std.testing.expectEqual(@as(?usize, null), cursorToPush(5, 5, 0)); // names no row
    try std.testing.expectEqual(@as(?usize, null), cursorToPush(0, 0, -1)); // no rows
}

test "pushedAfterRows forgets a selection whose row was deleted" {
    try std.testing.expectEqual(@as(isize, 2), pushedAfterRows(2, 5));
    try std.testing.expectEqual(@as(isize, -1), pushedAfterRows(4, 4));
    try std.testing.expectEqual(@as(isize, -1), pushedAfterRows(-1, 4));
    // after the delete, the same cursor (clamped model) is pushed again
    try std.testing.expectEqual(@as(?usize, 3), cursorToPush(3, 4, pushedAfterRows(4, 4)));
}

test "userTableRow: only a user's newly-selected row reaches the model" {
    try std.testing.expectEqual(@as(?usize, 2), userTableRow(false, true, true, 2));
    try std.testing.expectEqual(@as(?usize, null), userTableRow(true, true, true, 2)); // our LVM_SETITEMSTATE echo
    try std.testing.expectEqual(@as(?usize, null), userTableRow(false, false, true, 2));
    try std.testing.expectEqual(@as(?usize, null), userTableRow(false, true, false, 2)); // deselect of the old row
    try std.testing.expectEqual(@as(?usize, null), userTableRow(false, true, true, -1));
}

test "cursorToPush: a user's pick the app vetoes (cursor sent back) is pushed, because `pushed` records the native pick" {
    // The user selects row 5 natively; the notification records pushed = 5 before the model hears it.
    // The app's handler sends the cursor back to row 2: the native highlight must follow it.
    try std.testing.expectEqual(@as(?usize, 2), cursorToPush(2, 10, 5));
    // The app accepts the pick: nothing to push (no ENSUREVISIBLE/SELECTITEM churn after every click).
    try std.testing.expectEqual(@as(?usize, null), cursorToPush(5, 10, 5));
}
