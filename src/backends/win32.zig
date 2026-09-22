//! Win32 native-widget backend (the `prism_win32` module). The native projection's idea: the same
//! `Control` tree drives real USER32 widgets (an HWND per node) instead of a cell `Surface`. It owns a
//! captioned overlapped window (the OS draws the title bar — caption, system menu, min/max/close, resize
//! frame), maps each leaf control to its native class, and pumps messages until the window closes. Beyond
//! the static projection it wires the controls' INTERACTION back to the reactive tree: a button/checkbox/
//! radio activation drives the bound control by verb; a combo's CBN_SELCHANGE drives the ComboBox; a
//! trackbar's WM_HSCROLL drives the Slider; a tab strip's TCN_SELCHANGE swaps the live page (re-realizing
//! its subtree); a menu's mnemonics build an accelerator table so Alt-<letter> fires a command; a status
//! bar re-divides its panes on resize. Raw `user32`/`kernel32`/`gdi32`/`comctl32` externs (like
//! `term_windows.zig`), so it doesn't depend on `std.os.windows` churn. Windows-only.

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");
// Platform-free theme helpers (extracted so their tests run on the host under `zig build test`).
const win32_theme = @import("win32_theme.zig");
// Platform-free Tooltip TTM_*/TOOLINFOW helpers (same extraction reason — see its module doc for the
// TRACK-mode scope-fence rationale, tracker 01KXK2Q75).
const win32_tooltip = @import("win32_tooltip.zig");
// The native projection's coordinate spaces (host px / island px / island cells) and the click and
// owner-draw island layout math, typed per space (same extraction reason).
const coords = @import("win32_coords.zig");
const activation = @import("win32_activation.zig"); // what caps a control presents on user activation
// The overlay reconcile's DECISION half — realization by kind, cascade-child subsumption by lineage,
// which surfaces activate (rendering-projections.md §3a). Platform-free, so its assertions run on any
// host under `zig build test`; this file owns the USER32 calls it decides on.
const overlay_plan = @import("win32_overlay.zig");

comptime {
    if (builtin.os.tag != .windows) @compileError("prism_win32 is Windows-only (build it for a -windows target)");
}

// ── Win32 types (opaque handles + the int aliases; raw, to avoid std.os.windows churn) ──────────────
const BOOL = i32;
const UINT = u32;
const DWORD = u32;
const ATOM = u16;
const HWND = ?*anyopaque;
const HINSTANCE = ?*anyopaque;
const HICON = ?*anyopaque;
const HCURSOR = ?*anyopaque;
const HBRUSH = ?*anyopaque;
const HMENU = ?*anyopaque;
const HACCEL = ?*anyopaque;
const WPARAM = usize;
const LPARAM = isize;
const LRESULT = isize;
const LPCWSTR = ?[*:0]const u16;

const POINT = extern struct { x: i32, y: i32 };
const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const SIZE = extern struct { cx: i32, cy: i32 };
const HDC = ?*anyopaque;
const HFONT = ?*anyopaque;
const HGDIOBJ = ?*anyopaque;
const UINT_PTR = usize; // SetTimer's nIDEvent + its return id are UINT_PTR
// TEXTMETRICW (filled by GetTextMetricsW). We only consult tmHeight for the line height, but the WHOLE
// struct must be laid out correctly so the OS writes the right bytes. Fields are LONG (i32) until the
// trailing run (tmFirstChar..tmCharSet are WCHAR/BYTE). Transcribed from wingdi.h. VERIFIED (2026-07-16,
// real Windows via WSL interop, tracker 01KXK2Q7B): field order matches wingdi.h tagTEXTMETRICW exactly;
// real `GetTextMetricsW` populates a sane `tmHeight` — see "TEXTMETRICW: real GetTextMetricsW…" below.
const TEXTMETRICW = extern struct {
    tmHeight: i32,
    tmAscent: i32,
    tmDescent: i32,
    tmInternalLeading: i32,
    tmExternalLeading: i32,
    tmAveCharWidth: i32,
    tmMaxCharWidth: i32,
    tmWeight: i32,
    tmOverhang: i32,
    tmDigitizedAspectX: i32,
    tmDigitizedAspectY: i32,
    tmFirstChar: u16,
    tmLastChar: u16,
    tmDefaultChar: u16,
    tmBreakChar: u16,
    tmItalic: u8,
    tmUnderlined: u8,
    tmStruckOut: u8,
    tmPitchAndFamily: u8,
    tmCharSet: u8,
};
const MSG = extern struct {
    hwnd: HWND,
    message: UINT,
    wParam: WPARAM,
    lParam: LPARAM,
    time: DWORD,
    pt: POINT,
    lPrivate: DWORD = 0,
};
const WNDPROC = *const fn (HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
const WNDCLASSEXW = extern struct {
    cbSize: UINT,
    style: UINT = 0,
    lpfnWndProc: WNDPROC,
    cbClsExtra: i32 = 0,
    cbWndExtra: i32 = 0,
    hInstance: HINSTANCE,
    hIcon: HICON = null,
    hCursor: HCURSOR = null,
    hbrBackground: HBRUSH = null,
    lpszMenuName: LPCWSTR = null,
    lpszClassName: [*:0]const u16,
    hIconSm: HICON = null,
};

extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) HINSTANCE;
extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) ATOM;
extern "user32" fn CreateWindowExW(DWORD, LPCWSTR, LPCWSTR, DWORD, i32, i32, i32, i32, HWND, HMENU, HINSTANCE, ?*anyopaque) callconv(.winapi) HWND;
extern "user32" fn DefWindowProcW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn ShowWindow(HWND, i32) callconv(.winapi) BOOL;
extern "user32" fn UpdateWindow(HWND) callconv(.winapi) BOOL;
extern "user32" fn RedrawWindow(HWND, ?*const RECT, ?*anyopaque, UINT) callconv(.winapi) BOOL;
extern "user32" fn GetMessageW(*MSG, HWND, UINT, UINT) callconv(.winapi) i32;
extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) BOOL;
extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn LoadCursorW(HINSTANCE, LPCWSTR) callconv(.winapi) HCURSOR;
extern "user32" fn SetWindowTextW(HWND, [*:0]const u16) callconv(.winapi) BOOL;
extern "user32" fn GetWindowTextW(HWND, [*]u16, i32) callconv(.winapi) i32;
extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) BOOL;
extern "user32" fn GetWindowRect(HWND, *RECT) callconv(.winapi) BOOL;
extern "user32" fn SendMessageW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn MoveWindow(HWND, i32, i32, i32, i32, BOOL) callconv(.winapi) BOOL;
extern "user32" fn SetWindowPos(HWND, HWND, i32, i32, i32, i32, UINT) callconv(.winapi) BOOL;
extern "user32" fn SetWindowLongPtrW(HWND, i32, isize) callconv(.winapi) isize;
extern "user32" fn GetWindowLongPtrW(HWND, i32) callconv(.winapi) isize;
extern "gdi32" fn GetStockObject(i32) callconv(.winapi) ?*anyopaque;
extern "user32" fn GetDC(HWND) callconv(.winapi) HDC;
extern "user32" fn ReleaseDC(HWND, HDC) callconv(.winapi) i32;
extern "gdi32" fn SelectObject(HDC, HGDIOBJ) callconv(.winapi) HGDIOBJ;
extern "gdi32" fn GetTextExtentPoint32W(HDC, [*]const u16, i32, *SIZE) callconv(.winapi) BOOL;
extern "gdi32" fn GetTextMetricsW(HDC, *TEXTMETRICW) callconv(.winapi) BOOL;
extern "user32" fn SetTimer(HWND, UINT_PTR, UINT, ?*anyopaque) callconv(.winapi) UINT_PTR;
extern "user32" fn KillTimer(HWND, UINT_PTR) callconv(.winapi) BOOL;
extern "user32" fn GetSysColor(i32) callconv(.winapi) DWORD; // reads a COLOR_* system color as 0x00BBGGRR
// MessageBoxW — the OS modal: title + text + a MB_* style (button set | icon), returns an ID* result code.
extern "user32" fn MessageBoxW(HWND, LPCWSTR, LPCWSTR, UINT) callconv(.winapi) i32;
// HMENU bar/popup builders (winuser.h): build a tree, then SetMenu attaches the bar to the window.
extern "user32" fn CreateMenu() callconv(.winapi) HMENU;
extern "user32" fn CreatePopupMenu() callconv(.winapi) HMENU;
extern "user32" fn AppendMenuW(HMENU, UINT, UINT_PTR, LPCWSTR) callconv(.winapi) BOOL;
extern "user32" fn SetMenu(HWND, HMENU) callconv(.winapi) BOOL;
extern "user32" fn DestroyMenu(HMENU) callconv(.winapi) BOOL;
extern "user32" fn DestroyWindow(HWND) callconv(.winapi) BOOL;
// TrackPopupMenuEx (winuser.h): pops a context/cascade menu at (x, y) SCREEN coords, `hwnd` is the
// "owner" that receives its WM_COMMAND (or, with TPM_RETURNCMD, the call blocks and returns the chosen
// command id directly — no WM_COMMAND routing needed for a one-shot popup). `lptpm` (extra exclusion
// rect) is unused here (null). GUESS-LIST item (unverified on real Windows).
extern "user32" fn TrackPopupMenuEx(HMENU, UINT, i32, i32, HWND, ?*anyopaque) callconv(.winapi) BOOL;
// EndMenu (winuser.h): ends the OS menu's own modal loop from OUTSIDE it — the native realization of a
// MODEL-originated close while a `TrackPopupMenuEx` is up (rendering-projections.md §3a item 4: "A model
// close ends the surface (`EndMenu` for an open OS menu)"). GUESS-LIST item (unverified on real Windows).
extern "user32" fn EndMenu() callconv(.winapi) BOOL;
// PostMessageW (winuser.h): QUEUES a message rather than calling the window procedure inline. §3a item 5
// ("modal entry is posted, never nested") rides this: the reconcile marks an entry projected and posts
// itself, so `TrackPopupMenuEx`'s own message loop is entered from the TOP of the pump — never inside the
// handler, timer tick or C callback whose mutation asked for it.
extern "user32" fn PostMessageW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) BOOL;
// ClientToScreen (winuser.h): converts a client-coordinate POINT (in place) to screen coordinates —
// used to anchor a TrackPopupMenu / an owned popup shell window at a control's already-arranged rect.
extern "user32" fn ClientToScreen(HWND, *POINT) callconv(.winapi) BOOL;
// Accelerator table: build from an ACCEL[] (key + command-id pairs), TranslateAccelerator in the message
// loop maps a matched Alt-key to a WM_COMMAND on the window, DestroyAcceleratorTable on teardown.
extern "user32" fn CreateAcceleratorTableW([*]ACCEL, i32) callconv(.winapi) HACCEL;
extern "user32" fn TranslateAcceleratorW(HWND, HACCEL, *MSG) callconv(.winapi) i32;
extern "user32" fn DestroyAcceleratorTable(HACCEL) callconv(.winapi) BOOL;
// Owner-draw paint plumbing: BeginPaint/EndPaint bracket a WM_PAINT; SetDIBitsToDevice blits our cell-
// rasterized DIB into the child's client DC; InvalidateRect re-queues a paint on resize; FillRect clears
// the background. (winuser.h / wingdi.h.)
extern "user32" fn BeginPaint(HWND, *PAINTSTRUCT) callconv(.winapi) HDC;
extern "user32" fn EndPaint(HWND, *const PAINTSTRUCT) callconv(.winapi) BOOL;
extern "user32" fn InvalidateRect(HWND, ?*const RECT, BOOL) callconv(.winapi) BOOL;
extern "user32" fn FillRect(HDC, *const RECT, HBRUSH) callconv(.winapi) i32;
extern "gdi32" fn SetDIBitsToDevice(HDC, i32, i32, DWORD, DWORD, i32, i32, UINT, UINT, ?*const anyopaque, *const BITMAPINFO, UINT) callconv(.winapi) i32;

const WS_OVERLAPPEDWINDOW: DWORD = 0x00CF0000; // caption + sysmenu + thickframe + min/max box
const WS_CHILD: DWORD = 0x40000000;
const WS_VISIBLE: DWORD = 0x10000000;
const WS_POPUP: DWORD = 0x80000000; // an OWNED top-level surface (Popup/CompletionPopup's shared shell)
const WS_CLIPCHILDREN: DWORD = 0x02000000; // parent doesn't paint under child rects → far less flicker
const WS_HSCROLL: DWORD = 0x00100000; // the window's OWN frame horizontal scrollbar (winuser.h)
// WM_SETREDRAW + RedrawWindow: batch a multi-HWND rebuild so the window paints ONCE (no intermediate
// flicker), then force a full child repaint (RDW_ALLCHILDREN) so freshly-created children — notably a
// COMBOBOX, which otherwise may not paint until interacted with — show immediately.
const WM_SETREDRAW: UINT = 0x000B;
const RDW_INVALIDATE: UINT = 0x0001;
const RDW_ERASE: UINT = 0x0004;
const RDW_ALLCHILDREN: UINT = 0x0080;
const RDW_UPDATENOW: UINT = 0x0100;
const RDW_FRAME: UINT = 0x0400;
const SS_LEFT: DWORD = 0x0000;
const BS_PUSHBUTTON: DWORD = 0x0000;
const BS_AUTOCHECKBOX: DWORD = 0x0003;
const WS_BORDER: DWORD = 0x00800000;
const ES_LEFT: DWORD = 0x0000;
const ES_AUTOHSCROLL: DWORD = 0x0080;
// ── EDIT styles for `.textarea` (TextArea's multi-line mapping — winuser.h). ─────────────────────────
const ES_MULTILINE: DWORD = 0x0004; // a multi-line edit (Enter inserts a newline instead of the default action)
const ES_AUTOVSCROLL: DWORD = 0x0040; // auto-scroll vertically past the visible bottom as the caret advances
const ES_WANTRETURN: DWORD = 0x1000; // Enter inserts a newline into the control (instead of a dialog default-button)
const EM_SETSEL: UINT = 0x00B1; // EDIT: set the selection/caret (wParam=start, lParam=end; huge = clamp to end)
const EM_SCROLL: UINT = 0x00B5; // EDIT: scroll vertically without moving the caret (wParam = SB_PAGEUP/SB_PAGEDOWN — the log-paging verb)
const EM_SCROLLCARET: UINT = 0x00B7; // EDIT: scroll the caret into view (the follow-tail pin)
const EM_SETREADONLY: UINT = 0x00CF; // EDIT: set/clear ES_READONLY at runtime (the log stance)
// The `.textarea` sync push scratch: a chat-log TextArea is thousands of bytes CRLF-joined, far past
// the 512-unit stack idiom every other text push uses. Module-level is safe — sync runs only on the
// UI/message-loop thread.
var textarea_wide_buf: [16384]u16 = undefined;
const PBM_SETRANGE32: UINT = 0x0406; // commctrl: set the progress range as two i32s (wParam=low, lParam=high)
const PBM_SETPOS: UINT = 0x0402; // commctrl: set the progress position (wParam=pos)
const PROGRESS_RANGE: i32 = 1000; // we map value 0.0–1.0 onto 0–1000 for smooth fill
const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
const SW_SHOW: i32 = 5;
const SW_HIDE: i32 = 0; // ShowWindow: hide the window (winuser.h SW_HIDE = 0)
const WM_DESTROY: UINT = 0x0002;
const WM_SIZE: UINT = 0x0005;
const WM_DPICHANGED: UINT = 0x02E0; // (winuser.h) PMv2: this window's DPI changed; lParam = the OS's suggested new window RECT*
const WM_COMMAND: UINT = 0x0111;
const WM_SETFONT: UINT = 0x0030;
const WM_TIMER: UINT = 0x0113;
const WM_NOTIFY: UINT = 0x004E; // a common-control notification (NMHDR-carrying; tab strip TCN_*, etc.)
const WM_HSCROLL: UINT = 0x0114; // a horizontal scroll/trackbar event (the slider's thumb moved)
const BM_SETCHECK: UINT = 0x00F1;
const WM_PAINT: UINT = 0x000F; // (winuser.h WM_PAINT = 15) — paint the invalid region (owner-draw children)
const WM_ERASEBKGND: UINT = 0x0014; // (winuser.h = 20) — erase the bg; we own-paint, so we swallow it
const WM_INITMENUPOPUP: UINT = 0x0117; // (winuser.h = 279) — a popup menu is about to be displayed
const WM_MENUSELECT: UINT = 0x011F; // (winuser.h = 287) — the menu cursor moved onto an item: LOWORD(wParam)
// is the item's command id, or its POSITION when HIWORD(wParam) carries MF_POPUP; lParam is the containing
// HMENU. The OS owns a tracked menu's highlight (§3a item 2), so this is where the reconcile folds it back
// into `ContextMenu.highlight` — or the semantic face shows a stale cursor (§3a item 7).
const SW_SHOWNA: i32 = 8; // ShowWindow: show WITHOUT activating — a non-activating overlay surface (§3a item 3)
const WM_MOUSEACTIVATE: UINT = 0x0021; // asked before a click activates a window; MA_NOACTIVATE refuses
const MA_NOACTIVATE: LRESULT = 3; // "don't activate, and do deliver the click"
const WS_EX_NOACTIVATE: DWORD = 0x08000000; // the window never takes foreground activation (winuser.h)
// Our own posted message (§3a item 5): "open the overlay entry marked projected". WM_APP is the base of
// the range reserved for an application's PRIVATE messages, so this can never collide with a control's
// WM_USER+n.
const WM_APP: UINT = 0x8000;
const WM_PRISM_OPEN_OS_MENU: UINT = WM_APP + 1;

// ── Popup-family (ContextMenu / Popup / CompletionPopup) messages + flags (winuser.h) — transcribed
// verbatim from wine's include/winuser.h + winuser.rh. ─────────────────────────────────────────────────
const WM_ACTIVATE: UINT = 0x0006; // an owned popup shell losing/gaining activation (dismiss-on-focus-loss)
const WA_INACTIVE: u16 = 0; // WM_ACTIVATE LOWORD(wParam): the window is being deactivated
const WA_ACTIVE: u16 = 1; // WM_ACTIVATE LOWORD(wParam): activated by other than a mouse click (unused, kept for completeness)
const WM_KEYDOWN: UINT = 0x0100; // (== WM_KEYFIRST) — a plain LISTBOX fires no notification for Enter, so
// the message loop intercepts this directly for a completion popup's accept-on-Enter (see `pumpUntilClosed`).
const WM_CHAR: UINT = 0x0102; // translated character input (post-TranslateMessage) — routed to the focus ring
const VK_RETURN: usize = 0x0D;
const VK_ESCAPE: usize = 0x1B;
const VK_PRIOR: usize = 0x21; // PgUp
const VK_NEXT: usize = 0x22; // PgDn
// Arrow VKs (winuser.h): they generate no WM_CHAR, so the focus-ring routing maps them from WM_KEYDOWN
// to the same neutral `enix_term.Key` codes the terminal backend's VT decoder yields.
const VK_LEFT: usize = 0x25;
const VK_UP: usize = 0x26;
const VK_RIGHT: usize = 0x27;
const VK_DOWN: usize = 0x28;
const WS_EX_TOOLWINDOW: DWORD = 0x00000080; // no taskbar entry / no Alt-Tab slot — a transient flyout shell
// TrackPopupMenu(Ex) flags (winuser.h "Flags for TrackPopupMenu"): alignment bits are 0 (left/top-align is
// the zero default) so only the non-zero bits we actually pass are named.
const TPM_RIGHTBUTTON: UINT = 0x0002; // track right-clicks too (a context menu is usually invoked by one)
const TPM_RETURNCMD: UINT = 0x0100; // block and return the chosen command id instead of posting WM_COMMAND
const MF_GRAYED: UINT = 0x00000001; // AppendMenuW/EnableMenuItem: shown but disabled (cap-denied entries)

// ── MessageBoxW MB_* flags (winuser.h): a button-set flag OR'd with an icon flag; the return is an ID*. ─
const MB_OK: UINT = 0x00000000;
const MB_OKCANCEL: UINT = 0x00000001;
const MB_YESNOCANCEL: UINT = 0x00000003;
const MB_YESNO: UINT = 0x00000004;
const MB_ICONERROR: UINT = 0x00000010; // = MB_ICONHAND / MB_ICONSTOP
const MB_ICONQUESTION: UINT = 0x00000020;
const MB_ICONWARNING: UINT = 0x00000030; // = MB_ICONEXCLAMATION
const MB_ICONINFORMATION: UINT = 0x00000040; // = MB_ICONASTERISK
// The IDOK/… return codes MessageBoxW yields (winuser.h).
const IDOK: i32 = 1;
const IDCANCEL: i32 = 2;
const IDYES: i32 = 6;
const IDNO: i32 = 7;

// ── BUTTON styles for the new BUTTON-family kinds (winuser.h). ───────────────────────────────────────
const BS_AUTORADIOBUTTON: DWORD = 0x0009; // a self-managing radio button (mutual exclusion within a group)
const BS_GROUPBOX: DWORD = 0x0007; // a captioned frame (the title comes from the window text)
const WS_GROUP: DWORD = 0x00020000; // starts a new control group — bounds an auto-radio mutual-exclusion run

// ── COMBOBOX styles + messages (winuser.h). ──────────────────────────────────────────────────────────
const CBS_DROPDOWNLIST: DWORD = 0x0003; // a non-editable dropdown (pick from the list, no free text)
const WS_VSCROLL: DWORD = 0x00200000; // vertical scrollbar (the combo's dropdown list scrolls)
const CB_ADDSTRING: UINT = 0x0143; // append an item; returns its index
const CB_SETCURSEL: UINT = 0x014E; // select item wParam (−1 clears selection)
const CB_GETCURSEL: UINT = 0x0147; // returns the selected index (CB_ERR = -1 if none)
const CBN_SELCHANGE: u16 = 1; // WM_COMMAND HIWORD notify: the combo's selection changed (user-driven)
const CBN_DROPDOWN: u16 = 7; // WM_COMMAND HIWORD notify: the combo's list is about to drop down
// (No combo tall-window workaround needed: the comctl32-v6 manifest makes the dropdown a separate FLOATING
// window, so the combo HWND stays its arranged cell height and the list sizes itself / scrolls.)
// SetWindowPos: raise a combo to the top of the sibling z-order when it drops down, so the (non-v6) dropdown
// list paints OVER later-created siblings (a GroupBox below it) instead of behind them. HWND_TOP = (HWND)0.
const HWND_TOP: HWND = null; // (HWND)0 — top of the z-order (HWND is already nullable: ?*anyopaque)
const SWP_NOSIZE: UINT = 0x0001;
const SWP_NOMOVE: UINT = 0x0002;
const SWP_NOACTIVATE: UINT = 0x0010;
const SWP_NOZORDER: UINT = 0x0004;

// ── LISTBOX styles + messages (winuser.h). ───────────────────────────────────────────────────────────
const LBS_NOTIFY: DWORD = 0x0001; // send WM_COMMAND on selection change / double-click
const LB_ADDSTRING: UINT = 0x0180; // append an item; returns its index
const LB_RESETCONTENT: UINT = 0x0184; // remove all items (CompletionPopup shell: repopulate on re-show)
const LB_SETCURSEL: UINT = 0x0186; // select item wParam (−1 clears)
const LB_GETCURSEL: UINT = 0x0188; // returns the selected index (LB_ERR = -1 if none)
const LBN_SELCHANGE: u16 = 1; // WM_COMMAND HIWORD notify: the listbox's selection changed (user-driven)
const LBN_DBLCLK: u16 = 2; // WM_COMMAND HIWORD notify: the user double-clicked a row (confirm path)
const CB_ERR: isize = -1; // CB_GETCURSEL / LB_GETCURSEL "no selection" sentinel (== LB_ERR)

// ── TRACKBAR (slider) class messages (commctrl.h). ───────────────────────────────────────────────────
const TBM_SETPOS: UINT = 0x0405; // set the thumb position (wParam = redraw bool, lParam = pos)
const TBM_SETRANGE: UINT = 0x0406; // set min/max (wParam = redraw, lParam = MAKELONG(min, max))
const TBM_GETPOS: UINT = 0x0400; // WM_USER+0 — returns the thumb's current position (after a WM_HSCROLL)
// TBS_NOTICKS: a COMPACT trackbar — channel + thumb only, no tick-mark gutter. Without it the default
// trackbar reserves a tick row below the channel, so at one text-row height the channel + thumb squash to
// a sliver (a few side pixels + a 1px thumb). The slider gets one line-height slot, so compact is correct.
const TBS_NOTICKS: DWORD = 0x0010;
const TRACKBAR_MAX: i32 = 1000; // we map the normalized value 0.0–1.0 onto 0–1000 like the progress bar

// ── SCROLLBAR window class styles + messages (winuser.h). ────────────────────────────────────────
// The "SCROLLBAR" class is a standard USER32 standalone scrollbar (distinct from the window-frame
// scrollbars enabled by WS_HSCROLL/WS_VSCROLL). SBS_HORZ/SBS_VERT select the axis; the range +
// page size are set/read via SetScrollInfo/GetScrollInfo with a SCROLLINFO struct.
const SBS_HORZ: DWORD = 0x0000; // horizontal standalone scrollbar (winuser.h)
const SBS_VERT: DWORD = 0x0001; // vertical standalone scrollbar (winuser.h)
// Scroll codes carried in WM_HSCROLL/WM_VSCROLL LOWORD(wParam) for a scrollbar control (NOT the
// same as a trackbar, which sends only SB_THUMBPOSITION via WM_HSCROLL):
const SB_LINEUP: u16 = 0; // one line/step toward the minimum (winuser.h)
const SB_LINEDOWN: u16 = 1; // one line/step toward the maximum (winuser.h)
const SB_PAGEUP: u16 = 2; // one page toward the minimum (winuser.h SB_PAGEUP)
const SB_PAGEDOWN: u16 = 3; // one page toward the maximum (winuser.h SB_PAGEDOWN)
const SB_THUMBPOSITION: u16 = 4; // thumb released at the HIWORD position (absolute, winuser.h)
const SB_THUMBTRACK: u16 = 5; // thumb is being dragged; HIWORD = current track position (winuser.h)
const SB_TOP: u16 = 6; // scroll to minimum (keyboard Home, winuser.h)
const SB_BOTTOM: u16 = 7; // scroll to maximum (keyboard End, winuser.h)
const SB_ENDSCROLL: u16 = 8; // scroll complete (thumb released; winuser.h)
// SIF_* flags for the SCROLLINFO.fMask field (winuser.h):
const SIF_RANGE: UINT = 0x0001; // nMin and nMax are valid
const SIF_PAGE: UINT = 0x0002; // nPage is valid
const SIF_POS: UINT = 0x0004; // nPos is valid
const SIF_TRACKPOS: UINT = 0x0010; // nTrackPos is valid (read-only; set by OS during thumb drag)
const SIF_ALL: UINT = SIF_RANGE | SIF_PAGE | SIF_POS; // set all three at once
// The scrollbar's fixed integer range: we map value∈[0,1] onto 0–SCROLLBAR_MAX and derive
// nPage = round(thumb_ratio * SCROLLBAR_MAX) so the thumb is proportionally sized.
const SCROLLBAR_MAX: i32 = 1000;
// The nMin/nMax we pass: 0 and SCROLLBAR_MAX. The OS sizes the thumb as nPage/(nMax−nMin+1), so
// the effective travel is [0, SCROLLBAR_MAX − nPage]; we adjust nPos to stay in that range.
const WM_VSCROLL: UINT = 0x0115; // vertical scroll — a vertical scrollbar thumb moved (winuser.h)
// SetScrollInfo: set the scrollbar's range/page/position from a SCROLLINFO. Returns the final pos.
// fRedraw (last arg) = 1 → repaint the control immediately.
// GetScrollInfo: read the scrollbar's current state into a SCROLLINFO. Returns nonzero on success.
const SCROLLINFO = extern struct {
    cbSize: UINT = @sizeOf(SCROLLINFO),
    fMask: UINT = 0, // which fields to set/get (SIF_*)
    nMin: i32 = 0,
    nMax: i32 = 0,
    nPage: UINT = 0,
    nPos: i32 = 0,
    nTrackPos: i32 = 0, // read-only; set by the OS during a SB_THUMBTRACK drag
};
extern "user32" fn SetScrollInfo(HWND, i32, *const SCROLLINFO, BOOL) callconv(.winapi) i32;
extern "user32" fn GetScrollInfo(HWND, i32, *SCROLLINFO) callconv(.winapi) BOOL;
extern "user32" fn GetParent(HWND) callconv(.winapi) HWND;
const SB_CTL: i32 = 2; // the nBar arg to SetScrollInfo/GetScrollInfo for a standalone scrollbar control
const SB_HORZ: i32 = 0; // the nBar arg for a WINDOW'S OWN frame horizontal scrollbar (WS_HSCROLL; winuser.h)
const SB_VERT: i32 = 1; // the nBar arg for a WINDOW'S OWN frame vertical scrollbar (WS_VSCROLL; winuser.h)
const cls_scrollbar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SCROLLBAR");

// ── TAB control messages + TCITEMW (commctrl.h). ─────────────────────────────────────────────────────
const TCM_FIRST: UINT = 0x1300;
const TCM_INSERTITEMW: UINT = TCM_FIRST + 62; // 0x133E — insert a tab with a TCITEMW (the W form)
const TCM_GETCURSEL: UINT = TCM_FIRST + 11; // 0x130B — returns the selected tab index (-1 if none)
const TCM_SETCURSEL: UINT = TCM_FIRST + 12; // 0x130C — select tab wParam (returns the previous index)
const TCIF_TEXT: UINT = 0x0001; // the TCITEMW.pszText field is valid
// TCN_* notifications arrive via WM_NOTIFY (NMHDR.code). They're defined as a high unsigned base:
// TCN_FIRST = (0U - 550) = 0xFFFFFDDA, and TCN_SELCHANGE = TCN_FIRST - 1 = 0xFFFFFDD9 (commctrl.h).
const TCN_FIRST: UINT = 0xFFFFFDDA; // (0U - 550) — the tab-control notification base
const TCN_SELCHANGE: UINT = 0xFFFFFDD9; // TCN_FIRST - 1 — the selected tab changed (user clicked a tab)
// NMHDR — the header every WM_NOTIFY's lParam points at (commctrl.h): the sending control + its id + the
// notification code. We read `code` to recognise TCN_SELCHANGE and `idFrom` to find which control sent it.
const NMHDR = extern struct {
    hwndFrom: HWND,
    idFrom: UINT_PTR,
    code: UINT,
};
// TCITEMW — the tab item descriptor (commctrl.h). We only set TCIF_TEXT/pszText; the rest must still be
// laid out correctly so TCM_INSERTITEMW reads the right offsets. VERIFIED (2026-07-16, real Windows via
// WSL interop, tracker 01KXK2Q7B): a real SysTabControl32 accepts two TCM_INSERTITEMW calls using this
// layout and TCM_GETITEMCOUNT reflects both — see "TCITEMW: real TCM_INSERTITEMW…" below.
const TCITEMW = extern struct {
    mask: UINT = 0,
    dwState: DWORD = 0,
    dwStateMask: DWORD = 0,
    pszText: ?[*:0]u16 = null,
    cchTextMax: i32 = 0,
    iImage: i32 = -1,
    lParam: LPARAM = 0,
};

// ── STATUSBAR (msctls_statusbar32) styles + messages (commctrl.h). ───────────────────────────────────
const SBARS_SIZEGRIP: DWORD = 0x0100; // a sizing grip at the bottom-right (matches an overlapped window)
const CCS_BOTTOM: DWORD = 0x00000003; // auto-dock to the parent's bottom edge (the status-bar default)
const SB_SETPARTS: UINT = 0x0404; // WM_USER+4 — set the part boundaries: wParam = nParts, lParam = *i32[nParts]
const SB_SETTEXTW: UINT = 0x040B; // WM_USER+11 — set part text: wParam = part index (| draw flags), lParam = LPCWSTR
const STATUS_MAX_PARTS = 8; // we cap a bar's panes (a status bar rarely has more); extra panes are dropped

// ── TREEVIEW (SysTreeView32) styles, messages + structs (commctrl.h). ────────────────────────────────
const TVS_HASBUTTONS: DWORD = 0x0001; // [+]/[-] expand buttons
const TVS_HASLINES: DWORD = 0x0002; // connecting lines between items
const TVS_LINESATROOT: DWORD = 0x0004; // lines/buttons at the root level too
const TV_FIRST: UINT = 0x1100;
const TVM_INSERTITEMW: UINT = TV_FIRST + 50; // 0x1132 — insert a node from a TVINSERTSTRUCTW
const TVIF_TEXT: UINT = 0x0001; // the item's pszText is valid
const TVIF_CHILDREN: UINT = 0x0040; // the item's cChildren is valid (shows the +/- button for a branch)
// The TVI_* sentinels are `(HTREEITEM)(ULONG_PTR)-0xNNNN` (commctrl.h) — NEGATIVE offsets that SIGN-EXTEND
// to the high pointer range, so on x64 they're 0xFFFFFFFFFFFF_0000/_0002, NOT the low-32-bit 0xFFFF0000.
// (Truncating to 0xFFFF0000 makes COMCTL32 mistake the root sentinel for a real HTREEITEM and dereference
// 0xFFFF0000 → segfault. The 2's-complement form below is correct on both 32- and 64-bit.)
const TVI_ROOT: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(@as(isize, -0x10000)))); // insert at the tree root
const TVI_LAST: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(@as(isize, -0x0FFFE)))); // append after the parent's last child
const HTREEITEM = ?*anyopaque;
// TVITEMW — a tree item (commctrl.h). We set TVIF_TEXT|TVIF_CHILDREN; the rest must lay out correctly so
// the OS reads the right offsets. Transcribed from MinGW commctrl.h tagTVITEMW; field order confirmed
// identical to the header. VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): a
// real SysTreeView32 accepts TVM_INSERTITEMW with the TVI_ROOT/TVI_LAST sentinels below, TVM_GETCOUNT
// reflects the inserts, and TVM_SELECTITEM + the real TVN_SELCHANGEDW payload round-trips `lParam` —
// see "TVITEMW/TVINSERTSTRUCTW + TVN_SELCHANGEDW…" below.
const TVITEMW = extern struct {
    mask: UINT = 0,
    hItem: HTREEITEM = null,
    state: UINT = 0,
    stateMask: UINT = 0,
    pszText: ?[*:0]u16 = null,
    cchTextMax: i32 = 0,
    iImage: i32 = 0,
    iSelectedImage: i32 = 0,
    cChildren: i32 = 0,
    lParam: LPARAM = 0,
};
// TVINSERTSTRUCTW — where + what to insert (commctrl.h). The `_WIN32_IE >= 0x0400` layout makes `item` an
// anonymous union of {TVITEMEXW, TVITEMW}; TVITEMEXW is TVITEMW + a trailing `int iIntegral`, so the union's
// size/offset is governed by the larger TVITEMEXW. We embed a TVITEMW then pad the union tail with the extra
// `iIntegral` int so the struct size matches the header (we only ever write the TVITEMW prefix).
// CHECKED (2026-07-16, tracker 01KXK2Q7B): the ACTUAL modern header (any-windows-any/commctrl.h, an
// `_WIN32_IE >= 0x0600` build) adds three MORE trailing fields to TVITEMEXW (`uStateEx`, `hwnd`,
// `iExpandedImage`) beyond `iIntegral`, making the real union larger than this struct assumes. Judged
// SAFE regardless: TVITEMEXW carries no `cbSize` version sentinel, so the ONLY way these Win32 struct-
// evolution APIs stay backward-compatible is by never reading a field whose mask bit isn't set — this
// is documented, load-bearing Win32 behavior (unlike REBARBANDINFOW below, which DOES use `cbSize` and
// so is versioned differently). We only ever set TVIF_TEXT|TVIF_CHILDREN|TVIF_LPARAM, so the OS never
// touches the missing tail. VERIFIED functionally (not just reasoned) by a real TVM_INSERTITEMW round
// trip — see "TVITEMW/TVINSERTSTRUCTW + TVN_SELCHANGEDW…" below.
const TVINSERTSTRUCTW = extern struct {
    hParent: HTREEITEM = null,
    hInsertAfter: HTREEITEM = null,
    item: TVITEMW = .{},
    iIntegral: i32 = 0, // the TVITEMEXW union-tail field (keeps the struct the header's size)
};
const TREE_MAX_DEPTH = 32; // the parent HTREEITEM stack depth for rebuilding the forest (deep enough)

// ── LISTVIEW (SysListView32, report mode) styles, messages + structs (commctrl.h). ───────────────────
const LVS_REPORT: DWORD = 0x0001; // report (details) view — columns + rows
const LVS_SINGLESEL: DWORD = 0x0004; // single-row selection
const LVS_SHOWSELALWAYS: DWORD = 0x0008; // keep the selection visible when focus leaves
const LVM_FIRST: UINT = 0x1000;
const LVM_INSERTCOLUMNW: UINT = LVM_FIRST + 97; // 0x1061 — insert a column from an LVCOLUMNW
const LVM_INSERTITEMW: UINT = LVM_FIRST + 77; // 0x104D — insert a row (subitem 0) from an LVITEMW
const LVM_SETITEMTEXTW: UINT = LVM_FIRST + 116; // 0x1074 — set a row's subitem text (columns 1..n)
const LVCF_FMT: UINT = 0x0001;
const LVCF_WIDTH: UINT = 0x0002;
const LVCF_TEXT: UINT = 0x0004;
const LVCF_SUBITEM: UINT = 0x0008;
const LVIF_TEXT: UINT = 0x0001;
const LV_COL_PX_PER_UNIT: i32 = 8; // a column's neutral cell-width → device px at the REFERENCE dpi; scale with `scaleRefPx`
// LVCOLUMNW — a column descriptor (commctrl.h tag _LVCOLUMNW). We set FMT|WIDTH|TEXT|SUBITEM. The real
// header adds three Vista+ trailing fields (cxMin/cxDefault/cxIdeal) we don't declare — safe for the
// same mask-gated reason as TVINSERTSTRUCTW above (LVCOLUMNW has no `cbSize`, so the OS never reads a
// field outside the mask). VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): a
// real SysListView32 accepts LVM_INSERTCOLUMNW with this layout — see "LVCOLUMNW/LVITEMW…" below.
const LVCOLUMNW = extern struct {
    mask: UINT = 0,
    fmt: i32 = 0,
    cx: i32 = 0,
    pszText: ?[*:0]u16 = null,
    cchTextMax: i32 = 0,
    iSubItem: i32 = 0,
    iImage: i32 = 0,
    iOrder: i32 = 0,
};
// LVITEMW — a row/subitem (commctrl.h tag _LVITEMW). We set iItem/iSubItem + (TEXT) pszText. The trailing
// `_WIN32_WINNT >= 0x0501` fields (iGroupId/cColumns/puColumns) are included so the struct matched the
// XP-era header's size — the ACTUAL modern header adds one more Vista+ trailing field (`piColFmt`, an
// `int*`) past `puColumns`; safe for the same mask-gated reason noted on LVCOLUMNW above (no `cbSize`
// on this struct either). VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): a
// real SysListView32 accepts LVM_INSERTITEMW with this layout, LVM_GETITEMCOUNT reflects it, and a real
// LVM_SETITEMSTATE selection round-trips through the actual LVN_ITEMCHANGED payload — see
// "LVCOLUMNW/LVITEMW + LVM_GETHEADER hwndFrom forwarding…" below.
const LVITEMW = extern struct {
    mask: UINT = 0,
    iItem: i32 = 0,
    iSubItem: i32 = 0,
    state: UINT = 0,
    stateMask: UINT = 0,
    pszText: ?[*:0]u16 = null,
    cchTextMax: i32 = 0,
    iImage: i32 = 0,
    lParam: LPARAM = 0,
    iIndent: i32 = 0,
    iGroupId: i32 = 0,
    cColumns: UINT = 0,
    puColumns: ?*anyopaque = null,
};
const LVM_GETHEADER: UINT = LVM_FIRST + 31; // 0x101F — returns the listview's embedded SysHeader32 HWND
const LVM_SETITEMSTATE: UINT = LVM_FIRST + 43; // 0x102B — set an item's state (we select the cursor row)
const LVIS_SELECTED: UINT = 0x0002;
const LVIS_FOCUSED: UINT = 0x0001;

// ── WM_NOTIFY selection-change notifications for tree + list (commctrl.h) ─────────────────────────
// TVN_FIRST = (UINT)(0U-400U). REAL-WINDOWS VERIFY (2026-07-16, tracker 01KXK2Q7B): cross-referenced
// against Zig's bundled MinGW header (lib/libc/include/any-windows-any/commctrl.h) — the ORIGINAL guess
// here was `TVN_FIRST-2`, which is actually `TVN_SELCHANGEDA` (the ANSI variant); the real Unicode value
// is `TVN_FIRST-51`. Our SysTreeView32 is created via CreateWindowExW (Unicode), so the OS only ever
// sends the W-suffixed code — the old constant NEVER matched, so `onTreeSelChange` (below) silently
// never fired on real Windows: tree selection never reached the prism model. Fixed to the verified
// value; runtime-confirmed by the "TVN_SELCHANGEDW: real tree selection" test below (captures the
// actual code comctl32 sends and asserts it equals this constant).
const TVN_FIRST: UINT = 0xFFFFFE70; // (UINT)(0U-400U)
const TVN_SELCHANGEDW: UINT = TVN_FIRST -% 51; // 0xFFFFFE3D — selection changed (new item set), W variant
// LVN_FIRST = (UINT)(0U-100U); LVN_ITEMCHANGED = LVN_FIRST-1.
const LVN_FIRST: UINT = 0xFFFFFF9C; // (UINT)(0U-100U)
const LVN_ITEMCHANGED: UINT = LVN_FIRST -% 1; // 0xFFFFFF9B — item state changed (selection)
const LVIF_STATE: UINT = 0x0008; // NMLISTVIEW.uChanged flag: state changed (selection/focus)

// NMTREEVIEW — WM_NOTIFY payload for TVN_SELCHANGEDW (commctrl.h tag _NMTREEVIEWW). The `itemNew`
// field carries the newly selected item; we read `lParam` (the row index we store at insert time).
// POINT is two i32; we include it to keep the struct the correct ABI size even though we ignore it.
const NMTREEVIEWW = extern struct {
    hdr: NMHDR,
    action: UINT,
    itemOld: TVITEMW,
    itemNew: TVITEMW,
    ptDrag_x: i32 = 0,
    ptDrag_y: i32 = 0,
};
const TVIF_LPARAM: UINT = 0x0004; // mask bit: lParam is valid in TVITEMW

// NMLISTVIEW — WM_NOTIFY payload for LVN_ITEMCHANGED (commctrl.h tag _NM_LISTVIEW). `iItem` is the
// (0-based) row index; `uNewState`/`uOldState` carry the old/new LVIS_* state flags.
const NMLISTVIEW = extern struct {
    hdr: NMHDR,
    iItem: i32,
    iSubItem: i32,
    uNewState: UINT,
    uOldState: UINT,
    uChanged: UINT,
    ptAction_x: i32 = 0,
    ptAction_y: i32 = 0,
    lParam: LPARAM = 0,
};

// ── NM_CUSTOMDRAW themed common-control path (commctrl.h) ─────────────────────────────────────────
// Standard common controls (SysTreeView32, SysListView32, …) draw their rows in the OS system colors.
// To honor a prism Theme the parent handles NM_CUSTOMDRAW: a per-control draw protocol the control runs
// in stages. The parent steers it with a return value (an LRESULT carrying CDRF_* flags), and at the
// item-prepaint stage may overwrite the item's text/background COLORREFs in the NM{TV,LV}CUSTOMDRAW
// payload before the control paints. This is the WM_DRAWITEM analogue for the comctl32 classes that
// can't be flipped to BS_OWNERDRAW.
//
// NM_CUSTOMDRAW = NM_FIRST - 12, NM_FIRST = (0U - 0) = 0  →  0u -% 12 = 0xFFFFFFF4 (commctrl.h).
const NM_CUSTOMDRAW: UINT = 0xFFFFFFF4; // NM_FIRST(0) - 12
// Draw stages (NMCUSTOMDRAW.dwDrawStage) + return flags (the LRESULT the parent returns). commctrl.h:
const CDDS_PREPAINT: DWORD = 0x00000001; // about to paint the whole control (the first callback)
const CDDS_ITEM: DWORD = 0x00010000; // an item-level stage bit (ORed with the paint phase)
const CDDS_ITEMPREPAINT: DWORD = CDDS_ITEM | CDDS_PREPAINT; // 0x00010001 — about to paint one item/row
const CDRF_DODEFAULT: LRESULT = 0x00000000; // let the control paint as it would by default
const CDRF_NEWFONT: LRESULT = 0x00000002; // we changed font/colors in the payload — repaint with them
const CDRF_SKIPDEFAULT: LRESULT = 0x00000004; // we painted this part ourselves — don't let the control overdraw
const CDRF_NOTIFYITEMDRAW: LRESULT = 0x00000020; // also send me the per-item (CDDS_ITEMPREPAINT) callbacks
// CDRF_NOTIFYSUBITEMDRAW shares CDRF_NOTIFYITEMDRAW's bit (0x20) — commctrl.h: "flags are the same, we
// can distinguish by context". Returned from a LISTVIEW item-prepaint to also get per-column callbacks.
const CDRF_NOTIFYSUBITEMDRAW: LRESULT = 0x00000020;
const CDIS_SELECTED: UINT = 0x0001; // NMCUSTOMDRAW.uItemState: the item is selected (commctrl.h CDIS_*)
// Sub-item (column) draw stage bits for SysListView32 report mode (commctrl.h):
const CDDS_SUBITEM: DWORD = 0x00020000; // a sub-item (column) stage bit, ORed with the item paint phase
const CDDS_SUBITEMPREPAINT: DWORD = CDDS_ITEMPREPAINT | CDDS_SUBITEM; // 0x00030001 — about to paint one column
// NMCUSTOMDRAW — the base custom-draw payload every NM_CUSTOMDRAW lParam points at (commctrl.h tag
// _NMCUSTOMDRAW). x64 layout (extern, pointer/8-byte fields force padding): hdr(0,24) dwDrawStage(24,4)
// pad(28,4) hdc(32,8) rc(40,16) dwItemSpec(56,8) uItemState(64,4) pad(68,4) lItemlParam(72,8) = 80 bytes.
const NMCUSTOMDRAW = extern struct {
    hdr: NMHDR,
    dwDrawStage: DWORD,
    _pad0: u32 = 0, // align hdc (a pointer) to offset 32 on x64
    hdc: HDC,
    rc: RECT,
    dwItemSpec: usize, // DWORD_PTR — the item id/handle (HTREEITEM for a tree, row index for a list)
    uItemState: UINT, // CDIS_* flags (CDIS_SELECTED, …)
    _pad1: u32 = 0, // align lItemlParam to offset 72 on x64
    lItemlParam: LPARAM,
};
// NM{TV,LV}CUSTOMDRAW — the tree/list custom-draw payloads. Both place `clrText` immediately after the
// NMCUSTOMDRAW base and `clrTextBk` 4 bytes later (commctrl.h tags _NMTVCUSTOMDRAW / tagNMLVCUSTOMDRAW),
// so a single struct covers writing the two color fields for BOTH controls. The real structs have more
// trailing fields (iLevel; iSubItem/dwItemType/…); we never read past clrTextBk, so the shorter view is
// ABI-safe to overlay (we only write into the first two color words of a larger live buffer).
const NMTVLVCUSTOMDRAW = extern struct {
    nmcd: NMCUSTOMDRAW,
    clrText: DWORD, // COLORREF for the item's foreground text (write at CDDS_ITEMPREPAINT)
    clrTextBk: DWORD, // COLORREF for the item's background
};
comptime {
    // ABI guard: clrText must sit immediately after the 80-byte NMCUSTOMDRAW base and clrTextBk 4
    // bytes later — matching commctrl.h NMTVCUSTOMDRAW and NMLVCUSTOMDRAW. Checked at cross-compile
    // time for x64-windows; the runtime test "NMTVLVCUSTOMDRAW: clrText/clrTextBk…" validates on
    // real Windows.
    std.debug.assert(@sizeOf(NMCUSTOMDRAW) == 80);
    std.debug.assert(@offsetOf(NMTVLVCUSTOMDRAW, "clrText") == 80);
    std.debug.assert(@offsetOf(NMTVLVCUSTOMDRAW, "clrTextBk") == 84);
}
// NMLVCUSTOMDRAW — the LISTVIEW custom-draw payload (commctrl.h tagNMLVCUSTOMDRAW). The prefix matches
// NMTVLVCUSTOMDRAW (clrText@80, clrTextBk@84); the LISTVIEW additionally carries `iSubItem` (the 0-based
// column) at offset 88, read at CDDS_SUBITEMPREPAINT to theme each column (task 01KW49SRT). The real
// struct has more trailing fields (dwItemType, clrFace, iIconEffect, …); we never read past iSubItem.
// CHECKED (2026-07-16, tracker 01KXK2Q7B): field order matches MinGW commctrl.h tagNMLVCUSTOMDRAW
// exactly through `iSubItem`@88. The comptime asserts below + the "NMTVLVCUSTOMDRAW…" runtime test
// confirm the clrText/clrTextBk prefix; the real-Windows probe exercises the LISTVIEW's whole-row
// PREPAINT/ITEMPREPAINT stage sequence (see "NM_CUSTOMDRAW: real PREPAINT then ITEMPREPAINT…" below) but
// does NOT drive a multi-column CDDS_SUBITEMPREPAINT specifically — `iSubItem`'s offset is header-
// confirmed, not runtime-exercised, this pass.
const NMLVCUSTOMDRAW = extern struct {
    nmcd: NMCUSTOMDRAW, // 0..80
    clrText: DWORD, // 80
    clrTextBk: DWORD, // 84
    iSubItem: i32, // 88 — the column at CDDS_SUBITEMPREPAINT (item stage carries iSubItem == 0)
};
comptime {
    // ABI guard (checked at win32-target compile time): clrText/clrTextBk must overlay the same words as
    // NMTVLVCUSTOMDRAW, and iSubItem must sit immediately after them at offset 88.
    std.debug.assert(@offsetOf(NMLVCUSTOMDRAW, "clrText") == 80);
    std.debug.assert(@offsetOf(NMLVCUSTOMDRAW, "clrTextBk") == 84);
    std.debug.assert(@offsetOf(NMLVCUSTOMDRAW, "iSubItem") == 88);
}

// ── NM_CUSTOMDRAW themed TOOLBAR / TRACKBAR / HEADER path (commctrl.h) — task 01KW49SRZ ───────────────
// Extends the tree/list themed custom-draw to the remaining native control kinds so a `Theme` paints a
// UNIFORM surface across every comctl32 class. The toolbar carries its colors in a richer payload
// (NMTBCUSTOMDRAW); the trackbar + header have NO color fields, so the parent paints them with GDI.
//
// NMTBCUSTOMDRAW — the ToolbarWindow32 custom-draw payload (commctrl.h tag _NMTBCUSTOMDRAW). x64 layout
// (the three leading HANDLEs force 8-byte alignment, so the COLORREF run starts at offset 104):
//   nmcd(0,80) hbrMonoDither(80,8) hbrLines(88,8) hpenLines(96,8) clrText(104,4) clrMark(108,4)
//   clrTextHighlight(112,4) clrBtnFace(116,4) clrBtnHighlight(120,4) clrHighlightHotTrack(124,4)
//   rcText(128,16) nStringBkMode(144,4) nHLStringBkMode(148,4) iListGap(152,4) = 156, padded to 160.
// CHECKED (2026-07-16, tracker 01KXK2Q7B): field order + offsets confirmed against Zig's bundled MinGW
// commctrl.h `_NMTBCUSTOMDRAW` exactly. Not runtime-exercised THIS pass (the real-Windows probe drives
// the tree's PREPAINT/ITEMPREPAINT sequence but doesn't add a toolbar button + force its customdraw) —
// the header cross-reference is the strongest check applied here; open follow-on for a runtime pass.
const NMTBCUSTOMDRAW = extern struct {
    nmcd: NMCUSTOMDRAW, // 0..80
    hbrMonoDither: ?*anyopaque, // 80  HBRUSH (mono-dither brush; unused)
    hbrLines: ?*anyopaque, // 88  HBRUSH (etched-line brush; unused)
    hpenLines: ?*anyopaque, // 96  HPEN  (etched-line pen; unused)
    clrText: DWORD, // 104 button label text
    clrMark: DWORD, // 108 marked-button color (unused)
    clrTextHighlight: DWORD, // 112 text on a highlighted button (unused)
    clrBtnFace: DWORD, // 116 the button face fill
    clrBtnHighlight: DWORD, // 120 a pressed/checked button fill
    clrHighlightHotTrack: DWORD, // 124 a hot-tracked (hovered) button fill
    rcText: RECT, // 128..144 the label rect (unused; we don't relayout text)
    nStringBkMode: i32, // 144 TRANSPARENT/OPAQUE for the string bg (unused)
    nHLStringBkMode: i32, // 148 the highlighted-string bg mode (unused)
    iListGap: i32, // 152 list-style icon↔text gap (unused)
};
comptime {
    std.debug.assert(@offsetOf(NMTBCUSTOMDRAW, "clrText") == 104);
    std.debug.assert(@offsetOf(NMTBCUSTOMDRAW, "clrBtnFace") == 116);
    std.debug.assert(@offsetOf(NMTBCUSTOMDRAW, "clrHighlightHotTrack") == 124);
}
// TBCDRF_* — toolbar custom-draw return flags ORed onto the LRESULT to make the toolbar HONOR our colors
// (without USECDCOLORS the clr* fields are ignored). CHECKED (2026-07-16, tracker 01KXK2Q7B) against
// Zig's bundled MinGW commctrl.h — both values match exactly; not runtime-exercised (see note above).
const TBCDRF_HILITEHOTTRACK: LRESULT = 0x00020000; // use clrHighlightHotTrack for the hot button
const TBCDRF_USECDCOLORS: LRESULT = 0x00800000; // honor the clr* fields we wrote in NMTBCUSTOMDRAW
// Trackbar custom-draw part ids carried in NMCUSTOMDRAW.dwItemSpec (commctrl.h TBCD_*). CHECKED
// (2026-07-16, tracker 01KXK2Q7B) against Zig's bundled MinGW commctrl.h — all three values match
// exactly; not runtime-exercised (no trackbar customdraw in the real-Windows probe this pass).
const TBCD_TICS: usize = 0x0001; // the tick-mark gutter
const TBCD_THUMB: usize = 0x0002; // the draggable thumb
const TBCD_CHANNEL: usize = 0x0003; // the groove the thumb slides in

// ── owner-draw bridge (DIB blit of a composite's cell render) — GDI structs/consts (wingdi.h). ──────
const BI_RGB: DWORD = 0; // an uncompressed RGB DIB
const DIB_RGB_COLORS: UINT = 0; // bmiColors holds literal RGB (unused for 32bpp BI_RGB)
const WHITE_BRUSH: i32 = 0; // a stock brush, used to clear the owner-draw bg before painting
const BITMAPINFOHEADER = extern struct {
    biSize: DWORD = @sizeOf(BITMAPINFOHEADER),
    biWidth: i32 = 0,
    biHeight: i32 = 0, // NEGATIVE ⇒ top-down (our row 0 = top), matching cell row 0
    biPlanes: u16 = 1,
    biBitCount: u16 = 32, // 32bpp; each pixel is the framebuffer's 0x00RRGGBB = BI_RGB BGRX in memory
    biCompression: DWORD = BI_RGB,
    biSizeImage: DWORD = 0, // 0 is valid for BI_RGB
    biXPelsPerMeter: i32 = 0,
    biYPelsPerMeter: i32 = 0,
    biClrUsed: DWORD = 0,
    biClrImportant: DWORD = 0,
};
// BITMAPINFO is a header + a color table; for 32bpp BI_RGB the table is unused, so a bare header suffices.
const BITMAPINFO = extern struct {
    bmiHeader: BITMAPINFOHEADER = .{},
    bmiColors: [1]u32 = .{0}, // unused at 32bpp (kept so the struct has the header's trailing slot)
};
const PAINTSTRUCT = extern struct {
    hdc: HDC = null,
    fErase: BOOL = 0,
    rcPaint: RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    fRestore: BOOL = 0,
    fIncUpdate: BOOL = 0,
    rgbReserved: [32]u8 = [_]u8{0} ** 32,
};
extern "gdi32" fn CreateSolidBrush(DWORD) callconv(.winapi) HBRUSH;
extern "gdi32" fn DeleteObject(HGDIOBJ) callconv(.winapi) BOOL;

// ── owner-draw themed path: WM_DRAWITEM + GDI paint helpers (winuser.h / wingdi.h) ─────────────────
// Standard win32 controls draw their own colors from the OS visual style. To honor a prism Theme
// natively the backend sets BS_OWNERDRAW on the button at realize time (when spec.theme != null) and
// handles WM_DRAWITEM to paint the control using the theme's color tokens.
//
// VERBATIM constants transcribed from winuser.h / wingdi.h:
//   WM_DRAWITEM = 0x002B (winuser.h — sent to the parent when an owner-draw item needs painting)
//   ODT_BUTTON  = 4     (winuser.h — DRAWITEMSTRUCT.CtlType for a BUTTON control)
//   ODA_DRAWENTIRE = 0x0001 (winuser.h — itemAction: redraw the entire control)
//   ODA_SELECT     = 0x0002 (winuser.h — itemAction: selection state changed)
//   ODA_FOCUS      = 0x0004 (winuser.h — itemAction: focus state changed)
//   ODS_SELECTED   = 0x0001 (winuser.h — itemState: the item is selected / button is pressed)
//   ODS_GRAYED     = 0x0002 (winuser.h — itemState: the item is grayed / disabled)
//   ODS_DISABLED   = 0x0004 (winuser.h — itemState: the item is disabled)
//   ODS_CHECKED    = 0x0008 (winuser.h — itemState: the item is checked)
//   ODS_FOCUS      = 0x0010 (winuser.h — itemState: the item has keyboard focus)
//   ODS_DEFAULT    = 0x0020 (winuser.h — itemState: the item is the default button)
//   BS_OWNERDRAW   = 0x0000000B (winuser.h — button style: the parent owns all drawing)
//   TRANSPARENT    = 1         (wingdi.h — SetBkMode mode: text background is not painted)
//   DT_CENTER      = 0x00000001 (wingdi.h — DrawTextW: center-align horizontally)
//   DT_VCENTER     = 0x00000004 (wingdi.h — DrawTextW: center-align vertically within the rect)
//   DT_SINGLELINE  = 0x00000020 (wingdi.h — DrawTextW: draw on a single line)
//   DT_NOCLIP      = 0x00000100 (wingdi.h — DrawTextW: do not clip to the rect)
//
// DRAWITEMSTRUCT layout (x64): five UINT fields (5×4=20 bytes) + explicit _pad (4 bytes) to align HWND
// to 8, then HWND@24 (8 bytes), HDC@32 (8 bytes), RECT@40 (16 bytes), ULONG_PTR@56 (8 bytes). Total: 64.
// Locked by comptime assertions below; the "DRAWITEMSTRUCT:" runtime test verifies on real Windows.
// CHECKED (2026-07-16, tracker 01KXK2Q7B, cross-referenced against Zig's bundled MinGW winuser.h — these
// three stay unused in dispatch, so a real-Windows runtime probe can't exercise them; a header diff is
// the strongest available check): ODS_DEFAULT=0x0020, ODA_SELECT=0x0002, ODA_FOCUS=0x0004 all match
// winuser.h exactly. The active dispatch path (WM_DRAWITEM, ODT_BUTTON, ODA_DRAWENTIRE, ODS_SELECTED,
// ODS_DISABLED, ODS_FOCUS, BS_OWNERDRAW) is both header-cross-referenced AND runtime-verified by the
// "DRAWITEMSTRUCT: real WM_DRAWITEM dispatch…" test below (a real owner-draw BUTTON's WM_DRAWITEM
// payload, written entirely by USER32, is read back through this exact struct).
const WM_DRAWITEM: UINT = 0x002B;
const ODT_BUTTON: UINT = 4;
const ODA_DRAWENTIRE: UINT = 0x0001;
const ODS_SELECTED: UINT = 0x0001; // button is pressed (held down)
const ODS_DISABLED: UINT = 0x0004;
const ODS_FOCUS: UINT = 0x0010; // the button has keyboard focus
const BS_OWNERDRAW: DWORD = 0x0000000B; // the parent window handles all drawing (winuser.h)
const TRANSPARENT_BK: i32 = 1; // SetBkMode(hdc, TRANSPARENT): text bg is not painted (wingdi.h = 1)
const DT_CENTER: UINT = 0x00000001; // center text horizontally
const DT_VCENTER: UINT = 0x00000004; // center text vertically within the rect
const DT_SINGLELINE: UINT = 0x00000020; // draw on a single line
const DRAWITEMSTRUCT = extern struct {
    CtlType: UINT, // ODT_BUTTON = 4
    CtlID: UINT, // the child control's command id (matches our widget id)
    itemID: UINT, // unused for buttons (menu/list item index for those kinds)
    itemAction: UINT, // ODA_DRAWENTIRE / ODA_SELECT / ODA_FOCUS
    itemState: UINT, // ODS_* flags: ODS_SELECTED (pressed), ODS_FOCUS (keyboard focus), …
    _pad: u32 = 0, // explicit pad: 5×UINT=20 bytes + 4 bytes → HWND@24 (aligns to 8 on x64)
    hwndItem: HWND, // handle to the button being drawn (offset 24 on x64)
    hDC: HDC, // device context to draw into (offset 32 on x64)
    rcItem: RECT, // bounding rect of the control in parent-client coords (offset 40)
    itemData: usize, // application-defined value (ULONG_PTR; offset 56 on x64)
};
comptime {
    // ABI guard: DRAWITEMSTRUCT layout must match winuser.h on x64. If padding drifts, WM_DRAWITEM
    // would dereference the wrong hDC or rcItem. Checked at cross-compile time (x64-windows-gnu);
    // the "DRAWITEMSTRUCT:" runtime test validates the same offsets on real Windows.
    std.debug.assert(@sizeOf(DRAWITEMSTRUCT) == 64);
    std.debug.assert(@offsetOf(DRAWITEMSTRUCT, "hwndItem") == 24);
    std.debug.assert(@offsetOf(DRAWITEMSTRUCT, "hDC") == 32);
    std.debug.assert(@offsetOf(DRAWITEMSTRUCT, "rcItem") == 40);
    std.debug.assert(@offsetOf(DRAWITEMSTRUCT, "itemData") == 56);
}
// GDI text drawing + color setup (wingdi.h / winuser.h):
extern "gdi32" fn SetTextColor(HDC, DWORD) callconv(.winapi) DWORD; // sets the text fg; returns prev
extern "gdi32" fn SetBkColor(HDC, DWORD) callconv(.winapi) DWORD; // sets the text bg; returns prev
extern "gdi32" fn SetBkMode(HDC, i32) callconv(.winapi) i32; // TRANSPARENT(1)/OPAQUE(2); returns prev
extern "gdi32" fn DrawFocusRect(HDC, *const RECT) callconv(.winapi) BOOL; // XOR-draws the focus dotted rect
extern "user32" fn DrawTextW(HDC, [*]const u16, i32, *RECT, UINT) callconv(.winapi) i32;
// CreatePen + drawing primitives for the themed border:
const PS_SOLID: i32 = 0; // solid pen style (wingdi.h)
const HPEN = ?*anyopaque;
extern "gdi32" fn CreatePen(i32, i32, DWORD) callconv(.winapi) HPEN; // CreatePen(style, width, color)
extern "gdi32" fn MoveToEx(HDC, i32, i32, ?*POINT) callconv(.winapi) BOOL;
extern "gdi32" fn LineTo(HDC, i32, i32) callconv(.winapi) BOOL;
extern "user32" fn InflateRect(*RECT, i32, i32) callconv(.winapi) BOOL; // shrink/grow a RECT in place

// ── common-control registration (comctl32) ───────────────────────────────────────────────────────
// The tab/trackbar/status AND the new tree/list classes live in comctl32.dll; `InitCommonControlsEx`
// loads + registers the requested class groups before any are created. Called once in `Window.open`. The
// ICC_* flags select the class groups (commctrl.h). VERIFIED (2026-07-16, real Windows via WSL interop,
// tracker 01KXK2Q7B): `InitCommonControlsEx` with this exact OR'd set succeeds, and every mapped native
// class (tree/list/tab/toolbar/rebar/status/edit+updown/trackbar) creates a real HWND — see
// "ICC_* + common-control classes…" below.
const ICC_LISTVIEW_CLASSES: DWORD = 0x0001; // SysListView32 (+ header)
const ICC_TREEVIEW_CLASSES: DWORD = 0x0002; // SysTreeView32
const ICC_BAR_CLASSES: DWORD = 0x0004; // toolbar/status bar/trackbar
const ICC_TAB_CLASSES: DWORD = 0x0008; // SysTabControl32
const ICC_UPDOWN_CLASS: DWORD = 0x0010; // msctls_updown32 (for the deferred spinner mapping)
const INITCOMMONCONTROLSEX = extern struct { dwSize: DWORD = @sizeOf(INITCOMMONCONTROLSEX), dwICC: DWORD = 0 };
extern "comctl32" fn InitCommonControlsEx(*const INITCOMMONCONTROLSEX) callconv(.winapi) BOOL;
var common_controls_inited = false;
/// Register the common-control classes we map to (idempotent). Best-effort — a failure leaves the classes
/// to whatever the OS auto-loaded (the legacy v5 behaviour), so the call never blocks window creation.
fn ensureCommonControls() void {
    if (common_controls_inited) return;
    const icc = INITCOMMONCONTROLSEX{ .dwICC = ICC_LISTVIEW_CLASSES | ICC_TREEVIEW_CLASSES | ICC_BAR_CLASSES | ICC_TAB_CLASSES | ICC_UPDOWN_CLASS | ICC_COOL_CLASSES };
    _ = InitCommonControlsEx(&icc);
    common_controls_inited = true;
}
const cls_ownerdraw: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("PrismOwnerDraw");
const cls_scrollhost: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("PrismScrollHost");
var ownerdraw_class_registered = false;
var scrollhost_class_registered = false;
const cls_treeview: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysTreeView32"); // WC_TREEVIEW
const cls_listview: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysListView32"); // WC_LISTVIEW

// ── UPDOWN (msctls_updown32) messages + notifications (commctrl.h). ─────────────────────────────────
// The updown spinner is a companion to a "buddy" EDIT control: UDM_SETBUDDY links them (the OS auto-
// positions the spinner adjacent to the EDIT and resizes both). UDM_SETRANGE32 sets the integer range;
// UDM_SETPOS32 / UDM_GETPOS32 read/write the current position. WM_NOTIFY / UDN_DELTAPOS fires BEFORE
// a ± click changes the value, letting us intercept and drive the prism model.
//
// VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): UDM_SETBUDDY/UDM_SETRANGE32/
// UDM_SETPOS32/UDM_GETPOS32 all confirmed against Zig's bundled MinGW commctrl.h AND round-tripped on a
// real EDIT+UPDOWN buddy pair (SETPOS32(42) → GETPOS32 returns 42) — see "NMUPDOWN/UDM_*…" below.
// UDN_DELTAPOS/NMUPDOWN layout is header-cross-referenced correct, but NOT runtime-fired this pass: a
// real click needs a synthesized WM_LBUTTONDOWN/UP at the spinner's arrow hit-rect, which was judged not
// worth the coordinate-fragility risk for this pass — open follow-on if the click path is ever suspect.
const WM_USER: UINT = 0x0400; // base for private control messages (winuser.h)
const UDM_SETBUDDY: UINT = WM_USER + 105; // 0x0469 — set the buddy HWND (wParam = buddy HWND, lParam = 0)
const UDM_SETRANGE32: UINT = WM_USER + 111; // 0x046F — set int32 range (wParam = low, lParam = high)
const UDM_SETPOS32: UINT = WM_USER + 113; // 0x0471 — set the position as int32 (wParam = 0, lParam = pos)
const UDM_GETPOS32: UINT = WM_USER + 114; // 0x0472 — returns the current int32 position
const UDS_SETBUDDYINT: DWORD = 0x0002; // auto-write the value into the buddy EDIT as a number string
const UDS_ARROWKEYS: DWORD = 0x0020; // intercept Up/Down arrow keys and change the value
const UDS_ALIGNRIGHT: DWORD = 0x0004; // place the spinner to the RIGHT of the buddy
const UDS_AUTOBUDDY: DWORD = 0x0010; // auto-select the previous window in z-order as the buddy
// UDN_FIRST = (0U - 721) = 0xFFFFFD2F (commctrl.h); UDN_DELTAPOS = UDN_FIRST - 1 = 0xFFFFFD2E.
// Fires as WM_NOTIFY BEFORE the position changes; lParam → NMUPDOWN lets us drive the prism value.
const UDN_FIRST: UINT = 0xFFFFFD2F; // (0U - 721) — updown notification base
const UDN_DELTAPOS: UINT = 0xFFFFFD2E; // UDN_FIRST - 1 — position about to change
// NMUPDOWN — the WM_NOTIFY payload for UDN_DELTAPOS (commctrl.h _NM_UPDOWN):
//   hdr: NMHDR (hwndFrom + idFrom + code), iPos: current position, iDelta: signed delta (+1 or -1).
// CHECKED (2026-07-16, tracker 01KXK2Q7B): field order matches Zig's bundled MinGW commctrl.h
// `tagNM_UPDOWN` exactly (hdr, iPos, iDelta) — not runtime-fired this pass, see the UDN_DELTAPOS note above.
const NMUPDOWN = extern struct {
    hdr: NMHDR, // standard NMHDR prefix (hwndFrom, idFrom, code)
    iPos: i32, // current position before the change
    iDelta: i32, // the signed delta (positive = up/increment, negative = down/decrement)
};
const cls_updown: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_updown32"); // UPDOWN_CLASS

// ── TOOLBAR (ToolbarWindow32) styles, messages + TBBUTTON struct (commctrl.h). ─────────────────────
// The native toolbar window class is "ToolbarWindow32" (WC_TOOLBAR). Buttons are added in bulk via
// TB_ADDBUTTONS (an array of TBBUTTON structs). TB_BUTTONSTRUCTSIZE MUST be sent first (gives comctl32
// the size of TBBUTTON in case the struct ever grows). TB_AUTOSIZE resizes the toolbar to fit its
// buttons after population (optional — we use a prism-arranged rect, so we MoveWindow instead).
//
// VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): every constant here + the
// TBBUTTON layout confirmed against Zig's bundled MinGW commctrl.h, and a real ToolbarWindow32 accepts
// TB_ADDBUTTONS + reads back TB_GETBUTTON correctly once TB_BUTTONSTRUCTSIZE is sent with the RIGHT
// message id — see the `TB_BUTTONSTRUCTSIZE` fix note below and "TBBUTTON + TB_BUTTONSTRUCTSIZE…".
const BTNS_BUTTON: DWORD = 0x0000; // a standard push button (TBSTYLE_BUTTON)
const BTNS_SEP: DWORD = 0x0001; // a separator (TBSTYLE_SEP)
const TBSTATE_ENABLED: u8 = 0x04; // the button is enabled (responds to clicks)
// TB_ADDBUTTONS / TB_ADDSTRING / TB_BUTTONSTRUCTSIZE / TB_AUTOSIZE are WM_USER + n (commctrl.h).
// They share the WM_USER + n numbering; exact offsets taken from the Windows SDK:
// REAL-WINDOWS VERIFY (2026-07-16, tracker 01KXK2Q7B): cross-referenced against Zig's bundled MinGW
// commctrl.h — the ORIGINAL guess `WM_USER+52` (0x0434) is not TB_BUTTONSTRUCTSIZE at all; the real
// value is `WM_USER+30` (0x041E). Since this message MUST precede TB_ADDBUTTONS (it tells comctl32 the
// TBBUTTON struct size), the toolbar was never actually being told our TBBUTTON layout — it silently
// fell back to a default size assumption, corrupting/dropping every button we then added. Fixed to the
// verified value; runtime-confirmed by the "TBBUTTON: real toolbar add/read-back" test below.
const TB_BUTTONSTRUCTSIZE: UINT = WM_USER + 30; // 0x041E — MUST send before TB_ADDBUTTONS
const TB_ADDBUTTONS: UINT = WM_USER + 20; // 0x0414 — add nCount TBBUTTON entries
const TB_AUTOSIZE: UINT = WM_USER + 33; // 0x0421 — resize toolbar to content
// TBSTYLE_* window styles for the ToolbarWindow32 (commctrl.h):
const TBSTYLE_FLAT: DWORD = 0x0800; // flat buttons (no 3D border; modern look)
const TBSTYLE_LIST: DWORD = 0x1000; // text beside the button bitmap (no bitmap here, just text)
const CCS_NODIVIDER: DWORD = 0x0040; // suppress the top divider line (cleaner embedded toolbar)
// TBBUTTON — the per-button descriptor sent to TB_ADDBUTTONS (commctrl.h tagTBBUTTON).
// VERIFIED (2026-07-16, tracker 01KXK2Q7B): field layout matches MinGW commctrl.h tagTBBUTTON exactly,
// AND a real TB_ADDBUTTONS/TB_GETBUTTON round trip on real Windows confirms the OS parses it correctly.
// Fields: iBitmap (int, bitmap index — 0 for text-only), idCommand (int, WM_COMMAND id),
//         fsState (byte), fsStyle (byte), bReserved[2] (byte[2] — padding, NOT on 64-bit),
//         dwData (DWORD_PTR, app data), iString (INT_PTR, string index or literal pointer).
// On x64 the struct is 32 bytes (iBitmap:4 idCommand:4 state:1 style:1 reserved[6]:6 dwData:8 iStr:8).
// On x86 it is 20 bytes (reserved is [2]). We target x64; the cross-build uses x86_64-windows-gnu.
const TBBUTTON = extern struct {
    iBitmap: i32 = 0, // bitmap index (I_IMAGENONE = -2 for text-only; 0 also works with no imagelist)
    idCommand: i32, // the WM_COMMAND id fired when the button is clicked
    fsState: u8 = TBSTATE_ENABLED, // button state (TBSTATE_ENABLED = clickable)
    fsStyle: u8 = BTNS_BUTTON, // button style (BTNS_BUTTON = push)
    bReserved: [6]u8 = .{0} ** 6, // alignment padding — 6 bytes on x64 to align dwData to 8
    dwData: usize = 0, // app-defined data (unused here)
    iString: isize = -1, // string index / pointer (-1 = no text label via imagelist strings)
};
// The toolbar window class (WC_TOOLBAR, commctrl.h):
const cls_toolbar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("ToolbarWindow32"); // WC_TOOLBAR
// Cap on toolbar buttons we realize natively (buttons beyond this are dropped — a noted follow-on).
const MAX_TB_REALIZE_BUTTONS = 32;

// ── REBAR (ReBarWindow32) styles, messages + REBARBANDINFOW struct (commctrl.h). ─────────────────
// A rebar is a container window that hosts one or more toolbar "bands" in a resizable, draggable
// layout (the Win32 "coolbar"). Each band wraps one child HWND (typically a ToolbarWindow32).
//
// VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): every constant + the
// REBARBANDINFOW layout confirmed against Zig's bundled MinGW commctrl.h, and a real ReBarWindow32
// accepts RB_INSERTBAND_W (see the fix note below) + reports the band via RB_GETBANDCOUNT — see
// "REBARBANDINFOW + RB_INSERTBAND_W…" below.
const RBS_VARHEIGHT: DWORD = 0x0200; // allow bands to have variable heights
const RBS_BANDBORDERS: DWORD = 0x0400; // draw borders around bands
const CCS_NODIVIDER_REBAR: DWORD = 0x0040; // suppress the top divider line (reuse CCS_NODIVIDER)
const RBIM_STYLE: UINT = 0x0001; // fStyle field is valid
const RBIM_CHILD: UINT = 0x0010; // hwndChild field is valid
const RBIM_CHILDSIZE: UINT = 0x0020; // cxMinChild/cyMinChild/cyIntegral are valid
const RBIM_SIZE: UINT = 0x0040; // cx (ideal width) field is valid
const RBIM_TEXT: UINT = 0x0004; // lpText field is valid
const RBBS_CHILDEDGE: UINT = 0x0004; // draw an edge around the top/bottom of the child window
const RBBS_GRIPPERALWAYS: UINT = 0x0080; // always draw a gripper for the band (draggable)
// RB_INSERTBAND: wParam = index (0xFFFF = append), lParam = *REBARBANDINFOW.
// REAL-WINDOWS VERIFY (2026-07-16, tracker 01KXK2Q7B): cross-referenced against Zig's bundled MinGW
// commctrl.h — the ORIGINAL guess `WM_USER+1` (0x0401) is `RB_INSERTBANDA` (the ANSI variant); the real
// W form is `WM_USER+10` (0x040A). We fill a REBARBANDINFOW with a UTF-16 `lpText`, so sending the A
// message id made comctl32 read that pointer as a narrow (ANSI) string when RBIM_TEXT was set — every
// non-empty band caption (`populateRebar`'s `captions`) would render as 1-character mojibake (UTF-16LE
// ASCII text has a zero high byte, which an ANSI reader sees as the terminator). Fixed to the verified
// value; runtime-confirmed by the "REBARBANDINFOW: real rebar band insert" test below.
const RB_INSERTBAND_W: UINT = 0x040A; // WM_USER + 10 — insert a band (W form, commctrl.h)
// REBARBANDINFOW — one band descriptor (commctrl.h tagREBARBANDINFOW).
// VERIFIED (2026-07-16, tracker 01KXK2Q7B): field order matches MinGW commctrl.h tagREBARBANDINFOW
// exactly through `cxHeader`. The real header adds a Vista+ trailing `rcChevronLocation`+`uChevronState`
// pair we don't declare — genuinely SAFE (unlike TVINSERTSTRUCTW/LVCOLUMNW/LVITEMW's mask-gated safety):
// this struct DOES carry `cbSize`, the field this whole family of Win32 structs uses to let a caller
// pass an intentionally-smaller, older-shaped struct — `@sizeOf(REBARBANDINFOW)` here is a valid, legal
// "V3-sized" struct, not an accidental truncation. Functionally round-tripped on real Windows (RB_
// INSERTBAND_W + RB_GETBANDCOUNT) — see "REBARBANDINFOW + RB_INSERTBAND_W…" below.
// Size field: cbSize is the struct size (version guard). Fields present up to _WIN32_IE >= 0x0400.
const REBARBANDINFOW = extern struct {
    cbSize: UINT = @sizeOf(REBARBANDINFOW), // size sentinel (version guard)
    fMask: UINT = 0, // which fields below are valid (RBIM_* flags)
    fStyle: UINT = 0, // band style (RBBS_* flags)
    clrFore: DWORD = 0, // foreground color (unused when RBIM_COLORS not set)
    clrBack: DWORD = 0, // background color (unused when RBIM_COLORS not set)
    lpText: ?[*:0]u16 = null, // band caption (RBIM_TEXT; null = no label)
    cch: UINT = 0, // lpText length in chars (RBIM_TEXT)
    iImage: i32 = -1, // image-list index (-1 = none; RBIM_IMAGE not set here)
    hwndChild: HWND = null, // the child HWND to embed (RBIM_CHILD)
    cxMinChild: UINT = 0, // minimum child width in px (RBIM_CHILDSIZE)
    cyMinChild: UINT = 0, // minimum child height in px (RBIM_CHILDSIZE)
    cx: UINT = 0, // current/ideal band width (RBIM_SIZE)
    hbmBack: ?*anyopaque = null, // background bitmap (unused; keep field so the struct is the header size)
    wID: UINT = 0, // band id (unused — we identify bands by index)
    cyChild: UINT = 0, // initial child height (RBIM_CHILDSIZE; 0 = let the rebar decide)
    cyMaxChild: UINT = 0,
    cyIntegral: UINT = 0, // step by which child grows (RBIM_CHILDSIZE; 0 = unrestricted)
    cxIdeal: UINT = 0, // ideal band width (RBIM_IDEALSIZE; advisory, for the gripper)
    lParam: LPARAM = 0, // application-defined value
    cxHeader: UINT = 0, // header width; 0 = default
};
// ICC_COOL_CLASSES: register the ReBarWindow32 class (commctrl.h). Separate ICC flag from bar classes.
const ICC_COOL_CLASSES: DWORD = 0x0400; // commctrl.h — rebar (cool bar) class registration

// The rebar window class (REBARCLASSNAMEW, commctrl.h):
const cls_rebar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("ReBarWindow32"); // REBARCLASSNAME

// The owner-draw rasterization font + palette: the library's built-in 8×8 cell font + the dim VGA palette
// (`framebuffer.font8x8` / `default_palette`). A future backend can supply a fuller font; this is enough to
// draw a composite's box-drawing chrome + ascii text legibly. Cell size 8×8 ⇒ the px→cell grid divides by 8.
const od_font_base = prism.framebuffer.font8x8;

/// The owner-draw island font for `dpi`. The built-in 8x8 is a REFERENCE-DPI asset: at 225% an island
/// rendered 1:1 is a third the size of every OS-drawn control beside it. There is no higher-resolution
/// font to switch to, so the cell is replicated by an integer factor (`BitmapFont.scaled`) — the one
/// place in this backend where DPI is handled by magnification rather than by real re-rendering, and
/// it is honest about that: integer-only, so glyph edges stay crisp instead of resampled to mush.
///
/// The factor is the scale ROUNDED DOWN to an integer (96-143 -> 1x, 144-239 -> 2x, 240+ -> 3x): an
/// island slightly smaller than nominal reads as a dense panel, while one rounded UP overflows the slot
/// the host layout reserved for it.
/// A reference-DPI (96) device-pixel length at `dpi`, rounded to nearest, never collapsing a nonzero
/// length to 0. The `i32` twin of `PixelMetrics.scaledFor`'s per-field scaling, for the loose px
/// literals that are not part of the metric struct (a list column's cell→px scale, a rebar band's
/// ideal width).
fn scaleRefPx(v: i32, dpi: u16) i32 {
    const ref: i32 = prism.PixelMetrics.reference_dpi;
    if (dpi == prism.PixelMetrics.reference_dpi or v == 0) return v;
    const mag: i64 = if (v < 0) -@as(i64, v) else @as(i64, v);
    const scaled: i64 = @divTrunc(mag * @as(i64, dpi) + @divTrunc(ref, 2), ref);
    const out: i32 = @intCast(@max(1, @min(scaled, std.math.maxInt(i32))));
    return if (v < 0) -out else out;
}

fn odFontFor(dpi: u16) prism.framebuffer.BitmapFont {
    const k: u8 = @intCast(@max(1, @min(@as(u32, dpi) / prism.PixelMetrics.reference_dpi, 8)));
    return od_font_base.scaled(k);
}
const od_palette = &prism.framebuffer.default_palette;
const OD_MAX_PX = 4096 * 4096; // a sanity cap on a single owner-draw child's pixel buffer (16 MP)

// ── MENU (HMENU) — bar/popup builders + attach (winuser.h). ──────────────────────────────────────────
const MF_STRING: UINT = 0x00000000; // a text menu item
const MF_POPUP: UINT = 0x00000010; // the item opens a submenu (uIDNewItem is the submenu HMENU)
const MF_SEPARATOR: UINT = 0x00000800; // a separator line (uIDNewItem + lpNewItem ignored)
// ── ACCEL accelerator-table entry + flags (winuser.h). One ACCEL maps a key (with modifiers) to a
// command id; TranslateAcceleratorW posts WM_COMMAND(id) when the user presses the combo. We build one
// per top-level menu entry's mnemonic so Alt-<letter> opens the menu (matches USER32's own behaviour for a
// menu bar, made explicit here so it works even when the focus is on a child control that eats Alt).
const FVIRTKEY: u8 = 0x01; // ACCEL.key is a virtual-key code (not a char)
const FALT: u8 = 0x10; // the Alt modifier must be down
const ACCEL = extern struct {
    fVirt: u8, // modifier flags (FVIRTKEY | FALT | …)
    key: u16, // the virtual-key code (VK_*; for A–Z the VK == the ASCII uppercase letter)
    cmd: u16, // the command id posted as WM_COMMAND when the accelerator fires
};
const MAX_ACCELS = 32; // cap on accelerator entries (one per top-level menu mnemonic; plenty)

const MENU_ID_BASE: u16 = 0x8000; // menu command ids live at 0x8000+ — ABOVE the child-control id range
//   (child ids = widget index + 1, ≤ MAX_WIDGETS = 128), so menu + widget command ids never collide.
const MAX_MENU_COMMANDS = 256; // the menu-id table size (command leaves we can route); excess leaves drop

const SYNC_TIMER_ID: UINT_PTR = 1; // our reactive-sync tick (Window.startSync installs it)
const SYNC_TIMER_MS: UINT = 50; // ~20 Hz: cheap, and sync only touches controls flagged dirty
const COLOR_WINDOW: usize = 5; // window client-area background (white) — standard-control default
const COLOR_BTNFACE: usize = 15; // 3D face / dialog + panel background — the correct panel default
const IDC_ARROW: usize = 32512;
const DEFAULT_GUI_FONT: i32 = 17;
const GWLP_USERDATA: i32 = -21;
const MAX_WIDGETS = 128;

/// Pack two i16 range endpoints into the LPARAM TBM_SETRANGE expects (MAKELONG(min, max)).
fn makeLong(low: i32, high: i32) LPARAM {
    const lo: u32 = @as(u16, @bitCast(@as(i16, @intCast(low))));
    const hi: u32 = @as(u16, @bitCast(@as(i16, @intCast(high))));
    return @as(LPARAM, @intCast(lo | (hi << 16)));
}

// A realized widget: the control it came from, its child HWND, and its kind (for resize + WM_COMMAND).
// `owner_draw` marks a composite painted via the DIB-blit fallback (no native widget): it has no
// `WidgetKind` (the kind field is unused/`.label` placeholder), reflows by MoveWindow + an InvalidateRect
// repaint, and routes no WM_COMMAND. `od_data` is its heap `OwnerDrawData` (freed on teardown).
// `buddy_hwnd` is used by `.numericupdown`: `hwnd` is the buddy EDIT (for MoveWindow resize), and
// `buddy_hwnd` is the updown spinner HWND (auto-positioned by UDM_SETBUDDY; destroyed with `hwnd`).
const WidgetEntry = struct {
    control: *prism.Control,
    hwnd: HWND,
    kind: prism.WidgetKind,
    owner_draw: bool = false,
    od_data: ?*OwnerDrawData = null,
    buddy_hwnd: HWND = null, // companion HWND for multi-HWND controls (.numericupdown updown spinner)
    /// True when the control was created with BS_OWNERDRAW and the themed-draw path paints it (the
    /// spec.theme was non-null at realize time). WM_DRAWITEM routes to `paintThemedButton` for these.
    themed_draw: bool = false,
    /// True when this is a common control (tree/list) whose rows the NM_CUSTOMDRAW path themes (the
    /// spec.theme was non-null at realize time). WM_NOTIFY/NM_CUSTOMDRAW writes theme colors for these.
    themed_customdraw: bool = false,
    /// Cached theme pointer from realize time — used by WM_DRAWITEM (themed_draw) and NM_CUSTOMDRAW
    /// (themed_customdraw) to paint with the right colors.
    /// Lifetime: the theme pointed to must outlive the window (same contract as NativeWidget.theme).
    theme_ptr: ?*const prism.Theme = null,
    /// Tab-page index for the per-page HWND show/hide cache (01KW18210). −1 = not a tab-page widget;
    /// ≥ 0 = the page index this widget belongs to (set by `realizeTabPages`). On tab switch,
    /// `onTabSelChange` hides all entries whose `tab_page` differs from the new index and shows those
    /// that match — no destroy+recreate churn.
    tab_page: i16 = -1,
    /// True when this widget entry's HWND is a child of a rebar container HWND (not the top-level window).
    /// Rebar child toolbars are positioned by the rebar itself (band geometry); `relayout` skips their
    /// MoveWindow call to avoid clobbering the rebar's internal band layout.
    rebar_child: bool = false,
    /// For a themed `.table` (SysListView32): the HWND of its embedded SysHeader32 column-header band
    /// (fetched via LVM_GETHEADER at realize). `null` for every other kind. The NM_CUSTOMDRAW handler
    /// matches a header notification's `hwndFrom` against this so the header paints in the theme too.
    header_hwnd: HWND = null,
    /// Heap `ScrollHostData` for a `.scrollviewer` entry's GWLP_USERDATA (freed on teardown, mirroring
    /// `od_data`). `null` for every other kind.
    sh_data: ?*ScrollHostData = null,
    /// True when this widget entry's HWND is a child of a `.scrollviewer` scroll host (not the top-level
    /// window) — the ScrollViewer analog of `rebar_child`. Its OWN scroll-host entry destroys first (a
    /// lower `n_widgets` index, cascade-destroying every child HWND), so `destroyEntry` skips a SECOND
    /// `DestroyWindow` on these (already-dead) handles and only frees their own heap data, if any.
    scroll_child: bool = false,
};

// A menu leaf's recorded command: the action to run + its opaque ctx. The id it lives at is its index in
// the Window's `menu_cmds` table + MENU_ID_BASE, so a WM_COMMAND id ≥ MENU_ID_BASE indexes it directly.
const MenuCommand = struct { action: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque };

// A branch menu's on_open hook: the popup HMENU and the callback + ctx to fire when WM_INITMENUPOPUP
// reports that popup opening. Stored in Window.menu_opens parallel to menu_cmds (one entry per branch
// that set on_open; branches without an on_open are skipped).
const MenuOpenHook = struct { popup: HMENU, on_open: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque };
const MAX_MENU_OPENS = 64; // enough for deeply nested menus with on_open on every branch

// The neutral menu model the win32 bar builds from.
const menu_mod = prism.menu;

/// A do-nothing menu action — recorded for an action-less leaf so the table stays dense (the id still
/// indexes a valid entry; firing it is a no-op).
fn noopMenuAction(_: ?*anyopaque) void {}

// The standard child-control window classes.
const cls_static: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("STATIC");
const cls_button: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("BUTTON");
const cls_edit: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("EDIT");
const cls_progress: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_progress32");
const cls_combo: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("COMBOBOX");
const cls_listbox: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("LISTBOX");
const cls_trackbar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_trackbar32"); // TRACKBAR_CLASS
const cls_tab: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysTabControl32"); // WC_TABCONTROL
const cls_status: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_statusbar32"); // STATUSCLASSNAME

// Pixel layout metrics. Native widgets are placed in pixels, so the layout pass runs with a pixel
// `LayoutContext` (a control's `measure` returns pixel sizes) whose `textWidth` is REAL per-font GDI
// measurement (GetTextExtentPoint32W against the window's DEFAULT_GUI_FONT) and whose `line_height` is
// the font's tmHeight.
//
// MULTI-WINDOW: `LayoutContext.textWidthFn` takes an opaque `?*const anyopaque` context (the new
// protocol). The win32 backend passes a `*const WinMeasureCtx` so each window carries its own font
// metrics with no module-level globals shared between windows. The font is primed once per `present`
// and stored in `Window.measure_ctx` (on-stack in the window object). See `LayoutContext` in
// `core/layout.zig` for the protocol design.
const FALLBACK_CHAR_W: u16 = 8; // used only before `present` primes the GDI font (e.g. a stray measure)
const FALLBACK_CHAR_H: u16 = 20;

/// Per-window GDI font metrics. Stored in `Window.measure_ctx` and passed as `text_ctx` in the pixel
/// `LayoutContext` so each window carries independent metrics (no module-level globals between windows).
pub const WinMeasureCtx = struct {
    font: HFONT = null,
    line_h: u16 = FALLBACK_CHAR_H,
    char_w: u16 = FALLBACK_CHAR_W,
    // NOTE: `font` is always the STOCK DEFAULT_GUI_FONT, which the system owns — it must never be
    // DeleteObject'd, and there is nothing here to release. See `primeMeasureFont` for why no
    // per-DPI font is created.
};

/// Real GDI text width: reads the font from the `WinMeasureCtx` in `ctx`, gets a screen DC, selects
/// the font, measures the UTF-16 string, restores + releases. Falls back to the cell-approximation if
/// the font isn't primed yet or any GDI call fails.
fn gdiTextWidth(ctx: ?*const anyopaque, s: []const u8) u16 {
    const mc: *const WinMeasureCtx = if (ctx) |p| @ptrCast(@alignCast(p)) else return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    if (mc.font == null) return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    const dc = GetDC(null) orelse return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    defer _ = ReleaseDC(null, dc);
    const prev = SelectObject(dc, mc.font);
    defer _ = SelectObject(dc, prev); // restore the DC's original font
    var buf: [512]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(buf[0..], s) catch return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    if (n == 0) return 0;
    var sz: SIZE = undefined;
    if (GetTextExtentPoint32W(dc, &buf, @intCast(n), &sz) == 0) return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    return @intCast(@max(0, sz.cx));
}

// The win32 projection is the native/pixel projection, so its `LayoutContext` carries `PixelMetrics`:
// each control's `measure` then sizes its OWN slot via `ctx.nativeControlH`/`nativeIndicatorH` (the bevel
// stroke + interior padding added on top of the font line height — the "sliver button"/"combo overflows
// the control below it" fix), instead of the backend smearing a flat chrome pad across every kind. The
// `PixelMetrics{}` defaults ARE the Win9x/USER32 dimensional literals (bevel_width=2, control_pad=4,
// checkbox_box_px=13, …) — exactly the chrome a native common-control draws — so the win32 backend always
// supplies them; the cell projection leaves `.pixel` null and is untouched.
//
// (Supersedes the old flat `CONTROL_CHROME_PX` line-height pad: once `LayoutContext.pixel` gave measure
// per-control chrome, the flat pad DOUBLE-counted on every bevel control (button/checkbox/combo/…). Bare
// `line_height = mc.line_h` is also the semantically correct value — chrome is a control's concern, not a
// smear on the font's line height.)
/// The reference (96-dpi) metric set. Never used for layout directly any more — each window
/// scales it into `Window.pixel_metrics` for its own DPI. Kept as the single source the scale
/// derives from, and as what the host-unit tests pin against.
const win32_pixel_metrics: prism.PixelMetrics = .{};

// ── DPI (Per-Monitor V2) ────────────────────────────────────────────────────────────────────────────
// Resolved at RUNTIME through GetProcAddress, never as link-time `extern "user32"` imports: these three
// arrived in Windows 10 1607, and a static import of a missing symbol makes the whole module fail to
// LOAD on anything older — turning "this window is blurry on an old OS" into "prism_c.dll will not
// load". Absent ⇒ every call site falls back to the 96-dpi path that shipped before this, which is
// exactly the old behavior.
const DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: DpiAwarenessContext = @ptrFromInt(@as(usize, @bitCast(@as(isize, -4))));

extern "kernel32" fn GetProcAddress(HINSTANCE, [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn LoadLibraryA([*:0]const u8) callconv(.winapi) HINSTANCE;

const GetDpiForWindowFn = *const fn (HWND) callconv(.winapi) UINT;
const DpiAwarenessContext = *anyopaque;
const SetThreadDpiAwarenessContextFn = *const fn (?DpiAwarenessContext) callconv(.winapi) ?DpiAwarenessContext;

var dpi_api_resolved = false;
var pGetDpiForWindow: ?GetDpiForWindowFn = null;
var pSetThreadDpiAwarenessContext: ?SetThreadDpiAwarenessContextFn = null;

fn resolveDpiApi() void {
    if (dpi_api_resolved) return;
    dpi_api_resolved = true;
    const u32dll = LoadLibraryA("user32.dll");
    if (u32dll == null) return;
    if (GetProcAddress(u32dll, "GetDpiForWindow")) |p| pGetDpiForWindow = @ptrCast(p);
    if (GetProcAddress(u32dll, "SetThreadDpiAwarenessContext")) |p| pSetThreadDpiAwarenessContext = @ptrCast(p);
}

/// This window's DPI, or the 96 reference when the OS is too old to say. Every pixel length the backend
/// budgets is scaled against this (`PixelMetrics.scaledFor`), and the font is created at it.
fn dpiForWindow(hwnd: HWND) u16 {
    resolveDpiApi();
    if (pGetDpiForWindow) |f| {
        const d = f(hwnd);
        if (d != 0) return @intCast(d);
    }
    return prism.PixelMetrics.reference_dpi;
}

/// Make the CALLING THREAD Per-Monitor-V2 aware for the duration of a window's life, returning the
/// previous context so the caller can restore it. Scoped to the thread, NOT the process, deliberately:
/// prism is a LIBRARY, and `SetProcessDpiAwarenessContext` would silently re-scale a host application's
/// own windows as a side effect of opening a prism one. A window's awareness is fixed at CreateWindowEx
/// time from the thread context, so bracketing creation is enough to make the window itself PMv2.
///
/// PMv2 (not V1) is what buys the parts prism does not implement itself: the OS scales the non-client
/// area (title bar, system menu) and comctl32 v6 common controls — which is most of what `realize`
/// creates — and each top-level window gets its own DPI rather than the primary monitor's.
fn enterPerMonitorV2() ?DpiAwarenessContext {
    resolveDpiApi();
    if (pSetThreadDpiAwarenessContext) |f| {
        const prev = f(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        if (debug_layout) std.debug.print("[dpi] SetThreadDpiAwarenessContext(PMv2) resolved=yes prev={?*}\n", .{prev});
        return prev;
    }
    if (debug_layout) std.debug.print("[dpi] SetThreadDpiAwarenessContext UNRESOLVED — window stays DPI-unaware\n", .{});
    return null;
}

fn restoreDpiContext(prev: ?DpiAwarenessContext) void {
    if (prev == null) return;
    if (pSetThreadDpiAwarenessContext) |f| _ = f(prev);
}

/// Prime this window's GDI text metrics. Returns the STOCK DEFAULT_GUI_FONT — deliberately unmodified.
///
/// A stock HFONT is not a fixed pixel size: it carries a LOGFONT whose `lfHeight` is realized against
/// the DC it is selected into, and a DPI-AWARE thread's DC reports the real LOGPIXELSY. So once the
/// window is PMv2 (`enterPerMonitorV2`, held for the window's whole life) the stock font already comes
/// out at the right physical size and `GetTextMetricsW` already reports DPI-correct metrics — measured
/// at 216 dpi: line height 13 px unaware, 29 px aware, from the same stock object.
///
/// This replaced a version that read the stock LOGFONT, scaled `lfHeight` by dpi/96 and created its own
/// font. That DOUBLE-scaled — the manual factor and then the aware DC's — and measured 63 px where 29
/// was right. Recording it because the failure looks like the opposite bug (text far too large reads as
/// "the DPI fix overshot" rather than "the DPI fix was applied twice").
fn primeMeasureFont(hwnd: HWND) WinMeasureCtx {
    var mc = WinMeasureCtx{};
    mc.font = @ptrCast(GetStockObject(DEFAULT_GUI_FONT));
    if (mc.font == null) return mc;
    // The WINDOW's DC, not the screen's: on a multi-monitor setup with mixed scaling, GetDC(null) is
    // the PRIMARY monitor's, so a window living on a 216-dpi secondary would measure against the
    // primary's 96 and lay a small font into a large client. The window DC follows the window.
    const dc = GetDC(hwnd) orelse GetDC(null) orelse return mc;
    defer _ = ReleaseDC(hwnd, dc);
    const prev = SelectObject(dc, mc.font);
    defer _ = SelectObject(dc, prev);
    var tm: TEXTMETRICW = undefined;
    if (GetTextMetricsW(dc, &tm) != 0 and tm.tmHeight > 0) {
        mc.line_h = @intCast(tm.tmHeight);
        if (tm.tmAveCharWidth > 0) mc.char_w = @intCast(tm.tmAveCharWidth);
    }
    return mc;
}

// The pixel layout context is built per-`present` from the window's own `WinMeasureCtx`. `Grid.Track.
// fixed` is an ABSTRACT (cell) unit — `fixed = 12` means "12 character-cells wide", scaled to pixels by
// `unit_w`/`unit_h`. So unit_w = the font's average char width and unit_h = its line height (NOT 1 — that
// made a 12-cell label column 12 device pixels, ~2 chars, clipping cell-authored trees like the gallery).
fn layoutPx(mc: *const WinMeasureCtx, pm: *const prism.PixelMetrics) prism.LayoutContext {
    return .{
        .textWidthFn = gdiTextWidth,
        .text_ctx = mc,
        .line_height = mc.line_h,
        .unit_w = mc.char_w,
        .unit_h = mc.line_h,
        .pixel = pm, // native projection → per-control bevel/pad chrome in measure, SCALED to this window's DPI
        .statusbar_is_chrome = true, // msctls_statusbar32 CCS_BOTTOM auto-docks OUTSIDE the laid-out area — its in-tree slot collapses and layoutTree() shrinks the client rect by the LIVE bar height instead (the dead-band fix, 2026-08-14)
    };
}

/// Map a ProgressBar's 0.0–1.0 `value` onto the native PROGRESS_RANGE (clamped) for `PBM_SETPOS`.
fn progressPos(value: f32) usize {
    const v = @max(0.0, @min(1.0, value));
    return @intFromFloat(v * @as(f32, @floatFromInt(PROGRESS_RANGE)));
}

/// Map a normalized 0.0–1.0 value onto the trackbar's 0–TRACKBAR_MAX (clamped) for `TBM_SETPOS`.
fn trackbarPos(value: f32) i32 {
    const v = @max(0.0, @min(1.0, value));
    return @intFromFloat(v * @as(f32, @floatFromInt(TRACKBAR_MAX)));
}

/// Build a SCROLLINFO for a standalone SCROLLBAR from a normalized value∈[0,1] and thumb_ratio∈[0,1].
/// Range is always 0–SCROLLBAR_MAX; nPage = clamp(round(thumb_ratio * SCROLLBAR_MAX), 1, SCROLLBAR_MAX).
/// nPos is adjusted so the thumb stays within the effective travel [0, SCROLLBAR_MAX − nPage + 1].
fn scrollbarInfo(value: f32, thumb_ratio: f32) SCROLLINFO {
    const page_f = @max(1.0, @min(@as(f32, @floatFromInt(SCROLLBAR_MAX)), @round(thumb_ratio * @as(f32, @floatFromInt(SCROLLBAR_MAX)))));
    const page: UINT = @intFromFloat(page_f);
    // Effective travel = SCROLLBAR_MAX - nPage + 1; map value onto [0, travel].
    const travel = SCROLLBAR_MAX - @as(i32, @intCast(page)) + 1;
    const pos: i32 = if (travel <= 0) 0 else blk: {
        const v = @max(0.0, @min(1.0, value));
        break :blk @intFromFloat(@round(v * @as(f32, @floatFromInt(travel))));
    };
    return SCROLLINFO{
        .fMask = SIF_ALL,
        .nMin = 0,
        .nMax = SCROLLBAR_MAX,
        .nPage = page,
        .nPos = pos,
        .nTrackPos = 0,
    };
}

/// Normalize a raw SCROLLBAR position (from GetScrollInfo.nPos or HIWORD on thumb-track) back to [0,1].
/// Accounts for the effective travel = SCROLLBAR_MAX − nPage + 1 so value=1 means the thumb is at the end.
fn scrollbarNormalize(pos: i32, page: UINT) f32 {
    const travel = SCROLLBAR_MAX - @as(i32, @intCast(page)) + 1;
    if (travel <= 0) return 0.0;
    const clamped = @max(0, @min(pos, travel));
    return @as(f32, @floatFromInt(clamped)) / @as(f32, @floatFromInt(travel));
}

// ── OS theme bridge ──────────────────────────────────────────────────────────────────────────────────
// What win32 actually lets the app theme is NARROW: the window CLASS background brush (set at register
// time, drawn behind the client area) and any control the app owner-draws / handles WM_CTLCOLOR* for.
// STANDARD controls (BUTTON/EDIT/COMBOBOX/LISTBOX/trackbar/tab) draw THEMSELVES from the OS visual style
// + system colors — the app does NOT pick their text/fill colors without owner-draw (BS_OWNERDRAW etc.),
// which is out of this slice. So the honest contract: the window/panel bg follows COLOR_BTNFACE (done at
// class registration), and this bridge READS the OS system colors so a FUTURE owner-draw / themed-draw
// path can consult them. It does not push app colors INTO standard controls.

/// A system color read from `GetSysColor`: the raw 0x00BBGGRR plus its nearest match in prism's 16-color
/// `Color` palette (prism's cell `Color` is a 4-bit ANSI enum, not true-color, so a future themed-draw
/// path that paints cells uses `palette`; one that paints pixels can use the raw `r`/`g`/`b`).
pub const SysColor = struct {
    r: u8,
    g: u8,
    b: u8,
    palette: prism.Color,
};

/// Read `GetSysColor(index)` (a `COLOR_*` constant) into a `SysColor`. `index` is the raw COLOR_* value
/// (e.g. `COLOR_BTNFACE`). The OS returns 0x00BBGGRR.
pub fn sysColor(index: usize) SysColor {
    const raw = GetSysColor(@intCast(index));
    const r: u8 = @truncate(raw & 0xFF);
    const g: u8 = @truncate((raw >> 8) & 0xFF);
    const b: u8 = @truncate((raw >> 16) & 0xFF);
    return .{ .r = r, .g = g, .b = b, .palette = nearestPalette(r, g, b) };
}

/// Nearest of prism's 8 nameable ANSI colors (default excluded) to an RGB triple — a bit per channel
/// thresholded at mid-gray, which the 8 primaries partition cleanly (black/red/green/yellow/blue/
/// magenta/cyan/white). Coarse by design: the cell palette is 4-bit, so this is the best honest fit.
fn nearestPalette(r: u8, g: u8, b: u8) prism.Color {
    const hr = r >= 128;
    const hg = g >= 128;
    const hb = b >= 128;
    if (!hr and !hg and !hb) return .black;
    if (hr and !hg and !hb) return .red;
    if (!hr and hg and !hb) return .green;
    if (hr and hg and !hb) return .yellow;
    if (!hr and !hg and hb) return .blue;
    if (hr and !hg and hb) return .magenta;
    if (!hr and hg and hb) return .cyan;
    return .white;
}

// ── Themed owner-draw helpers (platform-free; definitions in win32_theme.zig) ──────────────────────
// Extracted to `win32_theme.zig` so the host-unit tests run under `zig build test` on any platform.
// Re-exported here so callers importing `prism_win32` see the same public API unchanged.
pub const ThemedButtonColors = win32_theme.ThemedButtonColors;
pub const colorToGdiRgb = win32_theme.colorToGdiRgb;
pub const themedButtonColors = win32_theme.themedButtonColors;

/// Paint a themed owner-draw button into `hdc` using the resolved `ThemedButtonColors`. Called from
/// `WM_DRAWITEM` when `themed_draw == true`. GDI-only; not host-testable (win32 is Windows-only).
/// Paints: background fill (FillRect) → top+left bevel lines (lit edge) → bottom+right bevel lines
/// (shadow edge) → centered label text (DrawTextW) → focus rect if focused (DrawFocusRect).
///
/// HOST-TEST RULING (task 01KWJDMS): the semantic/mapping logic (state → fill/text/bevel colors) lives
/// in `win32_theme.themedButtonColors` and is fully host-tested there. The rect arithmetic here
/// (r=right-1, b=bottom-1, 2-pixel bevel segments, InflateRect(-3,-3) for the focus rect) is too
/// trivial to extract independently. The GDI draw calls (FillRect/CreateSolidBrush/CreatePen/LineTo/
/// DrawTextW/DrawFocusRect) are win32-only with no pure-logic analog — verified on real Windows only.
/// `DRAWITEMSTRUCT` ABI is comptime-guarded (offsets/size) + runtime-tested ("DRAWITEMSTRUCT:" test).
fn paintThemedButton(hdc: HDC, rc: RECT, colors: ThemedButtonColors, focused: bool, text: []const u8) void {
    // 1. Fill the background.
    if (CreateSolidBrush(colors.fill)) |br| {
        _ = FillRect(hdc, &rc, br);
        _ = DeleteObject(br);
    }

    // 2. Draw the bevel border. Two-pixel bevel: outer and inner lines on two edges each.
    //    top + left edges: `border_light`; bottom + right edges: `border_dark`.
    const r = rc.right - 1;
    const b_edge = rc.bottom - 1;

    // top-left lit edge (outer then inner for a 2-pixel raised look)
    if (CreatePen(PS_SOLID, 1, colors.border_light)) |pen| {
        const prev = SelectObject(hdc, pen);
        _ = MoveToEx(hdc, rc.left, rc.top, null);
        _ = LineTo(hdc, r, rc.top); // top edge
        _ = MoveToEx(hdc, rc.left, rc.top, null);
        _ = LineTo(hdc, rc.left, b_edge); // left edge
        // inner pixel of the lit edge (1 pixel in from the outer)
        _ = MoveToEx(hdc, rc.left + 1, rc.top + 1, null);
        _ = LineTo(hdc, r - 1, rc.top + 1);
        _ = MoveToEx(hdc, rc.left + 1, rc.top + 1, null);
        _ = LineTo(hdc, rc.left + 1, b_edge - 1);
        _ = SelectObject(hdc, prev);
        _ = DeleteObject(pen);
    }
    // bottom-right shadow edge
    if (CreatePen(PS_SOLID, 1, colors.border_dark)) |pen| {
        const prev = SelectObject(hdc, pen);
        _ = MoveToEx(hdc, rc.left, b_edge, null);
        _ = LineTo(hdc, r, b_edge); // bottom edge
        _ = MoveToEx(hdc, r, rc.top, null);
        _ = LineTo(hdc, r, b_edge); // right edge
        // inner shadow pixel
        _ = MoveToEx(hdc, rc.left + 1, b_edge - 1, null);
        _ = LineTo(hdc, r - 1, b_edge - 1);
        _ = MoveToEx(hdc, r - 1, rc.top + 1, null);
        _ = LineTo(hdc, r - 1, b_edge - 1);
        _ = SelectObject(hdc, prev);
        _ = DeleteObject(pen);
    }

    // 3. Draw the label text centered in the button rect.
    _ = SetTextColor(hdc, colors.text);
    _ = SetBkMode(hdc, TRANSPARENT_BK);
    if (text.len != 0) {
        var wbuf: [512]u16 = undefined;
        if (toWide(&wbuf, text)) |wide| {
            var tr = rc;
            _ = DrawTextW(hdc, wide, @intCast(std.mem.len(wide)), &tr, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
        } else |_| {}
    }

    // 4. Draw the focus rectangle (a dotted rect inset 3px) when the button has keyboard focus.
    if (focused) {
        var fr = rc;
        _ = InflateRect(&fr, -3, -3);
        _ = DrawFocusRect(hdc, &fr);
    }
}

// ThemedItemColors + themedItemColors: definitions in win32_theme.zig (re-exported here).
pub const ThemedItemColors = win32_theme.ThemedItemColors;
pub const themedItemColors = win32_theme.themedItemColors;
// ThemedToolbar/Trackbar color helpers (re-exported from the pure, host-tested win32_theme module).
pub const ThemedToolbarColors = win32_theme.ThemedToolbarColors;
pub const themedToolbarColors = win32_theme.themedToolbarColors;
pub const ThemedTrackbarColors = win32_theme.ThemedTrackbarColors;
pub const themedTrackbarColors = win32_theme.themedTrackbarColors;

// Tooltip TTM_*/TOOLINFOW: definitions in win32_tooltip.zig (re-exported here so callers that already
// import `prism_win32` see the whole surface without a second import).
pub const TOOLINFOW = win32_tooltip.TOOLINFOW;
pub const trackToolInfo = win32_tooltip.trackToolInfo;

/// Read the `dwDrawStage` from an NM_CUSTOMDRAW lParam (every payload begins with NMCUSTOMDRAW), so the
/// dispatcher can branch on the stage before casting to the per-control payload struct.
fn stageOf(lp: LPARAM) DWORD {
    const base: *const NMCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
    return base.dwDrawStage;
}

/// Fill `rc` in `hdc` with a solid brush of GDI `color`. The trackbar + header themed custom-draw paths
/// have no color fields in their payload, so they paint surfaces directly. GDI-only; not host-testable.
fn fillRectColor(hdc: HDC, rc: RECT, color: u32) void {
    if (CreateSolidBrush(color)) |br| {
        var r = rc;
        _ = FillRect(hdc, &r, br);
        _ = DeleteObject(br);
    }
}

/// Theme a `ToolbarWindow32` custom-draw (NMTBCUSTOMDRAW). At prepaint ask for per-item callbacks; at
/// item-prepaint write the four button COLORREFs and return USECDCOLORS so the toolbar honors them.
/// `lp` is the WM_NOTIFY lParam (the live NMTBCUSTOMDRAW). GDI-touching → win32-only, not host-testable.
fn themeToolbarCustomDraw(th: *const prism.Theme, lp: LPARAM, stage: DWORD) LRESULT {
    switch (stage) {
        CDDS_PREPAINT => return CDRF_NOTIFYITEMDRAW,
        CDDS_ITEMPREPAINT => {
            const cd: *NMTBCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
            const colors = themedToolbarColors(th);
            cd.clrText = colors.text;
            cd.clrBtnFace = colors.btn_face;
            cd.clrBtnHighlight = colors.btn_highlight;
            cd.clrHighlightHotTrack = colors.hot_track;
            // USECDCOLORS makes the toolbar use our clr* fields; HILITEHOTTRACK uses clrHighlightHotTrack.
            return CDRF_NEWFONT | TBCDRF_USECDCOLORS | TBCDRF_HILITEHOTTRACK;
        },
        else => return CDRF_DODEFAULT,
    }
}

/// Theme an `msctls_trackbar32` custom-draw. The payload is the bare NMCUSTOMDRAW (no color fields), so
/// we FillRect the channel + thumb parts ourselves (dwItemSpec names the part) and SKIPDEFAULT those;
/// the tick gutter falls through. `lp` is the live NMCUSTOMDRAW. GDI-touching → win32-only.
fn themeTrackbarCustomDraw(th: *const prism.Theme, lp: LPARAM, stage: DWORD) LRESULT {
    switch (stage) {
        CDDS_PREPAINT => return CDRF_NOTIFYITEMDRAW,
        CDDS_ITEMPREPAINT => {
            const cd: *const NMCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
            const colors = themedTrackbarColors(th);
            switch (cd.dwItemSpec) {
                TBCD_CHANNEL => {
                    fillRectColor(cd.hdc, cd.rc, colors.channel);
                    return CDRF_SKIPDEFAULT;
                },
                TBCD_THUMB => {
                    fillRectColor(cd.hdc, cd.rc, colors.thumb);
                    return CDRF_SKIPDEFAULT;
                },
                else => return CDRF_DODEFAULT, // tics: leave to the control
            }
        },
        else => return CDRF_DODEFAULT,
    }
}

/// Theme a `SysHeader32` (the listview column-header band) custom-draw. The payload is the bare
/// NMCUSTOMDRAW: at item-prepaint we FillRect the header-cell background, set the text fg/bg, and return
/// CDRF_NEWFONT so the control draws its label text in our colors. A header is non-selectable, so it uses
/// the unselected-row surface (`themedItemColors(theme, false)`). `lp` is the live NMCUSTOMDRAW. win32-only.
fn themeHeaderCustomDraw(th: *const prism.Theme, lp: LPARAM) LRESULT {
    const cd: *const NMCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
    switch (cd.dwDrawStage) {
        CDDS_PREPAINT => return CDRF_NOTIFYITEMDRAW,
        CDDS_ITEMPREPAINT => {
            const colors = themedItemColors(th, false); // fg-on-bg surface (a header isn't a selection)
            fillRectColor(cd.hdc, cd.rc, colors.text_bk);
            _ = SetTextColor(cd.hdc, colors.text);
            _ = SetBkColor(cd.hdc, colors.text_bk);
            _ = SetBkMode(cd.hdc, TRANSPARENT_BK);
            return CDRF_NEWFONT;
        },
        else => return CDRF_DODEFAULT,
    }
}

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("PrismWindow");
var class_registered = false;

// ── Popup-family native mapping (ContextMenu / Popup / CompletionPopup) — shared plumbing ────────────
// The "popup" controls (a right-click menu, a generic flyout, an autocomplete dropdown) share one
// problem: an OS-owned SURFACE placed relative to an anchor, dismissed when the user's attention leaves
// it. They are NOT opened by a host calling a `show*` method any more — an entry in the tree's
// `OverlayLayer` is what opens one, and `Window.reconcileOverlay` realizes it (01M28MT3F,
// rendering-projections.md §3a); what follows is the machinery that reconcile calls.
//
// ContextMenu gets its surface for free — USER32's own `TrackPopupMenuEx` owns a popup HWND, dismiss and
// focus — so it needs no shell: `runPendingOsMenu` builds an HMENU cascade straight off the control's own
// `items`/`sub_items` (mirroring `Window.appendItems`'s menu-bar builder) and cap-gates each leaf.
// win32 has no generic "float a control" primitive, so every other kind shares ONE hand-rolled owned
// `WS_POPUP` SHELL: one small window class (`cls_popup_shell`), created once per control instance (cached
// in `Window.popup_shells`, keyed by the control's pointer) and repositioned/reused on subsequent opens,
// torn down in `Window.deinit`. The shell's WndProc handles the VIEW-originated closes (`WA_INACTIVE`,
// Escape in an activating shell) and a completion listbox's `LBN_DBLCLK` choice — each of which runs the
// control's own model step and then removes the ENTRY, never hides a window behind a still-open model.
// What is INSIDE the shell differs by kind (an arbitrary child subtree realized by the main tree's rule;
// one native LISTBOX for a completion popup) and lives in the per-kind realization step.

const MAX_CM_ITEMS = 128; // a ContextMenu cascade's flat native command-id space (ALL depths share it —
// TrackPopupMenu returns one flat id regardless of submenu nesting, same as the menu bar's `menu_cmds`).
const MAX_CM_POPUPS = 64; // cascade popup HMENUs in one tracked menu (one per branch row, all depths)

/// `id_map` entry: the original `Item` (for its label/action) paired with its EFFECTIVE cap — the result
/// of walking `attenuateChildCap` down every enclosing cap-carrying `sub_items` branch from the root to
/// this item (see `appendContextMenuItems`) — and WHERE it sits: the level HMENU that holds it and its
/// row index within that level's `items`. The reconcile maps a chosen command id back through those two
/// to the MODEL menu for that level and runs `ContextMenu.activate` there (§3a item 4: "a backend never
/// re-implements a control's model step"); the effective cap is the fail-closed recheck that survives
/// even when no model level was folded back.
const IdEntry = struct {
    item: *const prism.ContextMenuItem,
    cap: prism.Cap,
    owner: HMENU,
    row: usize,
};

/// One cascade popup HMENU and where it hangs: the level that holds its branch row, and that row's index.
/// `WM_INITMENUPOPUP` hands us only the popup being opened, so this is how the reconcile knows WHICH
/// branch of WHICH model level the OS just entered (§3a item 7's cascade fold-back).
const PopupSite = struct { popup: HMENU, owner: HMENU, row: usize };

/// A tracked level: the native HMENU and the MODEL `ContextMenu` it projects. The root pair is recorded
/// when the menu opens; each cascade level is recorded when `WM_INITMENUPOPUP` runs the model's own
/// `openSubmenu` and a child appears in the layer.
const MenuLevel = struct { hmenu: HMENU, cm: *prism.ContextMenu };

/// Everything one `TrackPopupMenuEx` call needs to stay tied to its model while the OS owns the
/// interaction. It lives on the stack frame that runs the modal loop and is published on the `Window`
/// for that frame's duration, because `WM_MENUSELECT`/`WM_INITMENUPOPUP` arrive on the OWNER window's
/// procedure DURING the blocking call — the reconcile has no other way to reach them.
const OsMenuSession = struct {
    root: *prism.ContextMenu,
    id_map: [MAX_CM_ITEMS]?IdEntry = [_]?IdEntry{null} ** MAX_CM_ITEMS,
    next_id: u16 = 1,
    n_popups: usize = 0,
    popups: [MAX_CM_POPUPS]PopupSite = undefined,
    n_levels: usize = 0,
    levels: [MAX_CM_POPUPS + 1]MenuLevel = undefined,

    fn recordPopup(self: *OsMenuSession, popup: HMENU, owner: HMENU, row: usize) void {
        if (self.n_popups >= self.popups.len) return; // a deeper cascade than we track: no fold-back for it
        self.popups[self.n_popups] = .{ .popup = popup, .owner = owner, .row = row };
        self.n_popups += 1;
    }
    fn siteOf(self: *const OsMenuSession, popup: HMENU) ?PopupSite {
        for (self.popups[0..self.n_popups]) |p| if (p.popup == popup) return p;
        return null;
    }
    fn recordLevel(self: *OsMenuSession, hmenu: HMENU, cm: *prism.ContextMenu) void {
        for (self.levels[0..self.n_levels]) |*l| if (l.hmenu == hmenu) {
            l.cm = cm; // a re-opened branch reuses its HMENU; re-point it at the (reused) model child
            return;
        };
        if (self.n_levels >= self.levels.len) return;
        self.levels[self.n_levels] = .{ .hmenu = hmenu, .cm = cm };
        self.n_levels += 1;
    }
    fn levelOf(self: *const OsMenuSession, hmenu: HMENU) ?*prism.ContextMenu {
        for (self.levels[0..self.n_levels]) |l| if (l.hmenu == hmenu) return l.cm;
        return null;
    }
};

/// Append a ContextMenu's `items` into `hmenu` (preorder), mirroring `Window.appendItems`'s menu-bar
/// builder but for the cap-carrying `Item` model: a separator → `MF_SEPARATOR`; a branch → a
/// `CreatePopupMenu` recursed into (the cap-carrying `sub_items` if present, else the legacy
/// `menu_item.children` wrapped at PUBLIC — the SAME two-path fallback `ContextMenu.openSubmenu` uses) +
/// `MF_POPUP`; a leaf → `MF_STRING` with a fresh flat command id. Both leaf and branch entries are
/// `MF_GRAYED` when `caps` doesn't hold the item's EFFECTIVE cap.
///
/// `attenuate_against` is the eager-attenuation membrane. `TrackPopupMenu` gives no submenu-open callback
/// to re-derive `attenuateChildCap` lazily the way `ContextMenu.openSubmenu` does per-open, so this walks
/// the WHOLE `sub_items` tree eagerly at build time instead: `null` at the top level (an item's own
/// declared `.cap` is used as-is, exactly like `ContextMenu.activate` on a root item — nothing to
/// attenuate against yet); `Some(parent_effective_cap)` when recursing into a branch's cap-carrying
/// `sub_items`, in which case each child's declared cap is attenuated against the BRANCH's own effective
/// cap (`ctxAttenuateChildCap`) before use — the same per-open chain `openSubmenu` performs, just computed
/// for every depth up front rather than one level at a time as the user navigates. The legacy
/// `menu_item.children` fallback stays un-attenuated (`null`), matching `openSubmenu`'s PUBLIC-open legacy
/// path (their `.cap` is always `PUBLIC`, so attenuation would be a no-op anyway).
///
/// A branch's own popup header is now grayed too (parity with `openSubmenu`'s `caps.has(it.cap)` entry
/// gate) — closes the one path where an unauthorized branch's children could otherwise be *reached* in the
/// native tree even though each child's own cap was still individually enforced.
///
/// `session.id_map[id-1]` records the leaf's `Item` pointer, its EFFECTIVE cap and its SITE (level HMENU
/// + row index) so the reconcile can map the chosen command id back to the model level and run
/// `ContextMenu.activate` there, re-checking the SAME attenuated cap (fail-closed, mirroring `activate`).
/// `session.popups` records each branch's popup HMENU against the row it hangs from, which is what
/// `WM_INITMENUPOPUP` needs to fold an OS-opened cascade back into the model (§3a item 7).
///
/// **Native position index == model item index, by construction.** Exactly one native entry is appended
/// per `Item`, separators included, in order — so `WM_MENUSELECT`'s position (which is all it gives for a
/// branch row) indexes `items` directly. A label that fails `toWide` is appended with an EMPTY label
/// rather than SKIPPED, which is what keeps that true: a skipped row used to shift every later row's
/// position and command id relative to the model, silently mis-firing the cascade fold-back and (before
/// it existed) leaving a hole in the id map.
///
/// **Residual deviation from the cell/pixel path** (a genuine Win32 API limitation, not an oversight):
/// `TrackPopupMenuEx` needs the complete `HMENU` cascade built before it can run, so the ENTIRE tree
/// (including branches an unauthorized viewer can't enter) is constructed and its labels live in the
/// native menu object for the duration of the call — the cell/pixel `openSubmenu` path, by contrast, never
/// materializes a child `ContextMenu` at all until the (authorized) open happens, so an unauthorized
/// branch's children are never represented in memory. Since every entry (leaf AND branch header) is still
/// individually cap-gated (`MF_GRAYED`) and re-checked on fire against its attenuated cap, this is a
/// structural label-presence difference, not an authority or invocation gap.
fn appendContextMenuItems(
    session: *OsMenuSession,
    hmenu: HMENU,
    items: []const prism.ContextMenuItem,
    attenuate_against: ?prism.Cap,
    caps: prism.CapSet,
) !void {
    var buf: [256]u16 = undefined;
    const empty = std.unicode.utf8ToUtf16LeStringLiteral("");
    for (items, 0..) |*it, row| {
        if (it.menu_item.isSeparator()) {
            _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, null);
            continue;
        }
        // A bad label still occupies its position (see the doc comment above): an empty entry, never a
        // skipped one, so native position == model index at every level.
        const label = toWide(&buf, it.menu_item.label) catch empty;
        // The membrane: attenuate this item's declared cap against its enclosing branch's effective cap
        // (null at the top level ⇒ used as-is, matching `activate`/`openSubmenu`'s root-item behavior).
        const effective_cap = if (attenuate_against) |parent_cap|
            prism.ctxAttenuateChildCap(parent_cap, it.cap)
        else
            it.cap;
        if (it.isBranch()) {
            const popup = CreatePopupMenu() orelse return error.CreateMenuFailed;
            session.recordPopup(popup, hmenu, row);
            if (it.sub_items.len > 0) {
                // Cap-carrying path: recurse with THIS branch's own effective cap as the next parent, so
                // the attenuation composes down arbitrarily deep nesting (same as `openSubmenu`'s chain).
                try appendContextMenuItems(session, popup, it.sub_items, effective_cap, caps);
            } else {
                // Legacy cap-agnostic children: wrap each as a PUBLIC Item, exactly as `openSubmenu` does.
                var wrapped: [prism.CTX_MAX_SUB_ITEMS]prism.ContextMenuItem = undefined;
                const n = @min(it.menu_item.children.len, wrapped.len);
                for (it.menu_item.children[0..n], 0..) |child_mi, i| wrapped[i] = .{ .menu_item = child_mi };
                try appendContextMenuItems(session, popup, wrapped[0..n], null, caps);
            }
            const branch_flags: UINT = MF_POPUP | MF_STRING | (if (caps.has(effective_cap)) 0 else MF_GRAYED);
            _ = AppendMenuW(hmenu, branch_flags, @intFromPtr(popup), label);
        } else {
            if (@as(usize, session.next_id) - 1 >= session.id_map.len) return error.MenuFull;
            const id = session.next_id;
            session.id_map[id - 1] = .{ .item = it, .cap = effective_cap, .owner = hmenu, .row = row };
            session.next_id += 1;
            const flags: UINT = MF_STRING | (if (caps.has(effective_cap)) 0 else MF_GRAYED);
            _ = AppendMenuW(hmenu, flags, id, label);
        }
    }
}

/// Which owned-window shell a `PopupShellEntry` hosts: `Popup`'s arbitrary child subtree, or
/// `CompletionPopup`'s native LISTBOX. Only one of `.popup`/`.completion` on `PopupShellData` is set,
/// matching this tag.
const PopupShellKind = enum { popup, completion };

/// Per-shell state stashed at `GWLP_USERDATA` on the shell HWND — lets `popupShellProc` (which only ever
/// gets an HWND from the OS) reach back to the ENTRY it realizes and to the `Window` that owns the layer.
/// Heap-allocated (one per shown Popup/CompletionPopup instance, via `page_allocator`), freed in
/// `Window.deinit`.
const PopupShellData = struct {
    /// The window whose overlay layer this surface realizes an entry of. A view-originated close has to
    /// reach the LAYER (§3a item 4), not just this HWND, and the OS hands the WndProc nothing but an HWND.
    win: *Window,
    /// The entry's control — the layer's identity for this surface (`OverlayLayer.remove` takes it).
    control: *prism.Control,
    kind: PopupShellKind,
    popup: ?*prism.Popup = null, // set when kind == .popup
    completion: ?*prism.CompletionPopup = null, // set when kind == .completion
    listbox_hwnd: HWND = null, // completion only: the native candidate-list child (routes LBN_DBLCLK)
    /// Does this shell take activation (§3a item 3)? False for every non-activating surface, which is
    /// what `WM_MOUSEACTIVATE` answers `MA_NOACTIVATE` to.
    activating: bool = false,
    /// WM_CHAR delivers UTF-16 code units; a supplementary-plane char arrives as two messages. The high
    /// half parks here until its partner folds both into one u21 — the same fold `Window.onChar` does for
    /// the top-level window, kept per shell so two surfaces cannot interleave into each other's pair.
    pending_high_surrogate: u16 = 0,
};

/// One open shell: the prism control it belongs to (the lookup key — `Popup.control`/`CompletionPopup.control`),
/// its shell HWND, and the heap `PopupShellData` GWLP_USERDATA points at (kept here too so `deinit`/the
/// message-loop filters don't need a GWLP_USERDATA round-trip for every lookup).
const PopupShellEntry = struct { control: *prism.Control, hwnd: HWND, data: *PopupShellData };
const MAX_POPUP_SHELLS = 16; // generous cap on concurrently-open Popup/CompletionPopup instances

/// One surface this window currently holds for one overlay entry (§3a Invariants: "each surface is
/// exactly one entry ... and no surface outlives its entry"). The reconcile diffs the held set against
/// the layer; `realization` is what it opened, so a close knows which primitive to end.
const ProjectedSurface = struct {
    control: *prism.Control,
    realization: overlay_plan.Realization,
};

const cls_popup_shell: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("prism_popup_shell");
var popup_shell_class_registered = false;

fn ensurePopupShellClassRegistered(hinst: HINSTANCE) void {
    if (popup_shell_class_registered) return;
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .lpfnWndProc = popupShellProc,
        .hInstance = hinst,
        .hCursor = LoadCursorW(null, @ptrFromInt(IDC_ARROW)),
        .hbrBackground = @ptrFromInt(COLOR_WINDOW + 1),
        .lpszClassName = cls_popup_shell,
    };
    if (RegisterClassExW(&wc) != 0) popup_shell_class_registered = true;
}

fn popupShellDataFrom(hwnd: HWND) ?*PopupShellData {
    const p = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (p == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(p)));
}

/// A VIEW-originated close of the entry this shell realizes (§3a item 4, "dismissal runs through the
/// model, both ways"): a shell losing activation, an Escape inside an activating shell. It removes the
/// ENTRY from the layer; the reconcile that follows hides the HWND. The view never hides a surface whose
/// entry is still in the layer, and a bare `remove` IS a whole close because open-state is overlay
/// membership for every consumer (01M28TBWV; §3a Invariants) — there is no flag beside it to clear.
///
/// This REPLACES the old `dismissPopupShell` (which hid the window and left the model open, so a Repl
/// went on routing every key to a popup nobody could see).
fn viewCloseShell(data: *PopupShellData) void {
    data.win.closeEntryFromView(data.control);
}

/// The popup shell's own WndProc.
///   * `WM_ACTIVATE(WA_INACTIVE)` — the shell lost activation (the user clicked elsewhere): a view close.
///   * `WM_MOUSEACTIVATE` — a non-activating surface (§3a item 3) refuses foreground so it can never
///     become a second key authority beside the model's; the click is still delivered.
///   * `WM_COMMAND(LBN_DBLCLK)` from the candidate LISTBOX — a POINTER CHOICE in a completion popup:
///     it drives the listbox's selection into the model and runs the control's OWN `accept()` (§3a item
///     2), then closes through the layer. The backend no longer re-implements the accept.
///   * `WM_KEYDOWN(VK_ESCAPE)` in an ACTIVATING shell — the OS gave this surface the keyboard, so Escape
///     arrives here rather than at the top-level `routeKey`: a view close.
/// Everything else defaults.
fn popupShellProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        WM_ACTIVATE => {
            const state: u16 = @truncate(wparam & 0xFFFF);
            if (state == WA_INACTIVE) {
                if (popupShellDataFrom(hwnd)) |d| viewCloseShell(d);
            }
            return 0;
        },
        WM_MOUSEACTIVATE => {
            if (popupShellDataFrom(hwnd)) |d| {
                if (!d.activating) return MA_NOACTIVATE;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_KEYDOWN => {
            if (popupShellDataFrom(hwnd)) |d| {
                if (d.activating) {
                    if (wparam == VK_ESCAPE) {
                        viewCloseShell(d);
                        return 0;
                    }
                    // Arrows generate no WM_CHAR, so map the VKs to the neutral `enix_term.Key` codes,
                    // exactly as the top-level window does for its own owner-draw composites.
                    const key: ?u21 = switch (wparam) {
                        VK_UP => prism.enix_term.Key.up,
                        VK_DOWN => prism.enix_term.Key.down,
                        VK_LEFT => prism.enix_term.Key.left,
                        VK_RIGHT => prism.enix_term.Key.right,
                        else => null,
                    };
                    if (key) |k| {
                        routeShellKey(d, k);
                        return 0;
                    }
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_CHAR => {
            // §3a item 3's tail: a shell that ACTIVATED holds the keyboard, and a key its native children
            // did not consume surfaces here. Route it to the ENTRY's own `on_key` — the one thing that
            // makes an owner-draw composite inside an activating shell typeable, and the same dispatch
            // the top-level window's `onChar` performs (a native child with focus gets its own WM_CHAR and
            // never bubbles here, so the two authorities still partition rather than fight).
            if (popupShellDataFrom(hwnd)) |d| {
                if (d.activating) {
                    if (shellFoldChar(d, @truncate(wparam))) |key| routeShellKey(d, key);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_COMMAND => {
            const notify: u16 = @truncate((wparam >> 16) & 0xFFFF);
            if (notify == LBN_DBLCLK) {
                if (popupShellDataFrom(hwnd)) |d| acceptCompletionChoice(d);
            }
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// One WM_CHAR code unit → a complete codepoint, or null while a surrogate pair is still half-delivered.
/// Mirrors `Window.onChar`; an unpaired half is dropped (malformed input, nothing sane to route).
fn shellFoldChar(data: *PopupShellData, cu: u16) ?u21 {
    if (cu >= 0xD800 and cu <= 0xDBFF) {
        data.pending_high_surrogate = cu;
        return null;
    }
    if (cu >= 0xDC00 and cu <= 0xDFFF) {
        const hi = data.pending_high_surrogate;
        data.pending_high_surrogate = 0;
        if (hi == 0) return null;
        return 0x10000 + ((@as(u21, hi) - 0xD800) << 10) + (@as(u21, cu) - 0xDC00);
    }
    data.pending_high_surrogate = 0; // any non-surrogate voids a dangling high half
    return cu;
}

/// Offer a key to the entry this shell realizes, then repaint it: an owner-draw composite hides its
/// internals from `children()` (a Repl's embedded Console), so neither a root flag nor a subtree walk can
/// see the keystroke's dirt — the same blindness `Window.routeKey` bridges by invalidating the known
/// target. A repaint on an ignored key is a wasted blit, not a bug.
fn routeShellKey(data: *PopupShellData, key: u21) void {
    const c = data.control;
    if (c.on_key) |h| _ = h(c, key);
    _ = InvalidateRect(data.win.shellHwndFor(c), null, 1);
}

/// A pointer choice in a completion popup's LISTBOX: move the OS's selection into the model, then run
/// the control's OWN `accept()` (which fires `on_accept` and latches `accepted`) and close through the
/// layer. The backend supplies only the fact the OS knows — WHICH row the pointer landed on.
fn acceptCompletionChoice(data: *PopupShellData) void {
    const cp = data.completion orelse return viewCloseShell(data);
    const lb = data.listbox_hwnd orelse return viewCloseShell(data);
    const sel = SendMessageW(lb, LB_GETCURSEL, 0, 0);
    if (sel != CB_ERR) { // CB_ERR == LB_ERR (shared -1 "no selection" sentinel, already defined above)
        const idx: usize = @intCast(sel);
        if (idx < cp.candidates.len) {
            cp.selected = idx;
            cp.accept(); // the control's own model step — never a backend copy of it (§3a Invariants)
        }
    }
    viewCloseShell(data);
}

// ── MessageBox: the neutral modal mapped onto the OS modal (MessageBoxW) ─────────────────────────────
const mb = prism.message_box;

/// Map the neutral `Buttons` set onto the MB_* button-style flag.
fn mbButtonFlag(b: mb.Buttons) UINT {
    return switch (b) {
        .ok => MB_OK,
        .ok_cancel => MB_OKCANCEL,
        .yes_no => MB_YESNO,
        .yes_no_cancel => MB_YESNOCANCEL,
    };
}
/// Map the neutral `Icon` severity onto the MB_ICON* flag (none ⇒ no icon).
fn mbIconFlag(i: mb.Icon) UINT {
    return switch (i) {
        .none => 0,
        .info => MB_ICONINFORMATION,
        .warning => MB_ICONWARNING,
        .err => MB_ICONERROR,
    };
}
/// Map the MessageBoxW ID* return onto the neutral `Result` (0 / unknown ⇒ `closed`).
fn mbResult(id: i32) mb.Result {
    return switch (id) {
        IDOK => .ok,
        IDCANCEL => .cancel,
        IDYES => .yes,
        IDNO => .no,
        else => .closed, // 0 = the call failed (e.g. out of resources) or an unrecognized id
    };
}

/// Show the OS modal for a neutral `message_box.Request` and return the neutral `Result`. `owner` is the
/// modal's parent window (so it disables the right window + centers on it), or `null` for an app-modal box
/// with no owner. This is the win32 backend's realization of the backend-neutral `messageBox` concept —
/// the SAME `Request` the cell renderer draws drives the OS modal here.
pub fn messageBox(owner: ?*Window, req: mb.Request) mb.Result {
    var title_buf: [256]u16 = undefined;
    var text_buf: [1024]u16 = undefined;
    const title = toWide(&title_buf, req.title) catch return .closed;
    const text = toWide(&text_buf, req.text) catch return .closed;
    const flags = mbButtonFlag(req.buttons) | mbIconFlag(req.icon);
    const hwnd: HWND = if (owner) |w| w.hwnd else null;
    return mbResult(MessageBoxW(hwnd, text, title, flags));
}

/// The baseline WndProc: the only message we handle is WM_DESTROY (window closed) → post WM_QUIT so the
/// message loop ends. Everything else (incl. WM_CLOSE → default destroy, paint, resize) is the OS
/// default. As the projection grows this dispatches commands/relayout to the bound tree.
fn wndProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        WM_DESTROY => {
            PostQuitMessage(0);
            return 0;
        },
        WM_SIZE => {
            // The client area changed ⇒ re-lay-out the tree and move the child widgets. (Before
            // `present` runs, USERDATA is null and we skip — the OS default suffices.)
            if (windowFromHwnd(hwnd)) |w| w.relayout();
            return 0;
        },
        WM_DPICHANGED => {
            // The window moved to a monitor with a different DPI, or the user changed the scale. Under
            // PMv2 this is the ONLY notice we get, and ignoring it leaves a window whose font, metric
            // budget and widget sizes all belong to the previous monitor.
            //
            // lParam is a RECT* the OS has already computed for us — the correct new window rect at the
            // new DPI. Microsoft's contract is that a PMv2 window ADOPTS it verbatim (not a rect of its
            // own devising), which is what keeps a drag across a monitor boundary from jumping.
            // HIWORD/LOWORD of wParam are the new Y/X dpi and are equal for every display Windows
            // supports today; `dpiForWindow` re-reads the authoritative value anyway.
            if (windowFromHwnd(hwnd)) |w| {
                const nr: *const RECT = @ptrFromInt(@as(usize, @bitCast(lparam)));
                _ = SetWindowPos(hwnd, null, nr.left, nr.top, nr.right - nr.left, nr.bottom - nr.top, SWP_NOZORDER | SWP_NOACTIVATE);
                w.reprimeForDpi();
            }
            return 0;
        },
        WM_COMMAND => {
            // LOWORD(wParam) is the command id, HIWORD(wParam) the notification code (0 for a menu/
            // accelerator; CBN_*/LBN_*/BN_* for a control notification). Menu + accelerator commands live at
            // MENU_ID_BASE+ (above the widget id range = widget index + 1, ≤ MAX_WIDGETS), so the two never
            // collide: route by range. A child widget activation (button click / checkbox toggle / combo or
            // listbox selection change) drives the bound control by verb; a menu/accelerator selection runs
            // the recorded MenuItem action.
            if (windowFromHwnd(hwnd)) |w| {
                const id: u16 = @truncate(wparam);
                const notify: u16 = @truncate(wparam >> 16);
                // A combobox dropping its list: raise it to the top of the sibling z-order so the legacy
                // (non-v6) dropdown paints OVER later-created siblings (e.g. a GroupBox below it) rather than
                // behind them. lParam is the combo's HWND; act only on the drop (it re-orders nothing else).
                if (notify == CBN_DROPDOWN) {
                    const combo: HWND = @ptrFromInt(@as(usize, @bitCast(lparam)));
                    if (combo != null) _ = SetWindowPos(combo, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
                if (id >= MENU_ID_BASE) w.onMenuCommand(id) else w.onCommand(id, notify);
            }
            return 0;
        },
        WM_NOTIFY => {
            // A common-control notification (lParam → NMHDR). We handle:
            //   • TCN_SELCHANGE    — tab strip user picked a different tab → drive the TabControl + rebuildBody.
            //   • UDN_DELTAPOS     — updown spinner about to step → drive the NumericUpDown value.
            //   • TVN_SELCHANGEDW  — SysTreeView32 selection changed → drive the prism TreeView cursor.
            //   • LVN_ITEMCHANGED  — SysListView32 item state changed → drive the prism TableView row cursor.
            // Everything else falls through to the OS default.
            if (windowFromHwnd(hwnd)) |w| {
                const nm: *const NMHDR = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (nm.code == NM_CUSTOMDRAW) {
                    // Themed common-control paint. Each native class carries its colors differently, so
                    // the protocol is dispatched by the realized control kind in `handleCustomDraw`.
                    return w.handleCustomDraw(nm.hwndFrom, lparam);
                }
                if (nm.code == TCN_SELCHANGE) {
                    w.onTabSelChange(nm.hwndFrom);
                    return 0;
                }
                if (nm.code == UDN_DELTAPOS) {
                    // UDN_DELTAPOS fires BEFORE the position changes: lParam → NMUPDOWN.
                    // hwndFrom is the msctls_updown32 spinner (no control id); look it up via buddy_hwnd.
                    // Apply the delta (iDelta is signed: +1 = up/increment, -1 = down/decrement) scaled by
                    // the control's nud_step and drive the NumericUpDown via setValue.
                    w.onNudDelta(nm.hwndFrom, lparam);
                    return 0; // return 0 to allow the position change (non-zero would reject it)
                }
                if (nm.code == TVN_SELCHANGEDW) {
                    w.onTreeSelChange(lparam);
                    return 0;
                }
                if (nm.code == LVN_ITEMCHANGED) {
                    w.onListItemChange(lparam);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_HSCROLL => {
            // A horizontal scroll event. Two sources share this message:
            //   • a horizontal trackbar (`.slider`) — lParam is the trackbar HWND, route to onSliderScroll.
            //   • a horizontal standalone scrollbar (`.scrollbar`) — lParam is the bar HWND,
            //     route to onScrollBarScroll (passes wparam for the scroll code + HIWORD track pos).
            // Route by the realized entry's `kind` so the two paths never mis-cast each other.
            if (windowFromHwnd(hwnd)) |w| {
                const bar: HWND = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (bar != null) {
                    if (w.widgetByHwnd(bar)) |e| {
                        switch (e.kind) {
                            .slider => w.onSliderScroll(bar),
                            .scrollbar => w.onScrollBarScroll(bar, wparam),
                            else => {},
                        }
                    }
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_VSCROLL => {
            // A vertical standalone scrollbar (`.scrollbar`) thumb moved. lParam = the bar's HWND.
            // (Vertical trackbars send WM_VSCROLL too, but we only create horizontal trackbars — TBS_VERT
            // is unused — so only a `.scrollbar` kind appears here.)
            if (windowFromHwnd(hwnd)) |w| {
                const bar: HWND = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (bar != null) {
                    w.onScrollBarScroll(bar, wparam);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_DRAWITEM => {
            // An owner-draw control needs painting. lParam → DRAWITEMSTRUCT. We only handle ODT_BUTTON
            // entries for controls that were realized with BS_OWNERDRAW (themed_draw == true). All other
            // owner-draw notifications fall through to the OS default (we don't owner-draw any other kind).
            if (windowFromHwnd(hwnd)) |w| {
                const dis: *const DRAWITEMSTRUCT = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (dis.CtlType == ODT_BUTTON) {
                    // Find the widget entry by HWND. If it's themed_draw, paint it; otherwise let the OS handle it.
                    if (w.widgetByHwnd(dis.hwndItem)) |e| {
                        if (e.themed_draw) {
                            if (e.theme_ptr) |th| {
                                const pressed = (dis.itemState & ODS_SELECTED) != 0;
                                const focused = (dis.itemState & ODS_FOCUS) != 0;
                                const disabled = (dis.itemState & ODS_DISABLED) != 0;
                                const colors = themedButtonColors(th, pressed, focused, disabled);
                                // Retrieve the label from the control's current widget descriptor.
                                const lbl: []const u8 = if (e.control.vtable.widget) |wfn| wfn(e.control).text else "";
                                paintThemedButton(dis.hDC, dis.rcItem, colors, focused, lbl);
                                return 1; // non-zero return = we handled it
                            }
                        }
                    }
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_TIMER => {
            // Our reactive-sync tick: fire the app's per-tick hook (socket drains, cadences), then push
            // any model changes (Signal-driven dirty controls, incl. the hook's own) to the HWNDs.
            if (wparam == SYNC_TIMER_ID) {
                if (windowFromHwnd(hwnd)) |w| {
                    if (w.on_tick) |tick| tick(w.tick_ctx);
                    w.sync();
                }
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_CHAR => {
            // Translated character input on the TOP-LEVEL window (a native child with focus gets its own
            // WM_CHAR and never bubbles here) → the focus ring, same codes as the terminal loop's ground
            // pass ('\r' Enter, 0x08 Backspace, '\t' Tab-cycles-focus, 0x1B Esc, printables).
            if (windowFromHwnd(hwnd)) |w| {
                w.onChar(@truncate(wparam));
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_KEYDOWN => {
            // Arrows only: they generate no WM_CHAR, so map the VKs to the neutral `enix_term.Key` codes
            // prism's controls already understand (Repl history nav, Console scroll). Everything else
            // falls through — TranslateMessage turns it into the WM_CHAR handled above.
            if (windowFromHwnd(hwnd)) |w| {
                const key: ?u21 = switch (wparam) {
                    VK_UP => prism.enix_term.Key.up,
                    VK_DOWN => prism.enix_term.Key.down,
                    VK_LEFT => prism.enix_term.Key.left,
                    VK_RIGHT => prism.enix_term.Key.right,
                    else => null,
                };
                if (key) |k| {
                    w.routeKey(k);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_INITMENUPOPUP => {
            // A popup menu (submenu) is about to be displayed. wparam = the popup's HMENU. Fire the
            // corresponding branch's on_open hook (a11y + binding notification — tells the ViewModel which
            // menu branch just opened, e.g. announce(ctx, "menu: File opened")), and — when this is a
            // TRACKED ContextMenu cascade — fold the OS's open into the MODEL (§3a item 7), so the
            // semantic face shows the cascade the human sees.
            if (windowFromHwnd(hwnd)) |w| {
                const popup: HMENU = @ptrFromInt(wparam);
                w.onMenuOpen(popup);
                w.onOsMenuPopup(popup);
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_MENUSELECT => {
            // The OS moved a tracked menu's highlight; fold it back into `ContextMenu.highlight` (§3a
            // item 7) — the semantic face reads the cursor from the MODEL.
            if (windowFromHwnd(hwnd)) |w| {
                const item: u16 = @truncate(wparam & 0xFFFF);
                const flags: u16 = @truncate((wparam >> 16) & 0xFFFF);
                w.onMenuSelect(item, flags, @ptrFromInt(@as(usize, @bitCast(lparam))));
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_PRISM_OPEN_OS_MENU => {
            // §3a item 5: the reconcile marked an entry projected and POSTED this, so `TrackPopupMenuEx`
            // enters its own modal loop from the top of the pump — never nested inside the handler, tick
            // or C callback whose mutation asked for it.
            if (windowFromHwnd(hwnd)) |w| w.runPendingOsMenu();
            return 0;
        },
        WM_LBUTTONDOWN => {
            // Native-mode pointer routing (M1.5 native side): a click on the parent window's client area
            // (i.e. NOT swallowed by a child HWND) is routed into the prism tree via `coords.windowClick`,
            // in the main tree's own unit: `layoutTree` arranges it in client pixels, so the click's pixels
            // hit-test it undivided. Owner-draw composite children route their OWN WM_LBUTTONDOWN in
            // `ownerDrawProc`; this handler covers any remaining parent-level click (empty areas between
            // native controls, the parent window itself). Caps set is empty — the native projection carries
            // no prism cap membrane; `invokeAction` enforces any per-action cap gate (Denied = no-op).
            if (windowFromHwnd(hwnd)) |w| {
                const p = coords.pointFromLParam(.host_px, lparam);
                // Light-dismiss FIRST (§3a item 4): a non-activating overlay surface never fires
                // `WA_INACTIVE`, so a click that misses every open entry is what closes it — through
                // the layer, never by hiding a window whose entry stays open.
                w.onOutsideClick();
                if (w.root) |root| _ = coords.windowClick(root, p, .{});
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn windowFromHwnd(hwnd: HWND) ?*Window {
    const p = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (p == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(p)));
}

/// A UTF-8 → null-terminated UTF-16 conversion into a caller buffer (Win32 `W` APIs take LPCWSTR).
fn toWide(buf: []u16, s: []const u8) ![*:0]const u16 {
    const n = try std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], s);
    buf[n] = 0;
    return buf[0..n :0].ptr;
}

/// Same as `toWide` but returns a MUTABLE `[*:0]u16` (TCITEMW.pszText is non-const in the header).
fn toWideMut(buf: []u16, s: []const u8) ![*:0]u16 {
    const n = try std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], s);
    buf[n] = 0;
    return buf[0..n :0].ptr;
}

/// Append each string in `items` to a list-bearing control via `add_msg` (CB_ADDSTRING for a combo,
/// LB_ADDSTRING for a listbox). A string that fails UTF-16 conversion is skipped (best-effort).
fn populateStrings(hwnd: HWND, add_msg: UINT, items: []const []const u8) void {
    var buf: [512]u16 = undefined;
    for (items) |item| {
        if (toWide(&buf, item)) |wide| {
            _ = SendMessageW(hwnd, add_msg, 0, @bitCast(@intFromPtr(wide)));
        } else |_| {}
    }
}

/// Insert one tab (a TCITEMW with TCIF_TEXT) per title into a SysTabControl32. Best-effort per title.
fn insertTabs(hwnd: HWND, titles: []const []const u8) void {
    var buf: [512]u16 = undefined;
    for (titles, 0..) |title, i| {
        if (toWideMut(&buf, title)) |wide| {
            var item = TCITEMW{ .mask = TCIF_TEXT, .pszText = wide };
            _ = SendMessageW(hwnd, TCM_INSERTITEMW, i, @bitCast(@intFromPtr(&item)));
        } else |_| {}
    }
}

/// Set a status bar's parts + each part's text from the prism `StatusBar`. `SB_SETPARTS` takes an array of
/// right-edge x-coordinates (the last = -1 means "extend to the bar's right edge"). The boundaries come
/// from `StatusBar.paneEdges` (honouring per-pane `widths`, else equal-share) against the bar's CURRENT
/// client width — so a `WM_SIZE` that re-runs this re-divides the panes. Then `SB_SETTEXTW` sets each
/// part's text. Panes beyond STATUS_MAX_PARTS are dropped (rare).
fn setStatusParts(hwnd: HWND, sb: *const prism.StatusBar) void {
    const panes = sb.panes;
    const n = @min(panes.len, STATUS_MAX_PARTS);
    if (n == 0) return;
    var rc: RECT = undefined;
    _ = GetClientRect(hwnd, &rc);
    const total: u16 = @intCast(@max(0, rc.right - rc.left));
    var pane_edges: [STATUS_MAX_PARTS]u16 = undefined;
    const m = sb.paneEdges(total, pane_edges[0..n]); // per-pane right edges (last == total)
    var edges: [STATUS_MAX_PARTS]i32 = undefined;
    for (0..m) |i| {
        edges[i] = if (i + 1 == m) -1 else @intCast(pane_edges[i]); // last part fills to the edge (-1)
    }
    _ = SendMessageW(hwnd, SB_SETPARTS, m, @bitCast(@intFromPtr(&edges)));
    var buf: [512]u16 = undefined;
    for (panes[0..m], 0..) |pane, i| {
        if (toWide(&buf, pane)) |wide| {
            _ = SendMessageW(hwnd, SB_SETTEXTW, i, @bitCast(@intFromPtr(wide)));
        } else |_| {}
    }
}

// ── owner-draw: a pixel child window that paints a composite control's cell render ───────────────────
// A composite control (`widget == null`, `vtable.owner_draw == true`) gets one of these children at its
// arranged rect. Its USERDATA holds a heap `OwnerDrawData{ *Control }`. On WM_PAINT we lay the control's
// OWN subtree out in island cells (client_px / cell), render it into a cell Surface, rasterize that to a
// 32bpp top-down DIB (the framebuffer's `0x00RRGGBB` == BI_RGB pixels), and SetDIBitsToDevice it into the
// client DC — so the composite appears in native mode as its cell rendering rasterized to pixels. The
// island layout is scoped (`coords.renderIsland`/`islandTarget`/`settleIsland`): the composite's own
// `rect` stays its slot in host pixels, and only its descendants live in island cells.
const OwnerDrawData = struct { control: *prism.Control };

/// Register the `PrismOwnerDraw` window class once (CS_HREDRAW|CS_VREDRAW so a resize triggers a full
/// repaint). No class background brush — we clear + paint the whole client area ourselves in WM_PAINT.
fn ensureOwnerDrawClass(hinst: HINSTANCE) void {
    if (ownerdraw_class_registered) return;
    const CS_HREDRAW: UINT = 0x0002;
    const CS_VREDRAW: UINT = 0x0001;
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .style = CS_HREDRAW | CS_VREDRAW,
        .lpfnWndProc = ownerDrawProc,
        .hInstance = hinst,
        .hCursor = LoadCursorW(null, @ptrFromInt(IDC_ARROW)),
        .hbrBackground = null, // we own all painting (WM_ERASEBKGND swallowed)
        .lpszClassName = cls_ownerdraw,
    };
    if (RegisterClassExW(&wc) != 0) ownerdraw_class_registered = true;
}

// WM_LBUTTONDOWN: left button down (winuser.h = 0x0201). Handled in the parent wndProc (host pixels,
// `coords.windowClick`) AND in the owner-draw child proc (island cells, `coords.islandTarget`). Same
// message and encoding (LOWORD/HIWORD of lParam = the RECEIVING window's client px x/y), two spaces.
const WM_LBUTTONDOWN: UINT = 0x0201;

/// The owner-draw child's WndProc: paint the bound control's cell render as a DIB on WM_PAINT; swallow
/// WM_ERASEBKGND (we clear in the paint); on WM_LBUTTONDOWN map the island pixel click to an island cell
/// and hit-test the composite's subtree in island cells — the DEEPEST child whose cell rect covers the
/// click gets `.invoke` (M1.5 native-side sub-cell hit-test; same cap-gated path as the Enix half).
/// A miss (click outside any child) falls back to invoking the composite root (top-level composites).
/// Everything else defaults.
fn ownerDrawProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        WM_ERASEBKGND => return 1, // claim it: our WM_PAINT clears + fills, so no flicker from a default erase
        WM_PAINT => {
            const data = ownerDrawDataFrom(hwnd);
            var ps: PAINTSTRUCT = .{};
            const hdc = BeginPaint(hwnd, &ps);
            defer _ = EndPaint(hwnd, &ps);
            if (data) |d| paintOwnerDraw(hwnd, hdc, d.control);
            return 0;
        },
        WM_LBUTTONDOWN => {
            // Sub-cell hit-test (M1.5 native side): the click's island pixel → its island cell (`od_font`'s
            // cell size), then the deepest child whose island rect covers it gets the invoke; a miss falls
            // back to the composite root (top-level composites: ContextMenu item, toggle composite).
            // `islandTarget` lays the island out itself, so a relayout since the last paint can't leave
            // the subtree in host pixels under the click.
            if (ownerDrawDataFrom(hwnd)) |d| {
                const cell = coords.islandCellFromPx(coords.pointFromLParam(.island_px, lparam), odFontFor(dpiForWindow(hwnd)));
                const target = coords.islandTarget(d.control, coords.islandGrid(islandClientSize(hwnd), odFontFor(dpiForWindow(hwnd))), cell);
                prism.invokeAction(target, .invoke, .{}) catch {};
            }
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn ownerDrawDataFrom(hwnd: HWND) ?*OwnerDrawData {
    const p = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (p == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(p)));
}

/// An owner-draw island HWND's client size, in island pixels.
fn islandClientSize(hwnd: HWND) coords.Size(.island_px) {
    var rc: RECT = undefined;
    _ = GetClientRect(hwnd, &rc);
    return coords.sizeFromExtent(.island_px, rc.right - rc.left, rc.bottom - rc.top);
}

// ── ScrollViewer native mapping (`.scrollviewer`, win32 P3 01KXK2Q6) — a scroll-host child window ──────
// A `.scrollviewer` control has no single win32 class to map to (there is no native "scrolled panel"
// class); the mapping instead hosts a plain custom-class child window with its OWN frame scrollbars
// (WS_HSCROLL|WS_VSCROLL) and re-parents the ScrollViewer's single child subtree under it — see
// `Window.realize`'s `.scrollviewer` branch, which reuses the Rebar kind's swapped-`self.hwnd` recursion
// verbatim. Because every descendant HWND is then a real child of this host, Windows clips them to its
// bounds for free, and "scrolling" is just repositioning them (`repositionScrollChildren`) — the flat-
// parented backend's only way to get native clip+scroll (every OTHER widget kind parents flat to the
// top-level window).

/// GWLP_USERDATA payload for a `.scrollviewer` scroll host: the bound ScrollViewer control (recovered via
/// `@fieldParentPtr` in `scrollHostProc`) plus a back-pointer to the owning `Window` — the WndProc is a
/// free function with only the HWND, unlike a `Window` method, so it needs this to reach `self.widgets[]`
/// and reposition realized children on a native scrollbar drag.
const ScrollHostData = struct { control: *prism.Control, window: *Window };

/// Register the `PrismScrollHost` window class once. Unlike `PrismOwnerDraw` this class paints nothing
/// itself (no CS_HREDRAW|CS_VREDRAW, no WM_PAINT override) — its child HWNDs cover the client area and
/// DefWindowProcW's default erase is enough. Background brush matches the top-level window's
/// (COLOR_BTNFACE) so an under-scrolled sliver reads as panel bg, not black.
fn ensureScrollHostClass(hinst: HINSTANCE) void {
    if (scrollhost_class_registered) return;
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .lpfnWndProc = scrollHostProc,
        .hInstance = hinst,
        .hCursor = LoadCursorW(null, @ptrFromInt(IDC_ARROW)),
        .hbrBackground = @ptrFromInt(COLOR_BTNFACE + 1),
        .lpszClassName = cls_scrollhost,
    };
    if (RegisterClassExW(&wc) != 0) scrollhost_class_registered = true;
}

/// The `.scrollviewer` scroll host's WndProc. WM_HSCROLL/WM_VSCROLL here are the window's OWN frame
/// scrollbar (WS_HSCROLL/WS_VSCROLL are STYLES on this HWND, not a child SCROLLBAR-class control), so they
/// arrive HERE directly rather than bubbling to a parent's WM_HSCROLL like the standalone `.scrollbar`
/// kind's `onScrollBarScroll` does. Drives the bound ScrollViewer's offset via `setScroll` (the same
/// reactive path a Signal write uses), commits the resolved position back to the native scrollbar
/// (SetScrollInfo), and repositions every realized child immediately (mirrors the standalone ScrollBar's
/// "push back immediately, don't wait for the next sync tick"). Everything else defaults.
///
/// GUESS-LIST: the discrete scroll-code arithmetic (LINEUP/DOWN/PAGEUP/DOWN/TOP/BOTTOM → new nPos) mirrors
/// `onScrollBarScroll`'s existing, working math for the standalone `.scrollbar` kind — transcribed, not
/// reinterpreted. Not yet exercised on a real Windows session (win32-only; no host test possible).
fn scrollHostProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        WM_HSCROLL, WM_VSCROLL => {
            const d = scrollHostDataFrom(hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            const sv: *prism.ScrollViewer = @fieldParentPtr("control", d.control);
            const bar: i32 = if (msg == WM_HSCROLL) SB_HORZ else SB_VERT;
            const code: u16 = @truncate(wparam);
            const hi: i32 = @intCast(@as(i16, @truncate(@as(isize, @bitCast(wparam >> 16)))));
            var si = SCROLLINFO{ .fMask = SIF_ALL };
            if (GetScrollInfo(hwnd, bar, &si) == 0) return DefWindowProcW(hwnd, msg, wparam, lparam);
            const travel_max: i32 = @max(0, si.nMax - @as(i32, @intCast(si.nPage)) + 1);
            const new_pos: i32 = switch (code) {
                SB_LINEUP => si.nPos - 1,
                SB_LINEDOWN => si.nPos + 1,
                SB_PAGEUP => si.nPos - @as(i32, @intCast(si.nPage)),
                SB_PAGEDOWN => si.nPos + @as(i32, @intCast(si.nPage)),
                SB_TOP => 0,
                SB_BOTTOM => travel_max,
                SB_THUMBTRACK, SB_THUMBPOSITION => hi,
                else => si.nPos, // SB_ENDSCROLL / unknown code → no change
            };
            const clamped: u16 = @intCast(@max(0, @min(new_pos, travel_max)));
            const new_x: u16 = if (bar == SB_HORZ) clamped else sv.scroll_x;
            const new_y: u16 = if (bar == SB_VERT) clamped else sv.scroll_y;
            sv.setScroll(new_x, new_y); // reactive: clamps + invalidates, the same path a Signal write uses
            var push = SCROLLINFO{ .fMask = SIF_POS, .nPos = clamped };
            _ = SetScrollInfo(hwnd, bar, &push, 1);
            d.window.repositionScrollChildren(hwnd, sv.scroll_x, sv.scroll_y);
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn scrollHostDataFrom(hwnd: HWND) ?*ScrollHostData {
    const p = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (p == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(p)));
}

/// Native SCROLLINFO for one axis of a `.scrollviewer` scroll host, in RAW units — unlike `scrollbarInfo`'s
/// [0,1]→SCROLLBAR_MAX normalization (needed there because the standalone ScrollBar/Slider model IS
/// normalized), ScrollViewer's own model already IS pixel/cell offsets, so `content`/`viewport`/`pos` pass
/// straight through. `nMax` is INCLUSIVE (the win32 convention: effective travel is nMax − nPage + 1), so
/// `nMax = content − 1` when content > 0. `pos` is clamped to `content` so a stale offset (content shrank
/// since the offset was last pushed) never exceeds the new range.
fn scrollHostRangeInfo(content: u16, viewport: u16, pos: u16) SCROLLINFO {
    const max: i32 = if (content > 0) @as(i32, content) - 1 else 0;
    return .{
        .fMask = SIF_RANGE | SIF_PAGE | SIF_POS,
        .nMin = 0,
        .nMax = max,
        .nPage = @max(@as(UINT, viewport), 1),
        .nPos = @intCast(@min(pos, content)),
    };
}

/// Paint `control`'s cell render into `hdc` (the child's client DC). Lays the control's subtree out in island
/// cells sized to the client area (px / cell), renders it into a transient cell Surface, rasterizes to a
/// top-down 32bpp DIB, and blits. Transient buffers come from `page_allocator` (Windows-only path) and are
/// freed before returning; on OOM (or a degenerate size) it clears to the window bg and returns (no crash).
fn paintOwnerDraw(hwnd: HWND, hdc: HDC, control: *prism.Control) void {
    const od_font = odFontFor(dpiForWindow(hwnd));
    var rc: RECT = undefined;
    _ = GetClientRect(hwnd, &rc);
    const px = coords.sizeFromExtent(.island_px, rc.right - rc.left, rc.bottom - rc.top);
    const w_px: u32 = px.w;
    const h_px: u32 = px.h;
    // Always clear first (so a smaller-than-rect surface leaves a clean bg, and OOM still looks intentional).
    if (CreateSolidBrush(GetSysColor(@intCast(COLOR_BTNFACE)))) |brush| {
        _ = FillRect(hdc, &rc, brush);
        _ = DeleteObject(brush);
    }
    if (w_px == 0 or h_px == 0 or @as(usize, w_px) * @as(usize, h_px) > OD_MAX_PX) return;

    const grid = coords.islandGrid(px, od_font);
    if (grid.w == 0 or grid.h == 0) return;

    const alloc = std.heap.page_allocator;
    var surface = prism.Surface.init(alloc, grid.w, grid.h) catch return;
    defer surface.deinit(alloc);

    // The control's OWN cell render, laid out in island cells; its host-pixel slot survives the paint.
    coords.renderIsland(control, grid, &surface);

    const npix = @as(usize, w_px) * @as(usize, h_px);
    const pixels = alloc.alloc(u32, npix) catch return;
    defer alloc.free(pixels);
    @memset(pixels, 0); // black behind any unwritten edge cells (rare; the bg fill already covered it)
    _ = prism.framebuffer.rasterizeToDib(&surface, pixels, w_px, h_px, od_font, od_palette);

    var bmi = BITMAPINFO{
        .bmiHeader = .{
            .biWidth = @intCast(w_px),
            .biHeight = -@as(i32, @intCast(h_px)), // top-down: our row 0 is the window top
        },
    };
    _ = SetDIBitsToDevice(hdc, 0, 0, w_px, h_px, 0, 0, 0, h_px, pixels.ptr, &bmi, DIB_RGB_COLORS);
}

// ── Incremental tree/table sync messages (commctrl.h) — used by `sync()`'s content diff ─────────────
// Standard literals (same TV_FIRST/LVM_FIRST + offset pattern as the realize-path constants above). The
// numeric values are well-known commctrl.h definitions; not host-testable (win32-only). CHECKED
// (2026-07-16, tracker 01KXK2Q7B) against Zig's bundled MinGW commctrl.h — all match exactly.
// LVM_GETITEMCOUNT is additionally runtime-confirmed by the real-Windows probe below (it isn't sync-
// path-only — the realize path also reads it); the rest of this block (the incremental diff path itself)
// isn't exercised by the probe this pass.
const TVM_DELETEITEM: UINT = TV_FIRST + 1; // 0x1101 — delete an item; hItem = TVI_ROOT/NULL deletes ALL
const TVM_GETNEXTITEM: UINT = TV_FIRST + 10; // 0x110A — navigate the tree (wParam = TVGN_* relationship)
const TVM_GETITEMW: UINT = TV_FIRST + 62; // 0x113E — read an item (we read TVIF_TEXT into our buffer)
const TVM_SETITEMW: UINT = TV_FIRST + 63; // 0x113F — update an item in place (we set TVIF_TEXT)
const TVGN_ROOT: WPARAM = 0x0000; // the first root item
const TVGN_NEXT: WPARAM = 0x0001; // the next sibling
const TVGN_PARENT: WPARAM = 0x0003; // the parent item
const TVGN_CHILD: WPARAM = 0x0004; // the first child
const TVIF_HANDLE: UINT = 0x0010; // mask bit: hItem identifies the target item for GET/SET
const TREE_SYNC_MAX = 512; // pre-order item cap for the in-place diff; over it → full rebuild fallback

const LVM_DELETEITEM: UINT = LVM_FIRST + 8; // 0x1008 — delete a row by index
const LVM_GETITEMCOUNT: UINT = LVM_FIRST + 4; // 0x1004 — current row count
const LVM_GETITEMTEXTW: UINT = LVM_FIRST + 115; // 0x1073 — read a row's subitem text into our buffer

/// Compare two NUL-terminated UTF-16 strings for equality (a null pointer compares equal only to null).
fn utf16EqlZ(a: ?[*:0]const u16, b: ?[*:0]const u16) bool {
    const pa = a orelse return b == null;
    const pb = b orelse return false;
    return std.mem.eql(u16, std.mem.sliceTo(pa, 0), std.mem.sliceTo(pb, 0));
}

/// Build a native SysTreeView32 forest from a `.tree` descriptor's flattened depth-tagged nodes. Walks the
/// pre-order list maintaining a parent stack indexed by depth: a node at depth d is inserted under the last
/// node seen at depth d-1 (TVI_ROOT for d=0). Best-effort per node (a UTF-16/insert failure skips it).
///
/// The visible-row index (0-based pre-order position) is stored in TVITEMW.lParam so that
/// TVN_SELCHANGEDW can recover the prism row index directly from `itemNew.lParam` without a
/// separate HTREEITEM→index table. This requires adding TVIF_LPARAM to the mask.
fn populateTree(hwnd: HWND, nodes: []const prism.TreeNodeDesc) void {
    var parents: [TREE_MAX_DEPTH]HTREEITEM = undefined;
    parents[0] = TVI_ROOT;
    var buf: [512]u16 = undefined;
    for (nodes, 0..) |node, row_idx| {
        const d = @min(node.depth, TREE_MAX_DEPTH - 1);
        const wide = toWideMut(&buf, node.label) catch continue;
        var item = TVINSERTSTRUCTW{
            .hParent = parents[d],
            .hInsertAfter = TVI_LAST,
            .item = .{
                .mask = TVIF_TEXT | TVIF_CHILDREN | TVIF_LPARAM,
                .pszText = wide,
                .cChildren = if (node.has_children) 1 else 0,
                .lParam = @intCast(row_idx), // row index for TVN_SELCHANGEDW cursor routing
            },
        };
        const h: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(hwnd, TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&item))))));
        // record this node as the parent for the next-deeper level (if any child follows in pre-order)
        if (d + 1 < TREE_MAX_DEPTH) parents[d + 1] = h;
    }
}

/// Build a native SysListView32 (report mode) from a `.table` descriptor: insert the columns, then a row
/// per data row (subitem 0 = LVM_INSERTITEMW, subitems 1..n = LVM_SETITEMTEXTW), and select `selected`.
fn populateTable(hwnd: HWND, cols: []const prism.ColumnDesc, rows: []const []const []const u8, selected: usize) void {
    const dpi = dpiForWindow(hwnd);
    var buf: [512]u16 = undefined;
    for (cols, 0..) |col, ci| {
        const wide = toWideMut(&buf, col.title) catch continue;
        var lvc = LVCOLUMNW{
            .mask = LVCF_FMT | LVCF_WIDTH | LVCF_TEXT | LVCF_SUBITEM,
            .fmt = 0, // LVCFMT_LEFT
            .cx = scaleRefPx(@as(i32, @intCast(col.width)) * LV_COL_PX_PER_UNIT, dpi),
            .pszText = wide,
            .iSubItem = @intCast(ci),
        };
        _ = SendMessageW(hwnd, LVM_INSERTCOLUMNW, ci, @bitCast(@intFromPtr(&lvc)));
    }
    for (rows, 0..) |row, ri| {
        // subitem 0 — insert the row with its first cell
        const first: []const u8 = if (row.len != 0) row[0] else "";
        const wide0 = toWideMut(&buf, first) catch continue;
        var lvi = LVITEMW{ .mask = LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = 0, .pszText = wide0 };
        _ = SendMessageW(hwnd, LVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&lvi)));
        // subitems 1..n — set each remaining column's cell text
        var ci: usize = 1;
        while (ci < cols.len and ci < row.len) : (ci += 1) {
            const wide = toWideMut(&buf, row[ci]) catch continue;
            var sub = LVITEMW{ .mask = LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = @intCast(ci), .pszText = wide };
            _ = SendMessageW(hwnd, LVM_SETITEMTEXTW, ri, @bitCast(@intFromPtr(&sub)));
        }
    }
    // select the descriptor's selected row (the row cursor) so the native + cell selections agree
    if (rows.len != 0 and selected < rows.len) {
        var st = LVITEMW{ .state = LVIS_SELECTED | LVIS_FOCUSED, .stateMask = LVIS_SELECTED | LVIS_FOCUSED };
        _ = SendMessageW(hwnd, LVM_SETITEMSTATE, selected, @bitCast(@intFromPtr(&st)));
    }
}

/// Delete the whole forest and rebuild it from `nodes` (the structural-change fallback for `syncTree`).
/// TVM_DELETEITEM with a NULL hItem removes every item; `populateTree` then re-inserts the new forest.
fn rebuildTree(hwnd: HWND, nodes: []const prism.TreeNodeDesc) void {
    _ = SendMessageW(hwnd, TVM_DELETEITEM, 0, 0); // NULL hItem ⇒ delete ALL items
    populateTree(hwnd, nodes);
}

/// Incrementally reconcile a realized SysTreeView32 with the model's flattened `nodes` (the `sync()` diff).
/// A native tree carries OS-owned state we must NOT clobber on a content tick — the selection, the focus,
/// and each branch's expand/collapse. So when the STRUCTURE is unchanged (same pre-order count + identical
/// per-node depth) we update only the labels that actually changed, in place (TVM_SETITEMW) — selection and
/// expansion survive untouched, and an unchanged label costs no redraw. A structural change (count or depth
/// differs, or the tree exceeds `TREE_SYNC_MAX`) falls back to `rebuildTree` (the prior clear+repopulate),
/// which is correct if heavier. Selection stays OS-driven either way (we never send TVM_SELECTITEM here).
fn syncTree(hwnd: HWND, nodes: []const prism.TreeNodeDesc) void {
    // Collect the live items in pre-order with their depth (a child has depth = parent+1), via TVGN_*.
    var items: [TREE_SYNC_MAX]HTREEITEM = undefined;
    var depths: [TREE_SYNC_MAX]u16 = undefined;
    var n: usize = 0;
    var cur: HTREEITEM = nextTreeItem(hwnd, TVGN_ROOT, null);
    var depth: u16 = 0;
    while (cur != null) {
        if (n >= TREE_SYNC_MAX) return rebuildTree(hwnd, nodes); // too large for the in-place path
        items[n] = cur;
        depths[n] = depth;
        n += 1;
        if (nextTreeItem(hwnd, TVGN_CHILD, cur)) |child| {
            cur = child;
            depth += 1;
            continue;
        }
        // No child: advance to the next sibling, climbing to a parent's sibling when a subtree ends.
        while (true) {
            if (nextTreeItem(hwnd, TVGN_NEXT, cur)) |sib| {
                cur = sib;
                break;
            }
            const par = nextTreeItem(hwnd, TVGN_PARENT, cur) orelse {
                cur = null;
                break;
            };
            cur = par;
            depth -|= 1;
        }
    }
    // Structural match? Count + every depth must agree (depth clamped the same way `populateTree` clamps).
    if (n != nodes.len) return rebuildTree(hwnd, nodes);
    for (nodes, 0..) |node, i| {
        if (depths[i] != @min(node.depth, TREE_MAX_DEPTH - 1)) return rebuildTree(hwnd, nodes);
    }
    // Same shape: update only the labels that changed, preserving selection + expansion.
    var buf: [512]u16 = undefined;
    var read: [512]u16 = undefined;
    for (nodes, 0..) |node, i| {
        const wide = toWideMut(&buf, node.label) catch continue;
        var get = TVITEMW{ .mask = TVIF_TEXT | TVIF_HANDLE, .hItem = items[i], .pszText = @ptrCast(&read), .cchTextMax = read.len };
        _ = SendMessageW(hwnd, TVM_GETITEMW, 0, @bitCast(@intFromPtr(&get)));
        if (utf16EqlZ(get.pszText, wide)) continue; // unchanged ⇒ no redraw
        var set = TVITEMW{ .mask = TVIF_TEXT | TVIF_HANDLE, .hItem = items[i], .pszText = wide };
        _ = SendMessageW(hwnd, TVM_SETITEMW, 0, @bitCast(@intFromPtr(&set)));
    }
}

/// One TVM_GETNEXTITEM navigation step: returns the item in `rel` (TVGN_*) relationship to `from` (null
/// for TVGN_ROOT), or null when there is none. Centralizes the LRESULT→HTREEITEM cast used by the walk.
fn nextTreeItem(hwnd: HWND, rel: WPARAM, from: HTREEITEM) HTREEITEM {
    const r = SendMessageW(hwnd, TVM_GETNEXTITEM, rel, @bitCast(@intFromPtr(from)));
    if (r == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(r)));
}

/// Incrementally reconcile a realized SysListView32 (report mode) with the model's `rows` (the `sync()`
/// diff). A listview's rows are flat, so this is a clean three-phase delta: UPDATE overlapping rows
/// cell-by-cell (read each cell with LVM_GETITEMTEXTW, push only the ones that changed), INSERT the new
/// trailing rows (mirrors `populateTable`'s row loop), and DELETE the removed trailing rows from the end.
/// Columns are set once at realize and not re-diffed here (a column-schema change is a structural rebuild,
/// a noted follow-on). Selection is left OS-driven — we never send LVM_SETITEMSTATE on a content tick.
fn syncTable(hwnd: HWND, cols: []const prism.ColumnDesc, rows: []const []const []const u8) void {
    const raw = SendMessageW(hwnd, LVM_GETITEMCOUNT, 0, 0);
    const old_count: usize = if (raw > 0) @intCast(raw) else 0;
    const new_count = rows.len;
    var buf: [512]u16 = undefined;
    var read: [512]u16 = undefined;
    // UPDATE — overlapping rows: push only the cells whose text actually changed.
    var ri: usize = 0;
    const overlap = @min(old_count, new_count);
    while (ri < overlap) : (ri += 1) {
        const row = rows[ri];
        var ci: usize = 0;
        while (ci < cols.len) : (ci += 1) {
            const cell: []const u8 = if (ci < row.len) row[ci] else "";
            const wide = toWideMut(&buf, cell) catch continue;
            var get = LVITEMW{ .iSubItem = @intCast(ci), .pszText = @ptrCast(&read), .cchTextMax = read.len };
            _ = SendMessageW(hwnd, LVM_GETITEMTEXTW, ri, @bitCast(@intFromPtr(&get)));
            if (utf16EqlZ(get.pszText, wide)) continue;
            var set = LVITEMW{ .mask = LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = @intCast(ci), .pszText = wide };
            _ = SendMessageW(hwnd, LVM_SETITEMTEXTW, ri, @bitCast(@intFromPtr(&set)));
        }
    }
    // INSERT — new trailing rows (mirrors populateTable's per-row insert + subitem fill).
    ri = old_count;
    while (ri < new_count) : (ri += 1) {
        const row = rows[ri];
        const first: []const u8 = if (row.len != 0) row[0] else "";
        const wide0 = toWideMut(&buf, first) catch continue;
        var lvi = LVITEMW{ .mask = LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = 0, .pszText = wide0 };
        _ = SendMessageW(hwnd, LVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&lvi)));
        var ci: usize = 1;
        while (ci < cols.len and ci < row.len) : (ci += 1) {
            const wide = toWideMut(&buf, row[ci]) catch continue;
            var sub = LVITEMW{ .mask = LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = @intCast(ci), .pszText = wide };
            _ = SendMessageW(hwnd, LVM_SETITEMTEXTW, ri, @bitCast(@intFromPtr(&sub)));
        }
    }
    // DELETE — removed trailing rows, from the end (so earlier indices stay stable during the loop).
    var k = old_count;
    while (k > new_count) : (k -= 1) {
        _ = SendMessageW(hwnd, LVM_DELETEITEM, k - 1, 0);
    }
}

/// Populate a ToolbarWindow32 with text-only push buttons from a slice of labels (one per child).
/// Each non-empty label becomes a TBBUTTON with `idCommand = base_id + i` so WM_COMMAND routes
/// clicks back to the right prism child. Empty labels are skipped (composites / no widget mapping).
/// TB_BUTTONSTRUCTSIZE MUST precede TB_ADDBUTTONS (gives comctl32 the struct size). Best-effort:
/// overlong labels are truncated to 255 UTF-16 code units; UTF-8 decode failures skip the button.
/// Returns the count of buttons actually added (≤ labels.len, capped at MAX_TB_REALIZE_BUTTONS).
fn populateToolbar(hwnd: HWND, labels: []const []const u8, base_id: i32) usize {
    // TB_BUTTONSTRUCTSIZE tells comctl32 the size of TBBUTTON (required before TB_ADDBUTTONS).
    _ = SendMessageW(hwnd, TB_BUTTONSTRUCTSIZE, @sizeOf(TBBUTTON), 0);
    var btns: [MAX_TB_REALIZE_BUTTONS]TBBUTTON = undefined;
    var n: usize = 0;
    // For text-only buttons we set iString to the literal UTF-16 pointer (TB_ADDSTRING alternative).
    // Use a static buffer per button; TB_ADDBUTTONS reads the pointers synchronously (safe on-stack).
    var label_bufs: [MAX_TB_REALIZE_BUTTONS][256]u16 = undefined;
    const cap = @min(labels.len, MAX_TB_REALIZE_BUTTONS);
    for (labels[0..cap]) |label| {
        if (label.len == 0) continue; // skip blanks (composite children with no widget text)
        const nb = std.unicode.utf8ToUtf16Le(label_bufs[n][0..255], label) catch continue;
        label_bufs[n][nb] = 0; // null-terminate
        btns[n] = TBBUTTON{
            .idCommand = base_id + @as(i32, @intCast(n)),
            .iString = @bitCast(@intFromPtr(&label_bufs[n])), // cast *u16 → isize for iString
        };
        n += 1;
    }
    if (n == 0) return 0;
    _ = SendMessageW(hwnd, TB_ADDBUTTONS, n, @bitCast(@intFromPtr(&btns)));
    return n;
}

/// Insert each toolbar child into the rebar as a REBARBANDINFOW band. `toolbars` is the array of
/// already-realized child ToolBar HWNDs (one per band) and `captions` are the band label strings.
/// Each band embeds its toolbar HWND as `hwndChild`; the rebar auto-sizes it. Best-effort per band.
/// VERIFIED (2026-07-16, tracker 01KXK2Q7B): REBARBANDINFOW layout confirmed against Zig's bundled
/// MinGW commctrl.h, and `RB_INSERTBAND_W` was found to be WRONG here — it held `RB_INSERTBANDA`'s
/// value (the ANSI message id), so a non-empty `captions[i]` would have rendered as 1-character
/// mojibake on real Windows (comctl32 reading our UTF-16 `lpText` as narrow chars). Fixed at the
/// constant's definition above; round-tripped for real by the "REBARBANDINFOW + RB_INSERTBAND_W…" test.
fn populateRebar(hwnd: HWND, toolbars: []const HWND, captions: []const []const u8) void {
    const dpi = dpiForWindow(hwnd);
    const n = @min(toolbars.len, captions.len);
    var lbl_buf: [128]u16 = undefined;
    for (0..n) |i| {
        const tb_hwnd = toolbars[i];
        if (tb_hwnd == null) continue;
        var band = REBARBANDINFOW{
            .fMask = RBIM_STYLE | RBIM_CHILD | RBIM_CHILDSIZE | RBIM_SIZE,
            .fStyle = RBBS_CHILDEDGE | RBBS_GRIPPERALWAYS,
            .hwndChild = tb_hwnd,
            .cxMinChild = 0, // let the toolbar set its own minimum
            .cyMinChild = 24, // sensible default in px (GUESS-LIST — measure from toolbar HWND follow-on)
            .cx = @intCast(scaleRefPx(200, dpi)), // initial ideal width in px at the reference dpi (user-resizable by the gripper)
        };
        // Set band caption if the label is non-empty.
        if (captions[i].len > 0) {
            if (toWideMut(&lbl_buf, captions[i])) |wide| {
                band.fMask |= RBIM_TEXT;
                band.lpText = wide;
                band.cch = @intCast(std.mem.len(wide));
            } else |_| {}
        }
        // Append (wParam = 0xFFFFFFFF = append at end).
        _ = SendMessageW(hwnd, RB_INSERTBAND_W, 0xFFFFFFFF, @bitCast(@intFromPtr(&band)));
    }
}

/// Map a `WidgetKind` to its USER32 window class + style. A `switch` with NO `else` arm: this is the
/// native projection's exhaustiveness guard — a future `WidgetKind` variant that nobody maps here is a
/// COMPILE error on the Windows cross-build (the only gate on this path), never a silent blank widget. The
/// realize-time population switch (checked/value/items/tree_nodes/…) is likewise else-less for the same
/// reason. Returns `{ class_name, style_dword }`.
fn mappedClass(kind: prism.WidgetKind) struct { [*:0]const u16, DWORD } {
    return switch (kind) {
        .label => .{ cls_static, WS_CHILD | WS_VISIBLE | SS_LEFT },
        .button => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON },
        .checkbox => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX },
        .edit => .{ cls_edit, WS_CHILD | WS_VISIBLE | WS_BORDER | ES_LEFT | ES_AUTOHSCROLL },
        // A multi-line EDIT (TextArea, 01KXK2Q77): the SAME "EDIT" class as `.edit`, distinguished by
        // style — ES_MULTILINE (multi-line + Enter-splits-a-line semantics), ES_AUTOVSCROLL + WS_VSCROLL
        // (scroll as the caret advances past the visible bottom), ES_WANTRETURN (Enter inserts a newline
        // rather than firing a dialog default button). Mirrors `.numericupdown` reusing `cls_edit` under a
        // DIFFERENT kind for the same reason: the win32 CLASS is shared, the STYLE + kind-specific
        // behavior are not.
        .textarea => .{ cls_edit, WS_CHILD | WS_VISIBLE | WS_BORDER | WS_VSCROLL | ES_LEFT | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN },
        .progress => .{ cls_progress, WS_CHILD | WS_VISIBLE },
        // A self-managing radio (mutual exclusion within its WS_GROUP run); BM_SETCHECK syncs it.
        .radio => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_AUTORADIOBUTTON | WS_GROUP },
        // A captioned 3D frame; the caption is the window text (spec.text).
        .group => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_GROUPBOX },
        // A horizontal slider; range + pos set after create (TBM_SETRANGE/SETPOS).
        .slider => .{ cls_trackbar, WS_CHILD | WS_VISIBLE | TBS_NOTICKS },
        // A non-editable dropdown; items added + selection set after create (CB_ADDSTRING/SETCURSEL).
        .combo => .{ cls_combo, WS_CHILD | WS_VISIBLE | CBS_DROPDOWNLIST | WS_VSCROLL },
        // A scrollable single-select row list; items added after create (LB_ADDSTRING).
        .listbox => .{ cls_listbox, WS_CHILD | WS_VISIBLE | WS_BORDER | LBS_NOTIFY | WS_VSCROLL },
        // A tab strip; one TCITEMW per page-title inserted after create.
        .tab => .{ cls_tab, WS_CHILD | WS_VISIBLE },
        // A bottom-docked status strip; parts + per-part text set after create (SB_SETPARTS/SETTEXTW).
        // CCS_BOTTOM auto-docks it to the window's bottom (the OS sizes it across the width), so its
        // arranged rect is advisory — the status bar ignores it and docks itself.
        .statusbar => .{ cls_status, WS_CHILD | WS_VISIBLE | SBARS_SIZEGRIP | CCS_BOTTOM },
        // A hierarchical node forest; the projected node tree is inserted after create (TVM_INSERTITEMW).
        .tree => .{ cls_treeview, WS_CHILD | WS_VISIBLE | WS_BORDER | TVS_HASBUTTONS | TVS_HASLINES | TVS_LINESATROOT },
        // A columned data grid in report mode; columns + rows inserted after create (LVM_INSERT*).
        .table => .{ cls_listview, WS_CHILD | WS_VISIBLE | WS_BORDER | LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS },
        // A standalone scrollbar; SBS_HORZ/SBS_VERT selected at realize time from spec.horizontal.
        // Range + page set after create via SetScrollInfo. WM_HSCROLL/WM_VSCROLL drive the value.
        .scrollbar => .{ cls_scrollbar, WS_CHILD | WS_VISIBLE }, // axis style added in realize
        // A NumericUpDown: two HWNDs (buddy EDIT + msctls_updown32 spinner). `mappedClass` returns the
        // EDIT class so the standard realize path creates the buddy at the arranged rect; realize then
        // creates the updown SEPARATELY and calls UDM_SETBUDDY to link + auto-position them.
        .numericupdown => .{ cls_edit, WS_CHILD | WS_VISIBLE | WS_BORDER | ES_LEFT },
        // A toolbar button strip: ToolbarWindow32, flat + text-only (TBSTYLE_FLAT | TBSTYLE_LIST).
        // CCS_NODIVIDER suppresses the top divider. Buttons added after create via TB_ADDBUTTONS.
        // The children are NOT separately realized; realize returns early after populating the HWND.
        .toolbar => .{ cls_toolbar, WS_CHILD | WS_VISIBLE | TBSTYLE_FLAT | TBSTYLE_LIST | CCS_NODIVIDER },
        // A rebar container band: ReBarWindow32 hosting child ToolBars as bands.
        // RBS_VARHEIGHT allows per-band heights; RBS_BANDBORDERS adds inter-band separators.
        // Child toolbars are inserted as bands via RB_INSERTBAND_W after create.
        .rebar => .{ cls_rebar, WS_CHILD | WS_VISIBLE | RBS_VARHEIGHT | RBS_BANDBORDERS },
        // A scroll host: a plain custom-class child window with its OWN frame scrollbars. WS_CLIPCHILDREN
        // matters here (unlike most other kinds) — this window hosts REAL native children (its re-parented
        // subtree), so it must not paint over them during its own erase/redraw.
        .scrollviewer => .{ cls_scrollhost, WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_HSCROLL | WS_VSCROLL },
        // Popup-family kinds (ContextMenu/Popup/CompletionPopup) + Tooltip are OWNED surfaces, not a
        // fixed-class WS_CHILD widget — `realize()` intercepts all of them and returns BEFORE this
        // function is ever called for them (see the early-return there), so this arm is provably dead
        // — kept (rather than folded into the exhaustiveness guard via an `else`) so a genuine new
        // `WidgetKind` variant still can't silently fall through unmapped.
        .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
    };
}

/// Layout probe (off by default): a host app sets this (e.g. a `--layout-debug` flag) to dump the
/// arranged rect tree to stderr on every present/relayout — the measured answer to "which rect is
/// wrong" when native geometry misbehaves on a machine you can't attach to (console-subsystem exes
/// show stderr in the launching terminal).
pub var debug_layout: bool = false;

/// Turn the layout dump on from the environment (`PRISM_WIN32_DEBUG_LAYOUT=1`). `debug_layout` had no
/// writer at all before this — a diagnostic nothing could switch on is a diagnostic that does not
/// exist (docs/debugging.md §Diagnostic integrity: every diagnostic must be ABLE to fire). Read once
/// per `present`; a bad/absent value leaves it off.
fn refreshDebugLayoutFlag() void {
    var buf: [8]u16 = undefined;
    const name = std.unicode.utf8ToUtf16LeStringLiteral("PRISM_WIN32_DEBUG_LAYOUT");
    const n = GetEnvironmentVariableW(name, &buf, buf.len);
    debug_layout = (n == 1 and buf[0] == '1');
}

extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, [*]u16, DWORD) callconv(.winapi) DWORD;

fn dumpRects(c: *prism.Control, depth: usize) void {
    const pad = "                                ";
    const r = c.rect;
    const d = c.desired;
    std.debug.print("[layout] {s}rect x={d} y={d} w={d} h={d} (desired {d}x{d}, od={}, widget={})\n", .{
        pad[0..@min(depth * 2, pad.len)], r.x,                     r.y, r.w, r.h, d.w, d.h,
        c.vtable.owner_draw,              c.vtable.widget != null,
    });
    for (c.vtable.children(c)) |k| dumpRects(k, depth + 1);
}

pub const Window = struct {
    hwnd: HWND,
    hinst: HINSTANCE,
    root: ?*prism.Control = null, // the projected tree (for resize relayout)
    n_widgets: usize = 0,
    widgets: [MAX_WIDGETS]WidgetEntry = undefined, // control → child-HWND map (resize + WM_COMMAND)
    prev_radio: bool = false, // realize-walk state: was the previous HWND-creating widget a radio? (WS_GROUP)
    /// Tab-page index being realized during `realizeTabPages` (−1 = not inside a tab-page subtree). When
    /// ≥ 0, each WidgetEntry created by `realize` is tagged with this value so `onTabSelChange` can
    /// show/hide page groups instead of destroying + recreating the whole widget set.
    realize_tab_page: i16 = -1,
    /// Per-window GDI font metrics — primed once in `present` from DEFAULT_GUI_FONT and stored here
    /// so `layoutTree` can build a `LayoutContext` with `text_ctx = &self.measure_ctx` (no globals).
    /// Each `Window` instance carries its own metrics, enabling independent multi-window measurement.
    measure_ctx: WinMeasureCtx = .{},
    /// This window's DPI, re-read on every present and on WM_DPICHANGED. 96 until the window exists
    /// (or on an OS with no GetDpiForWindow), which is exactly the pre-DPI behavior.
    dpi: u16 = prism.PixelMetrics.reference_dpi,
    /// `PixelMetrics` scaled to `dpi`. Every bevel/pad/indicator length the measure pass budgets comes
    /// from HERE, not from the 96-dpi literals, so prism reserves the space the OS actually draws into.
    pixel_metrics: prism.PixelMetrics = .{},
    /// The thread's DPI-awareness context from BEFORE this window entered PMv2, restored in `deinit`
    /// so a host thread that opens a prism window gets its own context back afterwards.
    prev_dpi_ctx: ?DpiAwarenessContext = null,
    // Menu command table: index = (menu command id − MENU_ID_BASE). A leaf MenuItem's {action, ctx} is
    // recorded at its assigned id when the bar is built, so a WM_COMMAND whose id ≥ MENU_ID_BASE routes
    // to its action. Menu ids live ABOVE the widget id range, so the two never collide.
    n_menu_cmds: usize = 0,
    menu_cmds: [MAX_MENU_COMMANDS]MenuCommand = undefined,
    hmenu: HMENU = null, // the attached menu bar (for teardown)
    // on_open hooks: each branch with an on_open has an entry mapping its popup HMENU → callback + ctx.
    // Searched linearly on WM_INITMENUPOPUP (the popup set is small); built in setMenu / appendItems.
    n_menu_opens: usize = 0,
    menu_opens: [MAX_MENU_OPENS]MenuOpenHook = undefined,
    // Accelerator table built from the menu's command mnemonics (a leaf `&Open` ⇒ Alt-O → its WM_COMMAND).
    // `pumpUntilClosed` runs `TranslateAcceleratorW` against it so Alt-<letter> fires the command directly,
    // even when keyboard focus sits on a child control. Built in `setMenu`; destroyed in `deinit`/rebuild.
    haccel: HACCEL = null,
    accels: [MAX_ACCELS]ACCEL = undefined,
    n_accels: usize = 0,
    // Popup-family shell CACHE (the shared OWNED WS_POPUP window — see the "Popup-family native mapping"
    // section below). Keyed by the entry control's pointer so a re-opened entry reuses its shell instead
    // of leaking a fresh HWND every time. This is a cache, NOT the open-state: what is open is the
    // `overlay` layer's membership, and `surfaces` is what this window currently projects from it. A
    // shell's heap `PopupShellData` is freed when the shell is torn down (`deinit`).
    n_popup_shells: usize = 0,
    popup_shells: [MAX_POPUP_SHELLS]PopupShellEntry = undefined,
    // Tooltip native mapping (win32 P3, tracker 01KXK2Q75) — the ONE shared TRACKING tooltip control
    // (see the "Tooltip native mapping" section below). Lazily created by the reconcile's first
    // `.tooltip` realization; `tooltip_shown` lets its close step no-op cheaply when nothing is tracked.
    tooltip_hwnd: HWND = null,
    tooltip_shown: bool = false,
    // Native-mode keyboard routing (the input half of the composite/owner-draw projection): a keypress on
    // the TOP-LEVEL window routes through this ring exactly like the terminal loop's `ring.handleKey` —
    // same u21 codes (printables + the `enix_term.Key` private-use arrows), so a cell-composite control
    // (Repl, Console, TextArea's composite face) is typeable in native mode. Native child widgets (EDIT,
    // BUTTON…) hold their own keyboard focus and never bubble WM_CHAR here, so the two paths can't fight.
    focus_ring: ?*prism.FocusRing = null,
    // WM_CHAR delivers UTF-16 code units: a supplementary-plane char arrives as two messages (high then
    // low surrogate); the high half parks here until its partner folds both into one u21.
    pending_high_surrogate: u16 = 0,
    // Per-tick app hook, fired from the sync timer's WM_TIMER BEFORE `sync()` (so model changes it makes
    // are pushed the same tick) — the native-mode analog of `prism_terminal.RunOptions.on_tick` (a
    // networked app drains its sockets / runs its keepalive cadence here).
    on_tick: ?*const fn (?*anyopaque) void = null,
    tick_ctx: ?*anyopaque = null,

    // ── The overlay reconcile (rendering-projections.md §3a; 01M28MT3F) ───────────────────────────────
    /// The tree's `OverlayLayer` — the ONE source of open-state for every floating surface this window
    /// shows, in BOTH directions: a push opens a surface, a `pop`/`remove`/`clear` closes it, and every
    /// view-originated close (a menu cancel or choice, `WA_INACTIVE`, Escape in an activating shell) is
    /// itself a `remove`. There is no second opening API — the old public `show*`/`hide*` are now the
    /// reconcile's private realization steps. `null` ⇒ nothing floats (a host that never set a layer).
    overlay: ?*prism.OverlayLayer = null,
    /// This window's OWN last-seen value of the layer's change generation (`OverlayLayer.changedSince`).
    /// Per consumer on purpose: a single read-and-cleared bit let the C ABI's headless `prism_tree_frame`
    /// steal an open/close from a running loop, which then never drew it (01M28T85G RISK 10).
    overlay_seen: u32 = 0,
    /// The surfaces this window currently holds, one per non-subsumed entry — "each surface is exactly
    /// one entry (a subsumed cascade child its root's), and no surface outlives its entry" (§3a
    /// Invariants). The reconcile diffs this against the layer.
    n_surfaces: usize = 0,
    surfaces: [prism.MAX_OVERLAYS]ProjectedSurface = undefined,
    /// An `.os_menu` entry marked projected whose `TrackPopupMenuEx` has been POSTED but not yet entered
    /// (§3a item 5: modal entry is posted, never nested). A re-entrant `sync` sees the entry already
    /// projected and does not post a second time.
    pending_os_menu: ?*prism.Control = null,
    /// The live `TrackPopupMenuEx` session, published for the duration of its blocking call so the
    /// `WM_MENUSELECT`/`WM_INITMENUPOPUP` that arrive on THIS window during it can fold the OS's
    /// highlight and cascade back into the model (§3a item 7).
    menu_session: ?*OsMenuSession = null,
    /// Re-entrancy guard: the reconcile runs from `sync`, which the OS menu's own modal loop re-enters
    /// through the sync timer. One reconcile at a time.
    reconciling: bool = false,

    /// Open a top-level window with the native title bar. `title` is the caption text; `width`/`height`
    /// are the outer window size in pixels. Shows the window; call `pumpUntilClosed` to run it.
    pub fn open(title: []const u8, width: i32, height: i32) !Window {
        refreshDebugLayoutFlag();
        const hinst = GetModuleHandleW(null);
        ensureCommonControls(); // load comctl32's tab/trackbar/status + tree/list classes before any create
        if (!class_registered) {
            const wc = WNDCLASSEXW{
                .cbSize = @sizeOf(WNDCLASSEXW),
                .lpfnWndProc = wndProc,
                .hInstance = hinst,
                .hCursor = LoadCursorW(null, @ptrFromInt(IDC_ARROW)),
                .hbrBackground = @ptrFromInt(COLOR_BTNFACE + 1), // 3D-face brush: the correct dialog/panel default (OS-themed)
                .lpszClassName = class_name,
            };
            if (RegisterClassExW(&wc) == 0) return error.RegisterClassFailed;
            class_registered = true;
        }
        var title_buf: [256]u16 = undefined;
        // PMv2 is entered for the WINDOW'S WHOLE LIFE on this thread, and restored in `deinit` — not
        // bracketed around CreateWindowEx alone. Creating the window under PMv2 is necessary but NOT
        // sufficient: DPI virtualization is a property of the CALLING THREAD as much as of the window,
        // so a later `GetClientRect` from a thread that has been put back to unaware returns
        // VIRTUALIZED coordinates for an aware window. Measured 2026-09-14 at 216 dpi: the window was
        // genuinely PMv2 (1080x576 physical) while `layoutTree` read its client as 467x220 — the
        // logical size — and laid a DPI-scaled 29 px font into a 96-dpi box, collapsing the last three
        // controls to 0x0. Still thread-scoped rather than a process-wide
        // SetProcessDpiAwarenessContext: prism is a LIBRARY and must not re-scale a host's own windows.
        const prev_dpi_ctx = enterPerMonitorV2();
        const hwnd = CreateWindowExW(
            0,
            class_name,
            try toWide(&title_buf, title),
            WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            width,
            height,
            null,
            null,
            hinst,
            null,
        );
        if (hwnd == null) return error.CreateWindowFailed;
        const dpi = dpiForWindow(hwnd);
        // `width`/`height` reach us as REFERENCE-DPI pixels — `runRoot` passes `cols*8, rows*16`, two
        // 96-dpi cell literals. Before PMv2 the OS virtualized them up for us; now they are physical, so
        // a 225% display got a window 2.25x too small and every child collapsed to a 0x0 rect against a
        // client area the DPI-scaled font could not fit in. Scale the OUTER size, which is right rather
        // than approximate under PMv2: the OS scales the non-client chrome by the same factor, so
        // outer = (client + chrome) scales uniformly. Resize BEFORE ShowWindow so there is no visible
        // snap from the wrong size to the right one.
        if (dpi != prism.PixelMetrics.reference_dpi) {
            _ = SetWindowPos(hwnd, null, 0, 0, scaleRefPx(width, dpi), scaleRefPx(height, dpi), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        }
        _ = ShowWindow(hwnd, SW_SHOW);
        _ = UpdateWindow(hwnd);
        return .{
            .hwnd = hwnd,
            .hinst = hinst,
            .dpi = dpi,
            .pixel_metrics = win32_pixel_metrics.scaledFor(dpi),
            .prev_dpi_ctx = prev_dpi_ctx,
        };
    }

    /// Close the window (destroy it ⇒ WM_DESTROY ⇒ the message loop ends). Used by a menu/command that
    /// quits (e.g. File ▸ Exit after a confirm MessageBox).
    pub fn close(self: *Window) void {
        _ = DestroyWindow(self.hwnd);
    }

    /// Update the title-bar caption text.
    pub fn setTitle(self: *Window, title: []const u8) !void {
        var buf: [256]u16 = undefined;
        _ = SetWindowTextW(self.hwnd, try toWide(&buf, title));
    }

    /// Build a native HMENU bar from the neutral `menu.MenuItem` forest (the top-level items are the bar's
    /// entries; each branch becomes a popup submenu, each leaf a command). Attaches it via `SetMenu`. Leaf
    /// command ids are namespaced at MENU_ID_BASE+ (above the widget id range) and routed by `onMenuCommand`
    /// on WM_COMMAND. A leaf with no `action` is still shown but does nothing (id reserved, action null →
    /// not recorded, so it's inert). Call after `open`; safe to call once (rebuild = a noted follow-on —
    /// `DestroyMenu` the old bar first). Returns `error.MenuFull` if the model exceeds MAX_MENU_COMMANDS.
    pub fn setMenu(self: *Window, items: []const menu_mod.MenuItem) !void {
        self.n_menu_cmds = 0;
        self.n_accels = 0;
        self.n_menu_opens = 0;
        if (self.haccel) |h| {
            _ = DestroyAcceleratorTable(h); // rebuild: drop the prior table
            self.haccel = null;
        }
        const bar = CreateMenu() orelse return error.CreateMenuFailed;
        try self.appendItems(bar, items);
        if (SetMenu(self.hwnd, bar) == 0) {
            _ = DestroyMenu(bar);
            return error.SetMenuFailed;
        }
        self.hmenu = bar;
        self.buildAccelTable(); // make Alt-<letter> for each command mnemonic fire its WM_COMMAND
    }

    /// Build the HACCEL from the `accels` collected while appending the menu (best-effort: a build failure
    /// leaves `haccel` null and the bar still works via native Alt-navigation). Called once per `setMenu`.
    fn buildAccelTable(self: *Window) void {
        if (self.n_accels == 0) return;
        self.haccel = CreateAcceleratorTableW(self.accels[0..self.n_accels].ptr, @intCast(self.n_accels));
    }

    /// Record an Alt-mnemonic accelerator (`&Open` ⇒ Alt-O) for a leaf command id, if the label has a
    /// mnemonic and the table isn't full + the VK is representable. Best-effort (overflow / non-letter
    /// mnemonics are silently skipped — the menu still navigates natively).
    fn recordAccel(self: *Window, label: []const u8, cmd_id: u16) void {
        if (self.n_accels >= MAX_ACCELS) return;
        const m = menu_mod.mnemonicOf(label) orelse return; // ASCII-lowercased mnemonic char, or none
        // The VK code for a letter/digit is its ASCII UPPERCASE form (VK_A == 'A' == 0x41, VK_0 == '0').
        const vk: u16 = std.ascii.toUpper(m);
        self.accels[self.n_accels] = .{ .fVirt = FVIRTKEY | FALT, .key = vk, .cmd = cmd_id };
        self.n_accels += 1;
    }

    /// Append the neutral `items` into the win32 `hmenu` (preorder): a separator → MF_SEPARATOR; a branch →
    /// a CreatePopupMenu recursed into, then MF_POPUP|MF_STRING; a leaf → MF_STRING with a fresh command id.
    /// USER32 parses the raw `&`-bearing label natively (so Alt-mnemonics work), so we pass `label` straight
    /// through. The neutral `parseMnemonic` stays available for backends that draw their own menus.
    fn appendItems(self: *Window, hmenu: HMENU, items: []const menu_mod.MenuItem) !void {
        var buf: [256]u16 = undefined;
        for (items) |it| {
            if (it.isSeparator()) {
                _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, null);
                continue;
            }
            const label = toWide(&buf, it.label) catch continue; // a bad label ⇒ skip this item
            if (it.isBranch()) {
                const popup = CreatePopupMenu() orelse return error.CreateMenuFailed;
                try self.appendItems(popup, it.children); // recurse: nested submenus supported
                _ = AppendMenuW(hmenu, MF_POPUP | MF_STRING, @intFromPtr(popup), label);
                // Record the branch's on_open hook so WM_INITMENUPOPUP can fire it.
                if (it.on_open) |cb| {
                    if (self.n_menu_opens < MAX_MENU_OPENS) {
                        self.menu_opens[self.n_menu_opens] = .{
                            .popup = popup,
                            .on_open = cb,
                            .ctx = it.on_open_ctx orelse it.ctx,
                        };
                        self.n_menu_opens += 1;
                    }
                }
            } else {
                // a leaf: assign a command id (MENU_ID_BASE + table index); record its action for routing
                if (self.n_menu_cmds >= MAX_MENU_COMMANDS) return error.MenuFull;
                const id: UINT_PTR = MENU_ID_BASE + self.n_menu_cmds;
                if (it.action) |act| {
                    self.menu_cmds[self.n_menu_cmds] = .{ .action = act, .ctx = it.ctx };
                } else {
                    self.menu_cmds[self.n_menu_cmds] = .{ .action = noopMenuAction, .ctx = null };
                }
                self.n_menu_cmds += 1;
                // Record an Alt-mnemonic accelerator for an action-bearing leaf (Alt-O fires `&Open`'s
                // command directly, even from a focused child). Action-less leaves get no accelerator.
                if (it.action != null) self.recordAccel(it.label, @intCast(id));
                _ = AppendMenuW(hmenu, MF_STRING, id, label);
            }
        }
    }

    /// A menu command id (≥ MENU_ID_BASE) fired: run its recorded action. Out-of-range ⇒ ignored.
    fn onMenuCommand(self: *Window, id: u16) void {
        if (id < MENU_ID_BASE) return;
        const idx: usize = id - MENU_ID_BASE;
        if (idx >= self.n_menu_cmds) return;
        const cmd = self.menu_cmds[idx];
        cmd.action(cmd.ctx);
    }

    /// WM_INITMENUPOPUP: a branch popup is about to display. Linear-scan the on_open table for a matching
    /// popup HMENU and fire its hook (a11y + binding notification). No match ⇒ silently ignored.
    fn onMenuOpen(self: *Window, popup: HMENU) void {
        for (self.menu_opens[0..self.n_menu_opens]) |h| {
            if (h.popup == popup) {
                h.on_open(h.ctx);
                return;
            }
        }
    }

    /// Project a prism `Control` tree into native child widgets. Lay the tree out in pixels against the
    /// client area, then walk it: each control that maps to a native widget (`vtable.widget`) becomes a
    /// child HWND at its arranged rect; LAYOUT-ONLY controls (panels, decorators) make no HWND — they
    /// only position their children. Records the control→HWND map so resize can reflow and WM_COMMAND can
    /// route. Call once; resizing thereafter is handled by `relayout`.
    pub fn present(self: *Window, root: *prism.Control) !void {
        self.root = root;
        self.n_widgets = 0;
        self.prev_radio = false;
        _ = SetWindowLongPtrW(self.hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(self)));
        // Prime this window's GDI font metrics and store them in `self.measure_ctx`. The pixel
        // LayoutContext carries a pointer to `self.measure_ctx`, so each window measures with its
        // own font — no module-level globals shared between windows.
        refreshDebugLayoutFlag();
        self.dpi = dpiForWindow(self.hwnd);
        self.pixel_metrics = win32_pixel_metrics.scaledFor(self.dpi);
        self.measure_ctx = primeMeasureFont(self.hwnd);
        self.layoutTree();
        try self.realize(root);
        // First-present correction for the status-bar chrome: the pre-realize layoutTree had no bar
        // HWND to measure (statusBarChromeH() == 0), so the tree was laid out one bar-height too
        // tall. Now that realize created the bar (the OS sized it), re-lay and move everything into
        // the client-minus-bar rect. One extra pass, only when a bar exists; no visible flicker —
        // nothing painted between realize and this correction.
        if (self.statusBarChromeH() != 0) self.relayout();
        // The realize pass paints the initial state; clear render-dirty so the first `sync()` tick is a
        // no-op (every control starts `needs_render = true`).
        for (self.widgets[0..self.n_widgets]) |e| e.control.needs_render = false;
    }

    fn layoutTree(self: *Window) void {
        const root = self.root orelse return;
        var rc: RECT = undefined;
        _ = GetClientRect(self.hwnd, &rc);
        const w: u16 = @intCast(@max(0, rc.right - rc.left));
        var h: u16 = @intCast(@max(0, rc.bottom - rc.top));
        // The native status bar is WINDOW CHROME (CCS_BOTTOM: it auto-docks at the true client
        // bottom and ignores any layout rect). Its in-tree slot measures 0 (`statusbar_is_chrome`),
        // and the tree is laid out in client-minus-bar so the bottom-most laid-out control sits
        // directly ABOVE the real bar. Both halves together kill the dead band the dock's unused
        // slot left between the prompt row and the bar (the 2026-08-14 commlink eyeball). The LIVE
        // HWND height is authoritative (DPI-correct); before the bar is realized this subtracts 0 —
        // `present` runs a correcting relayout right after `realize` for that first pass.
        h -= self.statusBarChromeH();
        _ = root.measure(.{ .w = w, .h = h }, layoutPx(&self.measure_ctx, &self.pixel_metrics));
        root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
        // The pass above laid every realized island's subtree out in host pixels too; put each back in
        // its island cells, so between passes a descendant's rect is always in its island's space.
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.owner_draw) coords.settleIsland(e.control, odFontFor(self.dpi));
        }
        if (debug_layout) {
            std.debug.print("[layout] dpi={d} client {d}x{d} line_h={d} char_w={d} pad={d} bevel={d}\n", .{ self.dpi, w, h, self.measure_ctx.line_h, self.measure_ctx.char_w, self.pixel_metrics.control_pad, self.pixel_metrics.bevel_width });
            dumpRects(root, 0);
        }
    }

    /// Height of the realized native status bar HWND (0 when the tree carries none, or before it
    /// is realized). GetWindowRect on the bar — the OS sized it, so this is DPI-true.
    fn statusBarChromeH(self: *Window) u16 {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.kind == .statusbar) {
                var wr: RECT = undefined;
                if (GetWindowRect(e.hwnd, &wr) != 0) return @intCast(@max(0, wr.bottom - wr.top));
                return 0;
            }
        }
        return 0;
    }

    fn realize(self: *Window, c: *prism.Control) !void {
        if (c.vtable.widget) |widgetFn| {
            const spec = widgetFn(c);
            // Popup-family kinds (ContextMenu/Popup/CompletionPopup) + Tooltip are NOT realized here:
            // they're OWNED surfaces the OVERLAY RECONCILE creates for an entry pushed into the layer
            // (`reconcileOverlay` → `realizeEntry`, rendering-projections.md §3a), not a fixed-class
            // WS_CHILD widget the static tree walk creates at `present`-time. Note that the reconcile
            // re-enters THIS function for a shell's CONTENTS (`showEntryShell`), where an ordinary
            // control subtree does realize normally — it is the popup control itself that has no WS_CHILD
            // form. A host that embeds one of these directly in the static tree
            // (unusual but not forbidden — they render/measure fine as ordinary cell/pixel controls
            // otherwise) gets a silent no-HWND no-op here, matching their neutral "hidden ⇒ no
            // children()/footprint" cell semantics; `mappedClass` never sees these kinds (see its own
            // comment).
            switch (spec.kind) {
                .context_menu, .flyout_popup, .completion_list, .tooltip => return,
                else => {},
            }
            const r = c.rect;
            // EXHAUSTIVENESS GUARD: `mappedClass` is a `switch` with NO `else` — a new `WidgetKind` variant
            // breaks the WINDOWS cross-build here (a compile error, not a silent blank), so the native path
            // can't fall out of sync with the enum. The post-create population switch below also has no else.
            const mapped = mappedClass(spec.kind);
            // The scroll host is an APP-registered class (like PrismOwnerDraw) — lazily register it before
            // the shared CreateWindowExW below, mirroring `realizeOwnerDraw`'s `ensureOwnerDrawClass` call.
            if (spec.kind == .scrollviewer) ensureScrollHostClass(self.hinst);
            var buf: [512]u16 = undefined;
            const id = self.n_widgets + 1; // control id = widget index + 1 (WM_COMMAND LOWORD)
            // WS_GROUP bounds an auto-radio mutual-exclusion run: it marks the FIRST control of a group, and
            // consecutive BS_AUTORADIOBUTTONs between two WS_GROUP markers exclude each other. So WS_GROUP
            // belongs on the FIRST radio of a run (not every one — that makes each a group-of-one with no
            // exclusion) and on the first NON-radio control after a run (to close it). Adjust per realize order.
            //
            // NOTE (the clean long-term fix, if this ever misbehaves): this groups radios by ADJACENCY in
            // realize order, which matches the tree for the normal case (a group's radios share a parent
            // panel, so they're contiguous). It is WRONG only if two DISTINCT logical groups (different group
            // Signals) are realized as immediate neighbours with no control between them — the OS would merge
            // them into one exclusion run. prism already distinguishes groups by the shared `Signal(usize)`;
            // the robust fix is to NOT rely on native auto-exclusion at all — drive each radio's BM_SETCHECK
            // from its group Signal in `sync()` (which needs every radio `.subscribe()`d to the group so a
            // sibling's change flags it `needs_render`; init deliberately doesn't auto-subscribe — the
            // address-changes-on-copy caveat). That makes the group Signal the single source of truth across
            // every projection, the way the cell/terminal render already works.
            var style = mapped[1];
            // A scrollbar's axis style isn't in mappedClass (the switch returns the bare base style so its
            // exhaustiveness stays simple); inject it here from the descriptor's `horizontal` flag.
            if (spec.kind == .scrollbar) {
                style |= if (spec.horizontal) SBS_HORZ else SBS_VERT;
            }
            // Themed owner-draw: when a button carries a prism Theme override, replace the default
            // BS_PUSHBUTTON style with BS_OWNERDRAW so the parent window handles all painting via
            // WM_DRAWITEM. Only `.button` kind is owner-drawn here; other kinds are a follow-on.
            const is_themed_button = (spec.kind == .button and spec.theme != null);
            // Themed common controls: no BS_OWNERDRAW flip — comctl32 classes can't be owner-drawn that
            // way. Instead the parent honors the theme via NM_CUSTOMDRAW (handled in WM_NOTIFY → the
            // `handleCustomDraw` dispatcher). We only need to remember the theme + flag the entry here.
            // tree/list theme their rows; trackbar (.slider) + toolbar theme their parts (task 01KW49SRZ).
            const is_themed_customdraw = ((spec.kind == .tree or spec.kind == .table or
                spec.kind == .slider or spec.kind == .toolbar) and spec.theme != null);
            if (is_themed_button) {
                // Clear the button-class style bits and set BS_OWNERDRAW (= 0x0B). WS_CHILD | WS_VISIBLE
                // are not button-style bits; mask them out, keep them, and OR in BS_OWNERDRAW.
                const WS_STYLE_MASK: DWORD = 0x0000FFFF; // the lower 16 bits of a BUTTON style are the BS_* bits
                style = (style & ~WS_STYLE_MASK) | WS_CHILD | WS_VISIBLE | BS_OWNERDRAW;
            }
            if (spec.kind == .radio) {
                if (self.prev_radio) style &= ~WS_GROUP; // a continuing radio is NOT a group boundary
                // a run-opening radio keeps the WS_GROUP already in its mapped style
            } else if (self.prev_radio) {
                style |= WS_GROUP; // first control after a radio run closes the group
            }
            const child = CreateWindowExW(
                0,
                mapped[0],
                try toWide(&buf, spec.text),
                style,
                @intCast(r.x),
                @intCast(r.y),
                @intCast(r.w),
                @intCast(r.h),
                self.hwnd,
                @ptrFromInt(id), // hMenu doubles as the child's control id
                self.hinst,
                null,
            );
            if (child != null) {
                // The window's OWN DPI-scaled font, not the 96-dpi stock object: a child sent the stock
                // font renders at 96 dpi while `measure_ctx` budgeted space at this window's DPI, so the
                // two disagree by the scale factor on every scaled display. Falls back to the stock font
                // only when priming failed.
                if (self.measure_ctx.font) |font| {
                    _ = SendMessageW(child, WM_SETFONT, @intFromPtr(font), 1);
                } else if (GetStockObject(DEFAULT_GUI_FONT)) |font| {
                    _ = SendMessageW(child, WM_SETFONT, @intFromPtr(font), 1);
                }
                // A themed `.table`'s embedded column header (SysHeader32) HWND, captured below for the
                // NM_CUSTOMDRAW header-theming path. `null` for every other kind.
                var table_header_hwnd: HWND = null;
                switch (spec.kind) {
                    .label, .button, .edit, .group => {}, // caption-only: set by the window text already
                    .textarea => {
                        // Caption set by CreateWindowExW already; apply the LOG stance (01KZYVNE8):
                        // read_only via the runtime message (no per-kind style fork in mappedClass),
                        // and an initial tail pin so a pre-populated log opens at its end.
                        if (spec.read_only) _ = SendMessageW(child, EM_SETREADONLY, 1, 0);
                        if (spec.follow_tail) {
                            _ = SendMessageW(child, EM_SETSEL, 0x0FFF_FFFF, 0x0FFF_FFFF);
                            _ = SendMessageW(child, EM_SCROLLCARET, 0, 0);
                        }
                    },
                    .checkbox, .radio => if (spec.checked) {
                        _ = SendMessageW(child, BM_SETCHECK, 1, 0);
                    },
                    .progress => {
                        _ = SendMessageW(child, PBM_SETRANGE32, 0, PROGRESS_RANGE);
                        _ = SendMessageW(child, PBM_SETPOS, progressPos(spec.value), 0);
                    },
                    .slider => {
                        // TBM_SETRANGE lParam packs min(low word)/max(high word); we map [0,1]→0–TRACKBAR_MAX.
                        _ = SendMessageW(child, TBM_SETRANGE, 1, makeLong(0, TRACKBAR_MAX));
                        _ = SendMessageW(child, TBM_SETPOS, 1, trackbarPos(spec.value));
                    },
                    .combo => {
                        populateStrings(child, CB_ADDSTRING, spec.items);
                        if (spec.items.len > 0) _ = SendMessageW(child, CB_SETCURSEL, @min(spec.selected, spec.items.len - 1), 0);
                    },
                    .listbox => {
                        populateStrings(child, LB_ADDSTRING, spec.items);
                        if (spec.items.len > 0) _ = SendMessageW(child, LB_SETCURSEL, @min(spec.selected, spec.items.len - 1), 0);
                    },
                    .tab => {
                        insertTabs(child, spec.items);
                        // Restore the selected tab. rebuildBody() destroys + recreates the strip on every
                        // page switch, and a fresh SysTabControl32 defaults to tab 0 — without this the strip
                        // visually snaps back to tab 0 while the prism body shows the real page, and then a
                        // click on the already-(falsely)-selected tab fires no TCN_SELCHANGE, wedging the
                        // switch. Programmatic TCM_SETCURSEL does NOT re-fire TCN_SELCHANGE (no realize loop).
                        _ = SendMessageW(child, TCM_SETCURSEL, spec.selected, 0);
                    },
                    .statusbar => {
                        const sb: *const prism.StatusBar = @fieldParentPtr("control", c);
                        setStatusParts(child, sb);
                    },
                    .tree => populateTree(child, spec.tree_nodes),
                    .table => {
                        populateTable(child, spec.columns, spec.table_rows, spec.selected);
                        // The header is the listview's own child; record its HWND so a header NM_CUSTOMDRAW
                        // (if forwarded to us) themes via `themeForHeaderHwnd`. LVM_GETHEADER → HWND.
                        if (is_themed_customdraw) {
                            table_header_hwnd = @ptrFromInt(@as(usize, @bitCast(SendMessageW(child, LVM_GETHEADER, 0, 0))));
                        }
                    },
                    .scrollbar => {
                        // Set range + page + initial position via SetScrollInfo (SIF_ALL). The control
                        // redraws itself once positioned. The axis style was already injected above.
                        const si = scrollbarInfo(spec.value, spec.thumb_ratio);
                        _ = SetScrollInfo(child, SB_CTL, &si, 1);
                    },
                    .numericupdown => {}, // handled below (multi-HWND path)
                    .toolbar => {}, // handled below (multi-WidgetEntry path)
                    // Rebar: the child toolbars must be realized FIRST (they become band hwndChild targets).
                    // We handle them below — record the rebar HWND, realize each child toolbar, then call
                    // populateRebar to insert each realized toolbar HWND as a band.
                    .rebar => {}, // handled below (multi-step: realize children then insert as bands)
                    .scrollviewer => {}, // handled below (swapped-parent recursion + SCROLLINFO setup)
                    // Popup-family kinds + Tooltip never reach this switch — `realize()` returns before
                    // `mappedClass` (and thus before any `CreateWindowExW`/this population switch) runs for them.
                    .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
                }
                // NumericUpDown needs a companion updown spinner HWND: create it separately, link it to
                // the buddy EDIT via UDM_SETBUDDY (auto-positions the spinner, resizes both), and record
                // both HWNDs in one WidgetEntry. All other kinds use the standard single-HWND push below.
                if (spec.kind == .numericupdown) {
                    const nud_range_lo: i32 = @intFromFloat(@round(spec.nud_min));
                    const nud_range_hi: i32 = @intFromFloat(@round(spec.nud_max));
                    const nud_pos: i32 = @intFromFloat(@round(spec.value));
                    // The spinner is NOT given a control id (hMenu = null); WM_NOTIFY/UDN_DELTAPOS carries
                    // hwndFrom so we identify it via widgetByBuddyHwnd and drive the prism model.
                    // UDS_SETBUDDYINT: auto-formats the integer into the buddy EDIT on each step.
                    // UDS_ARROWKEYS: Up/Down arrow keys drive the value; UDS_ALIGNRIGHT: spinner to the right.
                    const spinner = CreateWindowExW(
                        0,
                        cls_updown,
                        std.unicode.utf8ToUtf16LeStringLiteral(""),
                        WS_CHILD | WS_VISIBLE | UDS_SETBUDDYINT | UDS_ARROWKEYS | UDS_ALIGNRIGHT,
                        0,
                        0,
                        0,
                        0, // size/position auto-set by UDM_SETBUDDY
                        self.hwnd,
                        null, // no control id — identified by hwndFrom in WM_NOTIFY
                        self.hinst,
                        null,
                    );
                    if (spinner != null) {
                        _ = SendMessageW(spinner, UDM_SETRANGE32, @bitCast(@as(isize, @intCast(nud_range_lo))), @intCast(nud_range_hi));
                        _ = SendMessageW(spinner, UDM_SETBUDDY, @intFromPtr(child), 0);
                        _ = SendMessageW(spinner, UDM_SETPOS32, 0, @intCast(nud_pos));
                        if (self.n_widgets < self.widgets.len) {
                            self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = spec.kind, .buddy_hwnd = spinner, .tab_page = self.realize_tab_page };
                            self.n_widgets += 1;
                        } else {
                            _ = DestroyWindow(spinner); // widget table full: drop the spinner, keep the EDIT
                        }
                    } else {
                        // Spinner creation failed: record a plain EDIT entry (the value text still shows).
                        if (self.n_widgets < self.widgets.len) {
                            self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = spec.kind, .tab_page = self.realize_tab_page };
                            self.n_widgets += 1;
                        }
                    }
                    self.prev_radio = false;
                } else if (spec.kind == .toolbar) {
                    // A ToolBar: record the toolbar HWND as a single WidgetEntry (for MoveWindow on resize),
                    // then populate the button strip and record one entry PER CHILD so WM_COMMAND(id) routes
                    // to the right prism child. Children are NOT separately realized (we stop the recursion).
                    if (self.n_widgets < self.widgets.len) {
                        // The toolbar ROOT entry carries the themed-customdraw flag (its HWND is what
                        // NM_CUSTOMDRAW reports as hwndFrom; `widgetByHwnd` returns this first-pushed entry).
                        self.widgets[self.n_widgets] = .{
                            .control = c,
                            .hwnd = child,
                            .kind = .toolbar,
                            .themed_customdraw = is_themed_customdraw,
                            .theme_ptr = if (is_themed_customdraw) spec.theme else null,
                            .tab_page = self.realize_tab_page,
                        };
                        self.n_widgets += 1;
                    }
                    // Button ids begin AFTER the toolbar entry itself. The first child button gets id
                    // `self.n_widgets + 1` (next available slot id). `populateToolbar` fills the HWND.
                    const tb_base_id: i32 = @intCast(self.n_widgets + 1);
                    const tb_children = c.vtable.children(c);
                    _ = populateToolbar(child, spec.items, tb_base_id);
                    // Record one WidgetEntry per child (same HWND; the id is tb_base_id + child_index so
                    // onCommand(id) finds the right child through the normal id→widget[id-1] lookup).
                    var ci: usize = 0;
                    for (tb_children) |tb_child| {
                        if (self.n_widgets >= self.widgets.len) break;
                        // Skip children that have no widget descriptor (composites, blank-label items) — the
                        // populateToolbar also skipped them, so their slot in spec.items is an empty string.
                        const has_widget = tb_child.vtable.widget != null;
                        const label = if (ci < spec.items.len) spec.items[ci] else "";
                        if (!has_widget or label.len == 0) {
                            ci += 1;
                            continue;
                        }
                        self.widgets[self.n_widgets] = .{ .control = tb_child, .hwnd = child, .kind = .toolbar, .tab_page = self.realize_tab_page };
                        self.n_widgets += 1;
                        ci += 1;
                    }
                    self.prev_radio = false;
                    // Do NOT recurse: the ToolBar's children are encoded as TBBUTTON entries in the native
                    // HWND; separate HWND realize of them would create duplicate ghost controls.
                    return;
                } else if (spec.kind == .rebar) {
                    // A Rebar container: record the rebar HWND as one WidgetEntry (for MoveWindow), then
                    // realize each child ToolBar as a standalone HWND (so they get their own WM_COMMAND
                    // routing), and finally insert each toolbar HWND as a REBARBANDINFO band in the rebar.
                    // The child toolbars must be VISIBLE (WS_VISIBLE) children of the rebar, not of the
                    // top-level window — re-parent them to the rebar HWND with the same CreateWindowExW call
                    // but passing `child` (the rebar HWND) as the parent. We achieve this by setting the rebar
                    // HWND as the parent for each toolbar child's CreateWindowExW call during realize. Because
                    // realize uses `self.hwnd` as the parent for all creates, we temporarily swap it to `child`
                    // (the rebar HWND) for the duration of the rebar's children realize, then restore it.
                    if (self.n_widgets < self.widgets.len) {
                        self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = .rebar, .tab_page = self.realize_tab_page };
                        self.n_widgets += 1;
                    }
                    // Realize each child (typically ToolBars) with the rebar as their parent window.
                    const saved_parent = self.hwnd;
                    self.hwnd = child; // realize children as rebar sub-windows
                    const n_before = self.n_widgets;
                    for (c.vtable.children(c)) |rb_child| {
                        self.realize(rb_child) catch {};
                    }
                    self.hwnd = saved_parent; // restore the top-level window as parent
                    // Tag all entries added while we were parenting to the rebar as rebar children so
                    // `relayout` skips their MoveWindow (the rebar manages band geometry internally).
                    for (self.widgets[n_before..self.n_widgets]) |*we| {
                        we.rebar_child = true;
                    }
                    // Collect the toolbar HWNDs realized as rebar children and insert them as bands.
                    // We also build a parallel captions array from spec.items.
                    var tb_hwnds: [8]HWND = [_]HWND{null} ** 8;
                    var n_bands: usize = 0;
                    for (self.widgets[n_before..self.n_widgets]) |we| {
                        // The rebar bar-entry itself has kind .rebar — skip toolbar button sub-entries
                        // by checking if the kind is .toolbar and the control IS the ToolBar root.
                        if (we.kind != .toolbar) continue;
                        const is_bar_entry = if (we.control.vtable.widget) |wfn| wfn(we.control).kind == .toolbar else false;
                        if (!is_bar_entry) continue;
                        if (n_bands < tb_hwnds.len) {
                            tb_hwnds[n_bands] = we.hwnd;
                            n_bands += 1;
                        }
                    }
                    populateRebar(child, tb_hwnds[0..n_bands], spec.items);
                    self.prev_radio = false;
                    return; // children already realized above; skip the standard recursion
                } else if (spec.kind == .scrollviewer) {
                    // A ScrollViewer: `child` is the PrismScrollHost container at the viewport's arranged
                    // rect. Set its own frame-scrollbar range/page/position for both axes from the
                    // descriptor's content extent + current offset, record its WidgetEntry, then realize
                    // the ScrollViewer's SINGLE child subtree AS A CHILD OF THIS HOST — the Rebar branch's
                    // swapped-`self.hwnd` recursion above, reused verbatim. `ScrollViewer.arrangeFn` always
                    // arranges its child at (0,0,child_w,child_h) regardless of the viewport rect (see
                    // scroll_viewer.zig), so every descendant's `c.rect` is ALREADY host-local — no
                    // coordinate translation needed here, unlike the rebar bands (which get positioned by
                    // the rebar itself).
                    const hinfo = scrollHostRangeInfo(spec.content_w, r.w, spec.scroll_x);
                    const vinfo = scrollHostRangeInfo(spec.content_h, r.h, spec.scroll_y);
                    _ = SetScrollInfo(child, SB_HORZ, &hinfo, 1);
                    _ = SetScrollInfo(child, SB_VERT, &vinfo, 1);
                    const sh_data = std.heap.page_allocator.create(ScrollHostData) catch null;
                    if (sh_data) |d| {
                        d.* = .{ .control = c, .window = self };
                        _ = SetWindowLongPtrW(child, GWLP_USERDATA, @bitCast(@intFromPtr(d)));
                    }
                    if (self.n_widgets < self.widgets.len) {
                        self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = .scrollviewer, .sh_data = sh_data, .tab_page = self.realize_tab_page };
                        self.n_widgets += 1;
                    }
                    const saved_parent = self.hwnd;
                    self.hwnd = child; // realize the single child as a scroll-host sub-window
                    const n_before = self.n_widgets;
                    for (c.vtable.children(c)) |sv_child| {
                        self.realize(sv_child) catch {};
                    }
                    self.hwnd = saved_parent; // restore the top-level window as parent
                    // Tag every entry just realized under the host so `destroyEntry` skips a second
                    // DestroyWindow on them (the host's own destroy cascades its native children first).
                    for (self.widgets[n_before..self.n_widgets]) |*we| {
                        we.scroll_child = true;
                    }
                    // Honor a nonzero INITIAL scroll offset (rare, but correctness-complete): children were
                    // just created at their UNSCROLLED local position.
                    if (spec.scroll_x != 0 or spec.scroll_y != 0) {
                        self.repositionScrollChildren(child, spec.scroll_x, spec.scroll_y);
                    }
                    self.prev_radio = false;
                    return; // children already realized above; skip the standard trailing recursion
                } else {
                    if (self.n_widgets < self.widgets.len) {
                        self.widgets[self.n_widgets] = .{
                            .control = c,
                            .hwnd = child,
                            .kind = spec.kind,
                            .themed_draw = is_themed_button,
                            .themed_customdraw = is_themed_customdraw,
                            .theme_ptr = if (is_themed_button or is_themed_customdraw) spec.theme else null,
                            .tab_page = self.realize_tab_page,
                            .header_hwnd = table_header_hwnd, // non-null only for a themed `.table`
                        };
                        self.n_widgets += 1;
                    }
                    self.prev_radio = (spec.kind == .radio); // track for the next widget's WS_GROUP decision
                    // A TabControl: pre-realize ALL page subtrees (not just the selected page that
                    // `children()` would expose) so the per-page HWND show/hide cache is populated.
                    // Each page's widgets are tagged with their page index (realize_tab_page) and
                    // non-selected pages are hidden. `onTabSelChange` then shows/hides instead of rebuild.
                    if (spec.kind == .tab) {
                        self.realizeTabPages(c);
                        return; // skip the standard children() recursion — realizeTabPages handled it
                    }
                }
            }
        } else if (c.vtable.owner_draw) {
            // A COMPOSITE control with no native widget: owner-draw it (its cell render rasterized to pixels
            // into a PrismOwnerDraw child). The whole subtree is painted by that child, so we do NOT recurse
            // into its children (they're the composite's own internal cell structure, not native widgets).
            try self.realizeOwnerDraw(c);
            return;
        }
        for (c.vtable.children(c)) |child| try self.realize(child);
    }

    /// Pre-realize all tab pages for the per-page HWND show/hide cache (01KW18210). Called immediately
    /// after the `.tab` HWND itself is created in `realize`. For each page:
    ///   • The selected page was already laid out by `layoutTree` (the selected-page arrange path); we
    ///     realize it normally (realize_tab_page = selected).
    ///   • Non-selected pages are laid out here (measure + arrange into the SAME body rect the selected
    ///     page uses) and realized hidden (SW_HIDE on every HWND created while realize_tab_page = i).
    /// After this call, `onTabSelChange` can show/hide page widget groups instead of destroy+recreate.
    ///
    /// Layout for non-selected pages: we derive the body rect from the TabControl's arranged `c.rect`
    /// using the same geometry as `arrangeFn` (strip_h rows for the tab bar, frame_pad inset) without
    /// touching the TabControl's `selected` field — the layout is purely additive (realize-time only).
    ///
    /// `tc.strip_h` here is `line_height + control_pad` (tab_control.zig's `measureFn`, since
    /// 01M0XH5MX) — prism's OWN estimate of the real SysTabControl32 strip height, used only to
    /// position/size these page HWNDs beneath the REAL native strip (Windows draws that strip itself;
    /// `paintFn`'s bevel simulation is never invoked for a `.tab`-kind widget, since it's realized as a
    /// real HWND, not owner-drawn). `line_height` alone under-estimated a real tab strip's height
    /// (a real strip is taller than the bare font line — it carries its own internal padding); adding
    /// `control_pad` — the SAME Win9x-literal chrome budget every other bevel control in this backend
    /// already adds to its own `line_height` — is consistent with that established approximation
    /// strategy, not a special case. A live `TCM_ADJUSTRECT` query against the real HWND would be more
    /// exact, but every other control here (Button/CheckBox/ComboBox/…) sizes chrome from static
    /// `PixelMetrics` literals rather than querying live native metrics, so a query-based TabControl
    /// would be the one inconsistent control, not an improvement to the rest. Left as a formula.
    fn realizeTabPages(self: *Window, c: *prism.Control) void {
        const tc: *prism.TabControl = @fieldParentPtr("control", c);
        const n = tc.pages.len;
        if (n == 0) return;
        // Read the selected index via the public widget descriptor — the selected index is in
        // spec.selected (filled by widgetFn which calls the internal selectedIndex including sig path).
        const sel = if (c.vtable.widget) |wfn| wfn(c).selected else 0;
        const r = c.rect;
        const reserve_h = tc.strip_h +| tc.frame_pad;
        const page_rect = prism.Rect{
            .x = r.x,
            .y = r.y +| tc.strip_h,
            .w = if (r.w > tc.frame_pad) r.w - tc.frame_pad else 0,
            .h = if (r.h > reserve_h) r.h - reserve_h else 0,
        };
        const page_avail = prism.Size{ .w = page_rect.w, .h = page_rect.h };
        const lx = layoutPx(&self.measure_ctx, &self.pixel_metrics);
        // Realize every page, tagging entries with their page index.
        for (tc.pages, 0..) |page, i| {
            const pg = page.content;
            if (i != sel) {
                // Non-selected: must layout (measure + arrange) before realize.
                _ = pg.measure(page_avail, lx);
                pg.arrange(page_rect);
            }
            self.realize_tab_page = @intCast(i);
            const n_before = self.n_widgets;
            self.realize(pg) catch {}; // errors (e.g. InvalidUtf8 in label text) silently skipped — consistent with the normal realize path
            // Hide every HWND created for non-selected pages (the selected page's HWNDs stay visible).
            if (i != sel) {
                for (self.widgets[n_before..self.n_widgets]) |e| {
                    _ = ShowWindow(e.hwnd, SW_HIDE);
                }
            }
        }
        self.realize_tab_page = -1;
    }

    /// Create a `PrismOwnerDraw` child for a composite control at its arranged rect, store its `*Control` in
    /// a heap `OwnerDrawData` (recorded for teardown), and record it as an owner-draw widget entry (so resize
    /// reflows + repaints it). The child paints on WM_PAINT. On any failure it's skipped (no native window).
    fn realizeOwnerDraw(self: *Window, c: *prism.Control) !void {
        ensureOwnerDrawClass(self.hinst);
        const r = coords.hostSlot(c).raw;
        const child = CreateWindowExW(
            0,
            cls_ownerdraw,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            WS_CHILD | WS_VISIBLE,
            @intCast(r.x),
            @intCast(r.y),
            @intCast(r.w),
            @intCast(r.h),
            self.hwnd,
            null, // no control id — owner-draw children don't route WM_COMMAND
            self.hinst,
            null,
        );
        if (child == null) return;
        const data = std.heap.page_allocator.create(OwnerDrawData) catch {
            _ = DestroyWindow(child);
            return;
        };
        data.* = .{ .control = c };
        _ = SetWindowLongPtrW(child, GWLP_USERDATA, @bitCast(@intFromPtr(data)));
        if (self.n_widgets < self.widgets.len) {
            self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = .label, .owner_draw = true, .od_data = data, .tab_page = self.realize_tab_page };
            self.n_widgets += 1;
            coords.settleIsland(c, odFontFor(self.dpi)); // the host pass that sized this slot laid the subtree out in pixels
        } else {
            std.heap.page_allocator.destroy(data);
            _ = DestroyWindow(child);
        }
    }

    /// Re-lay-out the tree for the current client size and move every child widget to its new rect. A
    /// status bar is exempt from the move (it CCS_BOTTOM auto-docks): instead we forward it a WM_SIZE so it
    /// re-docks across the new width, then re-divide its panes (`setStatusParts` against the new client
    /// width) so per-pane boundaries track the resize.
    /// Re-prime everything that is a function of DPI, then rebuild. Called from WM_DPICHANGED.
    ///
    /// Order matters: the font and the metric set must BOTH be replaced before anything re-measures,
    /// or the pass mixes the old font's text extents with the new DPI's pad budget. The child widgets
    /// are re-sent the new font because WM_SETFONT is a one-shot — a child keeps whatever font it was
    /// last handed, so a window that only relaid out would move correctly sized boxes around text that
    /// is still rendered at the old DPI.
    fn reprimeForDpi(self: *Window) void {
        const new_dpi = dpiForWindow(self.hwnd);
        if (new_dpi == self.dpi and self.measure_ctx.font != null) return; // nothing actually changed
        self.dpi = new_dpi;
        self.pixel_metrics = win32_pixel_metrics.scaledFor(new_dpi);
        self.measure_ctx = primeMeasureFont(self.hwnd);
        if (self.measure_ctx.font) |font| {
            for (self.widgets[0..self.n_widgets]) |e| {
                if (e.hwnd != null) _ = SendMessageW(e.hwnd, WM_SETFONT, @intFromPtr(font), 1);
            }
        }
        self.relayout();
    }

    fn relayout(self: *Window) void {
        if (self.root == null) return;
        self.layoutTree();
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.kind == .statusbar) {
                _ = SendMessageW(e.hwnd, WM_SIZE, 0, 0); // let the auto-docked bar re-stretch to the new width
                const sb: *const prism.StatusBar = @fieldParentPtr("control", e.control);
                setStatusParts(e.hwnd, sb); // re-divide the parts against the new bar width
                continue;
            }
            // Toolbar per-button entries share the toolbar HWND but `control` = the child Button.
            // A Button's rect is the toolbar-relative cell layout — NOT the toolbar HWND position. Skip
            // MoveWindow for these sub-entries (the toolbar HWND entry, whose control IS the ToolBar,
            // handles the move). Detect: kind == .toolbar AND control's widget returns != .toolbar kind
            // (i.e., the control is a child button, not the ToolBar itself).
            if (e.kind == .toolbar) {
                const is_bar_entry = if (e.control.vtable.widget) |wfn| wfn(e.control).kind == .toolbar else false;
                if (!is_bar_entry) continue; // per-button sub-entry — skip MoveWindow
                // This is the toolbar bar entry; fall through to MoveWindow the whole HWND below.
            }
            // Rebar child toolbars: the rebar manages its band geometry internally — skip MoveWindow for
            // any entry flagged as a rebar child (the rebar HWND entry is NOT flagged, so it gets moved).
            if (e.rebar_child) continue;
            const r = e.control.rect;
            _ = MoveWindow(e.hwnd, @intCast(r.x), @intCast(r.y), @intCast(r.w), @intCast(r.h), 1);
            // For a numericupdown, re-issue UDM_SETBUDDY so the spinner auto-repositions alongside the
            // newly moved EDIT (UDS_ALIGNRIGHT positions it on initial link; a re-link re-positions it).
            if (e.kind == .numericupdown) {
                if (e.buddy_hwnd) |sp| _ = SendMessageW(sp, UDM_SETBUDDY, @intFromPtr(e.hwnd), 0);
            }
            // An owner-draw child must re-rasterize at the new size: MoveWindow + the class's CS_HREDRAW|
            // CS_VREDRAW already invalidate it, but force a repaint so the cell grid re-tiles cleanly.
            if (e.owner_draw) _ = InvalidateRect(e.hwnd, null, 1);
            // A scroll host's viewport just moved to `r` (its new arranged rect): refresh both axes'
            // SetScrollInfo range/page against the new viewport size (the max scroll position shifts with
            // it) and re-derive child positions from the (possibly re-clamped) offset — `scroll_child`
            // entries need no special handling above (their MoveWindow is already relative to the ACTUAL
            // win32 parent, the host, not `self.hwnd`).
            if (e.kind == .scrollviewer) {
                if (e.control.vtable.widget) |wfn| {
                    const spec = wfn(e.control);
                    const hinfo = scrollHostRangeInfo(spec.content_w, r.w, spec.scroll_x);
                    const vinfo = scrollHostRangeInfo(spec.content_h, r.h, spec.scroll_y);
                    _ = SetScrollInfo(e.hwnd, SB_HORZ, &hinfo, 1);
                    _ = SetScrollInfo(e.hwnd, SB_VERT, &vinfo, 1);
                    self.repositionScrollChildren(e.hwnd, spec.scroll_x, spec.scroll_y);
                }
            }
        }
    }

    /// Reposition every realized widget whose immediate native parent is `host` (a `.scrollviewer` scroll
    /// host) so it lands at its already-correct LOCAL rect minus the current `(scroll_x, scroll_y)`. Win32
    /// `MoveWindow` positions are always relative to the IMMEDIATE parent, and `ScrollViewer.arrangeFn`
    /// arranges its child at a (0,0) origin regardless of the viewport rect (scroll_viewer.zig), so every
    /// descendant's `control.rect` is ALREADY host-local — re-deriving from it is the flat-parented
    /// backend's whole answer to "scroll a child window" (every other widget kind parents flat to the
    /// top-level window, so there is no existing nested-HWND scroll primitive to reuse here). A child
    /// scrolled above/left of the viewport lands at a NEGATIVE coordinate — fine, `host` clips it (a win32
    /// child window is always clipped to its immediate parent's client rect). Driven from BOTH the native
    /// drag path (`scrollHostProc`'s WM_HSCROLL/WM_VSCROLL) and the model-driven path (`sync`'s
    /// `.scrollviewer` push, `relayout`'s viewport-resize refresh above), so a Signal-driven `ensureVisible`
    /// and a mouse-dragged native thumb converge on the same visual result.
    fn repositionScrollChildren(self: *Window, host: HWND, scroll_x: u16, scroll_y: u16) void {
        for (self.widgets[0..self.n_widgets]) |we| {
            if (GetParent(we.hwnd) != host) continue;
            const rc = we.control.rect;
            const x: i32 = @as(i32, rc.x) - @as(i32, scroll_x);
            const y: i32 = @as(i32, rc.y) - @as(i32, scroll_y);
            _ = MoveWindow(we.hwnd, x, y, @intCast(rc.w), @intCast(rc.h), 1);
        }
    }

    /// Push reactive model changes to the native widgets — the MVVM loop's native half. A bound `Signal`
    /// change updates the prism `Control` (sets `needs_render`); this walks the realized widget map and,
    /// for each control flagged dirty, RE-READS its `widget()` descriptor and pushes it to the HWND:
    /// `SetWindowTextW` for a label/button caption, `BM_SETCHECK` for a checkbox whose `checked` flipped.
    /// The control's render-dirty flag is cleared after pushing, so a clean tick costs only the scan.
    ///
    /// The app calls this from its message loop — here a `WM_TIMER` tick (see `startSync`) drives it, but
    /// it can also be called after dispatching input. It does NOT relayout (a caption change that would
    /// resize the widget is out of scope — the native widget keeps its arranged rect; a measure-affecting
    /// change should also `relayout`, a noted follow-on).
    pub fn sync(self: *Window) void {
        // The overlay reconcile rides the SAME model→view fold (01M28MT3F, rendering-projections.md
        // §3a item 1), gated on the layer's change generation read through this window's OWN last-seen
        // value — the per-consumer signal every cell projection reads. `bounds` is published here for the
        // same reason the terminal loops publish theirs: a control that opens an entry sizes and clamps
        // it against the LIVE projection's surface, which under a native run is the client area in
        // PIXELS (`ContextMenu.rectFor`, the Repl's completion popup, the C ABI's
        // `prism_contextmenu_open` — c-abi.md §9b).
        if (self.overlay) |layer| {
            var rc: RECT = undefined;
            _ = GetClientRect(self.hwnd, &rc);
            const client = coords.sizeFromExtent(.host_px, rc.right - rc.left, rc.bottom - rc.top);
            layer.bounds = .{ .w = client.w, .h = client.h };
            if (layer.changedSince(&self.overlay_seen)) self.reconcileOverlay();
        }
        for (self.widgets[0..self.n_widgets]) |e| {
            // An owner-draw composite re-rasterizes on a model change ANYWHERE in its subtree: a
            // `.visual` invalidate marks ONLY the touched node (control.zig — no upward spine walk),
            // and a composite's dirty node is usually a CHILD (a Repl keystroke dirties its Console,
            // never the Repl root), so gating on the root's own flag missed every keystroke — typed
            // input only appeared when Enter happened to dirty the root (found live, the commlink win
            // GUI's first real session). Walk the subtree; its WM_PAINT re-renders the whole cell
            // Surface anyway, and the flags are cleared here so a quiescent composite goes back to
            // costing nothing. It has no `widget()` descriptor to push.
            if (e.owner_draw) {
                if (subtreeNeedsRender(e.control)) {
                    _ = InvalidateRect(e.hwnd, null, 1);
                    clearSubtreeRender(e.control);
                }
                continue;
            }
            if (!e.control.needs_render) continue;
            const spec = if (e.control.vtable.widget) |w| w(e.control) else continue;
            switch (e.kind) {
                .label, .button, .edit, .group => {
                    // `group` caption + the text leaves: SetWindowTextW (a groupbox's title IS its window text).
                    var buf: [512]u16 = undefined;
                    if (toWide(&buf, spec.text)) |wide| {
                        _ = SetWindowTextW(e.hwnd, wide);
                    } else |_| {}
                },
                .textarea => {
                    // Same push as `.edit` — `spec.text` is already CRLF-joined by `TextArea.widgetFn` —
                    // but through the LARGE module scratch (single UI thread): a chat-log TextArea
                    // (01KZYVNE8) is thousands of bytes, and the old 512-unit stack buffer made toWide
                    // FAIL (error, not truncate) ⇒ the push silently vanished once the log grew.
                    // The at-bottom check must read the scroll state BEFORE the text push resets it.
                    // At-bottom iff nPos has reached the top of the last page (nPos + nPage > nMax,
                    // GetScrollInfo's inclusive-nMax convention); a scrollbar-less short log reads
                    // 0+0 >= 0 → pinned, the right default.
                    var si = SCROLLINFO{ .fMask = SIF_ALL };
                    const was_at_bottom = if (spec.follow_tail and GetScrollInfo(e.hwnd, SB_VERT, &si) != 0)
                        si.nPos + @as(i32, @intCast(si.nPage)) >= si.nMax
                    else
                        true;
                    if (toWide(&textarea_wide_buf, spec.text)) |wide| {
                        _ = SetWindowTextW(e.hwnd, wide);
                        if (spec.follow_tail and was_at_bottom) {
                            // The LOG stance: pin the view to the end after every push (caret to the
                            // text end, then scroll the caret into view — the EDIT idiom) — but ONLY
                            // when the reader was already at the bottom: a paged-up reader
                            // (PgUp, 01KZZ6HWB) must not be yanked down by every arriving message
                            // (the standard chat-log contract). Paging back to the bottom re-pins.
                            _ = SendMessageW(e.hwnd, EM_SETSEL, 0x0FFF_FFFF, 0x0FFF_FFFF);
                            _ = SendMessageW(e.hwnd, EM_SCROLLCARET, 0, 0);
                        }
                    } else |_| {}
                },
                .checkbox, .radio => {
                    _ = SendMessageW(e.hwnd, BM_SETCHECK, if (spec.checked) 1 else 0, 0);
                },
                .progress => {
                    _ = SendMessageW(e.hwnd, PBM_SETPOS, progressPos(spec.value), 0);
                },
                .slider => {
                    _ = SendMessageW(e.hwnd, TBM_SETPOS, 1, trackbarPos(spec.value));
                },
                .combo => {
                    _ = SendMessageW(e.hwnd, CB_SETCURSEL, spec.selected, 0);
                },
                .listbox => {
                    _ = SendMessageW(e.hwnd, LB_SETCURSEL, spec.selected, 0);
                },
                // The tab strip's selected page is OS-driven; the page-content HWND swap on TCN_SELCHANGE
                // is the noted follow-on (we realize the strip, not the page swap), so no sync push here.
                .tab => {},
                // Re-push the pane texts (a bound pane Signal changed) — re-divides parts + sets each text.
                .statusbar => {
                    const sb: *const prism.StatusBar = @fieldParentPtr("control", e.control);
                    setStatusParts(e.hwnd, sb);
                },
                // A native tree/table content change is reconciled incrementally: update the cells/labels
                // that actually changed and insert/delete only the trailing rows, leaving the OS-owned
                // selection (and a tree's expand/collapse) untouched. Structural tree changes fall back to a
                // clear+repopulate inside `syncTree`. Selection stays OS-driven (no SETITEMSTATE here).
                .tree => syncTree(e.hwnd, spec.tree_nodes),
                .table => syncTable(e.hwnd, spec.columns, spec.table_rows),
                .scrollbar => {
                    // Model value or thumb_ratio changed: update the native scrollbar's pos/page/range.
                    const si = scrollbarInfo(spec.value, spec.thumb_ratio);
                    _ = SetScrollInfo(e.hwnd, SB_CTL, &si, 1);
                },
                .numericupdown => {
                    // Push the new value to the updown spinner via UDM_SETPOS32. UDS_SETBUDDYINT will
                    // auto-format the integer into the buddy EDIT, so the visible text stays in sync.
                    const nud_pos: i32 = @intFromFloat(@round(spec.value));
                    if (e.buddy_hwnd) |sp| _ = SendMessageW(sp, UDM_SETPOS32, 0, @intCast(nud_pos));
                },
                // Toolbar buttons are OS-drawn + enabled/disabled by the OS; a content change would need
                // a full re-population (a noted follow-on). The toolbar HWND entry and each button-child
                // entry share the same HWND; just clear the dirty flag — no push needed for static buttons.
                .toolbar => {},
                // Rebar: the container geometry is static (bands are resize-by-user); no sync push needed.
                .rebar => {},
                // A model-driven scroll change (e.g. `ensureVisible`, or a Signal that resized the child
                // content) — re-push both axes' range/page/pos and reposition the realized children to
                // match, converging with a native scrollbar-drag's own immediate push (`scrollHostProc`).
                .scrollviewer => {
                    const vp = e.control.rect;
                    const hinfo = scrollHostRangeInfo(spec.content_w, vp.w, spec.scroll_x);
                    const vinfo = scrollHostRangeInfo(spec.content_h, vp.h, spec.scroll_y);
                    _ = SetScrollInfo(e.hwnd, SB_HORZ, &hinfo, 1);
                    _ = SetScrollInfo(e.hwnd, SB_VERT, &vinfo, 1);
                    self.repositionScrollChildren(e.hwnd, spec.scroll_x, spec.scroll_y);
                },
                // Popup-family kinds + Tooltip never produce a WidgetEntry (`realize()` returns before
                // pushing one for them — see there), so `e.kind` can never actually be one of these.
                .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
            }
            e.control.needs_render = false; // pushed ⇒ clean, so we don't re-push every tick
        }
    }

    /// Does any node in this control's subtree need a render pass? The owner-draw dirty test
    /// (`sync` above): a composite is repainted as a whole, so dirt anywhere inside it means the
    /// DIB must re-rasterize — the subtree walk is what a `.visual` invalidate's mark-only-self
    /// semantics require of a whole-composite consumer.
    fn subtreeNeedsRender(c: *prism.Control) bool {
        if (c.needs_render) return true;
        for (c.vtable.children(c)) |k| if (subtreeNeedsRender(k)) return true;
        return false;
    }

    /// Clear `needs_render` across the subtree — paired with `subtreeNeedsRender` after the
    /// composite's InvalidateRect is queued, so a quiescent composite stops re-invalidating.
    fn clearSubtreeRender(c: *prism.Control) void {
        c.needs_render = false;
        for (c.vtable.children(c)) |k| clearSubtreeRender(k);
    }

    /// Install a `WM_TIMER` tick that calls `sync()` on its own cadence — the live demonstration that a
    /// `Signal` change reaches the HWND without the app threading a manual sync call. `pumpUntilClosed`
    /// can run unattended and the UI still tracks the model. `present` must have run first (USERDATA set).
    pub fn startSync(self: *Window) void {
        _ = SetTimer(self.hwnd, SYNC_TIMER_ID, SYNC_TIMER_MS, null);
    }
    /// Stop the sync tick (optional; the timer dies with the window anyway).
    pub fn stopSync(self: *Window) void {
        _ = KillTimer(self.hwnd, SYNC_TIMER_ID);
    }

    /// Install the keyboard focus ring (native-mode typing for cell-composite controls). The ring must
    /// outlive the message loop — it lives in the caller's frame, like the terminal loop's. Call after
    /// `present` (routing needs USERDATA, which `present` sets).
    pub fn setFocusRing(self: *Window, ring: *prism.FocusRing) void {
        self.focus_ring = ring;
    }

    /// One WM_CHAR code unit → u21 → the ring. Folds a UTF-16 surrogate pair (two WM_CHARs) into one
    /// codepoint; an unpaired half is dropped (malformed input, nothing sane to route).
    fn onChar(self: *Window, cu: u16) void {
        if (cu >= 0xD800 and cu <= 0xDBFF) { // high surrogate: park until the low half arrives
            self.pending_high_surrogate = cu;
            return;
        }
        var key: u21 = cu;
        if (cu >= 0xDC00 and cu <= 0xDFFF) { // low surrogate: fold with the parked high half
            const hi = self.pending_high_surrogate;
            self.pending_high_surrogate = 0;
            if (hi == 0) return; // unpaired low half: drop
            key = 0x10000 + ((@as(u21, hi) - 0xD800) << 10) + (@as(u21, cu) - 0xDC00);
        } else {
            self.pending_high_surrogate = 0; // any non-surrogate voids a dangling high half
        }
        self.routeKey(key);
    }

    /// Route a neutral key code through the focus ring (no ring installed ⇒ inert, the pre-existing
    /// click-only native mode). The focused owner-draw entry is then invalidated UNCONDITIONALLY:
    /// a composite may hide its internals from `children()` (Repl's embedded Console — "not a
    /// separate tree node"), so neither the root flag NOR the subtree walk can see the keystroke's
    /// dirt; the focus target is known right here, which is the one place the blindness is
    /// bridgeable (found live: typed text in the commlink win GUI stayed invisible until Enter
    /// dirtied the composite root). A repaint on an ignored key is a wasted DIB blit, not a bug.
    fn routeKey(self: *Window, key: u21) void {
        // THE ONE KEY RULE, in every projection (§3a item 3; `OverlayLayer.routeKey`, `prism_tree_key`,
        // both terminal loops through `prism.routeLoopKey`): the topmost entry with a wired `on_key`
        // owns the keyboard EXCLUSIVELY — consumed or not, nothing behind it sees the key, so an open
        // menu's Escape closes the menu and can never reach the ring or a quit path. A key-transparent
        // entry (a Tooltip, the Repl's CompletionPopup) passes keys through to that owner, or, when no
        // entry owns them, to the main tree's `FocusRing` — whose owner may drive the popup through its
        // own API (Repl → CompletionPopup). The native projection REALIZES that rule here rather than
        // replacing it; the non-activating surfaces (§3a item 3) are what keep it true, since an
        // activating shell would take these keys before this function ever ran.
        if (self.overlay) |layer| {
            if (layer.routeKey(key) != null) {
                self.sync(); // the owner may have moved a highlight or closed a level
                return;
            }
        }
        const ring = self.focus_ring orelse return;
        _ = ring.handleKey(key);
        if (ring.focused()) |f| {
            for (self.widgets[0..self.n_widgets]) |e| {
                if (e.owner_draw and e.control == f) {
                    _ = InvalidateRect(e.hwnd, null, 1);
                    break;
                }
            }
        }
        self.sync();
    }

    /// A child widget sent a WM_COMMAND: `id` = its control id, `notify` = the HIWORD notification code.
    /// A button click / checkbox-radio toggle drives the bound control BY VERB (the same cap-checked path
    /// an agent or the keyboard uses). A combo's CBN_SELCHANGE reads the new index off the HWND and drives
    /// the ComboBox's selection (reactive). A listbox's LBN_SELCHANGE drives `list.setSelected` (reactive).
    /// A numericupdown's EN_CHANGE on the buddy EDIT is not the primary path (UDN_DELTAPOS in WM_NOTIFY
    /// drives the value); we ignore EN_CHANGE here since the sync path pushes UDM_SETPOS32 anyway.
    fn onCommand(self: *Window, id: u16, notify: u16) void {
        if (id == 0 or id > self.n_widgets) return;
        const e = self.widgets[id - 1];
        switch (e.kind) {
            // The control's OWN `invoke_caps`, resolved by `win32_activation.activationCaps` — the
            // same set its keyboard path presents (`Button.onKeyFn`, `Checkbox.onKeyFn`,
            // `RadioButton.onKeyFn`), which is what this function's doc comment above already claims.
            // Passing a bare `.{}` here made the MOUSE strictly weaker than the KEYBOARD: a host that
            // set `invoke_caps` got its cap-gated action on Enter/Space and silence on click
            // (01M2EZYZ1S). The answer lives in that host-testable module rather than in a switch here
            // precisely so it CAN be asserted — nothing on this path runs under any gate.
            .button => prism.invokeAction(e.control, .invoke, activation.activationCaps(e.control)) catch {},
            // the native auto-checkbox/radio already flipped its own display; mirror it through the verb
            .checkbox, .radio => prism.invokeAction(e.control, .toggle, activation.activationCaps(e.control)) catch {},
            .combo => {
                // CBN_SELCHANGE: the user picked a new item. Read the native selection, drive the ComboBox.
                if (notify == CBN_SELCHANGE) {
                    const sel = SendMessageW(e.hwnd, CB_GETCURSEL, 0, 0);
                    if (sel != CB_ERR) {
                        const cb: *prism.ComboBox = @fieldParentPtr("control", e.control);
                        cb.setIndex(@intCast(sel)); // reactive: writes the bound Signal + fires on_change
                    }
                }
            },
            .listbox => {
                // LBN_SELCHANGE: the user selected a row. Read the native selection and drive List.setSelected
                // (reactive: writes the bound Signal(usize) if one is set, fires on_change, invalidates).
                // LBN_DBLCLK: the user double-clicked a row — treat as a confirmed selection (on_confirm fires).
                if (notify == LBN_SELCHANGE or notify == LBN_DBLCLK) {
                    const sel = SendMessageW(e.hwnd, LB_GETCURSEL, 0, 0);
                    if (sel != CB_ERR) { // CB_ERR == LB_ERR (-1) — no selection
                        const lst: *prism.List = @fieldParentPtr("control", e.control);
                        const confirm = (notify == LBN_DBLCLK); // double-click fires on_confirm; single-select does not
                        lst.setSelected(@intCast(sel), confirm);
                    }
                }
            },
            // numericupdown: the buddy EDIT may send EN_CHANGE on every keystroke. The authoritative path
            // is UDN_DELTAPOS (WM_NOTIFY) which we handle in wndProc; ignore EN_CHANGE here to avoid
            // double-driving the model (the sync tick pushes the canonical value back via UDM_SETPOS32).
            .numericupdown => {},
            // A toolbar button click: the WidgetEntry's `control` is the prism child the button maps to
            // (set per-button in realize's multi-entry loop). Invoke it. The toolbar HWND's own entry (the
            // first one, for MoveWindow) has `control` = the ToolBar itself — invoking it would fire the
            // toolbar's own .invoke action (none by default). The per-child entries have `control` = child.
            .toolbar => prism.invokeAction(e.control, .invoke, .{}) catch {},
            // label/edit/progress/group aren't verb-activated leaves; slider+scrollbar are WM_HSCROLL/
            // WM_VSCROLL (not WM_COMMAND); tab is WM_NOTIFY; statusbar is display-only; tree/table
            // selection is OS-driven via WM_NOTIFY (NM_*/LVN_*/TVN_*; driving prism cursor = follow-on).
            .label, .edit, .progress, .group, .slider, .scrollbar, .tab, .statusbar, .tree, .table, .rebar => {},
            // A scroll host's frame scrollbar is WM_HSCROLL/WM_VSCROLL sent directly to ITS OWN WndProc
            // (`scrollHostProc`), never WM_COMMAND to the top-level window — same reasoning as slider/scrollbar.
            .scrollviewer => {},
            // Same one-way push as `.edit` (see the file-header note in text_area.zig): the win32 backend
            // does not read EN_CHANGE keystrokes back out of a multiline EDIT into the model today.
            .textarea => {},
            // Popup-family kinds + Tooltip never produce a WidgetEntry (see `sync()`'s matching arm above).
            .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
        }
    }

    /// The tab strip fired TCN_SELCHANGE (the user clicked a tab). Find the TabControl that owns this HWND,
    /// read the new selected tab index off the strip, and drive the prism TabControl's selection so the
    /// correct page realizes + the bound Signal updates. Re-realizes the body so the new page's subtree
    /// becomes the live child HWNDs (the previous page's widgets are destroyed first).
    fn onTabSelChange(self: *Window, from: HWND) void {
        const e = self.widgetByHwnd(from) orelse return;
        if (e.kind != .tab) return;
        const sel = SendMessageW(from, TCM_GETCURSEL, 0, 0);
        if (sel < 0) return;
        const new_page: i16 = @intCast(sel);
        const tc: *prism.TabControl = @fieldParentPtr("control", e.control);
        tc.selectTab(@intCast(sel)); // reactive: the bound Signal updates, the page subtree re-lays-out
        // Use the per-page HWND show/hide cache (01KW18210) when available — check whether any widget
        // carries a non−1 tab_page tag (set by realizeTabPages). If the cache is warm (at least one
        // cached entry exists), show/hide page groups instead of destroying + recreating the whole set.
        var has_cache = false;
        for (self.widgets[0..self.n_widgets]) |we| {
            if (we.tab_page >= 0) {
                has_cache = true;
                break;
            }
        }
        if (has_cache) {
            // Show/hide pass: hide all entries NOT on new_page, show all on new_page.
            // Suppress painting across the whole show/hide batch so the window updates atomically.
            _ = SendMessageW(self.hwnd, WM_SETREDRAW, 0, 0);
            for (self.widgets[0..self.n_widgets]) |we| {
                if (we.tab_page < 0) continue; // non-page widget (the tab strip itself etc.)
                if (we.tab_page == new_page) {
                    _ = ShowWindow(we.hwnd, SW_SHOW);
                } else {
                    _ = ShowWindow(we.hwnd, SW_HIDE);
                }
            }
            _ = SendMessageW(self.hwnd, WM_SETREDRAW, 1, 0);
            _ = RedrawWindow(self.hwnd, null, null, RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN | RDW_UPDATENOW);
        } else {
            // Cache miss (realizeTabPages didn't run for this window, e.g. an older present() call):
            // fall back to the original destroy+recreate path.
            self.rebuildBody();
        }
    }

    /// A trackbar (slider) thumb moved (WM_HSCROLL from a `.slider` kind). Find the Slider that owns this
    /// HWND, read its native position (TBM_GETPOS), normalize to [0,1] → the slider's [min,max], and drive
    /// the bound value through `setValue` — the SAME reactive path the keyboard uses.
    fn onSliderScroll(self: *Window, from: HWND) void {
        const e = self.widgetByHwnd(from) orelse return;
        if (e.kind != .slider) return;
        // Guard the cast on the real vtable — a ScrollBar now has its own `.scrollbar` kind and is no longer
        // mis-routed here, but the vtable guard is kept as a belt-and-suspenders defence.
        const sl = prism.Slider.fromControl(e.control) orelse return;
        const pos = SendMessageW(from, TBM_GETPOS, 0, 0); // 0..TRACKBAR_MAX
        const norm: f32 = @as(f32, @floatFromInt(@max(0, @min(pos, TRACKBAR_MAX)))) / @as(f32, @floatFromInt(TRACKBAR_MAX));
        sl.setValue(sl.min + norm * (sl.max - sl.min)); // de-normalize onto the slider's range, then drive
    }

    /// A standalone scrollbar thumb moved (WM_HSCROLL or WM_VSCROLL from a `.scrollbar` kind). Read the
    /// new position from the scroll code + HIWORD, normalize to [0,1], and drive the bound ScrollBar value
    /// through `setValue` (fires `on_change`, writes the Signal if bound — the same reactive path).
    ///
    /// Scroll codes: SB_THUMBTRACK (live drag) → HIWORD(wParam) is the drag position (direct);
    ///               SB_THUMBPOSITION (drag released) → HIWORD(wParam) is the final position;
    ///               SB_LINEUP/SB_LINEDOWN → step by one scroll-unit (small delta);
    ///               SB_PAGEUP/SB_PAGEDOWN → step by nPage (one thumb's worth);
    ///               SB_TOP/SB_BOTTOM → jump to min/max;
    ///               SB_ENDSCROLL → no-op (drag complete, already at the right pos).
    fn onScrollBarScroll(self: *Window, from: HWND, wparam: WPARAM) void {
        const e = self.widgetByHwnd(from) orelse return;
        if (e.kind != .scrollbar) return;
        const sb: *prism.ScrollBar = @fieldParentPtr("control", e.control);

        const code: u16 = @truncate(wparam);
        const hi: i32 = @intCast(@as(i16, @truncate(@as(isize, @bitCast(wparam >> 16)))));

        // For thumb-track/thumb-position the HIWORD is the absolute drag position — use it directly
        // (a GetScrollInfo call is also correct here but the HIWORD is the authoritative live value).
        // For all other codes we query the current nPos + nPage from GetScrollInfo to compute the new pos.
        if (code == SB_THUMBTRACK or code == SB_THUMBPOSITION) {
            // hi is the track position; read nPage to normalize over the right travel.
            var si = SCROLLINFO{ .fMask = SIF_PAGE };
            _ = GetScrollInfo(from, SB_CTL, &si);
            const norm = scrollbarNormalize(hi, si.nPage);
            sb.setValue(norm);
            return;
        }
        if (code == SB_ENDSCROLL) return; // drag finished, position already committed

        // For the discrete codes (line/page/top/bottom): read the current pos + page from GetScrollInfo,
        // compute the step, then update. SetScrollInfo in `sync()` will push the new nPos on the next tick.
        var si = SCROLLINFO{ .fMask = SIF_ALL };
        if (GetScrollInfo(from, SB_CTL, &si) == 0) return;
        const page_i: i32 = @intCast(si.nPage);
        const new_pos: i32 = switch (code) {
            SB_LINEUP => si.nPos - 1,
            SB_LINEDOWN => si.nPos + 1,
            SB_PAGEUP => si.nPos - page_i,
            SB_PAGEDOWN => si.nPos + page_i,
            SB_TOP => 0,
            SB_BOTTOM => SCROLLBAR_MAX,
            else => si.nPos, // unknown code → no change
        };
        // Clamp to [0, SCROLLBAR_MAX − nPage + 1] (the effective travel).
        const travel = SCROLLBAR_MAX - page_i + 1;
        const clamped = @max(0, @min(new_pos, travel));
        const norm = scrollbarNormalize(clamped, si.nPage);
        sb.setValue(norm);
        // Push the new position back to the native scrollbar immediately so the thumb moves without
        // waiting for the next sync tick (the sync timer runs at 50 ms; the drag feels sluggish otherwise).
        var push = SCROLLINFO{ .fMask = SIF_POS, .nPos = clamped };
        _ = SetScrollInfo(from, SB_CTL, &push, 1);
    }

    /// Find the realized widget entry whose child HWND is `hwnd` (linear scan; the widget set is small).
    fn widgetByHwnd(self: *Window, hwnd: HWND) ?WidgetEntry {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.hwnd == hwnd) return e;
        }
        return null;
    }

    /// The theme of the realized `.table` whose embedded SysHeader32 is `from`, or null. Used by the
    /// NM_CUSTOMDRAW handler to theme a column-header notification (its `hwndFrom` is the header, NOT the
    /// listview, so `widgetByHwnd` won't match it — we scan the recorded `header_hwnd` instead).
    fn themeForHeaderHwnd(self: *Window, from: HWND) ?*const prism.Theme {
        if (from == null) return null;
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.themed_customdraw and e.header_hwnd != null and e.header_hwnd == from) return e.theme_ptr;
        }
        return null;
    }

    /// Dispatch an NM_CUSTOMDRAW (sent for a themed common control) by the realized control kind. Each
    /// native class carries its draw colors in a different payload, so the protocol differs per kind:
    ///   • tree  — color the whole item at item-prepaint (clrText/clrTextBk), CDRF_NEWFONT.
    ///   • table — report mode paints only column 0 at the item stage; ask for per-subitem callbacks and
    ///             theme EACH column at sub-item-prepaint so the whole row is themed (task 01KW49SRT).
    ///   • toolbar — write the NMTBCUSTOMDRAW button colors + USECDCOLORS (task 01KW49SRZ).
    ///   • slider  — FillRect the trackbar channel/thumb (no color fields) (task 01KW49SRZ).
    /// A header notification (the listview's column band) is matched separately via `themeForHeaderHwnd`.
    /// Non-themed controls / unmatched senders fall through to CDRF_DODEFAULT (the OS default paint).
    fn handleCustomDraw(self: *Window, from: HWND, lp: LPARAM) LRESULT {
        if (self.widgetByHwnd(from)) |e| {
            if (e.themed_customdraw) {
                if (e.theme_ptr) |th| {
                    const stage = stageOf(lp);
                    switch (e.kind) {
                        .tree => switch (stage) {
                            CDDS_PREPAINT => return CDRF_NOTIFYITEMDRAW,
                            CDDS_ITEMPREPAINT => {
                                const cd: *NMTVLVCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
                                const selected = (cd.nmcd.uItemState & CDIS_SELECTED) != 0;
                                const colors = themedItemColors(th, selected);
                                cd.clrText = colors.text;
                                cd.clrTextBk = colors.text_bk;
                                return CDRF_NEWFONT;
                            },
                            else => return CDRF_DODEFAULT,
                        },
                        .table => {
                            const cd: *NMLVCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
                            switch (stage) {
                                CDDS_PREPAINT => return CDRF_NOTIFYITEMDRAW,
                                CDDS_ITEMPREPAINT => {
                                    // Set the row's column-0 colors AND request per-column callbacks so the
                                    // whole row is themed (report mode only paints column 0 at this stage).
                                    const selected = (cd.nmcd.uItemState & CDIS_SELECTED) != 0;
                                    const colors = themedItemColors(th, selected);
                                    cd.clrText = colors.text;
                                    cd.clrTextBk = colors.text_bk;
                                    return CDRF_NEWFONT | CDRF_NOTIFYSUBITEMDRAW;
                                },
                                CDDS_SUBITEMPREPAINT => {
                                    // One column's cell. The themed surface is uniform, so every subitem
                                    // gets the row's themed colors (full-row theming). `cd.iSubItem` names
                                    // the column if a future per-column tint is wanted.
                                    const selected = (cd.nmcd.uItemState & CDIS_SELECTED) != 0;
                                    const colors = themedItemColors(th, selected);
                                    cd.clrText = colors.text;
                                    cd.clrTextBk = colors.text_bk;
                                    return CDRF_NEWFONT;
                                },
                                else => return CDRF_DODEFAULT,
                            }
                        },
                        .toolbar => return themeToolbarCustomDraw(th, lp, stage),
                        .slider => return themeTrackbarCustomDraw(th, lp, stage),
                        else => return CDRF_DODEFAULT,
                    }
                }
            }
        }
        // The SysHeader32 (the listview's embedded column-header band) sends NM_CUSTOMDRAW to its
        // parent (the SysListView32). The listview automatically forwards the header's WM_NOTIFY to
        // the listview's parent (the prism window) — MSDN "List-View Controls — About List-View
        // Controls": "Because the header control belongs to the list-view control, its notifications
        // are forwarded to the list-view control's parent window. However, the hwndFrom member of
        // the NMHDR structure in the forwarded notification identifies the header control, not the
        // list-view control." No subclassing required.
        // `widgetByHwnd(from)` misses the header (not in our widget list); `themeForHeaderHwnd`
        // scans for the recorded `header_hwnd` and matches by HWND.
        // VERIFIED (2026-07-16, real Windows via WSL interop, tracker 01KXK2Q7B): a real SysListView32's
        // embedded SysHeader32, forced to repaint, sends WM_NOTIFY whose `hwndFrom` equals exactly the
        // HWND `LVM_GETHEADER` returns — the MSDN quote above is CONFIRMED, not just documented. See
        // "LVCOLUMNW/LVITEMW + LVM_GETHEADER hwndFrom forwarding…" in the verify probe below. (This also
        // required embedding the same comctl32-v6 manifest the real app ships with — see the probe's own
        // header comment for why a bare unmanifested test binary gave a false negative here.)
        if (self.themeForHeaderHwnd(from)) |th| return themeHeaderCustomDraw(th, lp);
        return CDRF_DODEFAULT;
    }

    /// Find a realized widget entry by its `buddy_hwnd` (the companion HWND, e.g. the updown spinner for
    /// a `.numericupdown` entry). Used to route `WM_NOTIFY`/`UDN_DELTAPOS` from the spinner back to the
    /// prism `NumericUpDown` (the spinner has no control id, so `widgetByHwnd` on `hwndFrom` won't match
    /// the EDIT entry — we match by `buddy_hwnd` instead).
    fn widgetByBuddyHwnd(self: *Window, hwnd: HWND) ?*WidgetEntry {
        for (self.widgets[0..self.n_widgets]) |*e| {
            if (e.buddy_hwnd != null and e.buddy_hwnd == hwnd) return e;
        }
        return null;
    }

    /// An updown spinner fired UDN_DELTAPOS (lParam → NMUPDOWN). Find the NumericUpDown entry whose
    /// buddy_hwnd is `spinner`, then adjust the prism value by `iDelta * nud_step`. The updown's native
    /// position is ALSO stepped by the OS (return 0 = allow it) so UDS_SETBUDDYINT writes the new integer
    /// into the EDIT; the sync tick then re-pushes via UDM_SETPOS32 to keep the native + model in sync.
    fn onNudDelta(self: *Window, spinner: HWND, lp: LPARAM) void {
        const e = self.widgetByBuddyHwnd(spinner) orelse return;
        if (e.kind != .numericupdown) return;
        const nm: *const NMUPDOWN = @ptrFromInt(@as(usize, @bitCast(lp)));
        const nud: *prism.NumericUpDown = @fieldParentPtr("control", e.control);
        // iDelta is positive for ↑ (increment) and negative for ↓ (decrement).
        nud.adjust(nm.iDelta); // adjust clamps to [min, max] and fires on_change + invalidates
    }

    /// TVN_SELCHANGEDW: the user selected a different node in a SysTreeView32. Read the row index
    /// from `itemNew.lParam` (stored during `populateTree`) and drive the prism TreeView cursor.
    /// No-ops if the sending HWND isn't a realized `.tree` entry or the row index is out of range.
    fn onTreeSelChange(self: *Window, lp: LPARAM) void {
        const nmtv: *const NMTREEVIEWW = @ptrFromInt(@as(usize, @bitCast(lp)));
        const e = self.widgetByHwnd(nmtv.hdr.hwndFrom) orelse return;
        if (e.kind != .tree) return;
        const row_idx: usize = @intCast(@max(0, nmtv.itemNew.lParam));
        const tv = prism.TreeView.fromControl(e.control) orelse return;
        tv.setCursor(row_idx);
    }

    /// LVN_ITEMCHANGED: an item in a SysListView32 changed state. We only act when the new state
    /// includes LVIS_SELECTED (i.e. a row was newly selected). Drives the prism TableView row cursor.
    fn onListItemChange(self: *Window, lp: LPARAM) void {
        const nmlv: *const NMLISTVIEW = @ptrFromInt(@as(usize, @bitCast(lp)));
        // Only act when LVIS_SELECTED is newly set (avoid spurious fires on deselect of the old row).
        if ((nmlv.uChanged & LVIF_STATE) == 0) return;
        if ((nmlv.uNewState & LVIS_SELECTED) == 0) return;
        if (nmlv.iItem < 0) return;
        const e = self.widgetByHwnd(nmlv.hdr.hwndFrom) orelse return;
        if (e.kind != .table) return;
        const tv = prism.TableView.fromControl(e.control) orelse return;
        tv.setRowCursor(.at(@intCast(nmlv.iItem))); // iItem indexes the display-ordered table_rows
    }

    /// Destroy a realized widget entry's HWND and free its owner-draw heap data (if any). Used by teardown +
    /// rebuild so an owner-draw composite's `OwnerDrawData` never leaks across a tab swap / window close.
    fn destroyEntry(e: WidgetEntry) void {
        // For a `.numericupdown`, `buddy_hwnd` is the updown spinner; destroy it first so it's
        // unlinked before the buddy EDIT goes away (avoids a stale-buddy notification on teardown).
        if (e.buddy_hwnd) |bh| _ = DestroyWindow(bh);
        // Toolbar per-button entries share the toolbar HWND with the bar entry. Only the bar entry
        // (whose control IS the ToolBar, identified by widget().kind == .toolbar) destroys the HWND;
        // per-button entries skip DestroyWindow to avoid double-destroying the same handle.
        if (e.kind == .toolbar) {
            const is_bar_entry = if (e.control.vtable.widget) |wfn| wfn(e.control).kind == .toolbar else false;
            if (!is_bar_entry) {
                // per-button sub-entry: HWND is the toolbar, already handled by the bar entry
                if (e.od_data) |d| std.heap.page_allocator.destroy(d);
                return;
            }
        }
        // Rebar child entries (toolbars parented to a rebar HWND, flagged `rebar_child`): the rebar's
        // own DestroyWindow will reap all its children. Skip individual DestroyWindow for these to
        // avoid destroying already-gone HWNDs; just free any heap data.
        if (e.rebar_child) {
            if (e.od_data) |d| std.heap.page_allocator.destroy(d);
            return;
        }
        // Scroll-host children (flagged `scroll_child`): the host's own entry destroys first (a lower
        // `n_widgets` index — see `realize`'s `.scrollviewer` branch), which cascades its native children.
        // Skip a second DestroyWindow on these (already-dead) handles; just free any heap data.
        if (e.scroll_child) {
            if (e.od_data) |d| std.heap.page_allocator.destroy(d);
            return;
        }
        _ = DestroyWindow(e.hwnd);
        if (e.od_data) |d| std.heap.page_allocator.destroy(d);
        if (e.sh_data) |d| std.heap.page_allocator.destroy(d);
    }

    /// Tear down the realized child HWNDs and re-realize the current tree — used when the live subtree
    /// changes (a tab switch swaps which page's controls are present). Destroys the existing child windows
    /// (so the old page's widgets vanish), clears the map, and re-walks the (re-laid-out) tree.
    fn rebuildBody(self: *Window) void {
        const root = self.root orelse return;
        // Suppress painting across the whole destroy→recreate so the window flips ONCE instead of flickering
        // through every intermediate state (the destroyed-then-recreated child set).
        _ = SendMessageW(self.hwnd, WM_SETREDRAW, 0, 0);
        for (self.widgets[0..self.n_widgets]) |e| destroyEntry(e);
        self.n_widgets = 0;
        self.layoutTree(); // the selected page changed ⇒ re-measure/arrange before re-realizing
        self.realize(root) catch {};
        for (self.widgets[0..self.n_widgets]) |e| e.control.needs_render = false;
        // Re-enable drawing and force ONE full repaint INCLUDING children — RDW_ALLCHILDREN makes the
        // freshly-created widgets (esp. a COMBOBOX, which otherwise stays blank until interacted with) paint.
        _ = SendMessageW(self.hwnd, WM_SETREDRAW, 1, 0);
        _ = RedrawWindow(self.hwnd, null, null, RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN | RDW_UPDATENOW);
    }

    // ── The overlay reconcile (rendering-projections.md §3a, 01M28MT3F) ──────────────────────────────
    // The native projection's answer to "what does a pushed overlay entry MEAN here". The cell
    // projections composite the layer into their surface; this one cannot — its floating surfaces are OS
    // objects, not pixels in the main surface — so it RECONCILES: one owned native surface per entry,
    // realized by kind, with the layer as the one source of open-state in BOTH directions. The old
    // host-imperative `show*`/`hide*` are now this reconcile's private realization steps, and nothing
    // opens a native popup except by pushing an entry.
    //
    // The realization-by-kind, subsumption and activation DECISIONS live in `win32_overlay.zig` so they
    // are host-testable (§3a's forces: "Native has no host-testable gate beyond the cross-build"); what
    // follows is the USER32 half that acts on them.

    /// Bind the layer this window projects. `runApp`'s `.native` arm forwards `Options.overlay` here,
    /// exactly as the `.terminal` arms forward it to their loops.
    pub fn setOverlay(self: *Window, layer: *prism.OverlayLayer) void {
        self.overlay = layer;
        self.overlay_seen = 0; // unseen ⇒ the first sync reconciles whatever is already open
    }

    /// The shell HWND realizing `control`, or null when it has none (an OS menu, the tooltip).
    fn shellHwndFor(self: *Window, control: *const prism.Control) HWND {
        const idx = self.popupShellEntryIdx(control) orelse return null;
        return self.popup_shells[idx].hwnd;
    }

    /// Index into `surfaces` for `control`, or null.
    fn surfaceIdx(self: *Window, control: *const prism.Control) ?usize {
        for (self.surfaces[0..self.n_surfaces], 0..) |s, i| if (s.control == control) return i;
        return null;
    }

    fn addSurface(self: *Window, control: *prism.Control, r: overlay_plan.Realization) void {
        if (self.n_surfaces >= self.surfaces.len) return;
        self.surfaces[self.n_surfaces] = .{ .control = control, .realization = r };
        self.n_surfaces += 1;
    }

    fn dropSurfaceAt(self: *Window, i: usize) void {
        var j = i;
        while (j + 1 < self.n_surfaces) : (j += 1) self.surfaces[j] = self.surfaces[j + 1];
        self.n_surfaces -= 1;
    }

    /// Fold the model → the view: bring the native surface set into agreement with the layer.
    ///
    /// Gated by the caller on `OverlayLayer.changedSince(&self.overlay_seen)` (see `sync`), the same
    /// per-consumer generation read every cell projection makes. Runs where the window already folds
    /// model → view, so an entry pushed from a click handler, a tick, or a C callback is realized on the
    /// very next tick with no separate path.
    ///
    /// CLOSE FIRST, then open: a cascade child that became subsumed (its root was projected as one OS
    /// menu) must lose its own surface before anything else is realized, and a surface whose entry left
    /// the layer must never outlive it (§3a Invariants).
    fn reconcileOverlay(self: *Window) void {
        const layer = self.overlay orelse return;
        if (self.reconciling) return; // the OS menu's modal loop re-enters `sync` through the timer
        self.reconciling = true;
        defer self.reconciling = false;

        // 1. Close every surface the layer no longer wants (gone, or now subsumed).
        var i: usize = 0;
        while (i < self.n_surfaces) {
            const s = self.surfaces[i];
            const wanted = overlay_plan.desiredRealization(layer, s.control);
            if (wanted != null and wanted.? == s.realization) {
                i += 1;
                continue;
            }
            self.endSurface(s);
            self.dropSurfaceAt(i);
        }

        // 2. Open (or refresh) a surface for every entry that wants one, bottom-up so the last-pushed
        //    entry ends up topmost — the layer's own z-order rule, lifted onto owned windows.
        var e: usize = 0;
        while (e < layer.count) : (e += 1) {
            const entry = layer.entries[e];
            const r = overlay_plan.realizationOf(layer, entry.control);
            if (r == .subsumed) continue;
            if (self.surfaceIdx(entry.control)) |idx| {
                self.refreshSurface(self.surfaces[idx], entry);
                continue;
            }
            if (self.realizeEntry(entry, r)) self.addSurface(entry.control, r);
        }
    }

    /// End the native surface realizing `s`, because its entry left the layer (or was subsumed). A shell
    /// hides and is KEPT for reuse; an OS menu's own modal loop is ended from outside it (`EndMenu`).
    fn endSurface(self: *Window, s: ProjectedSurface) void {
        switch (s.realization) {
            .os_menu => {
                if (self.pending_os_menu == s.control) self.pending_os_menu = null;
                if (self.menu_session != null) _ = EndMenu();
            },
            .tooltip => self.hideTooltipSurface(),
            .completion_shell, .shell => {
                if (self.popupShellEntryIdx(s.control)) |idx| _ = ShowWindow(self.popup_shells[idx].hwnd, SW_HIDE);
            },
            .subsumed => {},
        }
    }

    /// An entry that already has its surface: push whatever the model changed into it. The OS menu owns
    /// its own view state while it is tracked (§3a item 2), so there is nothing to push there.
    fn refreshSurface(self: *Window, s: ProjectedSurface, entry: prism.OverlayEntry) void {
        switch (s.realization) {
            .os_menu, .subsumed => {},
            .tooltip => self.showTooltipSurface(entry) catch {},
            .shell => self.repositionShell(entry),
            .completion_shell => {
                self.repositionShell(entry);
                const cp: *prism.CompletionPopup = @fieldParentPtr("control", s.control);
                if (self.popupShellEntryIdx(s.control)) |idx| {
                    if (self.popup_shells[idx].data.listbox_hwnd) |lb| {
                        _ = SendMessageW(lb, LB_RESETCONTENT, 0, 0);
                        populateStrings(lb, LB_ADDSTRING, cp.candidates);
                        if (cp.candidates.len > 0) {
                            _ = SendMessageW(lb, LB_SETCURSEL, @min(cp.selected, cp.candidates.len - 1), 0);
                        }
                    }
                }
            },
        }
    }

    /// Realize one entry as its native primitive. Returns true when a surface now exists for it (an
    /// `.os_menu` counts from the moment it is marked projected — §3a item 5's posted entry).
    fn realizeEntry(self: *Window, entry: prism.OverlayEntry, r: overlay_plan.Realization) bool {
        switch (r) {
            .subsumed => return false,
            .os_menu => {
                // ONE tracked menu at a time: `TrackPopupMenuEx` is modal and topmost by construction, so
                // a second `.os_menu` entry is not realized now — it is left unprojected and the NEXT
                // reconcile (after this menu closes) opens it. Recording a surface for it here instead
                // would leave an entry marked projected with no OS object behind it.
                if (self.pending_os_menu != null or self.menu_session != null) return false;
                // §3a item 5: mark projected, POST, open from the top of the loop. Marking first is what
                // makes a `sync` re-entered during the menu's own modal loop find the entry already
                // projected instead of posting a second open.
                self.pending_os_menu = entry.control;
                if (PostMessageW(self.hwnd, WM_PRISM_OPEN_OS_MENU, 0, 0) == 0) {
                    self.pending_os_menu = null;
                    return false;
                }
                return true;
            },
            .tooltip => {
                self.showTooltipSurface(entry) catch return false;
                return true;
            },
            .completion_shell => {
                const cp: *prism.CompletionPopup = @fieldParentPtr("control", entry.control);
                self.showCompletionShell(cp, entry) catch return false;
                return true;
            },
            .shell => {
                self.showEntryShell(entry) catch return false;
                return true;
            },
        }
    }

    /// A VIEW-originated close (§3a item 4): remove `control` from the layer, then reconcile so its
    /// surface goes away in the SAME step. The view never hides a surface whose entry is still in the
    /// layer; with no layer bound there is nothing that could have opened one.
    fn closeEntryFromView(self: *Window, control: *prism.Control) void {
        const layer = self.overlay orelse return;
        _ = layer.remove(control);
        _ = layer.changedSince(&self.overlay_seen); // this window IS the change's origin; don't re-see it
        self.reconcileOverlay();
    }

    // ── The OS menu (`.context_menu` → TrackPopupMenuEx) ─────────────────────────────────────────────

    /// Run the posted open (§3a item 5). Called from `WM_PRISM_OPEN_OS_MENU`, i.e. from the TOP of the
    /// message loop — never nested inside the mutation that asked for it.
    ///
    /// The whole `sub_items` cascade is built as ONE OS object (the eager-attenuation build), so a
    /// cascade child the model opens above it is subsumed rather than given a second surface. Every leaf
    /// AND branch header is `MF_GRAYED` against its EFFECTIVE cap — `attenuateChildCap` walked eagerly
    /// down the tree, the native equivalent of `openSubmenu`'s per-open membrane — using the menu's own
    /// `invoke_caps`, the SAME cap-set its keyboard path presents (`ContextMenu.onKeyFn`), so the two
    /// input paths into one control can never disagree about what is enabled.
    ///
    /// `TrackPopupMenuEx` BLOCKS in its own modal loop. While it does, this window's procedure keeps
    /// receiving `WM_MENUSELECT`/`WM_INITMENUPOPUP`, which fold the OS-owned highlight and cascade back
    /// into the model through `menu_session` (§3a item 7).
    fn runPendingOsMenu(self: *Window) void {
        const control = self.pending_os_menu orelse return;
        self.pending_os_menu = null;
        const layer = self.overlay orelse return;
        if (!layer.contains(control)) return; // closed again before the post was delivered
        const cm = overlay_plan.contextMenuOf(control) orelse return;
        const entry = self.entryFor(control) orelse return;

        const hmenu = CreatePopupMenu() orelse return;
        defer _ = DestroyMenu(hmenu);
        var session = OsMenuSession{ .root = cm };
        session.recordLevel(hmenu, cm);
        appendContextMenuItems(&session, hmenu, cm.items, null, cm.invoke_caps) catch return;

        const pt = self.entryScreenOrigin(entry);
        self.menu_session = &session;
        const flags: UINT = TPM_RETURNCMD | TPM_RIGHTBUTTON;
        const chosen = TrackPopupMenuEx(hmenu, flags, pt.x, pt.y, self.hwnd, null);
        self.menu_session = null;

        // Whatever happened, the OS menu is gone: this is a VIEW close, so it runs the control's own
        // model step and then leaves the layer — never a hidden window with an entry still open.
        if (chosen > 0) self.fireOsMenuChoice(&session, @intCast(chosen - 1));
        cm.closeCascade(); // the fired leaf's close, and the cancel's: every level leaves the layer
        _ = layer.remove(control); // a cascade root whose `layer` was never recorded still closes
        _ = layer.changedSince(&self.overlay_seen);
        if (self.surfaceIdx(control)) |idx| self.dropSurfaceAt(idx);
        self.reconcileOverlay();
    }

    /// Fire the chosen row THROUGH THE MODEL: point the level's own `ContextMenu` at the chosen row and
    /// run `activate`, which re-checks the cap and fires the action exactly as the keyboard path does
    /// (§3a: "a backend never re-implements a control's model step").
    ///
    /// The fallback — no model level was folded back for that HMENU, which happens only when the host
    /// wired no `submenu` storage hook, so `WM_INITMENUPOPUP` had nothing to open — still fires the
    /// action, and still through the SAME fail-closed recheck of the EFFECTIVE (attenuated) cap the
    /// graying used, never the item's raw declared `.cap`.
    fn fireOsMenuChoice(self: *Window, session: *OsMenuSession, idx: usize) void {
        _ = self;
        if (idx >= session.id_map.len) return;
        const entry = session.id_map[idx] orelse return;
        if (session.levelOf(entry.owner)) |cm| {
            if (entry.row < cm.items.len) {
                cm.highlight = entry.row;
                _ = cm.activate(cm.invoke_caps);
                return;
            }
        }
        if (entry.cap == prism.CTX_CAP_UNREACHABLE) return; // fail-closed (mirrors ContextMenu.activate)
        if (!session.root.invoke_caps.has(entry.cap)) return; // the EFFECTIVE cap, not the declared one
        if (entry.item.menu_item.action) |act| act(entry.item.menu_item.ctx);
    }

    /// `WM_MENUSELECT` while a tracked menu is up: the OS moved its highlight. Fold it back into the
    /// model's `highlight` (§3a item 7) — the semantic face reads the cursor from the MODEL, so without
    /// this it shows a stale row for the whole time the OS owns the menu.
    fn onMenuSelect(self: *Window, item: u16, flags: u16, hmenu: HMENU) void {
        const session = self.menu_session orelse return;
        const cm = session.levelOf(hmenu) orelse return;
        // A branch row reports its POSITION (there is no command id for a popup); a leaf reports its id.
        // Both resolve to the same thing here because one native entry is appended per model item, in
        // order (`appendContextMenuItems`).
        const row: usize = if (flags & MF_POPUP != 0)
            item
        else blk: {
            if (item == 0 or @as(usize, item) - 1 >= session.id_map.len) return;
            const e = session.id_map[item - 1] orelse return;
            break :blk e.row;
        };
        if (row >= cm.items.len or cm.highlight == row) return;
        cm.highlight = row;
        cm.control.invalidate(.visual); // the layer folds an entry's own invalidation into its generation
    }

    /// `WM_INITMENUPOPUP` while a tracked menu is up: the OS is opening a cascade level. Run the MODEL's
    /// own submenu open for the branch it hangs from — the same `openSubmenu` the keyboard path runs
    /// (`ContextMenu.submenu`, the host's storage hook) — so the semantic face shows the cascade the
    /// human sees, anchored to its parent. The child is subsumed into this same OS object, so it gets no
    /// surface of its own (`win32_overlay.hasLayerAncestor`).
    ///
    /// A host that wired no `submenu` hook gets no model child (the OS menu still works; the face just
    /// cannot show that level) — the same limitation the keyboard path has always had.
    fn onOsMenuPopup(self: *Window, popup: HMENU) void {
        const session = self.menu_session orelse return;
        const site = session.siteOf(popup) orelse return;
        const parent = session.levelOf(site.owner) orelse return;
        if (site.row >= parent.items.len) return;
        parent.highlight = site.row;
        const layer = self.overlay orelse return;
        const before = layer.count;
        // The control's OWN submenu-storage hook — literally what `ContextMenu.onKeyFn` calls for
        // Right/Enter on a branch, so the OS-driven and keyboard-driven opens are one path.
        const sm = parent.submenu orelse return;
        if (!sm.open(sm.ctx, parent)) return;
        if (layer.count <= before) return;
        const child_control = layer.top() orelse return;
        const child = overlay_plan.contextMenuOf(child_control) orelse return;
        session.recordLevel(popup, child);
        _ = layer.changedSince(&self.overlay_seen); // we ARE this change; don't re-reconcile on it
    }

    /// The entry record for `control`, or null when it is not in the layer.
    fn entryFor(self: *Window, control: *const prism.Control) ?prism.OverlayEntry {
        const layer = self.overlay orelse return null;
        for (layer.entries[0..layer.count]) |e| if (e.control == control) return e;
        return null;
    }

    /// Find the open shell (if any) belonging to `control` (a `Popup.control` or `CompletionPopup.control`
    /// pointer — the registry's lookup key). Returns its index into `popup_shells`.
    fn popupShellEntryIdx(self: *Window, control: *const prism.Control) ?usize {
        for (self.popup_shells[0..self.n_popup_shells], 0..) |e, i| {
            if (e.control == control) return i;
        }
        return null;
    }

    // ── Placement: an entry's rect → screen (§3a item 6) ─────────────────────────────────────────────
    // "Each entry's rect is in one named layout space; only the native projection composes island
    // transforms" (§3a Invariants). An `Entry.anchor` names the control whose layout space its rect is
    // in: null = the root's (client PIXELS here), otherwise the anchor's. The one case where those
    // differ is an anchor INSIDE an owner-draw composite, whose subtree lays out in island CELLS at
    // (0,0) while the composite's own rect stays its slot in window pixels — so a control that anchors
    // an entry to itself (the Repl's completion popup) yields a rect in island cells.
    //
    // The composite's own `rect` is NOT the transform: it is relative to whatever HWND hosts the island
    // (the window, a scroll host, another popup shell), so the island's HWND is the only thing that
    // knows where it sits on screen. Composing island cells → island px → that HWND's screen origin is
    // the whole reason this lives in the native projection alone; the cell projections have one space
    // and ignore `anchor` entirely.

    /// The island (owner-draw composite) `c` lives inside, with the realized HWND that hosts it — or
    /// null when `c` is in the window's own host-pixel space.
    fn islandHostOf(self: *Window, c: *const prism.Control) ?WidgetEntry {
        var n: ?*const prism.Control = c;
        while (n) |k| : (n = k.parent) {
            if (!coords.isIsland(k)) continue;
            for (self.widgets[0..self.n_widgets]) |e| {
                if (e.owner_draw and e.control == k) return e;
            }
        }
        return null;
    }

    /// Where an entry's rect origin lands on SCREEN, and which HWND its size is measured against.
    const EntryPlacement = struct { origin: POINT, size: prism.Size, host: HWND };

    fn placeEntry(self: *Window, entry: prism.OverlayEntry) EntryPlacement {
        var pt = POINT{ .x = @intCast(entry.rect.x), .y = @intCast(entry.rect.y) };
        var size = prism.Size{ .w = entry.rect.w, .h = entry.rect.h };
        var host = self.hwnd;
        if (entry.anchor) |a| {
            if (self.islandHostOf(a)) |island| {
                // Island CELLS → island pixels, then that island HWND's own client→screen transform.
                const isl_font = odFontFor(self.dpi);
                pt.x = @as(i32, entry.rect.x) * @as(i32, isl_font.cell_w);
                pt.y = @as(i32, entry.rect.y) * @as(i32, isl_font.cell_h);
                size = .{ .w = entry.rect.w *| isl_font.cell_w, .h = entry.rect.h *| isl_font.cell_h };
                host = island.hwnd;
            }
        }
        _ = ClientToScreen(host, &pt);
        return .{ .origin = pt, .size = size, .host = host };
    }

    /// The screen point an entry anchors at — what `TrackPopupMenuEx` and the tooltip's track position
    /// both want.
    fn entryScreenOrigin(self: *Window, entry: prism.OverlayEntry) POINT {
        return self.placeEntry(entry).origin;
    }

    /// Move + resize + (re)show an already-created shell at `entry`'s placement. `SW_SHOWNA` for a
    /// non-activating surface (§3a item 3) — re-showing with `SW_SHOW` would hand it the foreground the
    /// `WS_EX_NOACTIVATE` style exists to refuse.
    fn repositionShell(self: *Window, entry: prism.OverlayEntry) void {
        const idx = self.popupShellEntryIdx(entry.control) orelse return;
        const e = self.popup_shells[idx];
        const p = self.placeEntry(entry);
        _ = SetWindowPos(e.hwnd, HWND_TOP, p.origin.x, p.origin.y, @intCast(p.size.w), @intCast(p.size.h), 0);
        _ = ShowWindow(e.hwnd, if (e.data.activating) SW_SHOW else SW_SHOWNA);
    }

    /// Create a fresh owned `WS_POPUP` shell at `p`, tagged with `data` for the shell's own WndProc.
    ///
    /// ACTIVATION is the entry's, not the shell's (§3a item 3): a surface holding native focus targets
    /// takes it, everything else is created `WS_EX_NOACTIVATE` and shown `SW_SHOWNA`, so it can never
    /// become a second key authority beside the model's. A non-activating shell also never fires
    /// `WM_ACTIVATE(WA_INACTIVE)`, which is why an outside click closes it through the main window's own
    /// light-dismiss instead (`onOutsideClick`).
    fn createPopupShell(self: *Window, p: EntryPlacement, data: *PopupShellData) !HWND {
        ensurePopupShellClassRegistered(self.hinst);
        const ex_style: DWORD = WS_EX_TOOLWINDOW | (if (data.activating) 0 else WS_EX_NOACTIVATE);
        const hwnd = CreateWindowExW(
            ex_style,
            cls_popup_shell,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            WS_POPUP | WS_BORDER,
            p.origin.x,
            p.origin.y,
            @intCast(p.size.w),
            @intCast(p.size.h),
            self.hwnd, // OWNER — WS_POPUP (not WS_CHILD) makes this an owned TOP-LEVEL window, not a child
            null,
            self.hinst,
            null,
        );
        if (hwnd == null) return error.CreateWindowFailed;
        _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(data)));
        _ = ShowWindow(hwnd, if (data.activating) SW_SHOW else SW_SHOWNA);
        return hwnd;
    }

    /// Register a freshly-created shell, or tear it down if the registry is full.
    fn recordShell(self: *Window, control: *prism.Control, hwnd: HWND, data: *PopupShellData) !void {
        if (self.n_popup_shells >= self.popup_shells.len) {
            _ = DestroyWindow(hwnd);
            std.heap.page_allocator.destroy(data);
            return error.PopupShellFull;
        }
        self.popup_shells[self.n_popup_shells] = .{ .control = control, .hwnd = hwnd, .data = data };
        self.n_popup_shells += 1;
    }

    /// The shell's TRUE client size — its OUTER size is the placement's, but `WS_BORDER` eats a couple
    /// of non-client pixels (the same client/outer distinction `layoutTree` draws for the main window).
    fn shellClientSize(hwnd: HWND) prism.Size {
        var crc: RECT = undefined;
        _ = GetClientRect(hwnd, &crc);
        return .{
            .w = @intCast(@max(0, crc.right - crc.left)),
            .h = @intCast(@max(0, crc.bottom - crc.top)),
        };
    }

    /// Realize an overlay entry into the shared owned shell — §3a item 2's catch-all arm: "`.flyout_popup`
    /// and every other control → the shell, the entry realized into it by the main tree's realize rule".
    /// The entry's control (a `Popup`'s wrapper, or any control a host pushed directly) is RE-ARRANGED at
    /// a ZERO-origin rect the size of the shell's client area, so its children land in the shell's own
    /// coordinate space — the shell's on-screen position already carries the anchor — and then realized
    /// recursively into the shell HWND (the "swap `self.hwnd` to a different parent for the duration"
    /// trick the rebar's band children already use).
    fn showEntryShell(self: *Window, entry: prism.OverlayEntry) !void {
        if (self.popupShellEntryIdx(entry.control) != null) {
            self.repositionShell(entry);
            return;
        }
        const layer = self.overlay orelse return error.NoOverlay;
        const data = try std.heap.page_allocator.create(PopupShellData);
        errdefer std.heap.page_allocator.destroy(data);
        // A `Popup` keeps its wrapped child; anything else realizes itself.
        const is_popup = if (entry.control.vtable.widget) |w| w(entry.control).kind == .flyout_popup else false;
        const popup: ?*prism.Popup = if (is_popup) @as(*prism.Popup, @fieldParentPtr("control", entry.control)) else null;
        data.* = .{
            .win = self,
            .control = entry.control,
            .kind = .popup,
            .popup = popup,
            .activating = overlay_plan.surfaceActivates(layer, entry.control),
        };
        const hwnd = try self.createPopupShell(self.placeEntry(entry), data);
        try self.recordShell(entry.control, hwnd, data);

        const client = shellClientSize(hwnd);
        _ = entry.control.measure(client, layoutPx(&self.measure_ctx, &self.pixel_metrics));
        entry.control.arrange(.{ .x = 0, .y = 0, .w = client.w, .h = client.h }); // shell-local
        const saved_hwnd = self.hwnd;
        self.hwnd = hwnd;
        self.realize(if (popup) |p| p.child else entry.control) catch {};
        self.hwnd = saved_hwnd;
    }

    /// Realize a `.completion_list` entry: the SAME shell kind, hosting a native LISTBOX populated from
    /// `candidates`/`selected`, and NON-ACTIVATING (§3a item 2). The non-activating half is the whole
    /// point: the rejected "activating CompletionPopup shell" made the LISTBOX a second key authority
    /// beside `Repl.onKey`, so Escape and Enter bypassed the model and needed message-pump intercepts to
    /// patch back. Here the popup is key-transparent, its owner drives it, and a POINTER choice runs the
    /// control's own `accept` (`acceptCompletionChoice`).
    fn showCompletionShell(self: *Window, cp: *prism.CompletionPopup, entry: prism.OverlayEntry) !void {
        if (self.popupShellEntryIdx(&cp.control) != null) {
            self.refreshSurface(.{ .control = &cp.control, .realization = .completion_shell }, entry);
            return;
        }
        const data = try std.heap.page_allocator.create(PopupShellData);
        errdefer std.heap.page_allocator.destroy(data);
        data.* = .{ .win = self, .control = &cp.control, .kind = .completion, .completion = cp, .activating = false };
        const hwnd = try self.createPopupShell(self.placeEntry(entry), data);
        try self.recordShell(&cp.control, hwnd, data);

        const client = shellClientSize(hwnd);
        const listbox = CreateWindowExW(
            0,
            cls_listbox,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            WS_CHILD | WS_VISIBLE | LBS_NOTIFY,
            0,
            0,
            @intCast(client.w),
            @intCast(client.h),
            hwnd,
            null,
            self.hinst,
            null,
        );
        if (listbox != null) {
            // Same DPI-scaled font as every other child (see `realize`).
            if (self.measure_ctx.font) |font| {
                _ = SendMessageW(listbox, WM_SETFONT, @intFromPtr(font), 1);
            } else if (GetStockObject(DEFAULT_GUI_FONT)) |font| {
                _ = SendMessageW(listbox, WM_SETFONT, @intFromPtr(font), 1);
            }
            populateStrings(listbox, LB_ADDSTRING, cp.candidates);
            if (cp.candidates.len > 0) _ = SendMessageW(listbox, LB_SETCURSEL, @min(cp.selected, cp.candidates.len - 1), 0);
            data.listbox_hwnd = listbox;
        }
    }

    // ── Tooltip native mapping (win32 P3, tracker 01KXK2Q75) — see `win32_tooltip.zig`'s module doc for
    // the TRACK-mode scope-fence rationale (no backend hover/mouse-move plumbing needed or added). ONE
    // shared TOOLTIPS_CLASS control services every `Tooltip` instance shown through this Window (ordinary
    // win32 tooltip usage never shows more than one tip at a time). WHEN a tip appears is no longer a
    // host call: it is a `.tooltip` entry's presence in the overlay layer, and the reconcile's
    // `showTooltipSurface`/`hideTooltipSurface` are its realization steps (§3a item 2). ─────────────────

    /// The one shared tracking tool's stable identity (`TOOLINFOW.uId`) — must be the SAME value across
    /// every `TTM_ADDTOOLW`/`TTM_TRACKACTIVATE`/`TTM_TRACKPOSITION`/`TTM_UPDATETIPTEXTW` call for it.
    const TOOLTIP_TOOL_ID: usize = 1;

    /// Lazily create the shared tracking-tooltip control (`TOOLTIPS_CLASS`, `TTS_ALWAYSTIP`) and register
    /// its one TRACK-mode tool (`TTM_ADDTOOLW` with an empty placeholder text — `showTooltip` sets the
    /// real text on every show via `TTM_UPDATETIPTEXTW`). Idempotent: a later call reuses the same HWND.
    fn ensureTooltipCreated(self: *Window) !HWND {
        if (self.tooltip_hwnd) |h| return h;
        const hwnd = CreateWindowExW(
            0,
            win32_tooltip.TOOLTIPS_CLASSW,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            WS_POPUP | win32_tooltip.TTS_ALWAYSTIP,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            self.hwnd,
            null,
            self.hinst,
            null,
        );
        if (hwnd == null) return error.CreateWindowFailed;
        var ti = win32_tooltip.trackToolInfo(self.hwnd, TOOLTIP_TOOL_ID, std.unicode.utf8ToUtf16LeStringLiteral(""));
        _ = SendMessageW(hwnd, win32_tooltip.TTM_ADDTOOLW, 0, @bitCast(@intFromPtr(&ti)));
        self.tooltip_hwnd = hwnd;
        return hwnd;
    }

    /// Realize a `.tooltip` entry on the shared tracking tool: update its text (`TTM_UPDATETIPTEXTW`),
    /// track it to the entry's screen position (`TTM_TRACKPOSITION`) and activate it
    /// (`TTM_TRACKACTIVATE` TRUE). Non-activating by construction — a tooltip control never takes focus.
    /// One tip at a time, matching ordinary tooltip usage; a second `.tooltip` entry retargets the same
    /// tool rather than creating a second one.
    fn showTooltipSurface(self: *Window, entry: prism.OverlayEntry) !void {
        const tip: *const prism.Tooltip = @fieldParentPtr("control", @as(*const prism.Control, entry.control));
        const hwnd = try self.ensureTooltipCreated();
        var buf: [512]u16 = undefined;
        const wide = try toWide(&buf, tip.text);
        var ti = win32_tooltip.trackToolInfo(self.hwnd, TOOLTIP_TOOL_ID, wide);
        _ = SendMessageW(hwnd, win32_tooltip.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));
        const pt = self.entryScreenOrigin(entry);
        _ = SendMessageW(hwnd, win32_tooltip.TTM_TRACKPOSITION, 0, makeLong(pt.x, pt.y));
        _ = SendMessageW(hwnd, win32_tooltip.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
        self.tooltip_shown = true;
    }

    /// Deactivate the shared tracking tool (`TTM_TRACKACTIVATE` FALSE) — the reconcile's close step for
    /// a `.tooltip` entry. No-op if nothing is currently shown or the control was never created.
    fn hideTooltipSurface(self: *Window) void {
        if (!self.tooltip_shown) return;
        const hwnd = self.tooltip_hwnd orelse return;
        var ti = win32_tooltip.trackToolInfo(self.hwnd, TOOLTIP_TOOL_ID, std.unicode.utf8ToUtf16LeStringLiteral(""));
        _ = SendMessageW(hwnd, win32_tooltip.TTM_TRACKACTIVATE, 0, @bitCast(@intFromPtr(&ti)));
        self.tooltip_shown = false;
    }

    /// A click that landed on the MAIN window's client area while surfaces are open. A non-activating
    /// surface never loses activation (it never had any), so `WM_ACTIVATE(WA_INACTIVE)` cannot be its
    /// light-dismiss: this is. Every non-activating entry leaves the layer — a view close through the
    /// model, exactly like the activating shells' `WA_INACTIVE` path.
    ///
    /// It needs no hit test, and MUST not do one. An owned popup shell is a top-level window: a click
    /// inside it goes to ITS HWND (MA_NOACTIVATE still delivers the click), so the main window's
    /// `WM_LBUTTONDOWN` arriving at all already means the point missed every surface. Hit-testing the
    /// layer here would also be a coordinate-space error — an island-anchored entry's rect is in island
    /// CELLS while this point is host PIXELS, the confusion `win32_coords.zig` exists to make
    /// unrepresentable (§3a item 6).
    fn onOutsideClick(self: *Window) void {
        const layer = self.overlay orelse return;
        if (layer.isEmpty()) return;
        // Collect first, then close: `closeEntryFromView` reconciles, which compacts `surfaces` underneath
        // an in-place walk.
        var doomed: [prism.MAX_OVERLAYS]*prism.Control = undefined;
        var n: usize = 0;
        for (self.surfaces[0..self.n_surfaces]) |s| {
            if (s.realization == .os_menu) continue; // the OS menu owns its own dismiss
            const activating = if (self.popupShellEntryIdx(s.control)) |idx| self.popup_shells[idx].data.activating else false;
            if (activating) continue; // its own WA_INACTIVE handles it
            if (n >= doomed.len) break;
            doomed[n] = s.control;
            n += 1;
        }
        for (doomed[0..n]) |c| self.closeEntryFromView(c);
    }

    /// Run the standard message loop until the window is closed (WM_QUIT). Blocks. If a menu accelerator
    /// table was built (`setMenu` with mnemonic-bearing commands), `TranslateAcceleratorW` runs first so an
    /// Alt-<letter> is turned into the command's WM_COMMAND before normal translate/dispatch.
    /// The first realized follow-tail textarea's HWND (the window's LOG, in the current one-log
    /// consumer shape) — the PgUp/PgDn scroll target. Null when the tree has none.
    fn firstFollowTailTextarea(self: *Window) ?HWND {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.kind == .textarea) {
                if (e.control.vtable.widget) |wfn| {
                    if (wfn(e.control).follow_tail) return e.hwnd;
                }
            }
        }
        return null;
    }

    pub fn pumpUntilClosed(self: *Window) void {
        var msg: MSG = undefined;
        while (GetMessageW(&msg, null, 0, 0) > 0) {
            // NO popup Escape/Enter intercepts here any more (01M28MT3F, §3a item 4). They existed
            // because the shells were an independent key authority: an ACTIVATING CompletionPopup shell
            // took the keyboard, so Escape and Enter reached the LISTBOX instead of `Repl.onKey`, and
            // the pump had to snatch them back and re-implement dismiss + accept. §3a rejects that shape
            // outright — the completion shell is now non-activating and key-transparent, the model's key
            // owner keeps the keyboard (`routeKey`), and an activating shell handles its own Escape as a
            // view close in `popupShellProc`. Both intercepts, and the backend-side accept/hide they
            // needed, are gone rather than kept "just in case": a second path into a close is exactly how
            // model and view drift.
            //
            // PgUp/PgDn page a log (01KZZ6HWB, focus-aware since 01KZZK04P): scrolling is pure VIEW
            // state the native EDIT already owns, so no control-model plumbing. Route by FOCUS first —
            // `msg.hwnd` IS the focused HWND receiving this WM_KEYDOWN, so if it's itself a realized
            // textarea (follow_tail log OR a plain editor), EM_SCROLL it directly: a focused editable
            // textarea pages ITSELF, never a sibling log elsewhere in the window. Before this, ANY
            // follow-tail textarea in the tree unconditionally stole PgUp/PgDn away from whatever
            // actually had focus (a second textarea, or even an unrelated one, went inert). Only when
            // focus is on neither (a chat's prompt EDIT, a button, …) do we fall back to the first
            // follow-tail textarea — the one-log consumer shape (commlink), where PgUp/PgDn is
            // otherwise inert on the focused prompt. That fallback is still a first-match placeholder
            // for TWO unfocused logs — a real proximity tie-break (nearest to what, by what metric)
            // has no consumer yet to validate it against; left for the second-textarea consumer.
            if (msg.message == WM_KEYDOWN and (msg.wParam == VK_PRIOR or msg.wParam == VK_NEXT)) {
                const target: ?HWND = blk: {
                    if (self.widgetByHwnd(msg.hwnd)) |e| {
                        if (e.kind == .textarea) break :blk e.hwnd;
                    }
                    break :blk self.firstFollowTailTextarea();
                };
                if (target) |sb_hwnd| {
                    _ = SendMessageW(sb_hwnd, EM_SCROLL, if (msg.wParam == VK_PRIOR) SB_PAGEUP else SB_PAGEDOWN, 0);
                    continue;
                }
            }
            if (msg.message == WM_KEYDOWN and msg.wParam == VK_RETURN) {
                // Enter on a focused native EDIT (01KZYVNDZ — the prompt-line contract): the OS has
                // owned the EDIT's live text since realize (the backend's model→HWND push is one-way),
                // so first read the native text BACK into the model (`Control.set_text`), then
                // synthesize '\r' through the control's own `on_key` — the exact submit path the cell
                // face runs (TextInput fires `on_submit` and consumes when set). Consumed ⇒ sync now
                // (the handler likely cleared the model — push the empty text back to the HWND) and
                // swallow the message (a single-line EDIT would just beep). Not consumed (no hook) ⇒
                // fall through, the historical do-nothing Enter.
                if (self.widgetByHwnd(msg.hwnd)) |e| {
                    if (e.kind == .edit) {
                        if (e.control.set_text) |st| {
                            var wbuf: [1024]u16 = undefined;
                            const n = GetWindowTextW(msg.hwnd, &wbuf, wbuf.len);
                            var u8buf: [3072]u8 = undefined; // 1024 UTF-16 units ⇒ ≤ 3072 UTF-8 bytes
                            const len = std.unicode.utf16LeToUtf8(&u8buf, wbuf[0..@intCast(@max(0, n))]) catch 0;
                            st(e.control, u8buf[0..len]);
                        }
                        if (e.control.on_key) |h| {
                            if (h(e.control, '\r')) {
                                self.sync();
                                continue;
                            }
                        }
                    }
                }
            }
            // An accelerator match is consumed here (posts WM_COMMAND to the window); otherwise translate +
            // dispatch as usual. TranslateAcceleratorW returns nonzero when it handled the message.
            if (self.haccel != null and TranslateAcceleratorW(self.hwnd, self.haccel, &msg) != 0) continue;
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
    }

    /// Release the accelerator table + menu (the HWND's child windows + timer die with the window). Frees any
    /// owner-draw children's heap `OwnerDrawData` (the HWNDs die with the parent, but the heap data wouldn't).
    /// Also destroys every open popup shell + frees its heap `PopupShellData` — a shell is an OWNED, not a
    /// WS_CHILD, top-level window, so it does NOT die automatically with the main window.
    /// Safe to call after `pumpUntilClosed` returns; idempotent.
    pub fn deinit(self: *Window) void {
        // Hand the thread's DPI-awareness context back to whoever owned it before `open`.
        restoreDpiContext(self.prev_dpi_ctx);
        self.prev_dpi_ctx = null;
        if (self.haccel) |h| {
            _ = DestroyAcceleratorTable(h);
            self.haccel = null;
        }
        if (self.hmenu) |m| {
            _ = DestroyMenu(m);
            self.hmenu = null;
        }
        // Free owner-draw + scroll-host heap data (the parent window's destruction reaps the child HWNDs).
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.od_data) |d| std.heap.page_allocator.destroy(d);
            if (e.sh_data) |d| std.heap.page_allocator.destroy(d);
        }
        self.n_widgets = 0;
        for (self.popup_shells[0..self.n_popup_shells]) |e| {
            _ = DestroyWindow(e.hwnd);
            std.heap.page_allocator.destroy(e.data);
        }
        self.n_popup_shells = 0;
        if (self.tooltip_hwnd) |h| {
            _ = DestroyWindow(h);
            self.tooltip_hwnd = null;
        }
    }
};

// ── tests (win32-only: ABI layout verification) ──────────────────────────────────────────────────────
// Pure theme-mapping + vtable-propagation tests have moved to `win32_theme.zig` and now run on
// the host under `zig build test`. What remains here are the win32-ABI layout assertions that need
// the extern struct definitions from this file and are only meaningful for x64 Windows targets.
const testing = std.testing;

test "NMTVLVCUSTOMDRAW: clrText/clrTextBk sit at the expected x64 offsets past the NMCUSTOMDRAW base" {
    // The single overlay struct must place clrText immediately after the 80-byte NMCUSTOMDRAW base and
    // clrTextBk 4 bytes later — matching BOTH commctrl.h NMTVCUSTOMDRAW and NMLVCUSTOMDRAW. If the ABI
    // padding ever drifts, the GDI write-back would corrupt the wrong field; this guards the layout.
    try testing.expectEqual(@as(usize, 80), @sizeOf(NMCUSTOMDRAW));
    try testing.expectEqual(@as(usize, 80), @offsetOf(NMTVLVCUSTOMDRAW, "clrText"));
    try testing.expectEqual(@as(usize, 84), @offsetOf(NMTVLVCUSTOMDRAW, "clrTextBk"));
    // The custom-draw stage/return constants are the verbatim commctrl.h literals.
    try testing.expectEqual(@as(DWORD, 0x00010001), CDDS_ITEMPREPAINT);
    try testing.expectEqual(@as(UINT, 0xFFFFFFF4), NM_CUSTOMDRAW);
}

test "DRAWITEMSTRUCT: x64 layout — five-UINT prefix + pointer-field offsets match winuser.h" {
    // winuser.h DRAWITEMSTRUCT on x64: five UINT fields (5×4=20 bytes) + 4-byte explicit pad → HWND@24,
    // HDC@32, RECT@40, ULONG_PTR@56. Total = 64 bytes. If these offsets drift, WM_DRAWITEM dereferences
    // the wrong hDC or rcItem, silently corrupting the themed paint. Pairs with the comptime assertions
    // that fire during the cross-build (x64-windows-gnu); this runtime form validates on real Windows.
    try testing.expectEqual(@as(usize, 64), @sizeOf(DRAWITEMSTRUCT));
    try testing.expectEqual(@as(usize, 24), @offsetOf(DRAWITEMSTRUCT, "hwndItem"));
    try testing.expectEqual(@as(usize, 32), @offsetOf(DRAWITEMSTRUCT, "hDC"));
    try testing.expectEqual(@as(usize, 40), @offsetOf(DRAWITEMSTRUCT, "rcItem"));
    try testing.expectEqual(@as(usize, 56), @offsetOf(DRAWITEMSTRUCT, "itemData"));
    // winuser.h verbatim constants used by WM_DRAWITEM dispatch and the BS_OWNERDRAW realize path:
    try testing.expectEqual(@as(UINT, 0x002B), WM_DRAWITEM);
    try testing.expectEqual(@as(UINT, 4), ODT_BUTTON);
    try testing.expectEqual(@as(UINT, 0x0001), ODS_SELECTED);
    try testing.expectEqual(@as(UINT, 0x0004), ODS_DISABLED);
    try testing.expectEqual(@as(UINT, 0x0010), ODS_FOCUS);
    try testing.expectEqual(@as(DWORD, 0x0000000B), BS_OWNERDRAW);
}

// ── real-Windows GUESS-LIST verify probe (tracker 01KXK2Q7B) ──────────────────────────────────────────
// The tests above are pure ABI-layout checks (comptime-computable — true regardless of which OS runs
// them). These exercise the BEHAVIORAL half of the guess-list: real comctl32 message round-trips, real
// WM_NOTIFY/WM_DRAWITEM payloads written by the OS (not by us), and the hwndFrom-forwarding assumption
// documented at `themeForHeaderHwnd` (~line 3002). Every window is created WITHOUT WS_VISIBLE and never
// shown — headless, no GUI interaction. WM_PAINT (and the WM_NOTIFY/WM_DRAWITEM it triggers) is forced
// SYNCHRONOUSLY via `UpdateWindow`/`RedrawWindow(.., RDW_UPDATENOW)` — both deliver WM_PAINT directly to
// the wndproc when the update region is non-empty, bypassing the message queue — so no GetMessage pump
// is needed anywhere below: bounded, deterministic runtime.
//
// Invocation (cross-compiled; run the emitted exe directly — WSL executes a Windows PE transparently,
// confirmed 2026-07-16 via `GetComputerNameA`/`systeminfo.exe` round-trip against the real host):
//   cd annex/prism && ZIG_LOCAL_CACHE_DIR=$(sh ../../scripts/cache-dir.sh) zig build build-win32-verify
//   zig-out/win32-verify/test.exe
//
// A single shared window class + a generic capture proc (file-scoped globals below) — Zig's default
// test runner is single-threaded and sequential, so reusing globals across tests is safe.
const WS_POPUP_VERIFY: DWORD = 0x80000000; // WS_POPUP (winuser.h) — a plain hidden top-level container

var g_notify_code: UINT = 0;
var g_notify_hwndFrom: HWND = null;
var g_notify_count: usize = 0;
var g_cd_seen_prepaint = false;
var g_cd_seen_itemprepaint = false;
// These are "ever seen" flags, NOT "last notification" — a showable (SW_SHOWNOACTIVATE) window sends
// its OWN interleaved NM_CUSTOMDRAW stream around the specific notification a test triggers, so
// asserting against "the last WM_NOTIFY code we saw" is unreliable (caught on the real-Windows run: the
// tree/list selection tests both intermittently saw a LATER, unrelated notification overwrite the code
// before the assertion ran). Each specific-event flag is set unconditionally whenever that code arrives,
// regardless of what arrives after it.
var g_tvn_selchanged_seen = false;
var g_tv_selchange_lparam: LPARAM = -1;
var g_lvn_itemchanged_seen = false;
var g_lv_itemchange_iitem: i32 = -1;
var g_lv_itemchange_newstate: UINT = 0;
var g_updown_delta: i32 = 0;
var g_drawitem_ctltype: UINT = 0xFFFFFFFF;
var g_drawitem_hwnditem: HWND = null;
var g_drawitem_hdc: HDC = null;
var g_drawitem_itemaction: UINT = 0;
// The header-forwarding check watches for one SPECIFIC hwndFrom across a whole batch of notifications
// (the listview's OWN customdraw stream is interleaved with its header's) — a single "last seen" field
// isn't enough, since the last notification in the batch may come from either HWND.
var g_watch_hwndFrom: HWND = null;
var g_watch_hwndFrom_seen = false;

fn verifyResetCapture() void {
    g_notify_code = 0;
    g_notify_hwndFrom = null;
    g_notify_count = 0;
    g_cd_seen_prepaint = false;
    g_cd_seen_itemprepaint = false;
    g_tvn_selchanged_seen = false;
    g_tv_selchange_lparam = -1;
    g_lvn_itemchanged_seen = false;
    g_lv_itemchange_iitem = -1;
    g_lv_itemchange_newstate = 0;
    g_updown_delta = 0;
    g_drawitem_ctltype = 0xFFFFFFFF;
    g_drawitem_hwnditem = null;
    g_drawitem_hdc = null;
    g_drawitem_itemaction = 0;
    g_watch_hwndFrom = null;
    g_watch_hwndFrom_seen = false;
}

/// The verify probe's own wndproc: records every forwarded WM_NOTIFY/WM_DRAWITEM into the globals above
/// so each test can assert on what comctl32/USER32 actually sent — the whole point of a real-Windows
/// probe for structs the OS (not our code) populates.
fn verifyWndProc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        WM_NOTIFY => {
            const hdr: *const NMHDR = @ptrFromInt(@as(usize, @bitCast(lp)));
            g_notify_code = hdr.code;
            g_notify_hwndFrom = hdr.hwndFrom;
            g_notify_count += 1;
            if (g_watch_hwndFrom != null and hdr.hwndFrom == g_watch_hwndFrom) g_watch_hwndFrom_seen = true;
            switch (hdr.code) {
                TVN_SELCHANGEDW => {
                    const nmtv: *const NMTREEVIEWW = @ptrFromInt(@as(usize, @bitCast(lp)));
                    g_tvn_selchanged_seen = true;
                    g_tv_selchange_lparam = nmtv.itemNew.lParam;
                },
                LVN_ITEMCHANGED => {
                    const nmlv: *const NMLISTVIEW = @ptrFromInt(@as(usize, @bitCast(lp)));
                    // Mirror the real `onListItemChange` gate (state changed AND newly selected) so a
                    // spurious/unrelated LVN_ITEMCHANGED (e.g. a focus-only change) can't overwrite the
                    // captured fields after the meaningful one already landed.
                    if ((nmlv.uChanged & LVIF_STATE) != 0 and (nmlv.uNewState & LVIS_SELECTED) != 0) {
                        g_lvn_itemchanged_seen = true;
                        g_lv_itemchange_iitem = nmlv.iItem;
                        g_lv_itemchange_newstate = nmlv.uNewState;
                    }
                },
                UDN_DELTAPOS => {
                    const nmud: *const NMUPDOWN = @ptrFromInt(@as(usize, @bitCast(lp)));
                    g_updown_delta = nmud.iDelta;
                },
                NM_CUSTOMDRAW => {
                    const cd: *const NMCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
                    if (cd.dwDrawStage == CDDS_PREPAINT) {
                        g_cd_seen_prepaint = true;
                        return CDRF_NOTIFYITEMDRAW; // ask for the per-item stage too
                    }
                    if (cd.dwDrawStage == CDDS_ITEMPREPAINT) g_cd_seen_itemprepaint = true;
                    return CDRF_DODEFAULT;
                },
                else => {},
            }
        },
        WM_DRAWITEM => {
            const dis: *const DRAWITEMSTRUCT = @ptrFromInt(@as(usize, @bitCast(lp)));
            g_drawitem_ctltype = dis.CtlType;
            g_drawitem_hwnditem = dis.hwndItem;
            g_drawitem_hdc = dis.hDC;
            g_drawitem_itemaction = dis.itemAction;
            return 1; // TRUE: we "handled" it (no actual paint needed for the probe)
        },
        else => {},
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

var verify_class_registered = false;
const verify_cls_name: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("PrismWin32VerifyProbe");

fn verifyEnsureClass() void {
    if (verify_class_registered) return;
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .lpfnWndProc = verifyWndProc,
        .hInstance = GetModuleHandleW(null),
        .lpszClassName = verify_cls_name,
    };
    _ = RegisterClassExW(&wc);
    verify_class_registered = true;
}

// TWO non-obvious findings from the real-Windows run (2026-07-16) that shaped this window setup — both
// silently no-op'd the paint-dependent tests (header hwndFrom forwarding, NM_CUSTOMDRAW stage sequence,
// WM_DRAWITEM) until fixed, so they're recorded here for the next person who extends this probe:
//   1. A window that is never shown (no `ShowWindow`, regardless of its own WS_VISIBLE bit) has an
//      EMPTY effective visible region, and comctl32/USER32 skip per-item paint work (NM_CUSTOMDRAW's
//      item stage, WM_DRAWITEM) for an empty region even though the top-level PREPAINT notification
//      still fires. A window positioned WELL OFF the virtual desktop bounds (tried: -32000,-32000)
//      behaves the SAME way even with `ShowWindow(SW_SHOWNOACTIVATE)` — the clip region is still empty
///     once the window rect doesn't intersect any monitor. Fix: show it ON-SCREEN. `SW_SHOWNOACTIVATE`
//      still means no focus is stolen and no interaction is required; the window exists for well under
//      a second per test before `DestroyWindow`.
//   2. This test binary (a bare `zig test` artifact) has NO application manifest by default, so it runs
//      every common control under the legacy (v5) unthemed comctl32 codepath — which does not forward
//      the header's NM_CUSTOMDRAW to the listview's parent the way the real app does. The real app
//      (`win32_window`/`win32_gallery`/`runapp_demo`) embeds a comctl32-v6 manifest (`examples/win32.rc`)
//      via `addWin32ResourceFile` specifically to get the modern per-control behavior the whole backend
//      is written against; `build.zig`'s `build-win32-verify` step embeds the SAME resource for this
//      binary so the probe exercises the runtime the real app actually ships with, not a legacy stand-in.
const ONSCREEN_XY: i32 = 0;
const SW_SHOWNOACTIVATE: i32 = 4; // winuser.h — show without activating/stealing focus

/// An on-screen-but-non-activating top-level window that receives forwarded WM_NOTIFY/WM_DRAWITEM via
/// `verifyWndProc`. Caller `DestroyWindow`s it when done (reaps every child). No GUI interaction is
/// required — `SW_SHOWNOACTIVATE` never steals focus — but see the comment above for why it must be
/// shown ON-SCREEN (not hidden, not off the virtual desktop) for the OS to run its real paint/notify
/// machinery, which several of the tests below depend on.
fn verifyMakeParent() HWND {
    verifyEnsureClass();
    ensureCommonControls();
    const hwnd = CreateWindowExW(0, verify_cls_name, null, WS_POPUP_VERIFY, ONSCREEN_XY, ONSCREEN_XY, 400, 400, null, null, GetModuleHandleW(null), null);
    _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    return hwnd;
}

fn verifyChild(parent: HWND, cls: [*:0]const u16, style: DWORD, id: usize, w: i32, h: i32) HWND {
    return CreateWindowExW(0, cls, null, WS_CHILD | WS_VISIBLE | style, 0, 0, w, h, parent, @ptrFromInt(id), GetModuleHandleW(null), null);
}

/// Force a synchronous WM_PAINT (and whatever WM_NOTIFY/WM_DRAWITEM it triggers) on `hwnd` without a
/// message loop — `RDW_UPDATENOW` makes `RedrawWindow` deliver WM_PAINT directly if the invalidated
/// region is non-empty (docs: "before returning, ... send the WM_PAINT message").
fn verifyForcePaint(hwnd: HWND) void {
    _ = InvalidateRect(hwnd, null, 1);
    _ = RedrawWindow(hwnd, null, null, RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN);
}

test "ICC_* + common-control classes: InitCommonControlsEx succeeds and every mapped native class creates a real HWND" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const tree = verifyChild(parent, cls_treeview, TVS_HASBUTTONS | TVS_HASLINES | TVS_LINESATROOT, 1, 200, 100);
    try testing.expect(tree != null);
    const list = verifyChild(parent, cls_listview, LVS_REPORT, 2, 200, 100);
    try testing.expect(list != null);
    const tab = verifyChild(parent, cls_tab, 0, 3, 200, 100);
    try testing.expect(tab != null);
    const toolbar = verifyChild(parent, cls_toolbar, TBSTYLE_FLAT, 4, 200, 30);
    try testing.expect(toolbar != null);
    const rebar = verifyChild(parent, cls_rebar, 0, 5, 200, 30);
    try testing.expect(rebar != null);
    const status = verifyChild(parent, cls_status, SBARS_SIZEGRIP, 6, 200, 20);
    try testing.expect(status != null);
    const edit = verifyChild(parent, cls_edit, WS_BORDER | ES_AUTOHSCROLL, 7, 60, 20);
    try testing.expect(edit != null);
    const updown = verifyChild(parent, cls_updown, UDS_SETBUDDYINT | UDS_ARROWKEYS | UDS_ALIGNRIGHT, 8, 20, 40);
    try testing.expect(updown != null);
    const trackbar = verifyChild(parent, cls_trackbar, TBS_NOTICKS, 9, 100, 20);
    try testing.expect(trackbar != null);
}

test "TEXTMETRICW: real GetTextMetricsW populates a sane line height" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const hdc = GetDC(parent);
    try testing.expect(hdc != null);
    defer _ = ReleaseDC(parent, hdc);
    var tm: TEXTMETRICW = undefined;
    const ok = GetTextMetricsW(hdc, &tm);
    try testing.expect(ok != 0);
    // A default stock font's line height is a small positive px count — if our field order/types were
    // wrong, this would either be garbage (huge/negative-looking when reinterpreted) or GetTextMetricsW
    // itself would corrupt adjacent stack memory (crash under a debug CRT).
    try testing.expect(tm.tmHeight > 0 and tm.tmHeight < 200);
}

test "TVITEMW/TVINSERTSTRUCTW + TVN_SELCHANGEDW: real tree insert (TVI_ROOT/TVI_LAST) and selection notify" {
    verifyResetCapture();
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const tree = verifyChild(parent, cls_treeview, TVS_HASBUTTONS | TVS_HASLINES | TVS_LINESATROOT, 1, 200, 100);
    try testing.expect(tree != null);

    var buf0: [16]u16 = undefined;
    var buf1: [16]u16 = undefined;
    const w0 = toWideMut(&buf0, "root") catch unreachable;
    const w1 = toWideMut(&buf1, "child") catch unreachable;
    var root_item = TVINSERTSTRUCTW{ .hParent = TVI_ROOT, .hInsertAfter = TVI_LAST, .item = .{ .mask = TVIF_TEXT | TVIF_LPARAM, .pszText = w0, .lParam = 0 } };
    const h_root: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(tree, TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&root_item))))));
    try testing.expect(h_root != null); // a null return means the OS rejected our struct/sentinels
    var child_item = TVINSERTSTRUCTW{ .hParent = h_root, .hInsertAfter = TVI_LAST, .item = .{ .mask = TVIF_TEXT | TVIF_LPARAM, .pszText = w1, .lParam = 1 } };
    const h_child: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(tree, TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&child_item))))));
    try testing.expect(h_child != null);

    const TVM_GETCOUNT: UINT = TV_FIRST + 5; // 0x1105 (probe-only helper message; verified against commctrl.h)
    const count = SendMessageW(tree, TVM_GETCOUNT, 0, 0);
    try testing.expectEqual(@as(LRESULT, 2), count); // proves the OS actually parsed both inserts

    // Force the OS to select the child and fire TVN_SELCHANGEDW — the notification code THIS constant
    // must match. Before the 2026-07-16 fix this comparison used TVN_SELCHANGEDA's numeric value and
    // NEVER matched a real Unicode tree's notification, so onTreeSelChange() silently never fired.
    const TVGN_CARET: WPARAM = 0x0009;
    const TVM_SELECTITEM: UINT = TV_FIRST + 11; // 0x110B (probe-only; verified against commctrl.h)
    _ = SendMessageW(tree, TVM_SELECTITEM, TVGN_CARET, @bitCast(@intFromPtr(h_child)));
    try testing.expect(g_tvn_selchanged_seen); // comctl32 actually sent TVN_SELCHANGEDW with this constant
    try testing.expectEqual(@as(LPARAM, 1), g_tv_selchange_lparam); // itemNew.lParam == the row index we set
}

test "TCITEMW: real TCM_INSERTITEMW populates a SysTabControl32" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const tab = verifyChild(parent, cls_tab, 0, 1, 200, 100);
    try testing.expect(tab != null);
    var buf0: [16]u16 = undefined;
    var buf1: [16]u16 = undefined;
    const w0 = toWideMut(&buf0, "one") catch unreachable;
    const w1 = toWideMut(&buf1, "two") catch unreachable;
    var it0 = TCITEMW{ .mask = TCIF_TEXT, .pszText = w0 };
    var it1 = TCITEMW{ .mask = TCIF_TEXT, .pszText = w1 };
    const r0 = SendMessageW(tab, TCM_INSERTITEMW, 0, @bitCast(@intFromPtr(&it0)));
    const r1 = SendMessageW(tab, TCM_INSERTITEMW, 1, @bitCast(@intFromPtr(&it1)));
    try testing.expect(r0 >= 0 and r1 >= 0); // -1 (CB_ERR-shaped) would mean the OS rejected the struct
    const TCM_GETITEMCOUNT: UINT = TCM_FIRST + 4; // 0x1304 (probe-only; verified against commctrl.h)
    try testing.expectEqual(@as(LRESULT, 2), SendMessageW(tab, TCM_GETITEMCOUNT, 0, 0));
}

test "LVCOLUMNW/LVITEMW + LVM_GETHEADER hwndFrom forwarding: real listview insert and header NM_CUSTOMDRAW" {
    verifyResetCapture();
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const list = verifyChild(parent, cls_listview, LVS_REPORT, 1, 200, 100);
    try testing.expect(list != null);

    var colbuf: [16]u16 = undefined;
    const colw = toWideMut(&colbuf, "col") catch unreachable;
    var col = LVCOLUMNW{ .mask = LVCF_FMT | LVCF_WIDTH | LVCF_TEXT | LVCF_SUBITEM, .cx = 100, .pszText = colw };
    const colr = SendMessageW(list, LVM_INSERTCOLUMNW, 0, @bitCast(@intFromPtr(&col)));
    try testing.expect(colr >= 0);

    var rowbuf: [16]u16 = undefined;
    const roww = toWideMut(&rowbuf, "row0") catch unreachable;
    var row = LVITEMW{ .mask = LVIF_TEXT, .iItem = 0, .iSubItem = 0, .pszText = roww };
    const rowr = SendMessageW(list, LVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&row)));
    try testing.expect(rowr >= 0);
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(list, LVM_GETITEMCOUNT, 0, 0));

    // The flagged GUESS-LIST item (~line 3002): the header's forwarded WM_NOTIFY.hwndFrom must equal
    // the HWND LVM_GETHEADER returns — this is the ONLY way `themeForHeaderHwnd` can match a header
    // custom-draw notification back to its owning listview's theme.
    const header_hwnd: HWND = @ptrFromInt(@as(usize, @bitCast(SendMessageW(list, LVM_GETHEADER, 0, 0))));
    try testing.expect(header_hwnd != null);
    // Watch for `header_hwnd` specifically — the forced repaint interleaves the LISTVIEW's own
    // NM_CUSTOMDRAW stream with its header's, so "the last notification we saw" is not a reliable
    // stand-in for "did the header ever forward one" (a probe bug caught on the first real run: the
    // last hwndFrom in the batch was the listview itself, not the header, which looked like a
    // forwarding failure but was actually a test-harness mistake).
    g_watch_hwndFrom = header_hwnd;
    verifyForcePaint(list);
    verifyForcePaint(header_hwnd); // the header is a distinct HWND — force ITS paint directly too
    try testing.expect(g_notify_count > 0); // the forced repaint must have produced at least one WM_NOTIFY
    try testing.expect(g_watch_hwndFrom_seen); // the header DID send its own WM_NOTIFY, hwndFrom == header_hwnd

    // Also drive a real row selection and confirm LVN_ITEMCHANGED + the constant match.
    verifyResetCapture();
    var st = LVITEMW{ .mask = 0, .state = LVIS_SELECTED | LVIS_FOCUSED, .stateMask = LVIS_SELECTED | LVIS_FOCUSED };
    _ = SendMessageW(list, LVM_SETITEMSTATE, 0, @bitCast(@intFromPtr(&st)));
    try testing.expect(g_lvn_itemchanged_seen); // comctl32 sent LVN_ITEMCHANGED with LVIF_STATE|LVIS_SELECTED
    try testing.expectEqual(@as(i32, 0), g_lv_itemchange_iitem);
    try testing.expect((g_lv_itemchange_newstate & LVIS_SELECTED) != 0);
}

test "NM_CUSTOMDRAW: real PREPAINT then ITEMPREPAINT stage sequence for a themed tree" {
    verifyResetCapture();
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const tree = verifyChild(parent, cls_treeview, TVS_HASBUTTONS, 1, 200, 100);
    try testing.expect(tree != null);
    var buf: [16]u16 = undefined;
    const w = toWideMut(&buf, "n") catch unreachable;
    var item = TVINSERTSTRUCTW{ .hParent = TVI_ROOT, .hInsertAfter = TVI_LAST, .item = .{ .mask = TVIF_TEXT, .pszText = w } };
    _ = SendMessageW(tree, TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&item)));
    verifyForcePaint(tree);
    // If NMCUSTOMDRAW.dwDrawStage were at the wrong offset, this raw DWORD read would almost certainly
    // never equal CDDS_PREPAINT (0x1) — a wrong-offset read lands on hdr's tail or hdc's low bytes.
    try testing.expect(g_cd_seen_prepaint);
    try testing.expect(g_cd_seen_itemprepaint); // only reachable if our CDRF_NOTIFYITEMDRAW return worked
}

test "TBBUTTON + TB_BUTTONSTRUCTSIZE: real toolbar add and read-back" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const toolbar = verifyChild(parent, cls_toolbar, TBSTYLE_FLAT, 1, 200, 30);
    try testing.expect(toolbar != null);
    _ = SendMessageW(toolbar, TB_BUTTONSTRUCTSIZE, @sizeOf(TBBUTTON), 0);
    var btns = [_]TBBUTTON{
        .{ .idCommand = 100 },
        .{ .idCommand = 101 },
    };
    _ = SendMessageW(toolbar, TB_ADDBUTTONS, btns.len, @bitCast(@intFromPtr(&btns)));
    const TB_BUTTONCOUNT: UINT = WM_USER + 24; // 0x0418 (probe-only; verified against commctrl.h)
    const TB_GETBUTTON: UINT = WM_USER + 23; // 0x0417
    try testing.expectEqual(@as(LRESULT, 2), SendMessageW(toolbar, TB_BUTTONCOUNT, 0, 0));
    var readback: TBBUTTON = undefined;
    const got = SendMessageW(toolbar, TB_GETBUTTON, 1, @bitCast(@intFromPtr(&readback)));
    try testing.expect(got != 0); // if TB_BUTTONSTRUCTSIZE never landed, comctl32 uses a stale/default
    // struct size and this read-back either fails or returns garbage — the very bug the 2026-07-16 fix
    // (WM_USER+52 → WM_USER+30) addresses.
    try testing.expectEqual(@as(i32, 101), readback.idCommand);
}

test "REBARBANDINFOW + RB_INSERTBAND_W: real rebar band insert and read-back" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const toolbar = verifyChild(parent, cls_toolbar, TBSTYLE_FLAT, 1, 100, 24);
    try testing.expect(toolbar != null);
    const rebar = verifyChild(parent, cls_rebar, 0, 2, 200, 30);
    try testing.expect(rebar != null);
    var band = REBARBANDINFOW{
        .fMask = RBIM_STYLE | RBIM_CHILD | RBIM_CHILDSIZE | RBIM_SIZE,
        .fStyle = RBBS_CHILDEDGE,
        .hwndChild = toolbar,
        .cyMinChild = 24,
        .cx = 150,
    };
    const inserted = SendMessageW(rebar, RB_INSERTBAND_W, 0xFFFFFFFF, @bitCast(@intFromPtr(&band)));
    try testing.expect(inserted != 0); // BOOL — 0 means the OS rejected the (band, message-id) pair.
    // Before the 2026-07-16 fix this sent RB_INSERTBANDA (WM_USER+1); confirm the band actually landed:
    const RB_GETBANDCOUNT: UINT = WM_USER + 12; // 0x040C (probe-only; verified against commctrl.h)
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(rebar, RB_GETBANDCOUNT, 0, 0));
}

test "NMUPDOWN/UDM_*: real EDIT+UPDOWN buddy link and position round-trip" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const edit = verifyChild(parent, cls_edit, WS_BORDER | ES_AUTOHSCROLL, 1, 60, 20);
    try testing.expect(edit != null);
    const updown = verifyChild(parent, cls_updown, UDS_SETBUDDYINT | UDS_ARROWKEYS | UDS_ALIGNRIGHT, 2, 20, 20);
    try testing.expect(updown != null);
    _ = SendMessageW(updown, UDM_SETBUDDY, @bitCast(@intFromPtr(edit)), 0);
    _ = SendMessageW(updown, UDM_SETRANGE32, 0, 100);
    _ = SendMessageW(updown, UDM_SETPOS32, 0, 42);
    const pos = SendMessageW(updown, UDM_GETPOS32, 0, 0);
    try testing.expectEqual(@as(i32, 42), @as(i32, @truncate(pos)));
    // NOTE: UDN_DELTAPOS (a simulated arrow-button click) is NOT exercised here — synthesizing a
    // reliable click position headlessly was judged not worth the flakiness risk for this pass; the
    // struct layout (NMUPDOWN) is comptime-verified above and matches commctl32.h field-for-field. Flag
    // for a follow-on if the click path itself is ever suspected.
}

test "DRAWITEMSTRUCT: real WM_DRAWITEM dispatch for an owner-draw BS_OWNERDRAW button" {
    verifyResetCapture();
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const btn = verifyChild(parent, std.unicode.utf8ToUtf16LeStringLiteral("BUTTON"), BS_OWNERDRAW, 1, 80, 24);
    try testing.expect(btn != null);
    verifyForcePaint(btn);
    // These are fields the OS itself populates in a struct WE define but never allocate — the only
    // genuine way to confirm our offset transcription matches what USER32 actually writes.
    try testing.expectEqual(ODT_BUTTON, g_drawitem_ctltype);
    try testing.expectEqual(btn, g_drawitem_hwnditem);
    try testing.expect(g_drawitem_hdc != null);
    try testing.expect((g_drawitem_itemaction & ODA_DRAWENTIRE) != 0);
}
