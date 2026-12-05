//! The win32 context request (`WM_CONTEXTMENU`), the platform-free half (01M8XMBKEP, arc 01M8XBS4N).
//!
//! One message carries the right button's release, Shift+F10 and the Menu key, sent to the window the gesture
//! happened in and bubbling to its parent through `DefWindowProc`; `wParam` is the HWND it began at and `lParam`
//! the SCREEN point, or (-1, -1) from the keyboard. This file decides what a message means: the origin from
//! `lParam`, which surface it is for, the row of a native ListView from a hit or the focused item, and the
//! anchor of a keyboard request. The calls that ask the OS (`LVM_SUBITEMHITTEST`, `LVM_GETITEMRECT`,
//! `ScreenToClient`) are `win32.zig`'s, with the constants and the one struct it hands the ListView declared here.
//!
//! Pure (no externs): `zig build test` runs it on any host, like `win32_keys.zig`. The constants are checked
//! against a real ListView by `build-win32-verify`.

const std = @import("std");

pub const WM_CONTEXTMENU: u32 = 0x007B;

const LVM_FIRST: u32 = 0x1000;
/// Which item and subitem is under a point (any column, unlike `LVM_HITTEST` and `NM_RCLICK`'s `iItem`).
pub const LVM_SUBITEMHITTEST: u32 = LVM_FIRST + 57;
/// The next item by flag from `wParam` (-1 = from the start): `LVNI_FOCUSED` is the focused item, -1 when none.
pub const LVM_GETNEXTITEM: u32 = LVM_FIRST + 12;
/// An item's rect in the ListView's client pixels: `wParam` the item, `lParam` a RECT whose `left` is the `LVIR_*` part.
pub const LVM_GETITEMRECT: u32 = LVM_FIRST + 14;
pub const LVNI_FOCUSED: u32 = 0x0001;
pub const LVIR_BOUNDS: i32 = 0;

/// `LVHITTESTINFO` (commctrl.h): `x`, `y` are its POINT, in the ListView's client pixels. `item` is -1 off every row.
pub const HitTestInfo = extern struct {
    x: i32,
    y: i32,
    flags: u32 = 0,
    item: i32 = -1,
    sub_item: i32 = 0,
    group: i32 = 0,
};

const TV_FIRST: u32 = 0x1100;
/// Which tree item is under a point (`TVHITTESTINFO`, in the tree's client pixels): `hItem` is null off every item.
pub const TVM_HITTEST: u32 = TV_FIRST + 17;
/// An item's rect in the tree's client pixels: `wParam` is `fTextOnly`, and the RECT buffer must hold the HTREEITEM in
/// its first bytes on the way in (the message reads the item from there).
pub const TVM_GETITEMRECT: u32 = TV_FIRST + 4;
/// The tree's selected item (`wParam` = `TVGN_CARET`), null when none.
pub const TVM_GETNEXTITEM: u32 = TV_FIRST + 10;
pub const TVGN_CARET: usize = 0x0009;

/// `TVHITTESTINFO` (commctrl.h): `x`, `y` its POINT in the tree's client pixels; `item` the HTREEITEM hit, or null.
pub const TreeHitTestInfo = extern struct {
    x: i32,
    y: i32,
    flags: u32 = 0,
    item: ?*anyopaque = null,
};

pub const Point = struct { x: i32, y: i32 };

/// Where a request began: the keyboard, or a point in screen pixels.
pub const Origin = union(enum) { keyboard, screen: Point };

/// `lParam` as an origin. (-1, -1) is the keyboard; otherwise each 16-bit half is a signed screen coordinate (a
/// monitor left of or above the primary one is negative), so (-1, 5) is a point.
pub fn originFromLParam(lparam: isize) Origin {
    const x: i16 = @truncate(lparam & 0xFFFF);
    const y: i16 = @truncate((lparam >> 16) & 0xFFFF);
    if (x == -1 and y == -1) return .keyboard;
    return .{ .screen = .{ .x = x, .y = y } };
}

/// A ListView hit item as a display row: -1 (no row under the point, or no focused item) is a null row.
pub fn rowFromItem(item: i32) ?usize {
    return if (item < 0) null else @intCast(item);
}

pub const Rect = struct { left: i32, top: i32, right: i32, bottom: i32 };

/// The anchor of a keyboard request on a ListView, in its client pixels: the bottom-left of the focused item's
/// rect (where a menu sits without covering it), or the control's origin when no item is focused.
pub fn keyboardAnchor(item_rect: ?Rect) Point {
    const r = item_rect orelse return .{ .x = 0, .y = 0 };
    return .{ .x = r.left, .y = r.bottom };
}

/// A client-pixel coordinate as the unsigned layout coordinate a request and an overlay push take: left of or
/// above the root clamps to 0, past `u16` saturates.
pub fn layoutCoord(v: i32) u16 {
    return @intCast(std.math.clamp(v, 0, std.math.maxInt(u16)));
}

/// What the message was aimed at, by its `wParam` HWND.
pub const Source = enum {
    /// A native ListView realized for a `TableView` (or its header).
    table,
    /// The top-level window's own client area.
    window,
    /// A native SysTreeView32 realized for a `TreeView`.
    tree,
    /// An owner-draw island.
    island,
    /// Anything else (an EDIT, a scroll host's own bars, a popup shell): the OS keeps its default.
    other,
};

pub const Plan = union(enum) {
    /// A table at a screen point: hit-test it, map the point to the top-level's client.
    table_at: Point,
    /// A table from the keyboard: the focused item and its bottom-left.
    table_focused,
    /// A tree at a screen point: hit-test it (`TVM_HITTEST`), map the point to the top-level's client.
    tree_at: Point,
    /// A tree from the keyboard: the selected item and its bottom-left.
    tree_focused,
    /// The window's router (`.window`) or the island's own (`.island`) at a screen point.
    surface_at: Point,
    /// A keyboard request through the key path (`routeLoopKey` with `KeySentinel.context`).
    surface_key,
    default,
};

pub fn plan(src: Source, origin: Origin) Plan {
    return switch (src) {
        .table => switch (origin) {
            .keyboard => .table_focused,
            .screen => |p| .{ .table_at = p },
        },
        .tree => switch (origin) {
            .keyboard => .tree_focused,
            .screen => |p| .{ .tree_at = p },
        },
        .window, .island => switch (origin) {
            .keyboard => .surface_key,
            .screen => |p| .{ .surface_at = p },
        },
        .other => .default,
    };
}

const testing = std.testing;

test "origin: -1,-1 is the keyboard and -1,5 is a point" {
    try testing.expectEqual(Origin.keyboard, originFromLParam(-1));
    const p = originFromLParam((5 << 16) | 0xFFFF).screen;
    try testing.expectEqual(@as(i32, -1), p.x);
    try testing.expectEqual(@as(i32, 5), p.y);
    const q = originFromLParam((0xFFFF << 16) | 7).screen; // (7, -1) is a point too
    try testing.expectEqual(@as(i32, 7), q.x);
    try testing.expectEqual(@as(i32, -1), q.y);
}

test "origin: a point on a monitor left of the primary decodes negative" {
    const lp: isize = (@as(isize, 300) << 16) | @as(isize, @as(u16, @bitCast(@as(i16, -1500))));
    const p = originFromLParam(lp).screen;
    try testing.expectEqual(@as(i32, -1500), p.x);
    try testing.expectEqual(@as(i32, 300), p.y);
    // A sign-extended 64-bit lParam (a negative y) reads the same.
    const q = originFromLParam((@as(isize, -200) << 16) | 40).screen;
    try testing.expectEqual(@as(i32, 40), q.x);
    try testing.expectEqual(@as(i32, -200), q.y);
}

test "row: a hit item of -1 is a null row" {
    try testing.expectEqual(@as(?usize, null), rowFromItem(-1));
    try testing.expectEqual(@as(?usize, 0), rowFromItem(0));
    try testing.expectEqual(@as(?usize, 7), rowFromItem(7));
}

test "anchor: bottom-left of the focused item's rect; no focused item anchors at the control's origin" {
    const a = keyboardAnchor(.{ .left = 3, .top = 40, .right = 200, .bottom = 58 });
    try testing.expectEqual(Point{ .x = 3, .y = 58 }, a);
    try testing.expectEqual(Point{ .x = 0, .y = 0 }, keyboardAnchor(null));
}

test "layoutCoord clamps negative to 0 and saturates" {
    try testing.expectEqual(@as(u16, 0), layoutCoord(-4));
    try testing.expectEqual(@as(u16, 9), layoutCoord(9));
    try testing.expectEqual(@as(u16, 65535), layoutCoord(1 << 20));
}

test "plan: a table asks for its row, a surface for its router, anything else keeps the OS default" {
    try testing.expectEqual(Plan.table_focused, plan(.table, .keyboard));
    try testing.expectEqual(Point{ .x = 4, .y = 5 }, plan(.table, .{ .screen = .{ .x = 4, .y = 5 } }).table_at);
    try testing.expectEqual(Plan.surface_key, plan(.window, .keyboard));
    try testing.expectEqual(Plan.surface_key, plan(.island, .keyboard));
    try testing.expectEqual(Point{ .x = 1, .y = 2 }, plan(.island, .{ .screen = .{ .x = 1, .y = 2 } }).surface_at);
    try testing.expectEqual(Plan.default, plan(.other, .keyboard));
    try testing.expectEqual(Plan.default, plan(.other, .{ .screen = .{ .x = 0, .y = 0 } }));
}

test "HitTestInfo is the 24-byte LVHITTESTINFO and the LVM_* values are commctrl.h's" {
    try testing.expectEqual(@as(usize, 24), @sizeOf(HitTestInfo));
    try testing.expectEqual(@as(usize, 12), @offsetOf(HitTestInfo, "item"));
    try testing.expectEqual(@as(u32, 0x1039), LVM_SUBITEMHITTEST);
    try testing.expectEqual(@as(u32, 0x100C), LVM_GETNEXTITEM);
    try testing.expectEqual(@as(u32, 0x100E), LVM_GETITEMRECT);
}

test "plan: a tree asks for its item the way a table asks for its row" {
    try testing.expectEqual(Plan.tree_focused, plan(.tree, .keyboard));
    try testing.expectEqual(Point{ .x = 4, .y = 5 }, plan(.tree, .{ .screen = .{ .x = 4, .y = 5 } }).tree_at);
}

test "TreeHitTestInfo is the 24-byte TVHITTESTINFO and the TVM_* values are commctrl.h's" {
    try testing.expectEqual(@as(usize, 24), @sizeOf(TreeHitTestInfo));
    try testing.expectEqual(@as(usize, 16), @offsetOf(TreeHitTestInfo, "item"));
    try testing.expectEqual(@as(u32, 0x1111), TVM_HITTEST);
    try testing.expectEqual(@as(u32, 0x1104), TVM_GETITEMRECT);
    try testing.expectEqual(@as(u32, 0x110A), TVM_GETNEXTITEM);
}
