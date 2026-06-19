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
// trailing run (tmFirstChar..tmCharSet are WCHAR/BYTE). GUESS-LIST item — transcribed from wingdi.h.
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
extern "user32" fn GetMessageW(*MSG, HWND, UINT, UINT) callconv(.winapi) i32;
extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) BOOL;
extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn LoadCursorW(HINSTANCE, LPCWSTR) callconv(.winapi) HCURSOR;
extern "user32" fn SetWindowTextW(HWND, [*:0]const u16) callconv(.winapi) BOOL;
extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) BOOL;
extern "user32" fn SendMessageW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn MoveWindow(HWND, i32, i32, i32, i32, BOOL) callconv(.winapi) BOOL;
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
// Accelerator table: build from an ACCEL[] (key + command-id pairs), TranslateAccelerator in the message
// loop maps a matched Alt-key to a WM_COMMAND on the window, DestroyAcceleratorTable on teardown.
extern "user32" fn CreateAcceleratorTableW([*]ACCEL, i32) callconv(.winapi) HACCEL;
extern "user32" fn TranslateAcceleratorW(HWND, HACCEL, *MSG) callconv(.winapi) i32;
extern "user32" fn DestroyAcceleratorTable(HACCEL) callconv(.winapi) BOOL;

const WS_OVERLAPPEDWINDOW: DWORD = 0x00CF0000; // caption + sysmenu + thickframe + min/max box
const WS_CHILD: DWORD = 0x40000000;
const WS_VISIBLE: DWORD = 0x10000000;
const SS_LEFT: DWORD = 0x0000;
const BS_PUSHBUTTON: DWORD = 0x0000;
const BS_AUTOCHECKBOX: DWORD = 0x0003;
const WS_BORDER: DWORD = 0x00800000;
const ES_LEFT: DWORD = 0x0000;
const ES_AUTOHSCROLL: DWORD = 0x0080;
const PBM_SETRANGE32: UINT = 0x0406; // commctrl: set the progress range as two i32s (wParam=low, lParam=high)
const PBM_SETPOS: UINT = 0x0402; // commctrl: set the progress position (wParam=pos)
const PROGRESS_RANGE: i32 = 1000; // we map value 0.0–1.0 onto 0–1000 for smooth fill
const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
const SW_SHOW: i32 = 5;
const WM_DESTROY: UINT = 0x0002;
const WM_SIZE: UINT = 0x0005;
const WM_COMMAND: UINT = 0x0111;
const WM_SETFONT: UINT = 0x0030;
const WM_TIMER: UINT = 0x0113;
const WM_NOTIFY: UINT = 0x004E; // a common-control notification (NMHDR-carrying; tab strip TCN_*, etc.)
const WM_HSCROLL: UINT = 0x0114; // a horizontal scroll/trackbar event (the slider's thumb moved)
const BM_SETCHECK: UINT = 0x00F1;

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

// ── LISTBOX styles + messages (winuser.h). ───────────────────────────────────────────────────────────
const LBS_NOTIFY: DWORD = 0x0001; // send WM_COMMAND on selection change / double-click
const LB_ADDSTRING: UINT = 0x0180; // append an item; returns its index
const LB_SETCURSEL: UINT = 0x0186; // select item wParam (−1 clears)
const LB_GETCURSEL: UINT = 0x0188; // returns the selected index (LB_ERR = -1 if none)
const LBN_SELCHANGE: u16 = 1; // WM_COMMAND HIWORD notify: the listbox's selection changed (user-driven)
const CB_ERR: isize = -1; // CB_GETCURSEL / LB_GETCURSEL "no selection" sentinel (== LB_ERR)

// ── TRACKBAR (slider) class messages (commctrl.h). ───────────────────────────────────────────────────
const TBM_SETPOS: UINT = 0x0405; // set the thumb position (wParam = redraw bool, lParam = pos)
const TBM_SETRANGE: UINT = 0x0406; // set min/max (wParam = redraw, lParam = MAKELONG(min, max))
const TBM_GETPOS: UINT = 0x0400; // WM_USER+0 — returns the thumb's current position (after a WM_HSCROLL)
const TRACKBAR_MAX: i32 = 1000; // we map the normalized value 0.0–1.0 onto 0–1000 like the progress bar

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
// laid out correctly so TCM_INSERTITEMW reads the right offsets. GUESS-LIST item.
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
const WidgetEntry = struct { control: *prism.Control, hwnd: HWND, kind: prism.WidgetKind };

// A menu leaf's recorded command: the action to run + its opaque ctx. The id it lives at is its index in
// the Window's `menu_cmds` table + MENU_ID_BASE, so a WM_COMMAND id ≥ MENU_ID_BASE indexes it directly.
const MenuCommand = struct { action: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque };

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
// SINGLE-WINDOW ASSUMPTION: `LayoutContext.textWidth` is a plain `fn([]const u8) u16` with no context
// pointer, so the measure fn reads MODULE-LEVEL state — the GUI font + a screen DC + the cached line
// height, all set by `Window.present` for the current window. The win32 backend is single-window-at-a-
// time today, so one global measure font is correct; a future multi-window backend must thread the
// font through `measure` (the LayoutContext lives in the layout protocol, so that's a protocol change,
// not a win32-local one — noted in docs/rendering-projections.md's multi-window omission).
const FALLBACK_CHAR_W: u16 = 8; // used only before `present` primes the GDI font (e.g. a stray measure)
const FALLBACK_CHAR_H: u16 = 20;
var measure_font: HFONT = null; // the DEFAULT_GUI_FONT children use; set in `present`
var measure_line_h: u16 = FALLBACK_CHAR_H; // tmHeight of `measure_font`, cached in `present`

/// Real GDI text width: get a screen DC, select the GUI font, measure the UTF-16 string, restore +
/// release. Falls back to the cell-approximation if the font isn't primed yet or any GDI call fails.
fn gdiTextWidth(s: []const u8) u16 {
    if (measure_font == null) return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    const dc = GetDC(null) orelse return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    defer _ = ReleaseDC(null, dc);
    const prev = SelectObject(dc, measure_font);
    defer _ = SelectObject(dc, prev); // restore the DC's original font
    var buf: [512]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(buf[0..], s) catch return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    if (n == 0) return 0;
    var sz: SIZE = undefined;
    if (GetTextExtentPoint32W(dc, &buf, @intCast(n), &sz) == 0) return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
    return @intCast(@max(0, sz.cx));
}

fn pxLineHeight() u16 {
    return measure_line_h;
}

/// Prime `measure_font` + `measure_line_h` from the window's GUI font (DEFAULT_GUI_FONT — the same font
/// `realize` sends children via WM_SETFONT). Call once in `present`, before laying out.
fn primeMeasureFont() void {
    measure_font = @ptrCast(GetStockObject(DEFAULT_GUI_FONT));
    measure_line_h = FALLBACK_CHAR_H;
    if (measure_font == null) return;
    if (GetDC(null)) |dc| {
        defer _ = ReleaseDC(null, dc);
        const prev = SelectObject(dc, measure_font);
        defer _ = SelectObject(dc, prev);
        var tm: TEXTMETRICW = undefined;
        if (GetTextMetricsW(dc, &tm) != 0 and tm.tmHeight > 0) measure_line_h = @intCast(tm.tmHeight);
    }
}

// The pixel layout context is built per-`present` (so it reads the freshly-primed line height). `unit_w`
// /`unit_h` keep `Grid.Track.fixed` literals interpreted as device pixels for the native projection.
fn layoutPx() prism.LayoutContext {
    return .{ .textWidth = gdiTextWidth, .line_height = pxLineHeight(), .unit_w = 1, .unit_h = 1 };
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

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("PrismWindow");
var class_registered = false;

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
                if (id >= MENU_ID_BASE) w.onMenuCommand(id) else w.onCommand(id, notify);
            }
            return 0;
        },
        WM_NOTIFY => {
            // A common-control notification (lParam → NMHDR). We handle the tab strip's TCN_SELCHANGE:
            // the user picked a different tab ⇒ drive the prism TabControl's selection so the right page
            // realizes + the bound Signal updates. Everything else falls through to the OS default.
            if (windowFromHwnd(hwnd)) |w| {
                const nm: *const NMHDR = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (nm.code == TCN_SELCHANGE) {
                    w.onTabSelChange(nm.hwndFrom);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_HSCROLL => {
            // A horizontal scroll — a trackbar (slider) thumb moved. lParam = the trackbar's HWND. Read
            // its position and drive the bound Slider through the SAME reactive path the keyboard uses.
            if (windowFromHwnd(hwnd)) |w| {
                const bar: HWND = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (bar != null) {
                    w.onSliderScroll(bar);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_TIMER => {
            // Our reactive-sync tick: push any model changes (Signal-driven dirty controls) to the HWNDs.
            if (wparam == SYNC_TIMER_ID) {
                if (windowFromHwnd(hwnd)) |w| w.sync();
                return 0;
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

pub const Window = struct {
    hwnd: HWND,
    hinst: HINSTANCE,
    root: ?*prism.Control = null, // the projected tree (for resize relayout)
    n_widgets: usize = 0,
    widgets: [MAX_WIDGETS]WidgetEntry = undefined, // control → child-HWND map (resize + WM_COMMAND)
    // Menu command table: index = (menu command id − MENU_ID_BASE). A leaf MenuItem's {action, ctx} is
    // recorded at its assigned id when the bar is built, so a WM_COMMAND whose id ≥ MENU_ID_BASE routes
    // to its action. Menu ids live ABOVE the widget id range, so the two never collide.
    n_menu_cmds: usize = 0,
    menu_cmds: [MAX_MENU_COMMANDS]MenuCommand = undefined,
    hmenu: HMENU = null, // the attached menu bar (for teardown)
    // Accelerator table built from the menu's command mnemonics (a leaf `&Open` ⇒ Alt-O → its WM_COMMAND).
    // `pumpUntilClosed` runs `TranslateAcceleratorW` against it so Alt-<letter> fires the command directly,
    // even when keyboard focus sits on a child control. Built in `setMenu`; destroyed in `deinit`/rebuild.
    haccel: HACCEL = null,
    accels: [MAX_ACCELS]ACCEL = undefined,
    n_accels: usize = 0,

    /// Open a top-level window with the native title bar. `title` is the caption text; `width`/`height`
    /// are the outer window size in pixels. Shows the window; call `pumpUntilClosed` to run it.
    pub fn open(title: []const u8, width: i32, height: i32) !Window {
        const hinst = GetModuleHandleW(null);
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
        const hwnd = CreateWindowExW(
            0,
            class_name,
            try toWide(&title_buf, title),
            WS_OVERLAPPEDWINDOW,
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
        _ = ShowWindow(hwnd, SW_SHOW);
        _ = UpdateWindow(hwnd);
        return .{ .hwnd = hwnd, .hinst = hinst };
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

    /// Project a prism `Control` tree into native child widgets. Lay the tree out in pixels against the
    /// client area, then walk it: each control that maps to a native widget (`vtable.widget`) becomes a
    /// child HWND at its arranged rect; LAYOUT-ONLY controls (panels, decorators) make no HWND — they
    /// only position their children. Records the control→HWND map so resize can reflow and WM_COMMAND can
    /// route. Call once; resizing thereafter is handled by `relayout`.
    pub fn present(self: *Window, root: *prism.Control) !void {
        self.root = root;
        self.n_widgets = 0;
        _ = SetWindowLongPtrW(self.hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(self)));
        primeMeasureFont(); // prime the module-level GDI measure font (single-window assumption) before layout
        self.layoutTree();
        try self.realize(root);
        // The realize pass paints the initial state; clear render-dirty so the first `sync()` tick is a
        // no-op (every control starts `needs_render = true`).
        for (self.widgets[0..self.n_widgets]) |e| e.control.needs_render = false;
    }

    fn layoutTree(self: *Window) void {
        const root = self.root orelse return;
        var rc: RECT = undefined;
        _ = GetClientRect(self.hwnd, &rc);
        const w: u16 = @intCast(@max(0, rc.right - rc.left));
        const h: u16 = @intCast(@max(0, rc.bottom - rc.top));
        _ = root.measure(.{ .w = w, .h = h }, layoutPx());
        root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    }

    fn realize(self: *Window, c: *prism.Control) !void {
        if (c.vtable.widget) |widgetFn| {
            const spec = widgetFn(c);
            const r = c.rect;
            const mapped = switch (spec.kind) {
                .label => .{ cls_static, WS_CHILD | WS_VISIBLE | SS_LEFT },
                .button => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON },
                .checkbox => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX },
                .edit => .{ cls_edit, WS_CHILD | WS_VISIBLE | WS_BORDER | ES_LEFT | ES_AUTOHSCROLL },
                .progress => .{ cls_progress, WS_CHILD | WS_VISIBLE },
                // A self-managing radio (mutual exclusion within its WS_GROUP run); BM_SETCHECK syncs it.
                .radio => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_AUTORADIOBUTTON | WS_GROUP },
                // A captioned 3D frame; the caption is the window text (spec.text).
                .group => .{ cls_button, WS_CHILD | WS_VISIBLE | BS_GROUPBOX },
                // A horizontal slider; range + pos set after create (TBM_SETRANGE/SETPOS).
                .slider => .{ cls_trackbar, WS_CHILD | WS_VISIBLE },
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
            };
            var buf: [512]u16 = undefined;
            const id = self.n_widgets + 1; // control id = widget index + 1 (WM_COMMAND LOWORD)
            const child = CreateWindowExW(
                0,
                mapped[0],
                try toWide(&buf, spec.text),
                mapped[1],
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
                if (GetStockObject(DEFAULT_GUI_FONT)) |font| _ = SendMessageW(child, WM_SETFONT, @intFromPtr(font), 1);
                switch (spec.kind) {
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
                    .tab => insertTabs(child, spec.items),
                    .statusbar => {
                        const sb: *const prism.StatusBar = @fieldParentPtr("control", c);
                        setStatusParts(child, sb);
                    },
                    else => {},
                }
                if (self.n_widgets < self.widgets.len) {
                    self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = spec.kind };
                    self.n_widgets += 1;
                }
            }
        }
        for (c.vtable.children(c)) |child| try self.realize(child);
    }

    /// Re-lay-out the tree for the current client size and move every child widget to its new rect. A
    /// status bar is exempt from the move (it CCS_BOTTOM auto-docks): instead we forward it a WM_SIZE so it
    /// re-docks across the new width, then re-divide its panes (`setStatusParts` against the new client
    /// width) so per-pane boundaries track the resize.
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
            const r = e.control.rect;
            _ = MoveWindow(e.hwnd, @intCast(r.x), @intCast(r.y), @intCast(r.w), @intCast(r.h), 1);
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
        for (self.widgets[0..self.n_widgets]) |e| {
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
            }
            e.control.needs_render = false; // pushed ⇒ clean, so we don't re-push every tick
        }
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

    /// A child widget sent a WM_COMMAND: `id` = its control id, `notify` = the HIWORD notification code.
    /// A button click / checkbox-radio toggle drives the bound control BY VERB (the same cap-checked path
    /// an agent or the keyboard uses). A combo's CBN_SELCHANGE reads the new index off the HWND and drives
    /// the ComboBox's selection (reactive). A listbox's LBN_SELCHANGE is decoded but `List` carries no
    /// selection field yet — noted follow-on (give List a selection model); we ignore it rather than fake.
    fn onCommand(self: *Window, id: u16, notify: u16) void {
        if (id == 0 or id > self.n_widgets) return;
        const e = self.widgets[id - 1];
        switch (e.kind) {
            .button => prism.invokeAction(e.control, .invoke, .{}) catch {},
            // the native auto-checkbox/radio already flipped its own display; mirror it through the verb
            .checkbox, .radio => prism.invokeAction(e.control, .toggle, .{}) catch {},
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
                // LBN_SELCHANGE decoded, but `List` has no selection field to drive — noted follow-on
                // (List needs a selected-index + bindable Signal, like ComboBox). Ignore for now.
            },
            // label/edit/progress/group aren't verb-activated leaves; slider is WM_HSCROLL, tab is
            // WM_NOTIFY, statusbar panes are display-only — none route through WM_COMMAND.
            .label, .edit, .progress, .group, .slider, .tab, .statusbar => {},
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
        const tc: *prism.TabControl = @fieldParentPtr("control", e.control);
        tc.selectTab(@intCast(sel)); // reactive: the bound Signal updates, the page subtree re-lays-out
        self.rebuildBody(); // the live page changed ⇒ re-realize the child HWNDs for the new subtree
    }

    /// A trackbar (slider) thumb moved (WM_HSCROLL). Find the Slider that owns this HWND, read its native
    /// position (TBM_GETPOS), normalize to [0,1] → the slider's [min,max], and drive the bound value
    /// through `setValue` — the SAME reactive path the keyboard uses (writes the Signal, fires on_change).
    fn onSliderScroll(self: *Window, from: HWND) void {
        const e = self.widgetByHwnd(from) orelse return;
        if (e.kind != .slider) return;
        const pos = SendMessageW(from, TBM_GETPOS, 0, 0); // 0..TRACKBAR_MAX
        const norm: f32 = @as(f32, @floatFromInt(@max(0, @min(pos, TRACKBAR_MAX)))) / @as(f32, @floatFromInt(TRACKBAR_MAX));
        const sl: *prism.Slider = @fieldParentPtr("control", e.control);
        sl.setValue(sl.min + norm * (sl.max - sl.min)); // de-normalize onto the slider's range, then drive
    }

    /// Find the realized widget entry whose child HWND is `hwnd` (linear scan; the widget set is small).
    fn widgetByHwnd(self: *Window, hwnd: HWND) ?WidgetEntry {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.hwnd == hwnd) return e;
        }
        return null;
    }

    /// Tear down the realized child HWNDs and re-realize the current tree — used when the live subtree
    /// changes (a tab switch swaps which page's controls are present). Destroys the existing child windows
    /// (so the old page's widgets vanish), clears the map, and re-walks the (re-laid-out) tree.
    fn rebuildBody(self: *Window) void {
        const root = self.root orelse return;
        for (self.widgets[0..self.n_widgets]) |e| _ = DestroyWindow(e.hwnd);
        self.n_widgets = 0;
        self.layoutTree(); // the selected page changed ⇒ re-measure/arrange before re-realizing
        self.realize(root) catch {};
        for (self.widgets[0..self.n_widgets]) |e| e.control.needs_render = false;
    }

    /// Run the standard message loop until the window is closed (WM_QUIT). Blocks. If a menu accelerator
    /// table was built (`setMenu` with mnemonic-bearing commands), `TranslateAcceleratorW` runs first so an
    /// Alt-<letter> is turned into the command's WM_COMMAND before normal translate/dispatch.
    pub fn pumpUntilClosed(self: *Window) void {
        var msg: MSG = undefined;
        while (GetMessageW(&msg, null, 0, 0) > 0) {
            // An accelerator match is consumed here (posts WM_COMMAND to the window); otherwise translate +
            // dispatch as usual. TranslateAcceleratorW returns nonzero when it handled the message.
            if (self.haccel != null and TranslateAcceleratorW(self.hwnd, self.haccel, &msg) != 0) continue;
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
    }

    /// Release the accelerator table + menu (the HWND's child windows + timer die with the window). Safe to
    /// call after `pumpUntilClosed` returns; idempotent.
    pub fn deinit(self: *Window) void {
        if (self.haccel) |h| {
            _ = DestroyAcceleratorTable(h);
            self.haccel = null;
        }
        if (self.hmenu) |m| {
            _ = DestroyMenu(m);
            self.hmenu = null;
        }
    }
};
