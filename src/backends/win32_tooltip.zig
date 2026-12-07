//! Win32 Tooltip helpers — platform-free `TTM_*`/`TOOLINFOW` pure logic for the win32 backend's Tooltip
//! mapping (tracker 01KXK2Q75). Extracted like `win32_theme.zig` so this runs under `zig build test` on
//! any host: `TOOLINFOW`'s ABI layout + the tool-info builder are pure data (no externs, no comctl32
//! calls, no `@compileError` guard needed) — `win32.zig` re-exports them and drives the real SendMessageW
//! calls (`showTooltip`/`hideTooltip`).
//!
//! ── Why TRACK mode, not hover-subclass mode ───────────────────────────────────────────────────────────
//! The hover-subclass mode (`TTF_SUBCLASS`/`TTF_IDISHWND`, or a rect-tool fed via `TTM_RELAYEVENT`) lets
//! the tooltip control decide for itself when to show: it watches the tool window's mouse moves. This
//! backend decides elsewhere: it does track the mouse (`WM_MOUSEMOVE` + `TrackMouseEvent`, routed
//! through the pointer router), and a Tooltip's trigger rides the model's `sem_state.hovered` loop
//! (`tooltip.zig`), which puts a `.tooltip` entry in the tree's `OverlayLayer`.
//!
//! The common tooltip control's other mode, `TTF_TRACK` + `TTM_TRACKACTIVATE`/`TTM_TRACKPOSITION`
//! (MSDN "Tooltip Controls" §Tracking tooltips; commctrl.h), lets the APP decide exactly when to
//! show/hide/reposition, with no mouse relay and no subclassing. That is the shape the whole popup family
//! uses (win32.zig's "Popup-family native mapping" section): a surface opened and closed on a decision made
//! elsewhere, which the overlay reconcile realizes onto this control (rendering-projections.md §3a item 2).
//! So the reconcile's tooltip realization builds on this file's pure TRACK-mode `TOOLINFOW` builder, and no
//! subclass-mode tool is built anywhere.

const std = @import("std");
const w32 = @import("win32_consts.zig");

// ── Windows SDK constants (transcribed verbatim from commctrl.h; CHECKED against header text, not
// runtime-VERIFIED — no real-Windows run is possible from this host; the win32-verify probe (01KXK2Q7B's
// vehicle) is the follow-up if a "VERIFIED" upgrade is wanted, matching win32.zig's own CHECKED/VERIFIED
// convention documented at its ABI-guard tests). ─────────────────────────────────────────────────────────

/// `TOOLTIPS_CLASSW` (commctrl.h): `L"tooltips_class32"` — the common-control window class name for the
/// tooltip control itself (`CreateWindowExW`'s `lpClassName`).
pub const TOOLTIPS_CLASSW: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("tooltips_class32");

// The TTS_* styles, TTF_* flags and TTM_* messages are in win32_consts.zig.

/// `TOOLINFOW` (commctrl.h `tagTOOLINFOW`). Field order + widths transcribed verbatim; the x64 layout is
/// comptime-asserted below against the documented 72-byte size (44 on x86 — this backend only ever
/// cross-builds `x86_64-windows-gnu`, so only the x64 number is pinned).
pub const TOOLINFOW = extern struct {
    cbSize: u32,
    uFlags: u32,
    hwnd: ?*anyopaque,
    uId: usize,
    rect: w32.RECT,
    hinst: ?*anyopaque,
    lpszText: ?[*:0]const u16,
    lParam: isize,
    lpReserved: ?*anyopaque,
};

comptime {
    // MSDN documents sizeof(TOOLINFO) = 72 on x64 (44 on x86). Pin the x64 number — win32.zig's own
    // EXHAUSTIVENESS-GUARD convention: catch a layout drift at COMPILE time, not on real Windows.
    if (@sizeOf(usize) == 8 and @sizeOf(TOOLINFOW) != 72) {
        @compileError("TOOLINFOW x64 layout drifted from the documented 72-byte size");
    }
}

/// Build a TRACK-mode `TOOLINFOW` for `hwndOwner` (the tool's nominal owner window — TTM_* messages
/// still target the TOOLTIP CONTROL's own HWND, not this one; `hwnd` here just identifies which window a
/// notification like `TTN_GETDISPINFO` would report against) + a caller-STABLE `uId` (the tool's identity
/// — must be the SAME value across `TTM_ADDTOOLW`/`TTM_TRACKACTIVATE`/`TTM_TRACKPOSITION`/
/// `TTM_UPDATETIPTEXTW` calls for one shown tip) + `text` (the control copies it on `TTM_ADDTOOLW` and
/// `TTM_UPDATETIPTEXTW`, so it only has to live across that call). `rect` is always zeroed (TRACK mode ignores it; position comes from
/// `TTM_TRACKPOSITION`, not this struct).
pub fn trackToolInfo(hwndOwner: ?*anyopaque, uId: usize, text: [*:0]const u16) TOOLINFOW {
    return .{
        .cbSize = @sizeOf(TOOLINFOW),
        .uFlags = w32.TTF_TRACK | w32.TTF_ABSOLUTE,
        .hwnd = hwndOwner,
        .uId = uId,
        .rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
        .hinst = null,
        .lpszText = text,
        .lParam = 0,
        .lpReserved = null,
    };
}

// ── tests (host-side, pure logic only — no comctl32 calls) ──────────────────────────────────────────
const testing = std.testing;

test "TOOLINFOW: x64 layout is exactly the documented 72 bytes" {
    try testing.expectEqual(@as(usize, 72), @sizeOf(TOOLINFOW));
}

test "TOOLINFOW: field byte offsets match commctrl.h tagTOOLINFOW field order" {
    try testing.expectEqual(@as(usize, 0), @offsetOf(TOOLINFOW, "cbSize"));
    try testing.expectEqual(@as(usize, 4), @offsetOf(TOOLINFOW, "uFlags"));
    try testing.expectEqual(@as(usize, 8), @offsetOf(TOOLINFOW, "hwnd"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(TOOLINFOW, "uId"));
    try testing.expectEqual(@as(usize, 24), @offsetOf(TOOLINFOW, "rect"));
    try testing.expectEqual(@as(usize, 40), @offsetOf(TOOLINFOW, "hinst"));
    try testing.expectEqual(@as(usize, 48), @offsetOf(TOOLINFOW, "lpszText"));
    try testing.expectEqual(@as(usize, 56), @offsetOf(TOOLINFOW, "lParam"));
    try testing.expectEqual(@as(usize, 64), @offsetOf(TOOLINFOW, "lpReserved"));
}

test "trackToolInfo: cbSize is sizeof(TOOLINFOW), uFlags is TTF_TRACK|TTF_ABSOLUTE, rect is zeroed" {
    const text = std.unicode.utf8ToUtf16LeStringLiteral("hi");
    const ti = trackToolInfo(null, 1, text);
    try testing.expectEqual(@as(u32, @sizeOf(TOOLINFOW)), ti.cbSize);
    try testing.expectEqual(w32.TTF_TRACK | w32.TTF_ABSOLUTE, ti.uFlags);
    try testing.expectEqual(@as(i32, 0), ti.rect.left);
    try testing.expectEqual(@as(i32, 0), ti.rect.top);
    try testing.expectEqual(@as(i32, 0), ti.rect.right);
    try testing.expectEqual(@as(i32, 0), ti.rect.bottom);
    try testing.expectEqual(@as(isize, 0), ti.lParam);
    try testing.expectEqual(@as(?*anyopaque, null), ti.lpReserved);
    try testing.expectEqual(@as(?*anyopaque, null), ti.hinst);
}

test "trackToolInfo: carries the caller's hwndOwner, uId, and text pointer through unchanged" {
    var dummy: u8 = 0;
    const hwnd: ?*anyopaque = &dummy;
    const text = std.unicode.utf8ToUtf16LeStringLiteral("Save the file");
    const ti = trackToolInfo(hwnd, 42, text);
    try testing.expectEqual(hwnd, ti.hwnd);
    try testing.expectEqual(@as(usize, 42), ti.uId);
    try testing.expectEqual(@as(?[*:0]const u16, text), ti.lpszText);
}

test "trackToolInfo: identical hwndOwner/uId across two calls (add-time vs. update-time parity)" {
    // The tooltip realization step re-derives a fresh TOOLINFOW per call (add, update-text, activate); TTM_*
    // matches tools by (hwnd, uId), so two builds for the SAME logical tool must agree on both, even
    // though the text (and thus lpszText) differs between an initial ADDTOOL and a later UPDATETIPTEXT.
    var dummy: u8 = 0;
    const hwnd: ?*anyopaque = &dummy;
    const first = trackToolInfo(hwnd, 1, std.unicode.utf8ToUtf16LeStringLiteral(""));
    const second = trackToolInfo(hwnd, 1, std.unicode.utf8ToUtf16LeStringLiteral("Save the file"));
    try testing.expectEqual(first.hwnd, second.hwnd);
    try testing.expectEqual(first.uId, second.uId);
    try testing.expectEqual(first.cbSize, second.cbSize);
    try testing.expectEqual(first.uFlags, second.uFlags);
}

// TTM_* message id sanity — the well-known ones a reader can cross-check by hand against WM_USER+n.
test "TTM_* message ids: WM_USER + the documented offsets (commctrl.h)" {
    try testing.expectEqual(@as(u32, 0x0411), w32.TTM_TRACKACTIVATE);
    try testing.expectEqual(@as(u32, 0x0412), w32.TTM_TRACKPOSITION);
    try testing.expectEqual(@as(u32, 0x0432), w32.TTM_ADDTOOLW);
    try testing.expectEqual(@as(u32, 0x0439), w32.TTM_UPDATETIPTEXTW);
}
