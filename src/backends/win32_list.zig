//! Native list-bearing controls (LISTBOX, COMBOBOX) — the platform-free half (01M8SSJT9). Their strings live in the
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
pub fn selectionToPush(selected: ?usize, n: usize) isize {
    const s = selected orelse return -1;
    return if (n == 0) -1 else @intCast(@min(s, n - 1));
}

/// WM_COMMAND LBN_SELCHANGE/LBN_DBLCLK and CBN_SELCHANGE: the index the model should take, or null when the
/// notification is one of our own pushes (`echo_active`) or the control reports no selection (`native_sel` < 0).
/// Today LB_/CB_SETCURSEL and the *_RESETCONTENT messages raise no notification, but the guard keeps a refill from
/// ever reading as a user's act (a double-click on a stale row is what made this task matter).
pub fn userSelection(echo_active: bool, native_sel: isize) ?usize {
    if (echo_active or native_sel < 0) return null;
    return @intCast(native_sel);
}

/// A combo's HWND height depends on its row count (win32_combo.windowHeight), so a refill that changes the count
/// needs a re-size; an unchanged count does not.
pub fn comboNeedsResize(old_len: usize, new_len: usize) bool {
    return old_len != new_len;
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
    try testing.expectEqual(@as(isize, 1), selectionToPush(5, 2));
    try testing.expectEqual(@as(isize, 0), selectionToPush(0, 3));
    try testing.expectEqual(@as(isize, -1), selectionToPush(0, 0));
}

test "selectionToPush clears for a null model selection instead of showing row 0" {
    try testing.expectEqual(@as(isize, -1), selectionToPush(null, 3));
    try testing.expectEqual(@as(isize, -1), selectionToPush(null, 0));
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
