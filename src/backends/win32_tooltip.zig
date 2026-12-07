//! Win32 Tooltip helpers — platform-free `TTM_*`/`TOOLINFOW` pure logic for the win32 backend's Tooltip
//! mapping (tracker 01KXK2Q75). Extracted like `win32_theme.zig` so this runs under `zig build test` on
//! any host: `TOOLINFOW`'s ABI layout + the tool-info builder are pure data (no externs, no comctl32
//! calls, no `@compileError` guard needed) — `win32.zig` re-exports them and drives the real SendMessageW
//! calls (`showTooltip`/`hideTooltip`).
//!
//! ── Why TRACK mode, not hover-subclass mode (the scope-fence call this file makes) ────────────────────
//! The tracker's recorded BLOCKED-ON-DESIGN finding (2026-07-16 lane) is that a *hover-subclass* mapping
//! (`TTF_SUBCLASS`/`TTF_IDISHWND` on a target HWND, or a rect-tool fed via `TTM_RELAYEVENT`) needs the
//! *backend itself* to own continuous mouse tracking (`WM_MOUSEMOVE` + `TrackMouseEvent`) to decide when
//! to show/hide — and win32.zig has NONE of that (re-confirmed while landing this file: no
//! `WM_MOUSEMOVE`/`TrackMouseEvent`/overlay-HWND path anywhere in win32.zig; only `WM_LBUTTONDOWN` click
//! routing). Building that plumbing is the recorded PREREQUISITE design slice — explicitly out of scope
//! here ("other P3 gaps").
//!
//! But the common tooltip control exposes a SECOND, orthogonal mode: `TTF_TRACK` + `TTM_TRACKACTIVATE`/
//! `TTM_TRACKPOSITION` (MSDN "Tooltip Controls" §Tracking tooltips; commctrl.h). In this mode the APP
//! decides exactly when to show/hide/reposition the tip — NO mouse-move relay, NO subclassing, NO overlay
//! HWND system required at all. That is EXACTLY the shape the whole popup family uses (win32.zig's
//! "Popup-family native mapping" section): a surface opened and closed on a decision made elsewhere —
//! today, a `.tooltip` entry's presence in the tree's `OverlayLayer`, which the overlay reconcile
//! realizes onto this control (rendering-projections.md §3a item 2). And it is EXACTLY the trigger model
//! `tooltip.zig`'s own doc comment already assigns: "the TRIGGER... rides the host's pointerMove/
//! sem_state.hovered loop". TRACK mode is the mapping that fits the ALREADY-DOCUMENTED contract without
//! inventing new backend hover plumbing — so the reconcile's tooltip realization steps build on this file's
//! pure TRACK-mode `TOOLINFOW` builder, and the hover-SUBCLASS mode stays the recorded successor's job
//! once/if the prerequisite overlay-HWND design slice lands (`TTF_SUBCLASS`/`TTF_IDISHWND` constants are
//! transcribed below too, for that successor, but nothing here builds a subclass-mode tool).

const std = @import("std");

// ── Windows SDK constants (transcribed verbatim from commctrl.h; CHECKED against header text, not
// runtime-VERIFIED — no real-Windows run is possible from this host; the win32-verify probe (01KXK2Q7B's
// vehicle) is the follow-up if a "VERIFIED" upgrade is wanted, matching win32.zig's own CHECKED/VERIFIED
// convention documented at its ABI-guard tests). ─────────────────────────────────────────────────────────

/// `TOOLTIPS_CLASSW` (commctrl.h): `L"tooltips_class32"` — the common-control window class name for the
/// tooltip control itself (`CreateWindowExW`'s `lpClassName`).
pub const TOOLTIPS_CLASSW: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("tooltips_class32");

// TTS_* — tooltip control CREATE styles (commctrl.h).
pub const TTS_ALWAYSTIP: u32 = 0x01; // show even when the owner window is inactive
pub const TTS_NOPREFIX: u32 = 0x02; // don't strip '&' mnemonics from the tip text
pub const TTS_NOANIMATE: u32 = 0x10;
pub const TTS_NOFADE: u32 = 0x20;

// TTF_* — `TOOLINFO.uFlags` (commctrl.h).
pub const TTF_IDISHWND: u32 = 0x0001; // uId is an HWND (the whole tool window IS the tool) — hover-subclass mode
pub const TTF_SUBCLASS: u32 = 0x0010; // the tooltip subclasses the tool window to catch WM_MOUSEMOVE itself —
// hover-subclass mode; recorded for the successor, unused by this file's TRACK-mode builder.
pub const TTF_TRACK: u32 = 0x0020; // a TRACKING tool: shown/hidden/positioned via TTM_TRACKACTIVATE/
// TTM_TRACKPOSITION, never by the control's own mouse tracking — the mode `trackToolInfo` builds.
pub const TTF_ABSOLUTE: u32 = 0x0080; // with TTF_TRACK: use the TTM_TRACKPOSITION point EXACTLY (no
// cursor-avoidance adjustment) — set unconditionally by `trackToolInfo`.

// TTM_* — tooltip control messages (commctrl.h; `WM_USER` = 0x0400).
const WM_USER: u32 = 0x0400;
pub const TTM_ACTIVATE: u32 = WM_USER + 1; // 0x0401 — wParam: BOOL, enable/disable the WHOLE control
pub const TTM_TRACKACTIVATE: u32 = WM_USER + 17; // 0x0411 — wParam: BOOL show/hide, lParam: *TOOLINFOW
pub const TTM_TRACKPOSITION: u32 = WM_USER + 18; // 0x0412 — lParam: MAKELONG(x, y), SCREEN coords
pub const TTM_SETMAXTIPWIDTH: u32 = WM_USER + 24; // 0x0418 — lParam: i32 max width in px (-1 = no wrap)
pub const TTM_GETBUBBLESIZE: u32 = WM_USER + 30; // 0x041E — lParam: *TOOLINFOW; returns MAKELONG(width, height) of the tip's bubble
pub const TTM_ADDTOOLW: u32 = WM_USER + 50; // 0x0432 — lParam: *TOOLINFOW
pub const TTM_DELTOOLW: u32 = WM_USER + 51; // 0x0433 — lParam: *TOOLINFOW (matching hwnd/uId)
pub const TTM_UPDATETIPTEXTW: u32 = WM_USER + 57; // 0x0439 — lParam: *TOOLINFOW (text + matching id/hwnd)

/// `RECT` (winuser.h), duplicated here (not imported from win32.zig, which `@compileError`s off-Windows)
/// so this module stays platform-free. Only present because `TOOLINFOW.rect` needs the field; TRACK-mode
/// tools ignore it (position comes from `TTM_TRACKPOSITION`), so `trackToolInfo` always zeroes it.
pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

/// `TOOLINFOW` (commctrl.h `tagTOOLINFOW`). Field order + widths transcribed verbatim; the x64 layout is
/// comptime-asserted below against the documented 72-byte size (44 on x86 — this backend only ever
/// cross-builds `x86_64-windows-gnu`, so only the x64 number is pinned).
pub const TOOLINFOW = extern struct {
    cbSize: u32,
    uFlags: u32,
    hwnd: ?*anyopaque,
    uId: usize,
    rect: RECT,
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
/// `TTM_UPDATETIPTEXTW` calls for one shown tip) + `text` (must outlive the tip's visible lifetime — the
/// control does not copy it). `rect` is always zeroed (TRACK mode ignores it; position comes from
/// `TTM_TRACKPOSITION`, not this struct).
pub fn trackToolInfo(hwndOwner: ?*anyopaque, uId: usize, text: [*:0]const u16) TOOLINFOW {
    return .{
        .cbSize = @sizeOf(TOOLINFOW),
        .uFlags = TTF_TRACK | TTF_ABSOLUTE,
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
    try testing.expectEqual(TTF_TRACK | TTF_ABSOLUTE, ti.uFlags);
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
    try testing.expectEqual(@as(u32, 0x0401), TTM_ACTIVATE);
    try testing.expectEqual(@as(u32, 0x0411), TTM_TRACKACTIVATE);
    try testing.expectEqual(@as(u32, 0x0412), TTM_TRACKPOSITION);
    try testing.expectEqual(@as(u32, 0x0418), TTM_SETMAXTIPWIDTH);
    try testing.expectEqual(@as(u32, 0x0432), TTM_ADDTOOLW);
    try testing.expectEqual(@as(u32, 0x0433), TTM_DELTOOLW);
    try testing.expectEqual(@as(u32, 0x0439), TTM_UPDATETIPTEXTW);
}
