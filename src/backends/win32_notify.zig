//! Which messages a child HWND sends to its PARENT that a pass-through container must hand up (01M8WBF7Z).
//!
//! A native child reports to its immediate parent: WM_COMMAND, WM_NOTIFY, WM_DRAWITEM, WM_HSCROLL / WM_VSCROLL (a trackbar or
//! scrollbar control), WM_CTLCOLOR*. The top-level window's WndProc answers them by control id / child HWND, but a child of a
//! `.scrollviewer` host (`PrismScrollHost`) reaches the HOST first, and a plain window drops them. The host forwards this family
//! to its parent (the top level, or an outer host which forwards again) and returns the LRESULT: TVN_ITEMEXPANDING's veto,
//! NM_CUSTOMDRAW's CDRF_* flags and WM_CTLCOLOR*'s brush all travel in it.
//!
//! The one ambiguity is WM_HSCROLL / WM_VSCROLL: the host's OWN frame scrollbar sends them with lParam == 0 (the host handles
//! those itself); a child control sends its HWND in lParam.
//!
//! No extern: `zig build test` runs this on any host, like win32_list.zig.

const std = @import("std");
const w32 = @import("win32_consts.zig");

/// True when `msg` (with `lparam`) is a child-to-parent notification a pass-through container must forward to its parent.
pub fn forwardsToParent(msg: u32, lparam: isize) bool {
    return switch (msg) {
        w32.WM_PARENTNOTIFY, w32.WM_COMMAND, w32.WM_NOTIFY, w32.WM_NOTIFYFORMAT, w32.WM_DRAWITEM, w32.WM_MEASUREITEM, w32.WM_DELETEITEM, w32.WM_COMPAREITEM, w32.WM_VKEYTOITEM, w32.WM_CHARTOITEM => true,
        w32.WM_CTLCOLORMSGBOX...w32.WM_CTLCOLORSTATIC => true,
        w32.WM_HSCROLL, w32.WM_VSCROLL => lparam != 0, // lParam == 0: the container's own frame scrollbar
        else => false,
    };
}

test "the child-to-parent family is forwarded" {
    for ([_]u32{ w32.WM_COMMAND, w32.WM_NOTIFY, w32.WM_DRAWITEM, w32.WM_MEASUREITEM, w32.WM_NOTIFYFORMAT, w32.WM_CTLCOLOREDIT, w32.WM_CTLCOLORBTN, w32.WM_CTLCOLORSTATIC, w32.WM_CTLCOLORLISTBOX, w32.WM_CTLCOLORSCROLLBAR }) |m|
        try std.testing.expect(forwardsToParent(m, 0x1234));
}

test "a descendant's mouse-press notice is handed up so the top level can light-dismiss (01M970B8HX item 4)" {
    try std.testing.expect(forwardsToParent(w32.WM_PARENTNOTIFY, 0x1234));
}

test "WM_HSCROLL / WM_VSCROLL forward only from a child control, never the container's own frame bar" {
    try std.testing.expect(forwardsToParent(w32.WM_HSCROLL, 0x40A2)); // a trackbar's HWND
    try std.testing.expect(forwardsToParent(w32.WM_VSCROLL, 0x40A2));
    try std.testing.expect(!forwardsToParent(w32.WM_HSCROLL, 0));
    try std.testing.expect(!forwardsToParent(w32.WM_VSCROLL, 0));
}

test "ordinary messages are not forwarded" {
    for ([_]u32{ 0x0001, 0x000F, 0x0020, 0x0100, 0x0200, 0x020A, 0x0131, 0x0139 }) |m|
        try std.testing.expect(!forwardsToParent(m, 0x1234));
}
