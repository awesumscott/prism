//! The HWND height a native combo box is given — its platform-free half (01M8SGNB3).
//!
//! A USER32/comctl32 combo's window height is the height of the selection field PLUS its dropped list
//! (Raymond Chen, "Why is the height of a combo box the height of the drop-down", 2006-03-10: "the size you
//! specify describes the size of the combo box including the drop-down list box"). The control keeps its
//! visible face at its own field height regardless and uses the remainder as the list extent. Handing it
//! prism's cell height therefore leaves a zero-pixel list on a pre-v6 control (no dropdown ever shows),
//! while a v6 control sizes its floating list itself and ignores the surplus. So the HWND is ALWAYS given
//! `field + list`, and prism's layout keeps treating the control as its measured cell height: only the
//! number handed to CreateWindowExW / MoveWindow changes, never `Control.rect`.
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_realize.zig.

const std = @import("std");

/// Rows of the dropped list shown before it scrolls (the list is WS_VSCROLL).
pub const max_visible_items: u32 = 8;

/// The window height (device pixels) to give a combo: its selection field, plus `min(count, max_visible_items)` list rows
/// (at least one, so an empty combo still has a valid extent), plus the list's top/bottom border.
/// `field_h` and `item_h` are the control's own CB_GETITEMHEIGHT(-1) / CB_GETITEMHEIGHT(0) answers, with
/// `field_h` already including the field's own frame; `border` is one edge's width (SM_CYEDGE).
pub fn windowHeight(field_h: u32, item_h: u32, count: usize, border: u32) u32 {
    const rows: u32 = @intCast(std.math.clamp(count, 1, max_visible_items));
    return field_h + item_h * rows + 2 * border;
}

/// The field height when the OS refused to answer (CB_ERR / zero): the layout cell height, which is
/// never smaller than the field the control draws.
pub fn fieldOrFallback(queried: isize, layout_h: u32) u32 {
    return if (queried > 0) @intCast(queried) else layout_h;
}

test "windowHeight is field plus visible rows plus borders" {
    try std.testing.expectEqual(@as(u32, 21 + 15 * 3 + 4), windowHeight(21, 15, 3, 2));
}

test "windowHeight caps the visible rows at max_visible_items" {
    try std.testing.expectEqual(windowHeight(21, 15, max_visible_items, 2), windowHeight(21, 15, 500, 2));
    try std.testing.expectEqual(21 + 15 * max_visible_items + 4, windowHeight(21, 15, 500, 2));
}

test "windowHeight gives an empty combo one row, never a zero-height list" {
    try std.testing.expectEqual(@as(u32, 21 + 15 + 4), windowHeight(21, 15, 0, 2));
}

test "windowHeight always exceeds the field alone, so a pre-v6 list is never zero pixels" {
    var n: usize = 0;
    while (n < 20) : (n += 1) try std.testing.expect(windowHeight(21, 15, n, 2) > 21 + 15);
}

test "fieldOrFallback uses the OS answer, else the cell height" {
    try std.testing.expectEqual(@as(u32, 22), fieldOrFallback(22, 30));
    try std.testing.expectEqual(@as(u32, 30), fieldOrFallback(-1, 30));
    try std.testing.expectEqual(@as(u32, 30), fieldOrFallback(0, 30));
}
