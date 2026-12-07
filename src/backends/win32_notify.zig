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

pub const WM_CTLCOLORMSGBOX: u32 = 0x0132;
pub const WM_CTLCOLOREDIT: u32 = 0x0133;
pub const WM_CTLCOLORLISTBOX: u32 = 0x0134;
pub const WM_CTLCOLORBTN: u32 = 0x0135;
pub const WM_CTLCOLORDLG: u32 = 0x0136;
pub const WM_CTLCOLORSCROLLBAR: u32 = 0x0137;
pub const WM_CTLCOLORSTATIC: u32 = 0x0138;

const WM_DELETEITEM: u32 = 0x002D;
const WM_DRAWITEM: u32 = 0x002B;
const WM_MEASUREITEM: u32 = 0x002C;
const WM_VKEYTOITEM: u32 = 0x002E;
const WM_CHARTOITEM: u32 = 0x002F;
const WM_COMPAREITEM: u32 = 0x0039;
const WM_NOTIFY: u32 = 0x004E;
const WM_NOTIFYFORMAT: u32 = 0x0055;
const WM_COMMAND: u32 = 0x0111;
const WM_HSCROLL: u32 = 0x0114;
const WM_VSCROLL: u32 = 0x0115;
const WM_PARENTNOTIFY: u32 = 0x0210; // a mouse press on a descendant: the top level's light dismiss needs it (01M970B8HX item 4)

/// True when `msg` (with `lparam`) is a child-to-parent notification a pass-through container must forward to its parent.
pub fn forwardsToParent(msg: u32, lparam: isize) bool {
    return switch (msg) {
        WM_PARENTNOTIFY, WM_COMMAND, WM_NOTIFY, WM_NOTIFYFORMAT, WM_DRAWITEM, WM_MEASUREITEM, WM_DELETEITEM, WM_COMPAREITEM, WM_VKEYTOITEM, WM_CHARTOITEM => true,
        WM_CTLCOLORMSGBOX...WM_CTLCOLORSTATIC => true,
        WM_HSCROLL, WM_VSCROLL => lparam != 0, // lParam == 0: the container's own frame scrollbar
        else => false,
    };
}

test "the child-to-parent family is forwarded" {
    for ([_]u32{ WM_COMMAND, WM_NOTIFY, WM_DRAWITEM, WM_MEASUREITEM, WM_NOTIFYFORMAT, WM_CTLCOLOREDIT, WM_CTLCOLORBTN, WM_CTLCOLORSTATIC, WM_CTLCOLORLISTBOX, WM_CTLCOLORSCROLLBAR }) |m|
        try std.testing.expect(forwardsToParent(m, 0x1234));
}

test "a descendant's mouse-press notice is handed up so the top level can light-dismiss (01M970B8HX item 4)" {
    try std.testing.expect(forwardsToParent(WM_PARENTNOTIFY, 0x1234));
}

test "WM_HSCROLL / WM_VSCROLL forward only from a child control, never the container's own frame bar" {
    try std.testing.expect(forwardsToParent(WM_HSCROLL, 0x40A2)); // a trackbar's HWND
    try std.testing.expect(forwardsToParent(WM_VSCROLL, 0x40A2));
    try std.testing.expect(!forwardsToParent(WM_HSCROLL, 0));
    try std.testing.expect(!forwardsToParent(WM_VSCROLL, 0));
}

test "ordinary messages are not forwarded" {
    for ([_]u32{ 0x0001, 0x000F, 0x0020, 0x0100, 0x0200, 0x020A, 0x0131, 0x0139 }) |m|
        try std.testing.expect(!forwardsToParent(m, 0x1234));
}
