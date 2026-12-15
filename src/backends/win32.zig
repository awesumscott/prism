//! Win32 native-widget backend (the `prism_win32` module). The native projection's idea: the same
//! `Control` tree drives real USER32 widgets (an HWND per node) instead of a cell `Surface`. It owns a
//! captioned overlapped window (the OS draws the title bar — caption, system menu, min/max/close, resize
//! frame), maps each leaf control to its native class, and pumps messages until the window closes. Beyond
//! the static projection it wires the controls' INTERACTION back to the reactive tree: a button/checkbox/
//! radio activation drives the bound control by verb; a combo's CBN_SELCHANGE drives the ComboBox; a
//! trackbar's WM_HSCROLL drives the Slider; a tab strip's TCN_SELCHANGE swaps the live page (re-realizing
//! its subtree); a menu bar is the system's own (its top-level letters open its menus); a status
//! bar re-divides its panes on resize. Raw `user32`/`kernel32`/`gdi32`/`comctl32` externs (like
//! `term_windows.zig`), so it doesn't depend on `std.os.windows` churn. Windows-only.

const std = @import("std");
const w32 = @import("win32_consts.zig");
const builtin = @import("builtin");
const prism = @import("prism");
const input = @import("wgz_input"); // wgz's UTF-16 assembler for WM_CHAR (the scancode decode is in win32_keys.zig)

const hostNow = @import("prism_terminal").hostNow; // the OS monotonic clock as a frame `Instant`: one home, terminal.zig
// Platform-free theme helpers (extracted so their tests run on the host under `zig build test`).
const win32_theme = @import("win32_theme.zig");
const dm = @import("win32_darkmode.zig"); // the dark-mode ordinals and classes: nothing else in the backend names one (W1)
// Platform-free Tooltip TTM_*/TOOLINFOW helpers (same extraction reason — see its module doc for the
// TRACK-mode scope-fence rationale).
const win32_tooltip = @import("win32_tooltip.zig");
// Native StatusBar decisions (part chrome from SB_GETBORDERS, tooltip text per part) — platform-free, host-tested.
const win32_statusbar = @import("win32_statusbar.zig");
// The native projection's coordinate spaces (host px / island px / island cells) and the click and
// owner-draw island layout math, typed per space (same extraction reason).
const coords = @import("win32_coords.zig");
const com = @import("win32_com.zig"); // COM by hand: the UI Automation providers' vtables, VARIANT/BSTR/SAFEARRAY (U2)
const uia = @import("win32_uia.zig"); // the UI Automation providers for prism-drawn islands, over `win32_uia_map` (U2)
const tab_page = @import("win32_tabpage.zig");
const win32_textscroll = @import("win32_textscroll.zig"); // what a native TextArea keeps of scroll + selection on a text push (01M970S55)
const win32_scroll = @import("win32_scroll.zig"); // scroll-code step arithmetic + the follow-tail bottom test: the platform-free half
const wide_mod = @import("win32_wide.zig");
const clip = @import("win32_clipboard.zig"); // CF_UNICODETEXT sizing + the call/ownership sequence: the platform-free half
const ctxreq = @import("win32_context.zig"); // WM_CONTEXTMENU: origin, surface, ListView row and anchor: the platform-free half
const keys = @import("win32_keys.zig"); // WM_KEYDOWN/UP -> `Key` edges: the platform-free half
const ptr = @import("win32_pointer.zig"); // mouse messages -> `PointerInput`, the capture decision: the platform-free half
const activation = @import("win32_activation.zig"); // what caps a control presents on user activation
// The overlay reconcile's DECISION half — realization by kind, cascade-child subsumption by lineage,
// which surfaces activate (rendering-projections.md §3a). Platform-free, so its assertions run on any
// host under `zig build test`; this file owns the USER32 calls it decides on.
const overlay_plan = @import("win32_overlay.zig");
const realize_plan = @import("win32_realize.zig");
const combo_plan = @import("win32_combo.zig");
const list_scroll = @import("win32_listscroll.zig"); // a LISTBOX under a ScrollViewer host: who scrolls, child placement, row reveal
const notify_fwd = @import("win32_notify.zig"); // which child-to-parent notifications a ScrollViewer host hands up to its parent
const sash_plan = @import("win32_sash.zig"); // the SplitView sash window: point translation, cursor, arrow keys, grab thickness, move test
const list_plan = @import("win32_list.zig"); // native LISTBOX/COMBOBOX refill-on-change + selection/echo decisions
const edit_plan = @import("win32_edit.zig"); // native EDIT typing readback: echo vs user edit, push-skip, UTF-16 readback sizing
const tree_plan = @import("win32_tree.zig"); // native TreeView expand routing, rebuild expansion/selection, echo suppression

comptime {
    if (builtin.target.os.tag != .windows) @compileError("prism_win32 is Windows-only (build it for a -windows target)");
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
const WPARAM = usize;
const LPARAM = isize;
const LRESULT = isize;
const LPCWSTR = ?[*:0]const u16;

const POINT = extern struct { x: i32, y: i32 };
const RECT = w32.RECT;
const SIZE = extern struct { cx: i32, cy: i32 };
const HDC = ?*anyopaque;
const HFONT = ?*anyopaque;
const HGDIOBJ = ?*anyopaque;
const UINT_PTR = usize; // SetTimer's nIDEvent + its return id are UINT_PTR
// TEXTMETRICW (filled by GetTextMetricsW). Only tmHeight is read, but the WHOLE struct must lay out as in
// wingdi.h (LONG fields, then the WCHAR/BYTE tail) so the OS writes the right bytes. Verified on real
// Windows: see the "TEXTMETRICW: real GetTextMetricsW…" test below.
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
extern "user32" fn GetKeyState(i32) callconv(.winapi) i16; // high bit = down (the state as of the message being handled)
extern "user32" fn SetCapture(HWND) callconv(.winapi) HWND; // mouse capture: the release outside the client still arrives
extern "user32" fn ReleaseCapture() callconv(.winapi) BOOL;
extern "user32" fn SetFocus(HWND) callconv(.winapi) HWND; // a click on the sash takes the keyboard so its arrows work
extern "user32" fn GetFocus() callconv(.winapi) HWND;
extern "user32" fn SetCursor(HCURSOR) callconv(.winapi) HCURSOR;
extern "user32" fn GetCapture() callconv(.winapi) HWND;
extern "user32" fn ScreenToClient(HWND, *POINT) callconv(.winapi) BOOL; // a WM_MOUSEWHEEL point is in SCREEN coordinates
extern "user32" fn TrackMouseEvent(*TRACKMOUSEEVENT) callconv(.winapi) BOOL; // one-shot WM_MOUSELEAVE
extern "user32" fn MonitorFromWindow(HWND, UINT) callconv(.winapi) ?*anyopaque;
extern "user32" fn GetMonitorInfoW(?*anyopaque, *MONITORINFO) callconv(.winapi) BOOL;
const MONITORINFO = extern struct { cbSize: u32 = @sizeOf(MONITORINFO), rcMonitor: RECT, rcWork: RECT, dwFlags: u32 };
extern "user32" fn SystemParametersInfoW(UINT, UINT, ?*anyopaque, UINT) callconv(.winapi) BOOL;
const TRACKMOUSEEVENT = extern struct { cbSize: DWORD = @sizeOf(TRACKMOUSEEVENT), dwFlags: DWORD, hwndTrack: HWND, dwHoverTime: DWORD = 0 };
extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) BOOL;
extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn LoadCursorW(HINSTANCE, LPCWSTR) callconv(.winapi) HCURSOR;
/// `LoadCursorW` with MAKEINTRESOURCE's integer id as an integer: IDC_SIZENS (32645) is odd, and an odd value is not a valid `[*:0]const u16`
/// (a Debug build panics "incorrect alignment" casting it). The same export, so the OS sees the same call.
const LoadCursorById = @extern(*const fn (HINSTANCE, usize) callconv(.winapi) HCURSOR, .{ .name = "LoadCursorW", .library_name = "user32" });
extern "user32" fn SetWindowTextW(HWND, [*:0]const u16) callconv(.winapi) BOOL;
extern "user32" fn GetWindowTextLengthW(HWND) callconv(.winapi) i32;
extern "user32" fn GetWindowTextW(HWND, [*]u16, i32) callconv(.winapi) i32;
extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) BOOL;
extern "user32" fn GetWindowRect(HWND, *RECT) callconv(.winapi) BOOL;
extern "user32" fn SendMessageW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn MoveWindow(HWND, i32, i32, i32, i32, BOOL) callconv(.winapi) BOOL;
extern "user32" fn SetWindowPos(HWND, HWND, i32, i32, i32, i32, UINT) callconv(.winapi) BOOL;
extern "user32" fn SetWindowLongPtrW(HWND, i32, isize) callconv(.winapi) isize;
extern "user32" fn GetWindowLongPtrW(HWND, i32) callconv(.winapi) isize;
extern "user32" fn CallWindowProcW(isize, HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT; // the LISTBOX page hook forwards what it does not take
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
// TrackPopupMenuEx: pops a menu at SCREEN (x, y); with TPM_RETURNCMD it blocks and returns the chosen command
// id (no WM_COMMAND routing); `lptpm` is unused (null). Unverified on real Windows.
extern "user32" fn TrackPopupMenuEx(HMENU, UINT, i32, i32, HWND, ?*anyopaque) callconv(.winapi) BOOL;
// The clipboard (01M8X8EN5): `prism.clipboard.setText` -> CF_UNICODETEXT. Unverified on real Windows.
extern "user32" fn OpenClipboard(HWND) callconv(.winapi) BOOL;
extern "user32" fn CloseClipboard() callconv(.winapi) BOOL;
extern "user32" fn EmptyClipboard() callconv(.winapi) BOOL;
extern "user32" fn SetClipboardData(UINT, ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalAlloc(UINT, usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalLock(?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GlobalFree(?*anyopaque) callconv(.winapi) ?*anyopaque;

/// `win32_clipboard.setText`'s `Api` over the real calls. The window is the clipboard's owner: `OpenClipboard(NULL)`
/// would make `SetClipboardData` fail after `EmptyClipboard`.
const ClipboardApi = struct {
    owner: HWND,
    pub const Handle = *anyopaque;
    pub fn open(self: *ClipboardApi) bool {
        return OpenClipboard(self.owner) != 0;
    }
    pub fn close(_: *ClipboardApi) void {
        _ = CloseClipboard();
    }
    pub fn alloc(_: *ClipboardApi, bytes: usize) ?Handle {
        return GlobalAlloc(w32.GMEM_MOVEABLE, bytes);
    }
    pub fn free(_: *ClipboardApi, h: Handle) void {
        _ = GlobalFree(h);
    }
    pub fn lock(_: *ClipboardApi, h: Handle) ?*anyopaque {
        return GlobalLock(h);
    }
    pub fn unlock(_: *ClipboardApi, h: Handle) void {
        _ = GlobalUnlock(h);
    }
    pub fn empty(_: *ClipboardApi) bool {
        return EmptyClipboard() != 0;
    }
    pub fn setData(_: *ClipboardApi, h: Handle) bool {
        return SetClipboardData(w32.CF_UNICODETEXT, h) != null;
    }
};

/// The sink `pumpUntilClosed` installs into `prism.clipboard`; `ctx` is the `*Window`.
fn clipboardSet(ctx: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
    const w: *Window = @ptrCast(@alignCast(ctx.?));
    var api = ClipboardApi{ .owner = w.hwnd };
    return clip.setText(&api, utf8);
}

// EndMenu: ends the OS menu's modal loop from outside it — the native realization of a model-originated close
// while `TrackPopupMenuEx` is up. Unverified on real Windows.
// see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection
extern "user32" fn EndMenu() callconv(.winapi) BOOL;
// PostMessageW QUEUES rather than calling the window procedure inline: modal entry is posted, never nested, so
// `TrackPopupMenuEx`'s loop is entered from the TOP of the pump, never inside the handler that asked for it.
// see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection
extern "user32" fn PostMessageW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) BOOL;
// ClientToScreen (winuser.h): converts a client-coordinate POINT (in place) to screen coordinates —
// used to anchor a TrackPopupMenu / an owned popup shell window at a control's already-arranged rect.
extern "user32" fn ClientToScreen(HWND, *POINT) callconv(.winapi) BOOL;
// Owner-draw paint plumbing: BeginPaint/EndPaint bracket a WM_PAINT; SetDIBitsToDevice blits our cell-
// rasterized DIB into the child's client DC; InvalidateRect re-queues a paint on resize; FillRect clears
// the background. (winuser.h / wingdi.h.)
extern "user32" fn BeginPaint(HWND, *PAINTSTRUCT) callconv(.winapi) HDC;
extern "user32" fn EndPaint(HWND, *const PAINTSTRUCT) callconv(.winapi) BOOL;
extern "user32" fn InvalidateRect(HWND, ?*const RECT, BOOL) callconv(.winapi) BOOL;
extern "uxtheme" fn SetWindowTheme(HWND, ?[*:0]const u16, ?[*:0]const u16) callconv(.winapi) i32; // documented: "" / "" = no visual style
extern "user32" fn SetPropW(HWND, [*:0]const u16, ?*anyopaque) callconv(.winapi) BOOL;
extern "user32" fn GetPropW(HWND, [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "user32" fn RemovePropW(HWND, [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "user32" fn FillRect(HDC, *const RECT, HBRUSH) callconv(.winapi) i32;
extern "gdi32" fn SetDIBitsToDevice(HDC, i32, i32, DWORD, DWORD, i32, i32, UINT, UINT, ?*const anyopaque, *const BITMAPINFO, UINT) callconv(.winapi) i32;

/// A `.label` STATIC's style bits for its `wrap` flag: SS_LEFT wraps, SS_LEFTNOWORDWRAP clips to one row.
fn labelStyle(style: DWORD, wrap: bool) DWORD {
    return (style & ~w32.SS_TYPEMASK) | (if (wrap) w32.SS_LEFT else w32.SS_LEFTNOWORDWRAP);
}
/// The caption USER32 gets for a control of `kind`: the label as every projection shows it, through `mnemonic.toNative`. A class
/// that parses prefixes (STATIC, BUTTON in every style) reads `&` itself, so a marked label goes as the canonical form (USER32
/// underlines the character prism matched) and an unmarked one with every `&` doubled (shown literally); no style flag changes.
/// Kinds that take no label are returned as is. Text without an `&` is the text itself, any length; one over
/// `mnemonic.display_cap` bytes with an `&` is converted whole on the heap (`nativeLabel`), so the control shows what the projection does.
const NativeText = struct {
    s: []const u8,
    owned: ?[]u8 = null,

    fn deinit(self: NativeText) void {
        if (self.owned) |o| std.heap.page_allocator.free(o);
    }
};

fn nativeCaptionKind(kind: prism.WidgetKind) bool {
    return switch (kind) {
        .label, .button, .checkbox, .radio, .group => true,
        else => false,
    };
}

fn nativeText(buf: *[prism.mnemonic.native_cap]u8, kind: prism.WidgetKind, marked: bool, raw: []const u8) NativeText {
    if (!nativeCaptionKind(kind)) return .{ .s = raw };
    return nativeLabel(buf, marked, raw);
}

/// A label for a USER32 class that parses prefixes, whatever its length: the canonical form (`mnemonic.toNative`) in `buf` when the label fits
/// the display cap, else in memory `deinit` frees. No `&` in it: the label itself. Only an allocation failure leaves a long label cut at the cap.
fn nativeLabel(buf: *[prism.mnemonic.native_cap]u8, marked: bool, raw: []const u8) NativeText {
    if (std.mem.findScalar(u8, raw, '&') == null) return .{ .s = raw };
    if (raw.len > prism.mnemonic.display_cap) {
        if (prism.mnemonic.toNativeAlloc(std.heap.page_allocator, raw, marked)) |o| return .{ .s = o, .owned = o } else |_| {}
    }
    return .{ .s = prism.mnemonic.toNative(buf, raw, marked) };
}

/// Re-push a native caption through `nativeText` when the window text no longer matches it (a runtime label change); equal text is left
/// alone, so a sync does not repaint a button every tick.
fn pushCaptionIfChanged(hwnd: HWND, kind: prism.WidgetKind, marked: bool, raw: []const u8) void {
    var nb: [prism.mnemonic.native_cap]u8 = undefined;
    const caption = nativeText(&nb, kind, marked, raw);
    defer caption.deinit();
    var buf: [512]u16 = undefined;
    const w = wide_mod.Wide.init(&buf, caption.s, std.heap.page_allocator) catch return;
    defer w.deinit(std.heap.page_allocator);
    const want = std.mem.span(w.z.ptr);
    // The window's current text, whole (a caption past the stack buffer is read into the heap), so a long label is not re-pushed on every sync.
    const have: usize = @intCast(@max(GetWindowTextLengthW(hwnd), 0));
    if (have == want.len) {
        var cur_buf: [512]u16 = undefined;
        const cur: []u16 = if (have < cur_buf.len) &cur_buf else std.heap.page_allocator.alloc(u16, have + 1) catch return;
        defer if (have >= cur_buf.len) std.heap.page_allocator.free(cur);
        const n: usize = @intCast(GetWindowTextW(hwnd, cur.ptr, @intCast(have + 1)));
        if (n == have and std.mem.eql(u16, cur[0..n], want)) return;
    }
    _ = SetWindowTextW(hwnd, w.z.ptr);
}

// The `.textarea` sync push scratch: a chat-log TextArea is thousands of bytes (LF from the model; converted here), far past
// the 512-unit stack idiom every other text push uses, so this saves an allocation per push; a longer log
// allocates (`wide_mod.Wide`). Module-level is safe — sync runs only on the UI/message-loop thread.
var textarea_wide_buf: [16384]u16 = undefined;

/// Tell a `.textarea` EDIT how much more the model can take (`NativeWidget.text_room`): its current length in UTF-16 units plus twice
/// the room in bytes (a newline is two units for one byte, so that is the most the model could still accept; an edit that still
/// overshoots the byte count is undone in `onEditChange`). Null: unstated, the EDIT keeps its limit.
fn applyTextRoom(hwnd: HWND, room: ?usize) void {
    const r = room orelse return;
    const cur: usize = @intCast(@max(GetWindowTextLengthW(hwnd), 0));
    const want = @min(cur +| 2 *| r, 0x7FFF_FFFE);
    if (@as(usize, @bitCast(SendMessageW(hwnd, w32.EM_GETLIMITTEXT, 0, 0))) != want) _ = SendMessageW(hwnd, w32.EM_SETLIMITTEXT, want, 0);
}
// The LF -> CRLF scratch for the same push (`win32_edit.Crlf`); same one-thread rule.
var textarea_crlf_buf: [32768]u8 = undefined;
const PROGRESS_RANGE: i32 = 1000; // we map value 0.0–1.0 onto 0–1000 for smooth fill
// Our own posted message (§3a item 5): "open the overlay entry marked projected". WM_APP is the base of
// the range reserved for an application's PRIVATE messages, so this can never collide with a control's
// WM_USER+n.
const WM_PRISM_OPEN_OS_MENU: UINT = w32.WM_APP + 1;
/// A press landed inside a popup shell: light-dismiss every OTHER non-activating surface, later (wParam = the shell's HWND, spared).
/// Posted, never run inline: closing a shell below the pressed one re-realizes the later shells, destroying the very island or
/// native child whose message is still being handled.
const WM_PRISM_DISMISS_OTHERS: UINT = w32.WM_APP + 2;

// ── COMBOBOX styles + messages (winuser.h). ──────────────────────────────────────────────────────────
// A combo HWND's height is its selection field PLUS its dropped list (`comboHwndHeight`, win32_combo.zig), on every comctl32
// version: the control keeps its face at the field height and uses the rest as the list extent (a pre-v6 list is drawn
// inside that extent; v6 floats its own list and ignores the surplus). Layout still treats the control as its cell height.
// A pre-v6 list is still a child of the combo's parent, so SetWindowPos raises the combo on drop-down to paint it OVER
// later-created siblings (a GroupBox below it); a v6 floating list needs no raise, and the raise is harmless there.
const HWND_TOP: HWND = null; // (HWND)0 — top of the z-order (HWND is already nullable: ?*anyopaque)
const HWND_BOTTOM: HWND = @ptrFromInt(1); // (HWND)1 — bottom of the z-order

const TRACKBAR_MAX: i32 = 1000; // we map the normalized value 0.0–1.0 onto 0–1000 like the progress bar

// ── SCROLLBAR window class styles + messages (winuser.h). ────────────────────────────────────────
// The "SCROLLBAR" class is the standalone scrollbar (not the WS_HSCROLL/WS_VSCROLL frame bars); SBS_HORZ/SBS_VERT pick
// the axis, and range + page size go through SetScrollInfo/GetScrollInfo.
// Scroll codes carried in WM_HSCROLL/WM_VSCROLL LOWORD(wParam) for a scrollbar control (NOT the
// same as a trackbar, which sends only SB_THUMBPOSITION via WM_HSCROLL):
// SIF_* flags for the SCROLLINFO.fMask field (winuser.h):
// The scrollbar's fixed integer range: we map value∈[0,1] onto 0–SCROLLBAR_MAX and derive
// nPage = round(thumb_ratio * SCROLLBAR_MAX) so the thumb is proportionally sized.
const SCROLLBAR_MAX: i32 = 1000;
// The nMin/nMax we pass: 0 and SCROLLBAR_MAX. The OS sizes the thumb as nPage/(nMax−nMin+1), so
// the effective travel is [0, SCROLLBAR_MAX − nPage]; we adjust nPos to stay in that range.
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
extern "user32" fn GetAncestor(HWND, UINT) callconv(.winapi) HWND;
const cls_scrollbar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SCROLLBAR");

// ── TAB control messages + TCITEMW (commctrl.h). ─────────────────────────────────────────────────────
// TCN_* notifications arrive via WM_NOTIFY (NMHDR.code). They're defined as a high unsigned base:
// TCN_FIRST = (0U - 550) = 0xFFFFFDDA, and TCN_SELCHANGE = TCN_FIRST - 1 = 0xFFFFFDD9 (commctrl.h).
// NMHDR — the header every WM_NOTIFY's lParam points at (commctrl.h): the sending control + its id + the
// notification code. We read `code` to recognise TCN_SELCHANGE and `idFrom` to find which control sent it.
const NMHDR = extern struct {
    hwndFrom: HWND,
    idFrom: UINT_PTR,
    code: UINT,
};
// SYSTEMTIME (minwinbase.h) and NMSELCHANGE (commctrl.h): the date a SysMonthCal32 is told to select and the one it reports (a single-select
// control has start = end).
const SYSTEMTIME = extern struct { wYear: u16 = 0, wMonth: u16 = 0, wDayOfWeek: u16 = 0, wDay: u16 = 0, wHour: u16 = 0, wMinute: u16 = 0, wSecond: u16 = 0, wMilliseconds: u16 = 0 };
const NMSELCHANGE = extern struct { hdr: NMHDR, stSelStart: SYSTEMTIME, stSelEnd: SYSTEMTIME };
// NMDATETIMECHANGE (commctrl.h): what a SysDateTimePick32 reports when the user changes it (`dwFlags` GDT_VALID with `st`, or GDT_NONE).
const NMDATETIMECHANGE = extern struct { hdr: NMHDR, dwFlags: DWORD, st: SYSTEMTIME };
// TCITEMW — the tab item descriptor (commctrl.h). Only TCIF_TEXT/pszText is set, but the layout must be exact so
// TCM_INSERTITEMW reads the right offsets. Verified on real Windows: see the "TCITEMW: real TCM_INSERTITEMW…" test below.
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
const STATUS_MAX_PARTS = 8; // we cap a bar's panes (a status bar rarely has more); extra panes are dropped

// ── TREEVIEW (SysTreeView32) styles, messages + structs (commctrl.h). ────────────────────────────────
// The TVI_* sentinels are `(HTREEITEM)(ULONG_PTR)-0xNNNN`: negative offsets that SIGN-EXTEND to the high pointer range
// (x64: 0xFFFFFFFFFFFF_0000/_0002). Truncating to 0xFFFF0000 makes COMCTL32 dereference the root sentinel and segfault.
const TVI_ROOT: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(@as(isize, -0x10000)))); // insert at the tree root
const TVI_LAST: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(@as(isize, -0x0FFFE)))); // append after the parent's last child
const HTREEITEM = ?*anyopaque;
// TVITEMW — a tree item (commctrl.h tagTVITEMW). TVIF_TEXT|TVIF_CHILDREN are set, but the layout must be exact so the OS
// reads the right offsets. Verified on real Windows: see the "TVITEMW/TVINSERTSTRUCTW + TVN_SELCHANGEDW…" test below.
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
/// `TVM_GETITEMRECT`'s buffer: the HTREEITEM goes in on the way in, the RECT comes back out over it.
const TreeItemRectBuf = extern union { item: HTREEITEM, rect: RECT };

// TVINSERTSTRUCTW — where + what to insert (commctrl.h). `item` is a union of {TVITEMEXW, TVITEMW} sized by the larger TVITEMEXW (TVITEMW + `iIntegral`);
// we embed a TVITEMW, pad with `iIntegral`, and only write the TVITEMW prefix. The `_WIN32_IE >= 0x0600` tail fields (`uStateEx`, `hwnd`, `iExpandedImage`)
// are safe to omit: TVITEMEXW has no `cbSize` and the OS never reads a field whose mask bit is unset. Verified by a real TVM_INSERTITEMW round trip.
const TVINSERTSTRUCTW = extern struct {
    hParent: HTREEITEM = null,
    hInsertAfter: HTREEITEM = null,
    item: TVITEMW = .{},
    iIntegral: i32 = 0, // the TVITEMEXW union-tail field (keeps the struct the header's size)
};
const TREE_MAX_DEPTH = 32; // the parent HTREEITEM stack depth for rebuilding the forest (deep enough)

// ── LISTVIEW (SysListView32, report mode) styles, messages + structs (commctrl.h). ───────────────────
const LV_COL_PX_PER_UNIT: i32 = 8; // a column's neutral cell-width → device px at the REFERENCE dpi; scale with `scaleRefPx`
// LVCOLUMNW — a column descriptor (commctrl.h). FMT|WIDTH|TEXT|SUBITEM are set; the three Vista+ tail fields
// (cxMin/cxDefault/cxIdeal) are undeclared, safe for TVINSERTSTRUCTW's mask-gated reason (no `cbSize`).
// Verified on real Windows: see the "LVCOLUMNW/LVITEMW…" test below.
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
// LVITEMW — a row/subitem (commctrl.h). iItem/iSubItem + (TEXT) pszText are set; the `_WIN32_WINNT >= 0x0501` tail (iGroupId/cColumns/puColumns)
// matches the XP-era size and the Vista+ `piColFmt` is undeclared for LVCOLUMNW's mask-gated reason. Verified on real Windows (insert, count, and a
// selection round-trip through the real LVN_ITEMCHANGED payload): see the "LVCOLUMNW/LVITEMW + LVM_GETHEADER hwndFrom forwarding…" test below.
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

// ── NM_CUSTOMDRAW: colour-only item styling for the tree and the list view (commctrl.h) ───────────────

// The parent handles NM_CUSTOMDRAW, a staged draw protocol steered by the returned CDRF_* flags: at the item-prepaint stage it may write the item's
// COLORREFs in the NM{TV,LV}CUSTOMDRAW payload and return CDRF_NEWFONT, and the control does all the drawing (the documented way to give a row its
// own colours). It never draws into the HDC and never returns CDRF_SKIPDEFAULT (rendering-projections.md, "the allowed line").
// NM_CUSTOMDRAW = NM_FIRST - 12 = 0xFFFFFFF4 (commctrl.h). CDRF_NOTIFYSUBITEMDRAW shares CDRF_NOTIFYITEMDRAW's bit (0x20): "flags are the
// same, we can distinguish by context"; returned from a LISTVIEW item-prepaint it also asks for per-column callbacks.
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
// NM{TV,LV}CUSTOMDRAW — the tree/list payloads. Both place `clrText` right after the NMCUSTOMDRAW base and `clrTextBk` 4 bytes later, so one
// struct covers writing both color fields for BOTH controls. The real structs have more trailing fields; we never read past clrTextBk, so
// overlaying the shorter view on a larger live buffer is ABI-safe (only its first two color words are written).
const NMTVLVCUSTOMDRAW = extern struct {
    nmcd: NMCUSTOMDRAW,
    clrText: DWORD, // COLORREF for the item's foreground text (write at CDDS_ITEMPREPAINT)
    clrTextBk: DWORD, // COLORREF for the item's background
};
comptime {
    // ABI guard: clrText must sit right after the 80-byte NMCUSTOMDRAW base and clrTextBk 4 bytes later (commctrl.h NMTVCUSTOMDRAW and
    // NMLVCUSTOMDRAW). Checked at cross-compile time; the "NMTVLVCUSTOMDRAW: clrText/clrTextBk…" test validates it on real Windows.
    std.debug.assert(@sizeOf(NMCUSTOMDRAW) == 80);
    std.debug.assert(@offsetOf(NMTVLVCUSTOMDRAW, "clrText") == 80);
    std.debug.assert(@offsetOf(NMTVLVCUSTOMDRAW, "clrTextBk") == 84);
}
// NMLVCUSTOMDRAW — the LISTVIEW custom-draw payload (commctrl.h): the NMTVLVCUSTOMDRAW prefix (clrText@80, clrTextBk@84) plus `iSubItem` (0-based
// column) at 88, read at CDDS_SUBITEMPREPAINT to theme each column; nothing past it is read. Offsets are header-checked and the prefix and stage
// sequence are runtime-tested, but no multi-column CDDS_SUBITEMPREPAINT is driven, so `iSubItem`'s offset is not runtime-verified.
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

// ── owner-draw bridge (DIB blit of a composite's cell render) — GDI structs/consts (wingdi.h). ──────
const BITMAPINFOHEADER = extern struct {
    biSize: DWORD = @sizeOf(BITMAPINFOHEADER),
    biWidth: i32 = 0,
    biHeight: i32 = 0, // NEGATIVE ⇒ top-down (our row 0 = top), matching cell row 0
    biPlanes: u16 = 1,
    biBitCount: u16 = 32, // 32bpp; each pixel is the framebuffer's 0x00RRGGBB = BI_RGB BGRX in memory
    biCompression: DWORD = w32.BI_RGB,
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
    rgbReserved: [32]u8 = @splat(0),
};
extern "gdi32" fn CreateSolidBrush(DWORD) callconv(.winapi) HBRUSH;
extern "gdi32" fn DeleteObject(HGDIOBJ) callconv(.winapi) BOOL;

// The colour hooks' GDI calls (wingdi.h): `WM_CTLCOLOR*` sets the text colour and the background of the DC it is handed.
extern "gdi32" fn SetTextColor(HDC, DWORD) callconv(.winapi) DWORD; // sets the text fg; returns prev
extern "gdi32" fn SetBkColor(HDC, DWORD) callconv(.winapi) DWORD; // sets the text bg; returns prev
extern "gdi32" fn SetBkMode(HDC, i32) callconv(.winapi) i32; // TRANSPARENT(1)/OPAQUE(2); returns prev
extern "gdi32" fn DrawFocusRect(HDC, *const RECT) callconv(.winapi) BOOL; // XOR-draws the focus dotted rect (an island's own focus cue)

// ── common-control registration (comctl32) ───────────────────────────────────────────────────────

// The tab/trackbar/status/tree/list classes live in comctl32.dll; `InitCommonControlsEx` registers the requested class
// groups (ICC_*, commctrl.h) once in `Window.open`, before any is created. Verified on real Windows: see the
// "ICC_* + common-control classes…" test below.
const INITCOMMONCONTROLSEX = extern struct { dwSize: DWORD = @sizeOf(INITCOMMONCONTROLSEX), dwICC: DWORD = 0 };
extern "comctl32" fn InitCommonControlsEx(*const INITCOMMONCONTROLSEX) callconv(.winapi) BOOL;
var common_controls_inited = false;
/// Register the common-control classes we map to (idempotent). Best-effort — a failure leaves the classes
/// to whatever the OS auto-loaded (the legacy v5 behaviour), so the call never blocks window creation.
fn ensureCommonControls() void {
    if (common_controls_inited) return;
    const icc = INITCOMMONCONTROLSEX{ .dwICC = w32.ICC_LISTVIEW_CLASSES | w32.ICC_TREEVIEW_CLASSES | w32.ICC_BAR_CLASSES | w32.ICC_TAB_CLASSES | w32.ICC_UPDOWN_CLASS | w32.ICC_COOL_CLASSES | w32.ICC_DATE_CLASSES };
    _ = InitCommonControlsEx(&icc);
    common_controls_inited = true;
}
const cls_ownerdraw: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("PrismOwnerDraw");
const cls_scrollhost: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("PrismScrollHost");
const cls_sash: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("PrismSash");
var sash_class_registered = false;
var ownerdraw_class_registered = false;
var scrollhost_class_registered = false;
const cls_treeview: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysTreeView32"); // WC_TREEVIEW
const cls_listview: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysListView32"); // WC_LISTVIEW

// ── UPDOWN (msctls_updown32) messages + notifications (commctrl.h). ─────────────────────────────────

// The spinner pairs with a "buddy" EDIT (UDM_SETBUDDY); UDN_DELTAPOS fires via WM_NOTIFY BEFORE a ± click changes the value, so we can drive the
// prism model first. UDM_* are runtime-verified on a real pair ("NMUPDOWN/UDM_*…" test below); UDN_DELTAPOS/NMUPDOWN are header-checked only,
// since a real click needs a synthesized WM_LBUTTONDOWN/UP at the arrow hit-rect.
// UDN_FIRST = (0U - 721) = 0xFFFFFD2F (commctrl.h); UDN_DELTAPOS = UDN_FIRST - 1 = 0xFFFFFD2E.
// Fires as WM_NOTIFY BEFORE the position changes; lParam → NMUPDOWN lets us drive the prism value.
// NMUPDOWN — the WM_NOTIFY payload for UDN_DELTAPOS (commctrl.h _NM_UPDOWN):
//   hdr: NMHDR (hwndFrom + idFrom + code), iPos: current position, iDelta: signed delta (+1 or -1).
// Header-checked (hdr, iPos, iDelta); not runtime-fired (see the UPDOWN note above).
const NMUPDOWN = extern struct {
    hdr: NMHDR, // standard NMHDR prefix (hwndFrom, idFrom, code)
    iPos: i32, // current position before the change
    iDelta: i32, // the signed delta (positive = up/increment, negative = down/decrement)
};
const cls_updown: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_updown32"); // UPDOWN_CLASS

// ── TOOLBAR (ToolbarWindow32) styles, messages + TBBUTTON struct (commctrl.h). ─────────────────────

// Buttons are added in bulk via TB_ADDBUTTONSW; TB_BUTTONSTRUCTSIZE MUST be sent first (it tells comctl32 the TBBUTTON size).
// We MoveWindow to the prism-arranged rect instead of TB_AUTOSIZE. Constants and layout are header-checked, and a real
// toolbar add/read-back is verified by the "TBBUTTON + TB_BUTTONSTRUCTSIZE…" test below.
// TB_* are WM_USER + n (commctrl.h). TB_BUTTONSTRUCTSIZE is `WM_USER+30`; `WM_USER+52` is not that message, and sending it
// leaves comctl32 on a default size assumption that corrupts or drops every button added after it. Runtime-confirmed by
// the "TBBUTTON: real toolbar add/read-back" test below.
// TBSTYLE_* window styles for the ToolbarWindow32 (commctrl.h):
// TBBUTTON — the per-button descriptor sent to TB_ADDBUTTONSW (commctrl.h tagTBBUTTON). Layout header-checked and verified by
// a real TB_ADDBUTTONSW/TB_GETBUTTON round trip. On x64 it is 32 bytes (iBitmap:4 idCommand:4 state:1 style:1 reserved[6]
// dwData:8 iString:8); on x86 it is 20 (reserved is [2]). The cross-build targets x86_64-windows-gnu.
const TBBUTTON = extern struct {
    iBitmap: i32 = 0, // bitmap index (I_IMAGENONE = -2 for text-only; 0 also works with no imagelist)
    idCommand: i32, // the WM_COMMAND id fired when the button is clicked
    fsState: u8 = w32.TBSTATE_ENABLED, // button state (TBSTATE_ENABLED = clickable)
    fsStyle: u8 = w32.BTNS_BUTTON, // button style (BTNS_BUTTON = push)
    bReserved: [6]u8 = @splat(0), // alignment padding — 6 bytes on x64 to align dwData to 8
    dwData: usize = 0, // app-defined data (unused here)
    iString: isize = -1, // string index / pointer (-1 = no text label via imagelist strings)
};
// The toolbar window class (WC_TOOLBAR, commctrl.h):
const cls_toolbar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("ToolbarWindow32"); // WC_TOOLBAR
// Cap on toolbar buttons we realize natively (buttons beyond this are dropped): the control's own cap, so the model and the native bar agree.
const MAX_TB_REALIZE_BUTTONS = prism.MAX_TB_BUTTONS;

// ── REBAR (ReBarWindow32) styles, messages + REBARBANDINFOW struct (commctrl.h). ─────────────────
// A rebar hosts toolbar "bands" (one child HWND each) in a resizable, draggable layout. Constants and layout are
// header-checked; a real rebar accepts RB_INSERTBAND_W and reports the band (see "REBARBANDINFOW + RB_INSERTBAND_W…" below).
// RB_INSERTBAND: wParam = index (0xFFFF = append), lParam = *REBARBANDINFOW. The W form is `WM_USER+10`; `WM_USER+1` is
// RB_INSERTBANDA, which would read our UTF-16 `lpText` as ANSI and render every caption as one character. Runtime-confirmed
// by the "REBARBANDINFOW: real rebar band insert" test below.
// REBARBANDINFOW — one band descriptor (commctrl.h), declared through `cxHeader` (_WIN32_IE >= 0x0400). The Vista+ tail
// (`rcChevronLocation`, `uChevronState`) is undeclared: this struct carries `cbSize`, so a smaller older-shaped struct is a
// legal "V3-sized" one, unlike the mask-gated TVINSERTSTRUCTW/LVCOLUMNW/LVITEMW. Round-tripped on real Windows.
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
// The rebar window class (REBARCLASSNAMEW, commctrl.h):
const cls_rebar: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("ReBarWindow32"); // REBARCLASSNAME

// The owner-draw rasterization font + palette: the library's built-in 8×8 cell font + the dim VGA palette
// (`framebuffer.font8x8` / `default_palette`). A future backend can supply a fuller font; this is enough to
// draw a composite's box-drawing chrome + ascii text legibly. Cell size 8×8 ⇒ the px→cell grid divides by 8.
const od_font_base = prism.framebuffer.font8x8;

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

/// The owner-draw island font for `dpi`. The built-in 8x8 is a REFERENCE-DPI asset: at 225% an island
/// rendered 1:1 is a third the size of every OS-drawn control beside it. There is no higher-resolution
/// font to switch to, so the cell is replicated by an integer factor (`BitmapFont.scaled`) — the one
/// place in this backend where DPI is handled by magnification rather than by real re-rendering, and
/// it is honest about that: integer-only, so glyph edges stay crisp instead of resampled to mush.
///
/// The factor is the scale ROUNDED DOWN to an integer (96-143 -> 1x, 144-239 -> 2x, 240+ -> 3x): an
/// island slightly smaller than nominal reads as a dense panel, while one rounded UP overflows the slot
/// the host layout reserved for it.
fn odFontFor(dpi: u16) prism.framebuffer.BitmapFont {
    const k: u8 = @intCast(@max(1, @min(@as(u32, dpi) / prism.PixelMetrics.reference_dpi, 8)));
    return od_font_base.scaled(k);
}
/// A test's stand-in for what the OS reports (`Window.readHostColors`): null reads the real OS.
var test_host_colors: ?prism.SystemColors = null;
const OD_MAX_PX = 4096 * 4096; // a sanity cap on a single owner-draw child's pixel buffer (16 MP)

// ── MENU (HMENU) — bar/popup builders + attach (winuser.h). ──────────────────────────────────────────
const MENU_ID_BASE: u16 = 0x8000; // menu command ids live at 0x8000+ — ABOVE the child-control id range
//   (child ids = widget index + 1, ≤ MAX_WIDGETS = 512), so menu + widget command ids never collide.
const MAX_MENU_COMMANDS = 256; // the menu-id table size (command leaves we can route); excess leaves drop

const SYNC_TIMER_ID: UINT_PTR = 1; // our reactive-sync tick (Window.startSync installs it)
const SYNC_TIMER_MS: UINT = 50; // ~20 Hz: cheap, and sync only touches controls flagged dirty
const MAX_WIDGETS = 512; // every tab page is realized up front (the show/hide cache), so a dense multi-page window (win32_gallery: 13 pages) needs room; ids stay far below MENU_ID_BASE

/// Pack two i16 range endpoints into the LPARAM TBM_SETRANGE expects (MAKELONG(min, max)).
fn makeLong(low: i32, high: i32) LPARAM {
    const lo: u32 = @as(u16, @bitCast(@as(i16, @intCast(low))));
    const hi: u32 = @as(u16, @bitCast(@as(i16, @intCast(high))));
    return @as(LPARAM, @intCast(lo | (hi << 16)));
}

// A realized widget: the control it came from, its child HWND, and its kind (for resize + WM_COMMAND). `owner_draw` marks a composite painted via the
// DIB-blit fallback (no native widget): `kind` is a `.label` placeholder, it reflows by MoveWindow + InvalidateRect, routes no WM_COMMAND, and `od_data` is its
// heap `OwnerDrawData` (freed on teardown). For `.numericupdown`, `hwnd` is the buddy EDIT and `buddy_hwnd` the updown spinner (positioned by UDM_SETBUDDY).
const WidgetEntry = struct {
    /// Show or hide the entry's windows: its own HWND AND its companion. A NumericUpDown's spinner is a sibling of the buddy EDIT, not
    /// its child, so hiding the EDIT alone leaves the spinner floating over whichever page is showing.
    fn showWindows(self: WidgetEntry, cmd: i32) void {
        _ = ShowWindow(self.hwnd, cmd);
        if (self.buddy_hwnd) |b| _ = ShowWindow(b, cmd);
    }

    /// Who destroys the entry's HWND, and what heap hangs off it. `destroyEntry` and `deinit` read this and nothing else.
    const Role = union(enum) {
        /// The entry created `hwnd` (and its `buddy_hwnd`) and destroys it.
        owns_hwnd,
        /// `hwnd` is a descendant of an entry destroyed earlier in the table (a rebar's or a scroll host's child): already dead.
        parent_reaps,
        /// A ToolBar button: `hwnd` is the bar's, owned by the bar entry at this index.
        shares_hwnd_with: usize,
        /// A SplitView's divider window and its heap data. The data outlives the window's `DestroyWindow` (WM_CAPTURECHANGED reads it
        /// while the window dies); the window itself is reaped by its host when `scroll_child`/`rebar_child`.
        sash: *SashData,
    };

    /// Free the heap this entry owns (owner-draw, scroll-host, LISTBOX-hook and sash data), once, after its window is gone.
    /// `destroyEntry` and `Window.deinit` both call it, so no teardown path frees a different subset.
    fn freeHeap(self: WidgetEntry, gpa: std.mem.Allocator) void {
        if (self.od_data) |d| {
            if (d.uia) |i| i.drop(); // disconnects first when the window's own WM_DESTROY did not
            gpa.destroy(d);
        }
        if (self.sh_data) |d| gpa.destroy(d);
        if (self.lb_hook) |h| gpa.destroy(h);
        switch (self.role) {
            .sash => |d| gpa.destroy(d),
            .owns_hwnd, .parent_reaps, .shares_hwnd_with => {},
        }
    }

    fn isSash(self: WidgetEntry) bool {
        return self.role == .sash;
    }

    control: *prism.Control,
    hwnd: HWND,
    kind: prism.WidgetKind,
    role: Role = .owns_hwnd,
    owner_draw: bool = false,
    od_data: ?*OwnerDrawData = null,
    buddy_hwnd: HWND = null, // companion HWND for multi-HWND controls (.numericupdown updown spinner)
    /// The control realized without its visual style (`SetWindowTheme(hwnd, "", "")`, `win32_theme.wantsClassic`): a check box, radio button or
    /// group box under a colour hook, whose text the visual style would ink whatever the hook says.
    classic: bool = false,
    /// Tab-page index for the per-page HWND show/hide cache. −1 = not a tab-page widget;
    /// ≥ 0 = the page index this widget belongs to (set by `realizeTabPages`; the owning TabControl is `tab_owner`). On tab switch,
    /// `onTabSelChange` hides that TabControl's entries whose `tab_page` differs from the new index and shows those
    /// that match — no destroy+recreate churn.
    tab_page: i16 = -1,
    /// The widget-list index of the TabControl whose page `tab_page` is (so two TabControls, or a nested one, never touch each
    /// other's pages). null when `tab_page` is -1.
    tab_owner: ?usize = null,
    /// True when this widget entry's HWND is a child of a rebar container HWND (not the top-level window).
    /// Rebar child toolbars are positioned by the rebar itself (band geometry); `relayout` skips their
    /// MoveWindow call to avoid clobbering the rebar's internal band layout. (Who destroys it is `role`.)
    rebar_child: bool = false,
    /// For a `.table` (SysListView32): the HWND of its embedded SysHeader32 column-header band (fetched via LVM_GETHEADER at realize), which
    /// is the source of a right-click on the column headers. `null` for every other kind.
    header_hwnd: HWND = null,
    /// Heap `ScrollHostData` for a `.scrollviewer` entry's GWLP_USERDATA (freed by `freeHeap`, mirroring
    /// `od_data`). `null` for every other kind.
    sh_data: ?*ScrollHostData = null,
    /// A SplitView's divider (`role == .sash`): this entry's HWND is the `PrismSash` strip window, NOT the control's own (`control`
    /// is the SplitView, whose `rect` is the whole split; the window lives at `Sash.rect`). `kind` is a `.label` placeholder; it
    /// routes no WM_COMMAND and has no sync push. `sash_applied` is the strip the window was last put at, so `sync` relays out
    /// when the model's ratio moved it.
    sash_applied: prism.Rect = .{},
    /// True when this widget entry's HWND is a child of a `.scrollviewer` scroll host (not the top-level
    /// window) — the ScrollViewer analog of `rebar_child`. Its OWN scroll-host entry destroys first (a
    /// lower `n_widgets` index, cascade-destroying every child HWND), so `destroyEntry` skips a SECOND
    /// `DestroyWindow` on these (already-dead) handles (`role` says so) and only frees their own heap data.
    scroll_child: bool = false,
    /// For a `.listbox` / `.combo`: what the native rows were last filled from (`win32_list.Seen`); `sync` refills when the model's
    /// `items_gen`/slice moved on.
    items_seen: list_plan.Seen = .{},
    /// For a `.listbox`: the native selection last pushed (`LB_SETCURSEL` index, null none); `sync` reveals the row only when it moves. For a
    /// `.tree` / `.table`: the row last selected natively (our push, or the user's pick as its notification arrives), so `sync` pushes the
    /// model cursor only when it differs from the native one: an app-moved cursor, including one its change handler vetoed (01M8SF097).
    sel_pushed: ?usize = null,
    /// For a `.listbox`: the heap `ListHook` of its PgUp/PgDn subclass (freed on teardown).
    lb_hook: ?*ListHook = null,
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
const cls_monthcal: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysMonthCal32"); // MONTHCAL_CLASS
const cls_datetime: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysDateTimePick32"); // DATETIMEPICK_CLASS
const cls_tab: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("SysTabControl32"); // WC_TABCONTROL
const cls_status: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_statusbar32"); // STATUSCLASSNAME

// Pixel layout metrics. Native widgets are placed in pixels, so the layout pass runs a pixel `LayoutContext` whose `textWidth` is REAL
// per-font GDI measurement (GetTextExtentPoint32W against the window's own message font, `primeMeasureFont`) and whose `line_height` is the font's tmHeight. Each window carries its
// own `WinMeasureCtx` (primed per `present`, in `Window.measure_ctx`) through `LayoutContext.textWidthFn`'s opaque context (`core/layout.zig`): no globals.
const FALLBACK_CHAR_W: u16 = 8; // used only before `present` primes the GDI font (e.g. a stray measure)
const FALLBACK_CHAR_H: u16 = 20;

pub const LOGFONTW = extern struct {
    lfHeight: i32,
    lfWidth: i32,
    lfEscapement: i32,
    lfOrientation: i32,
    lfWeight: i32,
    lfItalic: u8,
    lfUnderline: u8,
    lfStrikeOut: u8,
    lfCharSet: u8,
    lfOutPrecision: u8,
    lfClipPrecision: u8,
    lfQuality: u8,
    lfPitchAndFamily: u8,
    lfFaceName: [32]u16,
};
extern "gdi32" fn GetObjectW(HGDIOBJ, c_int, ?*anyopaque) callconv(.winapi) c_int;
const NONCLIENTMETRICSW = extern struct {
    cbSize: UINT,
    iBorderWidth: i32,
    iScrollWidth: i32,
    iScrollHeight: i32,
    iCaptionWidth: i32,
    iCaptionHeight: i32,
    lfCaptionFont: LOGFONTW,
    iSmCaptionWidth: i32,
    iSmCaptionHeight: i32,
    lfSmCaptionFont: LOGFONTW,
    iMenuWidth: i32,
    iMenuHeight: i32,
    lfMenuFont: LOGFONTW,
    lfStatusFont: LOGFONTW,
    lfMessageFont: LOGFONTW,
    iPaddedBorderWidth: i32,
};
extern "gdi32" fn CreateFontIndirectW(*const LOGFONTW) callconv(.winapi) HFONT;

/// Per-window GDI font metrics. Stored in `Window.measure_ctx` and passed as `text_ctx` in the pixel
/// `LayoutContext` so each window carries independent metrics (no module-level globals between windows).
pub const WinMeasureCtx = struct {
    font: HFONT = null,
    line_h: u16 = FALLBACK_CHAR_H,
    char_w: u16 = FALLBACK_CHAR_W,
    /// Copied into `LayoutContext.generation`; bumped whenever this struct is re-primed in place (`Window.reprimeMeasure`).
    generation: u32 = 0,
    /// True when `font` is a per-window font made by `primeMeasureFont` (the system message font at the window's DPI): the
    /// `Window` owns it and must `DeleteObject` it (`releaseMeasureFont`). False for the stock fallback, which the system owns.
    owns_font: bool = false,
};

/// Delete a primed font if (and only if) it is ours. Call it only once nothing still holds the handle (children re-sent a new
/// font, or destroyed).
fn releaseMeasureFont(mc: *WinMeasureCtx) void {
    if (mc.owns_font) {
        if (mc.font) |f| _ = DeleteObject(f);
    }
    mc.font = null;
    mc.owns_font = false;
}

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
    // GetTextExtentPoint32W measures one line and would count a newline as a glyph: the widest line.
    var widest: u16 = 0;
    var lines = std.mem.splitScalar(u8, s, '\n');
    while (lines.next()) |raw| {
        const ln = std.mem.trimEnd(u8, raw, "\r");
        if (ln.len == 0) continue;
        var stack: [512]u16 = undefined;
        const w = wide_mod.Wide.init(&stack, ln, std.heap.page_allocator) catch return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
        defer w.deinit(std.heap.page_allocator);
        var sz: SIZE = undefined;
        if (GetTextExtentPoint32W(dc, w.z.ptr, @intCast(w.z.len), &sz) == 0) return prism.unicode.displayWidth(s) *| FALLBACK_CHAR_W;
        widest = @max(widest, std.math.lossyCast(u16, sz.cx));
    }
    return widest;
}

// The win32 projection is the native/pixel projection, so its `LayoutContext` carries `PixelMetrics`: each control's `measure` sizes its OWN
// slot via `ctx.nativeControlH`/`nativeIndicatorH` (bevel stroke + padding on top of the font line height), defaulting to the Win9x/USER32
// literals (bevel_width=2, control_pad=4, checkbox_box_px=13, …). `line_height = mc.line_h` stays bare: a flat pad would double-count every bevel control.
/// The reference (96-dpi) metric set: the single source each window scales into `Window.pixel_metrics` for its own DPI, and what the
/// host-unit tests pin against. Never used for layout directly.
const win32_pixel_metrics: prism.PixelMetrics = .{};

// ── DPI (Per-Monitor V2) ────────────────────────────────────────────────────────────────────────────
// Resolved at RUNTIME via GetProcAddress, never as link-time imports: these arrived in Windows 10 1607, and a static import
// of a missing symbol fails the whole module LOAD on older systems. Absent => every call site takes the 96-dpi path.
const DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: DpiAwarenessContext = @ptrFromInt(@as(usize, @bitCast(@as(isize, -4))));

extern "kernel32" fn GetProcAddress(HINSTANCE, [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn LoadLibraryA([*:0]const u8) callconv(.winapi) HINSTANCE;

const GetDpiForWindowFn = *const fn (HWND) callconv(.winapi) UINT;
const SystemParametersInfoForDpiFn = *const fn (UINT, UINT, ?*anyopaque, UINT, UINT) callconv(.winapi) BOOL;
const DpiAwarenessContext = *anyopaque;
const SetThreadDpiAwarenessContextFn = *const fn (?DpiAwarenessContext) callconv(.winapi) ?DpiAwarenessContext;

var dpi_api_resolved = false;
var pGetDpiForWindow: ?GetDpiForWindowFn = null;
var pSystemParametersInfoForDpi: ?SystemParametersInfoForDpiFn = null;
var pSetThreadDpiAwarenessContext: ?SetThreadDpiAwarenessContextFn = null;
const GetSystemMetricsForDpiFn = *const fn (i32, UINT) callconv(.winapi) i32;
var pGetSystemMetricsForDpi: ?GetSystemMetricsForDpiFn = null;

fn resolveDpiApi() void {
    if (dpi_api_resolved) return;
    dpi_api_resolved = true;
    const u32dll = LoadLibraryA("user32.dll");
    if (u32dll == null) return;
    if (GetProcAddress(u32dll, "GetDpiForWindow")) |p| pGetDpiForWindow = @ptrCast(p);
    if (GetProcAddress(u32dll, "SystemParametersInfoForDpi")) |p| pSystemParametersInfoForDpi = @ptrCast(p);
    if (GetProcAddress(u32dll, "SetThreadDpiAwarenessContext")) |p| pSetThreadDpiAwarenessContext = @ptrCast(p);
    if (GetProcAddress(u32dll, "GetSystemMetricsForDpi")) |p| pGetSystemMetricsForDpi = @ptrCast(p);
}

/// One edge of a 3D border at `dpi` (`SM_CXEDGE` / `SM_CYEDGE`, device px): what a native separator measures, re-read with the DPI. Null when the OS cannot
/// say (before Windows 10 1607), which leaves `Separator` measuring its own rule.
fn edgeThickness(metric: i32, dpi: u32) ?u16 {
    resolveDpiApi();
    const f = pGetSystemMetricsForDpi orelse return null;
    const v = f(metric, dpi);
    return if (v > 0 and v < 64) @intCast(v) else null;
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

/// The system message font (the font every native dialog and control of the OS uses) at `dpi`, as a new HFONT the caller owns. Null
/// when the OS will not say or the font cannot be created.
///
/// `SystemParametersInfoForDpi` (Windows 10 1607, the same release as PMv2) returns `lfMessageFont` already scaled to `dpi`
/// (`lfHeight` -27 at 216 dpi, -12 at 96). Older systems have no per-window DPI either, so plain `SystemParametersInfoW` is
/// right there.
fn createMessageFont(dpi: u16) HFONT {
    resolveDpiApi();
    var ncm = std.mem.zeroes(NONCLIENTMETRICSW);
    ncm.cbSize = @sizeOf(NONCLIENTMETRICSW);
    const ok = if (pSystemParametersInfoForDpi) |f|
        f(w32.SPI_GETNONCLIENTMETRICS, ncm.cbSize, &ncm, 0, dpi)
    else
        SystemParametersInfoW(w32.SPI_GETNONCLIENTMETRICS, ncm.cbSize, &ncm, 0);
    if (ok == 0) return null;
    return CreateFontIndirectW(&ncm.lfMessageFont);
}

/// Prime this window's GDI text metrics from a per-window font: the system message font at the window's DPI (`createMessageFont`),
/// owned by the window (`owns_font`; free with `releaseMeasureFont`), falling back to the stock DEFAULT_GUI_FONT when it cannot be made.
///
/// The stock font is NOT enough on a high-DPI display. Its LOGFONT is a fixed 96-dpi `lfHeight` (-11, measured through a PMv2
/// window's DC at 216 dpi: `tmHeight` 13 px, the same as at 96), and a DC realizes `lfHeight` in device pixels: DPI awareness
/// scales nothing about a font handle. Every child given it renders at 96-dpi size, a 13 px line in a 216-dpi client (the
/// "really small" text, 01M9RQX5D). Scaling the stock `lfHeight` by hand would work too, but the OS already publishes the
/// right font per DPI, which also follows the user's message-font and text-size settings.
///
/// Measurement (`WinMeasureCtx`) and every child (`WM_SETFONT` in `realize`, the listbox, the DPI re-prime) use this ONE handle, so
/// layout is measured with the font that draws.
fn primeMeasureFont(hwnd: HWND) WinMeasureCtx {
    var mc = WinMeasureCtx{};
    if (createMessageFont(dpiForWindow(hwnd))) |f| {
        mc.font = f;
        mc.owns_font = true;
    } else mc.font = @ptrCast(GetStockObject(w32.DEFAULT_GUI_FONT));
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

// The pixel layout context is built per-`present` from the window's own `WinMeasureCtx`. `Grid.Track.fixed` is an ABSTRACT
// (cell) unit scaled to pixels by `unit_w`/`unit_h` = the font's average char width and line height; a unit of 1 would make
// a 12-cell label column 12 device pixels and clip cell-authored trees.
/// The height to hand CreateWindowExW / MoveWindow for a `.combo` HWND whose layout cell is `layout_h` tall: field + dropped
/// list (see win32_combo.zig). Queried from the control itself (its own font/DPI), so call it after WM_SETFONT and item population.
fn comboHwndHeight(hwnd: HWND, layout_h: u32, dpi: u16) i32 {
    const field = combo_plan.fieldOrFallback(SendMessageW(hwnd, w32.CB_GETITEMHEIGHT, @bitCast(@as(isize, -1)), 0), layout_h);
    const item_raw = SendMessageW(hwnd, w32.CB_GETITEMHEIGHT, 0, 0);
    const item: u32 = if (item_raw > 0) @intCast(item_raw) else field;
    const count_raw = SendMessageW(hwnd, w32.CB_GETCOUNT, 0, 0);
    const count: usize = if (count_raw > 0) @intCast(count_raw) else 0;
    // The selection field's own frame is not in CB_GETITEMHEIGHT(-1); the cell height always covers it, so take the larger.
    const face = @max(field, layout_h);
    return @intCast(combo_plan.windowHeight(face, item, count, @intCast(scaleRefPx(2, dpi))));
}

fn layoutPx(mc: *const WinMeasureCtx, pm: *const prism.PixelMetrics) prism.LayoutContext {
    return .{
        .textWidthFn = gdiTextWidth,
        .text_ctx = mc,
        .line_height = mc.line_h,
        .unit_w = mc.char_w,
        .unit_h = mc.line_h,
        .pixel = pm, // native projection → per-control bevel/pad chrome in measure, SCALED to this window's DPI
        .sash_px = sash_plan.sashPx(pm.bevel_width), // a SplitView divider is a grab strip window, wider than a one-cell bar
        .statusbar_is_chrome = true, // CCS_BOTTOM status bars dock OUTSIDE the laid-out area: the in-tree slot collapses and layoutTree() shrinks the client rect by the LIVE bar height
        .generation = mc.generation, // a re-primed font/DPI in place is a new generation, so the measure memo refreshes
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
        .fMask = w32.SIF_RANGE_PAGE_POS,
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

// The window's own look is `Window.theme` (the system theme unless `setTheme`) over `Window.sys` (the colours the OS reports): islands, popups and the
// panel backgrounds paint from it (`paintOwnerDraw`, `eraseBackground`); the title bar, popup menus and the controls that take a dark class follow the
// scheme (`win32_darkmode`). A STANDARD control is never drawn over: where the target has a native control, only that control is used. prism hands it
// the VALUES it paints itself with (the `WM_CTLCOLOR*` answer, `LVM_` / `TVM_` / `PBM_` colours, a custom draw that only writes `clrText` /
// `clrTextBk`, `SetWindowTheme`) and what a control cannot take is dropped (rendering-projections.md, "Native projection: style is a request").

// Tooltip TTM_*/TOOLINFOW: definitions in win32_tooltip.zig (re-exported here so callers that already
// import `prism_win32` see the whole surface without a second import).
pub const TOOLINFOW = win32_tooltip.TOOLINFOW;
pub const trackToolInfo = win32_tooltip.trackToolInfo;

/// Write the colours `ink` asks for into a tree or list item's custom-draw payload (a role it leaves alone keeps the control's own colour, which
/// `lookEntry` set with `LVM_` / `TVM_`) and answer `CDRF_NEWFONT` | `extra`. The control draws; this only chooses its colours.
fn writeItemInk(cd: anytype, draw: win32_theme.ItemDraw, extra: isize) LRESULT {
    if (draw.clr_text) |c| cd.clrText = c;
    if (draw.clr_text_bk) |c| cd.clrTextBk = c;
    return if (draw.newfont) w32.CDRF_NEWFONT | extra else extra;
}

/// Read the `dwDrawStage` from an NM_CUSTOMDRAW lParam (every payload begins with NMCUSTOMDRAW), so the
/// dispatcher can branch on the stage before casting to the per-control payload struct.
fn stageOf(lp: LPARAM) DWORD {
    const base: *const NMCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
    return base.dwDrawStage;
}

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("PrismWindow");
var class_registered = false;

// ── Popup-family native mapping (ContextMenu / Popup / CompletionPopup) — shared plumbing ────────────

// An OverlayLayer entry opens a popup and `Window.reconcileOverlay` realizes it. ContextMenu rides USER32's `TrackPopupMenuEx`
// (no shell); every other kind shares ONE owned `WS_POPUP` shell per control, cached in `Window.popup_shells`. View-originated
// closes run the control's own model step, then remove the ENTRY — never hide a window behind a still-open model.
// see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection

const MAX_CM_ITEMS = 128; // a ContextMenu cascade's flat native command-id space (ALL depths share it —
// TrackPopupMenu returns one flat id regardless of submenu nesting, same as the menu bar's `menu_cmds`).
const MAX_CM_POPUPS = 64; // cascade popup HMENUs in one tracked menu (one per branch row, all depths)

/// `id_map` entry: the item's action and ctx BY VALUE (the legacy-children path wraps its items in a stack array that is gone
/// by the time a row is chosen, so an `Item` pointer would dangle) paired with its EFFECTIVE cap — the result
/// of walking `attenuateChildCap` down every enclosing cap-carrying `sub_items` branch from the root to
/// this item (see `appendContextMenuItems`) — and WHERE it sits: the level HMENU that holds it and its
/// row index within that level's `items`. The reconcile maps a chosen command id back through those two
/// to the MODEL menu for that level and runs `ContextMenu.activate` there (§3a item 4: "a backend never
/// re-implements a control's model step"); the effective cap is the fail-closed recheck that survives
/// even when no model level was folded back.
const IdEntry = struct {
    action: ?*const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,
    cap: ?prism.Cap, // null: attenuated away, never invocable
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
    id_map: [MAX_CM_ITEMS]?IdEntry = @splat(null),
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

/// Does `caps` hold `cap`? A null cap (a row attenuated away) is held by no one.
fn capHeld(caps: prism.CapSet, cap: ?prism.Cap) bool {
    const c = cap orelse return false;
    return caps.has(c);
}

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
/// A branch's own popup header is grayed too (parity with `openSubmenu`'s `caps.has(it.cap)` entry gate), so an
/// unauthorized branch's children are not reachable in the native tree.
///
/// `session.id_map[id-1]` records the leaf's action and ctx (by value), its EFFECTIVE cap and its SITE (level HMENU
/// + row index) so the reconcile can map the chosen command id back to the model level and run
/// `ContextMenu.activate` there, re-checking the SAME attenuated cap (fail-closed, mirroring `activate`).
/// `session.popups` records each branch's popup HMENU against the row it hangs from, which is what
/// `WM_INITMENUPOPUP` needs to fold an OS-opened cascade back into the model (§3a item 7).
///
/// **Native position index == model item index, by construction.** Exactly one native entry is appended
/// per `Item`, separators included, in order — so `WM_MENUSELECT`'s position (which is all it gives for a
/// branch row) indexes `items` directly. A label that fails `toWide` is appended with an EMPTY label
/// rather than SKIPPED, which is what keeps that true: a skipped row would shift every later row's position and command
/// id relative to the model, silently mis-firing the cascade fold-back.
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
    attenuate_against: ??prism.Cap,
    caps: prism.CapSet,
) !void {
    var buf: [256]u16 = undefined;
    const empty = std.unicode.utf8ToUtf16LeStringLiteral("");
    for (items, 0..) |*it, row| {
        if (it.menu_item.isSeparator()) {
            _ = AppendMenuW(hmenu, w32.MF_SEPARATOR, 0, null);
            continue;
        }
        // A bad label still occupies its position (see the doc comment above): an empty entry, never a
        // skipped one, so native position == model index at every level.
        const label = toWide(&buf, it.menu_item.label) catch empty;
        // The membrane: attenuate this item's declared cap against its enclosing branch's effective cap
        // (null at the top level ⇒ used as-is, matching `activate`/`openSubmenu`'s root-item behavior).
        const effective_cap: ?prism.Cap = if (attenuate_against) |parent_cap|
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
                for (it.menu_item.children[0..n], 0..) |child_mi, i| wrapped[i] = .{ .menu_item = child_mi, .id = child_mi.id };
                try appendContextMenuItems(session, popup, wrapped[0..n], null, caps);
            }
            const branch_flags: UINT = w32.MF_POPUP | w32.MF_STRING | (if (capHeld(caps, effective_cap)) 0 else w32.MF_GRAYED);
            _ = AppendMenuW(hmenu, branch_flags, @intFromPtr(popup), label);
        } else {
            if (@as(usize, session.next_id) - 1 >= session.id_map.len) return error.MenuFull;
            const id = session.next_id;
            session.id_map[id - 1] = .{ .action = it.menu_item.action, .ctx = it.menu_item.ctx, .cap = effective_cap, .owner = hmenu, .row = row };
            session.next_id += 1;
            const flags: UINT = w32.MF_STRING | (if (capHeld(caps, effective_cap)) 0 else w32.MF_GRAYED);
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
    /// WM_CHAR delivers UTF-16 code units; a supplementary-plane char arrives as two messages. wgz's assembler folds them
    /// into one u21, kept per shell so two surfaces cannot interleave into each other's pair.
    chars: input.Utf16Assembler = .{},
    /// The `[first, last)` range of `Window.widgets` this shell's realized content holds (a `.popup` shell only; empty = none).
    /// A closed shell releases it (`releaseShellContent`) and a reopen realizes afresh: a hidden shell keeps its HWND, never
    /// entries whose controls its host may free. Ranges sit above the main tree's and in realize order, so releasing one
    /// re-realizes the shells above it (control ids and tab owners are widget indices).
    content_first: usize = 0,
    content_last: usize = 0,
};

/// One open shell: the prism control it belongs to (the lookup key — `Popup.control`/`CompletionPopup.control`),
/// its shell HWND, and the heap `PopupShellData` GWLP_USERDATA points at (kept here too so `deinit`/the
/// message-loop filters don't need a GWLP_USERDATA round-trip for every lookup).
const PopupShellEntry = struct { control: *prism.Control, hwnd: HWND, data: *PopupShellData };
const MAX_POPUP_SHELLS = 16; // registry slots: a closed shell is hidden and kept, so this caps the shells alive at once (open + hidden); a full registry evicts a hidden one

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
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .lpfnWndProc = popupShellProc,
        .hInstance = hinst,
        .hCursor = LoadCursorW(null, @ptrFromInt(w32.IDC_ARROW)),
        .hbrBackground = @ptrFromInt(w32.COLOR_WINDOW + 1),
        .lpszClassName = cls_popup_shell,
    };
    _ = registerClassOnce(wc, &popup_shell_class_registered);
}

/// A VIEW-originated close of the entry this shell realizes (§3a item 4, "dismissal runs through the model, both
/// ways"): a shell losing activation, an Escape inside an activating shell. It removes the ENTRY from the layer and the
/// reconcile that follows hides the HWND; the view never hides a surface whose entry is still in the layer. A bare
/// `remove` IS a whole close because open-state is overlay membership for every consumer (§3a Invariants).
/// see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection
fn viewCloseShell(data: *PopupShellData) void {
    data.win.closeEntryFromView(data.control);
}

/// The popup shell's own WndProc.
///   * `WM_ACTIVATE(WA_INACTIVE)` — the shell lost activation (the user clicked elsewhere): a view close.
///   * `WM_MOUSEACTIVATE` — a non-activating surface (§3a item 3) refuses foreground so it can never
///     become a second key authority beside the model's; the click is still delivered.
///   * `WM_COMMAND(LBN_DBLCLK)` from the candidate LISTBOX — a POINTER CHOICE in a completion popup:
///     it drives the listbox's selection into the model and runs the control's OWN `accept()` (§3a item
///     2), then closes through the layer. The backend does not re-implement the accept.
///   * `WM_KEYDOWN(VK_ESCAPE)` in an ACTIVATING shell — the OS gave this surface the keyboard, so Escape
///     arrives here rather than at the top-level `routeKey`: a view close.
/// Everything else defaults.
fn popupShellProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        w32.WM_ACTIVATE => {
            const state: u16 = @truncate(wparam & 0xFFFF);
            if (state == w32.WA_INACTIVE) {
                if (userData(PopupShellData, hwnd)) |d| {
                    d.chars = .{}; // half a surrogate pair never joins a unit typed after the shell is shown again
                    viewCloseShell(d);
                }
            }
            return 0;
        },
        // The gaps between a shell's children are the window's own colour, as the top-level client area is: dark under a dark theme.
        w32.WM_ERASEBKGND => {
            const d = userData(PopupShellData, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            return d.win.eraseBackground(hwnd, @ptrFromInt(wparam));
        },
        w32.WM_MOUSEACTIVATE => {
            if (userData(PopupShellData, hwnd)) |d| {
                if (!d.activating) return w32.MA_NOACTIVATE;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_KEYDOWN => {
            if (userData(PopupShellData, hwnd)) |d| {
                if (d.activating) {
                    if (wparam == w32.VK_ESCAPE) {
                        viewCloseShell(d);
                        return 0;
                    }
                    // Arrows, Home, End and Delete generate no WM_CHAR, so map the VKs to keystrokes (with the live modifiers),
                    // exactly as the top-level window does for its own owner-draw composites.
                    const ks = keys.navKeystroke(wparam, Window.currentMods());
                    if (ks) |k| {
                        routeShellKey(d, k);
                        return 0;
                    }
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_CHAR => {
            // §3a item 3's tail: an ACTIVATED shell holds the keyboard; a key its native children did not consume lands here
            // and goes to the ENTRY's own `on_keystroke`, as the top-level `onChar` does (a focused native child gets its own
            // WM_CHAR and never bubbles here, so the two authorities partition rather than fight).
            if (userData(PopupShellData, hwnd)) |d| {
                if (d.activating) {
                    if (d.chars.push(@truncate(wparam))) |cp| if (keys.charKeystroke(cp)) |ks| routeShellKey(d, ks);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_PARENTNOTIFY => {
            // A press on a native child of this shell is inside this surface: the other non-activating surfaces close, this one does not.
            if (@as(u16, @truncate(wparam)) == w32.WM_LBUTTONDOWN) if (userData(PopupShellData, hwnd)) |d| {
                _ = PostMessageW(d.win.hwnd, WM_PRISM_DISMISS_OTHERS, @intFromPtr(hwnd), 0);
            };
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_COMMAND, w32.WM_NOTIFY, w32.WM_HSCROLL, w32.WM_VSCROLL, w32.WM_DRAWITEM, w32.WM_CTLCOLORSTATIC, w32.WM_CTLCOLOREDIT, w32.WM_CTLCOLORLISTBOX, w32.WM_CTLCOLORBTN => {
            const d = userData(PopupShellData, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            // The completion shell's one native child is the LISTBOX the backend made: its double-click is a pointer choice.
            if (msg == w32.WM_COMMAND and d.kind == .completion) {
                const notify: u16 = @truncate((wparam >> 16) & 0xFFFF);
                if (notify == w32.LBN_DBLCLK) acceptCompletionChoice(d);
                return 0;
            }
            // Every other notification from a native control inside a Popup (its colour requests included) is the main tree's own: the window's
            // WndProc answers it by control id / child HWND (`widgets` holds the shell's entries too), exactly as for a ScrollViewer host's children.
            return wndProc(d.win.hwnd, msg, wparam, lparam);
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// Offer a key to the entry this shell realizes, then repaint it: an owner-draw composite hides its
/// internals from `children()` (a Repl's embedded Console), so neither a root flag nor a subtree walk can
/// see the keystroke's dirt — the same blindness `Window.routeKey` bridges by invalidating the known
/// target. A repaint on an ignored key is a wasted blit, not a bug.
fn routeShellKey(data: *PopupShellData, ks: prism.Keystroke) void {
    const c = data.control;
    _ = c.keystroke(ks);
    _ = InvalidateRect(data.win.shellHwndFor(c), null, 1);
}

/// A pointer choice in a completion popup's LISTBOX: move the OS's selection into the model, then run
/// the control's OWN `accept()` (which fires `on_accept` and latches `accepted`) and close through the
/// layer. The backend supplies only the fact the OS knows — WHICH row the pointer landed on.
fn acceptCompletionChoice(data: *PopupShellData) void {
    const cp = data.completion orelse return viewCloseShell(data);
    const lb = data.listbox_hwnd orelse return viewCloseShell(data);
    const sel = SendMessageW(lb, w32.LB_GETCURSEL, 0, 0);
    if (sel != w32.CB_ERR) { // CB_ERR == LB_ERR (shared -1 "no selection" sentinel, already defined above)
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
        .ok => w32.MB_OK,
        .ok_cancel => w32.MB_OKCANCEL,
        .yes_no => w32.MB_YESNO,
        .yes_no_cancel => w32.MB_YESNOCANCEL,
    };
}
/// Map the neutral `Icon` severity onto the MB_ICON* flag (none ⇒ no icon).
fn mbIconFlag(i: mb.Icon) UINT {
    return switch (i) {
        .none => 0,
        .info => w32.MB_ICONINFORMATION,
        .warning => w32.MB_ICONWARNING,
        .err => w32.MB_ICONERROR,
    };
}
/// Map the MessageBoxW ID* return onto the neutral `Result` (0 / unknown ⇒ `closed`).
fn mbResult(id: i32) mb.Result {
    return switch (id) {
        w32.IDOK => .ok,
        w32.IDCANCEL => .cancel,
        w32.IDYES => .yes,
        w32.IDNO => .no,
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
    const text = wide_mod.Wide.init(&text_buf, req.text, std.heap.page_allocator) catch return .closed; // a body is not truncated
    defer text.deinit(std.heap.page_allocator);
    const flags = mbButtonFlag(req.buttons) | mbIconFlag(req.icon);
    const hwnd: HWND = if (owner) |w| w.hwnd else null;
    return mbResult(MessageBoxW(hwnd, text.z.ptr, title, flags));
}

/// The top-level window's WndProc: WM_DESTROY posts WM_QUIT so the message loop ends; resize, DPI change,
/// commands, notifications, scrolls, owner-draw items, timers, keys, menus and context menus are routed
/// to the bound prism tree. Anything else (incl. WM_CLOSE → default destroy) is the OS default.
const bg_prop = std.unicode.utf8ToUtf16LeStringLiteral("PrismWindowBg"); // the window's background brush, a property of the HWND

/// Does a `WM_SETTINGCHANGE` change the OS's look: `SPI_SETHIGHCONTRAST` in wParam, or the string "ImmersiveColorSet" in lParam
/// (the apps light / dark setting; a NUL-terminated wide string when lParam is non-zero).
fn settingChangeIsLook(wparam: WPARAM, lparam: LPARAM) bool {
    const spi_sethighcontrast = 0x0043;
    if (wparam == spi_sethighcontrast) return true;
    if (lparam == 0) return false;
    const s: [*:0]const u16 = @ptrFromInt(@as(usize, @bitCast(lparam)));
    const want = std.unicode.utf8ToUtf16LeStringLiteral("ImmersiveColorSet");
    var i: usize = 0;
    while (i < want.len) : (i += 1) {
        if (s[i] != want[i]) return false; // stops at the string's own NUL before reading past it
    }
    return s[want.len] == 0;
}

fn wndProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        w32.WM_DESTROY => {
            PostQuitMessage(0);
            return 0;
        },
        w32.WM_SIZE => {
            // The client area changed ⇒ re-lay-out the tree and move the child widgets. (Before
            // `present` runs, USERDATA is null and we skip — the OS default suffices.)
            if (userData(Window, hwnd)) |w| w.relayout();
            return 0;
        },
        w32.WM_ERASEBKGND => {
            // The window's own colour (the theme's `bg`), not the class brush: the top-level client area is prism's. The brush rides a window
            // property, set by `applyLook` at `open`, so the very first paint (before `present` binds the window) is already in the theme.
            const brush = GetPropW(hwnd, bg_prop) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            var rc: RECT = undefined;
            if (GetClientRect(hwnd, &rc) == 0) return 0;
            _ = FillRect(@ptrFromInt(wparam), &rc, brush);
            return 1;
        },
        w32.WM_CTLCOLORSTATIC, w32.WM_CTLCOLOREDIT, w32.WM_CTLCOLORLISTBOX, w32.WM_CTLCOLORBTN => {
            // A native child asks its parent which colours to draw with. The hook answers only where the window's theme or the control's
            // `style` has something to say (`win32_theme.ctlAnswer`); every other answer is the OS's own.
            if (userData(Window, hwnd)) |w| if (w.onCtlColor(msg, @ptrFromInt(wparam), @ptrFromInt(@as(usize, @bitCast(lparam))))) |brush| return brush;
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SYSCOLORCHANGE, w32.WM_THEMECHANGED => {
            if (userData(Window, hwnd)) |w| w.systemColorsChanged();
            return if (msg == w32.WM_THEMECHANGED) 0 else DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETTINGCHANGE => {
            // Many settings change; two matter here: the dark / light switch ("ImmersiveColorSet") and high contrast (SPI_SETHIGHCONTRAST).
            if (userData(Window, hwnd)) |w| if (settingChangeIsLook(wparam, lparam)) w.systemColorsChanged();
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_DPICHANGED => {
            // The window moved to a monitor with a different DPI (or the scale changed). Under PMv2 this is the ONLY notice; ignoring it
            // leaves font, metric budget and widget sizes on the old DPI. lParam is a RECT* the OS computed for the new DPI, and a PMv2 window
            // ADOPTS it verbatim (a drag across a monitor boundary then does not jump); `dpiForWindow` re-reads the authoritative dpi.
            if (userData(Window, hwnd)) |w| {
                const nr: *const RECT = @ptrFromInt(@as(usize, @bitCast(lparam)));
                _ = SetWindowPos(hwnd, null, nr.left, nr.top, nr.right - nr.left, nr.bottom - nr.top, w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
                w.reprimeForDpi();
            }
            return 0;
        },
        w32.WM_COMMAND => {
            // LOWORD(wParam) is the command id, HIWORD the notification code (0 for a menu). Menu commands live at MENU_ID_BASE+,
            // above the widget range (index + 1, <= MAX_WIDGETS), so routing is by range: a widget activation drives the bound
            // control by verb, a menu id runs the recorded MenuItem action.
            if (userData(Window, hwnd)) |w| {
                const id: u16 = @truncate(wparam);
                const notify: u16 = @truncate(wparam >> 16);
                // A combobox dropping its list: raise it in the sibling z-order so a legacy (non-v6) dropdown paints OVER
                // later-created siblings (e.g. a GroupBox below it). lParam is the combo's HWND; act only on the drop.
                if (notify == w32.CBN_DROPDOWN) {
                    const combo: HWND = @ptrFromInt(@as(usize, @bitCast(lparam)));
                    if (combo != null) _ = SetWindowPos(combo, HWND_TOP, 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE);
                }
                if (id >= MENU_ID_BASE) w.onMenuCommand(id) else w.onCommand(id, notify);
            }
            return 0;
        },
        w32.WM_NOTIFY => {
            // A common-control notification (lParam -> NMHDR): TCN_SELCHANGE drives the TabControl, UDN_DELTAPOS the
            // NumericUpDown, TVN_SELCHANGEDW the TreeView cursor, LVN_ITEMCHANGED the TableView row cursor.
            // Everything else falls through to the OS default.
            if (userData(Window, hwnd)) |w| {
                const nm: *const NMHDR = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (nm.code == w32.NM_CUSTOMDRAW) {
                    // Themed common-control paint. Each native class carries its colors differently, so
                    // the protocol is dispatched by the realized control kind in `handleCustomDraw`.
                    return w.handleCustomDraw(nm.hwndFrom, lparam);
                }
                if (nm.code == w32.TCN_SELCHANGE) {
                    w.onTabSelChange(nm.hwndFrom);
                    return 0;
                }
                if (nm.code == w32.UDN_DELTAPOS) {
                    // Fires BEFORE the position changes (lParam -> NMUPDOWN); hwndFrom is the updown spinner (no control id), looked
                    // up via buddy_hwnd. iDelta (+1/-1) is scaled by the control's range_step and applied through setValue.
                    return @intFromBool(w.onNudDelta(nm.hwndFrom, lparam)); // non-zero rejects the OS's own +-1 step: the model is the value
                }
                if (nm.code == w32.MCN_SELCHANGE or nm.code == w32.MCN_SELECT) {
                    w.onCalendarChange(lparam);
                    return 0;
                }
                if (nm.code == w32.DTN_DROPDOWN) {
                    w.onPickerDropDown(nm.hwndFrom);
                    return 0;
                }
                if (nm.code == w32.DTN_DATETIMECHANGE) {
                    w.onPickerChange(lparam);
                    return 0;
                }
                if (nm.code == w32.TVN_SELCHANGEDW) {
                    w.onTreeSelChange(lparam);
                    return 0;
                }
                if (nm.code == w32.TVN_ITEMEXPANDINGW) return w.onTreeExpanding(lparam);
                if (nm.code == w32.LVN_ITEMCHANGED) {
                    w.onListItemChange(lparam);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_HSCROLL => {
            // Two sources share WM_HSCROLL: a trackbar (`.slider` -> onSliderScroll) and a standalone scrollbar (`.scrollbar` ->
            // onScrollBarScroll, which takes wparam's scroll code + HIWORD track pos). Route by the realized entry's `kind`
            // so the two paths never mis-cast each other.
            if (userData(Window, hwnd)) |w| {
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
        w32.WM_VSCROLL => {
            // A vertical standalone scrollbar (`.scrollbar`) thumb moved. lParam = the bar's HWND.
            // (Vertical trackbars send WM_VSCROLL too, but we only create horizontal trackbars — TBS_VERT
            // is unused — so only a `.scrollbar` kind appears here.)
            if (userData(Window, hwnd)) |w| {
                const bar: HWND = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (bar != null) {
                    w.onScrollBarScroll(bar, wparam);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_TIMER => {
            // Our reactive-sync tick: fire the app's per-tick hook (socket drains, cadences), then push
            // any model changes (Signal-driven dirty controls, incl. the hook's own) to the HWNDs.
            if (wparam == SYNC_TIMER_ID) {
                if (userData(Window, hwnd)) |w| {
                    const now = hostNow();
                    if (w.on_tick) |tick| tick(w.tick_ctx, .{ .now = now });
                    w.repeatIslandPresses(now);
                    w.sync();
                }
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_CHAR => {
            // Character input on the TOP-LEVEL window (a focused native child gets its own WM_CHAR) goes to the focus ring,
            // same codes as the terminal loop ('\r' Enter, 0x08 Backspace, '\t' Tab-cycles-focus, 0x1B Esc, printables).
            if (userData(Window, hwnd)) |w| {
                w.onChar(@truncate(wparam));
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_KILLFOCUS => {
            // The keyboard went elsewhere (another window, or a native child of this one): a consumer holding keys is owed its
            // ups now, because the real ones will go to whoever has focus. A held press is taken away the same way.
            if (userData(Window, hwnd)) |w| {
                w.chars = .{}; // half a surrogate pair never joins a unit typed after the focus returns
                w.alt_taken = false; // the Alt's release will go to whoever has the keyboard now
                w.releaseKeys();
                w.releasePointers();
                w.invalidateIslands(); // the islands' focus cues follow whether this window holds the keyboard
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETFOCUS, w32.WM_ACTIVATE => {
            if (userData(Window, hwnd)) |w| {
                if (msg == w32.WM_ACTIVATE and @as(u16, @truncate(wparam)) == w32.WA_INACTIVE) w.alt_taken = false; // the Alt's release will go elsewhere
                w.invalidateIslands();
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_KEYDOWN => {
            // Arrows, Home, End, Delete: they generate no WM_CHAR, so map the VKs to keystrokes with the live modifiers, which
            // prism's controls already understand (Repl history nav, Console scroll, Shift+arrow selection). Everything else
            // falls through — TranslateMessage turns it into the WM_CHAR handled above.
            if (userData(Window, hwnd)) |w| {
                const ks = keys.navKeystroke(wparam, Window.currentMods());
                if (ks) |k| {
                    w.routeKey(k);
                    return 0;
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_INITMENUPOPUP => {
            // wparam = the popup's HMENU. Fire the branch's on_open hook (a11y + binding notification), and for a TRACKED
            // ContextMenu cascade fold the OS's open into the MODEL (§3a item 7) so the semantic face shows the same cascade.
            if (userData(Window, hwnd)) |w| {
                const popup: HMENU = @ptrFromInt(wparam);
                w.onMenuOpen(popup);
                w.onOsMenuPopup(popup);
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_MENUSELECT => {
            // The OS moved a tracked menu's highlight; fold it back into `ContextMenu.highlight` (§3a
            // item 7) — the semantic face reads the cursor from the MODEL.
            if (userData(Window, hwnd)) |w| {
                const item: u16 = @truncate(wparam & 0xFFFF);
                const flags: u16 = @truncate((wparam >> 16) & 0xFFFF);
                w.onMenuSelect(item, flags, @ptrFromInt(@as(usize, @bitCast(lparam))));
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_CONTEXTMENU => {
            // One message for the right button's release, Shift+F10 and the Menu key; a child's (a native ListView, a scroll host, an island)
            // reaches here through its `DefWindowProc` with its own HWND in wParam. A request nothing took keeps the OS default.
            if (userData(Window, hwnd)) |w| if (w.onContextMenu(wparam, lparam)) return 0;
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_PRISM_OPEN_OS_MENU => {
            // §3a item 5: the reconcile marked an entry projected and POSTED this, so `TrackPopupMenuEx`
            // enters its own modal loop from the top of the pump — never nested inside the handler, tick
            // or C callback whose mutation asked for it.
            if (userData(Window, hwnd)) |w| w.runPendingOsMenu();
            return 0;
        },
        WM_PRISM_DISMISS_OTHERS => {
            if (userData(Window, hwnd)) |w| w.onOutsideClickExcept(@ptrFromInt(wparam));
            return 0;
        },
        w32.WM_PARENTNOTIFY => {
            // The OS tells a child's immediate parent only, and a scroll host forwards it without a DefWindowProc, so this runs once per
            // press (measured: "WM_PARENTNOTIFY: the OS tells a child's parent only…").
            // A mouse press landed on a CHILD of this window (a native widget, an island, a scroll host's child: a host hands it up):
            // the child took the click, so the bare-client `WM_LBUTTONDOWN` below never saw it. It is the same light-dismiss (§3a item 4).
            if (userData(Window, hwnd)) |w| if (@as(u16, @truncate(wparam)) == w32.WM_LBUTTONDOWN) w.onOutsideClick();
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_MOUSEMOVE, w32.WM_LBUTTONDOWN, w32.WM_LBUTTONUP, w32.WM_RBUTTONDOWN, w32.WM_RBUTTONUP, w32.WM_MBUTTONDOWN, w32.WM_MBUTTONUP, w32.WM_MOUSEWHEEL, w32.WM_MOUSEHWHEEL, w32.WM_MOUSELEAVE, w32.WM_CAPTURECHANGED => {
            // The pointer on the parent's client area (not swallowed by a child HWND) goes through the window's `PointerRouter` in the
            // main tree's own unit (client pixels): a press is the click gesture (the click runs on release over the same control, or a
            // control that takes the press holds capture), a move hovers or drags, a wheel scrolls. Owner-draw children route their own
            // (`ownerDrawProc`), native children keep the OS's mouse. The cap set is empty (the native projection has no prism cap
            // membrane); `invokeAction` enforces any per-action gate (Denied = no-op). Only a consumed wheel is swallowed; everything else
            // still reaches `DefWindowProcW`.
            if (userData(Window, hwnd)) |w| if (w.onPointer(msg, wparam, lparam)) return 0;
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// The `*T` a window keeps in its `GWLP_USERDATA` slot (null until the creator stores one, or after teardown clears it): every WndProc's
/// owner lookup, one cast.
fn userData(comptime T: type, hwnd: HWND) ?*T {
    const p = GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (p == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(p)));
}

/// Register a window class the first time only: `done` is the class's own flag, set on success (a failed register is retried next time).
/// Returns whether the class is registered.
fn registerClassOnce(wc: WNDCLASSEXW, done: *bool) bool {
    if (done.*) return true;
    if (RegisterClassExW(&wc) == 0) return false;
    done.* = true;
    return true;
}

/// A UTF-8 → null-terminated UTF-16 conversion into a caller buffer (Win32 `W` APIs take LPCWSTR),
/// TRUNCATED at a code-point boundary to fit: for bounded strings (menu, tab, tree, list, status text).
/// Unbounded text (a control's window text, a message box) goes through `wide_mod.Wide` instead.
fn toWide(buf: []u16, s: []const u8) ![*:0]const u16 {
    return (try wide_mod.toWide(buf, s)).ptr;
}

/// Same as `toWide` but returns a MUTABLE `[*:0]u16` (TCITEMW.pszText is non-const in the header).
fn toWideMut(buf: []u16, s: []const u8) ![*:0]u16 {
    return (try wide_mod.toWide(buf, s)).ptr;
}

const udPos = coords.updownPos;

/// `toWideMut` for a row-indexed site (list row, tab, tree item, table cell, toolbar button): invalid UTF-8
/// becomes an empty caption, never a skipped item (a skip shifts every later native item off its model index).
fn toWideOrEmptyMut(buf: []u16, s: []const u8) [*:0]u16 {
    return wide_mod.toWideOrEmpty(buf, s).ptr;
}

/// Append each string in `items` to a list-bearing control via `add_msg` (CB_ADDSTRING for a combo,
/// LB_ADDSTRING for a listbox). A string that fails UTF-16 conversion is added as an empty row (keeps indices).
fn populateStrings(hwnd: HWND, add_msg: UINT, items: []const []const u8) void {
    var buf: [512]u16 = undefined;
    for (items) |item| {
        const wide = toWideOrEmptyMut(&buf, item);
        _ = SendMessageW(hwnd, add_msg, 0, @bitCast(@intFromPtr(wide)));
    }
}

/// Insert one tab (a TCITEMW with TCIF_TEXT) per title into a SysTabControl32 (an invalid-UTF-8 title is an empty tab). The strip parses
/// `&` like USER32 does (measured: the "M5 record" test; a tab's width follows the stripped text), so a title goes through
/// `mnemonic.toNative` with the TabControl's flag; Alt+letter routes through prism's router (`Window.mnemonic`).
fn insertTabs(hwnd: HWND, titles: []const []const u8, marked: bool) void {
    var buf: [512]u16 = undefined;
    for (titles, 0..) |title, i| {
        var native_buf: [prism.mnemonic.native_cap]u8 = undefined;
        const label = nativeLabel(&native_buf, marked, title); // whole, as the projection names the tab
        defer label.deinit();
        const wide = wide_mod.Wide.initOrEmpty(&buf, label.s, std.heap.page_allocator) catch blk: { // no memory: an empty tab keeps the index
            buf[0] = 0;
            break :blk wide_mod.Wide{ .z = buf[0..0 :0] };
        };
        defer wide.deinit(std.heap.page_allocator);
        var item = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = wide.z.ptr };
        _ = SendMessageW(hwnd, w32.TCM_INSERTITEMW, i, @bitCast(@intFromPtr(&item)));
    }
}

/// Set a status bar's parts, each part's text, and the tooltip of each truncated part from the prism `StatusBar`.
/// `SB_SETPARTS` takes right-edge x-coordinates (the last = -1 means "extend to the bar's right edge"); they come
/// from `StatusBar.paneEdgesIn` against the bar's CURRENT client width with the window's layout context, so
/// `widths` are abstract units x `unit_w` (the font's average char width, like `Grid.Track.fixed`) and `.fit`
/// panes size to their current text (`textWidth` + the part chrome from the bar's own `SB_GETBORDERS` and the
/// theme padding). Re-run on every sync and every `WM_SIZE`, so a changed pane text re-fits. A part whose text does
/// not fit gets its full text via `SB_SETTIPTEXTW` (the bar is created `SBARS_TOOLTIPS`); every other part's tip
/// is cleared. Panes beyond STATUS_MAX_PARTS are dropped (rare).
fn setStatusParts(hwnd: HWND, sb: *const prism.StatusBar, lx: prism.LayoutContext) void {
    const panes = sb.panes;
    const n = @min(panes.len, STATUS_MAX_PARTS);
    if (n == 0) return;
    var rc: RECT = undefined;
    _ = GetClientRect(hwnd, &rc);
    const total: u16 = @intCast(@min(@max(0, rc.right - rc.left), 0xFFFF));
    var raw_borders = [3]i32{ 0, 0, 0 };
    _ = SendMessageW(hwnd, w32.SB_GETBORDERS, 0, @bitCast(@intFromPtr(&raw_borders)));
    const pad: u16 = if (lx.pixel) |pm| pm.control_pad else 0;
    const chrome = win32_statusbar.partChrome(win32_statusbar.bordersFromRaw(raw_borders), pad);
    var pane_edges: [STATUS_MAX_PARTS]u16 = undefined;
    const m = sb.paneEdgesIn(total, lx, chrome, pane_edges[0..n]); // per-pane right edges (last == total)
    var edges: [STATUS_MAX_PARTS]i32 = undefined;
    for (0..m) |i| {
        edges[i] = if (i + 1 == m) -1 else @intCast(pane_edges[i]); // last part fills to the edge (-1)
    }
    _ = SendMessageW(hwnd, w32.SB_SETPARTS, m, @bitCast(@intFromPtr(&edges)));
    var cut: [STATUS_MAX_PARTS]bool = undefined;
    _ = sb.truncatedIn(total, lx, chrome, cut[0..m]);
    var buf: [512]u16 = undefined;
    for (panes[0..m], 0..) |pane, i| {
        // msctls_statusbar32 draws `&` literally (measured: the "M5 record" test), and a pane is literal text: sent as is.
        if (toWide(&buf, pane)) |wide| {
            _ = SendMessageW(hwnd, w32.SB_SETTEXTW, i, @bitCast(@intFromPtr(wide)));
        } else |_| {}
        if (toWide(&buf, win32_statusbar.tipFor(cut[i], pane))) |tip| {
            _ = SendMessageW(hwnd, w32.SB_SETTIPTEXTW, i, @bitCast(@intFromPtr(tip)));
        } else |_| {}
    }
}

// ── owner-draw: a pixel child window that paints a composite control's cell render ───────────────────

// A composite (`widget == null`, `vtable.owner_draw == true`) gets one of these children at its arranged rect; USERDATA holds a heap
// `OwnerDrawData`. WM_PAINT lays the control's OWN subtree out in island cells, renders a cell Surface, rasterizes it to a top-down
// 32bpp DIB (`0x00RRGGBB` == BI_RGB) and blits it. The composite's own `rect` stays its slot in host pixels; only descendants are island cells.
// It also holds the island's own `PointerRouter` (hover, press, capture live per island: the island is its own HWND and its own
// coordinate space) and the one-shot leave tracker. The window is reached through `window` (a free WndProc has only the HWND).
const OwnerDrawData = struct {
    control: *prism.Control,
    window: *Window,
    router: prism.PointerRouter = .{ .synth_context = false }, // WM_CONTEXTMENU is the request (`onContextMenu`)
    track: ptr.Tracker = .{},
    /// The UI Automation side of this island, made when UI Automation first asks (`WM_GETOBJECT`); null until then.
    uia: ?*uia.Island = null,

    /// The island's UI Automation state, made on first use.
    fn uiaIsland(self: *OwnerDrawData, hwnd: HWND) ?*uia.Island {
        if (self.uia == null) self.uia = uia.Island.create(hwnd, .{ .ctx = self, .build = uiaBuild, .act = uiaAct, .focus = uiaFocus });
        return self.uia;
    }

    /// The island is going: UI Automation gets a null provider and the root is disconnected. Idempotent.
    fn uiaDisconnect(self: *OwnerDrawData) void {
        if (self.uia) |i| i.disconnect();
    }
};

/// Does the keyboard sit with this window: the window itself, or the island (an island takes the keyboard for its own keys, and
/// `SetFocus` through UI Automation puts it there).
fn uiaHostFocused(d: *OwnerDrawData, win: *Window) bool {
    const f = GetFocus();
    if (f == win.hwnd) return true;
    const own = if (d.uia) |i| i.hwnd else null;
    return own != null and f == own;
}

/// Rebuild an island's `SemanticNodeTable` from its live subtree for the UI Automation providers: the projection walk
/// (`semanticView`, the one the web mirror reads) inside the island's layout scope, with the window's focus ring and keyboard
/// state. Rects come out in island pixels (cells times the island font's cell).
fn uiaBuild(ctx: *anyopaque, table: *prism.SemanticNodeTable) bool {
    const d: *OwnerDrawData = @ptrCast(@alignCast(ctx));
    const win = d.window;
    const font = odFontFor(win.dpi);
    table.begin(win.focus_ring);
    table.cell_w = font.cellW();
    table.cell_h = font.cellH();
    const Walk = struct {
        table: *prism.SemanticNodeTable,
        control: *prism.Control,
        host_focused: bool,
        fn run(self: @This()) void {
            prism.semanticView(self.control, .{ .host_focused = self.host_focused, .overlay = null }, self.table);
        }
    };
    coords.inIslandScope(d.control, font, Walk{ .table = table, .control = d.control, .host_focused = uiaHostFocused(d, win) }, Walk.run);
    if (!table.finish()) return false;
    uiaRefine(table);
    return true;
}

/// What the table cannot know, added by the host right after a build, while the tree it was built from is live (each key is a control
/// address of this very walk). Node VISIBILITY stays under the table's public caps; but a verb the user holds under the caps its own
/// activation presents (`activationCaps`, what the keyboard presents) is offered as well, so a screen reader can do what the keyboard can
/// (a cap not held stays hidden and refuses at call time). And a sorted TableView's rows get the place they are shown at.
fn uiaRefine(table: *prism.SemanticNodeTable) void {
    for (table.nodes.items, 0..) |*n, i| {
        if (n.tomb or n.synth != .none) continue;
        const c: *prism.Control = @ptrFromInt(@as(usize, @intCast(n.key)));
        const caps = activation.activationCaps(c);
        if (caps.held.len > 0) for (c.actionList()) |a| {
            if (caps.has(a.cap)) n.verbs.insert(a.verb);
        };
        if (n.kind == .table) if (prism.TableView.fromControl(c)) |tv| {
            var it = table.children(@intCast(i));
            var data: usize = 0;
            while (it.next()) |row| {
                if (table.nodes.items[row].synth != .none) continue;
                table.nodes.items[row].display_row = @intCast(tv.displayRow(prism.DataRow.at(data)).index());
                data += 1;
            }
        };
    }
}

/// The live control whose node key is `key` in the island's own subtree (the projection's resolver: a key is an address, compared and
/// never dereferenced, so a key from a tree since rebuilt resolves to whatever now sits there or to nothing).
fn uiaControl(d: *OwnerDrawData, key: u64) ?*prism.Control {
    if (key == 0) return null;
    return prism.resolveByKey(d.control, null, .{}, @fromBackingInt(@intCast(key)));
}

/// A UI Automation pattern acts on a control (design U3): through `win32_uia_act`, which runs prism's own cap-checked verbs and
/// typed setters with the caps the user's activation presents (`activationCaps`, as the keyboard), then the window syncs and the
/// island repaints, as after a key or a click. The island, even the window, may be gone afterwards: nothing of `d` is read after the sync.
fn uiaAct(ctx: *anyopaque, key: u64, parent_key: u64, index: usize, req: uia.Request) @import("win32_uia_act.zig").Outcome {
    const d: *OwnerDrawData = @ptrCast(@alignCast(ctx));
    const c = uiaControl(d, key) orelse return .unsupported;
    const parent = uiaControl(d, parent_key);
    const caps = activation.activationCaps(c);
    const out = uia.run(req, .{ .control = c, .parent = parent, .index = index }, caps);
    if (out == .done) {
        const win = d.window;
        const hwnd = if (d.uia) |i| i.hwnd else null;
        if (hwnd != null) _ = InvalidateRect(hwnd, null, 1);
        win.sync();
    }
    return out;
}

/// Fragment `SetFocus`: the ring takes the control and the island's window the keyboard (the access key's own move, `mnemonicFocus`).
fn uiaFocus(ctx: *anyopaque, key: u64) bool {
    const d: *OwnerDrawData = @ptrCast(@alignCast(ctx));
    const hwnd = if (d.uia) |i| i.hwnd else return false;
    const win = d.window;
    const ring = win.focus_ring orelse return false;
    if (key == @intFromPtr(d.control)) { // the island's own root takes the window focus even when it is not a ring stop
        _ = ring.focus(d.control);
        _ = SetFocus(hwnd);
        return true;
    }
    const c = uiaControl(d, key) orelse return false;
    if (!ring.focus(c)) return false;
    _ = SetFocus(hwnd);
    _ = InvalidateRect(hwnd, null, 1);
    win.sync();
    return true;
}

/// Register the `PrismOwnerDraw` window class once (CS_HREDRAW|CS_VREDRAW so a resize triggers a full
/// repaint). No class background brush — we clear + paint the whole client area ourselves in WM_PAINT.
fn ensureOwnerDrawClass(hinst: HINSTANCE) void {
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .style = w32.CS_HREDRAW | w32.CS_VREDRAW,
        .lpfnWndProc = ownerDrawProc,
        .hInstance = hinst,
        .hCursor = LoadCursorW(null, @ptrFromInt(w32.IDC_ARROW)),
        .hbrBackground = null, // we own all painting (WM_ERASEBKGND swallowed)
        .lpszClassName = cls_ownerdraw,
    };
    _ = registerClassOnce(wc, &ownerdraw_class_registered);
}

/// The owner-draw child's WndProc: paint the bound control's cell render as a DIB on WM_PAINT; swallow
/// WM_ERASEBKGND (we clear in the paint); route the mouse messages through the island's own `PointerRouter` in island
/// cells (`Window.onIslandPointer`): the click gesture, hover, capture and the wheel. Everything else defaults.
fn ownerDrawProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        w32.WM_ERASEBKGND => return 1, // claim it: our WM_PAINT clears + fills, so no flicker from a default erase
        w32.WM_GETOBJECT => {
            // UI Automation asks the island for its root provider: the island's projected subtree, answered from a snapshot table.
            if (@as(i32, @truncate(lparam)) == com.UiaRootObjectId) {
                if (userData(OwnerDrawData, hwnd)) |d| if (d.uiaIsland(hwnd)) |i| return i.getObject(@bitCast(wparam), lparam);
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_DESTROY => {
            if (userData(OwnerDrawData, hwnd)) |d| d.uiaDisconnect();
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_PAINT => {
            const data = userData(OwnerDrawData, hwnd);
            var ps: PAINTSTRUCT = .{};
            const hdc = BeginPaint(hwnd, &ps);
            defer _ = EndPaint(hwnd, &ps);
            if (data) |d| paintOwnerDraw(hwnd, hdc, d.control, d.window);
            return 0;
        },
        w32.WM_MOUSEMOVE, w32.WM_LBUTTONDOWN, w32.WM_LBUTTONUP, w32.WM_RBUTTONDOWN, w32.WM_RBUTTONUP, w32.WM_MBUTTONDOWN, w32.WM_MBUTTONUP, w32.WM_MOUSEWHEEL, w32.WM_MOUSEHWHEEL, w32.WM_MOUSELEAVE, w32.WM_CAPTURECHANGED => {
            // The island's pointer: island pixels -> island cells (`coords.islandInput`, floor) -> the island's own router, inside the
            // island's layout scope (`coords.routeIsland`), so a relayout since the last paint cannot leave the subtree in host pixels
            // under the pointer. A press no longer activates: the click runs on release over the same cell (the gesture), or the control
            // under it takes the press and holds capture. An unconsumed wheel bubbles to the parent through `DefWindowProcW`.
            if (userData(OwnerDrawData, hwnd)) |d| {
                const win = d.window; // `d` can be freed by the handler (its sync may close the shell this island is in)
                if (win.onIslandPointer(hwnd, d, msg, wparam, lparam)) return 0;
                if (msg == w32.WM_MOUSEWHEEL or msg == w32.WM_MOUSEHWHEEL) {
                    // The parent must not route this wheel back into the island it came from.
                    win.wheel_bubbling = true;
                    defer win.wheel_bubbling = false;
                    return DefWindowProcW(hwnd, msg, wparam, lparam);
                }
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// An owner-draw island HWND's client size, in island pixels.
fn islandClientSize(hwnd: HWND) coords.Size(.island_px) {
    var rc: RECT = undefined;
    _ = GetClientRect(hwnd, &rc);
    return coords.sizeFromExtent(.island_px, rc.right - rc.left, rc.bottom - rc.top);
}

// ── SplitView native mapping — the sash window ──────────────────────────────────────────────────────────

// A SplitView maps to no widget and is not an island: `realize` creates this one child at the control's `VTable.sash` strip and then
// descends into both panes, which realize as whatever they are (LISTBOX, ListView, EDIT, a nested split, a scroll host). The strip is
// a plain window of its own class so it owns its cursor, its capture and its focus without touching the top-level routing. It holds
// no drag arithmetic: pointer and arrow keys go to the control's own `on_pointer_event` / `on_keystroke` (the clamp to min_ratio/min_pane
// is the one every projection uses), and a ratio that moved is applied with the same `relayout` a resize runs. Point translation,
// the cursor, the key map and the move test are `win32_sash.zig`.

/// GWLP_USERDATA payload of a sash window: the SplitView, the owning `Window` (a free WndProc has only the HWND), and whether a
/// drag holds the mouse.
const SashData = struct { control: *prism.Control, window: *Window, dragging: bool = false };

fn ensureSashClass(hinst: HINSTANCE) void {
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .lpfnWndProc = sashProc,
        .hInstance = hinst,
        .hCursor = null, // WM_SETCURSOR picks the resize cursor for the strip's axis
        .hbrBackground = @ptrFromInt(w32.COLOR_BTNFACE + 1), // the panel face: a plain strip, as the OS's own splitters are
        .lpszClassName = cls_sash,
    };
    _ = registerClassOnce(wc, &sash_class_registered);
}

/// One pointer phase to the SplitView, the sash window's `lparam` point (signed client pixels) translated into the split's space.
fn sashForward(d: *SashData, phase: prism.PointerPhase, lparam: LPARAM) bool {
    const sf = d.control.vtable.sash orelse return false;
    const h = d.control.on_pointer_event orelse return false;
    const w = coords.wordsFromLParam(lparam);
    const p = sash_plan.splitPoint(d.control.rect, sf(d.control).rect, w.x, w.y);
    return h(d.control, .{ .phase = phase, .x = p.x, .y = p.y }, .{});
}

fn sashProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    const d = userData(SashData, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
    switch (msg) {
        w32.WM_ERASEBKGND => return d.window.eraseBackground(hwnd, @ptrFromInt(wparam)),
        w32.WM_SETCURSOR => {
            if ((@as(usize, @bitCast(lparam)) & 0xFFFF) != w32.HTCLIENT) return DefWindowProcW(hwnd, msg, wparam, lparam);
            const sf = d.control.vtable.sash orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            _ = SetCursor(LoadCursorById(null, sash_plan.cursorId(sf(d.control).vertical_bar)));
            return 1;
        },
        w32.WM_LBUTTONDOWN => {
            _ = SetFocus(hwnd);
            if (sashForward(d, .down, lparam)) {
                d.dragging = true;
                _ = SetCapture(hwnd); // the release outside the strip (or the window) still arrives
            }
            return 0;
        },
        w32.WM_MOUSEMOVE => {
            if (d.dragging and sashForward(d, .move, lparam)) d.window.settleSashes();
            return 0;
        },
        w32.WM_LBUTTONUP => {
            if (d.dragging) {
                d.dragging = false; // first: ReleaseCapture's WM_CAPTURECHANGED must not read as a taken-away gesture
                _ = sashForward(d, .up, lparam);
                _ = ReleaseCapture();
            }
            return 0;
        },
        w32.WM_CAPTURECHANGED => {
            // The mouse was taken from a live drag (another window grabbed it, a modal loop opened): the control is owed its `up`.
            if (d.dragging) {
                d.dragging = false;
                _ = sashForward(d, .up, 0);
            }
            return 0;
        },
        w32.WM_GETDLGCODE => return w32.DLGC_WANTARROWS,
        w32.WM_KEYDOWN => {
            const ks = sash_plan.keyFor(wparam) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            if (!d.control.keystroke(ks)) return DefWindowProcW(hwnd, msg, wparam, lparam); // the other axis's arrows are not ours
            d.window.settleSashes();
            return 0;
        },
        w32.WM_SETFOCUS, w32.WM_KILLFOCUS => {
            _ = InvalidateRect(hwnd, null, 1); // the focus rectangle comes and goes
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_PAINT => {
            var ps: PAINTSTRUCT = .{};
            const hdc = BeginPaint(hwnd, &ps);
            defer _ = EndPaint(hwnd, &ps);
            if (GetFocus() == hwnd) {
                var rc: RECT = undefined;
                _ = GetClientRect(hwnd, &rc);
                _ = DrawFocusRect(hdc, &rc);
            }
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

// ── ScrollViewer native mapping (`.scrollviewer`) — a scroll-host child window ──────────────────────────

// win32 has no "scrolled panel" class, so the mapping hosts a custom-class child with its OWN frame scrollbars (WS_HSCROLL|WS_VSCROLL)
// and re-parents the ScrollViewer's child subtree under it (`Window.realize`'s `.scrollviewer` branch reuses the Rebar swapped-`self.hwnd`
// recursion). Descendants are real children, so Windows clips them for free and scrolling is `repositionScrollChildren`.

/// A realized LISTBOX's PgUp/PgDn subclass: the proc it replaced and the owning `Window`. In a ScrollViewer shared with other content the
/// LISTBOX is as tall as all its rows, so its native page is the whole list; the hook pages by the host viewport instead
/// (`list_scroll.pageTarget`) and lets every other message, and every list that pages natively, through untouched.
const ListHook = struct { orig: isize, window: *Window };

fn listHookProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    const d = userData(ListHook, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
    if (msg == w32.WM_KEYDOWN and (wparam == w32.VK_PRIOR or wparam == w32.VK_NEXT)) {
        const mods = Window.currentMods();
        if (!mods.ctrl and !mods.alt and d.window.pageList(hwnd, if (wparam == w32.VK_NEXT) .down else .up)) return 0;
    }
    return CallWindowProcW(d.orig, hwnd, msg, wparam, lparam);
}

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
    const wc = WNDCLASSEXW{
        .cbSize = @sizeOf(WNDCLASSEXW),
        .lpfnWndProc = scrollHostProc,
        .hInstance = hinst,
        .hCursor = LoadCursorW(null, @ptrFromInt(w32.IDC_ARROW)),
        .hbrBackground = @ptrFromInt(w32.COLOR_BTNFACE + 1),
        .lpszClassName = cls_scrollhost,
    };
    _ = registerClassOnce(wc, &scrollhost_class_registered);
}

/// The `.scrollviewer` scroll host's WndProc. WM_HSCROLL/WM_VSCROLL here are the window's OWN frame
/// scrollbar (WS_HSCROLL/WS_VSCROLL are STYLES on this HWND, not a child SCROLLBAR-class control), so they
/// arrive HERE directly rather than bubbling to a parent's WM_HSCROLL like the standalone `.scrollbar`
/// kind's `onScrollBarScroll` does. Drives the bound ScrollViewer's offset via `setScroll` (the same
/// reactive path a Signal write uses), commits the resolved position back to the native scrollbar
/// (SetScrollInfo), and repositions every realized child immediately (mirrors the standalone ScrollBar's
/// "push back immediately, don't wait for the next sync tick"). Everything else defaults.
///
/// Unverified on real Windows (win32-only, no host test): the scroll-code arithmetic (LINEUP/DOWN/PAGEUP/DOWN/TOP/BOTTOM -> new nPos)
/// is transcribed from `onScrollBarScroll`'s math for the standalone `.scrollbar` kind.
fn scrollHostProc(hwnd: HWND, msg: UINT, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    // A native child's notification (LBN_SELCHANGE, a click, TVN_*/NM_CUSTOMDRAW, WM_DRAWITEM, a trackbar's WM_HSCROLL, WM_CTLCOLOR*) goes to
    // its immediate parent: this host. A plain window drops it, so hand it up (to the top level, or an outer host that forwards again) and
    // return ITS result: a veto, CDRF_* flags and a brush travel in it. The host's own frame-bar WM_HSCROLL/WM_VSCROLL (lParam 0) stay here.
    if (notify_fwd.forwardsToParent(msg, lparam)) return SendMessageW(GetParent(hwnd), msg, wparam, lparam);
    switch (msg) {
        w32.WM_ERASEBKGND => {
            const d = userData(ScrollHostData, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            return d.window.eraseBackground(hwnd, @ptrFromInt(wparam)); // the panel behind an under-scrolled sliver: the window's colour
        },
        w32.WM_CONTEXTMENU => {
            // Measured on real Windows (verify): a WM_CONTEXTMENU sent to this class does NOT reach its parent through `DefWindowProc`, so a
            // TableView's ListView inside a ScrollViewer would never be asked. Hand it up with its source HWND in wParam intact; the top level
            // answers by that HWND (`onContextMenu`), an outer host forwards again.
            return SendMessageW(GetParent(hwnd), msg, wparam, lparam);
        },
        w32.WM_HSCROLL, w32.WM_VSCROLL => {
            const d = userData(ScrollHostData, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            const sv: *prism.ScrollViewer = @fieldParentPtr("control", d.control);
            const bar: i32 = if (msg == w32.WM_HSCROLL) w32.SB_HORZ else w32.SB_VERT;
            const code: u16 = @truncate(wparam);
            // The drag position is `nTrackPos` (32-bit), not the message's 16-bit HIWORD, which read negative past 32767 px.
            var si = SCROLLINFO{ .fMask = w32.SIF_RANGE_PAGE_POS | w32.SIF_TRACKPOS };
            if (GetScrollInfo(hwnd, bar, &si) == 0) return DefWindowProcW(hwnd, msg, wparam, lparam);
            const line: i32 = d.window.measure_ctx.line_h; // a line of text per SB_LINE*, not one pixel
            const new_pos = win32_scroll.scrollStep(code, si.nTrackPos, .{ .pos = si.nPos, .page = si.nPage, .max = si.nMax }, line);
            const clamped: u16 = std.math.lossyCast(u16, new_pos);
            const new_x: u16 = if (bar == w32.SB_HORZ) clamped else sv.scroll_x;
            const new_y: u16 = if (bar == w32.SB_VERT) clamped else sv.scroll_y;
            sv.setScroll(new_x, new_y); // reactive: clamps + invalidates, the same path a Signal write uses
            var push = SCROLLINFO{ .fMask = w32.SIF_POS, .nPos = clamped };
            _ = SetScrollInfo(hwnd, bar, &push, 1);
            d.window.repositionScrollChildren(hwnd, sv.scroll_x, sv.scroll_y);
            return 0;
        },
        w32.WM_MOUSEWHEEL, w32.WM_MOUSEHWHEEL => {
            // The wheel over a `.scrollviewer` host (or a native child of it that did not take it) scrolls the bound ScrollViewer through
            // its own `on_wheel`: the lines-per-detent setting, the page sentinel and the fractional remainder are the model's, not
            // re-derived here. A moved offset is committed to both native bars and the children repositioned, as a bar drag does.
            const d = userData(ScrollHostData, hwnd) orelse return DefWindowProcW(hwnd, msg, wparam, lparam);
            const sv: *prism.ScrollViewer = @fieldParentPtr("control", d.control);
            // A self-scrolling host (a lone List) has no range to scroll: its LISTBOX owns the wheel, and a wheel that reaches the
            // host is the LISTBOX at a limit, which goes to the host's parent.
            const takes = list_scroll.hostTakesWheel(list_scroll.shapeOf(d.control));
            if (takes) if (ptr.decode(.host_px, msg, wparam, lparam, Window.pointerCtx(hwnd, msg))) |in| {
                if (d.control.on_wheel) |on_wheel| {
                    if (on_wheel(d.control, ptr.wheelEvent(in.wheel))) {
                        var vert = SCROLLINFO{ .fMask = w32.SIF_POS, .nPos = sv.scroll_y };
                        _ = SetScrollInfo(hwnd, w32.SB_VERT, &vert, 1);
                        var horz = SCROLLINFO{ .fMask = w32.SIF_POS, .nPos = sv.scroll_x };
                        _ = SetScrollInfo(hwnd, w32.SB_HORZ, &horz, 1);
                        d.window.repositionScrollChildren(hwnd, sv.scroll_x, sv.scroll_y);
                        return 0;
                    }
                }
            };
            // Not moved (at a limit, or a fraction of a row so far): the parent has its turn, and the top level must not retry this host.
            d.window.wheel_bubbling = true;
            defer d.window.wheel_bubbling = false;
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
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
        .fMask = w32.SIF_RANGE | w32.SIF_PAGE | w32.SIF_POS,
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
fn paintOwnerDraw(hwnd: HWND, hdc: HDC, control: *prism.Control, win: *const Window) void {
    const od_font = odFontFor(dpiForWindow(hwnd));
    var rc: RECT = undefined;
    _ = GetClientRect(hwnd, &rc);
    const px = coords.sizeFromExtent(.island_px, rc.right - rc.left, rc.bottom - rc.top);
    const w_px: u32 = px.w;
    const h_px: u32 = px.h;
    // The window's own look: its theme (the system theme, unless the author set one) over the host colours it last read.
    const th = win32_theme.paintTheme(&win.theme, &win.sys);
    const bg_rgb = win32_theme.backgroundRgb(th, &win.sys);
    // Always clear first (so a smaller-than-rect surface leaves a clean bg, and OOM still looks intentional).
    if (CreateSolidBrush(win32_theme.colorrefFromRgb(bg_rgb))) |brush| {
        _ = FillRect(hdc, &rc, brush);
        _ = DeleteObject(brush);
    }
    if (w_px == 0 or h_px == 0 or @as(usize, w_px) * @as(usize, h_px) > OD_MAX_PX) return;

    const alloc = std.heap.page_allocator;

    // An Image with a bound pixel source shows the SOURCE (integer scale, centred: the same picture the pixel paint draws),
    // not the cell render's alt-text box. The letterbox is the window colour (COLORREF 0x00BBGGRR -> DIB 0x00RRGGBB).
    if (prism.Image.fromControl(control)) |img| if (img.hasSource()) {
        const npix_src = @as(usize, w_px) * @as(usize, h_px);
        const buf = alloc.alloc(u32, npix_src) catch return;
        defer alloc.free(buf);
        if (img.renderSourceInto(buf, w_px, h_px, bg_rgb)) {
            var bmi = BITMAPINFO{ .bmiHeader = .{ .biWidth = @intCast(w_px), .biHeight = -@as(i32, @intCast(h_px)) } };
            _ = SetDIBitsToDevice(hdc, 0, 0, w_px, h_px, 0, 0, 0, h_px, buf.ptr, &bmi, w32.DIB_RGB_COLORS);
            return;
        }
    };

    const grid = coords.islandGrid(px, od_font);
    if (grid.w == 0 or grid.h == 0) return;

    var surface = prism.Surface.init(alloc, grid.w, grid.h) catch return;
    defer surface.deinit(alloc);
    surface.theme = th; // every control in the island reads the window's theme, as it would in the host tree
    th.fillBackground(&surface, .{ .x = 0, .y = 0, .w = grid.w, .h = grid.h }); // an unwritten cell is the theme's bg, not the palette's black
    // An island never takes the OS keyboard itself: its keys arrive at the top-level window's own key path, so a focus cue is lit exactly
    // while that window holds the keyboard (not while another window is active, nor while a native child, an EDIT or the sash, holds it).
    if (userData(OwnerDrawData, hwnd)) |d| surface.host_focused = (GetFocus() == d.window.hwnd);

    // The control's OWN cell render, laid out in island cells; its host-pixel slot survives the paint.
    coords.renderIsland(control, grid, &surface);

    const npix = @as(usize, w_px) * @as(usize, h_px);
    const pixels = alloc.alloc(u32, npix) catch return;
    defer alloc.free(pixels);
    @memset(pixels, bg_rgb); // the window colour behind any edge the grid does not reach
    _ = win32_theme.rasterizeIsland(&surface, pixels, w_px, h_px, od_font, th, &win.sys);

    var bmi = BITMAPINFO{
        .bmiHeader = .{
            .biWidth = @intCast(w_px),
            .biHeight = -@as(i32, @intCast(h_px)), // top-down: our row 0 is the window top
        },
    };
    _ = SetDIBitsToDevice(hdc, 0, 0, w_px, h_px, 0, 0, 0, h_px, pixels.ptr, &bmi, w32.DIB_RGB_COLORS);
}

// ── Incremental tree/table sync messages (commctrl.h) — used by `sync()`'s content diff ─────────────
// Standard commctrl.h literals (same TV_FIRST/LVM_FIRST + offset pattern as the realize-path constants), header-checked.
// LVM_GETITEMCOUNT is also runtime-confirmed by the real-Windows probe below; the incremental diff path itself is not.
var g_list_echo: list_plan.EchoGuard = .{}; // marks the notifications `sync`'s own LB_/CB_ refill + SETCURSEL pushes could raise
var g_mask_char: u16 = 0; // the process's default ES_PASSWORD glyph (`maskChar`), 0 until first probed
var g_edit_echo: list_plan.EchoGuard = .{}; // marks the EN_CHANGE a `SetWindowTextW` push into a TextInput/TextArea EDIT raises synchronously
var g_table_echo: list_plan.EchoGuard = .{}; // marks the LVN_ITEMCHANGED a cursor push (LVM_SETITEMSTATE) raises synchronously
var g_tree_echo: list_plan.EchoGuard = .{}; // marks the notifications our own TVM_DELETEITEM/EXPAND/SELECTITEM pushes raise
const TREE_SYNC_MAX = 512; // pre-order item cap for the in-place diff; over it → full rebuild fallback

/// Compare two NUL-terminated UTF-16 strings for equality (a null pointer compares equal only to null).
fn utf16EqlZ(a: ?[*:0]const u16, b: ?[*:0]const u16) bool {
    const pa = a orelse return b == null;
    const pb = b orelse return false;
    return std.mem.eql(u16, std.mem.sliceTo(pa, 0), std.mem.sliceTo(pb, 0));
}

/// Build a native SysTreeView32 forest from a `.tree` descriptor's flattened depth-tagged nodes. Walks the
/// pre-order list maintaining a parent stack indexed by depth: a node at depth d is inserted under the last
/// node seen at depth d-1 (TVI_ROOT for d=0). An invalid-UTF-8 label is an empty caption (a skip would shift later rows).
///
/// The visible-row index (0-based pre-order position) is stored in TVITEMW.lParam so that
/// TVN_SELCHANGEDW can recover the prism row index directly from `itemNew.lParam` without a
/// separate HTREEITEM→index table. This requires adding TVIF_LPARAM to the mask.
fn populateTree(hwnd: HWND, nodes: []const prism.TreeNodeDesc, selected: usize) void {
    var parents: [TREE_MAX_DEPTH]HTREEITEM = @splat(TVI_ROOT); // a skipped depth level parents under the root, never an undefined handle
    var buf: [512]u16 = undefined;
    var deepest: usize = 0; // the deepest level a parent exists for: a node cannot sit more than one below it
    for (nodes, 0..) |node, row_idx| {
        const d = @min(node.depth, deepest, TREE_MAX_DEPTH - 1);
        const wide = toWideOrEmptyMut(&buf, node.label);
        var item = TVINSERTSTRUCTW{
            .hParent = parents[d],
            .hInsertAfter = TVI_LAST,
            .item = .{
                .mask = w32.TVIF_TEXT | w32.TVIF_CHILDREN | w32.TVIF_LPARAM,
                .pszText = wide,
                .cChildren = if (node.has_children) 1 else 0,
                .lParam = @intCast(row_idx), // row index for TVN_SELCHANGEDW cursor routing
            },
        };
        const h: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(hwnd, w32.TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&item))))));
        // record this node as the parent for the next-deeper level (if any child follows in pre-order)
        deepest = @min(d + 1, TREE_MAX_DEPTH - 1);
        if (d + 1 < TREE_MAX_DEPTH) parents[d + 1] = h;
    }
    openAndSelect(hwnd, nodes, selected);
}

/// Open every branch the model has expanded and select the model cursor's row, as ONE pass over the finished forest in pre-order
/// (a branch can only be opened once its children exist). Our own TVM_EXPAND / TVM_SELECTITEM raise TVN_ITEMEXPANDING /
/// TVN_SELCHANGED synchronously; `g_tree_echo` marks them so they never reach the model as a user's act.
fn openAndSelect(hwnd: HWND, nodes: []const prism.TreeNodeDesc, selected: usize) void {
    g_tree_echo.enter();
    defer g_tree_echo.leave();
    const want = tree_plan.selectionAfterRebuild(selected, nodes.len);
    var pick: HTREEITEM = null;
    var cur: HTREEITEM = nextTreeItem(hwnd, w32.TVGN_ROOT, null);
    var i: usize = 0;
    while (cur != null) : (i += 1) {
        if (tree_plan.isOpen(nodes, i)) _ = SendMessageW(hwnd, w32.TVM_EXPAND, w32.TVE_EXPAND, @bitCast(@intFromPtr(cur)));
        if (want != null and want.? == i) pick = cur;
        cur = nextPreorder(hwnd, cur);
    }
    if (pick != null) _ = SendMessageW(hwnd, w32.TVM_SELECTITEM, w32.TVGN_CARET, @bitCast(@intFromPtr(pick)));
}

/// The item after `cur` in pre-order (its first child, else the next sibling of it or of the nearest ancestor that has one).
fn nextPreorder(hwnd: HWND, cur: HTREEITEM) HTREEITEM {
    if (nextTreeItem(hwnd, w32.TVGN_CHILD, cur)) |child| return child;
    var at = cur;
    while (at != null) {
        if (nextTreeItem(hwnd, w32.TVGN_NEXT, at)) |sib| return sib;
        at = nextTreeItem(hwnd, w32.TVGN_PARENT, at);
    }
    return null;
}

/// Build a native SysListView32 (report mode) from a `.table` descriptor: insert the columns, then a row
/// per data row (subitem 0 = LVM_INSERTITEMW, subitems 1..n = LVM_SETITEMTEXTW), and select `selected`.
fn populateTable(hwnd: HWND, cols: []const prism.ColumnDesc, rows: []const []const []const u8, selected: usize) void {
    const dpi = dpiForWindow(hwnd);
    var buf: [512]u16 = undefined;
    for (cols, 0..) |col, ci| {
        const wide = toWideOrEmptyMut(&buf, col.title);
        var lvc = LVCOLUMNW{
            .mask = w32.LVCF_FMT | w32.LVCF_WIDTH | w32.LVCF_TEXT | w32.LVCF_SUBITEM,
            .fmt = 0, // LVCFMT_LEFT
            .cx = scaleRefPx(@as(i32, @intCast(col.width)) * LV_COL_PX_PER_UNIT, dpi),
            .pszText = wide,
            .iSubItem = @intCast(ci),
        };
        _ = SendMessageW(hwnd, w32.LVM_INSERTCOLUMNW, ci, @bitCast(@intFromPtr(&lvc)));
    }
    for (rows, 0..) |row, ri| {
        // subitem 0 — insert the row with its first cell
        const first: []const u8 = if (row.len != 0) row[0] else "";
        const wide0 = toWideOrEmptyMut(&buf, first);
        var lvi = LVITEMW{ .mask = w32.LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = 0, .pszText = wide0 };
        _ = SendMessageW(hwnd, w32.LVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&lvi)));
        // subitems 1..n — set each remaining column's cell text
        var ci: usize = 1;
        while (ci < cols.len and ci < row.len) : (ci += 1) {
            const wide = toWideOrEmptyMut(&buf, row[ci]);
            var sub = LVITEMW{ .mask = w32.LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = @intCast(ci), .pszText = wide };
            _ = SendMessageW(hwnd, w32.LVM_SETITEMTEXTW, ri, @bitCast(@intFromPtr(&sub)));
        }
    }
    // select the descriptor's selected row (the row cursor) so the native + cell selections agree
    if (rows.len != 0 and selected < rows.len) {
        var st = LVITEMW{ .state = w32.LVIS_SELECTED | w32.LVIS_FOCUSED, .stateMask = w32.LVIS_SELECTED | w32.LVIS_FOCUSED };
        _ = SendMessageW(hwnd, w32.LVM_SETITEMSTATE, selected, @bitCast(@intFromPtr(&st)));
    }
}

/// Delete the whole forest and rebuild it from `nodes` (the structural-change fallback for `syncTree`).
/// TVM_DELETEITEM with a NULL hItem removes every item; `populateTree` then re-inserts the new forest.
fn rebuildTree(hwnd: HWND, nodes: []const prism.TreeNodeDesc, selected: usize) void {
    g_tree_echo.enter(); // deleting the selected item reports a selection change (no item); it is not the user's
    _ = SendMessageW(hwnd, w32.TVM_DELETEITEM, 0, 0); // NULL hItem ⇒ delete ALL items
    g_tree_echo.leave();
    populateTree(hwnd, nodes, selected); // re-opens the expanded branches and re-selects the model cursor, echo-suppressed
}

/// `rebuildTree`, then record the row it selected as the last-pushed cursor (`WidgetEntry.sel_pushed`).
fn rebuildTracked(hwnd: HWND, nodes: []const prism.TreeNodeDesc, selected: usize, pushed: *?usize) void {
    rebuildTree(hwnd, nodes, selected);
    pushed.* = tree_plan.selectionAfterRebuild(selected, nodes.len);
}

/// Incrementally reconcile a realized SysTreeView32 with the model's flattened `nodes` (the `sync()` diff).
/// A native tree carries OS-owned state we must NOT clobber on a content tick — the selection, the focus,
/// and each branch's expand/collapse. So when the STRUCTURE is unchanged (same pre-order count + identical
/// per-node depth) we update only the labels that actually changed, in place (TVM_SETITEMW) — selection and
/// expansion survive untouched, and an unchanged label costs no redraw. A structural change (count or depth
/// differs, or the tree exceeds `TREE_SYNC_MAX`) falls back to `rebuildTree` (the prior clear+repopulate),
/// which is correct if heavier, and re-opens the expanded branches and re-selects the model cursor (`selected`) without echoing the
/// selection change back as a user event (01M8SVY7H). An unchanged shape pushes the cursor only when the app moved it off what was last pushed (01M8SF097).
fn syncTree(hwnd: HWND, nodes: []const prism.TreeNodeDesc, selected: usize, pushed: *?usize) void {
    // Collect the live items in pre-order with their depth (a child has depth = parent+1), via TVGN_*.
    var items: [TREE_SYNC_MAX]HTREEITEM = undefined;
    var depths: [TREE_SYNC_MAX]u16 = undefined;
    var n: usize = 0;
    var cur: HTREEITEM = nextTreeItem(hwnd, w32.TVGN_ROOT, null);
    var depth: u16 = 0;
    while (cur != null) {
        if (n >= TREE_SYNC_MAX) return rebuildTracked(hwnd, nodes, selected, pushed); // too large for the in-place path
        items[n] = cur;
        depths[n] = depth;
        n += 1;
        if (nextTreeItem(hwnd, w32.TVGN_CHILD, cur)) |child| {
            cur = child;
            depth += 1;
            continue;
        }
        // No child: advance to the next sibling, climbing to a parent's sibling when a subtree ends.
        while (true) {
            if (nextTreeItem(hwnd, w32.TVGN_NEXT, cur)) |sib| {
                cur = sib;
                break;
            }
            const par = nextTreeItem(hwnd, w32.TVGN_PARENT, cur) orelse {
                cur = null;
                break;
            };
            cur = par;
            depth -|= 1;
        }
    }
    // Structural match? Count + every depth must agree (depth clamped the same way `populateTree` clamps).
    if (n != nodes.len) return rebuildTracked(hwnd, nodes, selected, pushed);
    var deepest: usize = 0; // the same clamp `populateTree` applies
    for (nodes, 0..) |node, i| {
        const d = @min(node.depth, deepest, TREE_MAX_DEPTH - 1);
        if (depths[i] != d) return rebuildTracked(hwnd, nodes, selected, pushed);
        deepest = @min(d + 1, TREE_MAX_DEPTH - 1);
    }
    // Same shape: update only the labels that changed, preserving selection + expansion.
    var buf: [512]u16 = undefined;
    var read: [512]u16 = undefined;
    for (nodes, 0..) |node, i| {
        const wide = toWideOrEmptyMut(&buf, node.label);
        var get = TVITEMW{ .mask = w32.TVIF_TEXT | w32.TVIF_HANDLE, .hItem = items[i], .pszText = @ptrCast(&read), .cchTextMax = read.len };
        _ = SendMessageW(hwnd, w32.TVM_GETITEMW, 0, @bitCast(@intFromPtr(&get)));
        if (utf16EqlZ(get.pszText, wide)) continue; // unchanged ⇒ no redraw
        var set = TVITEMW{ .mask = w32.TVIF_TEXT | w32.TVIF_HANDLE, .hItem = items[i], .pszText = wide };
        _ = SendMessageW(hwnd, w32.TVM_SETITEMW, 0, @bitCast(@intFromPtr(&set)));
    }
    // The cursor the APP moved (`setCursor`, a bound Signal) reaches the native selection; one unchanged since the last push is left alone.
    if (list_plan.cursorToPush(selected, nodes.len, pushed.*)) |row| {
        g_tree_echo.enter(); // TVN_SELCHANGED (and any TVN_ITEMEXPANDING a reveal raises) is ours, not the user's
        defer g_tree_echo.leave();
        _ = SendMessageW(hwnd, w32.TVM_SELECTITEM, w32.TVGN_CARET, @bitCast(@intFromPtr(items[row])));
        pushed.* = row;
    }
}

/// One TVM_GETNEXTITEM navigation step: returns the item in `rel` (TVGN_*) relationship to `from` (null
/// for TVGN_ROOT), or null when there is none. Centralizes the LRESULT→HTREEITEM cast used by the walk.
fn nextTreeItem(hwnd: HWND, rel: WPARAM, from: HTREEITEM) HTREEITEM {
    const r = SendMessageW(hwnd, w32.TVM_GETNEXTITEM, rel, @bitCast(@intFromPtr(from)));
    if (r == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(r)));
}

/// Incrementally reconcile a realized SysListView32 (report mode) with the model's `rows` (the `sync()`
/// diff). A listview's rows are flat, so this is a clean three-phase delta: UPDATE overlapping rows
/// cell-by-cell (read each cell with LVM_GETITEMTEXTW, push only the ones that changed), INSERT the new
/// trailing rows (mirrors `populateTable`'s row loop), and DELETE the removed trailing rows from the end.
/// Columns are set once at realize and not re-diffed here (a column-schema change needs a structural rebuild).
/// The row cursor the APP moved (`setRowCursor`, a bound Signal) is pushed (LVIS_SELECTED|FOCUSED + LVM_ENSUREVISIBLE) under `g_table_echo`;
/// one unchanged since the last push (`pushed`) is left to the OS, so a user's own click is never fought (01M8SF097).
fn syncTable(hwnd: HWND, cols: []const prism.ColumnDesc, rows: []const []const []const u8, selected: usize, pushed: *?usize) void {
    const raw = SendMessageW(hwnd, w32.LVM_GETITEMCOUNT, 0, 0);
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
            const wide = toWideOrEmptyMut(&buf, cell);
            var get = LVITEMW{ .iSubItem = @intCast(ci), .pszText = @ptrCast(&read), .cchTextMax = read.len };
            _ = SendMessageW(hwnd, w32.LVM_GETITEMTEXTW, ri, @bitCast(@intFromPtr(&get)));
            if (utf16EqlZ(get.pszText, wide)) continue;
            var set = LVITEMW{ .mask = w32.LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = @intCast(ci), .pszText = wide };
            _ = SendMessageW(hwnd, w32.LVM_SETITEMTEXTW, ri, @bitCast(@intFromPtr(&set)));
        }
    }
    // INSERT — new trailing rows (mirrors populateTable's per-row insert + subitem fill).
    ri = old_count;
    while (ri < new_count) : (ri += 1) {
        const row = rows[ri];
        const first: []const u8 = if (row.len != 0) row[0] else "";
        const wide0 = toWideOrEmptyMut(&buf, first);
        var lvi = LVITEMW{ .mask = w32.LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = 0, .pszText = wide0 };
        _ = SendMessageW(hwnd, w32.LVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&lvi)));
        var ci: usize = 1;
        while (ci < cols.len and ci < row.len) : (ci += 1) {
            const wide = toWideOrEmptyMut(&buf, row[ci]);
            var sub = LVITEMW{ .mask = w32.LVIF_TEXT, .iItem = @intCast(ri), .iSubItem = @intCast(ci), .pszText = wide };
            _ = SendMessageW(hwnd, w32.LVM_SETITEMTEXTW, ri, @bitCast(@intFromPtr(&sub)));
        }
    }
    // DELETE — removed trailing rows, from the end (so earlier indices stay stable during the loop).
    var k = old_count;
    while (k > new_count) : (k -= 1) {
        _ = SendMessageW(hwnd, w32.LVM_DELETEITEM, k - 1, 0);
    }
    pushed.* = list_plan.pushedAfterRows(pushed.*, new_count); // a deleted selected row is no longer selected natively
    if (list_plan.cursorToPush(selected, new_count, pushed.*)) |row| {
        g_table_echo.enter(); // the LVN_ITEMCHANGEDs (old row deselected, new one selected) are ours, not the user's
        defer g_table_echo.leave();
        var st = LVITEMW{ .state = w32.LVIS_SELECTED | w32.LVIS_FOCUSED, .stateMask = w32.LVIS_SELECTED | w32.LVIS_FOCUSED };
        _ = SendMessageW(hwnd, w32.LVM_SETITEMSTATE, row, @bitCast(@intFromPtr(&st)));
        _ = SendMessageW(hwnd, w32.LVM_ENSUREVISIBLE, row, 0);
        pushed.* = row;
    }
}

/// Populate a ToolbarWindow32 with text-only push buttons from a slice of labels (one per child).
/// Each non-empty label becomes a TBBUTTON with `idCommand = base_id + n` (n = its index among the non-empty labels) so WM_COMMAND routes
/// clicks back to the right prism child. Empty labels are skipped (composites / no widget mapping).
/// TB_BUTTONSTRUCTSIZE MUST precede TB_ADDBUTTONSW (gives comctl32 the struct size). Best-effort:
/// a label of any length is shown whole; invalid UTF-8 gives an empty caption.
/// ToolbarWindow32 parses `&` (no TBSTYLE_NOPREFIX): each label goes through `mnemonic.toNative` with its button's flag (`buttons[i]`
/// parallel to `labels`; a button past the slice is literal), so USER32 shows what the cell and pixel looks show.
/// Returns the count of buttons actually added (≤ labels.len, capped at MAX_TB_REALIZE_BUTTONS).
fn populateToolbar(hwnd: HWND, labels: []const []const u8, buttons: []const *prism.Control, base_id: i32) usize {
    // TB_BUTTONSTRUCTSIZE tells comctl32 the size of TBBUTTON (required before TB_ADDBUTTONSW).
    _ = SendMessageW(hwnd, w32.TB_BUTTONSTRUCTSIZE, @sizeOf(TBBUTTON), 0);
    var btns: [MAX_TB_REALIZE_BUTTONS]TBBUTTON = undefined;
    var n: usize = 0;
    // For text-only buttons we set iString to the literal UTF-16 pointer (TB_ADDSTRING alternative).
    // Use a static buffer per button; TB_ADDBUTTONSW reads the pointers synchronously (safe on-stack).
    var label_bufs: [MAX_TB_REALIZE_BUTTONS][256]u16 = undefined;
    var label_heap: [MAX_TB_REALIZE_BUTTONS]?[]u16 = @splat(null); // a label past the stack buffer is converted whole on the heap
    defer for (label_heap) |h| if (h) |m| std.heap.page_allocator.free(m);
    const cap = @min(labels.len, MAX_TB_REALIZE_BUTTONS);
    for (labels[0..cap], 0..) |label, li| {
        if (label.len == 0) continue; // skip blanks (composite children with no widget text)
        var native_buf: [prism.mnemonic.native_cap]u8 = undefined;
        const marked = li < buttons.len and buttons[li].mnemonics;
        const text = nativeLabel(&native_buf, marked, label);
        defer text.deinit();
        const wide = wide_mod.Wide.initOrEmpty(&label_bufs[n], text.s, std.heap.page_allocator) catch blk: { // invalid UTF-8 is already an empty caption; no memory: the same
            label_bufs[n][0] = 0;
            break :blk wide_mod.Wide{ .z = label_bufs[n][0..0 :0] };
        };
        label_heap[n] = wide.heap;
        btns[n] = TBBUTTON{
            .idCommand = base_id + @as(i32, @intCast(n)),
            .iString = @bitCast(@intFromPtr(wide.z.ptr)), // cast *u16 → isize for iString
        };
        n += 1;
    }
    if (n == 0) return 0;
    _ = SendMessageW(hwnd, w32.TB_ADDBUTTONSW, n, @bitCast(@intFromPtr(&btns)));
    return n;
}

/// Insert one realized child ToolBar `toolbar` into `rebar` as a REBARBANDINFOW band captioned `caption` (the band label; empty = none). The band
/// embeds the toolbar as `hwndChild`; the rebar auto-sizes it. Best-effort. `RB_INSERTBAND_W` must be the W message id (see its definition),
/// or captions render as mojibake.
fn insertRebarBand(rebar: HWND, toolbar: HWND, caption: []const u8, dpi: u16) void {
    var lbl_buf: [128]u16 = undefined;
    var band = REBARBANDINFOW{
        .fMask = w32.RBIM_STYLE | w32.RBIM_CHILD | w32.RBIM_CHILDSIZE | w32.RBIM_SIZE,
        .fStyle = w32.RBBS_CHILDEDGE | w32.RBBS_GRIPPERALWAYS,
        .hwndChild = toolbar,
        .cxMinChild = 0, // let the toolbar set its own minimum
        .cyMinChild = @intCast(scaleRefPx(24, dpi)), // a default height at the reference dpi, not measured from the toolbar HWND
        .cx = @intCast(scaleRefPx(200, dpi)), // initial ideal width in px at the reference dpi (user-resizable by the gripper)
    };
    // Set band caption if the label is non-empty.
    if (caption.len > 0) {
        if (toWideMut(&lbl_buf, caption)) |wide| {
            band.fMask |= w32.RBIM_TEXT;
            band.lpText = wide;
            band.cch = @intCast(std.mem.len(wide));
        } else |_| {}
    }
    // Append (wParam = 0xFFFFFFFF = append at end).
    _ = SendMessageW(rebar, w32.RB_INSERTBAND_W, 0xFFFFFFFF, @bitCast(@intFromPtr(&band)));
}

/// The EDIT's live text as UTF-8, sized from `GetWindowTextLengthW` (inline when it fits, an allocation when not; the caller
/// `deinit`s with `page_allocator`). null when the read fails or the text is not valid UTF-16.
fn readEditText(hwnd: HWND) ?wide_mod.Narrow {
    var wstack: [512]u16 = undefined;
    const len = GetWindowTextLengthW(hwnd);
    if (len < 0) return null;
    const units: usize = @intCast(len);
    const gpa = std.heap.page_allocator;
    const heap: ?[]u16 = if (units + 1 > wstack.len) gpa.alloc(u16, units + 1) catch return null else null;
    defer if (heap) |h| gpa.free(h);
    const buf: []u16 = heap orelse &wstack;
    const got = GetWindowTextW(hwnd, buf.ptr, @intCast(buf.len)); // copies at most `units` (the text may have shrunk since)
    if (got < 0) return null;
    return wide_mod.Narrow.init(buf[0..@intCast(got)], gpa) catch null;
}

/// `text` in LF form: itself when it has no `\r\n`, else a normalised copy (in `scratch`, or allocated when longer).
const LfView = struct {
    s: []const u8,
    heap: ?[]u8 = null,

    fn deinit(self: LfView, gpa: std.mem.Allocator) void {
        if (self.heap) |h| gpa.free(h);
    }
};

/// Null on OOM.
fn lfView(text: []const u8, scratch: []u8, gpa: std.mem.Allocator) ?LfView {
    if (std.mem.find(u8, text, "\r\n") == null) return .{ .s = text };
    const heap: ?[]u8 = if (text.len > scratch.len) (gpa.alloc(u8, text.len) catch return null) else null;
    const dst: []u8 = heap orelse scratch;
    @memcpy(dst[0..text.len], text);
    return .{ .s = edit_plan.crlfToLf(dst[0..text.len]), .heap = heap };
}

/// A `.textarea`'s model text (LF) as the EDIT holds it (CRLF), through the module scratch: the ONE conversion both the realize
/// caption and `sync`'s push use. Null on OOM; `deinit` it with the page allocator.
fn textareaCrlf(lf: []const u8) ?edit_plan.Crlf {
    return edit_plan.Crlf.init(&textarea_crlf_buf, lf, std.heap.page_allocator) catch null;
}

/// True when the EDIT's text differs from `shown` (the model's push): a read failure counts as "push". A `.textarea` compares in LF
/// (its EDIT holds CRLF, the model speaks LF); an out-of-memory comparison also counts as "push".
fn editNeedsPush(hwnd: HWND, kind: prism.WidgetKind, shown: []const u8) bool {
    const text = readEditText(hwnd) orelse return true;
    defer text.deinit(std.heap.page_allocator);
    if (kind != .textarea) return edit_plan.needsPush(text.text(), shown);
    var s1: [1536]u8 = undefined;
    var s2: [1536]u8 = undefined;
    const gpa = std.heap.page_allocator;
    const native_lf = lfView(text.text(), &s1, gpa) orelse return true;
    defer native_lf.deinit(gpa);
    const shown_lf = lfView(shown, &s2, gpa) orelse return true;
    defer shown_lf.deinit(gpa);
    return edit_plan.needsPush(native_lf.s, shown_lf.s);
}

/// The glyph a created-ES_PASSWORD EDIT draws in this process, probed once with a hidden masked EDIT under `parent` (a field
/// created unmasked has no mask char to read, and the comctl32 manifest, hence v5 '*' vs v6 bullet, is per process).
fn maskChar(parent: HWND, hinst: HINSTANCE) u16 {
    if (g_mask_char != 0) return g_mask_char;
    var reply: usize = 0;
    const probe = CreateWindowExW(0, cls_edit, std.unicode.utf8ToUtf16LeStringLiteral("").ptr, w32.WS_CHILD | w32.ES_PASSWORD, 0, 0, 0, 0, parent, null, hinst, null);
    if (probe != null) {
        reply = @bitCast(SendMessageW(probe, w32.EM_GETPASSWORDCHAR, 0, 0));
        _ = DestroyWindow(probe);
    }
    g_mask_char = edit_plan.defaultMaskChar(reply);
    return g_mask_char;
}

/// Select the model's day in a month calendar (`MCM_SETCURSEL`, which shows that month and sends no notification). The control always has a
/// selection, so a model with no day shows the month's first (`win32_realize.calendarSelection`).
fn pushCalendar(h: HWND, date: prism.NativeWidget.Date) void {
    const d = realize_plan.calendarSelection(date);
    var st = SYSTEMTIME{ .wYear = d.year, .wMonth = d.month, .wDay = d.day };
    _ = SendMessageW(h, w32.MCM_SETCURSEL, 0, @bitCast(@intFromPtr(&st)));
}

/// The picker's current value as `DTM_GETSYSTEMTIME` answers it: GDT_VALID (0) with the time filled in, or GDT_NONE (1).
fn pickerGet(h: HWND, st: *SYSTEMTIME) u32 {
    return @truncate(@as(usize, @bitCast(SendMessageW(h, w32.DTM_GETSYSTEMTIME, 0, @bitCast(@intFromPtr(st))))));
}

/// Show the model's date in a date picker, or its "none" (the control's own box cleared). A date the control cannot hold leaves it as it was.
/// Skipped when the control already shows it: setting it again would interrupt the user's typing in a field. `DTM_SETSYSTEMTIME` sends no
/// `DTN_DATETIMECHANGE` (observed), so there is no echo to guard; one that did would write the model's own value back through its setters.
fn pushDatePicker(h: HWND, date: prism.NativeWidget.Date) void {
    const want = realize_plan.pickerDate(date) orelse return;
    var cur = SYSTEMTIME{};
    const flag = pickerGet(h, &cur);
    switch (want) {
        .none => if (flag != w32.GDT_NONE) {
            _ = SendMessageW(h, w32.DTM_SETSYSTEMTIME, w32.GDT_NONE, 0);
        },
        .set => |d| if (flag != w32.GDT_VALID or cur.wYear != d.year or cur.wMonth != d.month or cur.wDay != d.day) {
            var st = SYSTEMTIME{ .wYear = d.year, .wMonth = d.month, .wDay = d.day };
            _ = SendMessageW(h, w32.DTM_SETSYSTEMTIME, w32.GDT_VALID, @bitCast(@intFromPtr(&st)));
        },
    }
}

/// Show the model's time of day in a time picker (on the fixed date `realize_plan.time_picker_date`, which the model does not carry).
fn pushTimePicker(h: HWND, t: anytype) void {
    var cur = SYSTEMTIME{};
    const flag = pickerGet(h, &cur);
    if (flag == w32.GDT_VALID and cur.wHour == t.hour and cur.wMinute == t.minute) return;
    const d = realize_plan.time_picker_date;
    var st = SYSTEMTIME{ .wYear = d.year, .wMonth = d.month, .wDay = d.day, .wHour = t.hour, .wMinute = t.minute };
    _ = SendMessageW(h, w32.DTM_SETSYSTEMTIME, w32.GDT_VALID, @bitCast(@intFromPtr(&st)));
}

extern "kernel32" fn GetLocaleInfoEx(?[*:0]const u16, u32, ?[*]u16, i32) callconv(.winapi) i32;
const LOCALE_SSHORTTIME: u32 = 0x79; // the locale's short time format picture: hours and minutes, 12 or 24-hour as the locale has it
const LOCALE_NAME_USER_DEFAULT: ?[*:0]const u16 = null;

/// The format a time picker shows: the user's locale's short time (`LOCALE_SSHORTTIME`: minute resolution, 12 or 24-hour as the locale has it,
/// the same picture syntax `DTM_SETFORMATW` takes), or 24-hour `HH:mm` when the locale gives none. Read when a window realizes or re-probes.
fn timePickerFormat(buf: *[80]u16) [*:0]const u16 {
    const n = GetLocaleInfoEx(LOCALE_NAME_USER_DEFAULT, LOCALE_SSHORTTIME, buf, buf.len);
    if (n > 1 and n <= buf.len) return @ptrCast(buf);
    const fallback = std.unicode.utf8ToUtf16LeStringLiteral("HH:mm");
    @memcpy(buf[0..6], fallback[0..6]);
    return @ptrCast(buf);
}

fn setTimePickerFormat(h: HWND) void {
    var fb: [80]u16 = undefined;
    _ = SendMessageW(h, w32.DTM_SETFORMATW, 0, @bitCast(@intFromPtr(timePickerFormat(&fb))));
}

/// The size a `kind` picker (date or time) realized under `parent` with `font` draws its one line in: the larger of `DTM_GETIDEALSIZE` on a
/// hidden probe in its visual style and on one unthemed (a dark theme realizes it unthemed). Probes are destroyed before returning. Null when a
/// probe fails (the control measures its text grid). A function of the font, the DPI, the locale's date format and the comctl32 version.
fn pickerMin(kind: prism.WidgetKind, parent: HWND, hinst: HINSTANCE, font: HFONT) ?prism.DateTimeMin {
    var best: ?prism.DateTimeMin = null;
    // A date picker is probed with and without its none box (`allow_none` is the control's, so the slot fits either).
    const nones: []const bool = if (kind == .datepicker) &.{ false, true } else &.{false};
    for ([_]bool{ false, true }) |classic| for (nones) |none| {
        const style = (mappedClass(kind)[1] & ~w32.WS_VISIBLE) | (if (none) w32.DTS_SHOWNONE else 0);
        const probe = CreateWindowExW(0, cls_datetime, std.unicode.utf8ToUtf16LeStringLiteral(""), style, 0, 0, 0, 0, parent, null, hinst, null);
        if (probe == null) return null;
        defer _ = DestroyWindow(probe);
        if (kind == .timepicker) setTimePickerFormat(probe);
        if (classic) _ = SetWindowTheme(probe, std.unicode.utf8ToUtf16LeStringLiteral(""), std.unicode.utf8ToUtf16LeStringLiteral(""));
        if (font) |f| _ = SendMessageW(probe, w32.WM_SETFONT, @intFromPtr(f), 0);
        var sz = SIZE{ .cx = 0, .cy = 0 };
        if (SendMessageW(probe, w32.DTM_GETIDEALSIZE, 0, @bitCast(@intFromPtr(&sz))) == 0) return null;
        if (sz.cx <= 0 or sz.cy <= 0) return null;
        const got = prism.DateTimeMin{ .w = @intCast(sz.cx), .h = @intCast(sz.cy) };
        best = if (best) |b| .{ .w = @max(b.w, got.w), .h = @max(b.h, got.h) } else got;
    };
    return best;
}

// ── an accessible name for a native control that Windows derives none for ──────────────────────────────────────────────────────────────────
// UI Automation's provider for a `SysDateTimePick32` / `SysMonthCal32` names it from the nearest preceding STATIC in z-order, never from its window text
// (measured: `SetWindowTextW` changes nothing). A control with a prism `name` (and no label before it) is named through the MSAA property service:
// `IAccPropServices::SetHwndPropStr(PROPID_ACC_NAME)`, which the OS's own proxy answers from. Nothing of prism's is a provider here.
const IID_IAccPropServices = com.guid("6e26e776-04f0-495d-80e4-3330352e3169");
const CLSID_AccPropServices = com.guid("b5f8350b-0548-48b1-a6ee-88bd00b4a5e7");
const PROPID_ACC_NAME = com.guid("608d3df8-8128-4aa7-a428-f55e49267291");
const AccPropServices = extern struct {
    vtbl: *const extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*AccPropServices) callconv(.winapi) u32,
        SetPropValue: *const anyopaque,
        SetPropServer: *const anyopaque,
        ClearProps: *const anyopaque,
        SetHwndProp: *const fn (*AccPropServices, HWND, u32, u32, *const com.GUID, com.VARIANT) callconv(.winapi) i32,
        SetHwndPropStr: *const fn (*AccPropServices, HWND, u32, u32, *const com.GUID, [*:0]const u16) callconv(.winapi) i32,
        SetHwndPropServer: *const anyopaque,
        ClearHwndProps: *const fn (*AccPropServices, HWND, u32, u32, [*]const com.GUID, u32) callconv(.winapi) i32,
    },
};
const OBJID_CLIENT: u32 = 0xFFFFFFFC;
const PROPID_ACC_ROLE = com.guid("cb905ff2-7bd1-4c05-b3c8-e6c241364d70");
const ROLE_SYSTEM_SEPARATOR: i32 = 0x15;

/// Tell Windows' own accessibility proxy that the etched STATIC `h` is a separator (MSAA role), not the graphic it would otherwise report.
fn setSeparatorRole(h: HWND) void {
    const raw_svc = com.createInstance(&CLSID_AccPropServices, &IID_IAccPropServices) orelse return;
    const svc: *AccPropServices = @ptrCast(@alignCast(raw_svc));
    defer _ = svc.vtbl.Release(svc);
    _ = svc.vtbl.SetHwndProp(svc, h, OBJID_CLIENT, 0, &PROPID_ACC_ROLE, com.VARIANT.int(ROLE_SYSTEM_SEPARATOR));
}

/// Give `h` the accessible name `c` carries (`semanticName`, else `name`, `&` stripped for a marked one) through Windows' own UI Automation provider,
/// or take a name away when the control has none. Re-run on every push of the control.
fn setAccessibleName(h: HWND, c: *const prism.Control) void {
    const raw: []const u8 = if (c.vtable.semanticName) |sn| sn(c) else c.name;
    var nb: [prism.mnemonic.display_cap]u8 = undefined;
    // The name the projection emits: a marked label stripped whole (a scratch sized to `strippedLen` past the cap, as `projection.openLong` does).
    var long: ?[]u8 = null;
    defer if (long) |l| std.heap.page_allocator.free(l);
    const name: []const u8 = if (!prism.mnemonic.Spans.applies(raw, c.mnemonics)) raw else if (prism.mnemonic.strippedLen(raw) <= prism.mnemonic.display_cap) prism.mnemonic.display(&nb, raw, true).text else blk: {
        const l = std.heap.page_allocator.alloc(u8, prism.mnemonic.strippedLen(raw)) catch break :blk prism.mnemonic.display(&nb, raw, true).text;
        long = l;
        break :blk prism.mnemonic.stripInto(l, raw);
    };
    const raw_svc = com.createInstance(&CLSID_AccPropServices, &IID_IAccPropServices) orelse return;
    const svc: *AccPropServices = @ptrCast(@alignCast(raw_svc));
    defer _ = svc.vtbl.Release(svc);
    if (name.len == 0) {
        // A rule has no name, and Windows would give it its nearest preceding label's text (measured): an explicit empty name stops that.
        if (c.nativeWidget()) |nw| if (nw.kind() == .separator) {
            _ = svc.vtbl.SetHwndPropStr(svc, h, OBJID_CLIENT, 0, &PROPID_ACC_NAME, std.unicode.utf8ToUtf16LeStringLiteral(""));
            return;
        };
        _ = svc.vtbl.ClearHwndProps(svc, h, OBJID_CLIENT, 0, @ptrCast(&PROPID_ACC_NAME), 1);
        return;
    }
    var wb: [512]u16 = undefined;
    const w = wide_mod.Wide.init(&wb, name, std.heap.page_allocator) catch return;
    defer w.deinit(std.heap.page_allocator);
    _ = svc.vtbl.SetHwndPropStr(svc, h, OBJID_CLIENT, 0, &PROPID_ACC_NAME, w.z.ptr);
}

/// The room a `.calendar` realized under `parent` with `font` needs for one month: the larger of what `MCM_GETMINREQRECT` answers on a hidden
/// probe in its visual style and on one unthemed (the classic look a dark theme or a style colour gives it is a different size, so the slot
/// fits either; the HWND itself takes the live control's size, `extentOf`). Probes are destroyed before returning. Null when a probe fails,
/// which leaves `Calendar` measuring its text grid. The size is a function of the font, the DPI and the comctl32 version, none of which the
/// static `PixelMetrics` know.
fn calendarMin(parent: HWND, hinst: HINSTANCE, font: HFONT) ?prism.CalendarMin {
    var best: ?prism.CalendarMin = null;
    for ([_]bool{ false, true }) |classic| {
        const probe = CreateWindowExW(0, cls_monthcal, std.unicode.utf8ToUtf16LeStringLiteral(""), mappedClass(.calendar)[1] & ~w32.WS_VISIBLE, 0, 0, 0, 0, parent, null, hinst, null);
        if (probe == null) return null;
        defer _ = DestroyWindow(probe);
        if (classic) _ = SetWindowTheme(probe, std.unicode.utf8ToUtf16LeStringLiteral(""), std.unicode.utf8ToUtf16LeStringLiteral(""));
        if (font) |f| _ = SendMessageW(probe, w32.WM_SETFONT, @intFromPtr(f), 0);
        var rc = RECT{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        if (SendMessageW(probe, w32.MCM_GETMINREQRECT, 0, @bitCast(@intFromPtr(&rc))) == 0) return null;
        if (rc.right <= rc.left or rc.bottom <= rc.top) return null;
        const got = prism.CalendarMin{ .w = @intCast(rc.right - rc.left), .h = @intCast(rc.bottom - rc.top) };
        best = if (best) |b| .{ .w = @max(b.w, got.w), .h = @max(b.h, got.h) } else got;
    }
    return best;
}

/// The display-rect inset a `.tab` realized under `parent` with `font` will have (`TCM_ADJUSTRECT` on a hidden one-tab probe of
/// the same class and style, destroyed before returning), or null when the probe fails, which keeps `TabControl`'s estimate. The
/// inset is a function of the comctl32 version, the theme, the font and the DPI, none of which the static `PixelMetrics` know:
/// measured on Windows 2026-12-03 it was 4/22/4/4 at 96 dpi (the estimate: 3 px frame, 17 px strip) and 4/38/4/4 at 216 dpi.
fn tabDisplayInset(parent: HWND, hinst: HINSTANCE, font: HFONT) ?prism.TabDisplayInset {
    const probe = CreateWindowExW(0, cls_tab, std.unicode.utf8ToUtf16LeStringLiteral(""), mappedClass(.tab)[1] & ~w32.WS_VISIBLE, 0, 0, tab_page.probe_w, tab_page.probe_h, parent, null, hinst, null);
    if (probe == null) return null;
    defer _ = DestroyWindow(probe);
    if (font) |f| _ = SendMessageW(probe, w32.WM_SETFONT, @intFromPtr(f), 0);
    var title = [_:0]u16{ 'A', 'g' };
    var item = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = &title };
    if (SendMessageW(probe, w32.TCM_INSERTITEMW, 0, @bitCast(@intFromPtr(&item))) < 0) return null;
    var rc = RECT{ .left = 0, .top = 0, .right = tab_page.probe_w, .bottom = tab_page.probe_h };
    _ = SendMessageW(probe, w32.TCM_ADJUSTRECT, 0, @bitCast(@intFromPtr(&rc)));
    return tab_page.insetFromAdjusted(rc.left, rc.top, rc.right, rc.bottom);
}

/// Map a `WidgetKind` to its USER32 window class + style. A `switch` with NO `else` arm: this is the
/// native projection's exhaustiveness guard — a future `WidgetKind` variant that nobody maps here is a
/// COMPILE error on the Windows cross-build (the only gate on this path), never a silent blank widget. The
/// realize-time population switch (checked/value/items/tree_nodes/…) is likewise else-less for the same
/// reason. Returns `{ class_name, style_dword }`.
fn mappedClass(kind: prism.WidgetKind) struct { [*:0]const u16, DWORD } {
    return switch (kind) {
        .label => .{ cls_static, w32.WS_CHILD | w32.WS_VISIBLE | w32.SS_LEFT },
        .button => .{ cls_button, w32.WS_CHILD | w32.WS_VISIBLE | w32.BS_PUSHBUTTON },
        .checkbox => .{ cls_button, w32.WS_CHILD | w32.WS_VISIBLE | w32.BS_AUTOCHECKBOX },
        .edit => .{ cls_edit, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_BORDER | w32.ES_LEFT | w32.ES_AUTOHSCROLL },
        // A multi-line EDIT: the SAME "EDIT" class as `.edit`, distinguished by style (ES_MULTILINE, ES_AUTOVSCROLL + WS_VSCROLL,
        // ES_WANTRETURN so Enter inserts a newline rather than firing a dialog default button), as `.numericupdown` reuses
        // `cls_edit` under a different kind: the win32 CLASS is shared, the STYLE and kind-specific behavior are not.
        .textarea => .{ cls_edit, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_BORDER | w32.WS_VSCROLL | w32.ES_LEFT | w32.ES_MULTILINE | w32.ES_AUTOVSCROLL | w32.ES_WANTRETURN },
        .progress => .{ cls_progress, w32.WS_CHILD | w32.WS_VISIBLE },
        // A self-managing radio (mutual exclusion within its WS_GROUP run); BM_SETCHECK syncs it.
        .radio => .{ cls_button, w32.WS_CHILD | w32.WS_VISIBLE | w32.BS_AUTORADIOBUTTON | w32.WS_GROUP },
        // A captioned 3D frame; the caption is the window text (spec.text).
        .group => .{ cls_button, w32.WS_CHILD | w32.WS_VISIBLE | w32.BS_GROUPBOX },
        // A horizontal slider; range + pos set after create (TBM_SETRANGE/SETPOS).
        .slider => .{ cls_trackbar, w32.WS_CHILD | w32.WS_VISIBLE | w32.TBS_NOTICKS },
        // A non-editable dropdown; items added + selection set after create (CB_ADDSTRING/SETCURSEL).
        .combo => .{ cls_combo, w32.WS_CHILD | w32.WS_VISIBLE | w32.CBS_DROPDOWNLIST | w32.WS_VSCROLL },
        // A scrollable single-select row list; items added after create (LB_ADDSTRING).
        .listbox => .{ cls_listbox, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_BORDER | w32.LBS_NOTIFY | w32.WS_VSCROLL },
        // A tab strip; one TCITEMW per page-title inserted after create.
        .tab => .{ cls_tab, w32.WS_CHILD | w32.WS_VISIBLE },
        // A bottom-docked status strip; parts + per-part text set after create (SB_SETPARTS/SETTEXTW).
        // CCS_BOTTOM auto-docks it to the window's bottom (the OS sizes it across the width), so its
        // arranged rect is advisory — the status bar ignores it and docks itself.
        .statusbar => .{ cls_status, w32.WS_CHILD | w32.WS_VISIBLE | w32.SBARS_SIZEGRIP | w32.SBARS_TOOLTIPS | w32.CCS_BOTTOM },
        // A hierarchical node forest; the projected node tree is inserted after create (TVM_INSERTITEMW).
        .tree => .{ cls_treeview, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_BORDER | w32.TVS_HASBUTTONS | w32.TVS_HASLINES | w32.TVS_LINESATROOT },
        // A columned data grid in report mode; columns + rows inserted after create (LVM_INSERT*).
        .table => .{ cls_listview, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_BORDER | w32.LVS_REPORT | w32.LVS_SINGLESEL | w32.LVS_SHOWSELALWAYS },
        // A standalone scrollbar; SBS_HORZ/SBS_VERT selected at realize time from spec.horizontal.
        // Range + page set after create via SetScrollInfo. WM_HSCROLL/WM_VSCROLL drive the value.
        .scrollbar => .{ cls_scrollbar, w32.WS_CHILD | w32.WS_VISIBLE }, // axis style added in realize
        // A NumericUpDown: two HWNDs (buddy EDIT + msctls_updown32 spinner). `mappedClass` returns the
        // EDIT class so the standard realize path creates the buddy at the arranged rect; realize then
        // creates the updown SEPARATELY and calls UDM_SETBUDDY to link + auto-position them.
        .numericupdown => .{ cls_edit, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_BORDER | w32.ES_LEFT },
        // A toolbar button strip: ToolbarWindow32, flat + text-only (TBSTYLE_FLAT | TBSTYLE_LIST).
        // CCS_NODIVIDER suppresses the top divider. Buttons added after create via TB_ADDBUTTONSW.
        // The children are NOT separately realized; realize returns early after populating the HWND.
        .toolbar => .{ cls_toolbar, w32.WS_CHILD | w32.WS_VISIBLE | w32.TBSTYLE_FLAT | w32.TBSTYLE_LIST | w32.CCS_NODIVIDER },
        // A rebar container band: ReBarWindow32 hosting child ToolBars as bands.
        // RBS_VARHEIGHT allows per-band heights; RBS_BANDBORDERS adds inter-band separators.
        // Child toolbars are inserted as bands via RB_INSERTBAND_W after create.
        .rebar => .{ cls_rebar, w32.WS_CHILD | w32.WS_VISIBLE | w32.RBS_VARHEIGHT | w32.RBS_BANDBORDERS },
        // A scroll host: a plain custom-class child window with its OWN frame scrollbars. WS_CLIPCHILDREN
        // matters here (unlike most other kinds) — this window hosts REAL native children (its re-parented
        // subtree), so it must not paint over them during its own erase/redraw.
        .scrollviewer => .{ cls_scrollhost, w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_CLIPCHILDREN | w32.WS_HSCROLL | w32.WS_VSCROLL },
        // Popup-family kinds and Tooltip are OWNED surfaces, not fixed-class WS_CHILD widgets: `realize()` returns before
        // calling this, so the arm is dead. It stays (rather than an `else`) so a genuinely new `WidgetKind` still
        // cannot fall through unmapped.
        .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
        // The OS date field with a drop-down calendar: the locale's short date and a four-digit year (`DTS_SHOWNONE`, the box that clears it, is added at realize for `allow_none`).
        .datepicker => .{ cls_datetime, w32.WS_CHILD | w32.WS_VISIBLE | w32.DTS_SHORTDATECENTURYFORMAT },
        // The same control as a time of day: a spin box over `HH:mm` (`DTM_SETFORMATW` after create).
        .timepicker => .{ cls_datetime, w32.WS_CHILD | w32.WS_VISIBLE | w32.DTS_TIMEFORMAT | w32.DTS_UPDOWN },
        // An etched rule: the orientation style (`SS_ETCHEDHORZ` / `SS_ETCHEDVERT`) is added at realize from the descriptor.
        .separator => .{ cls_static, w32.WS_CHILD | w32.WS_VISIBLE },
        // A month calendar: one day selected, no "Today" line (prism's Calendar has none); the date is pushed after create (MCM_SETCURSEL).
        .calendar => .{ cls_monthcal, w32.WS_CHILD | w32.WS_VISIBLE | w32.MCS_NOTODAY },
    };
}

/// Layout probe (off by default), driven only by `PRISM_WIN32_DEBUG_LAYOUT=1` (`refreshDebugLayoutFlag`): dumps the
/// arranged rect tree to stderr on every present/relayout — the measured answer to "which rect is
/// wrong" when native geometry misbehaves on a machine you can't attach to (console-subsystem exes
/// show stderr in the launching terminal). No host writes it: the variable is the one switch.
var debug_layout: bool = false;

/// Turn the layout dump on from the environment (`PRISM_WIN32_DEBUG_LAYOUT=1`): a diagnostic nothing can switch on does not
/// exist (Enix's debugging.md §Diagnostic integrity: every diagnostic must be ABLE to fire). Read once per `present`; a
/// bad/absent value leaves it off.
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
        pad[0..@min(depth * 2, pad.len)], r.x,                 r.y, r.w, r.h, d.w, d.h,
        c.isOwnerDraw(),                  c.hasNativeWidget(),
    });
    for (c.vtable.children(c)) |k| dumpRects(k, depth + 1);
}

/// The tables a menu bar build fills (`Window.setMenu` builds into one and commits it on success).
const MenuBuild = struct {
    n_cmds: usize = 0,
    cmds: [MAX_MENU_COMMANDS]MenuCommand = undefined,
    n_opens: usize = 0,
    opens: [MAX_MENU_OPENS]MenuOpenHook = undefined,
    /// The letters the bar owns: its top-level labels' mnemonics (see `keys.MenuMnemonics`). Native Windows has the menu's own letters act
    /// only while that menu is open (the menu loop takes them), so a leaf's letter is NOT one of these and claims nothing window-wide: a
    /// button "&Cancel" is reachable beside an Edit menu holding "&Copy".
    mnemonics: keys.MenuMnemonics = .{},
};

/// Append the neutral `items` into the win32 `hmenu` (preorder): a separator → MF_SEPARATOR; a branch →
/// a CreatePopupMenu recursed into, then MF_POPUP|MF_STRING; a leaf → MF_STRING with a fresh command id.
/// USER32 parses the raw `&`-bearing label natively (so Alt-mnemonics work), so we pass `label` straight
/// through. The neutral `parseMnemonic` stays available for backends that draw their own menus. A popup that is not
/// yet appended to `hmenu` when something fails is destroyed here; one that is appended dies with its menu.
fn appendMenuItems(b: *MenuBuild, hmenu: HMENU, items: []const menu_mod.MenuItem) !void {
    var buf: [256]u16 = undefined;
    for (items) |it| {
        if (it.isSeparator()) {
            _ = AppendMenuW(hmenu, w32.MF_SEPARATOR, 0, null);
            continue;
        }
        const label = toWide(&buf, it.label) catch continue; // a bad label ⇒ skip this item
        if (it.isBranch()) {
            const popup = CreatePopupMenu() orelse return error.CreateMenuFailed;
            errdefer _ = DestroyMenu(popup);
            try appendMenuItems(b, popup, it.children); // recurse: nested submenus supported
            if (AppendMenuW(hmenu, w32.MF_POPUP | w32.MF_STRING, @intFromPtr(popup), label) == 0) return error.CreateMenuFailed;
            // Record the branch's on_open hook so WM_INITMENUPOPUP can fire it.
            if (it.on_open) |cb| {
                if (b.n_opens < MAX_MENU_OPENS) {
                    b.opens[b.n_opens] = .{
                        .popup = popup,
                        .on_open = cb,
                        .ctx = it.on_open_ctx orelse it.ctx,
                    };
                    b.n_opens += 1;
                }
            }
        } else {
            // a leaf: assign a command id (MENU_ID_BASE + table index); record its action for routing
            if (b.n_cmds >= MAX_MENU_COMMANDS) return error.MenuFull;
            const id: UINT_PTR = MENU_ID_BASE + b.n_cmds;
            if (it.action) |act| {
                b.cmds[b.n_cmds] = .{ .action = act, .ctx = it.ctx };
            } else {
                b.cmds[b.n_cmds] = .{ .action = noopMenuAction, .ctx = null };
            }
            b.n_cmds += 1;
            _ = AppendMenuW(hmenu, w32.MF_STRING, id, label);
        }
    }
}

/// `PRISM_WIN32_DEBUG_STYLE=1`: log, once per (kind, field), a style a native control cannot take (`win32_theme.dropped`). Read once.
var debug_style_state: enum { unread, off, on } = .unread;
fn debugStyleOn() bool {
    if (debug_style_state == .unread) {
        var buf: [4]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("PRISM_WIN32_DEBUG_STYLE"), &buf, buf.len);
        debug_style_state = if (n == 1 and buf[0] == '1') .on else .off;
    }
    return debug_style_state == .on;
}
var debug_style_seen: [@typeInfo(prism.WidgetKind).@"enum".field_names.len]u8 = @splat(0);

/// The appearance requests entry `e`'s control carries, as the OS control sees them.
fn styleRequested(e: WidgetEntry) win32_theme.StyleSet {
    var set = win32_theme.StyleSet{
        .fg = e.control.style.fg != null,
        .bg = e.control.style.bg != null,
        .elevation = e.control.style.elevation != null,
    };
    switch (e.kind) {
        .table => if (prism.TableView.fromControl(e.control)) |t| {
            set.row_style = t.row_style != null;
            set.header_style = !t.header_style.isUnset();
            for (t.columns) |col| if (!col.style.isUnset()) {
                set.column_style = true;
            };
        },
        .tree => if (prism.TreeView.fromControl(e.control)) |t| {
            set.row_style = t.row_style != null;
        },
        .listbox => if (prism.List.fromControl(e.control)) |l| {
            set.row_style = l.row_style != null;
        },
        .tab => if (prism.TabControl.fromControl(e.control)) |t| {
            set.selected_tab_style = !t.selected_tab_style.isUnset();
        },
        else => {},
    }
    return set;
}

fn reportDroppedStyle(e: WidgetEntry) void {
    if (e.owner_draw or e.role == .sash) return; // an island is prism-drawn: it takes every field; a sash is the window's own divider, not a control the style reached
    const d = win32_theme.dropped(e.kind, styleRequested(e));
    inline for (@typeInfo(win32_theme.StyleSet).@"struct".field_names, 0..) |name, bit| {
        if (@field(d, name)) {
            const mask: u8 = 1 << bit;
            const seen = &debug_style_seen[@backingInt(e.kind)];
            if (seen.* & mask == 0) {
                seen.* |= mask;
                std.debug.print("prism win32: style.{s} dropped on a native {s} (the OS control cannot take it; see rendering-projections.md)\n", .{ name, @tagName(e.kind) });
            }
        }
    }
}

const ctl_brush_cap = 32;
const CtlBrush = struct { colorref: u32, brush: HBRUSH };

pub const Window = struct {
    hwnd: HWND,
    hinst: HINSTANCE,
    /// The window's theme (`setTheme`), held by value so the caller's lifetime does not matter. Until one is set it is `theme.system`: the
    /// OS's own colours, as a VB form takes the desktop's.
    theme: prism.Theme = prism.theme.system,
    /// The host colours the system theme resolves to (`sys_*` roles and `.default`), read from `GetSysColor`, the dark apps mode and high
    /// contrast at `open` and again by `systemColorsChanged`. Islands and the window background paint from it.
    sys: prism.SystemColors = prism.theme.classic_system_colors,
    /// The brush of the window's own background (the theme's `bg`), made on demand and remade when the theme or the host colours change.
    bg_brush: HBRUSH = null,
    /// The window's native children took the dark visual style at the last `applyLook`.
    dark_levers: bool = false,
    /// The brushes `WM_CTLCOLOR*` answers returned, one per colour, kept until the look changes or the cache fills (a brush must outlive the
    /// message that returned it: the control paints with it after). The hook never makes a brush it cannot keep.
    ctl_brushes: [ctl_brush_cap]CtlBrush = undefined,
    n_ctl_brushes: usize = 0,
    /// Where this window's entry heap data (owner-draw, scroll-host, sash and LISTBOX-hook records) comes from and goes back to. The page
    /// allocator; a test sets the leak-checking one right after `open` to see that every teardown path frees what its realize allocated.
    heap: std.mem.Allocator = std.heap.page_allocator,
    root: ?*prism.Control = null, // the projected tree (for resize relayout)
    n_widgets: usize = 0,
    widgets: [MAX_WIDGETS]WidgetEntry = undefined, // control → child-HWND map (resize + WM_COMMAND)
    prev_radio: ?*const anyopaque = null, // realize-walk state: the previous HWND-creating widget's radio group key, null for a non-radio (WS_GROUP)
    /// Tab-page index being realized during `realizeTabPages` (−1 = not inside a tab-page subtree). When
    /// ≥ 0, each WidgetEntry created by `realize` is tagged with this value so `onTabSelChange` can
    /// show/hide page groups instead of destroying + recreating the whole widget set.
    realize_tab_page: i16 = -1,
    /// Per-window GDI font metrics — primed in `present` (and on WM_DPICHANGED) from the system message font at this window's DPI, stored here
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
    /// The Alt+letter set the menu owns; the access-key router never takes one of these (`mnemonic`).
    menu_mnemonics: keys.MenuMnemonics = .{},
    /// An Alt+letter was taken by the router: the Alt key's release is swallowed too, or DefWindowProc would take it as a lone Alt
    /// and start the system menu loop.
    alt_taken: bool = false,
    // Popup-family shell CACHE (the shared OWNED WS_POPUP window), keyed by the entry control's pointer so a re-opened entry
    // reuses its shell. Not the open-state: that is the `overlay` layer's membership, and `surfaces` is what this window
    // projects from it. A shell's heap `PopupShellData` is freed at teardown (`deinit`).
    n_popup_shells: usize = 0,
    popup_shells: [MAX_POPUP_SHELLS]PopupShellEntry = undefined,
    // The ONE shared TRACKING tooltip control (see "Tooltip native mapping" below), created lazily by the first `.tooltip`
    // realization; `tooltip_shown` lets its close step no-op cheaply when nothing is tracked.
    tooltip_hwnd: HWND = null,
    tooltip_shown: bool = false,
    // Native-mode keyboard routing: a keypress on the TOP-LEVEL window routes through this ring like the terminal loop's
    // `ring.handleKey` (same keystrokes), so cell-composite controls are typeable. Native child widgets hold their own
    // focus and never bubble WM_CHAR here, so the two paths cannot fight.
    focus_ring: ?*prism.FocusRing = null,
    /// The ring `mnemonic` routes over when the app set none: no stops, so only the native controls' own HWNDs take an access key.
    no_ring: prism.FocusRing = prism.FocusRing.init(&.{}),
    // WM_CHAR delivers UTF-16 code units: a supplementary-plane char arrives as two messages (high then
    // low surrogate); wgz's assembler folds them into one u21 and is reset on WM_KILLFOCUS.
    chars: input.Utf16Assembler = .{},
    /// The key-edge pairing table (`prism.KeyEdges`): which control consumed each held physical key, so its up
    /// reaches it whatever has focus by then. Fed from `pumpUntilClosed` (`onKeyEdge`), emptied on WM_KILLFOCUS.
    key_edges: prism.KeyEdges = .{},
    /// The top-level tree's pointer router (hover, press, capture): fed from the window's mouse messages (`onPointer`), emptied
    /// on WM_KILLFOCUS. Each owner-draw island holds its own, in its own cell space (`OwnerDrawData.router`).
    pointer: prism.PointerRouter = .{ .synth_context = false }, // the OS reports the request: WM_CONTEXTMENU (`onContextMenu`)
    /// `TrackMouseEvent(TME_LEAVE)` is armed for this window.
    track: ptr.Tracker = .{},
    /// A wheel is being handed between this window and a child HWND (an island forwarded to, or bubbling up from, a scroll host or
    /// island): the top level must not route it a second time, which would double a fractional wheel's accumulated remainder.
    wheel_bubbling: bool = false,
    // Per-tick app hook, fired from the sync timer BEFORE `sync()` so its model changes are pushed the same tick (the native
    // analog of `prism_terminal.RunOptions.on_tick`; a networked app drains sockets / runs keepalives here).
    on_tick: ?*const fn (ctx: ?*anyopaque, tick: prism.Tick) void = null,
    tick_ctx: ?*anyopaque = null,

    // ── The overlay reconcile (rendering-projections.md §3a) ──────────────────────────────────────────
    /// The tree's `OverlayLayer` — the ONE source of open-state for every floating surface this window shows, in BOTH
    /// directions: a push opens a surface, a `pop`/`remove`/`clear` closes it, and every view-originated close (menu cancel
    /// or choice, `WA_INACTIVE`, Escape in an activating shell) is itself a `remove`. There is no second opening API; the
    /// `show*`/`hide*` steps are the reconcile's private realizations. `null` => nothing floats.
    overlay: ?*prism.OverlayLayer = null,
    /// This window's OWN last-seen value of the layer's change generation (`OverlayLayer.changedSince`). Per consumer on
    /// purpose: a single read-and-cleared bit would let the C ABI's headless `prism_tree_frame` steal an open/close from a
    /// running loop, which then never drew it.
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
    /// Armed by `runPendingOsMenu` for a keyboard-opened menu; the root menu's `WM_INITMENUPOPUP` (a point where the menu's modal
    /// loop is live) posts the one VK_DOWN that lands the OS highlight on the first item, then clears it (01M9VAYHQ).
    menu_preselect: bool = false,
    /// Re-entrancy guard: the reconcile runs from `sync`, which the OS menu's own modal loop re-enters
    /// through the sync timer. One reconcile at a time.
    reconciling: bool = false,
    /// Set by a reconcile requested while one is running (`reconcileOverlay`); the running one loops on it.
    reconcile_again: bool = false,

    /// Open a top-level window with the native title bar. `title` is the caption text; `width`/`height`
    /// are the outer window size in pixels. Shows the window; call `pumpUntilClosed` to run it.
    pub fn open(title: []const u8, width: i32, height: i32) !Window {
        return openThemed(title, width, height, null);
    }

    /// `open` with the window's theme (null: the system theme), applied before the window is first shown: its first paint, title
    /// bar included, is already in that theme.
    pub fn openThemed(title: []const u8, width: i32, height: i32, theme: ?*const prism.Theme) !Window {
        refreshDebugLayoutFlag();
        const hinst = GetModuleHandleW(null);
        ensureCommonControls(); // load comctl32's tab/trackbar/status + tree/list classes before any create
        const wc = WNDCLASSEXW{
            .cbSize = @sizeOf(WNDCLASSEXW),
            .lpfnWndProc = wndProc,
            .hInstance = hinst,
            .hCursor = LoadCursorW(null, @ptrFromInt(w32.IDC_ARROW)),
            .hbrBackground = @ptrFromInt(w32.COLOR_BTNFACE + 1), // 3D-face brush: the correct dialog/panel default (OS-themed)
            .lpszClassName = class_name,
        };
        if (!registerClassOnce(wc, &class_registered)) return error.RegisterClassFailed;
        var title_buf: [256]u16 = undefined;
        // PMv2 is held for the WINDOW'S WHOLE LIFE on this thread (restored in `deinit`), not bracketed around CreateWindowEx: DPI
        // virtualization is a property of the CALLING THREAD too, so an unaware thread's `GetClientRect` on an aware window returns virtualized
        // coordinates (measured at 216 dpi: 1080x576 read as 467x220, collapsing the last three controls). Thread-scoped: prism must not re-scale a host's windows.
        const prev_dpi_ctx = enterPerMonitorV2();
        errdefer restoreDpiContext(prev_dpi_ctx); // a failed `open` must not leave the host thread in PMv2
        const hwnd = CreateWindowExW(
            0,
            class_name,
            try toWide(&title_buf, title),
            w32.WS_OVERLAPPEDWINDOW | w32.WS_CLIPCHILDREN,
            w32.CW_USEDEFAULT,
            w32.CW_USEDEFAULT,
            width,
            height,
            null,
            null,
            hinst,
            null,
        );
        if (hwnd == null) return error.CreateWindowFailed;
        const dpi = dpiForWindow(hwnd);
        // `width`/`height` arrive as REFERENCE-DPI pixels (`runRoot` passes `cols*8, rows*16`); under PMv2 the OS no longer
        // virtualizes them, so scale the OUTER size (the OS scales the non-client chrome by the same factor, so
        // outer = client + chrome scales uniformly). Resize BEFORE ShowWindow so there is no visible snap.
        if (dpi != prism.PixelMetrics.reference_dpi) {
            _ = SetWindowPos(hwnd, null, 0, 0, scaleRefPx(width, dpi), scaleRefPx(height, dpi), w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
        }
        // The scaled size at the OS's cascade position can run off the monitor (225%: 1980 px tall, work area 2052, top at 275):
        // keep the whole window, and so a bottom-docked StatusBar, on screen (01M9RQX5F).
        var wr: RECT = undefined;
        var mi = MONITORINFO{ .rcMonitor = undefined, .rcWork = undefined, .dwFlags = 0 };
        if (GetWindowRect(hwnd, &wr) != 0 and GetMonitorInfoW(MonitorFromWindow(hwnd, 2), &mi) != 0) { // MONITOR_DEFAULTTONEAREST
            const fit = coords.fitIntoWork(
                .{ .left = wr.left, .top = wr.top, .right = wr.right, .bottom = wr.bottom },
                .{ .left = mi.rcWork.left, .top = mi.rcWork.top, .right = mi.rcWork.right, .bottom = mi.rcWork.bottom },
            );
            _ = SetWindowPos(hwnd, null, fit.left, fit.top, fit.right - fit.left, fit.bottom - fit.top, w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
        }
        _ = com.threadApartment(); // once per thread, an STA held for its life (`deinit` keeps it): UI Automation's `UseComThreading` providers need it, before the window can be asked for its provider; an MTA host thread is left alone and its providers drop that option
        var win: Window = .{
            .hwnd = hwnd,
            .hinst = hinst,
            .dpi = dpi,
            .pixel_metrics = win32_pixel_metrics.scaledFor(dpi),
            .prev_dpi_ctx = prev_dpi_ctx,
        };
        if (theme) |t| win.theme = t.*;
        win.applyLook(); // the OS's colours and light / dark scheme, before the window is first seen (the title bar's flag included)
        _ = ShowWindow(hwnd, w32.SW_SHOW);
        _ = UpdateWindow(hwnd);
        return win;
    }

    /// The host colours as the OS reports them now (or the test's stand-in): `GetSysColor`, high contrast and the dark apps mode.
    fn readHostColors() prism.SystemColors {
        if (builtin.is_test) if (test_host_colors) |h| return h;
        return win32_theme.systemColorsFrom(GetSysColor, dm.highContrast(), dm.shouldAppsUseDark());
    }

    /// The theme islands, popups and the window background paint with: the window's own, or the system theme under high contrast.
    fn paintLook(self: *const Window) *const prism.Theme {
        return win32_theme.paintTheme(&self.theme, &self.sys);
    }

    /// Give the window a theme (copied: the caller's value need not outlive the call). Islands, popups and the window background paint
    /// with it from the next paint, and the window's native levers follow its scheme: the title bar, popup menus and the controls
    /// that take a dark visual style (`win32_darkmode`; none of it unless the OS offers it). A theme that holds no host colour
    /// (a set theme) is unaffected by later `systemColorsChanged` calls; the system theme (the default) follows them.
    pub fn setTheme(self: *Window, t: *const prism.Theme) void {
        self.theme = t.*;
        self.applyLook();
    }

    /// The OS changed its colours, its light / dark setting or its visual style (`WM_SYSCOLORCHANGE`, `WM_SETTINGCHANGE`,
    /// `WM_THEMECHANGED`; a host with its own message loop calls this on them): the host colours are read again and the whole window
    /// repaints from them, colours only, no measure pass.
    pub fn systemColorsChanged(self: *Window) void {
        self.applyLook();
    }

    /// Re-read the host colours, make the window's brush, scheme levers and children follow, and repaint everything.
    fn applyLook(self: *Window) void {
        // The OS's own light / dark preference only shows through while the process mode is not forced: `ShouldAppsUseDarkMode`
        // answers the current mode (see `win32_darkmode`).
        dm.setPreferredAppMode(.allow_dark);
        dm.refreshPolicy();
        self.sys = readHostColors();
        const scheme = win32_theme.windowScheme(&self.theme, &self.sys);
        // High contrast wins: Windows draws its own palette, and none of the dark levers would agree with it.
        const dark = scheme == .dark and !self.sys.high_contrast;
        dm.setPreferredAppMode(if (self.sys.high_contrast) .default else if (dark) .force_dark else .force_light);
        dm.flushMenuThemes(); // popup menus already themed re-theme
        dm.setTitleBar(self.hwnd, dark); // the window itself is not `allowDarkForWindow`'d: the controls that take a dark class are (`setControlTheme`)
        const was_dark = self.dark_levers;
        self.dark_levers = dark;
        if (dark or was_dark) self.applyControlThemes(dark);
        self.dropCtlBrushes();
        for (0..self.n_widgets) |i| self.lookEntry(i);
        _ = RemovePropW(self.hwnd, bg_prop);
        if (self.bg_brush) |b| _ = DeleteObject(b);
        self.bg_brush = null;
        _ = SetPropW(self.hwnd, bg_prop, self.backgroundBrush());
        // Every surface: the client area (erase), the islands (their pixels) and the native children.
        _ = RedrawWindow(self.hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_ALLCHILDREN | w32.RDW_FRAME);
    }

    /// The dark (or, back to light, the default) visual style on every native child that has one (`win32_darkmode.controlClass`).
    fn applyControlThemes(self: *Window, dark: bool) void {
        for (self.widgets[0..self.n_widgets]) |e| self.themeEntry(e, dark);
        if (self.tooltip_hwnd) |h| dm.setControlTheme(h, "tooltip", dark);
    }

    /// The `WidgetKind` tag the dark class of `e`'s HWND (or, `buddy`, its companion) is chosen by. A NumericUpDown's own HWND is its buddy EDIT,
    /// the field, themed as an "edit" (`DarkMode_CFD`); its companion is the updown spinner.
    fn themeKind(e: WidgetEntry, buddy: bool) []const u8 {
        return if (e.kind == .numericupdown and !buddy) "edit" else @tagName(e.kind);
    }

    fn themeEntry(self: *const Window, e: WidgetEntry, dark: bool) void {
        _ = self;
        dm.setControlTheme(e.hwnd, themeKind(e, false), dark);
        if (e.buddy_hwnd) |b| dm.setControlTheme(b, themeKind(e, true), dark);
    }

    /// The brush a window's background is filled with: the theme's `bg`, made on first use.
    fn backgroundBrush(self: *Window) HBRUSH {
        if (self.bg_brush == null) self.bg_brush = CreateSolidBrush(win32_theme.colorrefFromRgb(win32_theme.backgroundRgb(self.paintLook(), &self.sys)));
        return self.bg_brush;
    }

    // ── what a native control is handed (W2): the colour hooks, the list and tree colours, the classic lever ──────────────────────────
    // The line: prism hands a native control values it paints itself with (`WM_CTLCOLOR*`, `LVM_` / `TVM_` colours, a custom draw that only
    // writes `clrText` / `clrTextBk`, `SetWindowTheme`); it never paints in the control's place. What a control cannot take is dropped, and
    // `rendering-projections.md` records which. While Windows is in high contrast every hook is silent. `win32_theme` holds the decisions.

    /// The colours a month calendar is handed for `ink` (`want`: the calendar is realized unthemed, so its roles take the look's; otherwise each takes the OS's own
    /// back). The weekday names are drawn in the title's background colour, so the title is the ink on a face-coloured text.
    const MonthCalColor = struct { role: u32, cref: u32 };
    fn monthCalColors(ink: win32_theme.Ink, want: bool) [6]MonthCalColor {
        const os = osColors();
        const fg = if (want) ink.fg orelse os.window_text else null;
        const bg = if (want) ink.bg orelse os.window else null;
        const roles = [_]struct { role: u32, color: ?u32, sys: i32 }{
            .{ .role = w32.MCSC_BACKGROUND, .color = bg, .sys = @intCast(w32.COLOR_BTNFACE) },
            .{ .role = w32.MCSC_MONTHBK, .color = bg, .sys = @intCast(w32.COLOR_WINDOW) },
            .{ .role = w32.MCSC_TEXT, .color = fg, .sys = w32.COLOR_WINDOWTEXT },
            .{ .role = w32.MCSC_TITLEBK, .color = fg, .sys = w32.COLOR_ACTIVECAPTION },
            .{ .role = w32.MCSC_TITLETEXT, .color = bg, .sys = w32.COLOR_CAPTIONTEXT },
            .{ .role = w32.MCSC_TRAILINGTEXT, .color = if (fg != null and bg != null) win32_theme.mixRgb(fg.?, bg.?) else null, .sys = w32.COLOR_GRAYTEXT },
        };
        var out: [6]MonthCalColor = undefined;
        for (roles, 0..) |r, i| out[i] = .{ .role = r.role, .cref = if (r.color) |c| win32_theme.colorrefFromRgb(c) else GetSysColor(r.sys) };
        return out;
    }

    fn osColors() win32_theme.OsColors {
        return .{
            .window = win32_theme.rgbFromColorref(GetSysColor(@intCast(w32.COLOR_WINDOW))),
            .window_text = win32_theme.rgbFromColorref(GetSysColor(w32.COLOR_WINDOWTEXT)),
            .btn_face = win32_theme.rgbFromColorref(GetSysColor(@intCast(w32.COLOR_BTNFACE))),
            .btn_text = win32_theme.rgbFromColorref(GetSysColor(w32.COLOR_BTNTEXT)),
        };
    }

    /// What a control's `style` over the window's theme asks of its native control.
    fn inkOf(self: *const Window, c: *const prism.Control) win32_theme.Ink {
        return win32_theme.inkFor(&self.theme, &self.sys, c.style);
    }

    fn dropCtlBrushes(self: *Window) void {
        for (self.ctl_brushes[0..self.n_ctl_brushes]) |b| _ = DeleteObject(b.brush);
        self.n_ctl_brushes = 0;
    }

    /// The cached brush of `colorref`, made on first use. A full cache is emptied first: the brushes in it were returned by earlier messages,
    /// which have finished painting with them.
    fn ctlBrush(self: *Window, colorref: u32) HBRUSH {
        for (self.ctl_brushes[0..self.n_ctl_brushes]) |b| if (b.colorref == colorref) return b.brush;
        if (self.n_ctl_brushes == ctl_brush_cap) self.dropCtlBrushes();
        const br = CreateSolidBrush(colorref) orelse return null;
        self.ctl_brushes[self.n_ctl_brushes] = .{ .colorref = colorref, .brush = br };
        self.n_ctl_brushes += 1;
        return br;
    }

    /// `WM_CTLCOLORSTATIC` / `EDIT` / `LISTBOX` / `BTN` for the child `child`: the brush to answer, after setting the DC's text colour and
    /// background, or null for the OS's own (a kind with no hook, the system theme with no style, high contrast).
    fn onCtlColor(self: *Window, msg: UINT, hdc: HDC, child: HWND) ?LRESULT {
        const e = self.widgetByHwnd(child) orelse return null;
        const ans = win32_theme.ctlAnswer(e.kind, msg, self.inkOf(e.control), win32_theme.backgroundRgb(self.paintLook(), &self.sys), osColors()) orelse return null;
        const br = self.ctlBrush(ans.bg) orelse return null;
        _ = SetTextColor(hdc, ans.fg);
        _ = SetBkColor(hdc, ans.bg);
        _ = SetBkMode(hdc, w32.OPAQUE_BK);
        return @bitCast(@intFromPtr(br));
    }

    /// Realize the entry's control without its visual style (`want`), or give it back.
    fn setClassic(e: *WidgetEntry, want: bool) void {
        if (want == e.classic) return;
        e.classic = want;
        const empty = std.unicode.utf8ToUtf16LeStringLiteral("");
        _ = SetWindowTheme(e.hwnd, if (want) empty else null, if (want) empty else null);
        _ = InvalidateRect(e.hwnd, null, 1);
    }

    /// Apply what entry `i`'s control takes of the window's look that is not a per-message hook: the list's and tree's colours, and the classic
    /// lever of a check box, radio button or group box. Run when the entry is realized and again whenever the look changes.
    fn lookEntry(self: *Window, i: usize) void {
        const e = &self.widgets[i];
        if (e.role == .sash or e.owner_draw) return;
        const ink = self.inkOf(e.control);
        switch (e.kind) {
            .table => {
                const os = osColors();
                const bk = win32_theme.colorrefFromRgb(ink.bg orelse os.window);
                _ = SendMessageW(e.hwnd, w32.LVM_SETBKCOLOR, 0, @intCast(bk));
                _ = SendMessageW(e.hwnd, w32.LVM_SETTEXTBKCOLOR, 0, @intCast(w32.CLR_NONE));
                _ = SendMessageW(e.hwnd, w32.LVM_SETTEXTCOLOR, 0, @intCast(win32_theme.colorrefFromRgb(ink.fg orelse os.window_text)));
                _ = InvalidateRect(e.hwnd, null, 1);
            },
            .tree => {
                _ = SendMessageW(e.hwnd, w32.TVM_SETBKCOLOR, 0, @bitCast(@as(isize, if (ink.bg) |b| win32_theme.colorrefFromRgb(b) else -1)));
                _ = SendMessageW(e.hwnd, w32.TVM_SETTEXTCOLOR, 0, @bitCast(@as(isize, if (ink.fg) |f| win32_theme.colorrefFromRgb(f) else -1)));
                _ = InvalidateRect(e.hwnd, null, 1);
            },
            .checkbox, .radio, .group => {
                const os = osColors();
                const window_rgb = win32_theme.backgroundRgb(self.paintLook(), &self.sys);
                const ans = win32_theme.ctlAnswer(e.kind, w32.WM_CTLCOLORSTATIC, ink, window_rgb, os);
                setClassic(e, win32_theme.wantsClassic(e.kind, ans, os, window_rgb));
            },
            .calendar => {
                // The visual style ignores `MCM_SETCOLOR`, so a dark window or a style colour realizes the calendar unthemed; the colours it
                // is handed are the look's, the OS's own for a role the look leaves alone (a light unstyled window hands it all back). The weekday names
                // are drawn in the title's background colour, so the title is the ink on a face-coloured text.
                const want = win32_theme.rangeClassic(e.kind, ink, self.dark_levers, e.control.style);
                setClassic(e, want);
                for (monthCalColors(ink, want)) |r| _ = SendMessageW(e.hwnd, w32.MCM_SETCOLOR, r.role, @intCast(r.cref));
                // The classic look is a little smaller than the visual style's: the window takes the control's size as it now is.
                const r = e.control.rect;
                const ext = self.extentOf(e.hwnd, .calendar, r.w, @intCast(r.h));
                _ = SetWindowPos(e.hwnd, null, 0, 0, ext.w, ext.h, w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
                _ = InvalidateRect(e.hwnd, null, 1);
            },
            // The field has no lever (measured: no `WM_CTLCOLOR*`, no custom draw, no dark class darkens it); its drop-down month calendar takes
            // the look's colours (`DTM_SETMCCOLOR`, and unthemed at each drop-down: `onPickerDropDown`).
            .datepicker => {
                for (monthCalColors(ink, win32_theme.rangeClassic(.calendar, ink, self.dark_levers, e.control.style))) |r|
                    _ = SendMessageW(e.hwnd, w32.DTM_SETMCCOLOR, r.role, @intCast(r.cref));
            },
            .slider, .progress => {
                const want = win32_theme.rangeClassic(e.kind, ink, self.dark_levers, e.control.style);
                setClassic(e, want);
                if (e.kind == .progress) {
                    // Only a progress bar without its visual style takes these; with one they are ignored, so they are always sent.
                    _ = SendMessageW(e.hwnd, w32.PBM_SETBKCOLOR, 0, if (want and ink.bg != null) @intCast(win32_theme.colorrefFromRgb(ink.bg.?)) else @intCast(w32.CLR_DEFAULT));
                    _ = SendMessageW(e.hwnd, w32.PBM_SETBARCOLOR, 0, if (want and ink.fg != null) @intCast(win32_theme.colorrefFromRgb(ink.fg.?)) else @intCast(w32.CLR_DEFAULT));
                }
            },
            else => {},
        }
    }

    /// `WM_ERASEBKGND` for the window itself and its panel hosts: the client area in the window's colour.
    fn eraseBackground(self: *Window, hwnd: HWND, hdc: HDC) LRESULT {
        var rc: RECT = undefined;
        if (GetClientRect(hwnd, &rc) == 0) return 0;
        const brush = self.backgroundBrush() orelse return 0;
        _ = FillRect(hdc, &rc, brush);
        return 1;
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
    /// not recorded, so it's inert). May be called again to rebuild: the new bar and its tables are built aside and committed
    /// only once `SetMenu` took the bar, then the old bar is destroyed (this window owns `hmenu`; the caller never destroys
    /// it), so a failed rebuild leaves the previous menu working and leaks nothing. Returns `error.MenuFull` if the model
    /// exceeds MAX_MENU_COMMANDS.
    pub fn setMenu(self: *Window, items: []const menu_mod.MenuItem) !void {
        var build = MenuBuild{};
        const bar = CreateMenu() orelse return error.CreateMenuFailed;
        errdefer _ = DestroyMenu(bar); // destroys every popup already appended to it
        try appendMenuItems(&build, bar, items);
        for (items) |it| if (!it.isSeparator()) build.mnemonics.add(it.label); // the bar's own letters open its menus (system Alt handling)
        if (SetMenu(self.hwnd, bar) == 0) return error.SetMenuFailed;
        // Committed: the old bar is no longer attached, so it (and its popups) go now; the tables swap in.
        const old = self.hmenu;
        self.hmenu = bar;
        if (old) |m| _ = DestroyMenu(m);
        self.n_menu_cmds = build.n_cmds;
        self.menu_cmds = build.cmds;
        self.n_menu_opens = build.n_opens;
        self.menu_opens = build.opens;
        self.menu_mnemonics = build.mnemonics;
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
    /// client area, then walk it: each control that maps to a native widget (`nativeWidget()`) becomes a
    /// child HWND at its arranged rect; LAYOUT-ONLY controls (panels, decorators) make no HWND — they
    /// only position their children. Records the control→HWND map so resize can reflow and WM_COMMAND can
    /// route. Resizing thereafter is handled by `relayout`; presenting again replaces the realization (below).
    ///
    /// A second `present` first tears the first realization down (every entry's window and heap), then realizes the new tree: a host that
    /// re-presents after swapping its model is a legitimate use, and building a second child set on top of the first would leave the
    /// old one visible, with its command ids shadowed. Errors: `error.OutOfMemory`, and `error.WidgetTableFull` when the tree needs more
    /// than `MAX_WIDGETS` entries (the table is checked before each window is created, so the window that did not fit does not exist
    /// and the ones before it are recorded and torn down by `deinit`).
    pub fn present(self: *Window, root: *prism.Control) RealizeError!void {
        self.teardownRealization();
        self.root = root;
        self.pointer = .{ .synth_context = false }; // a replaced tree's controls are not ours to deliver a leave into
        self.prev_radio = null;
        _ = SetWindowLongPtrW(self.hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
        // Prime this window's GDI font metrics and store them in `self.measure_ctx`. The pixel
        // LayoutContext carries a pointer to `self.measure_ctx`, so each window measures with its
        // own font — no module-level globals shared between windows.
        refreshDebugLayoutFlag();
        self.dpi = dpiForWindow(self.hwnd);
        self.pixel_metrics = win32_pixel_metrics.scaledFor(self.dpi);
        var old_font = self.reprimeMeasure();
        self.resendFont(); // the widgets are gone, but a completion shell survives (hidden) with its LISTBOX still holding the old font
        releaseMeasureFont(&old_font);
        self.pixel_metrics.tab_display_inset = tabDisplayInset(self.hwnd, self.hinst, self.measure_ctx.font); // after the font: the strip height is the font's
        self.pixel_metrics.calendar_min = calendarMin(self.hwnd, self.hinst, self.measure_ctx.font);
        self.pixel_metrics.date_picker_min = pickerMin(.datepicker, self.hwnd, self.hinst, self.measure_ctx.font);
        self.pixel_metrics.time_picker_min = pickerMin(.timepicker, self.hwnd, self.hinst, self.measure_ctx.font);
        self.pixel_metrics.separator_thick_h = edgeThickness(w32.SM_CYEDGE, self.dpi);
        self.pixel_metrics.separator_thick_v = edgeThickness(w32.SM_CXEDGE, self.dpi);
        self.layoutTree();
        try self.realize(self.hwnd, root);
        // First-present correction for the status-bar chrome: the pre-realize layoutTree had no bar HWND to measure
        // (statusBarChromeH() == 0), so the tree was one bar-height too tall. Now that the OS sized the bar, re-lay once
        // (only when a bar exists; nothing painted between realize and this).
        if (self.statusBarChromeH() != 0) self.relayout();
        // The realize pass paints the initial state; clear render-dirty so the first `sync()` tick is a
        // no-op (every control starts `needs_render = true`).
        for (self.widgets[0..self.n_widgets]) |e| e.control.needs_render = false;
        self.rerealizeShells(.restore); // an open shell's content belonged to the torn-down realization
    }

    /// Prime this window's GDI font metrics anew. The measure memo compares the whole `LayoutContext`, and the font behind `text_ctx`
    /// changed in place, so the `generation` is bumped: without it every cached size would be served for the old font and DPI.
    ///
    /// Returns the PREVIOUS context: its font (when `owns_font`) may still be selected into live children, so the caller frees it
    /// (`releaseMeasureFont`) only after re-sending them the new one, or after they are gone.
    fn reprimeMeasure(self: *Window) WinMeasureCtx {
        const old = self.measure_ctx;
        self.measure_ctx = primeMeasureFont(self.hwnd);
        self.measure_ctx.generation = old.generation +% 1;
        return old;
    }

    fn layoutTree(self: *Window) void {
        const root = self.root orelse return;
        var rc: RECT = undefined;
        _ = GetClientRect(self.hwnd, &rc);
        const w: u16 = @intCast(@max(0, rc.right - rc.left));
        var h: u16 = @intCast(@max(0, rc.bottom - rc.top));
        // The native status bar is WINDOW CHROME (CCS_BOTTOM docks at the true client bottom and ignores any layout rect): its
        // in-tree slot measures 0 (`statusbar_is_chrome`) and the tree is laid out in client-minus-bar, so no dead band sits
        // above the bar. The LIVE HWND height is authoritative (DPI-correct); before realize it subtracts 0 and `present` re-lays.
        h = win32_statusbar.clientBelowBar(h, self.statusBarChromeH());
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

    /// What a realize can refuse: allocation, or a full widget table. Invalid UTF-8 in a control's text is NOT an error (it becomes an
    /// empty caption, `Wide.initOrEmpty`), and a failed `CreateWindowExW` leaves the control without a window, as before.
    const RealizeError = error{ OutOfMemory, WidgetTableFull };

    /// Room for `n` more entries in the widget table, or `error.WidgetTableFull`. Asked BEFORE the first `CreateWindowExW` of a control:
    /// a window created and then not recorded is visible, never moved or hidden, and its command id is reused by the next widget.
    fn reserve(self: *const Window, n: usize) error{WidgetTableFull}!void {
        if (self.widgets.len - self.n_widgets < n) return error.WidgetTableFull;
    }

    /// Append an entry (a prior `reserve` made room).
    fn record(self: *Window, e: WidgetEntry) void {
        self.widgets[self.n_widgets] = e;
        self.n_widgets += 1;
        if (self.dark_levers) self.themeEntry(e, true); // a control realized into a dark window is dark from its first paint
        self.lookEntry(self.n_widgets - 1);
        if (debugStyleOn()) reportDroppedStyle(e);
    }

    /// Mark the entries from `from` as living under a host window that destroys them (`rebar_child`/`scroll_child` say which host,
    /// for placement and sync; `role` says nobody here destroys them).
    fn tagHosted(self: *Window, from: usize, comptime host: enum { rebar, scroll }) void {
        for (self.widgets[from..self.n_widgets]) |*we| {
            switch (host) {
                .rebar => we.rebar_child = true,
                .scroll => we.scroll_child = true,
            }
            switch (we.role) {
                .owns_hwnd, .shares_hwnd_with => we.role = .parent_reaps,
                .parent_reaps, .sash => {},
            }
        }
    }

    /// Project `c` and its subtree into native children of `parent` (the top-level window, a popup shell, a rebar or a scroll host).
    fn realize(self: *Window, parent: HWND, c: *prism.Control) RealizeError!void {
        // A control whose rect its sibling widgets overlay (`realize_plan.clipsSiblings`: a tab's pages),
        // sunk below them once they exist. See `sinkBelowSiblings`.
        var sink_after: HWND = null;
        if (realize_plan.realizedWidget(c)) |spec| {
            // Popup-family kinds and Tooltip are OWNED surfaces the OVERLAY RECONCILE creates for a pushed entry (`reconcileOverlay` ->
            // `realizeEntry`), not WS_CHILD widgets of the static walk, so they return here (the reconcile re-enters for a shell's CONTENTS).
            // Embedded directly in the static tree they are a silent no-HWND no-op, matching their hidden => no `children()` cell semantics.
            switch (spec.kind()) {
                .context_menu, .flyout_popup, .completion_list, .tooltip => return,
                else => {},
            }
            const r = c.rect;
            // EXHAUSTIVENESS GUARD: `mappedClass` is a `switch` with NO `else` — a new `WidgetKind` variant
            // breaks the WINDOWS cross-build here (a compile error, not a silent blank), so the native path
            // can't fall out of sync with the enum. The post-create population switch below also has no else.
            const mapped = mappedClass(spec.kind());
            // The scroll host is an APP-registered class (like PrismOwnerDraw) — lazily register it before
            // the shared CreateWindowExW below, mirroring `realizeOwnerDraw`'s `ensureOwnerDrawClass` call.
            if (spec.kind() == .scrollviewer) ensureScrollHostClass(self.hinst);
            // Table room first, so a refused control creates no window at all (a ToolBar needs one entry per button).
            try self.reserve(realize_plan.slotsNeeded(spec.kind(), if (spec.kind() == .toolbar) c.vtable.children(c) else &.{}, spec.items()));
            var buf: [512]u16 = undefined;
            const id = self.n_widgets + 1; // control id = widget index + 1 (WM_COMMAND LOWORD)
            // WS_GROUP marks the FIRST control of an auto-radio exclusion run: it goes on a radio whose group key differs from the previous
            // HWND-creating widget's (`prev_radio`, null for a non-radio) and on the first NON-radio after a run. A run is therefore one
            // group key, so two groups realized as neighbours are two runs.
            var style = mapped[1];
            // A scrollbar's axis style isn't in mappedClass (the switch returns the bare base style so its
            // exhaustiveness stays simple); inject it here from the descriptor's `horizontal` flag.
            if (spec.kind() == .scrollbar) {
                style |= if (spec.payload.scrollbar.horizontal) w32.SBS_HORZ else w32.SBS_VERT;
            }
            if (spec.kind() == .label) style = labelStyle(style, spec.payload.label.wrap);
            if (spec.kind() == .separator) style |= if (spec.payload.separator.horizontal) w32.SS_ETCHEDHORZ else w32.SS_ETCHEDVERT;
            if (spec.kind() == .datepicker and spec.payload.datepicker.allow_none) style |= w32.DTS_SHOWNONE;
            if (realize_plan.clipsSiblings(spec.kind())) style |= w32.WS_CLIPSIBLINGS;
            if (spec.isPassword()) style |= w32.ES_PASSWORD;
            if (spec.kind() == .radio) {
                const key = (if (c.vtable.radioGroup) |f| f(c) else null);
                if (key != null and self.prev_radio == key) style &= ~w32.WS_GROUP; // a continuing radio is NOT a group boundary
                // a run-opening radio keeps the WS_GROUP already in its mapped style
            } else if (self.prev_radio != null) {
                style |= w32.WS_GROUP; // first control after a radio run closes the group
            }
            // A control's text has no natural length limit (a wrapped label, a log): whole, on the heap past the stack buffer. Invalid
            // UTF-8 is an empty caption, like every row-indexed site: the control is still realized.
            // A TextArea's EDIT holds CRLF (the model speaks LF): a bare LF shows as no line break, and `editNeedsPush` compares LF views so
            // `sync` would never repair it.
            const caption_crlf: ?edit_plan.Crlf = if (spec.kind() == .textarea) textareaCrlf(spec.text) else null;
            defer if (caption_crlf) |cr| cr.deinit(std.heap.page_allocator);
            var native_buf: [prism.mnemonic.native_cap]u8 = undefined;
            const caption = nativeText(&native_buf, spec.kind(), c.mnemonics, spec.editText());
            defer caption.deinit();
            const text_w = try wide_mod.Wide.initOrEmpty(&buf, if (caption_crlf) |cr| cr.s else caption.s, std.heap.page_allocator);
            defer text_w.deinit(std.heap.page_allocator);
            // A group box paints its frame and caption over its members' rect: WS_EX_TRANSPARENT, so what it overlays is not clipped away
            // and it answers HTTRANSPARENT, and it stays above them in z-order (see `realize_plan.clipsSiblings`).
            const ex_style: DWORD = if (spec.kind() == .group) w32.WS_EX_TRANSPARENT else 0;
            const child = CreateWindowExW(
                ex_style,
                mapped[0],
                text_w.z.ptr,
                style,
                @intCast(r.x),
                @intCast(r.y),
                @intCast(r.w),
                @intCast(r.h),
                parent,
                @ptrFromInt(id), // hMenu doubles as the child's control id
                self.hinst,
                null,
            );
            if (child != null) {
                // The window's OWN DPI-scaled font, not the 96-dpi stock object: a stock-font child renders at 96 dpi while
                // `measure_ctx` budgeted at this window's DPI. Stock font only when priming failed.
                if (self.measure_ctx.font) |font| {
                    _ = SendMessageW(child, w32.WM_SETFONT, @intFromPtr(font), 1);
                } else if (GetStockObject(w32.DEFAULT_GUI_FONT)) |font| {
                    _ = SendMessageW(child, w32.WM_SETFONT, @intFromPtr(font), 1);
                }
                // A `.table`'s embedded column header (SysHeader32) HWND, captured below. `null` for every other kind.
                var table_header_hwnd: HWND = null;
                switch (spec.payload) {
                    .label, .button, .edit, .group => {}, // caption-only: set by the window text already
                    .textarea => |ta| {
                        // Caption set by CreateWindowExW already; apply the LOG stance:
                        // read_only via the runtime message (no per-kind style fork in mappedClass),
                        // and an initial tail pin so a pre-populated log opens at its end.
                        if (ta.read_only) _ = SendMessageW(child, w32.EM_SETREADONLY, 1, 0);
                        applyTextRoom(child, ta.text_room);
                        if (ta.follow_tail) {
                            _ = SendMessageW(child, w32.EM_SETSEL, 0x0FFF_FFFF, 0x0FFF_FFFF);
                            _ = SendMessageW(child, w32.EM_SCROLLCARET, 0, 0);
                        }
                    },
                    inline .checkbox, .radio => |tg| if (tg.checked) {
                        _ = SendMessageW(child, w32.BM_SETCHECK, 1, 0);
                    },
                    .progress => |pr| {
                        _ = SendMessageW(child, w32.PBM_SETRANGE32, 0, PROGRESS_RANGE);
                        _ = SendMessageW(child, w32.PBM_SETPOS, progressPos(pr.value), 0);
                    },
                    .slider => |sl| {
                        // TBM_SETRANGE lParam packs min(low word)/max(high word); we map [0,1]→0–TRACKBAR_MAX.
                        _ = SendMessageW(child, w32.TBM_SETRANGE, 1, makeLong(0, TRACKBAR_MAX));
                        _ = SendMessageW(child, w32.TBM_SETPOS, 1, trackbarPos(sl.value));
                    },
                    .combo => |cb| {
                        populateStrings(child, w32.CB_ADDSTRING, cb.items);
                        if (cb.items.len > 0) _ = SendMessageW(child, w32.CB_SETCURSEL, @min(cb.selected orelse 0, cb.items.len - 1), 0);
                        // Created at the cell height above; now that the font and items are in, give it field + list.
                        _ = MoveWindow(child, @intCast(r.x), @intCast(r.y), @intCast(r.w), comboHwndHeight(child, r.h, self.dpi), 1);
                    },
                    .listbox => |lb| {
                        populateStrings(child, w32.LB_ADDSTRING, lb.items);
                        // A List with no selection must not pre-select row 0 (-1 clears).
                        _ = SendMessageW(child, w32.LB_SETCURSEL, list_plan.indexToWParam(list_plan.selectionToPush(lb.selected, lb.items.len)), 0);
                    },
                    .tab => |tb| {
                        insertTabs(child, tb.items, c.mnemonics);
                        // Restore the selected tab: rebuildBody() recreates the strip per page switch and a fresh SysTabControl32 defaults
                        // to tab 0, so without this a click on the falsely-selected tab fires no TCN_SELCHANGE and wedges the switch.
                        // Programmatic TCM_SETCURSEL does NOT re-fire TCN_SELCHANGE (no realize loop).
                        _ = SendMessageW(child, w32.TCM_SETCURSEL, tb.selected orelse 0, 0);
                    },
                    .statusbar => {
                        const sb: *const prism.StatusBar = @fieldParentPtr("control", c);
                        setStatusParts(child, sb, layoutPx(&self.measure_ctx, &self.pixel_metrics));
                    },
                    .tree => |tr| populateTree(child, tr.nodes, tr.selected orelse 0),
                    .table => |tbl| {
                        // Whole-row hit target + double buffering, before any row exists (01M8X8EN4); mask 0 = set exactly these.
                        const lv_ex = realize_plan.listViewExStyles(spec.kind());
                        if (lv_ex != 0) _ = SendMessageW(child, w32.LVM_SETEXTENDEDLISTVIEWSTYLE, 0, lv_ex);
                        populateTable(child, tbl.columns, tbl.rows, tbl.selected orelse 0);
                        // The header is the listview's own child; record its HWND (a right-click on it reports it as the source). LVM_GETHEADER → HWND.
                        table_header_hwnd = @ptrFromInt(@as(usize, @bitCast(SendMessageW(child, w32.LVM_GETHEADER, 0, 0))));
                    },
                    .scrollbar => |sb| {
                        // Set range + page + initial position via SetScrollInfo (SIF_RANGE_PAGE_POS). The control
                        // redraws itself once positioned. The axis style was already injected above.
                        const si = scrollbarInfo(sb.value, sb.thumb_ratio);
                        _ = SetScrollInfo(child, w32.SB_CTL, &si, 1);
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
                    .separator => {
                        setAccessibleName(child, c);
                        setSeparatorRole(child);
                        const ext = self.extentOf(child, .separator, r.w, @intCast(r.h));
                        _ = MoveWindow(child, @intCast(r.x), @intCast(r.y), ext.w, ext.h, 1);
                    },
                    .datepicker => |d| {
                        pushDatePicker(child, d);
                        setAccessibleName(child, c);
                        const ext = self.extentOf(child, .datepicker, r.w, @intCast(r.h));
                        _ = MoveWindow(child, @intCast(r.x), @intCast(r.y), ext.w, ext.h, 1);
                    },
                    .timepicker => |t| {
                        setTimePickerFormat(child);
                        setAccessibleName(child, c);
                        pushTimePicker(child, t);
                        const ext = self.extentOf(child, .timepicker, r.w, @intCast(r.h));
                        _ = MoveWindow(child, @intCast(r.x), @intCast(r.y), ext.w, ext.h, 1);
                    },
                    .calendar => |d| {
                        pushCalendar(child, d);
                        setAccessibleName(child, c);
                        const ext = self.extentOf(child, .calendar, r.w, @intCast(r.h));
                        _ = MoveWindow(child, @intCast(r.x), @intCast(r.y), ext.w, ext.h, 1);
                    },
                }
                // NumericUpDown needs a companion updown spinner HWND: create it separately, link it to
                // the buddy EDIT via UDM_SETBUDDY (auto-positions the spinner, resizes both), and record
                // both HWNDs in one WidgetEntry. All other kinds use the standard single-HWND push below.
                if (spec.kind() == .numericupdown) {
                    const nud = spec.payload.numericupdown;
                    const nud_range_lo: i32 = udPos(nud.range_min);
                    const nud_range_hi: i32 = udPos(nud.range_max);
                    const nud_pos: i32 = udPos(nud.value);
                    // The spinner has no control id (hMenu = null); WM_NOTIFY/UDN_DELTAPOS carries hwndFrom, resolved via
                    // widgetByBuddyHwnd. UDS_SETBUDDYINT formats the integer into the buddy EDIT on each step; UDS_ARROWKEYS
                    // makes Up/Down drive the value; UDS_ALIGNRIGHT places the spinner on the right.
                    const spinner = CreateWindowExW(
                        0,
                        cls_updown,
                        std.unicode.utf8ToUtf16LeStringLiteral(""),
                        w32.WS_CHILD | w32.WS_VISIBLE | w32.UDS_SETBUDDYINT | w32.UDS_ARROWKEYS | w32.UDS_ALIGNRIGHT,
                        0,
                        0,
                        0,
                        0, // size/position auto-set by UDM_SETBUDDY
                        parent,
                        null, // no control id — identified by hwndFrom in WM_NOTIFY
                        self.hinst,
                        null,
                    );
                    if (spinner != null) {
                        _ = SendMessageW(spinner, w32.UDM_SETRANGE32, @bitCast(@as(isize, @intCast(nud_range_lo))), @intCast(nud_range_hi));
                        _ = SendMessageW(spinner, w32.UDM_SETBUDDY, @intFromPtr(child), 0);
                        _ = SendMessageW(spinner, w32.UDM_SETPOS32, 0, @intCast(nud_pos));
                        self.record(.{ .control = c, .hwnd = child, .kind = spec.kind(), .buddy_hwnd = spinner, .tab_page = self.realize_tab_page });
                    } else {
                        // Spinner creation failed: record a plain EDIT entry (the value text still shows).
                        self.record(.{ .control = c, .hwnd = child, .kind = spec.kind(), .tab_page = self.realize_tab_page });
                    }
                    self.prev_radio = null;
                } else if (spec.kind() == .toolbar) {
                    // A ToolBar: record the toolbar HWND as a single WidgetEntry (for MoveWindow on resize),
                    // then populate the button strip and record one entry PER CHILD so WM_COMMAND(id) routes
                    // to the right prism child. Children are NOT separately realized (we stop the recursion).
                    const bar_idx = self.n_widgets;
                    self.record(.{ .control = c, .hwnd = child, .kind = .toolbar, .tab_page = self.realize_tab_page });
                    // Button ids begin AFTER the toolbar entry itself. The first child button gets id
                    // `self.n_widgets + 1` (next available slot id). `populateToolbar` fills the HWND.
                    const tb_base_id: i32 = @intCast(self.n_widgets + 1);
                    const tb_children = c.vtable.children(c);
                    _ = populateToolbar(child, spec.items(), tb_children, tb_base_id);
                    // Record one WidgetEntry per child (same HWND; the id is tb_base_id + child_index so
                    // onCommand(id) finds the right child through the normal id→widget[id-1] lookup).
                    var ci: usize = 0;
                    for (tb_children) |tb_child| {
                        // Skip children that have no widget descriptor (composites, blank-label items) — the
                        // populateToolbar also skipped them, so their slot in spec.items() is an empty string. The
                        // capacity for every button was reserved above (`slotsNeeded` uses this same predicate).
                        const label = if (ci < spec.items().len) spec.items()[ci] else "";
                        ci += 1;
                        if (!realize_plan.toolbarButton(tb_child, label)) continue;
                        self.record(.{ .control = tb_child, .hwnd = child, .kind = .toolbar, .role = .{ .shares_hwnd_with = bar_idx }, .tab_page = self.realize_tab_page });
                    }
                    self.prev_radio = null;
                    // Do NOT recurse: the ToolBar's children are encoded as TBBUTTON entries in the native
                    // HWND; separate HWND realize of them would create duplicate ghost controls.
                    return;
                } else if (spec.kind() == .rebar) {
                    // A Rebar container: record the rebar HWND (for MoveWindow), realize each child as a child of THE REBAR (every create
                    // parents to it, so the toolbars are visible band contents), and insert each realized ToolBar as a band captioned by
                    // ITS OWN child index (a non-toolbar child, or a toolbar that failed to realize, makes no band and so shifts nothing).
                    self.record(.{ .control = c, .hwnd = child, .kind = .rebar, .tab_page = self.realize_tab_page });
                    const n_before = self.n_widgets;
                    // The rebar's own destroy reaps these; `relayout` skips their MoveWindow (the rebar manages band geometry). Runs on
                    // the error path too, so a partial realize never leaves an entry that would destroy a dead handle.
                    errdefer self.tagHosted(n_before, .rebar);
                    const dpi = dpiForWindow(child);
                    for (c.vtable.children(c), 0..) |rb_child, ci| {
                        const first = self.n_widgets;
                        try self.realize(child, rb_child);
                        // The first entry this child recorded that IS a ToolBar's own (not one of its buttons, which share its HWND).
                        const bar_hwnd: HWND = for (self.widgets[first..self.n_widgets]) |we| {
                            if (we.kind == .toolbar and we.role == .owns_hwnd) break we.hwnd;
                        } else continue;
                        insertRebarBand(child, bar_hwnd, if (ci < spec.items().len) spec.items()[ci] else "", dpi);
                    }
                    self.tagHosted(n_before, .rebar);
                    self.prev_radio = null;
                    return; // children already realized above; skip the standard recursion
                } else if (spec.kind() == .scrollviewer) {
                    // A ScrollViewer: `child` is the PrismScrollHost at the viewport's arranged rect. Set its frame-scrollbar range/page/position
                    // per axis, record the entry, then realize the single child subtree AS A CHILD OF THIS HOST (the Rebar branch's swapped-`self.hwnd`
                    // recursion). `ScrollViewer.arrangeFn` arranges its child at (0,0), so every descendant's `c.rect` is already host-local.
                    const shape = list_scroll.shapeOf(c);
                    const svp = spec.payload.scrollviewer;
                    const hinfo = scrollHostRangeInfo(list_scroll.hostContent(shape, svp.content_w, r.w), r.w, list_scroll.hostOffset(shape, svp.scroll_x));
                    const vinfo = scrollHostRangeInfo(list_scroll.hostContent(shape, svp.content_h, r.h), r.h, list_scroll.hostOffset(shape, svp.scroll_y));
                    _ = SetScrollInfo(child, w32.SB_HORZ, &hinfo, 1);
                    _ = SetScrollInfo(child, w32.SB_VERT, &vinfo, 1);
                    const sh_data = self.heap.create(ScrollHostData) catch {
                        _ = DestroyWindow(child); // no data, no host: nothing was recorded
                        return error.OutOfMemory;
                    };
                    sh_data.* = .{ .control = c, .window = self };
                    _ = SetWindowLongPtrW(child, w32.GWLP_USERDATA, @bitCast(@intFromPtr(sh_data)));
                    self.record(.{ .control = c, .hwnd = child, .kind = .scrollviewer, .sh_data = sh_data, .tab_page = self.realize_tab_page });
                    const n_before = self.n_widgets;
                    // The host's own destroy (a lower index) cascades its native children: `destroyEntry` must not destroy them again.
                    errdefer self.tagHosted(n_before, .scroll);
                    for (c.vtable.children(c)) |sv_child| {
                        try self.realize(child, sv_child); // the single child, as a scroll-host sub-window
                    }
                    self.tagHosted(n_before, .scroll);
                    // Honor a nonzero INITIAL scroll offset (rare, but correctness-complete): children were
                    // just created at their UNSCROLLED local position.
                    // A self-scrolling host's LISTBOX was created at the model's full-height rect: size it to the viewport now.
                    if (svp.scroll_x != 0 or svp.scroll_y != 0 or shape == .self_scrolling) {
                        self.repositionScrollChildren(child, svp.scroll_x, svp.scroll_y);
                    }
                    self.prev_radio = null;
                    return; // children already realized above; skip the standard trailing recursion
                } else {
                    {
                        self.record(.{
                            .control = c,
                            .hwnd = child,
                            .kind = spec.kind(),
                            .tab_page = self.realize_tab_page,
                            .header_hwnd = table_header_hwnd, // non-null only for a `.table`
                            .items_seen = list_plan.Seen.of(switch (spec.payload) {
                                inline .combo, .tab, .listbox, .statusbar, .completion_list => |p| p.items_gen,
                                else => 0,
                            }, spec.items()),
                            .sel_pushed = switch (spec.payload) {
                                // populateTree/populateTable selected the cursor's row (when it names one).
                                .tree => |tr| tree_plan.selectionAfterRebuild(tr.selected orelse 0, tr.nodes.len),
                                .table => |tbl| tree_plan.selectionAfterRebuild(tbl.selected orelse 0, tbl.rows.len),
                                inline .combo, .tab, .listbox, .statusbar, .completion_list => |p| list_plan.selectionToPush(p.selected, p.items.len),
                                else => null,
                            },
                        });
                    }
                    if (spec.kind() == .listbox) self.hookListPaging(child);
                    self.prev_radio = if (spec.kind() == .radio) (if (c.vtable.radioGroup) |f| f(c) else null) else null; // the next widget's WS_GROUP decision reads it
                    // A TabControl: pre-realize ALL page subtrees (not just the selected page `children()` exposes) so the per-page
                    // HWND show/hide cache is populated; widgets are tagged with their page index (`realize_tab_page`) and
                    // non-selected pages are hidden. `onTabSelChange` then shows/hides instead of rebuilding.
                    if (realize_plan.clipsSiblings(spec.kind())) sink_after = child;
                    if (spec.kind() == .tab) {
                        try self.realizeTabPages(parent, c);
                        sinkBelowSiblings(child);
                        return; // skip the standard children() recursion — realizeTabPages handled it
                    }
                }
            }
        } else if (c.vtable.sash) |sashFn| {
            // A split container (SplitView): its divider is one small window of its own, and BOTH panes realize as themselves in the
            // trailing recursion below (an island would rasterize a native pane into a bitmap).
            try self.realizeSash(parent, c, sashFn(c));
        } else if (realize_plan.isIsland(c)) {
            // A COMPOSITE control with no native widget, or a widget of a kind `realizes` answers false for: owner-draw it (its cell render rasterized to pixels
            // into a PrismOwnerDraw child). The whole subtree is painted by that child, so we do NOT recurse
            // into its children (they're the composite's own internal cell structure, not native widgets).
            try self.realizeOwnerDraw(parent, c);
            return;
        }
        // The semantic children of a descriptor-populated control (a table's RowItem/FieldLeaf, a tree's TreeItem/FieldLeaf, a list's rows)
        // are NOT widgets — the OS control is filled from the descriptor, and a stale `widgets[]` entry on an arena-freed cell crashed `sync`.
        // `win32_realize.zig` decides per kind (only a group descends here).
        for (realize_plan.childrenToRealize(c)) |child| try self.realize(parent, child);
        if (sink_after != null) sinkBelowSiblings(sink_after);
    }

    /// Put `hwnd` at the bottom of its parent's z-order. A later-created child is created BELOW the earlier ones (verified on
    /// Windows 2026-12-03: the first-created child is `GetWindow(parent, GW_CHILD)`), so a tab realized before
    /// its page widgets sits ABOVE them, and its `WS_CLIPSIBLINGS` (which clips only siblings above it) excluded nothing: its
    /// paint, and every hot-track repaint of a tab, covered them. Called once its subtree is realized, so the widgets inside
    /// its rect are above it and its own paint is clipped around them. Z-order is paint order only here; prism's focus
    /// order is the FocusRing, not the window list.
    fn sinkBelowSiblings(hwnd: HWND) void {
        _ = SetWindowPos(hwnd, HWND_BOTTOM, 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE);
    }

    /// Pre-realize all tab pages for the per-page HWND show/hide cache. Called right after the `.tab` HWND is created in
    /// `realize`. The selected page was already laid out by `layoutTree` and realizes normally; non-selected pages are
    /// measured + arranged here into the SAME body rect and realized hidden (SW_HIDE on every HWND created while
    /// `realize_tab_page = i`). After this, `onTabSelChange` shows/hides page widget groups instead of destroy+recreate.
    ///
    /// The body rect derives from the TabControl's arranged `c.rect` with `arrangeFn`'s geometry (`strip_h` rows for the
    /// tab bar, `frame_pad` + `page_pad` inset, via `TabControl.pageRect`), without touching `selected`. `tc.strip_h` and
    /// `tc.frame_pad` are the real control's `TCM_ADJUSTRECT` display-rect inset, probed per present and DPI change
    /// (`tabDisplayInset` -> `PixelMetrics.tab_display_inset`, read by tab_control.zig's `measureFn`); only if that probe failed
    /// are they prism's estimate (`line_height + control_pad`, a 3 px frame). `page_pad` is the theme's breathing room inside.
    fn realizeTabPages(self: *Window, parent: HWND, c: *prism.Control) RealizeError!void {
        const tc: *prism.TabControl = @fieldParentPtr("control", c);
        const n = tc.pages.len;
        if (n == 0) return;
        // Read the selected index via the public widget descriptor — the selected index is in
        // spec.selected (filled by widgetFn which calls the internal selectedIndex including sig path).
        const sel = if (c.nativeWidget()) |w| (if (w.payload == .tab) w.payload.tab.selected orelse 0 else 0) else 0;
        const r = c.rect;
        const page_rect = tc.pageRect(r);
        const page_avail = prism.Size{ .w = page_rect.w, .h = page_rect.h };
        const lx = layoutPx(&self.measure_ctx, &self.pixel_metrics);
        // A nested TabControl re-enters here from inside an outer page: keep the outer's tagging context and restore it after.
        const saved_page = self.realize_tab_page;
        defer self.realize_tab_page = saved_page;
        const tab_idx = self.n_widgets - 1; // `realize` recorded this TabControl's own entry just before calling here
        // Realize every page, tagging entries with their page index and this TabControl as owner.
        for (tc.pages, 0..) |page, i| {
            const pg = page.content;
            if (i != sel) {
                // Non-selected: must layout (measure + arrange) before realize.
                _ = pg.measure(page_avail, lx);
                pg.arrange(page_rect);
            }
            self.realize_tab_page = @intCast(i);
            const n_before = self.n_widgets;
            try self.realize(parent, pg);
            // The entries the page's own widgets recorded carry this page; a nested TabControl already tagged its pages' entries.
            for (self.widgets[n_before..self.n_widgets]) |*e| {
                if (e.tab_owner == null) {
                    e.tab_owner = tab_idx;
                    e.tab_page = @intCast(i);
                }
            }
            // Hide every HWND created for non-selected pages (the selected page's HWNDs stay visible).
            if (i != sel) {
                for (self.widgets[n_before..self.n_widgets]) |e| e.showWindows(w32.SW_HIDE);
            }
        }
    }

    /// Create the sash window for a split container at its strip (a child of `self.hwnd`: the top-level window, or the scroll host whose
    /// subtree this is) and record it as an entry. A failed `CreateWindowExW` leaves no strip (the split simply cannot be dragged); a full widget table or
    /// an allocation failure is returned.
    fn realizeSash(self: *Window, parent: HWND, c: *prism.Control, sash: prism.Sash) RealizeError!void {
        try self.reserve(1);
        ensureSashClass(self.hinst);
        const r = sash.rect;
        const child = CreateWindowExW(
            0,
            cls_sash,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_CHILD | w32.WS_VISIBLE | w32.WS_TABSTOP,
            @intCast(r.x),
            @intCast(r.y),
            @intCast(r.w),
            @intCast(r.h),
            parent,
            null,
            self.hinst,
            null,
        );
        if (child == null) return;
        const data = self.heap.create(SashData) catch {
            _ = DestroyWindow(child);
            return error.OutOfMemory;
        };
        data.* = .{ .control = c, .window = self };
        _ = SetWindowLongPtrW(child, w32.GWLP_USERDATA, @bitCast(@intFromPtr(data)));
        self.record(.{ .control = c, .hwnd = child, .kind = .label, .role = .{ .sash = data }, .sash_applied = r, .tab_page = self.realize_tab_page });
    }

    /// The strip a realized widget entry's HWND occupies in its parent's space: the sash strip for a split's sash window, else the
    /// control's own rect.
    fn entryRect(e: WidgetEntry) prism.Rect {
        if (e.isSash()) if (e.control.vtable.sash) |sf| return sf(e.control).rect;
        return e.control.rect;
    }

    /// A split's ratio moved (a drag, an arrow key, or the app's own `setRatio`): if any sash window is no longer where its model puts
    /// the strip, re-lay-out, which moves every pane and the strip itself (the same path a window resize takes).
    fn settleSashes(self: *Window) void {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.isSash() and sash_plan.needsMove(e.sash_applied, entryRect(e))) {
                self.relayout();
                return;
            }
        }
    }

    /// Create a `PrismOwnerDraw` child for a composite control at its arranged rect, store its `*Control` in
    /// a heap `OwnerDrawData` (recorded for teardown), and record it as an owner-draw widget entry (so resize
    /// reflows + repaints it). The child paints on WM_PAINT. A failed `CreateWindowExW` skips it (no native window); a full widget table or an
    /// allocation failure is returned, with the window destroyed again.
    fn realizeOwnerDraw(self: *Window, parent: HWND, c: *prism.Control) RealizeError!void {
        try self.reserve(1);
        ensureOwnerDrawClass(self.hinst);
        const r = coords.hostSlot(c).raw;
        const child = CreateWindowExW(
            0,
            cls_ownerdraw,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_CHILD | w32.WS_VISIBLE,
            @intCast(r.x),
            @intCast(r.y),
            @intCast(r.w),
            @intCast(r.h),
            parent,
            null, // no control id — owner-draw children don't route WM_COMMAND
            self.hinst,
            null,
        );
        if (child == null) return;
        const data = self.heap.create(OwnerDrawData) catch {
            _ = DestroyWindow(child);
            return error.OutOfMemory;
        };
        data.* = .{ .control = c, .window = self };
        _ = SetWindowLongPtrW(child, w32.GWLP_USERDATA, @bitCast(@intFromPtr(data)));
        self.record(.{ .control = c, .hwnd = child, .kind = .label, .owner_draw = true, .od_data = data, .tab_page = self.realize_tab_page });
        coords.settleIsland(c, odFontFor(self.dpi)); // the host pass that sized this slot laid the subtree out in pixels
    }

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
        var old_font = self.reprimeMeasure(); // bumps `LayoutContext.generation`: the relayout below must re-measure, not read the old DPI's memo
        self.pixel_metrics.tab_display_inset = tabDisplayInset(self.hwnd, self.hinst, self.measure_ctx.font); // after the font: the strip height is the font's
        self.pixel_metrics.calendar_min = calendarMin(self.hwnd, self.hinst, self.measure_ctx.font);
        self.pixel_metrics.date_picker_min = pickerMin(.datepicker, self.hwnd, self.hinst, self.measure_ctx.font);
        self.pixel_metrics.time_picker_min = pickerMin(.timepicker, self.hwnd, self.hinst, self.measure_ctx.font);
        self.pixel_metrics.separator_thick_h = edgeThickness(w32.SM_CYEDGE, self.dpi);
        self.pixel_metrics.separator_thick_v = edgeThickness(w32.SM_CXEDGE, self.dpi);
        self.resendFont();
        releaseMeasureFont(&old_font); // nothing holds it now
        self.relayout();
    }

    /// Hand the window's current font to every native child that draws with it: each `widgets` entry AND each popup shell's
    /// completion LISTBOX (a shell child, not a widget entry, and kept hidden for reuse across re-presents). WM_SETFONT is a one-shot,
    /// so this runs after every font replacement and BEFORE the old font is released (`releaseMeasureFont`).
    fn resendFont(self: *Window) void {
        const font = self.measure_ctx.font orelse return;
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.hwnd != null) _ = SendMessageW(e.hwnd, w32.WM_SETFONT, @intFromPtr(font), 1);
        }
        for (self.popup_shells[0..self.n_popup_shells]) |e| {
            if (e.data.listbox_hwnd) |lb| _ = SendMessageW(lb, w32.WM_SETFONT, @intFromPtr(font), 1);
        }
    }

    /// Re-lay-out the tree for the current client size and move every child widget to its new rect. A status bar is exempt from
    /// the move (CCS_BOTTOM auto-docks): it is forwarded a WM_SIZE to re-dock across the new width, then its panes are
    /// re-divided (`setStatusParts` against the new width) so per-pane boundaries track the resize.
    fn relayout(self: *Window) void {
        if (self.root == null) return;
        self.layoutTree();
        self.placeEntries(0, self.n_widgets);
    }

    /// Move the native windows of `widgets[lo..hi]` to their controls' arranged rects (`relayout`'s move half, which a popup shell's
    /// re-layout shares for its own range): status bars re-dock, a scroll host refreshes its range and children, a split's sash
    /// follows its strip.
    fn placeEntries(self: *Window, lo: usize, hi: usize) void {
        for (self.widgets[lo..hi]) |e| {
            if (e.kind == .statusbar) {
                _ = SendMessageW(e.hwnd, w32.WM_SIZE, 0, 0); // let the auto-docked bar re-stretch to the new width
                const sb: *const prism.StatusBar = @fieldParentPtr("control", e.control);
                setStatusParts(e.hwnd, sb, layoutPx(&self.measure_ctx, &self.pixel_metrics)); // re-divide the parts against the new bar width
                continue;
            }
            // Toolbar per-button entries share the toolbar HWND but `control` = the child Button, whose rect is toolbar-relative, so
            // MoveWindow is skipped for them (the entry whose control IS the ToolBar moves the HWND). Detect: kind == .toolbar
            // AND the control's widget kind != .toolbar.
            if (e.kind == .toolbar) {
                const is_bar_entry = if (e.control.nativeWidget()) |w| w.kind() == .toolbar else false;
                if (!is_bar_entry) continue; // per-button sub-entry — skip MoveWindow
                // This is the toolbar bar entry; fall through to MoveWindow the whole HWND below.
            }
            // Rebar child toolbars: the rebar manages its band geometry internally — skip MoveWindow for
            // any entry flagged as a rebar child (the rebar HWND entry is NOT flagged, so it gets moved).
            if (e.rebar_child) continue;
            if (e.isSash()) continue; // the strip is placed below, once every pane has moved
            const r = e.control.rect;
            // A scroll host's children are placed by `repositionScrollChildren` (scroll offset, self-scrolling viewport fill), driven
            // from the host's own entry above them; a flat MoveWindow to the model rect here would undo that. Only the move is
            // skipped: a nested ScrollViewer entry still refreshes its own range and children below, a spinner still re-links.
            if (!e.scroll_child) {
                const hwnd_h: i32 = if (e.kind == .combo) comboHwndHeight(e.hwnd, r.h, self.dpi) else @intCast(r.h);
                const ext = self.extentOf(e.hwnd, e.kind, r.w, hwnd_h);
                _ = MoveWindow(e.hwnd, @intCast(r.x), @intCast(r.y), ext.w, ext.h, 1);
            }
            // For a numericupdown, re-issue UDM_SETBUDDY so the spinner auto-repositions alongside the
            // newly moved EDIT (UDS_ALIGNRIGHT positions it on initial link; a re-link re-positions it).
            if (e.kind == .numericupdown) {
                if (e.buddy_hwnd) |sp| {
                    _ = SendMessageW(sp, w32.UDM_SETBUDDY, @intFromPtr(e.hwnd), 0);
                    // The re-link shows the spinner, whatever page its buddy is on: it follows the buddy's own visibility.
                    const buddy_shown = (@as(u64, @bitCast(GetWindowLongPtrW(e.hwnd, w32.GWL_STYLE))) & w32.WS_VISIBLE) != 0;
                    _ = ShowWindow(sp, if (buddy_shown) w32.SW_SHOW else w32.SW_HIDE);
                }
            }
            // An owner-draw child must re-rasterize at the new size: MoveWindow + the class's CS_HREDRAW|
            // CS_VREDRAW already invalidate it, but force a repaint so the cell grid re-tiles cleanly.
            if (e.owner_draw) _ = InvalidateRect(e.hwnd, null, 1);
            // A scroll host's viewport just moved to `r`: refresh both axes' SetScrollInfo range/page against the new size (the
            // max scroll position shifts with it) and re-derive child positions from the re-clamped offset. `scroll_child`
            // entries need no special handling above (their MoveWindow is relative to the host, their ACTUAL win32 parent).
            if (e.kind == .scrollviewer) {
                self.pushScrollHost(&e);
            }
        }
        // Each split's sash window follows its strip. Under a scroll host the host's own reposition (above, via `entryRect`) already
        // placed it with the scroll offset, so only the bookkeeping applies.
        for (self.widgets[lo..hi]) |*e| {
            if (!e.isSash()) continue;
            const r = entryRect(e.*);
            if (!e.scroll_child) _ = MoveWindow(e.hwnd, @intCast(r.x), @intCast(r.y), @intCast(r.w), @intCast(r.h), 1);
            e.sash_applied = r;
        }
    }

    /// Push a `.scrollviewer` entry's model state natively: both axes' range/page/pos, then its children's positions.
    fn pushScrollHost(self: *Window, e: *const WidgetEntry) void {
        const widget = e.control.nativeWidget() orelse return;
        if (widget.payload != .scrollviewer) return;
        const sv = widget.payload.scrollviewer;
        const vp = e.control.rect;
        const shape = list_scroll.shapeOf(e.control);
        const hinfo = scrollHostRangeInfo(list_scroll.hostContent(shape, sv.content_w, vp.w), vp.w, list_scroll.hostOffset(shape, sv.scroll_x));
        const vinfo = scrollHostRangeInfo(list_scroll.hostContent(shape, sv.content_h, vp.h), vp.h, list_scroll.hostOffset(shape, sv.scroll_y));
        _ = SetScrollInfo(e.hwnd, w32.SB_HORZ, &hinfo, 1);
        _ = SetScrollInfo(e.hwnd, w32.SB_VERT, &vinfo, 1);
        self.repositionScrollChildren(e.hwnd, sv.scroll_x, sv.scroll_y);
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
        const he = self.scrollHostEntry(host);
        const shape: list_scroll.Shape = if (he) |h| list_scroll.shapeOf(h.control) else .host_scrolls;
        const vp = if (he) |h| h.control.rect else prism.Rect{};
        for (self.widgets[0..self.n_widgets]) |we| {
            if (GetParent(we.hwnd) != host) continue;
            const rc = entryRect(we);
            const pl = list_scroll.placement(shape, rc, scroll_x, scroll_y, vp.w, vp.h);
            const hwnd_h: i32 = if (we.kind == .combo) comboHwndHeight(we.hwnd, pl.h, self.dpi) else @intCast(pl.h);
            const ext = self.extentOf(we.hwnd, we.kind, pl.w, hwnd_h);
            _ = MoveWindow(we.hwnd, pl.x, pl.y, ext.w, ext.h, 1);
        }
    }

    /// PgUp/PgDn in the LISTBOX `hwnd` (`listHookProc`). True when handled: a list in a scroll host that does the scrolling selects the
    /// row a viewport's worth of rows away and goes through the same path a click does (`onCommand` -> `setSelected` -> `revealListRow`).
    fn pageList(self: *Window, hwnd: HWND, dir: list_scroll.PageDir) bool {
        for (self.widgets[0..self.n_widgets], 0..) |e, i| {
            if (e.hwnd != hwnd) continue;
            if (e.kind != .listbox or !e.scroll_child) return false;
            const he = self.scrollHostEntry(GetParent(hwnd)) orelse return false;
            if (!list_scroll.pagesByHost(list_scroll.shapeOf(he.control))) return false;
            const sv: *prism.ScrollViewer = @fieldParentPtr("control", he.control);
            const item_h: isize = SendMessageW(hwnd, w32.LB_GETITEMHEIGHT, 0, 0);
            const slice = list_scroll.visibleSliceH(e.control.rect.y, e.control.rect.h, sv.scroll_y, he.control.rect.h);
            const rows = list_scroll.pageRows(slice, std.math.lossyCast(u16, item_h));
            const count: usize = @intCast(@max(0, SendMessageW(hwnd, w32.LB_GETCOUNT, 0, 0)));
            const target = list_scroll.pageTarget(dir, list_plan.selectionFromReply(SendMessageW(hwnd, w32.LB_GETCURSEL, 0, 0)), count, rows) orelse return true;
            _ = SendMessageW(hwnd, w32.LB_SETCURSEL, target, 0);
            self.onCommand(@intCast(i + 1), w32.LBN_SELCHANGE);
            return true;
        }
        return false;
    }

    /// Subclass the just-registered LISTBOX entry (the last one) for `pageList`; a failure leaves it paging natively.
    fn hookListPaging(self: *Window, hwnd: HWND) void {
        if (self.n_widgets == 0) return;
        const e = &self.widgets[self.n_widgets - 1];
        if (e.hwnd != hwnd) return;
        const hook = self.heap.create(ListHook) catch return;
        hook.* = .{ .orig = GetWindowLongPtrW(hwnd, w32.GWLP_WNDPROC), .window = self };
        _ = SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(hook)));
        _ = SetWindowLongPtrW(hwnd, w32.GWLP_WNDPROC, @bitCast(@intFromPtr(&listHookProc)));
        e.lb_hook = hook;
    }

    /// A list the user just moved a selection in, inside a scroll host that does the scrolling (other content shares the
    /// ScrollViewer): bring the row into the host's viewport. A self-scrolling LISTBOX already scrolled itself (`win32_listscroll`).
    fn revealListRow(self: *Window, e: WidgetEntry, sel: usize) void {
        if (!e.scroll_child) return;
        const he = self.scrollHostEntry(GetParent(e.hwnd)) orelse return;
        var item: RECT = undefined;
        if (SendMessageW(e.hwnd, w32.LB_GETITEMRECT, sel, @bitCast(@intFromPtr(&item))) < 0) return;
        const sv: *prism.ScrollViewer = @fieldParentPtr("control", he.control);
        const before = .{ sv.scroll_x, sv.scroll_y };
        if (!list_scroll.revealRow(list_scroll.shapeOf(he.control), sv, e.control.rect.y, item.top, item.bottom - item.top)) return;
        // Already in view (the usual case on the sync after a user click, whose LBN_SELCHANGE revealed it): nothing to push.
        if (before[0] == sv.scroll_x and before[1] == sv.scroll_y) return;
        // The host's own sync arm precedes its children in `widgets`, so under `sync` it already ran this pass with the old offset:
        // push the moved offset's range and child positions now (and mark the host clean, as that arm would).
        self.pushScrollHost(he);
        he.control.needs_render = false;
    }

    /// The `.scrollviewer` entry whose HWND is `host`, or null.
    fn scrollHostEntry(self: *Window, host: HWND) ?*const WidgetEntry {
        for (self.widgets[0..self.n_widgets]) |*we| {
            if (we.kind == .scrollviewer and we.hwnd == host) return we;
        }
        return null;
    }

    /// Push reactive model changes to the native widgets — the MVVM loop's native half. A bound `Signal` change updates the
    /// prism `Control` (sets `needs_render`); this walks the realized widget map and, for each control flagged dirty,
    /// RE-READS its `widget()` descriptor and pushes it to the HWND (`SetWindowTextW` for a caption, `BM_SETCHECK` for a
    /// checkbox, ...). The dirty flag is cleared after pushing, so a clean tick costs only the scan.
    ///
    /// The app calls this from its message loop (a `WM_TIMER` tick, see `startSync`) or after dispatching input. It does NOT
    /// relayout: the widget keeps its arranged rect, so a measure-affecting change must also call `relayout`.
    pub fn sync(self: *Window) void {
        self.syncPush();
        self.followTabSelection(); // a model-side tab change (a chord, a bound Signal) moves the strip too, so the two never disagree
    }

    fn syncPush(self: *Window) void {
        // The overlay reconcile rides the SAME model->view fold (rendering-projections.md §3a item 1), gated on the layer's change
        // generation read through this window's OWN last-seen value. `bounds` is published here so a control that opens an entry
        // sizes and clamps it against the LIVE surface, which under a native run is the client area in PIXELS.
        if (self.overlay) |layer| {
            var rc: RECT = undefined;
            _ = GetClientRect(self.hwnd, &rc);
            const client = coords.sizeFromExtent(.host_px, rc.right - rc.left, rc.bottom - rc.top);
            layer.bounds = .{ .w = client.w, .h = client.h };
            if (layer.changedSince(&self.overlay_seen)) self.reconcileOverlay();
        }
        self.settleSashes(); // a model-driven ratio (an app's `setRatio`, a Signal) moves the strip: lay out before the pushes below
        for (self.widgets[0..self.n_widgets]) |*e| {
            if (e.isSash()) continue; // the strip carries no model state of its own; `settleSashes` above is its whole sync
            // An owner-draw composite re-rasterizes on a model change ANYWHERE in its subtree: a `.visual` invalidate marks only the
            // touched node, and a composite's dirty node is usually a CHILD (a Repl keystroke dirties its Console, never the root),
            // so gating on the root's flag missed keystrokes. Its WM_PAINT re-renders the whole Surface; flags clear here.
            if (e.owner_draw) {
                if (e.od_data) |d| if (d.uia) |i| i.noteSync(); // a client's next read sees the tree as this sync left it
                if (subtreeNeedsRender(e.control)) {
                    _ = InvalidateRect(e.hwnd, null, 1);
                    clearSubtreeRender(e.control);
                }
                continue;
            }
            if (!e.control.needs_render) continue;
            const spec = e.control.nativeWidget() orelse continue;
            if (!realize_plan.syncReadsPayloadOf(e.kind, spec)) {
                // The descriptor's kind changed since realize: its arm would read the wrong payload. Skip, say so once per change.
                std.log.warn("win32 sync: a {s} entry's control now describes a {s}; not pushed", .{ @tagName(e.kind), @tagName(spec.kind()) });
                e.control.needs_render = false;
                continue;
            }
            switch (e.kind) {
                .label, .button, .edit, .group => {
                    // `group` caption + the text leaves: SetWindowTextW (a groupbox's title IS its window text).
                    var buf: [512]u16 = undefined;
                    if (e.kind == .label) { // `wrap` may have changed since realize: restyle, then the text push repaints
                        const cur: DWORD = @truncate(@as(usize, @bitCast(GetWindowLongPtrW(e.hwnd, w32.GWL_STYLE))));
                        const want = labelStyle(cur, spec.payload.label.wrap);
                        if (want != cur) _ = SetWindowLongPtrW(e.hwnd, w32.GWL_STYLE, @bitCast(@as(usize, want)));
                    }
                    // An EDIT that already holds the model's text (the user just typed it) is left alone: a push resets its caret.
                    if (e.kind == .edit) { // the mask may have toggled since realize
                        const cur: DWORD = @truncate(@as(usize, @bitCast(GetWindowLongPtrW(e.hwnd, w32.GWL_STYLE))));
                        if (edit_plan.passwordCharChange(cur & w32.ES_PASSWORD != 0, spec.isPassword(), if (cur & w32.ES_PASSWORD != 0 or !spec.isPassword()) 0 else maskChar(self.hwnd, self.hinst))) |ch| {
                            _ = SendMessageW(e.hwnd, w32.EM_SETPASSWORDCHAR, ch, 0);
                            _ = InvalidateRect(e.hwnd, null, 1);
                        }
                    }
                    const push = e.kind != .edit or editNeedsPush(e.hwnd, .edit, spec.editText());
                    var native_buf: [prism.mnemonic.native_cap]u8 = undefined;
                    const caption = nativeText(&native_buf, e.kind, e.control.mnemonics, spec.editText());
                    defer caption.deinit();
                    if (!push) {} else if (wide_mod.Wide.init(&buf, caption.s, std.heap.page_allocator)) |w| {
                        defer w.deinit(std.heap.page_allocator);
                        g_edit_echo.enter(); // SetWindowTextW sends EN_CHANGE synchronously: our push, not the user's edit
                        defer g_edit_echo.leave();
                        _ = SetWindowTextW(e.hwnd, w.z.ptr);
                    } else |_| {}
                },
                .textarea => {
                    const ta = spec.payload.textarea;
                    // Same push as `.edit` (`spec.text` is LF from the model; converted here to the EDIT's CRLF) but through the LARGE module scratch: a chat-log
                    // TextArea is thousands of bytes, and a 512-unit stack buffer makes toWide FAIL so the push would vanish. Read the scroll
                    // state BEFORE the push resets it: at-bottom iff nPos + nPage > nMax (`nMax` is inclusive); a scrollbar-less log reads pinned.
                    // `read_only` and the limit are runtime state of the EDIT: re-apply when the model's differ (the realize-time send is not enough).
                    const style: DWORD = @truncate(@as(usize, @bitCast(GetWindowLongPtrW(e.hwnd, w32.GWL_STYLE))));
                    if ((style & w32.ES_READONLY != 0) != ta.read_only) _ = SendMessageW(e.hwnd, w32.EM_SETREADONLY, @intFromBool(ta.read_only), 0);
                    const push = editNeedsPush(e.hwnd, .textarea, spec.text); // the user's typing is already in the EDIT: a push resets its caret
                    var si = SCROLLINFO{ .fMask = w32.SIF_RANGE_PAGE_POS };
                    const was_at_bottom = if (ta.follow_tail and GetScrollInfo(e.hwnd, w32.SB_VERT, &si) != 0)
                        win32_scroll.atBottom(si.nPos, si.nPage, si.nMax)
                    else
                        true;
                    if (push) _ = SendMessageW(e.hwnd, w32.EM_SETLIMITTEXT, 0x7FFF_FFFE, 0); // a model push is not the user typing; the limit is re-stated below
                    defer applyTextRoom(e.hwnd, ta.text_room);
                    const crlf = if (push) textareaCrlf(spec.text) else null;
                    defer if (crlf) |c| c.deinit(std.heap.page_allocator);
                    if (!push or crlf == null) {} else if (wide_mod.Wide.init(&textarea_wide_buf, crlf.?.s, std.heap.page_allocator)) |w| {
                        defer w.deinit(std.heap.page_allocator);
                        g_edit_echo.enter(); // see `.edit` above
                        defer g_edit_echo.leave();
                        // SetWindowTextW resets the first visible line and the caret to the top: read both first.
                        const first_line: u32 = @truncate(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.EM_GETFIRSTVISIBLELINE, 0, 0))));
                        var sel_s: u32 = 0;
                        var sel_e: u32 = 0;
                        _ = SendMessageW(e.hwnd, w32.EM_GETSEL, @intFromPtr(&sel_s), @bitCast(@intFromPtr(&sel_e)));
                        _ = SetWindowTextW(e.hwnd, w.z.ptr);
                        const new_lines: u32 = @truncate(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.EM_GETLINECOUNT, 0, 0))));
                        const new_len: u32 = @truncate(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.WM_GETTEXTLENGTH, 0, 0))));
                        switch (win32_textscroll.decide(first_line, .{ .start = sel_s, .end = sel_e }, new_lines, new_len, ta.follow_tail, was_at_bottom)) {
                            .repin => {
                                // The LOG stance: pin the view to the end (caret to the text end, then scroll it into view) ONLY when the
                                // reader was already at the bottom; a paged-up reader must not be yanked down by every arriving message.
                                // Paging back to the bottom re-pins.
                                _ = SendMessageW(e.hwnd, w32.EM_SETSEL, 0x0FFF_FFFF, 0x0FFF_FFFF);
                                _ = SendMessageW(e.hwnd, w32.EM_SCROLLCARET, 0, 0);
                            },
                            .restore => |r| {
                                // Selection first (EM_SETSEL does not scroll), then the relative line scroll from wherever the reset left the view.
                                _ = SendMessageW(e.hwnd, w32.EM_SETSEL, r.sel.start, r.sel.end);
                                const cur: u32 = @truncate(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.EM_GETFIRSTVISIBLELINE, 0, 0))));
                                const d = win32_textscroll.scrollDelta(r.line, cur);
                                if (d != 0) _ = SendMessageW(e.hwnd, w32.EM_LINESCROLL, 0, d);
                            },
                        }
                    } else |_| {}
                },
                .checkbox, .radio => {
                    pushCaptionIfChanged(e.hwnd, e.kind, e.control.mnemonics, spec.text); // a label changed at runtime
                    _ = SendMessageW(e.hwnd, w32.BM_SETCHECK, if (spec.payload == .checkbox) (if (spec.payload.checkbox.checked) 1 else 0) else (if (spec.payload.radio.checked) 1 else 0), 0);
                },
                .progress => {
                    _ = SendMessageW(e.hwnd, w32.PBM_SETPOS, progressPos(spec.payload.progress.value), 0);
                },
                .slider => {
                    _ = SendMessageW(e.hwnd, w32.TBM_SETPOS, 1, trackbarPos(spec.payload.slider.value));
                },
                // The strings were pushed once at realize; refill when the model's items moved on (`List.setItems`), else just the
                // selection. Either push runs under `g_list_echo` so no notification it raises reads as a user's pick.
                .combo, .listbox => {
                    const lst: prism.NativeWidget.Items = switch (spec.payload) {
                        inline .combo, .listbox => |p| p,
                        else => unreachable,
                    };
                    const is_combo = e.kind == .combo;
                    g_list_echo.enter();
                    defer g_list_echo.leave();
                    if (list_plan.needsRefill(e.items_seen, lst.items_gen, lst.items)) {
                        const old_len = e.items_seen.len;
                        e.items_seen = list_plan.Seen.of(lst.items_gen, lst.items);
                        _ = SendMessageW(e.hwnd, w32.WM_SETREDRAW, 0, 0);
                        _ = SendMessageW(e.hwnd, if (is_combo) w32.CB_RESETCONTENT else w32.LB_RESETCONTENT, 0, 0);
                        populateStrings(e.hwnd, if (is_combo) w32.CB_ADDSTRING else w32.LB_ADDSTRING, lst.items);
                        _ = SendMessageW(e.hwnd, w32.WM_SETREDRAW, 1, 0);
                        // The combo's HWND height counts its list rows (`comboHwndHeight`); the layout rect is unchanged.
                        if (is_combo and list_plan.comboNeedsResize(old_len, lst.items.len)) {
                            _ = SetWindowPos(e.hwnd, null, 0, 0, @intCast(e.control.rect.w), comboHwndHeight(e.hwnd, e.control.rect.h, self.dpi), w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
                        }
                        _ = InvalidateRect(e.hwnd, null, 1);
                    }
                    const sel = list_plan.selectionToPush(lst.selected, lst.items.len);
                    _ = SendMessageW(e.hwnd, if (is_combo) w32.CB_SETCURSEL else w32.LB_SETCURSEL, list_plan.indexToWParam(sel), 0);
                    // A selection the app moved (setSelected, a bound Signal) is revealed in a host that scrolls; an unchanged one is not.
                    if (!is_combo) {
                        const shape: list_scroll.Shape = if (e.scroll_child) (if (self.scrollHostEntry(GetParent(e.hwnd))) |h| list_scroll.shapeOf(h.control) else .self_scrolling) else .self_scrolling;
                        if (list_scroll.revealOnPush(shape, e.sel_pushed, sel)) self.revealListRow(e.*, sel.?);
                        e.sel_pushed = sel;
                    }
                },
                // The tab strip's selected page is OS-driven; `TCN_SELCHANGE` swaps the page content, so there is no sync push.
                .tab => {},
                // Re-push the pane texts (a bound pane Signal changed) — re-divides parts + sets each text.
                .statusbar => {
                    const sb: *const prism.StatusBar = @fieldParentPtr("control", e.control);
                    setStatusParts(e.hwnd, sb, layoutPx(&self.measure_ctx, &self.pixel_metrics));
                },
                // A native tree/table content change is reconciled incrementally (changed cells/labels, trailing rows) so the OS-owned
                // selection and a tree's expand/collapse survive; a structural tree change falls back to clear+repopulate in `syncTree`.
                // The cursor is pushed only when the app moved it off `sel_pushed` (01M8SF097), echo-guarded.
                .tree => syncTree(e.hwnd, spec.payload.tree.nodes, spec.payload.tree.selected orelse 0, &e.sel_pushed),
                .table => syncTable(e.hwnd, spec.payload.table.columns, spec.payload.table.rows, spec.payload.table.selected orelse 0, &e.sel_pushed),
                .scrollbar => {
                    // Model value or thumb_ratio changed: update the native scrollbar's pos/page/range.
                    const si = scrollbarInfo(spec.payload.scrollbar.value, spec.payload.scrollbar.thumb_ratio);
                    _ = SetScrollInfo(e.hwnd, w32.SB_CTL, &si, 1);
                },
                .numericupdown => {
                    // Push the new value to the updown spinner via UDM_SETPOS32. UDS_SETBUDDYINT will
                    // auto-format the integer into the buddy EDIT, so the visible text stays in sync.
                    const nud_val = spec.payload.numericupdown.value;
                    const nud_pos: i32 = udPos(nud_val);
                    // Not while the EDIT already shows the model's number (the user's typing): setting its text again moves the caret.
                    const typed = readEditText(e.hwnd);
                    defer if (typed) |t| t.deinit(std.heap.page_allocator);
                    const push = if (typed) |t| edit_plan.nudNeedsPush(t.text(), nud_val) else true;
                    if (push) if (e.buddy_hwnd) |sp| {
                        g_edit_echo.enter(); // UDS_SETBUDDYINT writes the buddy's text, which sends EN_CHANGE synchronously: ours, not the user's
                        defer g_edit_echo.leave();
                        _ = SendMessageW(sp, w32.UDM_SETPOS32, 0, @intCast(nud_pos));
                    };
                },
                // Toolbar buttons are OS-drawn and enabled/disabled by the OS, and the HWND entry and each button-child entry share one
                // HWND: only the dirty flag needs clearing, there is no push for static buttons.
                .toolbar => {},
                // Rebar: the container geometry is static (bands are resize-by-user); no sync push needed.
                .rebar => {},
                // A model-driven scroll change (e.g. `ensureVisible`, or a Signal that resized the child
                // content) — re-push both axes' range/page/pos and reposition the realized children to
                // match, converging with a native scrollbar-drag's own immediate push (`scrollHostProc`).
                .scrollviewer => self.pushScrollHost(e),
                // Popup-family kinds + Tooltip never produce a WidgetEntry (`realize()` returns before
                // pushing one for them — see there), so `e.kind` can never actually be one of these.
                .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
                // A rule holds no value: the orientation is the style it was created with.
                .separator => setAccessibleName(e.hwnd, e.control),
                // The model's value drives the picker (DTM_SETSYSTEMTIME, skipped when it already shows it).
                .datepicker => {
                    pushDatePicker(e.hwnd, spec.payload.datepicker);
                    setAccessibleName(e.hwnd, e.control);
                },
                .timepicker => {
                    pushTimePicker(e.hwnd, spec.payload.timepicker);
                    setAccessibleName(e.hwnd, e.control);
                },
                // The model's date drives the control (MCM_SETCURSEL, which sends no notification, so there is no echo to guard).
                .calendar => {
                    pushCalendar(e.hwnd, spec.payload.calendar);
                    setAccessibleName(e.hwnd, e.control);
                },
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

    /// One WM_CHAR code unit → a scalar → a `Keystroke` (`fromTyped`: a control code is its chord, anything else text) → the ring. wgz's
    /// assembler folds a UTF-16 surrogate pair (two WM_CHARs) into one codepoint and drops an unpaired half. Its result is not
    /// filtered through `isTextCodepoint`: Enter, Tab and Backspace arrive here as control codes and `charKeystroke` makes their chords.
    fn onChar(self: *Window, cu: u16) void {
        const cp = self.chars.push(cu) orelse return;
        const ks = keys.charKeystroke(cp) orelse return;
        self.routeKey(ks);
    }

    /// The modifier state at the message being handled (GetKeyState reflects the queue, not the live keyboard).
    fn currentMods() prism.Mods {
        return .{
            .shift = GetKeyState(w32.VK_SHIFT) < 0,
            .ctrl = GetKeyState(w32.VK_CONTROL) < 0,
            .alt = GetKeyState(w32.VK_MENU) < 0,
            .meta = GetKeyState(w32.VK_LWIN) < 0 or GetKeyState(w32.VK_RWIN) < 0,
        };
    }

    /// One WM_KEYDOWN/WM_KEYUP aimed at THIS window's own keyboard focus, as a physical-key edge through the pairing table
    /// (the overlay's key owner, then the focused control's `on_key_edge`). True = consumed: the pump then neither translates
    /// it (no WM_CHAR for a key a control took as a key) nor dispatches it. A native child with focus gets its keys from
    /// the OS directly, so only what the top-level key path reaches today (cell composites, owner-draw islands) sees edges.
    /// A key `prism.Key` does not name is unconsumed. Not yet run on real Windows (01KYPBMPZ).
    fn onKeyEdge(self: *Window, is_down: bool, lparam: isize) bool {
        const d = keys.decode(is_down, lparam) orelse return false;
        const consumed = self.key_edges.route(self.overlay, null, self.focus_ring, keys.edge(d, currentMods()));
        if (consumed) self.afterKey();
        return consumed;
    }

    /// Repaint every owner-draw island: its `Surface.host_focused` (`paintOwnerDraw`) changed with the keyboard or the activation.
    fn invalidateIslands(self: *Window) void {
        for (self.widgets[0..self.n_widgets]) |e| if (e.owner_draw) {
            _ = InvalidateRect(e.hwnd, null, 1);
        };
    }

    /// Synthetic ups to every consumer still holding a key (WM_KILLFOCUS).
    fn releaseKeys(self: *Window) void {
        if (self.key_edges.heldCount() == 0) return;
        self.key_edges.releaseAll();
        self.afterKey();
    }

    /// The decode context a mouse message needs from the OS: Alt and the Windows key (not in `wParam`), and for a wheel the lines and
    /// characters per detent and where `hwnd`'s client origin is (a wheel's point is in screen coordinates). The two system settings
    /// are read per wheel message, not cached: they change in Control Panel while the program runs.
    fn pointerCtx(hwnd: HWND, msg: UINT) ptr.Ctx {
        var ctx = ptr.Ctx{
            .alt = GetKeyState(w32.VK_MENU) < 0,
            .meta = GetKeyState(w32.VK_LWIN) < 0 or GetKeyState(w32.VK_RWIN) < 0,
        };
        if (msg == w32.WM_MOUSEWHEEL or msg == w32.WM_MOUSEHWHEEL) {
            var lines: UINT = ctx.wheel_lines;
            if (SystemParametersInfoW(w32.SPI_GETWHEELSCROLLLINES, 0, &lines, 0) != 0) ctx.wheel_lines = lines;
            var chars: UINT = ctx.wheel_chars;
            if (SystemParametersInfoW(w32.SPI_GETWHEELSCROLLCHARS, 0, &chars, 0) != 0) ctx.wheel_chars = chars;
            var origin = POINT{ .x = 0, .y = 0 };
            if (ScreenToClient(hwnd, &origin) != 0) ctx.client_from_screen = .{ .x = origin.x, .y = origin.y };
        }
        return ctx;
    }

    /// Arm the one-shot `WM_MOUSELEAVE` for `hwnd` on its first move after a leave (`TrackMouseEvent` is spent by each leave).
    fn trackLeave(hwnd: HWND, tracker: *ptr.Tracker, in: prism.PointerInput) void {
        switch (in) {
            .move => if (tracker.moved()) {
                var t = TRACKMOUSEEVENT{ .dwFlags = w32.TME_LEAVE, .hwndTrack = hwnd };
                if (TrackMouseEvent(&t) == 0) tracker.left(); // not armed: try again on the next move
            },
            .leave => tracker.left(),
            else => {},
        }
    }

    /// Hold the OS capture while the router wants it (a control holds capture, or a button is still down: its release must reach
    /// this window outside the client area too), and give it back after.
    fn settleCapture(hwnd: HWND, want: bool) void {
        switch (ptr.captureAction(want, GetCapture() == hwnd)) {
            .set => _ = SetCapture(hwnd),
            .release => _ = ReleaseCapture(),
            .none => {},
        }
    }

    /// One mouse message aimed at THIS window's own client area, through its router. True = swallow it (a wheel that moved something);
    /// false = let `DefWindowProcW` have it. A point inside an owner-draw island's slot is never hit-tested here (the island's
    /// descendants are in cells): a wheel there is forwarded to the island's HWND, a hover there is a leave. The scene carries no
    /// overlay: a popup shell is its own HWND, and an island-anchored entry's rect is in cells (`onOutsideClick`).
    /// Not yet run on real Windows (01M8QEP4K).
    fn onPointer(self: *Window, msg: UINT, wparam: WPARAM, lparam: LPARAM) bool {
        const root = self.root orelse return false;
        var in = ptr.decode(.host_px, msg, wparam, lparam, pointerCtx(self.hwnd, msg)) orelse return false;
        if (in == .wheel and self.wheel_bubbling) return false; // an island or scroll host already took its turn at this one
        // A point in an island's slot is never hit-tested in the host tree (`coords.hostRoute`): a down there is the island's, a
        // move there a leave, and an up there that ends a press begun on the host area still reaches the router (as a missed up),
        // or the router and the OS capture would stay held with every island dead.
        switch (coords.hostRoute(root, in, self.pointer.capture != null, self.pointer.buttons.any())) {
            .decline => return false,
            .forward_island => |isl| {
                for (self.widgets[0..self.n_widgets]) |e| {
                    if (!e.owner_draw or e.control != isl) continue;
                    self.wheel_bubbling = true; // the island's own bubbling must not come back here
                    defer self.wheel_bubbling = false;
                    _ = SendMessageW(e.hwnd, msg, wparam, lparam);
                    return true;
                }
                return false;
            },
            .route => |r| in = r,
        }
        trackLeave(self.hwnd, &self.track, in);
        // Light-dismiss FIRST (§3a item 4): a non-activating overlay surface never fires `WA_INACTIVE`, so a click that misses every
        // open entry is what closes it — through the layer, never by hiding a window whose entry stays open.
        switch (in) {
            .down => |s| if (s.button == .primary) self.onOutsideClick(),
            else => {},
        }
        const res = self.pointer.input(.{ .root = root, .ring = self.focus_ring }, in);
        settleCapture(self.hwnd, res.captured or self.pointer.buttons.any());
        const wheel = in == .wheel;
        if (res.consumed or res.hover_changed or in == .up or in == .cancel) self.sync();
        return wheel and res.consumed;
    }

    /// One `WM_CONTEXTMENU` that reached the top level (`wparam` = the HWND it began at, `lparam` the screen point or -1 for the keyboard,
    /// decided in `win32_context.zig`). A native TableView's ListView resolves the row (`LVM_SUBITEMHITTEST` at the point, the focused item
    /// for the keyboard) and hands it to `TableView.requestContext` with the point in this window's client pixels (the layout space an
    /// overlay push takes); the window and an island route a `context` input through their own router, the keyboard through the key path.
    /// True = a control took it (swallow); false keeps the OS default (an EDIT's own menu).
    fn onContextMenu(self: *Window, wparam: WPARAM, lparam: LPARAM) bool {
        const root = self.root orelse return false;
        const src_hwnd: HWND = @ptrFromInt(wparam);
        var entry: ?WidgetEntry = null;
        var src: ctxreq.Source = .other;
        if (src_hwnd == self.hwnd) {
            src = .window;
        } else for (self.widgets[0..self.n_widgets]) |e| {
            if (e.hwnd != src_hwnd and !(e.header_hwnd != null and e.header_hwnd == src_hwnd)) continue;
            entry = e;
            src = if (e.owner_draw) .island else if (e.kind == .table) .table else if (e.kind == .tree) .tree else .other;
            break;
        }
        const origin = ctxreq.originFromLParam(lparam);
        switch (ctxreq.plan(src, origin)) {
            .default => return false,
            .table_at => |sp| {
                const e = entry orelse return false;
                const tv = prism.TableView.fromControl(e.control) orelse return false;
                var in_list = POINT{ .x = sp.x, .y = sp.y };
                _ = ScreenToClient(e.hwnd, &in_list);
                var hit = ctxreq.HitTestInfo{ .x = in_list.x, .y = in_list.y };
                _ = SendMessageW(e.hwnd, w32.LVM_SUBITEMHITTEST, 0, @bitCast(@intFromPtr(&hit)));
                var in_top = POINT{ .x = sp.x, .y = sp.y };
                _ = ScreenToClient(self.hwnd, &in_top);
                const row = if (ctxreq.rowFromItem(hit.item)) |r| prism.DisplayRow.at(r) else null;
                const took = tv.requestContext(row, std.math.lossyCast(u16, in_top.x), std.math.lossyCast(u16, in_top.y), .pointer);
                if (took) self.sync();
                return took;
            },
            .tree_at => |sp| {
                const e = entry orelse return false;
                const tv = prism.TreeView.fromControl(e.control) orelse return false;
                var in_tree = POINT{ .x = sp.x, .y = sp.y };
                _ = ScreenToClient(e.hwnd, &in_tree);
                var hit = ctxreq.TreeHitTestInfo{ .x = in_tree.x, .y = in_tree.y };
                _ = SendMessageW(e.hwnd, w32.TVM_HITTEST, 0, @bitCast(@intFromPtr(&hit)));
                var in_top = POINT{ .x = sp.x, .y = sp.y };
                _ = ScreenToClient(self.hwnd, &in_top);
                const took = tv.requestContext(treeItemRow(e.hwnd, hit.item, tv.rowCount()), std.math.lossyCast(u16, in_top.x), std.math.lossyCast(u16, in_top.y), .pointer);
                if (took) self.sync();
                return took;
            },
            .tree_focused => {
                const e = entry orelse return false;
                const tv = prism.TreeView.fromControl(e.control) orelse return false;
                const item: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.TVM_GETNEXTITEM, w32.TVGN_CARET, 0))));
                var rc: ?ctxreq.Rect = null;
                if (item != null) {
                    var buf = TreeItemRectBuf{ .item = item };
                    if (SendMessageW(e.hwnd, w32.TVM_GETITEMRECT, 0, @bitCast(@intFromPtr(&buf))) != 0)
                        rc = .{ .left = buf.rect.left, .top = buf.rect.top, .right = buf.rect.right, .bottom = buf.rect.bottom };
                }
                const a = ctxreq.keyboardAnchor(rc);
                var pt = POINT{ .x = a.x, .y = a.y };
                _ = ClientToScreen(e.hwnd, &pt);
                _ = ScreenToClient(self.hwnd, &pt);
                const took = tv.requestContext(treeItemRow(e.hwnd, item, tv.rowCount()), std.math.lossyCast(u16, pt.x), std.math.lossyCast(u16, pt.y), .keyboard);
                if (took) self.sync();
                return took;
            },
            .table_focused => {
                const e = entry orelse return false;
                const tv = prism.TableView.fromControl(e.control) orelse return false;
                const item: i32 = @intCast(SendMessageW(e.hwnd, w32.LVM_GETNEXTITEM, @as(WPARAM, @bitCast(@as(isize, -1))), w32.LVNI_FOCUSED));
                var rc: ?ctxreq.Rect = null;
                if (item >= 0) {
                    var r = RECT{ .left = w32.LVIR_BOUNDS, .top = 0, .right = 0, .bottom = 0 };
                    if (SendMessageW(e.hwnd, w32.LVM_GETITEMRECT, @intCast(item), @bitCast(@intFromPtr(&r))) != 0)
                        rc = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
                }
                const a = ctxreq.keyboardAnchor(rc);
                var pt = POINT{ .x = a.x, .y = a.y };
                _ = ClientToScreen(e.hwnd, &pt);
                _ = ScreenToClient(self.hwnd, &pt);
                const took = tv.requestContext(if (ctxreq.rowFromItem(item)) |r| prism.DisplayRow.at(r) else null, std.math.lossyCast(u16, pt.x), std.math.lossyCast(u16, pt.y), .keyboard);
                if (took) self.sync();
                return took;
            },
            .surface_key => {
                const ring = self.focus_ring orelse return false;
                _ = prism.routeLoopKey(self.overlay, null, ring, prism.Keystroke.key(.context_menu), false);
                self.afterKey();
                return true;
            },
            .surface_at => |sp| {
                var pt = POINT{ .x = sp.x, .y = sp.y };
                _ = ScreenToClient(src_hwnd, &pt);
                const sample = prism.PointerSample{ .x = pt.x, .y = pt.y, .mods = currentMods() };
                if (src == .island) {
                    const e = entry orelse return false;
                    const d = e.od_data orelse return false;
                    const font = odFontFor(dpiForWindow(src_hwnd));
                    const grid = coords.islandGrid(islandClientSize(src_hwnd), font);
                    if (grid.w == 0 or grid.h == 0) return false;
                    const res = coords.routeIsland(d.control, grid, font, &d.router, self.focus_ring, .{ .context = sample });
                    if (res.consumed) {
                        _ = InvalidateRect(src_hwnd, null, 1);
                        self.sync();
                    }
                    return res.consumed;
                }
                // A point in an island's slot is the island's, in cells: never hit-tested in the host tree.
                if (coords.inIslandSlot(root, pt.x, pt.y)) return false;
                const res = self.pointer.input(.{ .root = root, .ring = self.focus_ring }, .{ .context = sample });
                if (res.consumed) self.sync();
                return res.consumed;
            },
        }
    }

    /// The model row of a native tree item: the `lParam` `populateTree` stored on it, or null for no item / a stale one.
    fn treeItemRow(tree: HWND, item: HTREEITEM, rows: usize) ?usize {
        if (item == null) return null;
        var it = TVITEMW{ .mask = w32.TVIF_HANDLE | w32.TVIF_LPARAM, .hItem = item };
        _ = SendMessageW(tree, w32.TVM_GETITEMW, 0, @bitCast(@intFromPtr(&it)));
        return tree_plan.rowFromParam(it.lParam, rows);
    }

    /// One mouse message aimed at an owner-draw island's HWND, through the island's own router in island cells. Same contract as
    /// `onPointer`; the island repaints whenever anything it holds may have changed (hover, a press, a drag, a wheel).
    /// Not yet run on real Windows (01M8QEP4K).
    fn onIslandPointer(self: *Window, hwnd: HWND, d: *OwnerDrawData, msg: UINT, wparam: WPARAM, lparam: LPARAM) bool {
        const in = ptr.decode(.island_px, msg, wparam, lparam, pointerCtx(hwnd, msg)) orelse return false;
        const font = odFontFor(dpiForWindow(hwnd));
        const grid = coords.islandGrid(islandClientSize(hwnd), font);
        if (grid.w == 0 or grid.h == 0) return false;
        trackLeave(hwnd, &d.track, in);
        // A press on a MAIN-window island is a press outside every overlay surface (§3a item 4), as on the bare client in `onPointer`.
        // An island inside a popup shell is INSIDE that surface: dismissing now would release the shell's content (this island's HWND and
        // `d`) before the press is routed into it. It still dismisses every OTHER non-activating surface, but posted (`WM_PRISM_DISMISS_OTHERS`).
        switch (in) {
            .down => |s| if (s.button == .primary) {
                const root = GetAncestor(hwnd, w32.GA_ROOT);
                if (root == self.hwnd) self.onOutsideClick() else _ = PostMessageW(self.hwnd, WM_PRISM_DISMISS_OTHERS, @intFromPtr(root), 0);
            },
            else => {},
        }
        const res = coords.routeIsland(d.control, grid, font, &d.router, self.focus_ring, in);
        settleCapture(hwnd, res.captured or d.router.buttons.any());
        const wheel = in == .wheel;
        if (ptr.islandRepaint(in, res.consumed, res.hover_changed)) {
            _ = InvalidateRect(hwnd, null, 1);
            self.sync();
        }
        return !wheel or res.consumed;
    }

    /// The sync tick's share of a held press: each island whose router holds a primary press in a capture re-delivers it
    /// (`PointerRouter.held`, in the island's cell scope), so a drag that rests outside a control goes on (a text field's edge scroll);
    /// the island repaints when one was delivered.
    fn repeatIslandPresses(self: *Window, now: prism.Instant) void {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (!e.owner_draw) continue;
            const d = e.od_data orelse continue;
            if (!d.router.repeating()) continue;
            const font = odFontFor(dpiForWindow(e.hwnd));
            const grid = coords.islandGrid(islandClientSize(e.hwnd), font);
            if (grid.w == 0 or grid.h == 0) continue;
            if (coords.heldIsland(d.control, grid, &d.router, self.focus_ring, now)) _ = InvalidateRect(e.hwnd, null, 1);
        }
    }

    /// Take every held press and hover away (WM_KILLFOCUS): a capturing control is owed its synthetic `up` and a hovered one its
    /// `leave`, in the host tree and in each island, and the OS capture goes back. The real release would go to whoever has focus.
    fn releasePointers(self: *Window) void {
        if (self.root) |root| self.pointer.release(.{ .root = root, .ring = self.focus_ring });
        const font = odFontFor(self.dpi);
        for (self.widgets[0..self.n_widgets]) |e| {
            const d = e.od_data orelse continue;
            if (!e.owner_draw) continue;
            const grid = coords.islandGrid(islandClientSize(e.hwnd), font);
            coords.releaseIsland(d.control, grid, &d.router, self.focus_ring);
            d.track.left();
        }
        self.track.left();
        if (GetCapture() != null) {
            // Only a capture of ours: another process's window cannot be here, but a native child's must be left alone.
            var mine = GetCapture() == self.hwnd;
            for (self.widgets[0..self.n_widgets]) |e| {
                if (e.owner_draw and GetCapture() == e.hwnd) mine = true;
            }
            if (mine) _ = ReleaseCapture();
        }
        self.sync();
    }

    /// Repaint the focused owner-draw island (a composite may hide its internals from `children()`, so its dirt is not
    /// visible to the sync walk; see `routeKey`) and push the model.
    fn afterKey(self: *Window) void {
        if (self.focus_ring) |ring| if (ring.focused()) |f| {
            for (self.widgets[0..self.n_widgets]) |e| {
                if (e.owner_draw and e.control == f) {
                    _ = InvalidateRect(e.hwnd, null, 1);
                    break;
                }
            }
        };
        self.sync();
    }

    /// Route a neutral key code through the focus ring (no ring installed => inert). The focused owner-draw entry is then
    /// invalidated UNCONDITIONALLY: a composite may hide its internals from `children()` (the Repl's embedded Console), so neither
    /// the root flag nor the subtree walk sees the keystroke's dirt, and the focus target known here is the one place the
    /// blindness is bridgeable. A repaint on an ignored key is a wasted DIB blit, not a bug.
    fn routeKey(self: *Window, ks: prism.Keystroke) void {
        // THE ONE KEY RULE, in every projection (§3a item 3): the topmost entry with a wired `on_keystroke` owns the keyboard EXCLUSIVELY,
        // consumed or not, so an open menu's Escape closes the menu and never reaches the ring. A key-transparent entry (Tooltip,
        // CompletionPopup) passes keys to that owner or, absent one, to the main tree's `FocusRing`; non-activating surfaces keep this true.
        // see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection
        if (self.overlay) |layer| {
            if (layer.routeKey(ks) != null) {
                self.sync(); // the owner may have moved a highlight or closed a level
                return;
            }
        }
        const ring = self.focus_ring orelse return;
        const Handle = struct {
            const Args = struct { ring: *prism.FocusRing, key: prism.Keystroke };
            fn run(a: Args) void {
                _ = a.ring.handleKey(a.key);
            }
        };
        // A key handler that pushes an overlay entry anchored in an island (a Repl's completion popup) computes its rect from the
        // composite's own: that is island cells only inside the island's scope, and the host slot in pixels outside it.
        if (if (ring.focused()) |f| self.islandHostOf(f) else null) |isl| {
            coords.inIslandScope(isl.control, odFontFor(self.dpi), Handle.Args{ .ring = ring, .key = ks }, Handle.run);
        } else Handle.run(.{ .ring = ring, .key = ks });
        self.afterKey();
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
            // The control's OWN `invoke_caps`, resolved by `win32_activation.activationCaps`: the same set its keyboard path
            // presents. A bare `.{}` here would make the MOUSE weaker than the KEYBOARD (a cap-gated action fires on Enter/Space and
            // is silent on click). The answer lives in that host-testable module because nothing on this path runs under a gate.
            .button => prism.invokeAction(e.control, .invoke, activation.activationCaps(e.control)) catch {},
            // the native auto-checkbox/radio already flipped its own display; mirror it through the verb
            .checkbox, .radio => prism.invokeAction(e.control, .toggle, activation.activationCaps(e.control)) catch {},
            .combo => {
                // CBN_SELCHANGE: the user picked a new item. Read the native selection, drive the ComboBox.
                if (notify == w32.CBN_SELCHANGE) {
                    if (list_plan.userSelection(g_list_echo.active(), SendMessageW(e.hwnd, w32.CB_GETCURSEL, 0, 0))) |sel| {
                        const cb: *prism.ComboBox = @fieldParentPtr("control", e.control);
                        cb.setIndex(sel); // reactive: writes the bound Signal + fires on_change
                    }
                }
            },
            .listbox => {
                // LBN_SELCHANGE: the user selected a row. Read the native selection and drive List.setSelected
                // (reactive: writes the bound Signal(usize) if one is set, fires on_change, invalidates).
                // LBN_DBLCLK: the user double-clicked a row — treat as a confirmed selection (on_confirm fires).
                if (notify == w32.LBN_SELCHANGE or notify == w32.LBN_DBLCLK) {
                    if (list_plan.userSelection(g_list_echo.active(), SendMessageW(e.hwnd, w32.LB_GETCURSEL, 0, 0))) |sel| {
                        const lst: *prism.List = @fieldParentPtr("control", e.control);
                        const confirm = (notify == w32.LBN_DBLCLK); // double-click fires on_confirm; single-select does not
                        lst.setSelected(sel, confirm);
                        self.revealListRow(e, sel);
                    }
                }
            },
            // numericupdown: the arrows drive the model through UDN_DELTAPOS (WM_NOTIFY, `onNudDelta`); a number TYPED into the buddy EDIT
            // arrives as EN_CHANGE and goes the same way (`onNudChange`).
            .numericupdown => if (notify == w32.EN_CHANGE) self.onNudChange(e),
            // A toolbar button click: the WidgetEntry's `control` is the prism child the button maps to (set per-button in realize);
            // the toolbar HWND's own first entry has `control` = the ToolBar itself, which has no .invoke action to fire.
            // The child's OWN `invoke_caps`, as a click on any other Button presents them: a bare `.{}` made a cap-gated toolbar button inert.
            .toolbar => prism.invokeAction(e.control, .invoke, activation.activationCaps(e.control)) catch {},
            // label/edit/progress/group aren't verb-activated leaves; slider+scrollbar are WM_HSCROLL/WM_VSCROLL (not WM_COMMAND); tab is
            // WM_NOTIFY; statusbar is display-only; tree/table selection is OS-driven via WM_NOTIFY (TVN_*/LVN_*), handled in wndProc.
            // A TextInput's EDIT: EN_CHANGE is the user's typing coming back (or the echo of our own push, `g_edit_echo`).
            .edit => if (notify == w32.EN_CHANGE) self.onEditChange(e),
            .label, .progress, .group, .slider, .scrollbar, .tab, .statusbar, .tree, .table, .rebar => {},
            // A scroll host's frame scrollbar is WM_HSCROLL/WM_VSCROLL sent directly to ITS OWN WndProc
            // (`scrollHostProc`), never WM_COMMAND to the top-level window — same reasoning as slider/scrollbar.
            .scrollviewer => {},
            // Same readback as `.edit`; a read-only log's only EN_CHANGEs are echoes of our own pushes.
            .textarea => if (notify == w32.EN_CHANGE) self.onEditChange(e),
            // Popup-family kinds + Tooltip never produce a WidgetEntry (see `sync()`'s matching arm above).
            .context_menu, .flyout_popup, .completion_list, .tooltip => unreachable,
            // A month calendar's and a date / time picker's changes are WM_NOTIFY (MCN_SELCHANGE / MCN_SELECT, DTN_DATETIMECHANGE), never WM_COMMAND.
            .calendar, .datepicker, .timepicker => {},
            .separator => {}, // a STATIC rule sends nothing
        }
    }

    /// The pixel size the HWND of a `kind` control takes in a slot of `w` x `h`. A month calendar draws one month at the size the OS gives it
    /// (`MCM_GETMINREQRECT`, `PixelMetrics.calendar_min`) and shows more months in a larger rect, so it keeps that size at the slot's origin
    /// whatever the layout stretched the slot to; every other kind fills its slot.
    fn extentOf(self: *const Window, hwnd: HWND, kind: prism.WidgetKind, w: u32, h: i32) struct { w: i32, h: i32 } {
        if (kind == .separator) {
            // A rule is as thick as the OS's etched edge and no thicker: SS_ETCHEDHORZ / SS_ETCHEDVERT draw an edge on each side of whatever
            // rect the control has, so a taller slot would show two rules. It stays at the slot's origin, across the slot's length.
            const vertical = hwnd != null and (@as(u32, @truncate(@as(usize, @bitCast(GetWindowLongPtrW(hwnd, w32.GWL_STYLE))))) & w32.SS_TYPEMASK) == w32.SS_ETCHEDVERT;
            const t: i32 = @intCast((if (vertical) self.pixel_metrics.separator_thick_v else self.pixel_metrics.separator_thick_h) orelse 2);
            return if (vertical) .{ .w = @min(@as(i32, @intCast(w)), t), .h = h } else .{ .w = @intCast(w), .h = @min(h, t) };
        }
        if (kind == .calendar) {
            // The live control's own minimum (it differs a little between its visual style and the classic look the dark themes give it);
            // the probe's (`calendar_min`) stands in until it answers.
            var rc = RECT{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
            if (hwnd != null and SendMessageW(hwnd, w32.MCM_GETMINREQRECT, 0, @bitCast(@intFromPtr(&rc))) != 0 and rc.right > rc.left and rc.bottom > rc.top)
                return .{ .w = @min(@as(i32, @intCast(w)), rc.right - rc.left), .h = @min(h, rc.bottom - rc.top) };
            if (self.pixel_metrics.calendar_min) |mn| return .{ .w = @min(@as(i32, @intCast(w)), mn.w), .h = @min(h, mn.h) };
        }
        if (kind == .datepicker or kind == .timepicker) {
            // The live control's own ideal size; the probe's stands in until it answers. It stays at the slot's origin: a field stretched
            // across a wide slot is not what the OS draws.
            var sz = SIZE{ .cx = 0, .cy = 0 };
            if (hwnd != null and SendMessageW(hwnd, w32.DTM_GETIDEALSIZE, 0, @bitCast(@intFromPtr(&sz))) != 0 and sz.cx > 0 and sz.cy > 0)
                return .{ .w = @min(@as(i32, @intCast(w)), sz.cx), .h = @min(h, sz.cy) };
            const mn = if (kind == .datepicker) self.pixel_metrics.date_picker_min else self.pixel_metrics.time_picker_min;
            if (mn) |m| return .{ .w = @min(@as(i32, @intCast(w)), m.w), .h = @min(h, m.h) };
        }
        return .{ .w = @intCast(w), .h = h };
    }

    /// The date picker `from` is about to show its month calendar: that calendar takes what a `.calendar` takes of the look (unthemed with the
    /// look's colours on a dark window or under a style colour, its visual style otherwise).
    fn onPickerDropDown(self: *Window, from: HWND) void {
        const e = self.widgetByHwnd(from) orelse return;
        if (e.kind != .datepicker) return;
        const mc: HWND = @ptrFromInt(@as(usize, @bitCast(SendMessageW(from, w32.DTM_GETMONTHCAL, 0, 0))));
        if (mc == null) return;
        const ink = self.inkOf(e.control);
        const want = win32_theme.rangeClassic(.calendar, ink, self.dark_levers, e.control.style);
        const empty = std.unicode.utf8ToUtf16LeStringLiteral("");
        _ = SetWindowTheme(mc, if (want) empty else null, if (want) empty else null);
        for (monthCalColors(ink, want)) |r| _ = SendMessageW(mc, w32.MCM_SETCOLOR, r.role, @intCast(r.cref));
        _ = InvalidateRect(mc, null, 1);
    }

    /// A date or time picker reported a new value (DTN_DATETIMECHANGE: a typed field, a spin, a day chosen in the drop-down, the "none" box):
    /// the model takes it through the control's own setters (the bound signals and the visual invalidate follow). The OS control keeps its
    /// keyboard and mouse; only the result comes back.
    fn onPickerChange(self: *Window, lparam: LPARAM) void {
        const nm: *const NMDATETIMECHANGE = @ptrFromInt(@as(usize, @bitCast(lparam)));
        const e = self.widgetByHwnd(nm.hdr.hwndFrom) orelse return;
        switch (e.kind) {
            .datepicker => {
                const dp: *prism.DatePicker = @fieldParentPtr("control", e.control);
                if (nm.dwFlags == w32.GDT_NONE) {
                    dp.calendar.setDay(0);
                } else {
                    const st = nm.st;
                    if (st.wMonth < 1 or st.wMonth > 12 or st.wDay < 1 or st.wDay > 31 or st.wYear < 1 or st.wYear > 9999) return;
                    dp.calendar.showMonth(st.wYear, @fromBackingInt(@intCast(st.wMonth)));
                    dp.calendar.setDay(@intCast(st.wDay));
                }
                dp.control.invalidate(.visual);
            },
            .timepicker => {
                if (nm.dwFlags != w32.GDT_VALID) return;
                const tp: *prism.TimePicker = @fieldParentPtr("control", e.control);
                tp.setTime(@intCast(@min(nm.st.wHour, 23)), @intCast(@min(nm.st.wMinute, 59))); // one change: never a mixed time
            },
            else => return,
        }
        self.sync();
    }

    /// The month calendar `from` reported a new selection (MCN_SELCHANGE: a click, an arrow key, a month paged to; MCN_SELECT: a chosen
    /// day): the model shows that month and takes that day, through the control's own setters (the bound signal and the visual
    /// invalidate follow). The OS control keeps its keyboard and mouse; only the result comes back.
    fn onCalendarChange(self: *Window, lparam: LPARAM) void {
        const nm: *const NMSELCHANGE = @ptrFromInt(@as(usize, @bitCast(lparam)));
        const e = self.widgetByHwnd(nm.hdr.hwndFrom) orelse return;
        if (e.kind != .calendar) return;
        const cal: *prism.Calendar = @fieldParentPtr("control", e.control);
        const st = nm.stSelStart;
        if (st.wMonth < 1 or st.wMonth > 12 or st.wDay > 31) return;
        // A click sends MCN_SELCHANGE and then MCN_SELECT for the same day: the model is written once per actual change.
        const month: @TypeOf(cal.month) = @fromBackingInt(@intCast(st.wMonth));
        if (cal.year == st.wYear and cal.month == month and cal.rawDay() == st.wDay) return;
        cal.showMonth(st.wYear, month);
        cal.setDay(@intCast(st.wDay));
        self.sync();
    }

    /// EN_CHANGE on a TextInput/TextArea EDIT: read the whole text back and let `win32_edit.applyEnChange` decide whether it is
    /// the user's edit (loaded through the control's typed-edit path, firing `on_change`) or an echo. The model changed, so
    /// sync; the EDIT already holds the text, so the push is skipped (`editNeedsPush`).
    fn onEditChange(self: *Window, e: WidgetEntry) void {
        if (g_edit_echo.active()) return; // our own push: skip the readback entirely
        const text = readEditText(e.hwnd) orelse return;
        defer text.deinit(std.heap.page_allocator);
        if (e.kind == .textarea) { // the model speaks LF; the EDIT holds CRLF
            var scratch: [1536]u8 = undefined;
            const lf = lfView(text.text(), &scratch, std.heap.page_allocator) orelse return;
            defer lf.deinit(std.heap.page_allocator);
            // An edit that would take the model past its byte room (a char of 2-3 bytes in one unit, a paste) is refused whole, as on
            // the other faces: the sync pushes the model's text back over it and the caret goes back to where it was before the edit
            // (EM_UNDO would undo the whole typing run, not the last key).
            const wgt = e.control.nativeWidget();
            if (wgt) |wg| if (wg.payload == .textarea) if (wg.payload.textarea.text_room) |room| if (lf.s.len > wg.text.len +| room) {
                const caret: usize = @as(usize, @bitCast(SendMessageW(e.hwnd, w32.EM_GETSEL, 0, 0))) >> 16 & 0xFFFF;
                const was: usize = @intCast(@max(GetWindowTextLengthW(e.hwnd), 0));
                e.control.invalidate(.visual); // so the sync revisits this control
                self.sync();
                const now: usize = @intCast(@max(GetWindowTextLengthW(e.hwnd), 0));
                const back = @min(caret -| (was -| now), now);
                _ = SendMessageW(e.hwnd, w32.EM_SETSEL, back, @intCast(back));
                return;
            };
            if (edit_plan.applyEnChange(g_edit_echo.active(), e.control, lf.s)) self.sync();
            return;
        }
        if (edit_plan.applyEnChange(g_edit_echo.active(), e.control, text.text())) self.sync();
    }

    /// EN_CHANGE on a NumericUpDown's buddy EDIT: a number typed in range goes through the control's own `setValue` (clamping, the
    /// bound Signal and `on_change` as an arrow step would), then syncs. Text that is not such a number is the user mid-typing and is
    /// left alone, as is our own push (`g_edit_echo`). Without this the typed text never reached the model and the next sync
    /// overwrote it.
    fn onNudChange(self: *Window, e: WidgetEntry) void {
        if (g_edit_echo.active()) return;
        const nud = prism.NumericUpDown.fromControl(e.control) orelse return;
        if (!nud.control.verbHeld(.set_value, nud.invoke_caps)) { // typing sets the value: gated like a key
            if (e.buddy_hwnd) |sp| { // put the model's number back (sync is dirty-gated; nothing changed in the model)
                g_edit_echo.enter();
                defer g_edit_echo.leave();
                _ = SendMessageW(sp, w32.UDM_SETPOS32, 0, @intCast(udPos(nud.currentValue())));
            }
            return;
        }
        const text = readEditText(e.hwnd) orelse return;
        defer text.deinit(std.heap.page_allocator);
        const v = edit_plan.nudValueFromText(text.text(), nud.min(), nud.max()) orelse return;
        nud.setValue(v);
        self.sync();
    }

    /// The tab strip fired TCN_SELCHANGE (the user clicked a tab). Find the TabControl that owns this HWND,
    /// read the new selected tab index off the strip, and drive the prism TabControl's selection so the
    /// correct page realizes + the bound Signal updates. Re-realizes the body so the new page's subtree
    /// becomes the live child HWNDs (the previous page's widgets are destroyed first).
    fn onTabSelChange(self: *Window, from: HWND) void {
        const idx = for (self.widgets[0..self.n_widgets], 0..) |we, i| {
            if (we.hwnd == from) break i;
        } else return;
        const e = self.widgets[idx];
        if (e.kind != .tab) return;
        const sel = SendMessageW(from, w32.TCM_GETCURSEL, 0, 0);
        if (sel < 0) return;
        const new_page: i16 = @intCast(sel);
        const tc: *prism.TabControl = @fieldParentPtr("control", e.control);
        tc.selectTab(@intCast(sel)); // reactive: the bound Signal updates, the page subtree re-lays-out
        // Use the per-page HWND show/hide cache when warm: this TabControl owns tagged page widgets (set by realizeTabPages), so page
        // groups are shown/hidden instead of destroying + recreating the whole set.
        var has_cache = false;
        for (self.widgets[0..self.n_widgets]) |we| {
            if (we.tab_owner == idx) {
                has_cache = true;
                break;
            }
        }
        if (has_cache) {
            // `TabControl.arrangeFn` lays out only the SELECTED page, so a window resize made while another page showed left this
            // page's controls (an island's slot included) at the rect of its last layout. Lay the tree out now that this page is
            // selected and move every HWND, before the page is shown (01M9RQX5E).
            self.relayout();
            // Decide per entry (`tab_page_plan.applySelection`): only this TabControl's pages change, and a nested TabControl's pages
            // hide with the outer page and come back only on the nested tab's own selected page.
            var tags: [MAX_WIDGETS]tab_page.Tag = undefined;
            var selected: [MAX_WIDGETS]i16 = undefined;
            var vis: [MAX_WIDGETS]?bool = undefined;
            const n = self.n_widgets;
            for (self.widgets[0..n], 0..) |we, i| {
                tags[i] = .{ .owner = we.tab_owner, .page = we.tab_page };
                const cur = if (we.kind == .tab) SendMessageW(we.hwnd, w32.TCM_GETCURSEL, 0, 0) else -1;
                selected[i] = if (cur >= 0 and cur <= std.math.maxInt(i16)) @intCast(cur) else -1;
            }
            tab_page.applySelection(tags[0..n], selected[0..n], idx, new_page, vis[0..n]);
            // Suppress painting across the whole show/hide batch so the window updates atomically.
            // Two phases: hide the old page and let the tab body repaint where it stood BEFORE the new page is shown. A group box
            // paints only its frame and caption and the parent's clip excludes its rect, so whatever sat under it when it appeared
            // (the old page's list rows) would stay on screen inside it.
            _ = SendMessageW(self.hwnd, w32.WM_SETREDRAW, 0, 0);
            for (self.widgets[0..n], vis[0..n]) |we, v| {
                if (v == false) we.showWindows(w32.SW_HIDE);
            }
            _ = SendMessageW(self.hwnd, w32.WM_SETREDRAW, 1, 0);
            _ = RedrawWindow(self.hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_ALLCHILDREN | w32.RDW_UPDATENOW);
            _ = SendMessageW(self.hwnd, w32.WM_SETREDRAW, 0, 0);
            for (self.widgets[0..n], vis[0..n]) |we, v| {
                if (v == true) we.showWindows(w32.SW_SHOW);
            }
            _ = SendMessageW(self.hwnd, w32.WM_SETREDRAW, 1, 0);
            _ = RedrawWindow(self.hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_FRAME | w32.RDW_ALLCHILDREN | w32.RDW_UPDATENOW);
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
        // Guard the cast on the real vtable (belt and suspenders: a `.scrollbar` kind routes elsewhere).
        const sl = prism.Slider.fromControl(e.control) orelse return;
        if (!sl.control.verbHeld(.set_value, sl.invoke_caps)) { // a native drag sets the value: gated like a key
            _ = SendMessageW(from, w32.TBM_SETPOS, 1, trackbarPos(sl.normalizedValue())); // restore the thumb (sync is dirty-gated)
            return;
        }
        const pos = SendMessageW(from, w32.TBM_GETPOS, 0, 0); // 0..TRACKBAR_MAX
        const norm: f32 = @as(f32, @floatFromInt(@max(0, @min(pos, TRACKBAR_MAX)))) / @as(f32, @floatFromInt(TRACKBAR_MAX));
        sl.setValue(sl.min() + norm * (sl.max() - sl.min())); // de-normalize onto the slider's range, then drive
    }

    /// A standalone scrollbar thumb moved (WM_HSCROLL or WM_VSCROLL from a `.scrollbar` kind). Read the
    /// new position from the scroll code + HIWORD, normalize to [0,1], and drive the bound ScrollBar value
    /// through `setValue` (fires `on_change`, writes the Signal if bound — the same reactive path).
    ///
    /// Scroll codes: SB_THUMBTRACK / SB_THUMBPOSITION → the drag position, read as `nTrackPos` (32-bit; the wParam HIWORD is 16);
    ///               SB_LINEUP/SB_LINEDOWN → one `ScrollBar.step` of the travel;
    ///               SB_PAGEUP/SB_PAGEDOWN → step by nPage (one thumb's worth);
    ///               SB_TOP/SB_BOTTOM → jump to min/max;
    ///               SB_ENDSCROLL → no-op (drag complete, already at the right pos).
    /// `win32_scroll.scrollStep` is the arithmetic, shared with the scroll host's bars.
    fn onScrollBarScroll(self: *Window, from: HWND, wparam: WPARAM) void {
        const e = self.widgetByHwnd(from) orelse return;
        if (e.kind != .scrollbar) return;
        const sb: *prism.ScrollBar = @fieldParentPtr("control", e.control);

        const code: u16 = @truncate(wparam);
        if (code == w32.SB_ENDSCROLL) return; // drag finished, position already committed
        var si = SCROLLINFO{ .fMask = w32.SIF_RANGE_PAGE_POS | w32.SIF_TRACKPOS };
        if (GetScrollInfo(from, w32.SB_CTL, &si) == 0) return;
        const info: win32_scroll.Info = .{ .pos = si.nPos, .page = si.nPage, .max = si.nMax };
        const travel = win32_scroll.travelMax(info);
        const line: i32 = @max(1, @as(i32, @intFromFloat(@round(sb.step * @as(f32, @floatFromInt(travel))))));
        const new_pos = win32_scroll.scrollStep(code, si.nTrackPos, info, line);
        sb.setValue(scrollbarNormalize(new_pos, si.nPage));
        if (code == w32.SB_THUMBTRACK or code == w32.SB_THUMBPOSITION) return; // the thumb is already where the user holds it
        // Push the new position back to the native scrollbar immediately so the thumb moves without
        // waiting for the next sync tick (the sync timer runs at 50 ms; the drag feels sluggish otherwise).
        var push = SCROLLINFO{ .fMask = w32.SIF_POS, .nPos = new_pos };
        _ = SetScrollInfo(from, w32.SB_CTL, &push, 1);
    }

    /// Find the realized widget entry whose child HWND is `hwnd` (linear scan; the widget set is small).
    fn widgetByHwnd(self: *Window, hwnd: HWND) ?WidgetEntry {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.hwnd == hwnd) return e;
        }
        return null;
    }

    /// `widgetByHwnd`, but the entry itself (to update its bookkeeping, e.g. `sel_pushed`).
    fn entryByHwnd(self: *Window, hwnd: HWND) ?*WidgetEntry {
        for (self.widgets[0..self.n_widgets]) |*e| {
            if (e.hwnd == hwnd) return e;
        }
        return null;
    }

    /// Dispatch an NM_CUSTOMDRAW (asked for only by a table or a tree whose rows carry a style) by the realized control kind. The answer only
    /// ever writes the item's `clrText` / `clrTextBk` and returns `CDRF_NEWFONT`: the control does all the drawing, so its visual-style states,
    /// selection and focus rectangle are the OS's own. A selected row keeps the OS's selection colours. Everything else is `CDRF_DODEFAULT`.
    fn handleCustomDraw(self: *Window, from: HWND, lp: LPARAM) LRESULT {
        if (self.sys.high_contrast) return w32.CDRF_DODEFAULT;
        const e = self.widgetByHwnd(from) orelse return w32.CDRF_DODEFAULT;
        const stage = stageOf(lp);
        switch (e.kind) {
            .tree => {
                const tv = prism.TreeView.fromControl(e.control) orelse return w32.CDRF_DODEFAULT;
                switch (stage) {
                    w32.CDDS_PREPAINT => return if (tv.row_style != null) w32.CDRF_NOTIFYITEMDRAW else w32.CDRF_DODEFAULT,
                    w32.CDDS_ITEMPREPAINT => {
                        const cd: *NMTVLVCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
                        const ink = win32_theme.inkFor(&self.theme, &self.sys, tv.nativeRowStyle(@intCast(cd.nmcd.lItemlParam))); // the item's lParam is its row
                        return writeItemInk(cd, win32_theme.itemDraw(ink, cd.nmcd.uItemState & w32.CDIS_SELECTED != 0), 0);
                    },
                    else => return w32.CDRF_DODEFAULT,
                }
            },
            .table => {
                const tbl = prism.TableView.fromControl(e.control) orelse return w32.CDRF_DODEFAULT;
                if (!tbl.hasPartStyles()) return w32.CDRF_DODEFAULT;
                const cd: *NMLVCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
                switch (stage) {
                    w32.CDDS_PREPAINT => return w32.CDRF_NOTIFYITEMDRAW,
                    w32.CDDS_ITEMPREPAINT, w32.CDDS_SUBITEMPREPAINT => {
                        const col: usize = if (stage == w32.CDDS_SUBITEMPREPAINT) @intCast(@max(0, cd.iSubItem)) else 0;
                        const ink = win32_theme.inkFor(&self.theme, &self.sys, tbl.nativeCellStyle(.at(@intCast(cd.nmcd.dwItemSpec)), col));
                        // A list view's `uItemState` flags every row selected (comctl32 v6, measured), so ask the control which rows are.
                        const selected = SendMessageW(from, w32.LVM_GETITEMSTATE, cd.nmcd.dwItemSpec, w32.LVIS_SELECTED) & w32.LVIS_SELECTED != 0;
                        // Report mode paints only column 0 at the item stage: ask for each column's own callback too.
                        return writeItemInk(cd, win32_theme.itemDraw(ink, selected), if (stage == w32.CDDS_ITEMPREPAINT) w32.CDRF_NOTIFYSUBITEMDRAW else 0);
                    },
                    else => return w32.CDRF_DODEFAULT,
                }
            },
            else => return w32.CDRF_DODEFAULT,
        }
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
    /// buddy_hwnd is `spinner`, then adjust the prism value by `iDelta * range_step`. The updown's native
    /// position is ALSO stepped by the OS (return 0 = allow it) so UDS_SETBUDDYINT writes the new integer
    /// into the EDIT; the sync tick then re-pushes via UDM_SETPOS32 to keep the native + model in sync.
    /// Returns whether the step was ours: the caller VETOES the OS's own step then (the model, which clamps and scales by `range_step`,
    /// is the value; the OS stepping the spinner by 1 would write a number into the buddy EDIT that `onNudChange` would hear as typed).
    fn onNudDelta(self: *Window, spinner: HWND, lp: LPARAM) bool {
        const e = self.widgetByBuddyHwnd(spinner) orelse return false;
        if (e.kind != .numericupdown) return false;
        const nm: *const NMUPDOWN = @ptrFromInt(@as(usize, @bitCast(lp)));
        const nud = prism.NumericUpDown.fromControl(e.control) orelse return false;
        // iDelta is positive for ↑ (increment) and negative for ↓ (decrement).
        if (nud.control.verbHeld(.set_value, nud.invoke_caps)) nud.adjust(nm.iDelta); // a denied step is vetoed (below), not applied
        // `adjust` clamps to [min, max], fires on_change and invalidates
        self.sync(); // pushes the new number into the EDIT (guarded) now, in place of the OS step this vetoes
        return true;
    }

    /// TVN_SELCHANGEDW: the user selected a different node in a SysTreeView32. Read the row index
    /// from `itemNew.lParam` (stored during `populateTree`) and drive the prism TreeView cursor.
    /// No-ops if the sending HWND isn't a realized `.tree` entry or the row index is out of range.
    fn onTreeSelChange(self: *Window, lp: LPARAM) void {
        const nmtv: *const NMTREEVIEWW = @ptrFromInt(@as(usize, @bitCast(lp)));
        const e = self.widgetByHwnd(nmtv.hdr.hwndFrom) orelse return;
        if (e.kind != .tree) return;
        const tv = prism.TreeView.fromControl(e.control) orelse return;
        // Our own rebuild/select pushes, and a selection naming no item, are not the user's (`win32_tree.userSelection`).
        const row = tree_plan.userSelection(g_tree_echo.active(), nmtv.itemNew.hItem != null, nmtv.itemNew.lParam, tv.rowCount()) orelse return;
        // The native selection is now `row`: record it BEFORE the model hears it, so a cursor the app's handler moves elsewhere
        // (a veto, a redirect) differs from it and is pushed at the next sync (`list_plan.cursorToPush`).
        if (self.entryByHwnd(nmtv.hdr.hwndFrom)) |we| we.sel_pushed = row;
        tv.setCursor(row);
    }

    /// TVN_ITEMEXPANDINGW: the user is expanding/collapsing a branch. The native tree holds only the visible rows, so letting the OS
    /// open it would show nothing; the model owns expansion. Route the request to `TreeView.setRowExpanded` (which fires the app's
    /// `on_expand` and re-projects) and VETO the OS change (returns 1): the next sync rebuilds the forest with the branch open or shut.
    /// Returns the notification's LRESULT (nonzero = veto).
    fn onTreeExpanding(self: *Window, lp: LPARAM) LRESULT {
        const nmtv: *const NMTREEVIEWW = @ptrFromInt(@as(usize, @bitCast(lp)));
        const e = self.widgetByHwnd(nmtv.hdr.hwndFrom) orelse return 0;
        if (e.kind != .tree) return 0;
        const tv = prism.TreeView.fromControl(e.control) orelse return 0;
        const row_param = nmtv.itemNew.lParam;
        const cur = if (tree_plan.rowFromParam(row_param, tv.rowCount())) |r| tv.rowExpanded(r) else false;
        switch (tree_plan.decideExpanding(g_tree_echo.active(), nmtv.action, row_param, tv.rowCount(), cur)) {
            .allow => return 0,
            .route => |r| {
                tv.setRowExpanded(r.row, r.expand);
                return 1;
            },
        }
    }

    /// LVN_ITEMCHANGED: an item in a SysListView32 changed state. We only act when the new state
    /// includes LVIS_SELECTED (i.e. a row was newly selected). Drives the prism TableView row cursor.
    fn onListItemChange(self: *Window, lp: LPARAM) void {
        const nmlv: *const NMLISTVIEW = @ptrFromInt(@as(usize, @bitCast(lp)));
        // Only act when LVIS_SELECTED is newly set (avoid spurious fires on deselect of the old row).
        const row = list_plan.userTableRow(g_table_echo.active(), (nmlv.uChanged & w32.LVIF_STATE) != 0, (nmlv.uNewState & w32.LVIS_SELECTED) != 0, nmlv.iItem) orelse return;
        const e = self.widgetByHwnd(nmlv.hdr.hwndFrom) orelse return;
        if (e.kind != .table) return;
        const tv = prism.TableView.fromControl(e.control) orelse return;
        if (self.entryByHwnd(nmlv.hdr.hwndFrom)) |we| we.sel_pushed = row; // the native selection, as in `onTreeSelChange`
        tv.setRowCursor(.at(row)); // iItem indexes the display-ordered table_rows
    }

    /// Destroy a realized widget entry's HWND (when it owns one) and free its heap data. Used by teardown + rebuild so an
    /// owner-draw composite's `OwnerDrawData` or a scroll host's `ScrollHostData` never leaks across a tab swap / window close.
    /// `role` decides the window: a ToolBar button shares its bar's, a rebar's or scroll host's child is reaped with its parent.
    /// The heap goes AFTER the window, whose last messages (a sash's WM_CAPTURECHANGED, an island's) still read it.
    fn destroyEntry(e: WidgetEntry, gpa: std.mem.Allocator) void {
        defer e.freeHeap(gpa);
        switch (e.role) {
            .owns_hwnd => {
                // An island's data goes with the entry, but the window's last messages (WM_CAPTURECHANGED from its own destroy, a handler
                // that closed it from inside its own press) must find none: clear it before the destroy.
                if (e.od_data) |d| {
                    d.uiaDisconnect(); // while the HWND is whole: UI Automation gets its null provider
                    _ = SetWindowLongPtrW(e.hwnd, w32.GWLP_USERDATA, 0);
                }
                // For a `.numericupdown`, `buddy_hwnd` is the updown spinner; destroy it first so it's unlinked before the buddy EDIT
                // goes away (avoids a stale-buddy notification on teardown).
                if (e.buddy_hwnd) |bh| _ = DestroyWindow(bh);
                _ = DestroyWindow(e.hwnd);
            },
            .parent_reaps, .shares_hwnd_with => {},
            .sash => if (!e.scroll_child and !e.rebar_child) {
                _ = DestroyWindow(e.hwnd);
            },
        }
    }

    /// Everything `present`/`rebuildBody` discard: destroy every entry's window and heap and forget the shells' content ranges
    /// (their entries are in the table too; a shell's HWND stays for reuse).
    fn teardownRealization(self: *Window) void {
        for (self.widgets[0..self.n_widgets]) |e| destroyEntry(e, self.heap);
        self.n_widgets = 0;
        self.rerealizeShells(.forget);
    }

    /// Tear down the realized child HWNDs and re-realize the current tree — used when the live subtree
    /// changes (a tab switch swaps which page's controls are present). Destroys the existing child windows
    /// (so the old page's widgets vanish), clears the map, and re-walks the (re-laid-out) tree.
    fn rebuildBody(self: *Window) void {
        const root = self.root orelse return;
        // Suppress painting across the whole destroy→recreate so the window flips ONCE instead of flickering
        // through every intermediate state (the destroyed-then-recreated child set).
        _ = SendMessageW(self.hwnd, w32.WM_SETREDRAW, 0, 0);
        self.teardownRealization();
        self.layoutTree(); // the selected page changed ⇒ re-measure/arrange before re-realizing
        // No error channel here (a tab switch, a sync): a refused or failed control leaves the walk partial, as `present` would report it.
        self.realize(self.hwnd, root) catch {};
        self.rerealizeShells(.restore);
        for (self.widgets[0..self.n_widgets]) |e| e.control.needs_render = false;
        // Re-enable drawing and force ONE full repaint INCLUDING children — RDW_ALLCHILDREN makes the
        // freshly-created widgets (esp. a COMBOBOX, which otherwise stays blank until interacted with) paint.
        _ = SendMessageW(self.hwnd, w32.WM_SETREDRAW, 1, 0);
        _ = RedrawWindow(self.hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_FRAME | w32.RDW_ALLCHILDREN | w32.RDW_UPDATENOW);
    }

    // ── The overlay reconcile (rendering-projections.md §3a) ──────────────────────────────────────────

    // The cell projections composite the layer into their surface; here floating surfaces are OS objects, so the window RECONCILES: one
    // owned native surface per entry, realized by kind, the layer being the one source of open-state in BOTH directions. The decisions
    // live in `win32_overlay.zig` (host-testable); what follows is the USER32 half that acts on them.
    // see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection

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
        if (self.reconciling) {
            self.reconcile_again = true; // a close made from inside this pass (below) or the OS menu's loop: run once more, don't drop it
            return;
        }
        self.reconciling = true;
        defer self.reconciling = false;
        // A close the pass itself provokes (showing one activating shell deactivates another, whose WA_INACTIVE is delivered
        // synchronously) removes an entry mid-iteration: loop until a whole pass runs with none.
        while (true) {
            self.reconcile_again = false;
            self.reconcilePass(layer);
            if (!self.reconcile_again) break;
        }
    }

    fn reconcilePass(self: *Window, layer: *prism.OverlayLayer) void {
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
                if (self.popupShellEntryIdx(s.control)) |idx| {
                    _ = ShowWindow(self.popup_shells[idx].hwnd, w32.SW_HIDE);
                    self.popup_shells[idx].data.chars = .{}; // a kept shell's dangling high half dies with the hide
                    self.releaseShellContent(self.popup_shells[idx].data); // the HWND is kept for reuse; the content is not
                }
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
                        _ = SendMessageW(lb, w32.LB_RESETCONTENT, 0, 0);
                        populateStrings(lb, w32.LB_ADDSTRING, cp.candidates);
                        if (cp.candidates.len > 0) {
                            _ = SendMessageW(lb, w32.LB_SETCURSEL, @min(cp.selected, cp.candidates.len - 1), 0);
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
                // ONE tracked menu at a time: `TrackPopupMenuEx` is modal and topmost, so a second `.os_menu` entry is left unprojected
                // and the NEXT reconcile (after this menu closes) opens it. Recording a surface for it here would mark an entry
                // projected with no OS object behind it.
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
        // This window IS the change's origin, so don't re-see it, unless a reconcile is running: it is mid-iteration over the
        // very entries this removed from, and `reconcileOverlay` asks it for another pass.
        if (!self.reconciling) _ = layer.changedSince(&self.overlay_seen);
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
    /// `invoke_caps`, the SAME cap-set its keyboard path presents (`ContextMenu.onKeystrokeFn`), so the two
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
        // Whatever happens from here (a build failure included), the OS menu is gone or never was: a VIEW close, so it runs the
        // control's own model step and then leaves the layer. An early return that skipped it would leave an invisible `.os_menu`
        // surface owning the keyboard (`routeKey` hands the topmost entry with a keystroke handler every key).
        var session: OsMenuSession = undefined;
        var tracked = false;
        defer self.closeOsMenuView(layer, control, if (tracked) &session else null);
        const cm = overlay_plan.contextMenuOf(control) orelse return;
        const entry = self.entryFor(control) orelse return;

        const hmenu = CreatePopupMenu() orelse return;
        defer _ = DestroyMenu(hmenu);
        session = OsMenuSession{ .root = cm };
        tracked = true;
        session.recordLevel(hmenu, cm);
        appendContextMenuItems(&session, hmenu, cm.items, null, cm.invoke_caps) catch return;

        const pt = self.entryScreenOrigin(entry);
        self.menu_session = &session;
        const flags: UINT = overlay_plan.trackPopupFlags(cm);
        // A menu opened from the keyboard opens on its first item (01M9VAYHQ): TrackPopupMenuEx itself opens with none. One VK_DOWN
        // is read by the menu's modal loop as its own first Down (the native menu stays, no owner-draw). It is posted from the
        // root's WM_INITMENUPOPUP (`onOsMenuPopup`), when the loop is live: posted before the call, a TrackPopupMenuEx that returns
        // without running its loop would leave the key for the owner, where it would move the focused list's cursor. A
        // pointer-opened menu posts nothing and keeps the native none-highlighted start.
        self.menu_preselect = overlay_plan.preselectsFirstItem(cm);
        const chosen = TrackPopupMenuEx(hmenu, flags, pt.x, pt.y, self.hwnd, null);
        self.menu_preselect = false;
        self.menu_session = null;
        if (chosen > 0) self.fireOsMenuChoice(&session, @intCast(chosen - 1));
    }

    /// The close `runPendingOsMenu` ends in on every path: the control's own close (the fired leaf's, the cancel's), every level
    /// the session tracked (`closeCascade` walks UP from `cm`, so a cancel with a cascade the OS had opened would leave that child
    /// level in the layer, and with its parent gone the next reconcile would project it as a menu of its own), then the entry itself.
    fn closeOsMenuView(self: *Window, layer: *prism.OverlayLayer, control: *prism.Control, session: ?*OsMenuSession) void {
        if (overlay_plan.contextMenuOf(control)) |cm| cm.closeCascade();
        if (session) |ss| for (ss.levels[0..ss.n_levels]) |l| l.cm.close();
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
        // fail-closed (mirrors ContextMenu.activate): a null (attenuated-away) cap is held by no one, and the
        // EFFECTIVE cap is checked, not the declared one.
        if (!capHeld(session.root.invoke_caps, entry.cap)) return;
        if (entry.action) |act| act(entry.ctx);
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
        const row: usize = if (flags & w32.MF_POPUP != 0)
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
        if (self.menu_preselect and session.levelOf(popup) == session.root) {
            self.menu_preselect = false;
            _ = PostMessageW(self.hwnd, w32.WM_KEYDOWN, w32.VK_DOWN, 1);
        }
        const site = session.siteOf(popup) orelse return;
        const parent = session.levelOf(site.owner) orelse return;
        if (site.row >= parent.items.len) return;
        parent.highlight = site.row;
        const layer = self.overlay orelse return;
        const before = layer.count;
        // The control's OWN submenu-storage hook — literally what `ContextMenu.onKeystrokeFn` calls for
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

    // An `Entry.anchor` names the control whose layout space its rect is in (null = the root's, client PIXELS). An anchor INSIDE an
    // owner-draw composite lays out in island CELLS while the composite's own `rect` stays its slot relative to whatever HWND hosts
    // the island, so only that HWND knows its screen origin; only the native projection composes island transforms.
    // see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection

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
                pt.x = @as(i32, entry.rect.x) * @as(i32, isl_font.cellW());
                pt.y = @as(i32, entry.rect.y) * @as(i32, isl_font.cellH());
                size = .{ .w = entry.rect.w *| isl_font.cellW(), .h = entry.rect.h *| isl_font.cellH() };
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
        // The shell's client size just changed with its outer size: its content is measured and arranged against the NEW client
        // (a reopened shell has none yet and realizes it), and a completion LISTBOX takes the new size.
        self.fitShell(e.data, e.hwnd);
        _ = ShowWindow(e.hwnd, if (e.data.activating) w32.SW_SHOW else w32.SW_SHOWNA);
    }

    /// Bring a shell's content to its current client size: a `.popup` shell with no content realizes it; one with content is
    /// re-measured, re-arranged and its windows moved; a completion shell resizes its LISTBOX.
    fn fitShell(self: *Window, data: *PopupShellData, hwnd: HWND) void {
        switch (data.kind) {
            .completion => if (data.listbox_hwnd) |lb| {
                const client = shellClientSize(hwnd);
                _ = SetWindowPos(lb, null, 0, 0, @intCast(client.w), @intCast(client.h), w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
            },
            .popup => {
                const c = data.control;
                const client = shellClientSize(hwnd);
                _ = c.measure(client, layoutPx(&self.measure_ctx, &self.pixel_metrics));
                c.arrange(.{ .x = 0, .y = 0, .w = client.w, .h = client.h }); // shell-local
                if (data.content_last == data.content_first) {
                    const first = self.n_widgets;
                    // No error channel on the reposition path: a full table or an allocation failure leaves this shell's content partial, and
                    // the range recorded below is what was realized (the next reconcile releases it whole).
                    self.realize(hwnd, if (data.popup) |pp| pp.child else c) catch {};
                    data.content_first = first;
                    data.content_last = self.n_widgets;
                } else self.placeEntries(data.content_first, data.content_last);
            },
        }
    }

    /// Destroy a closed shell's realized widget entries (`[content_first, content_last)`) and compact `widgets`; the shell's HWND
    /// stays for reuse. Control ids and `tab_owner` are widget indices, so the shells realized after this one (ranges above it)
    /// cannot just shift down: their content is released with it and realized again at its new place.
    fn releaseShellContent(self: *Window, data: *PopupShellData) void {
        if (data.content_last == data.content_first) return;
        const cut = data.content_first;
        var later: [MAX_POPUP_SHELLS]*PopupShellData = undefined;
        var n_later: usize = 0;
        for (self.popup_shells[0..self.n_popup_shells]) |e| {
            const d = e.data;
            if (d == data or d.content_last == d.content_first or d.content_first < data.content_last) continue;
            var k = n_later; // keep `later` in widget order
            while (k > 0 and later[k - 1].content_first > d.content_first) : (k -= 1) later[k] = later[k - 1];
            later[k] = d;
            n_later += 1;
        }
        for (self.widgets[cut..self.n_widgets]) |e| destroyEntry(e, self.heap);
        self.n_widgets = cut;
        data.content_first = 0;
        data.content_last = 0;
        for (later[0..n_later]) |d| {
            d.content_first = 0;
            d.content_last = 0;
            if (self.popupShellEntryIdx(d.control)) |i| self.fitShell(d, self.popup_shells[i].hwnd);
        }
    }

    /// The main tree's entries were just discarded (`rebuildBody` destroyed every one, shells' content included): forget the shell
    /// ranges, then realize again the content of every shell still open.
    fn rerealizeShells(self: *Window, comptime phase: enum { forget, restore }) void {
        for (self.popup_shells[0..self.n_popup_shells]) |e| {
            switch (phase) {
                .forget => {
                    e.data.content_first = 0;
                    e.data.content_last = 0;
                },
                .restore => if (self.surfaceIdx(e.control) != null) self.fitShell(e.data, e.hwnd),
            }
        }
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
        const ex_style: DWORD = w32.WS_EX_TOOLWINDOW | (if (data.activating) 0 else w32.WS_EX_NOACTIVATE);
        const hwnd = CreateWindowExW(
            ex_style,
            cls_popup_shell,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_POPUP | w32.WS_BORDER,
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
        _ = SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(data)));
        _ = ShowWindow(hwnd, if (data.activating) w32.SW_SHOW else w32.SW_SHOWNA);
        return hwnd;
    }

    /// Register a freshly-created shell. The caller keeps ownership of `hwnd` and `data` on failure (its `errdefer`s destroy them),
    /// so this frees nothing it did not itself evict. A full registry first evicts a HIDDEN shell (one whose entry already left the
    /// layer, `endSurface`); with every slot showing there is nothing safe to give up and the open fails.
    fn recordShell(self: *Window, control: *prism.Control, hwnd: HWND, data: *PopupShellData) !void {
        if (self.n_popup_shells >= self.popup_shells.len) {
            const victim = for (self.popup_shells[0..self.n_popup_shells], 0..) |e, i| {
                if (IsWindowVisible(e.hwnd) == 0) break i;
            } else return error.PopupShellFull;
            self.releaseShellContent(self.popup_shells[victim].data); // a hidden shell's content is already released: this is the backstop
            _ = DestroyWindow(self.popup_shells[victim].hwnd);
            std.heap.page_allocator.destroy(self.popup_shells[victim].data);
            std.mem.copyForwards(PopupShellEntry, self.popup_shells[victim .. self.n_popup_shells - 1], self.popup_shells[victim + 1 .. self.n_popup_shells]);
            self.n_popup_shells -= 1;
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
        const is_popup = if (entry.control.nativeWidget()) |w| w.kind() == .flyout_popup else false;
        const popup: ?*prism.Popup = if (is_popup) @as(*prism.Popup, @fieldParentPtr("control", entry.control)) else null;
        data.* = .{
            .win = self,
            .control = entry.control,
            .kind = .popup,
            .popup = popup,
            .activating = overlay_plan.surfaceActivates(layer, entry.control),
        };
        const hwnd = try self.createPopupShell(self.placeEntry(entry), data);
        self.recordShell(entry.control, hwnd, data) catch |err| {
            _ = DestroyWindow(hwnd); // the registry took neither: the shell and (errdefer above) its data are ours to free
            return err;
        };

        self.fitShell(data, hwnd);
    }

    /// Realize a `.completion_list` entry: the SAME shell kind, hosting a native LISTBOX populated from
    /// `candidates`/`selected`, and NON-ACTIVATING (§3a item 2). The non-activating half is the whole
    /// point: the rejected "activating CompletionPopup shell" made the LISTBOX a second key authority
    /// beside `Repl.onKeystroke`, so Escape and Enter bypassed the model and needed message-pump intercepts to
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
        self.recordShell(&cp.control, hwnd, data) catch |err| {
            _ = DestroyWindow(hwnd);
            return err;
        };

        const client = shellClientSize(hwnd);
        const listbox = CreateWindowExW(
            0,
            cls_listbox,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_CHILD | w32.WS_VISIBLE | w32.LBS_NOTIFY,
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
            // Same DPI-scaled font as every other child (see `realize`); `resendFont` keeps it current. `primeMeasureFont` falls back to
            // the stock font itself, so a null font here means the stock object is gone too: nothing better to hand over.
            if (self.measure_ctx.font) |font| _ = SendMessageW(listbox, w32.WM_SETFONT, @intFromPtr(font), 1);
            populateStrings(listbox, w32.LB_ADDSTRING, cp.candidates);
            if (cp.candidates.len > 0) _ = SendMessageW(listbox, w32.LB_SETCURSEL, @min(cp.selected, cp.candidates.len - 1), 0);
            data.listbox_hwnd = listbox;
        }
    }

    // ── Tooltip native mapping — see `win32_tooltip.zig`'s module doc for the TRACK-mode scope fence ──────────────
    // ONE shared TOOLTIPS_CLASS control services every `Tooltip` shown through this Window. A tip appears by a `.tooltip` entry's
    // presence in the overlay layer; `showTooltipSurface`/`hideTooltipSurface` are the reconcile's realization steps (§3a item 2).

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
            w32.WS_POPUP | w32.TTS_ALWAYSTIP | w32.TTS_NOPREFIX, // NOPREFIX: "Save & Exit" keeps its `&`, a tab is not truncated at
            w32.CW_USEDEFAULT,
            w32.CW_USEDEFAULT,
            w32.CW_USEDEFAULT,
            w32.CW_USEDEFAULT,
            self.hwnd,
            null,
            self.hinst,
            null,
        );
        if (hwnd == null) return error.CreateWindowFailed;
        var ti = win32_tooltip.trackToolInfo(self.hwnd, TOOLTIP_TOOL_ID, std.unicode.utf8ToUtf16LeStringLiteral(""));
        _ = SendMessageW(hwnd, w32.TTM_ADDTOOLW, 0, @bitCast(@intFromPtr(&ti)));
        self.tooltip_hwnd = hwnd;
        if (self.dark_levers) dm.setControlTheme(hwnd, "tooltip", true); // created into a dark window: dark from its first show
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
        // The tip is not truncated: text past the stack buffer goes to the heap (a truncating `toWide` would fail on, and so
        // never show, a tip over 511 UTF-16 units, and retry on every generation).
        const wide = try wide_mod.Wide.init(&buf, tip.text, std.heap.page_allocator);
        defer wide.deinit(std.heap.page_allocator);
        var ti = win32_tooltip.trackToolInfo(self.hwnd, TOOLTIP_TOOL_ID, wide.z.ptr);
        _ = SendMessageW(hwnd, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));
        const pt = self.entryScreenOrigin(entry);
        _ = SendMessageW(hwnd, w32.TTM_TRACKPOSITION, 0, makeLong(pt.x, pt.y));
        _ = SendMessageW(hwnd, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
        self.tooltip_shown = true;
    }

    /// Deactivate the shared tracking tool (`TTM_TRACKACTIVATE` FALSE) — the reconcile's close step for
    /// a `.tooltip` entry. No-op if nothing is currently shown or the control was never created.
    fn hideTooltipSurface(self: *Window) void {
        if (!self.tooltip_shown) return;
        const hwnd = self.tooltip_hwnd orelse return;
        var ti = win32_tooltip.trackToolInfo(self.hwnd, TOOLTIP_TOOL_ID, std.unicode.utf8ToUtf16LeStringLiteral(""));
        _ = SendMessageW(hwnd, w32.TTM_TRACKACTIVATE, 0, @bitCast(@intFromPtr(&ti)));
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
        self.onOutsideClickExcept(null);
    }

    /// `onOutsideClick`, sparing the surface whose shell is `inside` (the one the press landed in; null = a press outside them all).
    fn onOutsideClickExcept(self: *Window, inside: HWND) void {
        const layer = self.overlay orelse return;
        if (layer.isEmpty()) return;
        // Collect first, then close: `closeEntryFromView` reconciles, which compacts `surfaces` underneath
        // an in-place walk.
        var doomed: [prism.MAX_OVERLAYS]*prism.Control = undefined;
        var n: usize = 0;
        for (self.surfaces[0..self.n_surfaces]) |s| {
            if (s.realization == .os_menu) continue; // the OS menu owns its own dismiss
            const shell_idx = self.popupShellEntryIdx(s.control);
            if (inside != null and shell_idx != null and self.popup_shells[shell_idx.?].hwnd == inside) continue; // the press is inside it
            const activating = if (shell_idx) |idx| self.popup_shells[idx].data.activating else false;
            if (activating) continue; // its own WA_INACTIVE handles it
            if (n >= doomed.len) break;
            doomed[n] = s.control;
            n += 1;
        }
        for (doomed[0..n]) |c| self.closeEntryFromView(c);
    }

    /// The first realized follow-tail textarea's HWND (the window's LOG in the one-log consumer shape) — the PgUp/PgDn scroll
    /// target. Null when the tree has none.
    fn firstFollowTailTextarea(self: *Window) ?HWND {
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.kind == .textarea) {
                if (e.control.nativeWidget()) |w| {
                    if (w.payload == .textarea and w.payload.textarea.follow_tail) return e.hwnd;
                }
            }
        }
        return null;
    }

    /// `keys.dispatch`'s context: the two things the pump can do with a key message.
    const KeyPump = struct {
        win: *Window,
        msg_hwnd: HWND,

        pub fn edge(k: KeyPump, is_down: bool, lparam: isize) bool {
            return k.win.onKeyEdge(is_down, lparam);
        }

        pub fn pageLog(k: KeyPump, up: bool) bool {
            const w = k.win;
            const target: ?HWND = blk: {
                if (w.widgetByHwnd(k.msg_hwnd)) |e| {
                    if (e.kind == .textarea) break :blk e.hwnd;
                }
                break :blk w.firstFollowTailTextarea();
            };
            const sb_hwnd = target orelse return false;
            _ = SendMessageW(sb_hwnd, w32.EM_SCROLL, if (up) w32.SB_PAGEUP else w32.SB_PAGEDOWN, 0);
            return true;
        }
    };

    /// `keys.dispatchChildChord`'s context: Ctrl+C aimed at a focused native list reaches that list's control as the chord
    /// Ctrl+C, the one the terminal delivers, so one `on_keystroke` serves both projections.
    const ChordPump = struct {
        win: *Window,
        msg_hwnd: HWND,

        pub fn listKey(k: ChordPump, ks: prism.Keystroke) bool {
            const e = k.win.widgetByHwnd(k.msg_hwnd) orelse return false;
            if (e.kind != .table and e.kind != .tree and e.kind != .listbox) return false;
            if (!e.control.takesKeys()) return false;
            if (!e.control.keystroke(ks)) return false;
            k.win.sync(); // the handler may have changed the model (a status line, a toast)
            return true;
        }
    };

    /// `keys.dispatchMnemonic`'s context: Alt+`ch` aimed at this window. The bar's top-level letters are the system's (false: the menu loop
    /// takes them; a leaf's letter acts only while its popup is open); else the access-key router runs over the root of the surface the keyboard is in (a popup shell's
    /// content, or the main tree), moving focus with `SetFocus` on a control's own HWND. True when a control took it.
    pub fn mnemonic(self: *Window, ch: u8) bool {
        if (self.menu_mnemonics.has(ch)) return false;
        const ring = self.focus_ring orelse &self.no_ring; // an app with no ring still has access keys: the native controls are the stops
        const root = self.mnemonicScope() orelse return false;
        // Router step 2a: the focused control gets the chord first when the keyboard is on this window or an owner-draw island (a native
        // child keeps its own keys): a control with its own use for the Alt chord keeps it.
        const fh = GetFocus();
        const on_island = fh == self.hwnd or (if (self.widgetByHwnd(fh)) |fe| fe.owner_draw else false);
        if (on_island) if (keys.mnemonicChord(ch)) |chord| {
            if (ring.handleKey(chord)) {
                self.afterKey();
                return true;
            }
        };
        const host = prism.mnemonic_router.Host{ .ctx = self, .focus = mnemonicFocus, .focused = mnemonicFocused };
        if (!prism.mnemonic_router.route(root, ring, ch, host)) return false;
        self.sync();
        return true;
    }

    /// A tab stub's chord selects its page in the MODEL; the strip is the OS's and only tells the model (`TCN_SELCHANGE`), so a
    /// model-side change is pushed here the way a click would arrive: the strip moves, then the page content swaps.
    fn followTabSelection(self: *Window) void {
        var i: usize = 0;
        while (i < self.n_widgets) : (i += 1) {
            const e = self.widgets[i];
            if (e.kind != .tab or !holdsOwnHwnd(e)) continue;
            const spec = e.control.nativeWidget() orelse continue;
            const want = spec.payload.tab.selected orelse continue;
            if (SendMessageW(e.hwnd, w32.TCM_GETCURSEL, 0, 0) == @as(isize, @intCast(want))) continue;
            _ = SendMessageW(e.hwnd, w32.TCM_SETCURSEL, want, 0);
            self.onTabSelChange(e.hwnd);
            return; // a page swap may rebuild the entries this loop walks
        }
    }

    /// A FRESH Alt press (not an auto-repeat: `lParam` bit 30 clear) starts a new Alt, so `alt_taken` left set by a release that never came
    /// here (the chord opened a modal loop, a later menu-letter chord went to the system, or `keys.dispatch` ate the up edge) cannot swallow
    /// the next lone Alt. Called first for every message, before anything can consume it.
    fn altDown(self: *Window, message: u32, wparam: usize, lparam: isize) void {
        if (wparam != w32.VK_MENU or (message != w32.WM_SYSKEYDOWN and message != w32.WM_KEYDOWN)) return;
        if (@as(usize, @bitCast(lparam)) & (1 << 30) == 0) self.alt_taken = false;
    }

    /// The release of the Alt that carried a taken chord is swallowed, so it does not end as a lone Alt that would open the system menu.
    fn altUp(self: *Window, message: u32, wparam: usize) bool {
        if (!self.alt_taken or wparam != w32.VK_MENU or (message != w32.WM_SYSKEYUP and message != w32.WM_KEYUP)) return false;
        self.alt_taken = false;
        return true;
    }

    /// The tree an access key is routed over: the popup shell holding the keyboard, else the main root.
    fn mnemonicScope(self: *Window) ?*prism.Control {
        const fg = GetFocus();
        if (fg != null) {
            const top = GetAncestor(fg, w32.GA_ROOT);
            for (self.popup_shells[0..self.n_popup_shells]) |sh| if (sh.hwnd == top and sh.data.popup != null) return sh.control;
        }
        return self.root;
    }

    fn mnemonicFocused(ctx: ?*anyopaque) ?*prism.Control {
        const self: *Window = @ptrCast(@alignCast(ctx.?));
        if (self.widgetByHwnd(GetFocus())) |e| return e.control;
        return if (self.focus_ring) |ring| ring.focused() else null;
    }

    /// Whether the entry's HWND is the control's own, to focus or push to: the entry that owns it, or one a scroll host / rebar reaps
    /// (`tagHosted`). A sash window and a shared HWND are not the control's.
    fn holdsOwnHwnd(e: WidgetEntry) bool {
        return e.role == .owns_hwnd or e.role == .parent_reaps;
    }

    /// Whether the control's own HWND is a keyboard stop a caption's access key can move to.
    fn takesNativeFocus(kind: prism.WidgetKind) bool {
        return switch (kind) {
            .button, .checkbox, .radio, .edit, .textarea, .combo, .listbox, .tab, .tree, .table, .slider, .numericupdown, .calendar, .datepicker, .timepicker => true,
            else => false,
        };
    }

    fn mnemonicFocus(ctx: ?*anyopaque, c: *prism.Control) bool {
        const self: *Window = @ptrCast(@alignCast(ctx.?));
        for (self.widgets[0..self.n_widgets]) |e| {
            if (e.control != c or e.hwnd == null or !holdsOwnHwnd(e) or e.owner_draw or !takesNativeFocus(e.kind)) continue;
            if (IsWindowEnabled(e.hwnd) == 0 or IsWindowVisible(e.hwnd) == 0) return false;
            _ = SetFocus(e.hwnd);
            return GetFocus() == e.hwnd;
        }
        // Not a native stop: a control the ring owns (a cell composite inside an owner-draw island): the ring focuses it and the
        // island's HWND takes the keyboard so its keys arrive.
        const ring = self.focus_ring orelse &self.no_ring;
        if (!ring.focus(c)) return false;
        if (self.islandHostOf(c)) |isl| _ = SetFocus(isl.hwnd);
        return true;
    }

    /// Run the standard message loop until the window is closed (WM_QUIT). Blocks.
    pub fn pumpUntilClosed(self: *Window) void {
        // The OS clipboard for `prism.clipboard.setText`, for as long as this window pumps.
        prism.clipboard.install(.{ .ctx = self, .set = clipboardSet });
        defer prism.clipboard.uninstall(self);
        var msg: MSG = undefined;
        while (GetMessageW(&msg, null, 0, 0) > 0) {
            // No popup Escape/Enter intercepts here: the completion shell is non-activating and key-transparent (the model's key owner
            // keeps the keyboard via `routeKey`), and an activating shell handles its own Escape as a view close in `popupShellProc`.
            // A second path into a close is how model and view drift.
            // see: rendering-projections.md#3a-the-overlay-layer-under-the-native-projection

            // Key messages, in the order `keys.dispatch` fixes: the physical-key edge for a key aimed at the top-level window itself
            // (its own focus: cell composites and owner-draw islands; a consumed edge is swallowed whole, which stops `TranslateMessage`
            // posting a WM_CHAR for it; WM_SYSKEYUP is routed too so a key released under Alt still ends), THEN PgUp/PgDn paging a log.
            // Paging is pure VIEW state the native EDIT owns: route by FOCUS first (`msg.hwnd` is the focused HWND): a focused textarea
            // pages ITSELF; only when focus is on neither (a prompt EDIT, a button) fall back to the first follow-tail textarea (the
            // one-log commlink shape); with two unfocused logs that is a first-match placeholder, see 01KZZK04P.
            self.altDown(msg.message, msg.wParam, msg.lParam);
            if (keys.dispatch(KeyPump{ .win = self, .msg_hwnd = msg.hwnd }, msg.message, msg.wParam, msg.lParam, msg.hwnd == self.hwnd) == .swallow) continue;
            // Alt+letter / digit: the access-key router, before the system's own Alt handling. The bar's top-level letters are declined
            // inside `mnemonic`, so Alt+F still opens the File menu.
            if (keys.dispatchMnemonic(self, msg.message, msg.wParam, currentMods()) == .swallow) {
                self.alt_taken = true;
                continue;
            }
            if (self.altUp(msg.message, msg.wParam)) continue;
            if (keys.dispatchChildChord(ChordPump{ .win = self, .msg_hwnd = msg.hwnd }, msg.message, msg.wParam, currentMods()) == .swallow) continue;
            if (msg.message == w32.WM_KEYDOWN and msg.wParam == w32.VK_RETURN) {
                // Enter on a focused native EDIT (the prompt-line contract): the OS owns the EDIT's live text (the model->HWND push is one-way),
                // so read it BACK into the model (`Control.set_text`) and synthesize Enter through the control's `keystroke`, the cell face's
                // submit path. Consumed => sync now and swallow the message (a single-line EDIT would beep); no hook => fall through.
                if (self.widgetByHwnd(msg.hwnd)) |e| {
                    if (e.kind == .edit) {
                        if (e.control.set_text) |st| {
                            if (readEditText(msg.hwnd)) |text| {
                                defer text.deinit(std.heap.page_allocator);
                                st(e.control, text.text());
                            }
                        }
                        if (e.control.keystroke(prism.Keystroke.key(.enter))) {
                            self.sync();
                            continue;
                        }
                    }
                }
            }
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
    }

    /// Release the menu (the HWND's child windows + timer die with the window). Frees any
    /// owner-draw children's heap `OwnerDrawData` (the HWNDs die with the parent, but the heap data wouldn't).
    /// Also destroys every open popup shell + frees its heap `PopupShellData` — a shell is an OWNED, not a
    /// WS_CHILD, top-level window, so it does NOT die automatically with the main window.
    /// Safe to call after `pumpUntilClosed` returns; idempotent.
    pub fn deinit(self: *Window) void {
        // Hand the thread's DPI-awareness context back to whoever owned it before `open`.
        restoreDpiContext(self.prev_dpi_ctx);
        self.prev_dpi_ctx = null;
        if (self.hmenu) |m| {
            // A live window still owns its attached bar: detach it so DestroyMenu is ours to do. A destroyed window took the bar with it
            // (a handle a second DestroyMenu would hit again).
            if (IsWindow(self.hwnd) != 0 and SetMenu(self.hwnd, null) != 0) _ = DestroyMenu(m);
            self.hmenu = null;
        }
        // A shell is an OWNED top-level window, not a child, so it does not die with the main window: destroy it first, so the windows
        // of its content go while their heap data (below) is still alive for their last messages.
        for (self.popup_shells[0..self.n_popup_shells]) |e| {
            _ = DestroyWindow(e.hwnd);
            std.heap.page_allocator.destroy(e.data);
        }
        self.n_popup_shells = 0;
        // Free every entry's heap through the same `freeHeap` a rebuild uses (the parent window's destruction reaped the child HWNDs).
        for (self.widgets[0..self.n_widgets]) |e| e.freeHeap(self.heap);
        self.n_widgets = 0;
        if (self.tooltip_hwnd) |h| {
            _ = DestroyWindow(h);
            self.tooltip_hwnd = null;
        }
        _ = RemovePropW(self.hwnd, bg_prop);
        if (self.bg_brush) |b| _ = DeleteObject(b);
        self.bg_brush = null;
        self.dropCtlBrushes();
        releaseMeasureFont(&self.measure_ctx); // last: the window's own font, once every child that drew with it (shells included) is gone
        // The thread's COM apartment is NOT left here: it lives as long as the thread. UI Automation ties a `UseComThreading` provider to the
        // apartment it first saw, and a thread whose last window left the apartment (the count reaching zero) then re-entered it for the
        // next window gets `E_INVALIDARG` from `UiaReturnRawElementProvider`, so every later window is a bare pane to a screen reader
        // (reproduced: a client reads one window, it closes and is `deinit`ed, the next window's root request fails).
    }
};

// ── tests (win32-only: ABI layout verification) ──────────────────────────────────────────────────────
// Pure theme-mapping tests run on the host in `win32_theme.zig`. What remains here are the win32-ABI layout assertions that need
// this file's extern structs and are only meaningful for x64 Windows targets.
const testing = std.testing;

test "NMTVLVCUSTOMDRAW: clrText/clrTextBk sit at the expected x64 offsets past the NMCUSTOMDRAW base" {
    // The single overlay struct must place clrText immediately after the 80-byte NMCUSTOMDRAW base and
    // clrTextBk 4 bytes later — matching BOTH commctrl.h NMTVCUSTOMDRAW and NMLVCUSTOMDRAW. If the ABI
    // padding ever drifts, the GDI write-back would corrupt the wrong field; this guards the layout.
    try testing.expectEqual(@as(usize, 80), @sizeOf(NMCUSTOMDRAW));
    try testing.expectEqual(@as(usize, 80), @offsetOf(NMTVLVCUSTOMDRAW, "clrText"));
    try testing.expectEqual(@as(usize, 84), @offsetOf(NMTVLVCUSTOMDRAW, "clrTextBk"));
    // The custom-draw stage/return constants are the verbatim commctrl.h literals.
    try testing.expectEqual(@as(DWORD, 0x00010001), w32.CDDS_ITEMPREPAINT);
    try testing.expectEqual(@as(UINT, 0xFFFFFFF4), w32.NM_CUSTOMDRAW);
}

// ── real-Windows verify probe ────────────────────────────────────────────────────────────────────────

// The tests above are pure ABI-layout checks. These exercise the BEHAVIORAL half: real comctl32 message round-trips, WM_NOTIFY/WM_DRAWITEM
// payloads written by the OS, and the hwndFrom-forwarding assumption behind `header_hwnd`. Windows are headless (no GUI interaction) and
// WM_PAINT is forced synchronously via `UpdateWindow`/`RedrawWindow(.., RDW_UPDATENOW)`, so no GetMessage pump is needed.

// Run (cross-compiled; WSL executes a Windows PE transparently):
//   zig build build-win32-verify && zig-out/win32-verify/test.exe

// One shared window class + a generic capture proc (file-scoped globals below); Zig's test runner is sequential, so reusing them is safe.

var g_notify_code: UINT = 0;
var g_notify_hwndFrom: HWND = null;
var g_notify_count: usize = 0;
var g_cd_seen_prepaint = false;
var g_cd_seen_itemprepaint = false;
// These are "ever seen" flags, not "last notification": a showable window sends its OWN interleaved NM_CUSTOMDRAW stream around the
// notification a test triggers, so asserting on the last WM_NOTIFY code is unreliable. Each flag is set whenever its code arrives,
// regardless of what arrives after.
var g_tvn_selchanged_seen = false;
var g_tv_selchange_lparam: LPARAM = -1;
var g_lvn_itemchanged_seen = false;
var g_lv_itemchange_iitem: i32 = -1;
var g_lv_itemchange_newstate: UINT = 0;
var g_updown_delta: i32 = 0;
// The header-forwarding check watches for one SPECIFIC hwndFrom across a whole batch (the listview's OWN customdraw stream is interleaved
// with its header's), so a single "last seen" field is not enough.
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
    g_watch_hwndFrom = null;
    g_watch_hwndFrom_seen = false;
}

/// The verify probe's own wndproc: records every forwarded WM_NOTIFY/WM_DRAWITEM into the globals above
/// so each test can assert on what comctl32/USER32 actually sent — the whole point of a real-Windows
/// probe for structs the OS (not our code) populates.
fn verifyWndProc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    switch (msg) {
        w32.WM_NOTIFY => {
            const hdr: *const NMHDR = @ptrFromInt(@as(usize, @bitCast(lp)));
            g_notify_code = hdr.code;
            g_notify_hwndFrom = hdr.hwndFrom;
            g_notify_count += 1;
            if (g_watch_hwndFrom != null and hdr.hwndFrom == g_watch_hwndFrom) g_watch_hwndFrom_seen = true;
            switch (hdr.code) {
                w32.TVN_SELCHANGEDW => {
                    const nmtv: *const NMTREEVIEWW = @ptrFromInt(@as(usize, @bitCast(lp)));
                    g_tvn_selchanged_seen = true;
                    g_tv_selchange_lparam = nmtv.itemNew.lParam;
                },
                w32.LVN_ITEMCHANGED => {
                    const nmlv: *const NMLISTVIEW = @ptrFromInt(@as(usize, @bitCast(lp)));
                    // Mirror the real `onListItemChange` gate (state changed AND newly selected) so an unrelated LVN_ITEMCHANGED (a
                    // focus-only change) cannot overwrite the captured fields after the meaningful one landed.
                    if ((nmlv.uChanged & w32.LVIF_STATE) != 0 and (nmlv.uNewState & w32.LVIS_SELECTED) != 0) {
                        g_lvn_itemchanged_seen = true;
                        g_lv_itemchange_iitem = nmlv.iItem;
                        g_lv_itemchange_newstate = nmlv.uNewState;
                    }
                },
                w32.UDN_DELTAPOS => {
                    const nmud: *const NMUPDOWN = @ptrFromInt(@as(usize, @bitCast(lp)));
                    g_updown_delta = nmud.iDelta;
                },
                w32.NM_CUSTOMDRAW => {
                    const cd: *const NMCUSTOMDRAW = @ptrFromInt(@as(usize, @bitCast(lp)));
                    if (cd.dwDrawStage == w32.CDDS_PREPAINT) {
                        g_cd_seen_prepaint = true;
                        return w32.CDRF_NOTIFYITEMDRAW; // ask for the per-item stage too
                    }
                    if (cd.dwDrawStage == w32.CDDS_ITEMPREPAINT) g_cd_seen_itemprepaint = true;
                    return w32.CDRF_DODEFAULT;
                },
                else => {},
            }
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

// The window must be shown ON-SCREEN: a never-shown window, or one off the virtual desktop bounds, has an empty effective visible region,
// and comctl32/USER32 then skip per-item paint work (NM_CUSTOMDRAW's item stage, WM_DRAWITEM) though the top-level PREPAINT still fires.
// `SW_SHOWNOACTIVATE` steals no focus and needs no interaction; each window lives well under a second before `DestroyWindow`.

// The probe binary must embed the comctl32-v6 manifest (`examples/win32.rc` via `addWin32ResourceFile`, as the `build-win32-verify` step
// does): without it common controls run the legacy v5 path, which does not forward the header's NM_CUSTOMDRAW to the listview's parent
// the way the real app (`win32_window`/`win32_gallery`/`runapp_demo`) sees it.
const ONSCREEN_XY: i32 = 0;

/// An on-screen-but-non-activating top-level window that receives forwarded WM_NOTIFY/WM_DRAWITEM via
/// `verifyWndProc`. Caller `DestroyWindow`s it when done (reaps every child). No GUI interaction is
/// required — `SW_SHOWNOACTIVATE` never steals focus — but see the comment above for why it must be
/// shown ON-SCREEN (not hidden, not off the virtual desktop) for the OS to run its real paint/notify
/// machinery, which several of the tests below depend on.
fn verifyMakeParent() HWND {
    verifyEnsureClass();
    ensureCommonControls();
    const hwnd = CreateWindowExW(0, verify_cls_name, null, w32.WS_POPUP, ONSCREEN_XY, ONSCREEN_XY, 400, 400, null, null, GetModuleHandleW(null), null);
    _ = ShowWindow(hwnd, w32.SW_SHOWNOACTIVATE);
    return hwnd;
}

fn verifyChild(parent: HWND, cls: [*:0]const u16, style: DWORD, id: usize, w: i32, h: i32) HWND {
    return CreateWindowExW(0, cls, null, w32.WS_CHILD | w32.WS_VISIBLE | style, 0, 0, w, h, parent, @ptrFromInt(id), GetModuleHandleW(null), null);
}

/// Force a synchronous WM_PAINT (and whatever WM_NOTIFY/WM_DRAWITEM it triggers) on `hwnd` without a
/// message loop — `RDW_UPDATENOW` makes `RedrawWindow` deliver WM_PAINT directly if the invalidated
/// region is non-empty (docs: "before returning, ... send the WM_PAINT message").
fn verifyForcePaint(hwnd: HWND) void {
    _ = InvalidateRect(hwnd, null, 1);
    _ = RedrawWindow(hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_UPDATENOW | w32.RDW_ALLCHILDREN);
}

test "ICC_* + common-control classes: InitCommonControlsEx succeeds and every mapped native class creates a real HWND" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const tree = verifyChild(parent, cls_treeview, w32.TVS_HASBUTTONS | w32.TVS_HASLINES | w32.TVS_LINESATROOT, 1, 200, 100);
    try testing.expect(tree != null);
    const list = verifyChild(parent, cls_listview, w32.LVS_REPORT, 2, 200, 100);
    try testing.expect(list != null);
    const tab = verifyChild(parent, cls_tab, 0, 3, 200, 100);
    try testing.expect(tab != null);
    const toolbar = verifyChild(parent, cls_toolbar, w32.TBSTYLE_FLAT, 4, 200, 30);
    try testing.expect(toolbar != null);
    const rebar = verifyChild(parent, cls_rebar, 0, 5, 200, 30);
    try testing.expect(rebar != null);
    const status = verifyChild(parent, cls_status, w32.SBARS_SIZEGRIP, 6, 200, 20);
    try testing.expect(status != null);
    const edit = verifyChild(parent, cls_edit, w32.WS_BORDER | w32.ES_AUTOHSCROLL, 7, 60, 20);
    try testing.expect(edit != null);
    const updown = verifyChild(parent, cls_updown, w32.UDS_SETBUDDYINT | w32.UDS_ARROWKEYS | w32.UDS_ALIGNRIGHT, 8, 20, 40);
    try testing.expect(updown != null);
    const trackbar = verifyChild(parent, cls_trackbar, w32.TBS_NOTICKS, 9, 100, 20);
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
    const tree = verifyChild(parent, cls_treeview, w32.TVS_HASBUTTONS | w32.TVS_HASLINES | w32.TVS_LINESATROOT, 1, 200, 100);
    try testing.expect(tree != null);

    var buf0: [16]u16 = undefined;
    var buf1: [16]u16 = undefined;
    const w0 = toWideMut(&buf0, "root") catch unreachable;
    const w1 = toWideMut(&buf1, "child") catch unreachable;
    var root_item = TVINSERTSTRUCTW{ .hParent = TVI_ROOT, .hInsertAfter = TVI_LAST, .item = .{ .mask = w32.TVIF_TEXT | w32.TVIF_LPARAM, .pszText = w0, .lParam = 0 } };
    const h_root: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(tree, w32.TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&root_item))))));
    try testing.expect(h_root != null); // a null return means the OS rejected our struct/sentinels
    var child_item = TVINSERTSTRUCTW{ .hParent = h_root, .hInsertAfter = TVI_LAST, .item = .{ .mask = w32.TVIF_TEXT | w32.TVIF_LPARAM, .pszText = w1, .lParam = 1 } };
    const h_child: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(tree, w32.TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&child_item))))));
    try testing.expect(h_child != null);

    const count = SendMessageW(tree, w32.TVM_GETCOUNT, 0, 0);
    try testing.expectEqual(@as(LRESULT, 2), count); // proves the OS actually parsed both inserts

    // Force the OS to select the child and fire TVN_SELCHANGEDW, the code this constant must match (TVN_SELCHANGEDA's value never
    // matches a Unicode tree's notification, so onTreeSelChange() would silently never fire).
    _ = SendMessageW(tree, w32.TVM_SELECTITEM, w32.TVGN_CARET, @bitCast(@intFromPtr(h_child)));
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
    var it0 = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = w0 };
    var it1 = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = w1 };
    const r0 = SendMessageW(tab, w32.TCM_INSERTITEMW, 0, @bitCast(@intFromPtr(&it0)));
    const r1 = SendMessageW(tab, w32.TCM_INSERTITEMW, 1, @bitCast(@intFromPtr(&it1)));
    try testing.expect(r0 >= 0 and r1 >= 0); // -1 (CB_ERR-shaped) would mean the OS rejected the struct
    try testing.expectEqual(@as(LRESULT, 2), SendMessageW(tab, w32.TCM_GETITEMCOUNT, 0, 0));
}

test "LVCOLUMNW/LVITEMW + LVM_GETHEADER hwndFrom forwarding: real listview insert and header NM_CUSTOMDRAW" {
    verifyResetCapture();
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const list = verifyChild(parent, cls_listview, w32.LVS_REPORT, 1, 200, 100);
    try testing.expect(list != null);

    var colbuf: [16]u16 = undefined;
    const colw = toWideMut(&colbuf, "col") catch unreachable;
    var col = LVCOLUMNW{ .mask = w32.LVCF_FMT | w32.LVCF_WIDTH | w32.LVCF_TEXT | w32.LVCF_SUBITEM, .cx = 100, .pszText = colw };
    const colr = SendMessageW(list, w32.LVM_INSERTCOLUMNW, 0, @bitCast(@intFromPtr(&col)));
    try testing.expect(colr >= 0);

    var rowbuf: [16]u16 = undefined;
    const roww = toWideMut(&rowbuf, "row0") catch unreachable;
    var row = LVITEMW{ .mask = w32.LVIF_TEXT, .iItem = 0, .iSubItem = 0, .pszText = roww };
    const rowr = SendMessageW(list, w32.LVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&row)));
    try testing.expect(rowr >= 0);
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(list, w32.LVM_GETITEMCOUNT, 0, 0));

    // The header's forwarded WM_NOTIFY.hwndFrom must equal the HWND LVM_GETHEADER returns: that is the ONLY way a header's own
    // notification can be matched to the table that realized it (`WidgetEntry.header_hwnd`).
    const header_hwnd: HWND = @ptrFromInt(@as(usize, @bitCast(SendMessageW(list, w32.LVM_GETHEADER, 0, 0))));
    try testing.expect(header_hwnd != null);
    // Watch for `header_hwnd` specifically: the forced repaint interleaves the LISTVIEW's own NM_CUSTOMDRAW stream with its header's,
    // so "the last notification seen" cannot show whether the header forwarded one.
    g_watch_hwndFrom = header_hwnd;
    verifyForcePaint(list);
    verifyForcePaint(header_hwnd); // the header is a distinct HWND — force ITS paint directly too
    try testing.expect(g_notify_count > 0); // the forced repaint must have produced at least one WM_NOTIFY
    try testing.expect(g_watch_hwndFrom_seen); // the header DID send its own WM_NOTIFY, hwndFrom == header_hwnd

    // Also drive a real row selection and confirm LVN_ITEMCHANGED + the constant match.
    verifyResetCapture();
    var st = LVITEMW{ .mask = 0, .state = w32.LVIS_SELECTED | w32.LVIS_FOCUSED, .stateMask = w32.LVIS_SELECTED | w32.LVIS_FOCUSED };
    _ = SendMessageW(list, w32.LVM_SETITEMSTATE, 0, @bitCast(@intFromPtr(&st)));
    try testing.expect(g_lvn_itemchanged_seen); // comctl32 sent LVN_ITEMCHANGED with LVIF_STATE|LVIS_SELECTED
    try testing.expectEqual(@as(i32, 0), g_lv_itemchange_iitem);
    try testing.expect((g_lv_itemchange_newstate & w32.LVIS_SELECTED) != 0);
}

test "NM_CUSTOMDRAW: real PREPAINT then ITEMPREPAINT stage sequence for a themed tree" {
    verifyResetCapture();
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const tree = verifyChild(parent, cls_treeview, w32.TVS_HASBUTTONS, 1, 200, 100);
    try testing.expect(tree != null);
    var buf: [16]u16 = undefined;
    const w = toWideMut(&buf, "n") catch unreachable;
    var item = TVINSERTSTRUCTW{ .hParent = TVI_ROOT, .hInsertAfter = TVI_LAST, .item = .{ .mask = w32.TVIF_TEXT, .pszText = w } };
    _ = SendMessageW(tree, w32.TVM_INSERTITEMW, 0, @bitCast(@intFromPtr(&item)));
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
    const toolbar = verifyChild(parent, cls_toolbar, w32.TBSTYLE_FLAT, 1, 200, 30);
    try testing.expect(toolbar != null);
    _ = SendMessageW(toolbar, w32.TB_BUTTONSTRUCTSIZE, @sizeOf(TBBUTTON), 0);
    var btns = [_]TBBUTTON{
        .{ .idCommand = 100 },
        .{ .idCommand = 101 },
    };
    _ = SendMessageW(toolbar, w32.TB_ADDBUTTONSW, btns.len, @bitCast(@intFromPtr(&btns)));
    try testing.expectEqual(@as(LRESULT, 2), SendMessageW(toolbar, w32.TB_BUTTONCOUNT, 0, 0));
    var readback: TBBUTTON = undefined;
    const got = SendMessageW(toolbar, w32.TB_GETBUTTON, 1, @bitCast(@intFromPtr(&readback)));
    try testing.expect(got != 0); // without TB_BUTTONSTRUCTSIZE, comctl32 uses a stale struct size and the read-back fails or returns garbage
    try testing.expectEqual(@as(i32, 101), readback.idCommand);
}

test "TB_ADDBUTTONSW: a populated toolbar's button text reads back as UTF-16 (01M970B8G item 3)" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const toolbar = verifyChild(parent, cls_toolbar, w32.TBSTYLE_FLAT | w32.TBSTYLE_LIST, 1, 200, 30);
    try testing.expect(toolbar != null);
    try testing.expectEqual(@as(usize, 2), populateToolbar(toolbar, &.{ "Open", "\xff" }, &.{}, 100));
    var text: [16]u16 = undefined;
    const len = SendMessageW(toolbar, w32.TB_GETBUTTONTEXTW, 100, @bitCast(@intFromPtr(&text)));
    try testing.expectEqual(@as(LRESULT, 4), len);
    try testing.expectEqualSlices(u16, &.{ 'O', 'p', 'e', 'n' }, text[0..4]);
    // The invalid label keeps its slot as an empty caption (a skip would put the next button at the wrong command id).
    try testing.expectEqual(@as(LRESULT, 0), SendMessageW(toolbar, w32.TB_GETBUTTONTEXTW, 101, @bitCast(@intFromPtr(&text))));
}

test "REBARBANDINFOW + RB_INSERTBAND_W: real rebar band insert and read-back" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const toolbar = verifyChild(parent, cls_toolbar, w32.TBSTYLE_FLAT, 1, 100, 24);
    try testing.expect(toolbar != null);
    const rebar = verifyChild(parent, cls_rebar, 0, 2, 200, 30);
    try testing.expect(rebar != null);
    var band = REBARBANDINFOW{
        .fMask = w32.RBIM_STYLE | w32.RBIM_CHILD | w32.RBIM_CHILDSIZE | w32.RBIM_SIZE,
        .fStyle = w32.RBBS_CHILDEDGE,
        .hwndChild = toolbar,
        .cyMinChild = 24,
        .cx = 150,
    };
    const inserted = SendMessageW(rebar, w32.RB_INSERTBAND_W, 0xFFFFFFFF, @bitCast(@intFromPtr(&band)));
    try testing.expect(inserted != 0); // BOOL — 0 means the OS rejected the (band, message-id) pair.
    // Confirm the band actually landed (the A form, WM_USER+1, would not have):
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(rebar, w32.RB_GETBANDCOUNT, 0, 0));
}

test "NMUPDOWN/UDM_*: real EDIT+UPDOWN buddy link and position round-trip" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const edit = verifyChild(parent, cls_edit, w32.WS_BORDER | w32.ES_AUTOHSCROLL, 1, 60, 20);
    try testing.expect(edit != null);
    const updown = verifyChild(parent, cls_updown, w32.UDS_SETBUDDYINT | w32.UDS_ARROWKEYS | w32.UDS_ALIGNRIGHT, 2, 20, 20);
    try testing.expect(updown != null);
    _ = SendMessageW(updown, w32.UDM_SETBUDDY, @bitCast(@intFromPtr(edit)), 0);
    _ = SendMessageW(updown, w32.UDM_SETRANGE32, 0, 100);
    _ = SendMessageW(updown, w32.UDM_SETPOS32, 0, 42);
    const pos = SendMessageW(updown, w32.UDM_GETPOS32, 0, 0);
    try testing.expectEqual(@as(i32, 42), @as(i32, @truncate(pos)));
    // UDN_DELTAPOS (an arrow-button click) is not exercised: a reliable click position is flaky headlessly. The NMUPDOWN layout is
    // comptime-verified above and matches commctrl.h field-for-field.
}

extern "user32" fn GetWindow(HWND, UINT) callconv(.winapi) HWND; // verify-only: walk a parent's children in z-order

/// Whether `above` comes before `below` in `parent`'s z-order (top-down).
fn verifyAbove(parent: HWND, above: HWND, below: HWND) bool {
    var h = GetWindow(parent, w32.GW_CHILD);
    while (h != null) : (h = GetWindow(h, w32.GW_HWNDNEXT)) {
        if (h == above) return true;
        if (h == below) return false;
    }
    return false;
}

test "z-order: a realized tab sits BELOW its page widgets, so its WS_CLIPSIBLINGS paint excludes them (01M8X8EN2)" {
    var tb = prism.TextBlock.init("page label");
    const pages = [_]prism.TabPage{.{ .title = "One", .content = &tb.control }};
    var tc = prism.TabControl.init(&pages);
    var w = try Window.open("verify z-order", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    var tab_h: HWND = null;
    var label_h: HWND = null;
    for (w.widgets[0..w.n_widgets]) |e| switch (e.kind) {
        .tab => tab_h = e.hwnd,
        .label => label_h = e.hwnd,
        else => {},
    };
    try testing.expect(tab_h != null and label_h != null);
    try testing.expect(verifyAbove(w.hwnd, label_h, tab_h));
}

fn verifyStyleVisible(h: HWND) bool {
    return (@as(u64, @bitCast(GetWindowLongPtrW(h, w32.GWL_STYLE))) & w32.WS_VISIBLE) != 0;
}

fn verifyLabelHwnd(w: *Window, c: *prism.Control) HWND {
    for (w.widgets[0..w.n_widgets]) |e| if (e.control == c) return e.hwnd;
    return null;
}

test "tab pages: two TabControls switch independently, and a nested TabControl's pages follow its ancestor (01M970B8G item 2)" {
    var a0 = prism.TextBlock.init("a0");
    var a1 = prism.TextBlock.init("a1");
    var b0 = prism.TextBlock.init("b0");
    var b1 = prism.TextBlock.init("b1");
    const pages_a = [_]prism.TabPage{ .{ .title = "A0", .content = &a0.control }, .{ .title = "A1", .content = &a1.control } };
    const pages_b = [_]prism.TabPage{ .{ .title = "B0", .content = &b0.control }, .{ .title = "B1", .content = &b1.control } };
    var tca = prism.TabControl.init(&pages_a);
    var tcb = prism.TabControl.init(&pages_b);
    var kids = [_]*prism.Control{ &tca.control, &tcb.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify two tabs", 500, 500);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const tab_a = verifyLabelHwnd(&w, &tca.control);
    const tab_b = verifyLabelHwnd(&w, &tcb.control);
    const ha0 = verifyLabelHwnd(&w, &a0.control);
    const ha1 = verifyLabelHwnd(&w, &a1.control);
    const hb0 = verifyLabelHwnd(&w, &b0.control);
    const hb1 = verifyLabelHwnd(&w, &b1.control);
    try testing.expect(tab_a != null and tab_b != null and ha0 != null and ha1 != null and hb0 != null and hb1 != null);
    try testing.expect(verifyStyleVisible(ha0) and !verifyStyleVisible(ha1) and verifyStyleVisible(hb0) and !verifyStyleVisible(hb1));
    // Switching A to its second page must not hide B's selected page (page index 0 on B would have been hidden by A's switch).
    _ = SendMessageW(tab_a, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_a);
    try testing.expect(!verifyStyleVisible(ha0) and verifyStyleVisible(ha1));
    try testing.expect(verifyStyleVisible(hb0) and !verifyStyleVisible(hb1));
    _ = SendMessageW(tab_b, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_b);
    try testing.expect(!verifyStyleVisible(ha0) and verifyStyleVisible(ha1)); // B's switch leaves A's pages alone
    try testing.expect(!verifyStyleVisible(hb0) and verifyStyleVisible(hb1));
}

test "tab pages: a nested TabControl hides with its outer page, shows its own selected page, and tags later outer widgets with the right page (01M970B8G item 2)" {
    var n0 = prism.TextBlock.init("n0");
    var n1 = prism.TextBlock.init("n1");
    var o0 = prism.TextBlock.init("o0");
    var o2 = prism.TextBlock.init("o2");
    const inner_pages = [_]prism.TabPage{ .{ .title = "N0", .content = &n0.control }, .{ .title = "N1", .content = &n1.control } };
    var inner = prism.TabControl.init(&inner_pages);
    const outer_pages = [_]prism.TabPage{
        .{ .title = "O0", .content = &o0.control },
        .{ .title = "O1", .content = &inner.control },
        .{ .title = "O2", .content = &o2.control },
    };
    var outer = prism.TabControl.init(&outer_pages);
    var w = try Window.open("verify nested tabs", 500, 500);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&outer.control);
    const tab_o = verifyLabelHwnd(&w, &outer.control);
    const tab_i = verifyLabelHwnd(&w, &inner.control);
    const hn0 = verifyLabelHwnd(&w, &n0.control);
    const hn1 = verifyLabelHwnd(&w, &n1.control);
    const ho0 = verifyLabelHwnd(&w, &o0.control);
    const ho2 = verifyLabelHwnd(&w, &o2.control);
    try testing.expect(tab_o != null and tab_i != null and hn0 != null and hn1 != null and ho0 != null and ho2 != null);
    // The widget after the nested tab belongs to the outer's page 2, not to whatever the nested realize left behind (-1).
    for (w.widgets[0..w.n_widgets]) |e| if (e.hwnd == ho2) try testing.expectEqual(@as(i16, 2), e.tab_page);
    try testing.expect(verifyStyleVisible(ho0) and !verifyStyleVisible(tab_i) and !verifyStyleVisible(ho2));
    _ = SendMessageW(tab_o, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_o);
    try testing.expect(!verifyStyleVisible(ho0) and verifyStyleVisible(tab_i) and verifyStyleVisible(hn0) and !verifyStyleVisible(hn1));
    _ = SendMessageW(tab_i, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_i);
    try testing.expect(!verifyStyleVisible(hn0) and verifyStyleVisible(hn1));
    _ = SendMessageW(tab_o, w32.TCM_SETCURSEL, 2, 0);
    w.onTabSelChange(tab_o);
    try testing.expect(verifyStyleVisible(ho2) and !verifyStyleVisible(tab_i) and !verifyStyleVisible(hn1));
    _ = SendMessageW(tab_o, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_o);
    try testing.expect(verifyStyleVisible(hn1) and !verifyStyleVisible(hn0)); // the nested tab's own selection survives
}

test "tab pages: a NumericUpDown's spinner follows its buddy EDIT's page, hidden and shown with it (win32 gallery fault 2, 01M8XW22X)" {
    var tb = prism.TextBlock.init("page one");
    var nud = try prism.NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 3 });
    const pages = [_]prism.TabPage{ .{ .title = "One", .content = &tb.control }, .{ .title = "Two", .content = &nud.control } };
    var tc = prism.TabControl.init(&pages);
    var w = try Window.open("verify nud page", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    var tab_h: HWND = null;
    var edit_h: HWND = null;
    var spin_h: HWND = null;
    for (w.widgets[0..w.n_widgets]) |e| switch (e.kind) {
        .tab => tab_h = e.hwnd,
        .numericupdown => {
            edit_h = e.hwnd;
            spin_h = e.buddy_hwnd;
        },
        else => {},
    };
    try testing.expect(tab_h != null and edit_h != null and spin_h != null);
    // Page one is showing: the page-two EDIT is hidden and so must its spinner be.
    try testing.expect(!verifyStyleVisible(edit_h));
    try testing.expect(!verifyStyleVisible(spin_h));
    // A relayout re-links the spinner to its buddy (UDM_SETBUDDY), which must not bring a hidden page's spinner back.
    w.relayout();
    try testing.expect(!verifyStyleVisible(spin_h));
    // Switch to page two: both show. Back to page one: both hide again.
    _ = SendMessageW(tab_h, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_h);
    try testing.expect(verifyStyleVisible(edit_h));
    try testing.expect(verifyStyleVisible(spin_h));
    _ = SendMessageW(tab_h, w32.TCM_SETCURSEL, 0, 0);
    w.onTabSelChange(tab_h);
    try testing.expect(!verifyStyleVisible(edit_h));
    try testing.expect(!verifyStyleVisible(spin_h));
}

test "tab pages: an island on a page that was hidden while the window shrank lies inside the tab when the page is selected (01M9RQX5E)" {
    const repl = try testing.allocator.create(prism.Repl);
    defer testing.allocator.destroy(repl);
    repl.* = prism.Repl.init();
    var p0 = prism.TextBlock.init("page one");
    const pages = [_]prism.TabPage{ .{ .title = "One", .content = &p0.control }, .{ .title = "Console", .content = &repl.control } };
    var tc = prism.TabControl.init(&pages);
    var w = try Window.open("verify tab shrink", 600, 700);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    const tab_h = verifyLabelHwnd(&w, &tc.control);
    try testing.expect(tab_h != null);
    // Shrink the window's height while page one shows, then select the island's page.
    _ = SetWindowPos(w.hwnd, null, 0, 0, scaleRefPx(600, w.dpi), scaleRefPx(300, w.dpi), w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
    _ = SendMessageW(tab_h, w32.TCM_SETCURSEL, 1, 0);
    w.onTabSelChange(tab_h);
    var ir: RECT = undefined;
    var tr: RECT = undefined;
    _ = GetWindowRect(isl.hwnd, &ir);
    _ = GetWindowRect(tab_h, &tr);
    try testing.expect(verifyStyleVisible(isl.hwnd));
    try testing.expect(ir.left >= tr.left and ir.top >= tr.top and ir.right <= tr.right and ir.bottom <= tr.bottom);
}

test "TCM_ADJUSTRECT: a presented TabControl's strip and frame are the real tab's display inset, and its page sits inside (01M8X8EN3)" {
    var tb = prism.TextBlock.init("page label");
    const pages = [_]prism.TabPage{.{ .title = "One", .content = &tb.control }};
    var tc = prism.TabControl.init(&pages);
    var w = try Window.open("verify tab inset", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    var tab_h: HWND = null;
    var label_h: HWND = null;
    for (w.widgets[0..w.n_widgets]) |e| switch (e.kind) {
        .tab => tab_h = e.hwnd,
        .label => label_h = e.hwnd,
        else => {},
    };
    try testing.expect(tab_h != null and label_h != null);
    // The live tab's own display rect, in its client space (= its window rect at the origin).
    var tr: RECT = undefined;
    _ = GetClientRect(tab_h, &tr);
    var disp = tr;
    _ = SendMessageW(tab_h, w32.TCM_ADJUSTRECT, 0, @bitCast(@intFromPtr(&disp)));
    try testing.expect(disp.top > 0);
    try testing.expectEqual(@as(u16, @intCast(disp.top)), tc.strip_h);
    const frame: i32 = @max(disp.left, @max(tr.right - disp.right, tr.bottom - disp.bottom));
    try testing.expectEqual(@as(u16, @intCast(frame)), tc.frame_pad);
    // The page label, in the tab's client space, lies inside the display rect.
    var lr: RECT = undefined;
    _ = GetWindowRect(label_h, &lr);
    var tw: RECT = undefined;
    _ = GetWindowRect(tab_h, &tw);
    try testing.expect(lr.left - tw.left >= disp.left and lr.top - tw.top >= disp.top);
    try testing.expect(lr.right - tw.left <= disp.right and lr.bottom - tw.top <= disp.bottom);
}

// ── context requests (WM_CONTEXTMENU), 01M8XMBKEP: a real ListView, sent messages only (an interop-launched exe has no foreground) ──

var g_ctx_calls: u32 = 0;
var g_ctx_row: ?prism.DataRow = null;
var g_ctx_x: u16 = 0;
var g_ctx_y: u16 = 0;

fn verifyOnContext(_: *prism.Control, row: ?prism.DataRow, x: u16, y: u16, _: prism.ContextRequest.Source, _: ?*anyopaque) void {
    g_ctx_calls += 1;
    g_ctx_row = row;
    g_ctx_x = x;
    g_ctx_y = y;
}

const verify_ctx_rows = [_][]const []const u8{
    &.{ "r0", "v0" }, &.{ "r1", "v1" }, &.{ "r2", "v2" }, &.{ "r3", "v3" },
};
const verify_ctx_cols = [_]prism.Column{ .{ .title = "A", .width = 10 }, .{ .title = "B", .width = 10 } };

fn verifyListOf(w: *Window) HWND {
    for (w.widgets[0..w.n_widgets]) |e| if (e.kind == .table) return e.hwnd;
    return null;
}

fn verifyLParam(x: i32, y: i32) LPARAM {
    const lx: usize = @as(u16, @bitCast(@as(i16, @intCast(x))));
    const ly: usize = @as(u16, @bitCast(@as(i16, @intCast(y))));
    return @bitCast(lx | (ly << 16));
}

test "WM_CONTEXTMENU: a native TableView reports the hit row and a client point (pointer), and the focused row at its bottom-left (keyboard)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tv = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    tv.on_context = verifyOnContext;
    var w = try Window.open("verify context", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    // The router never synthesizes on Win32: the OS reports the request.
    try testing.expect(!w.pointer.synth_context);
    try w.present(&tv.control);
    try testing.expect(!w.pointer.synth_context); // `present` resets the router: it must keep synthesis off
    const list = verifyListOf(&w);
    try testing.expect(list != null);

    // The constants are the real ones: a real ListView answers LVM_GETSUBITEMRECT for row 1's second column, and
    // LVM_SUBITEMHITTEST at a point in it names row 1, subitem 1 (any column).
    var sub = RECT{ .left = 0, .top = 1, .right = 0, .bottom = 0 };
    try testing.expect(SendMessageW(list, w32.LVM_GETSUBITEMRECT, 1, @bitCast(@intFromPtr(&sub))) != 0);
    var pt = POINT{ .x = sub.left + 2, .y = sub.top + 2 };
    var hit = ctxreq.HitTestInfo{ .x = pt.x, .y = pt.y };
    _ = SendMessageW(list, w32.LVM_SUBITEMHITTEST, 0, @bitCast(@intFromPtr(&hit)));
    try testing.expectEqual(@as(i32, 1), hit.item);
    try testing.expectEqual(@as(i32, 1), hit.sub_item);

    // Pointer: sent to the top-level with the ListView as wParam and the SCREEN point of row 1's second column.
    _ = ClientToScreen(list, &pt);
    g_ctx_calls = 0;
    const r1 = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(list), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(LRESULT, 0), r1);
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    try testing.expectEqual(@as(?prism.DataRow, .at(1)), g_ctx_row);
    var back = POINT{ .x = pt.x, .y = pt.y };
    _ = ScreenToClient(w.hwnd, &back);
    try testing.expectEqual(@as(u16, @intCast(back.x)), g_ctx_x);
    try testing.expectEqual(@as(u16, @intCast(back.y)), g_ctx_y);
    try testing.expectEqual(@as(usize, 1), tv.row_cursor.index()); // a right-clicked row is selected

    // The same message sent to the ListView itself bubbles to the top-level through DefWindowProc and arrives once.
    g_ctx_calls = 0;
    _ = SendMessageW(list, w32.WM_CONTEXTMENU, @intFromPtr(list), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    try testing.expectEqual(@as(?prism.DataRow, .at(1)), g_ctx_row);

    // Blank area below the rows: LVM_SUBITEMHITTEST answers -1 and the row is null; the cursor stays.
    var rc: RECT = undefined;
    _ = GetClientRect(list, &rc);
    var blank = POINT{ .x = 4, .y = rc.bottom - 2 };
    var bhit = ctxreq.HitTestInfo{ .x = blank.x, .y = blank.y };
    _ = SendMessageW(list, w32.LVM_SUBITEMHITTEST, 0, @bitCast(@intFromPtr(&bhit)));
    try testing.expectEqual(@as(i32, -1), bhit.item);
    _ = ClientToScreen(list, &blank);
    g_ctx_calls = 0;
    _ = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(list), verifyLParam(blank.x, blank.y));
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    try testing.expectEqual(@as(?prism.DataRow, null), g_ctx_row);
    try testing.expectEqual(@as(usize, 1), tv.row_cursor.index());

    // Keyboard: -1 after selecting row 2 reports row 2 at its bottom-left (client pixels of the top-level).
    var st = LVITEMW{ .stateMask = w32.LVIS_SELECTED | w32.LVIS_FOCUSED, .state = w32.LVIS_SELECTED | w32.LVIS_FOCUSED };
    _ = SendMessageW(list, w32.LVM_SETITEMSTATE, 2, @bitCast(@intFromPtr(&st)));
    try testing.expectEqual(@as(usize, 2), tv.row_cursor.index());
    var item_rc = RECT{ .left = w32.LVIR_BOUNDS, .top = 0, .right = 0, .bottom = 0 };
    try testing.expect(SendMessageW(list, w32.LVM_GETITEMRECT, 2, @bitCast(@intFromPtr(&item_rc))) != 0);
    try testing.expectEqual(@as(LRESULT, 2), SendMessageW(list, w32.LVM_GETNEXTITEM, @bitCast(@as(isize, -1)), w32.LVNI_FOCUSED));
    var bl = POINT{ .x = item_rc.left, .y = item_rc.bottom };
    _ = ClientToScreen(list, &bl);
    _ = ScreenToClient(w.hwnd, &bl);
    g_ctx_calls = 0;
    const key_lp: LPARAM = -1;
    _ = SendMessageW(list, w32.WM_CONTEXTMENU, @intFromPtr(list), key_lp);
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    try testing.expectEqual(@as(?prism.DataRow, .at(2)), g_ctx_row);
    try testing.expectEqual(@as(u16, @intCast(bl.x)), g_ctx_x);
    try testing.expectEqual(@as(u16, @intCast(bl.y)), g_ctx_y);

    // No hook: not taken, so the OS default continues.
    tv.on_context = null;
    g_ctx_calls = 0;
    _ = SendMessageW(list, w32.WM_CONTEXTMENU, @intFromPtr(list), key_lp);
    try testing.expectEqual(@as(u32, 0), g_ctx_calls);
}

test "WM_CONTEXTMENU through PrismScrollHost: a TableView inside a ScrollViewer is asked from its ListView (the host forwards it; DefWindowProc did not)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tv = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    tv.on_context = verifyOnContext;
    var sv = prism.ScrollViewer.init(arena.allocator(), &tv.control);
    var w = try Window.open("verify context scroll", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&sv.control);
    const list = verifyListOf(&w);
    try testing.expect(list != null);
    // The ListView's parent really is the scroll host, not the top-level.
    try testing.expect(GetParent(list) != w.hwnd);
    var sub = RECT{ .left = w32.LVIR_BOUNDS, .top = 0, .right = 0, .bottom = 0 };
    try testing.expect(SendMessageW(list, w32.LVM_GETITEMRECT, 3, @bitCast(@intFromPtr(&sub))) != 0);
    var pt = POINT{ .x = sub.left + 2, .y = sub.top + 2 };
    _ = ClientToScreen(list, &pt);
    g_ctx_calls = 0;
    _ = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(list), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    g_ctx_calls = 0;
    _ = SendMessageW(GetParent(list), w32.WM_CONTEXTMENU, @intFromPtr(list), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(u32, 1), g_ctx_calls); // sent to the host itself, it hands the message up
    g_ctx_calls = 0;
    _ = SendMessageW(list, w32.WM_CONTEXTMENU, @intFromPtr(list), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    try testing.expectEqual(@as(?prism.DataRow, .at(3)), g_ctx_row);
}

// ── a native TreeView (01M93RDVZ): the same two proofs as the ListView's, over a real SysTreeView32 ──

var g_tctx_calls: u32 = 0;
var g_tctx_node: ?*prism.TreeNode = null;
var g_tctx_x: u16 = 0;
var g_tctx_y: u16 = 0;
var g_tree_keys: u32 = 0;
var g_tree_last_key: ?prism.Keystroke = null;

fn verifyTreeOnContext(_: *prism.Control, node: ?*prism.TreeNode, x: u16, y: u16, _: prism.ContextRequest.Source, _: ?*anyopaque) void {
    g_tctx_calls += 1;
    g_tctx_node = node;
    g_tctx_x = x;
    g_tctx_y = y;
}

fn verifyTreeKey(_: *prism.Control, key: prism.Keystroke) bool {
    g_tree_keys += 1;
    g_tree_last_key = key;
    return true;
}

var g_copy_buf: [64]u8 = undefined;
var g_copy_len: usize = 0;
var g_copy_told: ?prism.clipboard.Result = null;
fn verifyCaptureClip(_: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
    g_copy_len = @min(utf8.len, g_copy_buf.len);
    @memcpy(g_copy_buf[0..g_copy_len], utf8[0..g_copy_len]);
    return .ok;
}
fn verifyOnCopied(_: *prism.Control, result: prism.clipboard.Result, _: ?*anyopaque) void {
    g_copy_told = result;
}

fn verifyTreeRowRect(tree: HWND, row: usize) RECT {
    var item: HTREEITEM = nextTreeItem(tree, w32.TVGN_ROOT, null);
    var i: usize = 0;
    // Pre-order walk: a child first, else the next sibling, else the parent's next sibling.
    while (i < row) : (i += 1) {
        if (nextTreeItem(tree, w32.TVGN_CHILD, item)) |c| {
            item = c;
            continue;
        }
        var cur = item;
        while (nextTreeItem(tree, w32.TVGN_NEXT, cur) == null) cur = nextTreeItem(tree, w32.TVGN_PARENT, cur);
        item = nextTreeItem(tree, w32.TVGN_NEXT, cur);
    }
    var buf = TreeItemRectBuf{ .item = item };
    _ = SendMessageW(tree, w32.TVM_GETITEMRECT, 0, @bitCast(@intFromPtr(&buf)));
    return buf.rect;
}

test "a native TreeView: Ctrl+C reaches its on_keystroke as the chord Ctrl+C, and WM_CONTEXTMENU reports the hit node (pointer) or the selected node at its bottom-left (keyboard)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var kids = [_]prism.TreeNode{ .{ .label = "c1" }, .{ .label = "c2" } };
    var roots = [_]prism.TreeNode{
        .{ .label = "A", .children = &kids, .expanded = true },
        .{ .label = "B" },
        .{ .label = "C" },
    };
    var tv = try prism.TreeView.init(arena.allocator(), &roots);
    defer tv.deinit();
    tv.on_context = verifyTreeOnContext;
    tv.control.on_keystroke = verifyTreeKey;
    var w = try Window.open("verify tree context", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tv.control);
    const tree = vWidget(&w, .tree);
    try testing.expect(tree != null);
    try testing.expectEqual(@as(LRESULT, 5), SendMessageW(tree, w32.TVM_GETCOUNT, 0, 0)); // A, c1, c2, B, C

    // Ctrl+C: the pump's chord context offers the chord to a focused native tree, as it does a ListView.
    g_tree_keys = 0;
    try testing.expect((Window.ChordPump{ .win = &w, .msg_hwnd = tree }).listKey(prism.Keystroke.with(.c, .{ .ctrl = true })));
    try testing.expectEqual(@as(u32, 1), g_tree_keys);
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.c, .{ .ctrl = true })), g_tree_last_key);

    // Pointer: row 3 ("B"), at a point in its rect (the constants are the real ones: a real tree answers both messages).
    const rc = verifyTreeRowRect(tree, 3);
    try testing.expect(rc.bottom > rc.top);
    var pt = POINT{ .x = rc.left + 4, .y = rc.top + 2 };
    var hit = ctxreq.TreeHitTestInfo{ .x = pt.x, .y = pt.y };
    _ = SendMessageW(tree, w32.TVM_HITTEST, 0, @bitCast(@intFromPtr(&hit)));
    try testing.expect(hit.item != null);
    _ = ClientToScreen(tree, &pt);
    g_tctx_calls = 0;
    const r1 = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(tree), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(LRESULT, 0), r1);
    try testing.expectEqual(@as(u32, 1), g_tctx_calls);
    try testing.expectEqual(@as(?*prism.TreeNode, &roots[1]), g_tctx_node);
    var back = POINT{ .x = pt.x, .y = pt.y };
    _ = ScreenToClient(w.hwnd, &back);
    try testing.expectEqual(@as(u16, @intCast(back.x)), g_tctx_x);
    try testing.expectEqual(@as(u16, @intCast(back.y)), g_tctx_y);
    try testing.expectEqual(@as(usize, 3), tv.cursor); // a right-clicked node is selected

    // Sent to the tree itself, it bubbles to the top-level through DefWindowProc and arrives once.
    g_tctx_calls = 0;
    _ = SendMessageW(tree, w32.WM_CONTEXTMENU, @intFromPtr(tree), verifyLParam(pt.x, pt.y));
    try testing.expectEqual(@as(u32, 1), g_tctx_calls);
    try testing.expectEqual(@as(?*prism.TreeNode, &roots[1]), g_tctx_node);

    // Blank area below the last item: TVM_HITTEST names no item, the node is null, the cursor stays.
    var rtree: RECT = undefined;
    _ = GetClientRect(tree, &rtree);
    var blank = POINT{ .x = 4, .y = rtree.bottom - 2 };
    var bhit = ctxreq.TreeHitTestInfo{ .x = blank.x, .y = blank.y };
    _ = SendMessageW(tree, w32.TVM_HITTEST, 0, @bitCast(@intFromPtr(&bhit)));
    try testing.expect(bhit.item == null);
    _ = ClientToScreen(tree, &blank);
    g_tctx_calls = 0;
    _ = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(tree), verifyLParam(blank.x, blank.y));
    try testing.expectEqual(@as(u32, 1), g_tctx_calls);
    try testing.expectEqual(@as(?*prism.TreeNode, null), g_tctx_node);
    try testing.expectEqual(@as(usize, 3), tv.cursor);

    // Keyboard: -1 with row 1 ("c1") selected reports c1 at its item rect's bottom-left (client pixels of the top-level).
    tv.setCursor(1);
    w.sync();
    try testing.expectEqual(@as(isize, 1), vTreeCaretRow(tree));
    const c1 = verifyTreeRowRect(tree, 1);
    var bl = POINT{ .x = c1.left, .y = c1.bottom };
    _ = ClientToScreen(tree, &bl);
    _ = ScreenToClient(w.hwnd, &bl);
    g_tctx_calls = 0;
    _ = SendMessageW(tree, w32.WM_CONTEXTMENU, @intFromPtr(tree), -1);
    try testing.expectEqual(@as(u32, 1), g_tctx_calls);
    try testing.expectEqual(@as(?*prism.TreeNode, &kids[0]), g_tctx_node);
    try testing.expectEqual(@as(u16, @intCast(bl.x)), g_tctx_x);
    try testing.expectEqual(@as(u16, @intCast(bl.y)), g_tctx_y);

    // No hook: not taken, so the OS default continues.
    tv.on_context = null;
    g_tctx_calls = 0;
    _ = SendMessageW(tree, w32.WM_CONTEXTMENU, @intFromPtr(tree), -1);
    try testing.expectEqual(@as(u32, 0), g_tctx_calls);
}

var g_menu_key_hook_calls: u32 = 0;
fn verifyMenuKeyHook(_: *prism.Control, req: prism.ContextRequest) bool {
    g_menu_key_hook_calls += 1;
    g_ctx_y = req.y;
    return true;
}

test "the Menu key (VK_APPS) makes exactly ONE context request in the pixel window: the key-edge path takes none, WM_CONTEXTMENU is the request" {
    var tb = prism.TextBlock.init("focus me");
    tb.control.on_context_request = verifyMenuKeyHook;
    const items = [_]*prism.Control{&tb.control};
    var ring = prism.FocusRing.init(&items);
    var w = try Window.open("verify menu key", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tb.control);
    w.setFocusRing(&ring);
    g_menu_key_hook_calls = 0;
    // The pump's key-edge step for the Menu key: scancode 0x5D, extended. Win32 maps it to `Key.context_menu`, but no control takes
    // that edge as a key, so it is NOT consumed: the pump goes on to TranslateMessage/DispatchMessage and DefWindowProc turns the
    // key into WM_CONTEXTMENU(-1). The edge path itself makes no request.
    const vk_apps_lp: LPARAM = (0x5D << 16) | (1 << 24) | 1;
    try testing.expect(!w.onKeyEdge(true, vk_apps_lp));
    try testing.expect(!w.onKeyEdge(false, vk_apps_lp));
    try testing.expectEqual(@as(u32, 0), g_menu_key_hook_calls);
    // The OS's message for the key: one request.
    _ = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(w.hwnd), -1);
    try testing.expectEqual(@as(u32, 1), g_menu_key_hook_calls);
}

const VIslandRowRect = struct {
    var tv: *prism.TableView = undefined;
    var out: ?prism.Rect = null;
    fn read(_: void) void {
        out = prism.shownRect(&tv.items[tv.sortedRow(tv.row_cursor).index()].control);
    }
};

test "the Menu key on a TableView inside an owner-draw island: the request names the cursor row at its bottom-left in island cells" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tv = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    tv.on_context = verifyOnContext;
    var card = prism.Card.init("rows", &tv.control);
    var header = prism.TextBlock.init("a header row that pushes the card's slot away from the origin");
    var kids = [_]*prism.Control{ &header.control, &card.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify island menu key", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    try testing.expect(isl.control == &card.control); // the table is inside the island, not a ListView of its own
    const ring_items = [_]*prism.Control{&tv.control};
    var ring = prism.FocusRing.init(&ring_items);
    w.setFocusRing(&ring);
    tv.setRowCursor(.at(2));
    w.sync();

    g_ctx_calls = 0;
    g_ctx_row = null;
    // The OS's message for the Menu key, begun at the island's HWND.
    _ = SendMessageW(w.hwnd, w32.WM_CONTEXTMENU, @intFromPtr(isl.hwnd), -1);
    // Where the cursor row sits in the island's own cells (what an overlay anchored on the table, `placeEntry`, reads), taken AFTER
    // the request: entering the scope settles the subtree in cells, which would hide a request read in host pixels.
    VIslandRowRect.tv = &tv;
    VIslandRowRect.out = null;
    coords.inIslandScope(&card.control, odFontFor(w.dpi), {}, VIslandRowRect.read);
    const row_rect = VIslandRowRect.out orelse return error.RowNotShown;
    try testing.expectEqual(@as(u32, 1), g_ctx_calls);
    try testing.expectEqual(@as(?prism.DataRow, .at(2)), g_ctx_row);
    try testing.expectEqual(@as(u16, @intCast(row_rect.x)), g_ctx_x);
    try testing.expectEqual(@as(u16, @intCast(row_rect.y + row_rect.h)), g_ctx_y);
}

extern "user32" fn WindowFromPoint(POINT) callconv(.winapi) HWND;
extern "user32" fn IsWindowVisible(HWND) callconv(.winapi) BOOL;
extern "user32" fn IsWindowEnabled(HWND) callconv(.winapi) BOOL;
extern "user32" fn GetUpdateRect(HWND, ?*RECT, BOOL) callconv(.winapi) BOOL;
extern "user32" fn ValidateRect(HWND, ?*const RECT) callconv(.winapi) BOOL;

test "island focus cue: a focused TableView in a Card island shows its cue only while the top-level window holds the keyboard; focus moving to a native EDIT repaints it (01M8Y4A1D)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tv = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    var card = prism.Card.init("rows", &tv.control);
    var ti = prism.TextInput.init();
    var kids = [_]*prism.Control{ &ti.control, &card.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify island host_focused", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    try testing.expect(isl.control == &card.control);
    const edit = vWidget(&w, .edit);
    try testing.expect(edit != null);
    const ring_items = [_]*prism.Control{&tv.control};
    var ring = prism.FocusRing.init(&ring_items);
    w.setFocusRing(&ring);
    tv.setRowCursor(.at(1));
    w.sync();
    try testing.expect(tv.control.focused); // the ring owns the table: only the host's keyboard differs below

    // Keys reach the ring: the top-level window holds the keyboard.
    _ = SetFocus(w.hwnd);
    vPump(30);
    try testing.expect(GetFocus() == w.hwnd);
    var pw: i32 = 0;
    var ph: i32 = 0;
    const keys_here = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(keys_here);

    // A native EDIT holds it: keys go to the EDIT, so the island's cue must be gone. The move itself must queue the island's repaint.
    _ = ValidateRect(isl.hwnd, null);
    try testing.expect(GetUpdateRect(isl.hwnd, null, 0) == 0);
    _ = SetFocus(edit);
    try testing.expect(GetFocus() == edit);
    try testing.expect(GetUpdateRect(isl.hwnd, null, 0) != 0); // WM_KILLFOCUS on the top level invalidated the islands
    var pw2: i32 = 0;
    var ph2: i32 = 0;
    const keys_elsewhere = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw2, &ph2);
    defer testing.allocator.free(keys_elsewhere);
    try testing.expectEqual(keys_here.len, keys_elsewhere.len);
    try testing.expect(!std.mem.eql(u32, keys_here, keys_elsewhere));

    // And back: the keyboard returns to the window, the cue returns with the same pixels, and the repaint is queued again.
    _ = ValidateRect(isl.hwnd, null);
    _ = SetFocus(w.hwnd);
    try testing.expect(GetUpdateRect(isl.hwnd, null, 0) != 0);
    const back = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(back);
    try testing.expect(std.mem.eql(u32, keys_here, back));
}

// ── in-process checklist (01M8XMD25): the real-Windows items of 01M8QEP4K that need no pointer and no foreground ──
// An interop-launched exe never gets the foreground, so nothing below sends input: every drive is a sent or posted message
// from the test thread, or from a helper thread for the OS menu's modal loop, and every observation is a message, a window
// query or a model field.

extern "user32" fn PeekMessageW(*MSG, HWND, UINT, UINT, UINT) callconv(.winapi) BOOL;
extern "user32" fn GetClassNameW(HWND, [*]u16, i32) callconv(.winapi) i32;
extern "user32" fn EnumThreadWindows(DWORD, *const fn (HWND, LPARAM) callconv(.winapi) BOOL, LPARAM) callconv(.winapi) BOOL;
extern "user32" fn IsWindow(HWND) callconv(.winapi) BOOL;
extern "user32" fn GetActiveWindow() callconv(.winapi) HWND;
extern "user32" fn GetCursor() callconv(.winapi) HCURSOR;
extern "kernel32" fn Sleep(DWORD) callconv(.winapi) void;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) DWORD;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

/// Dispatch this thread's messages for `ms` (the timer, the posted menu open, paints), sleeping while idle.
fn vPump(ms: u32) void {
    const end = GetTickCount64() + ms;
    var msg: MSG = undefined;
    while (GetTickCount64() < end) {
        if (PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        } else Sleep(2);
    }
}

/// Dispatch until `*flag` is set (by a helper thread or a callback) or `ms` pass; the flag's final value.
fn vPumpUntil(flag: *std.atomic.Value(bool), ms: u32) bool {
    const end = GetTickCount64() + ms;
    var msg: MSG = undefined;
    while (!flag.load(.acquire) and GetTickCount64() < end) {
        if (PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        } else Sleep(2);
    }
    return flag.load(.acquire);
}

fn vWinClass(h: HWND, buf: *[64]u16) []const u16 {
    const n = GetClassNameW(h, buf, 64);
    return buf[0..@intCast(@max(0, n))];
}

fn vFindMenuWindowCb(h: HWND, lp: LPARAM) callconv(.winapi) BOOL {
    var buf: [64]u16 = undefined;
    if (!std.mem.eql(u16, vWinClass(h, &buf), std.unicode.utf8ToUtf16LeStringLiteral("#32768"))) return 1;
    if (IsWindowVisible(h) == 0) return 1;
    const out: *HWND = @ptrFromInt(@as(usize, @bitCast(lp)));
    if (out.* == null) out.* = h;
    return 1;
}

/// The visible `#32768` window the OS menu loop of thread `tid` shows, or null.
fn vMenuWindow(tid: DWORD) HWND {
    var found: HWND = null;
    _ = EnumThreadWindows(tid, &vFindMenuWindowCb, @bitCast(@intFromPtr(&found)));
    return found;
}

// A ContextMenu fixture: leaf, leaf, separator, a branch with one child, and a cap-denied leaf. The model positions the OS menu must
// mirror 1:1 are 0 Cut, 1 Copy, 2 separator, 3 More (branch), 4 Paste (grayed).
var v_cut_calls: u32 = 0;
var v_copy_calls: u32 = 0;
var v_paste_calls: u32 = 0;
var v_sub_calls: u32 = 0;
fn vCut(_: ?*anyopaque) void {
    v_cut_calls += 1;
}
fn vCopy(_: ?*anyopaque) void {
    v_copy_calls += 1;
}
fn vPaste(_: ?*anyopaque) void {
    v_paste_calls += 1;
}
fn vSub(_: ?*anyopaque) void {
    v_sub_calls += 1;
}
const v_cm_sub = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Sub A", .action = vSub } }};
const v_cm_items = [_]prism.ContextMenuItem{
    .{ .menu_item = .{ .label = "Cut", .action = vCut } },
    .{ .menu_item = .{ .label = "Copy", .action = vCopy } },
    .{ .menu_item = .{ .separator = true } },
    .{ .menu_item = .{ .label = "More" }, .sub_items = &v_cm_sub },
    .{ .menu_item = .{ .label = "Paste", .action = vPaste }, .cap = @fromBackingInt(@intCast(5)) },
};

/// One WM_INITMENUPOPUP / WM_MENUSELECT as the OWNER window saw it, with the model's state read right after the product handled it.
const VMenuEvent = struct {
    msg: UINT,
    item: u16 = 0, // WM_MENUSELECT LOWORD(wParam)
    flags: u16 = 0, // WM_MENUSELECT HIWORD(wParam)
    popup: HMENU = null, // WM_INITMENUPOPUP's HMENU / WM_MENUSELECT's lParam
    row: isize = -1, // the highlight of the model level holding `popup`, after the handler
    layer_count: usize = 0,
};

const VMenuFx = struct {
    w: Window,
    layer: prism.OverlayLayer = .{},
    cm: prism.ContextMenu = undefined,
    cascade: prism.ContextMenu.Cascade(3) = .{},
    tb: prism.TextBlock = undefined,
    orig_proc: isize = 0,
    ticks: std.atomic.Value(u32) = .init(0),
    events: [64]VMenuEvent = undefined,
    n_events: std.atomic.Value(u32) = .init(0),
    init_popups: u32 = 0, // WM_INITMENUPOPUP count (any level)
    opens: u32 = 0, // the posted WM_PRISM_OPEN_OS_MENU the owner dispatched: one TrackPopupMenuEx attempt each
    done: std.atomic.Value(bool) = .init(false),
    tid: DWORD = 0,
};
var v_fx: *VMenuFx = undefined;

fn vMenuSubProc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    const fx = v_fx;
    if (msg == WM_PRISM_OPEN_OS_MENU) fx.opens += 1;
    const r = CallWindowProcW(fx.orig_proc, hwnd, msg, wp, lp);
    if (msg == w32.WM_INITMENUPOPUP or msg == w32.WM_MENUSELECT) {
        var ev = VMenuEvent{ .msg = msg, .layer_count = fx.layer.count };
        if (msg == w32.WM_INITMENUPOPUP) {
            fx.init_popups += 1;
            ev.popup = @ptrFromInt(wp);
        } else {
            ev.item = @truncate(wp & 0xFFFF);
            ev.flags = @truncate((wp >> 16) & 0xFFFF);
            ev.popup = @ptrFromInt(@as(usize, @bitCast(lp)));
        }
        if (fx.w.menu_session) |s| {
            if (s.levelOf(ev.popup)) |cm| ev.row = if (cm.highlight) |h| @intCast(h) else -1;
        }
        const n = fx.n_events.load(.acquire);
        if (n < fx.events.len) {
            fx.events[n] = ev;
            fx.n_events.store(n + 1, .release);
        }
    }
    return r;
}

fn vOnTick(ctx: ?*anyopaque, _: prism.Tick) void {
    const fx: *VMenuFx = @ptrCast(@alignCast(ctx.?));
    _ = fx.ticks.fetchAdd(1, .acq_rel);
}

/// Open the fixture window with its overlay layer bound and the sync timer running, and the owner proc wrapped so the test sees every
/// menu message the owner gets. The ContextMenu is NOT opened yet.
fn vMenuSetup(fx: *VMenuFx, title: []const u8) !void {
    fx.* = .{ .w = try Window.open(title, 400, 300) };
    fx.tid = GetCurrentThreadId();
    fx.tb = prism.TextBlock.init("menu owner");
    fx.cm = prism.ContextMenu.init(&v_cm_items);
    fx.cm.submenu = fx.cascade.hook();
    try fx.w.present(&fx.tb.control);
    fx.w.setOverlay(&fx.layer);
    fx.w.on_tick = vOnTick;
    fx.w.tick_ctx = fx;
    v_fx = fx;
    fx.orig_proc = SetWindowLongPtrW(fx.w.hwnd, w32.GWLP_WNDPROC, @bitCast(@intFromPtr(&vMenuSubProc)));
    fx.w.startSync();
    v_cut_calls = 0;
    v_copy_calls = 0;
    v_paste_calls = 0;
    v_sub_calls = 0;
}

fn vMenuTeardown(fx: *VMenuFx) void {
    fx.w.stopSync();
    _ = SetWindowLongPtrW(fx.w.hwnd, w32.GWLP_WNDPROC, fx.orig_proc);
    fx.w.close();
    fx.w.deinit();
}

fn vMenuOpen(fx: *VMenuFx) !void {
    fx.layer.bounds = .{ .w = 400, .h = 300 };
    try fx.cm.open(&fx.layer, null, 20, 20);
}

fn vPostKey(menu: HWND, vk: usize) void {
    _ = PostMessageW(menu, w32.WM_KEYDOWN, vk, 1);
    _ = PostMessageW(menu, w32.WM_KEYUP, vk, @bitCast(@as(usize, 0xC0000001)));
}

/// Wait (helper-thread side) until the event count passes `n`, or ~1.5 s.
fn vWaitEvents(fx: *VMenuFx, n: u32) bool {
    var i: u32 = 0;
    while (i < 300) : (i += 1) {
        if (fx.n_events.load(.acquire) > n) return true;
        Sleep(5);
    }
    return false;
}

/// Helper-thread side: Escape every level of a menu still up, so a failed drive ends the test instead of hanging it.
fn vCloseMenus(fx: *VMenuFx) void {
    var i: u32 = 0;
    while (i < 10) : (i += 1) {
        const m = vMenuWindow(fx.tid) orelse return;
        vPostKey(m, w32.VK_ESCAPE);
        Sleep(150);
    }
}

/// Wait (helper-thread side) for the OS menu of the test thread to be on screen, or ~3 s.
fn vWaitMenu(fx: *VMenuFx) HWND {
    var i: u32 = 0;
    while (i < 600) : (i += 1) {
        const m = vMenuWindow(fx.tid);
        if (m != null) return m;
        Sleep(5);
    }
    return null;
}

// -- 2: one open per push, and the timer inside the modal loop changes nothing --

const VTicksHelper = struct {
    fn run(fx: *VMenuFx, saw_menu: *std.atomic.Value(bool), ticks_in_menu: *std.atomic.Value(u32), alive: *std.atomic.Value(bool)) void {
        const m = vWaitMenu(fx);
        if (m == null) {
            fx.done.store(true, .release);
            return;
        }
        saw_menu.store(true, .release);
        const t0 = fx.ticks.load(.acquire);
        // Let the sync timer tick a few times INSIDE the modal loop, then check the menu is still the one the push opened, and end it.
        var i: u32 = 0;
        while (i < 600 and fx.ticks.load(.acquire) < t0 + 4) : (i += 1) Sleep(5);
        ticks_in_menu.store(fx.ticks.load(.acquire) - t0, .release);
        alive.store(vMenuWindow(fx.tid) != null and fx.layer.count == 1, .release);
        vPostKey(vMenuWindow(fx.tid) orelse m, w32.VK_ESCAPE);
        // Keep the window alive past the close long enough for any second open to show itself.
        Sleep(400);
        vCloseMenus(fx); // a second open, if one happened, is ended too, so the test fails instead of hanging
        fx.done.store(true, .release);
    }
};

test "OS menu: one push opens exactly one TrackPopupMenuEx, and the sync timer ticking inside its modal loop opens nothing (01M8QEP4K item 2)" {
    var fx: VMenuFx = undefined;
    try vMenuSetup(&fx, "verify menu once");
    defer vMenuTeardown(&fx);
    var saw_menu = std.atomic.Value(bool).init(false);
    var ticks_in_menu = std.atomic.Value(u32).init(0);
    var alive = std.atomic.Value(bool).init(false);
    const th = try std.Thread.spawn(.{}, VTicksHelper.run, .{ &fx, &saw_menu, &ticks_in_menu, &alive });
    defer th.join();
    try vMenuOpen(&fx);
    try testing.expect(vPumpUntil(&fx.done, 8000));
    try testing.expect(saw_menu.load(.acquire)); // the entry became a real #32768 window from the posted open
    try testing.expect(ticks_in_menu.load(.acquire) >= 4); // WM_TIMER really was delivered while the menu was modal
    // The tick changed nothing: the same menu is still up with its entry still in the layer, and was opened by exactly one posted open.
    try testing.expect(alive.load(.acquire));
    try testing.expectEqual(@as(u32, 1), fx.opens);
    // The root menu's WM_INITMENUPOPUP came once: no second TrackPopupMenuEx, whatever the timer did meanwhile.
    try testing.expectEqual(@as(u32, 1), fx.init_popups);
    try testing.expect(vMenuWindow(fx.tid) == null); // and it ended: nothing re-opened it
    try testing.expectEqual(@as(usize, 0), fx.layer.count); // Escape was a view close: the entry left the layer
    try testing.expect(fx.w.menu_session == null);
}

// -- 3, 4: the OS highlight reaches the owner and folds into the model; a chosen row fires once, a grayed one never --

/// Helper-thread drive: post each key to the live menu window and wait for the OS to answer an arrow with a menu message (so every row
/// is observed), then Escape whatever is still up.
const VKeys = struct {
    fn run(fx: *VMenuFx, seq: []const usize) void {
        defer {
            vCloseMenus(fx); // whatever happened above, never leave the test thread wedged in the modal loop
            fx.done.store(true, .release);
        }
        if (vWaitMenu(fx) == null) return;
        Sleep(100); // the menu paints and the first WM_INITMENUPOPUP lands
        for (seq) |k| {
            const m = vMenuWindow(fx.tid) orelse return;
            const n = fx.n_events.load(.acquire);
            vPostKey(m, k);
            if (k == w32.VK_RETURN or k == w32.VK_ESCAPE) Sleep(300) else {
                _ = vWaitEvents(fx, n);
                Sleep(80);
            }
        }
    }
};

fn vDrive(fx: *VMenuFx, seq: []const usize) !void {
    const th = try std.Thread.spawn(.{}, VKeys.run, .{ fx, seq });
    defer th.join();
    try vMenuOpen(fx);
    try testing.expect(vPumpUntil(&fx.done, 15000));
    vPump(400); // a ghost second menu, if the close left one behind, opens from the reconcile after the first returns
}

test "OS menu: WM_MENUSELECT/WM_INITMENUPOPUP reach the owner, the model highlight and cascade follow, and a cancel leaves no level behind (01M8QEP4K item 3)" {
    var fx: VMenuFx = undefined;
    try vMenuSetup(&fx, "verify menu walk");
    defer vMenuTeardown(&fx);
    // Down x3 to More (past the separator), Right into the cascade, Left back out, Down to the cap-denied Paste, Escape.
    try vDrive(&fx, &.{ w32.VK_DOWN, w32.VK_DOWN, w32.VK_DOWN, w32.VK_RIGHT, w32.VK_LEFT, w32.VK_DOWN, w32.VK_ESCAPE });
    try testing.expect(vMenuWindow(fx.tid) == null);
    const n = fx.n_events.load(.acquire);
    try testing.expect(n >= 5);
    const ev = fx.events[0..n];

    var root: HMENU = null;
    var cascade_popup: HMENU = null;
    var saw_leaf_row0 = false;
    var saw_leaf_row1 = false;
    var saw_branch_row3 = false;
    var saw_paste_gray = false;
    var cascade_layer_count: usize = 0;
    for (ev) |e| {
        if (e.msg == w32.WM_INITMENUPOPUP) {
            if (root == null) root = e.popup else cascade_popup = e.popup;
            if (e.popup == cascade_popup) cascade_layer_count = e.layer_count;
            continue;
        }
        if (e.popup != root) continue;
        if (e.flags & w32.MF_POPUP != 0) {
            // A branch row reports its POSITION in the level, and that position is the model row (separator counted).
            try testing.expectEqual(@as(u16, 3), e.item);
            try testing.expectEqual(@as(isize, 3), e.row);
            saw_branch_row3 = true;
        } else if (e.item != 0) {
            // A leaf reports a command id; the model row it folded to is the position it was appended at.
            if (e.flags & w32.MF_GRAYED != 0) {
                try testing.expectEqual(@as(isize, 4), e.row);
                saw_paste_gray = true;
            } else if (e.row == 0) saw_leaf_row0 = true else if (e.row == 1) saw_leaf_row1 = true;
        }
    }
    try testing.expect(root != null);
    try testing.expect(saw_leaf_row0 and saw_leaf_row1 and saw_branch_row3 and saw_paste_gray);
    // The OS opened the cascade, and the model's own submenu open folded in: a child level joined the layer.
    try testing.expect(cascade_popup != null);
    try testing.expect(cascade_layer_count >= 2);
    // The cancel closed every level the OS had opened: no entry survives to be re-projected as a menu of its own.
    try testing.expectEqual(@as(usize, 0), fx.layer.count);
    try testing.expectEqual(@as(u32, 2), fx.init_popups); // the root and its one cascade, nothing after
    try testing.expectEqual(@as(u32, 0), v_cut_calls + v_copy_calls + v_paste_calls + v_sub_calls);
}

test "OS menu: a chosen row fires its action exactly once through the model (01M8QEP4K item 4)" {
    var fx: VMenuFx = undefined;
    try vMenuSetup(&fx, "verify menu choose");
    defer vMenuTeardown(&fx);
    try vDrive(&fx, &.{ w32.VK_DOWN, w32.VK_DOWN, w32.VK_RETURN }); // Cut, Copy, choose it
    try testing.expect(vMenuWindow(fx.tid) == null);
    try testing.expectEqual(@as(u32, 1), v_copy_calls);
    try testing.expectEqual(@as(u32, 0), v_cut_calls + v_paste_calls + v_sub_calls);
    try testing.expectEqual(@as(usize, 0), fx.layer.count); // the choice closed the level
    try testing.expectEqual(@as(u32, 1), fx.init_popups);
}

test "OS menu: opened from the keyboard it opens on its first item, so Enter fires it; opened by the pointer it opens on none, so Enter fires nothing (01M9VAYHQ)" {
    // Keyboard: no key posted but Enter. The model's highlight is row 0 from the open, and Enter runs "Cut".
    {
        var fx: VMenuFx = undefined;
        try vMenuSetup(&fx, "verify menu kbd open");
        defer vMenuTeardown(&fx);
        fx.cm.opened_by = .keyboard;
        try vDrive(&fx, &.{w32.VK_RETURN});
        try testing.expect(vMenuWindow(fx.tid) == null);
        try testing.expectEqual(@as(u32, 1), v_cut_calls);
        try testing.expectEqual(@as(u32, 0), v_copy_calls + v_paste_calls + v_sub_calls);
        try testing.expectEqual(@as(usize, 0), fx.layer.count);
    }
    // Pointer: the same Enter closes the menu and fires nothing (Windows' own behaviour, kept).
    {
        var fx: VMenuFx = undefined;
        try vMenuSetup(&fx, "verify menu pointer open");
        defer vMenuTeardown(&fx);
        try vDrive(&fx, &.{w32.VK_RETURN});
        try testing.expect(vMenuWindow(fx.tid) == null);
        try testing.expectEqual(@as(u32, 0), v_cut_calls + v_copy_calls + v_paste_calls + v_sub_calls);
        try testing.expectEqual(@as(usize, 0), fx.layer.count);
    }
}

/// Overwrite the stack below the caller with a recognisable pattern (a stand-in for the frames a real modal loop would run).
noinline fn vClobberStack() u8 {
    var junk: [8192]u8 = undefined;
    @memset(&junk, 0xA5);
    std.mem.doNotOptimizeAway(&junk);
    return junk[junk.len / 2];
}

test "OS menu: a legacy-children leaf fires through the no-submenu-hook fallback after the build frame is gone (01M970B8G item 1)" {
    v_sub_calls = 0;
    const kids = [_]prism.menu.MenuItem{.{ .label = "Child", .action = vSub }};
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "More", .children = &kids } }};
    var cm = prism.ContextMenu.init(&items);
    var session = OsMenuSession{ .root = &cm };
    const hmenu = CreatePopupMenu() orelse return error.SkipZigTest;
    defer _ = DestroyMenu(hmenu);
    try appendContextMenuItems(&session, hmenu, cm.items, null, cm.invoke_caps);
    try testing.expect(vClobberStack() == 0xA5); // the wrapped-children array lived in that dead frame
    var w = try Window.open("verify legacy leaf", 300, 200); // a real window: a later read of `self` in the fallback must not be UB
    defer {
        w.close();
        w.deinit();
    }
    w.fireOsMenuChoice(&session, 0);
    try testing.expectEqual(@as(u32, 1), v_sub_calls);
}

test "popup shells: the 17th distinct shell evicts a hidden one and a full registry of visible shells fails without a double free (01M970B8G item 5)" {
    var w = try Window.open("verify shell registry", 400, 300);
    defer w.deinit();
    defer w.close();
    var tbs: [MAX_POPUP_SHELLS + 2]prism.TextBlock = undefined;
    for (&tbs) |*t| t.* = prism.TextBlock.init("shell");
    const place = Window.EntryPlacement{ .origin = .{ .x = 10, .y = 10 }, .size = .{ .w = 40, .h = 30 }, .host = w.hwnd };
    // 17 distinct controls, each shown, recorded and then closed (hidden, kept): the registry never grows past its cap.
    for (&tbs, 0..) |*t, i| {
        if (i == MAX_POPUP_SHELLS + 1) break;
        const data = try std.heap.page_allocator.create(PopupShellData);
        data.* = .{ .win = &w, .control = &t.control, .kind = .popup };
        const hwnd = try w.createPopupShell(place, data);
        try w.recordShell(&t.control, hwnd, data);
        _ = ShowWindow(hwnd, w32.SW_HIDE);
    }
    try testing.expectEqual(@as(usize, MAX_POPUP_SHELLS), w.n_popup_shells);
    try testing.expect(w.popupShellEntryIdx(&tbs[0].control) == null); // the oldest hidden shell was evicted
    try testing.expect(w.popupShellEntryIdx(&tbs[MAX_POPUP_SHELLS].control) != null);
    // Every slot visible: nothing is safe to evict, the open fails and the caller (not recordShell) frees what it made.
    for (w.popup_shells[0..w.n_popup_shells]) |e| _ = ShowWindow(e.hwnd, w32.SW_SHOWNA);
    const last = &tbs[MAX_POPUP_SHELLS + 1];
    const data = try std.heap.page_allocator.create(PopupShellData);
    data.* = .{ .win = &w, .control = &last.control, .kind = .popup };
    const hwnd = try w.createPopupShell(place, data);
    try testing.expectError(error.PopupShellFull, w.recordShell(&last.control, hwnd, data));
    try testing.expect(IsWindow(hwnd) != 0); // recordShell destroyed nothing it did not own
    _ = DestroyWindow(hwnd);
    std.heap.page_allocator.destroy(data);
}

var v_chars_got: u32 = 0;
fn vCharsKey(_: *prism.Control, _: prism.Keystroke) bool {
    v_chars_got += 1;
    return true;
}

test "popup shell: a dangling high surrogate dies when the shell loses activation or is hidden, so a later low half joins nothing (b14 L4)" {
    var w = try Window.open("verify shell chars", 400, 300);
    defer w.deinit();
    defer w.close();
    var tb = prism.TextBlock.init("shell");
    tb.control.on_keystroke = vCharsKey;
    const place = Window.EntryPlacement{ .origin = .{ .x = 10, .y = 10 }, .size = .{ .w = 40, .h = 30 }, .host = w.hwnd };
    const data = try std.heap.page_allocator.create(PopupShellData);
    data.* = .{ .win = &w, .control = &tb.control, .kind = .popup, .activating = true };
    const hwnd = try w.createPopupShell(place, data);
    try w.recordShell(&tb.control, hwnd, data);
    v_chars_got = 0;
    // The control: a pair typed in one go is ONE keystroke.
    _ = SendMessageW(hwnd, w32.WM_CHAR, 0xD83D, 1);
    _ = SendMessageW(hwnd, w32.WM_CHAR, 0xDE00, 1);
    try testing.expectEqual(@as(u32, 1), v_chars_got);
    // Focus lost between the halves: the low half is a lone half, no keystroke.
    v_chars_got = 0;
    _ = SendMessageW(hwnd, w32.WM_CHAR, 0xD83D, 1);
    _ = SendMessageW(hwnd, w32.WM_ACTIVATE, w32.WA_INACTIVE, 0);
    _ = SendMessageW(hwnd, w32.WM_CHAR, 0xDE00, 1);
    try testing.expectEqual(@as(u32, 0), v_chars_got);
    // Hidden by the host (the entry left the layer) between the halves: the same.
    _ = SendMessageW(hwnd, w32.WM_CHAR, 0xD83D, 1);
    w.endSurface(.{ .control = &tb.control, .realization = .shell });
    _ = SendMessageW(hwnd, w32.WM_CHAR, 0xDE00, 1);
    try testing.expectEqual(@as(u32, 0), v_chars_got);
}

test "OS menu: a cap-denied row is drawn grayed and Enter on it chooses nothing (01M8QEP4K item 4)" {
    var fx: VMenuFx = undefined;
    try vMenuSetup(&fx, "verify menu grayed");
    defer vMenuTeardown(&fx);
    try vDrive(&fx, &.{ w32.VK_DOWN, w32.VK_DOWN, w32.VK_DOWN, w32.VK_DOWN, w32.VK_RETURN }); // Cut, Copy, More, Paste (grayed), Enter on it
    try testing.expect(vMenuWindow(fx.tid) == null);
    var saw_gray_paste = false;
    for (fx.events[0..fx.n_events.load(.acquire)]) |e| {
        if (e.msg == w32.WM_MENUSELECT and e.flags & w32.MF_GRAYED != 0 and e.row == 4) saw_gray_paste = true;
    }
    try testing.expect(saw_gray_paste); // the OS reports the row grayed, at the model's row 4
    try testing.expectEqual(@as(u32, 0), v_paste_calls); // and Enter on it fired nothing
    try testing.expectEqual(@as(u32, 0), v_cut_calls + v_copy_calls + v_sub_calls);
    try testing.expectEqual(@as(usize, 0), fx.layer.count);
}

// -- 5: EndMenu from outside the modal loop --

var v_end_tick: u32 = 0;
fn vOnTickClose(ctx: ?*anyopaque, _: prism.Tick) void {
    const fx: *VMenuFx = @ptrCast(@alignCast(ctx.?));
    if (fx.w.menu_session == null) return; // not inside the menu's modal loop yet
    v_end_tick += 1;
    // A model-originated close while the OS holds the loop: take the entry out of the layer. The next sync reconciles it into EndMenu.
    if (v_end_tick == 2) fx.cm.close();
}

const VEndHelper = struct {
    fn run(fx: *VMenuFx, rescued: *std.atomic.Value(bool)) void {
        defer fx.done.store(true, .release);
        const m = vWaitMenu(fx);
        if (m == null) return;
        var i: u32 = 0;
        while (i < 100 and vMenuWindow(fx.tid) != null) : (i += 1) Sleep(30); // 3 s for EndMenu to do it by itself
        if (vMenuWindow(fx.tid)) |still| {
            rescued.store(true, .release); // it did not: unwedge the loop so the test can fail instead of hanging
            vPostKey(still, w32.VK_ESCAPE);
            Sleep(300);
        }
    }
};

test "EndMenu: a model-originated close ends a tracked menu from inside its own modal loop (01M8QEP4K item 5)" {
    var fx: VMenuFx = undefined;
    try vMenuSetup(&fx, "verify endmenu");
    defer vMenuTeardown(&fx);
    fx.w.on_tick = vOnTickClose;
    v_end_tick = 0;
    var rescued = std.atomic.Value(bool).init(false);
    const th = try std.Thread.spawn(.{}, VEndHelper.run, .{ &fx, &rescued });
    defer th.join();
    try vMenuOpen(&fx);
    try testing.expect(vPumpUntil(&fx.done, 10000));
    try testing.expect(!rescued.load(.acquire)); // EndMenu ended it: nobody had to press Escape
    try testing.expect(v_end_tick >= 2); // the close really happened while the menu was up
    try testing.expect(vMenuWindow(fx.tid) == null);
    try testing.expect(fx.w.menu_session == null);
    try testing.expectEqual(@as(usize, 0), fx.layer.count);
    try testing.expectEqual(@as(u32, 0), v_cut_calls + v_copy_calls + v_paste_calls + v_sub_calls);
}

// -- 6: a pushed non-activating surface leaves the main window active and its focus where it was --

fn vWidget(w: *Window, kind: prism.WidgetKind) HWND {
    for (w.widgets[0..w.n_widgets]) |e| if (e.kind == kind) return e.hwnd;
    return null;
}

fn vOwnerDraw(w: *Window) ?WidgetEntry {
    for (w.widgets[0..w.n_widgets]) |e| if (e.owner_draw) return e;
    return null;
}

fn vExStyle(h: HWND) DWORD {
    return @truncate(@as(usize, @bitCast(GetWindowLongPtrW(h, w32.GWL_EXSTYLE))));
}

const v_candidates = [_][]const u8{ "alpha", "beta", "gamma", "delta" };

test "non-activating shell: a pushed CompletionPopup shows WS_EX_NOACTIVATE and leaves the main window active and the EDIT focused (01M8QEP4K item 6)" {
    var ti = prism.TextInput.init();
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify noactivate", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&ti.control);
    w.setOverlay(&layer);
    const edit = vWidget(&w, .edit);
    try testing.expect(edit != null);
    _ = SetFocus(edit);
    vPump(50);
    const active_before = GetActiveWindow();
    const focus_before = GetFocus();
    try testing.expect(focus_before == edit); // the baseline is real: the EDIT holds the keyboard in this thread

    var cp = prism.CompletionPopup.init(&v_candidates);
    cp.show();
    _ = try layer.push(&cp.control, prism.CompletionPopup.rectFor(&v_candidates, prism.COMPLETION_POPUP_MAX_VISIBLE, layoutPx(&w.measure_ctx, &w.pixel_metrics), 10, 40, .{ .w = 400, .h = 300 }), null);
    w.sync();
    vPump(100);
    const shell = w.shellHwndFor(&cp.control);
    try testing.expect(shell != null);
    try testing.expect(IsWindowVisible(shell) != 0); // SW_SHOWNA really showed it
    try testing.expect(vExStyle(shell) & w32.WS_EX_NOACTIVATE != 0);
    try testing.expect(GetActiveWindow() != shell);
    try testing.expect(GetActiveWindow() == active_before); // nothing took activation
    try testing.expect(GetFocus() == focus_before); // and the caret stayed in the EDIT, so Escape/Enter still reach the owner
}

// -- 8: a popup anchored inside an owner-draw island lands under the island's input row on screen --

fn vReplCandidates(_: *prism.Control, _: []const u8, _: ?*anyopaque) ?[]const []const u8 {
    return &v_candidates;
}

test "island-anchored popup: a Repl's completion popup lands at its island's origin plus its input row, not offset by the slot (01M8QEP4K item 8)" {
    const repl = try testing.allocator.create(prism.Repl);
    defer testing.allocator.destroy(repl);
    repl.* = prism.Repl.init();
    var header = prism.TextBlock.init("a header row that pushes the Repl's slot away from the origin");
    var kids = [_]*prism.Control{ &header.control, &repl.control };
    var stack = prism.StackPanel.init(&kids);
    var layer = prism.OverlayLayer{};
    var cp = prism.CompletionPopup.init(&v_candidates);
    repl.popup = .{ .popup = &cp, .layer = &layer };
    repl.on_candidates = vReplCandidates;
    var w = try Window.open("verify island popup", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.setOverlay(&layer);
    w.sync(); // publishes layer.bounds (client pixels)
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    var iwr: RECT = undefined;
    _ = GetWindowRect(isl.hwnd, &iwr);
    var icr: RECT = undefined;
    _ = GetClientRect(isl.hwnd, &icr);
    const font = odFontFor(w.dpi);
    try testing.expect(iwr.top > 0); // the slot really is away from the window's client origin
    const rows: i32 = @divFloor(icr.bottom, @as(i32, font.cellH()));

    // The keyboard's Tab, through the window's own key route (WM_CHAR -> the focus ring -> the focused Repl).
    const ring_items = [_]*prism.Control{&repl.control};
    var ring = prism.FocusRing.init(&ring_items);
    w.setFocusRing(&ring);
    try testing.expect(ring.focus(&repl.control));
    w.onChar('\t');
    try testing.expect(repl.isPopupOpen());
    const shell = w.shellHwndFor(&cp.control);
    try testing.expect(shell != null);
    var swr: RECT = undefined;
    _ = GetWindowRect(shell, &swr);
    // Island cells -> island pixels -> that island's screen origin: the popup's left is the island's left, and its top is the first
    // row under the island's last (input) row.
    try testing.expectEqual(iwr.left, swr.left);
    try testing.expectEqual(iwr.top + rows * @as(i32, font.cellH()), swr.top);
}

// -- 12, 18: a native EDIT's typing reads back per key, the caret survives the next sync, and the mask follows the model --

fn vEdits(w: *Window, out: []HWND) usize {
    var n: usize = 0;
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.kind == .edit and n < out.len) {
            out[n] = e.hwnd;
            n += 1;
        }
    }
    return n;
}

fn vStyleOf(h: HWND) DWORD {
    return @truncate(@as(usize, @bitCast(GetWindowLongPtrW(h, w32.GWL_STYLE))));
}

/// The EDIT's selection start and end (the caret is `end` of a collapsed one).
fn vSel(h: HWND) struct { start: u32, end: u32 } {
    var s: u32 = 0;
    var e: u32 = 0;
    _ = SendMessageW(h, w32.EM_GETSEL, @intFromPtr(&s), @bitCast(@intFromPtr(&e)));
    return .{ .start = s, .end = e };
}

fn vType(h: HWND, text: []const u8) void {
    for (text) |ch| _ = SendMessageW(h, w32.WM_CHAR, ch, 1);
}

var v_changes: u32 = 0;
var v_last_change: [64]u8 = undefined;
var v_last_change_len: usize = 0;
fn vOnChange(_: *prism.Control, txt: []const u8, _: ?*anyopaque) void {
    v_changes += 1;
    v_last_change_len = @min(txt.len, v_last_change.len);
    @memcpy(v_last_change[0..v_last_change_len], txt[0..v_last_change_len]);
}

test "TextInput typing: WM_CHAR into the EDIT fires on_change once per key with the full text, and the following sync leaves the caret where it was (01M8QEP4K item 18)" {
    var ti = prism.TextInput.init();
    ti.on_change = vOnChange;
    var w = try Window.open("verify typing", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&ti.control);
    var edits: [1]HWND = undefined;
    try testing.expectEqual(@as(usize, 1), vEdits(&w, &edits));
    const edit = edits[0];
    v_changes = 0;
    _ = SendMessageW(edit, w32.WM_CHAR, 'h', 1);
    try testing.expectEqual(@as(u32, 1), v_changes);
    try testing.expectEqualStrings("h", v_last_change[0..v_last_change_len]);
    _ = SendMessageW(edit, w32.WM_CHAR, 'i', 1);
    try testing.expectEqual(@as(u32, 2), v_changes);
    try testing.expectEqualStrings("hi", v_last_change[0..v_last_change_len]);
    try testing.expectEqualStrings("hi", ti.slice());
    w.sync(); // the model->view push must find the EDIT already holding the text and leave it alone
    try testing.expectEqual(@as(u32, 2), vSel(edit).end);
    // A caret moved off the end survives typing AND the sync after it: a push would have reset it.
    _ = SendMessageW(edit, w32.EM_SETSEL, 0, 0);
    _ = SendMessageW(edit, w32.WM_CHAR, 'z', 1);
    try testing.expectEqual(@as(u32, 3), v_changes);
    try testing.expectEqualStrings("zhi", ti.slice());
    w.sync();
    try testing.expectEqual(@as(u32, 1), vSel(edit).end);
    try testing.expectEqual(@as(u32, 3), v_changes); // and the sync's own SetWindowText echo was not read as a keystroke
}

test "masked TextInput: ES_PASSWORD EDIT reads typing back as the real text, setMask restyles it at runtime, and the toggled glyph matches a created-masked field's (01M8QEP4K item 12)" {
    var a = prism.TextInput.init();
    a.setMask(true);
    a.on_change = vOnChange;
    var b = prism.TextInput.init();
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify mask", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    var edits: [2]HWND = undefined;
    try testing.expectEqual(@as(usize, 2), vEdits(&w, &edits));
    const ea = edits[0];
    const eb = edits[1];
    // Created masked vs created plain.
    try testing.expect(vStyleOf(ea) & w32.ES_PASSWORD != 0);
    const glyph = SendMessageW(ea, w32.EM_GETPASSWORDCHAR, 0, 0);
    try testing.expect(glyph != 0);
    try testing.expect(vStyleOf(eb) & w32.ES_PASSWORD == 0);
    try testing.expectEqual(@as(LRESULT, 0), SendMessageW(eb, w32.EM_GETPASSWORDCHAR, 0, 0));
    // Typing into the masked EDIT reaches the model as the REAL text, not the glyphs.
    v_changes = 0;
    vType(ea, "pw");
    try testing.expectEqual(@as(u32, 2), v_changes);
    try testing.expectEqualStrings("pw", v_last_change[0..v_last_change_len]);
    try testing.expectEqualStrings("pw", a.slice());
    // A runtime toggle: unmasked -> masked takes the created-masked field's glyph and the style bit.
    b.setMask(true);
    w.sync();
    try testing.expect(vStyleOf(eb) & w32.ES_PASSWORD != 0);
    try testing.expectEqual(glyph, SendMessageW(eb, w32.EM_GETPASSWORDCHAR, 0, 0));
    // and back.
    b.setMask(false);
    w.sync();
    try testing.expect(vStyleOf(eb) & w32.ES_PASSWORD == 0);
    try testing.expectEqual(@as(LRESULT, 0), SendMessageW(eb, w32.EM_GETPASSWORDCHAR, 0, 0));
    // The created-masked field toggled off and on again also lands on the same glyph.
    a.setMask(false);
    w.sync();
    try testing.expectEqual(@as(LRESULT, 0), SendMessageW(ea, w32.EM_GETPASSWORDCHAR, 0, 0));
    a.setMask(true);
    w.sync();
    try testing.expectEqual(glyph, SendMessageW(ea, w32.EM_GETPASSWORDCHAR, 0, 0));
}

// -- 14, 15, 16: LISTBOX paging, app-driven selection, item refill --

fn vListText(h: HWND, msg: UINT, idx: usize, buf: []u16) []const u16 {
    const n = SendMessageW(h, msg, idx, @bitCast(@intFromPtr(buf.ptr)));
    return buf[0..@intCast(@max(0, n))];
}

fn vWideEql(w: []const u16, utf8: []const u8) bool {
    var tmp: [64]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&tmp, utf8) catch return false;
    return std.mem.eql(u16, w, tmp[0..n]);
}

const v_items_a = [_][]const u8{ "one", "two", "three" };
const v_items_b = [_][]const u8{ "alpha", "beta", "gamma", "delta", "epsilon" };

var v_confirm_calls: u32 = 0;
var v_confirm_index: usize = 99;
fn vOnConfirm(_: *prism.Control, index: usize, _: ?*anyopaque) void {
    v_confirm_calls += 1;
    v_confirm_index = index;
}

test "item refill: List/ComboBox setItems refills the native LISTBOX/COMBOBOX, and a double-click acts on the row now shown (01M8QEP4K item 16)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try prism.List.init(arena.allocator(), &v_items_a);
    list.on_confirm = vOnConfirm;
    var combo = prism.ComboBox.initNamed("combo", &v_items_a);
    var kids = [_]*prism.Control{ &list.control, &combo.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify refill", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const lb = vWidget(&w, .listbox);
    const cb = vWidget(&w, .combo);
    try testing.expect(lb != null and cb != null);
    try testing.expectEqual(@as(LRESULT, 3), SendMessageW(lb, w32.LB_GETCOUNT, 0, 0));
    try testing.expectEqual(@as(LRESULT, 3), SendMessageW(cb, w32.CB_GETCOUNT, 0, 0));

    try list.setItems(&v_items_b);
    combo.setItems(&v_items_b);
    w.sync();
    try testing.expectEqual(@as(LRESULT, 5), SendMessageW(lb, w32.LB_GETCOUNT, 0, 0));
    try testing.expectEqual(@as(LRESULT, 5), SendMessageW(cb, w32.CB_GETCOUNT, 0, 0));
    var buf: [64]u16 = undefined;
    for (v_items_b, 0..) |s, i| {
        try testing.expect(vWideEql(vListText(lb, w32.LB_GETTEXT, i, &buf), s));
        try testing.expect(vWideEql(vListText(cb, w32.CB_GETLBTEXT, i, &buf), s));
    }

    // A double-click on the row shown at index 2 confirms index 2 of the NEW items.
    var item: RECT = undefined;
    try testing.expect(SendMessageW(lb, w32.LB_GETITEMRECT, 2, @bitCast(@intFromPtr(&item))) >= 0);
    const lp = verifyLParam(item.left + 4, item.top + 2);
    v_confirm_calls = 0;
    _ = SendMessageW(lb, w32.WM_LBUTTONDOWN, 1, lp);
    _ = SendMessageW(lb, w32.WM_LBUTTONUP, 0, lp);
    _ = SendMessageW(lb, w32.WM_LBUTTONDBLCLK, 1, lp);
    _ = SendMessageW(lb, w32.WM_LBUTTONUP, 0, lp);
    try testing.expectEqual(@as(u32, 1), v_confirm_calls);
    try testing.expectEqual(@as(usize, 2), v_confirm_index);
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    try testing.expect(vWideEql(vListText(lb, w32.LB_GETTEXT, v_confirm_index, &buf), "gamma"));
}

// 100 one-word rows: far more than any viewport.
const v_many_items = blk: {
    @setEvalBranchQuota(100000);
    var a: [100][]const u8 = undefined;
    for (&a, 0..) |*s, i| s.* = std.fmt.comptimePrint("row {d}", .{i});
    break :blk a;
};

test "LISTBOX paging: a lone List in a ScrollViewer scrolls itself natively, and a List sharing the host pages by the viewport (01M8QEP4K item 14)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    {
        // Self-scrolling: the List is the ScrollViewer's only content.
        var list = try prism.List.init(arena.allocator(), &v_many_items);
        var sv = prism.ScrollViewer.init(arena.allocator(), &list.control);
        var w = try Window.open("verify page self", 400, 300);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(&sv.control);
        const lb = vWidget(&w, .listbox);
        try testing.expect(lb != null);
        list.setSelected(0, false);
        w.sync();
        try testing.expectEqual(@as(LRESULT, 0), SendMessageW(lb, w32.LB_GETCURSEL, 0, 0));
        var rc: RECT = undefined;
        _ = GetClientRect(lb, &rc);
        const item_h = SendMessageW(lb, w32.LB_GETITEMHEIGHT, 0, 0);
        const visible: isize = @divFloor(rc.bottom, @as(i32, @intCast(item_h)));
        try testing.expect(visible > 1 and visible < 100); // the LISTBOX is viewport-sized, not as tall as its rows
        _ = SendMessageW(lb, w32.WM_KEYDOWN, w32.VK_NEXT, 1);
        const cur = SendMessageW(lb, w32.LB_GETCURSEL, 0, 0);
        try testing.expect(cur > 1 and cur <= visible); // one native page, not the whole list
        try testing.expectEqual(@as(?usize, @intCast(cur)), list.selectedIndex()); // the model heard it through the host's forwarding
        _ = SendMessageW(lb, w32.WM_KEYDOWN, w32.VK_NEXT, 1); // the second page scrolls the LISTBOX itself
        try testing.expect(SendMessageW(lb, w32.LB_GETCURSEL, 0, 0) > visible);
        try testing.expect(SendMessageW(lb, w32.LB_GETTOPINDEX, 0, 0) > 0);
        try testing.expectEqual(@as(u16, 0), sv.scroll_y); // the host has nothing to scroll
    }
    {
        // Host-scrolls: a header shares the ScrollViewer, so the LISTBOX is as tall as every row and the hook pages by the viewport.
        var header = prism.TextBlock.init("a header sharing the scroll viewer");
        var list = try prism.List.init(arena.allocator(), &v_many_items);
        var kids = [_]*prism.Control{ &header.control, &list.control };
        var stack = prism.StackPanel.init(&kids);
        var sv = prism.ScrollViewer.init(arena.allocator(), &stack.control);
        var w = try Window.open("verify page host", 400, 300);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(&sv.control);
        const lb = vWidget(&w, .listbox);
        try testing.expect(lb != null);
        list.setSelected(0, false);
        w.sync();
        const host = GetParent(lb);
        var hc: RECT = undefined;
        _ = GetClientRect(host, &hc);
        const item_h: i32 = @intCast(SendMessageW(lb, w32.LB_GETITEMHEIGHT, 0, 0));
        _ = SendMessageW(lb, w32.WM_KEYDOWN, w32.VK_NEXT, 1);
        const cur = SendMessageW(lb, w32.LB_GETCURSEL, 0, 0);
        // A page of the viewport, never the native page of a 100-row-tall LISTBOX (which lands on the last row).
        try testing.expect(cur >= 1);
        try testing.expect(cur <= @divFloor(hc.bottom, item_h));
        try testing.expectEqual(@as(?usize, @intCast(cur)), list.selectedIndex());
        // Paging on again keeps moving forward by a page, and the host follows the selection.
        _ = SendMessageW(lb, w32.WM_KEYDOWN, w32.VK_NEXT, 1);
        const cur2 = SendMessageW(lb, w32.LB_GETCURSEL, 0, 0);
        try testing.expect(cur2 > cur and cur2 <= 2 * @divFloor(hc.bottom, item_h));
        try testing.expect(sv.scroll_y > 0);
        _ = SendMessageW(lb, w32.WM_KEYDOWN, w32.VK_PRIOR, 1);
        try testing.expectEqual(cur, SendMessageW(lb, w32.LB_GETCURSEL, 0, 0));
    }
}

const v_tbl_cols = [_]prism.Column{ .{ .title = "A", .width = 10 }, .{ .title = "B", .width = 10 } };
const v_tbl_rows = blk: {
    @setEvalBranchQuota(100000);
    var rows: [40][]const []const u8 = undefined;
    for (&rows, 0..) |*r, i| r.* = &.{ std.fmt.comptimePrint("r{d}", .{i}), "x" };
    break :blk rows;
};

test "app-driven selection: moving a table, list and tree cursor from code selects the native row, scrolls it into view and leaves 'none' as none (01M8QEP4K item 15)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // Table: the native row follows setRowCursor and is scrolled into view.
    {
        var tv = try prism.TableView.init(arena.allocator(), &v_tbl_cols, &v_tbl_rows);
        var w = try Window.open("verify table sel", 400, 200);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(&tv.control);
        const lv = verifyListOf(&w);
        try testing.expect(lv != null);
        try testing.expectEqual(@as(LRESULT, 0), SendMessageW(lv, w32.LVM_ISITEMVISIBLE, 35, 0)); // the premise: row 35 starts off screen
        tv.setRowCursor(.at(35));
        w.sync();
        try testing.expectEqual(@as(LRESULT, 35), SendMessageW(lv, w32.LVM_GETNEXTITEM, @bitCast(@as(isize, -1)), w32.LVNI_SELECTED));
        try testing.expect(SendMessageW(lv, w32.LVM_ISITEMVISIBLE, 35, 0) != 0);
        try testing.expectEqual(@as(usize, 35), tv.row_cursor.index()); // and the push did not bounce back through the model
    }
    // List: no selection shows none; an app selection shows the row.
    {
        var list = try prism.List.init(arena.allocator(), &v_many_items);
        var w = try Window.open("verify list sel", 400, 200);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(&list.control);
        const lb = vWidget(&w, .listbox);
        try testing.expect(lb != null);
        try testing.expectEqual(@as(?usize, null), list.selectedIndex());
        try testing.expectEqual(@as(LRESULT, -1), SendMessageW(lb, w32.LB_GETCURSEL, 0, 0));
        w.sync();
        try testing.expectEqual(@as(LRESULT, -1), SendMessageW(lb, w32.LB_GETCURSEL, 0, 0)); // a sync does not invent one
        list.setSelected(60, false);
        w.sync();
        try testing.expectEqual(@as(LRESULT, 60), SendMessageW(lb, w32.LB_GETCURSEL, 0, 0));
        const top = SendMessageW(lb, w32.LB_GETTOPINDEX, 0, 0);
        var rc: RECT = undefined;
        _ = GetClientRect(lb, &rc);
        const rows_shown: isize = @divFloor(rc.bottom, @as(i32, @intCast(SendMessageW(lb, w32.LB_GETITEMHEIGHT, 0, 0))));
        try testing.expect(top <= 60 and 60 < top + rows_shown + 1); // scrolled into view
    }
    // Tree: the cursor row is the native caret; a native expand goes through the model; a rebuild keeps both.
    {
        var leaves = [_]prism.TreeNode{ .{ .label = "c1" }, .{ .label = "c2" } };
        var roots = [_]prism.TreeNode{ .{ .label = "A", .children = &leaves }, .{ .label = "B" } };
        var tv = try prism.TreeView.init(arena.allocator(), &roots);
        defer tv.deinit();
        var w = try Window.open("verify tree sel", 400, 300);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(&tv.control);
        const tree = vWidget(&w, .tree);
        try testing.expect(tree != null);
        try testing.expectEqual(@as(LRESULT, 2), SendMessageW(tree, w32.TVM_GETCOUNT, 0, 0)); // A and B, A collapsed
        tv.setCursor(1);
        w.sync();
        try testing.expectEqual(@as(isize, 1), vTreeCaretRow(tree));
        // The OS's own +: veto'd, routed to the model, the forest rebuilt open on the next sync.
        const hA = nextTreeItem(tree, w32.TVGN_ROOT, null);
        try testing.expect(hA != null);
        _ = SendMessageW(tree, w32.TVM_EXPAND, 2, @bitCast(@intFromPtr(hA)));
        try testing.expect(roots[0].expanded); // the model took the expand
        w.sync();
        try testing.expectEqual(@as(LRESULT, 4), SendMessageW(tree, w32.TVM_GETCOUNT, 0, 0)); // c1, c2 appeared
        try testing.expect(vTreeExpanded(tree, nextTreeItem(tree, w32.TVGN_ROOT, null))); // expansion kept across the rebuild
        try testing.expectEqual(@as(isize, @intCast(tv.cursor)), vTreeCaretRow(tree)); // native caret and model cursor agree
        try testing.expect(tv.cursor < 4); // the cursor is a row index, kept in range by the rebuild
    }
}

fn vTreeCaretRow(tree: HWND) isize {
    const caret: HTREEITEM = @ptrFromInt(@as(usize, @bitCast(SendMessageW(tree, w32.TVM_GETNEXTITEM, w32.TVGN_CARET, 0))));
    if (caret == null) return -1;
    var it = TVITEMW{ .mask = w32.TVIF_HANDLE | w32.TVIF_LPARAM, .hItem = caret };
    _ = SendMessageW(tree, w32.TVM_GETITEMW, 0, @bitCast(@intFromPtr(&it)));
    return it.lParam;
}

fn vTreeExpanded(tree: HWND, item: HTREEITEM) bool {
    var it = TVITEMW{ .mask = w32.TVIF_HANDLE | w32.TVIF_STATE, .hItem = item, .stateMask = w32.TVIS_EXPANDED };
    _ = SendMessageW(tree, w32.TVM_GETITEMW, 0, @bitCast(@intFromPtr(&it)));
    return it.state & w32.TVIS_EXPANDED != 0;
}

// -- 11: the SplitView sash, by sent messages --

fn vSysCursor(id: usize) HCURSOR {
    return LoadCursorById(null, id);
}

fn vSash(w: *Window) HWND {
    for (w.widgets[0..w.n_widgets]) |e| if (e.isSash()) return e.hwnd;
    return null;
}

fn vWindowLeftTop(h: HWND) POINT {
    var r: RECT = undefined;
    _ = GetWindowRect(h, &r);
    return .{ .x = r.left, .y = r.top };
}

test "SplitView sash: the resize cursor over the strip, a sent drag moves the ratio and the strip, capture loss ends it, arrows nudge (01M8QEP4K item 11)" {
    var a = prism.TextBlock.init("left pane");
    var b = prism.TextBlock.init("right pane");
    var split = prism.SplitView.init(&a.control, &b.control);
    var w = try Window.open("verify sash", 600, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&split.control);
    const sash = vSash(&w);
    try testing.expect(sash != null);

    // The cursor: WM_SETCURSOR over the client area of the strip is answered with the axis's resize cursor.
    const hit_lp: LPARAM = @bitCast(w32.HTCLIENT | (@as(usize, w32.WM_MOUSEMOVE) << 16));
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(sash, w32.WM_SETCURSOR, @intFromPtr(sash), hit_lp));
    try testing.expect(GetCursor() == vSysCursor(w32.IDC_SIZEWE)); // panes side by side: dragged left and right

    // A drag: down on the strip takes the model's drag and the OS capture; a move follows the pointer along the axis.
    const r0 = split.ratio;
    const x0 = vWindowLeftTop(sash).x;
    var cr: RECT = undefined;
    _ = GetClientRect(sash, &cr);
    const down_lp = verifyLParam(1, 5);
    _ = SendMessageW(sash, w32.WM_LBUTTONDOWN, 1, down_lp);
    try testing.expect(split.drag_active);
    try testing.expect(GetCapture() == sash);
    _ = SendMessageW(sash, w32.WM_MOUSEMOVE, 1, verifyLParam(1 + 60, 5));
    try testing.expect(split.ratio > r0);
    const x1 = vWindowLeftTop(sash).x;
    try testing.expect(x1 > x0 + 30); // the strip itself moved with the ratio (a relayout), by about the 60 px dragged
    _ = SendMessageW(sash, w32.WM_LBUTTONUP, 0, verifyLParam(1 + 60, 5));
    try testing.expect(!split.drag_active);
    try testing.expect(GetCapture() != sash);

    // Capture taken away mid-drag (Alt-Tab, a modal loop): the gesture ends cleanly, and a later move drags nothing.
    _ = SendMessageW(sash, w32.WM_LBUTTONDOWN, 1, down_lp);
    try testing.expect(split.drag_active);
    _ = SendMessageW(sash, w32.WM_CAPTURECHANGED, 0, 0);
    try testing.expect(!split.drag_active);
    const r_lost = split.ratio;
    _ = SendMessageW(sash, w32.WM_MOUSEMOVE, 0, verifyLParam(1 + 120, 5));
    try testing.expectEqual(r_lost, split.ratio);
    _ = ReleaseCapture();

    // Arrow keys: the strip's own axis nudges by `step` and the strip follows; the other axis's arrows are not taken.
    const before = split.ratio;
    const xk0 = vWindowLeftTop(sash).x;
    _ = SendMessageW(sash, w32.WM_KEYDOWN, w32.VK_RIGHT, 1);
    try testing.expectApproxEqAbs(before + split.step, split.ratio, 0.001);
    try testing.expect(vWindowLeftTop(sash).x > xk0);
    _ = SendMessageW(sash, w32.WM_KEYDOWN, w32.VK_UP, 1);
    try testing.expectApproxEqAbs(before + split.step, split.ratio, 0.001);
    _ = SendMessageW(sash, w32.WM_KEYDOWN, w32.VK_LEFT, 1);
    try testing.expectApproxEqAbs(before, split.ratio, 0.001);
}

test "SplitView sash: stacked panes take the vertical-resize cursor and the Up/Down arrows (01M8QEP4K item 11)" {
    var a = prism.TextBlock.init("top pane");
    var b = prism.TextBlock.init("bottom pane");
    var split = prism.SplitView.init(&a.control, &b.control);
    split.orientation = .vertical;
    var w = try Window.open("verify sash v", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&split.control);
    const sash = vSash(&w);
    try testing.expect(sash != null);
    const hit_lp: LPARAM = @bitCast(w32.HTCLIENT | (@as(usize, w32.WM_MOUSEMOVE) << 16));
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(sash, w32.WM_SETCURSOR, @intFromPtr(sash), hit_lp));
    try testing.expect(GetCursor() == vSysCursor(w32.IDC_SIZENS));
    const before = split.ratio;
    _ = SendMessageW(sash, w32.WM_KEYDOWN, w32.VK_DOWN, 1);
    try testing.expectApproxEqAbs(before + split.step, split.ratio, 0.001);
    _ = SendMessageW(sash, w32.WM_KEYDOWN, w32.VK_RIGHT, 1); // not this axis
    try testing.expectApproxEqAbs(before + split.step, split.ratio, 0.001);
}

// -- 10: the StatusBar's text, drawn by the OS, against the parts the layout gave it --

extern "user32" fn PrintWindow(HWND, HDC, UINT) callconv(.winapi) BOOL;
extern "gdi32" fn CreateCompatibleDC(HDC) callconv(.winapi) HDC;
extern "gdi32" fn CreateDIBSection(HDC, *const BITMAPINFO, UINT, *?*anyopaque, ?*anyopaque, DWORD) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteDC(HDC) callconv(.winapi) BOOL;

/// The horizontal extent of 'ink' (pixels unlike the bar's face colour) of `h`'s client area inside `area`, drawn by the OS itself
/// (`PrintWindow`: the window need not be visible or foreground). Null when nothing but the face colour is there.
fn vInkSpan(h: HWND, area: RECT) !?struct { min_x: i32, max_x: i32 } {
    var cr: RECT = undefined;
    _ = GetClientRect(h, &cr);
    const cw = cr.right - cr.left;
    const ch = cr.bottom - cr.top;
    if (cw <= 0 or ch <= 0) return null;
    const screen = GetDC(null);
    defer _ = ReleaseDC(null, screen);
    const mem = CreateCompatibleDC(screen);
    defer _ = DeleteDC(mem);
    var bmi = BITMAPINFO{ .bmiHeader = .{ .biWidth = cw, .biHeight = -ch } };
    var bits: ?*anyopaque = null;
    const bmp = CreateDIBSection(mem, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0);
    if (bmp == null or bits == null) return error.NoBitmap;
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer _ = SelectObject(mem, old);
    if (PrintWindow(h, mem, w32.PW_CLIENTONLY | w32.PW_RENDERFULLCONTENT) == 0) return error.PrintWindowFailed;
    const px: [*]const u32 = @ptrCast(@alignCast(bits.?));
    const face_c = GetSysColor(@intCast(w32.COLOR_BTNFACE)); // 0x00BBGGRR
    const face: [3]i32 = .{ @intCast(face_c & 0xFF), @intCast((face_c >> 8) & 0xFF), @intCast((face_c >> 16) & 0xFF) };
    // Ink per column. A part's own sunken border is a line the whole height of the part (drawn or not depending on the theme state when the
    // capture ran), so a column inked top to bottom is a border, not text.
    var col_ink: [4096]u16 = @splat(0);
    const x0 = @max(0, area.left);
    const x1 = @min(@min(cw, area.right), col_ink.len);
    const y0 = @max(0, area.top);
    const y1 = @min(ch, area.bottom);
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const p = px[@intCast(y * cw + x)]; // 0x00RRGGBB
            const d = @abs(@as(i32, @intCast((p >> 16) & 0xFF)) - face[0]) + @abs(@as(i32, @intCast((p >> 8) & 0xFF)) - face[1]) + @abs(@as(i32, @intCast(p & 0xFF)) - face[2]);
            if (d > 200) col_ink[@intCast(x)] += 1;
        }
    }
    var min_x: i32 = std.math.maxInt(i32);
    var max_x: i32 = -1;
    var x = x0;
    while (x < x1) : (x += 1) {
        const n = col_ink[@intCast(x)];
        if (n == 0 or n * 10 >= (y1 - y0) * 8) continue; // blank, or a full-height line
        min_x = @min(min_x, x);
        max_x = @max(max_x, x);
    }
    if (max_x < 0) return null;
    return .{ .min_x = min_x, .max_x = max_x };
}

/// An island's paint (`paintOwnerDraw`, into a memory DC: no dependence on the window being shown), `0x00RRGGBB` per pixel, top-down, `alloc`-owned.
fn vPrintClient(alloc: std.mem.Allocator, h: HWND, control: *prism.Control, w_out: *i32, h_out: *i32) ![]u32 {
    var cr: RECT = undefined;
    _ = GetClientRect(h, &cr);
    const cw = cr.right - cr.left;
    const ch = cr.bottom - cr.top;
    if (cw <= 0 or ch <= 0) return error.EmptyClient;
    const screen = GetDC(null);
    defer _ = ReleaseDC(null, screen);
    const mem = CreateCompatibleDC(screen);
    defer _ = DeleteDC(mem);
    var bmi = BITMAPINFO{ .bmiHeader = .{ .biWidth = cw, .biHeight = -ch } };
    var bits: ?*anyopaque = null;
    const bmp = CreateDIBSection(mem, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0);
    if (bmp == null or bits == null) return error.NoBitmap;
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer _ = SelectObject(mem, old);
    const od = userData(OwnerDrawData, h) orelse return error.NoIsland;
    paintOwnerDraw(h, mem, control, od.window);
    const src: [*]const u32 = @ptrCast(@alignCast(bits.?));
    w_out.* = cw;
    h_out.* = ch;
    return alloc.dupe(u32, src[0..@intCast(cw * ch)]);
}

/// The Separator fixture of the N4 tests: a label, a rule across, and a row of label, rule down, label.
const VSeparators = struct {
    before: prism.TextBlock = prism.TextBlock.init("above"),
    hs: prism.Separator = prism.Separator.init(.horizontal),
    left: prism.TextBlock = prism.TextBlock.init("left"),
    vs: prism.Separator = prism.Separator.init(.vertical),
    right: prism.TextBlock = prism.TextBlock.init("right"),
    row_kids: [3]*prism.Control = undefined,
    row: prism.StackPanel = undefined,
    kids: [3]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,

    fn wire(self: *VSeparators) void {
        self.row_kids = .{ &self.left.control, &self.vs.control, &self.right.control };
        self.row = prism.StackPanel.init(&self.row_kids);
        self.row.orientation = .horizontal;
        self.kids = .{ &self.before.control, &self.hs.control, &self.row.control };
        self.stack = prism.StackPanel.init(&self.kids);
    }

    fn style(self: *VSeparators, st: prism.Style) void {
        self.hs.control.style = st;
        self.vs.control.style = st;
    }
};

fn vSeparatorHwnd(w: *Window, c: *const prism.Control) HWND {
    for (w.widgets[0..w.n_widgets]) |e| if (e.kind == .separator and e.control == c) return e.hwnd;
    return null;
}

/// A window's rect in its parent's client px.
fn vRectInParent(h: HWND) RECT {
    var r: RECT = undefined;
    _ = GetWindowRect(h, &r);
    var tl = POINT{ .x = r.left, .y = r.top };
    var br = POINT{ .x = r.right, .y = r.bottom };
    const p = GetParent(h);
    _ = ScreenToClient(p, &tl);
    _ = ScreenToClient(p, &br);
    return .{ .left = tl.x, .top = tl.y, .right = br.x, .bottom = br.y };
}

test "N4 (real Windows): a Separator realizes as an etched STATIC, SS_ETCHEDHORZ or SS_ETCHEDVERT by orientation, exactly the OS's edge thick, at its arranged rect, and is no island" {
    var f = VSeparators{};
    f.wire();
    try testing.expect(realize_plan.realizes(.separator));
    var w = try Window.open("verify separator", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&f.stack.control);
    try testing.expect(vOwnerDraw(&w) == null);
    var n_seps: usize = 0;
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.kind == .separator) n_seps += 1;
    }
    try testing.expectEqual(@as(usize, 2), n_seps);
    const edge_h: i32 = edgeThickness(w32.SM_CYEDGE, w.dpi).?;
    const edge_v: i32 = edgeThickness(w32.SM_CXEDGE, w.dpi).?;
    try testing.expectEqual(@as(?u16, @intCast(edge_h)), w.pixel_metrics.separator_thick_h); // probed with the window's DPI
    try testing.expectEqual(@as(?u16, @intCast(edge_v)), w.pixel_metrics.separator_thick_v);
    const hh = vSeparatorHwnd(&w, &f.hs.control);
    const vh = vSeparatorHwnd(&w, &f.vs.control);
    try testing.expect(hh != null and vh != null);
    try vClassIs(hh, "Static");
    try vClassIs(vh, "Static");
    try testing.expectEqual(w32.SS_ETCHEDHORZ, vWindowStyle(hh) & w32.SS_TYPEMASK);
    try testing.expectEqual(w32.SS_ETCHEDVERT, vWindowStyle(vh) & w32.SS_TYPEMASK);
    // The window is the rule: the arranged rect across its axis and the OS's edge thick across the other; both take the rect the layout gave.
    const rh = f.hs.control.rect;
    const rv = f.vs.control.rect;
    const wh = vRectInParent(hh);
    const wv = vRectInParent(vh);
    try testing.expectEqual(@as(i32, rh.x), wh.left);
    try testing.expectEqual(@as(i32, rh.y), wh.top);
    try testing.expectEqual(@as(i32, rh.w), wh.right - wh.left);
    try testing.expectEqual(edge_h, wh.bottom - wh.top);
    try testing.expectEqual(@as(i32, rh.h), edge_h); // the layout measured the same thickness
    try testing.expectEqual(@as(i32, rv.x), wv.left);
    try testing.expectEqual(@as(i32, rv.y), wv.top);
    try testing.expectEqual(edge_v, wv.right - wv.left);
    try testing.expectEqual(@as(i32, rv.w), edge_v);
    try testing.expectEqual(@as(i32, rv.h), wv.bottom - wv.top);
    // A resize keeps both rules at the layout's rects.
    w.relayout();
    const wh2 = vRectInParent(hh);
    try testing.expectEqual(@as(i32, f.hs.control.rect.w), wh2.right - wh2.left);
    try testing.expectEqual(edge_h, wh2.bottom - wh2.top);
}

test "N4 (real Windows): the OS's edge thickness is read at the window's DPI and again when it changes" {
    var f = VSeparators{};
    f.wire();
    var w = try Window.open("verify separator dpi", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&f.stack.control);
    resolveDpiApi();
    const get = pGetSystemMetricsForDpi orelse return error.SkipZigTest;
    // The metric is the OS's, per DPI; the window's pixel metrics are that, and a changed DPI re-reads it.
    for ([_]u32{ 96, 216 }) |d| {
        try testing.expectEqual(@as(?u16, @intCast(get(w32.SM_CYEDGE, d))), edgeThickness(w32.SM_CYEDGE, d));
        try testing.expectEqual(@as(?u16, @intCast(get(w32.SM_CXEDGE, d))), edgeThickness(w32.SM_CXEDGE, d));
    }
    w.dpi = if (w.dpi == 216) 96 else 216; // the window "moved" from another DPI
    w.pixel_metrics.separator_thick_h = 9;
    w.pixel_metrics.separator_thick_v = 9;
    w.reprimeForDpi();
    try testing.expectEqual(edgeThickness(w32.SM_CYEDGE, w.dpi), w.pixel_metrics.separator_thick_h);
    try testing.expectEqual(edgeThickness(w32.SM_CXEDGE, w.dpi), w.pixel_metrics.separator_thick_v);
    try testing.expectEqual(@as(i32, w.pixel_metrics.separator_thick_h.?), @as(i32, f.hs.control.rect.h));
}

test "N4 (real Windows): the etched rule is drawn in the system 3D colours whatever the window's theme and the control's style are; no colour hook or classic lever reaches it" {
    // Measured: SS_ETCHEDHORZ / SS_ETCHEDVERT paint an EDGE_ETCHED border in the NON-CLIENT area (the client is 0 px thick), so WM_CTLCOLORSTATIC,
    // which colours the client, is never asked for it, and the edge is COLOR_3DSHADOW then COLOR_3DHILIGHT as GetSysColor reads them.
    const shadow = win32_theme.rgbFromColorref(GetSysColor(@intCast(w32.COLOR_3DSHADOW)));
    const hilight = win32_theme.rgbFromColorref(GetSysColor(@intCast(w32.COLOR_3DHILIGHT)));
    for ([_]struct { t: ?*const prism.Theme, st: prism.Style, classic: bool, name: []const u8 }{
        .{ .t = &prism.theme.default, .st = .{}, .classic = false, .name = "dark" }, // dark
        .{ .t = &prism.theme.light, .st = .{}, .classic = false, .name = "light" },
        .{ .t = null, .st = .{}, .classic = false, .name = "system" }, // the system theme
        .{ .t = null, .st = .{ .fg = .red, .bg = .blue }, .classic = false, .name = "style" },
        .{ .t = &prism.theme.default, .st = .{ .fg = .red, .bg = .blue }, .classic = true, .name = "dark-style-classic" }, // dark and styled, with the classic lever pulled
    }) |look| {
        var f = VSeparators{};
        f.wire();
        f.style(look.st);
        var w = try Window.openThemed("verify separator look", 400, 300, look.t);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(&f.stack.control);
        vSettle(&w);
        if (look.classic) for (w.widgets[0..w.n_widgets]) |e| {
            if (e.kind == .separator) _ = SetWindowTheme(e.hwnd, std.unicode.utf8ToUtf16LeStringLiteral(""), std.unicode.utf8ToUtf16LeStringLiteral(""));
        };
        vSettle(&w);
        var cw: i32 = 0;
        const px = try vComposeClient(testing.allocator, w.hwnd, &cw);
        defer testing.allocator.free(px);
        const o: usize = @intCast(cw);
        const rh = f.hs.control.rect;
        const rv = f.vs.control.rect;
        try testing.expectEqual(shadow, px[rh.y * o + rh.x + 10] & 0xFFFFFF); // horizontal: shadow row on top, highlight row below
        try testing.expectEqual(hilight, px[(rh.y + 1) * o + rh.x + 10] & 0xFFFFFF);
        try testing.expectEqual(shadow, px[(rv.y + 10) * o + rv.x] & 0xFFFFFF); // vertical: shadow column left, highlight column right
        try testing.expectEqual(hilight, px[(rv.y + 10) * o + rv.x + 1] & 0xFFFFFF);
        // Nothing of the window colour or the style is on the rule's own two pixels.
        try testing.expect(px[rh.y * o + rh.x + 10] & 0xFFFFFF != w.sys.bg);
        try vShot(&w, look.name);
    }
}

test "N4 (real Windows): Windows' own UI Automation reports a native Separator as ControlType Separator once annotated with the separator role, with no name, and the control's name when it has one; no prism provider covers it" {
    var f = VSeparators{};
    f.wire();
    f.vs.control.name = "Divider";
    var w = try Window.open("verify separator uia", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&f.stack.control);
    w.sync();
    vPump(50);
    try testing.expect(vOwnerDraw(&w) == null);
    const ui = try UiaClient.open();
    defer ui.close();
    // Measured on Windows 11 (26300): an etched STATIC is a Graphic (UIA Image, 50006) until `setSeparatorRole` annotates it (`PROPID_ACC_ROLE` =
    // `ROLE_SYSTEM_SEPARATOR` through `IAccPropServices`), after which Windows' own provider reports UIA Separator (50038). No prism provider is involved.
    // The OS names a nameless STATIC after the nearest preceding label ("above" here), so the rule is given an explicit empty name.
    for ([_]struct { c: *const prism.Control, name: []const u8 }{ .{ .c = &f.hs.control, .name = "" }, .{ .c = &f.vs.control, .name = "Divider" } }) |want| {
        var el: ?*com.IUIAutomationElement = null;
        try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, vSeparatorHwnd(&w, want.c), &el));
        defer com.release(el.?);
        var seen: [8]UiaNode = undefined;
        var n: usize = 0;
        ui.walk(el.?, 0, &seen, &n);
        try testing.expectEqual(@as(usize, 1), n);
        try testing.expectEqual(@as(i32, 50038), seen[0].ctype);
        try testing.expectEqualStrings(want.name, seen[0].nameStr());
    }
}

/// The day a month calendar HWND has selected: `{year, month, day}`.
fn vCalSel(h: HWND) [3]u16 {
    var st = SYSTEMTIME{};
    _ = SendMessageW(h, w32.MCM_GETCURSEL, 0, @bitCast(@intFromPtr(&st)));
    return .{ st.wYear, st.wMonth, st.wDay };
}

fn vCalSet(h: HWND, y: u16, m: u16, d: u16) void {
    var st = SYSTEMTIME{ .wYear = y, .wMonth = m, .wDay = d };
    _ = SendMessageW(h, w32.MCM_SETCURSEL, 0, @bitCast(@intFromPtr(&st)));
}

/// What the control sends its parent when the user changes the selection, delivered to the window by hand.
fn vCalNotify(w: *Window, h: HWND, code: u32, y: u16, m: u16, d: u16) void {
    var nm = NMSELCHANGE{ .hdr = .{ .hwndFrom = h, .idFrom = 0, .code = code }, .stSelStart = .{ .wYear = y, .wMonth = m, .wDay = d }, .stSelEnd = .{ .wYear = y, .wMonth = m, .wDay = d } };
    _ = SendMessageW(w.hwnd, w32.WM_NOTIFY, 0, @bitCast(@intFromPtr(&nm)));
}

test "N2 (real Windows): a Calendar realizes as SysMonthCal32, shows the model's date, and is its own window rather than an island" {
    var sig = prism.Signal(u8).init(15);
    var cal = try prism.Calendar.init(2025, 6);
    try cal.bindDay(&sig);
    try testing.expect(realize_plan.realizes(.calendar));
    var kids = [_]*prism.Control{&cal.control};
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify calendar", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    try testing.expect(vOwnerDraw(&w) == null); // not an island
    const h = vWidget(&w, .calendar);
    try testing.expect(h != null);
    var cls: [32]u16 = undefined;
    const n: usize = @intCast(GetClassNameW(h, &cls, cls.len));
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("SysMonthCal32")[0..13], cls[0..n]);
    try testing.expectEqual([3]u16{ 2025, 6, 15 }, vCalSel(h));
    // Sized to the control's own minimum, not to prism's cell grid.
    var min = RECT{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    _ = SendMessageW(h, w32.MCM_GETMINREQRECT, 0, @bitCast(@intFromPtr(&min)));
    try testing.expect(min.right > 0 and min.bottom > 0);
    const cr = vClientRect(h);
    try testing.expectEqual(min.right - min.left, cr.right); // the HWND is one month at the OS's own size, in a slot the layout may have stretched
    try testing.expectEqual(min.bottom - min.top, cr.bottom);
    try testing.expect(cal.control.rect.h >= @as(u16, @intCast(min.bottom - min.top))); // and the slot measured to hold it, in either look
}

test "N2 (real Windows): a month calendar's change reaches the model (a notification, and the control's own arrow key), and a model change moves the control" {
    var sig = prism.Signal(u8).init(15);
    var cal = try prism.Calendar.init(2025, 6);
    try cal.bindDay(&sig);
    var w = try Window.open("verify calendar bind", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&cal.control);
    const h = vWidget(&w, .calendar);
    // A set on the control plus the notification the control would send: the bound signal and the shown month follow.
    vCalSet(h, 2025, 6, 20);
    vCalNotify(&w, h, w32.MCN_SELCHANGE, 2025, 6, 20);
    try testing.expectEqual(@as(u8, 20), sig.get());
    // The user paged to another month: the model shows that month, and its day is written back clamped where the month is shorter.
    vCalSet(h, 2025, 2, 28);
    vCalNotify(&w, h, w32.MCN_SELECT, 2025, 2, 28);
    try testing.expectEqual(@as(u16, 2025), cal.year);
    try testing.expectEqual(@as(u8, 2), @backingInt(cal.month));
    try testing.expectEqual(@as(u8, 28), sig.get());
    // The control's own keyboard: Right moves one day and the control itself sends MCN_SELCHANGE (no notification built here).
    _ = SetFocus(h);
    _ = SendMessageW(h, w32.WM_KEYDOWN, w32.VK_RIGHT, 1);
    vPump(50);
    try testing.expectEqual(@as(u8, 1), sig.get());
    try testing.expectEqual(@as(u8, 3), @backingInt(cal.month));
    try testing.expectEqual([3]u16{ 2025, 3, 1 }, vCalSel(h));
    // A model change moves the control: a day, then a month and a day.
    sig.set(9);
    w.sync();
    try testing.expectEqual([3]u16{ 2025, 3, 9 }, vCalSel(h));
    cal.showMonth(2026, .jan);
    cal.setDay(31);
    w.sync();
    try testing.expectEqual([3]u16{ 2026, 1, 31 }, vCalSel(h));
}

test "N2 (real Windows): a Calendar with no day selected shows its month with day 1 and leaves the model's 0 alone until the user picks" {
    var sig = prism.Signal(u8).init(0);
    var cal = try prism.Calendar.init(2025, 6);
    try cal.bindDay(&sig);
    var w = try Window.open("verify calendar none", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&cal.control);
    const h = vWidget(&w, .calendar);
    try testing.expectEqual([3]u16{ 2025, 6, 1 }, vCalSel(h)); // the control always has a selection: the month's first day
    w.sync();
    try testing.expectEqual(@as(u8, 0), sig.get());
    vCalNotify(&w, h, w32.MCN_SELECT, 2025, 6, 12);
    try testing.expectEqual(@as(u8, 12), sig.get());
}

test "N2 (real Windows): a month calendar takes the look's colours unthemed on a dark theme, and gives them back with its visual style on a light one" {
    var cal = try prism.Calendar.init(2025, 6);
    var kids = [_]*prism.Control{&cal.control};
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify calendar theme", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.setTheme(&prism.theme.default);
    vSettle(&w);
    const e = vEntry(&w, .calendar).?;
    const want = vInk(&prism.theme.default, &w.sys, .{});
    try testing.expect(e.classic);
    try testing.expect(GetWindowTheme(e.hwnd) == null);
    const get = struct {
        fn color(h: HWND, role: u32) u32 {
            return @truncate(@as(usize, @bitCast(SendMessageW(h, w32.MCM_GETCOLOR, role, 0))));
        }
    }.color;
    try testing.expectEqual(win32_theme.colorrefFromRgb(want.bg.?), get(e.hwnd, w32.MCSC_MONTHBK));
    try testing.expectEqual(win32_theme.colorrefFromRgb(want.fg.?), get(e.hwnd, w32.MCSC_TEXT));
    // What the control painted: the look's background fills the day grid and its ink is in the day numbers.
    const cr = vClientRect(e.hwnd);
    try testing.expectEqual(want.bg.?, vPixel(e.hwnd, cr.right - 6, cr.bottom - 6));
    try testing.expect(vShows(e.hwnd, cr, want.fg.?, 40));
    try vShot(&w, "n2-calendar-dark");
    // Light: the visual style returns and the control's own colours with it.
    w.setTheme(&prism.theme.light);
    vSettle(&w);
    const e2 = vEntry(&w, .calendar).?;
    try testing.expect(!e2.classic);
    try testing.expect(GetWindowTheme(e2.hwnd) != null);
    try testing.expectEqual(GetSysColor(@intCast(w32.COLOR_WINDOW)), get(e2.hwnd, w32.MCSC_MONTHBK));
    try vShot(&w, "n2-calendar-light");
}

test "N2 (real Windows): a UI Automation client reads the native month calendar's own tree from Windows (previous / next buttons, a table of day items), and no prism provider covers it" {
    var cal = try prism.Calendar.init(2025, 6);
    var kids = [_]*prism.Control{&cal.control};
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify calendar uia", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.sync();
    vPump(50);
    try testing.expect(vOwnerDraw(&w) == null); // no island: nothing of prism's provider is attached to this control
    const h = vWidget(&w, .calendar);
    const ui = try UiaClient.open();
    defer ui.close();
    var el: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, h, &el));
    defer com.release(el.?);
    var seen: [96]UiaNode = undefined;
    var n: usize = 0;
    ui.walk(el.?, 0, &seen, &n);
    // Measured on Windows 11 (26300): the root is a Pane named "Calendar Control" (not ControlType Calendar), its children the Previous and Next
    // buttons, the selected date as a Custom node, the title (a button too), and a Table whose rows hold the weekday headers and the day DataItems. Prism's
    // own provider would have answered a Group named by the control and a node per day it does not carry.
    try testing.expectEqualStrings("Calendar Control", seen[0].nameStr());
    try testing.expectEqual(@as(i32, 50033), seen[0].ctype);
    var next = false;
    var previous = false;
    var tables: usize = 0;
    var days: usize = 0;
    for (seen[1..n]) |nd| switch (nd.ctype) {
        50000 => {
            if (std.mem.eql(u8, nd.nameStr(), "Next")) next = true;
            if (std.mem.eql(u8, nd.nameStr(), "Previous")) previous = true;
        },
        50036 => tables += 1,
        50029 => days += 1,
        else => {},
    };
    try testing.expect(next and previous);
    try testing.expectEqual(@as(usize, 1), tables);
    try testing.expect(days >= 30);
}

/// The value a date / time picker HWND holds: `{flag, year, month, day, hour, minute}`.
extern "kernel32" fn GetTimeFormatEx(?[*:0]const u16, u32, ?*const SYSTEMTIME, ?[*:0]const u16, ?[*]u16, i32) callconv(.winapi) i32;

/// `hour:minute` as the locale's short time format writes it: the picture the picker was given (`timePickerFormat`) run through `GetTimeFormatEx`,
/// UTF-8 in the first 32 bytes of `buf`.
fn vLocaleTime(hour: u16, minute: u16, buf: *[64]u8) []const u8 {
    var fb: [80]u16 = undefined;
    const st = SYSTEMTIME{ .wYear = 2000, .wMonth = 1, .wDay = 1, .wHour = hour, .wMinute = minute };
    var out: [32]u16 = undefined;
    const n = GetTimeFormatEx(null, 0, &st, timePickerFormat(&fb), &out, out.len);
    if (n < 2) return "";
    const len = std.unicode.utf16LeToUtf8(buf[0..32], out[0..@intCast(n - 1)]) catch return "";
    return buf[0..len];
}

fn vPickerVal(h: HWND) [6]u16 {
    var st = SYSTEMTIME{};
    const flag = pickerGet(h, &st);
    return .{ @intCast(flag), st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute };
}

fn vPickerSet(h: HWND, y: u16, mo: u16, d: u16, hr: u16, mi: u16) void {
    var st = SYSTEMTIME{ .wYear = y, .wMonth = mo, .wDay = d, .wHour = hr, .wMinute = mi };
    _ = SendMessageW(h, w32.DTM_SETSYSTEMTIME, w32.GDT_VALID, @bitCast(@intFromPtr(&st)));
}

/// What the control sends its parent when the user changes it, delivered to the window by hand.
fn vPickerNotify(w: *Window, h: HWND, flags: u32, y: u16, mo: u16, d: u16, hr: u16, mi: u16) void {
    var nm = NMDATETIMECHANGE{ .hdr = .{ .hwndFrom = h, .idFrom = 0, .code = w32.DTN_DATETIMECHANGE }, .dwFlags = flags, .st = .{ .wYear = y, .wMonth = mo, .wDay = d, .wHour = hr, .wMinute = mi } };
    _ = SendMessageW(w.hwnd, w32.WM_NOTIFY, 0, @bitCast(@intFromPtr(&nm)));
}

fn vClassIs(h: HWND, want: []const u8) !void {
    var cls: [64]u16 = undefined;
    const n: usize = @intCast(GetClassNameW(h, &cls, cls.len));
    var buf: [64]u8 = undefined;
    const len = try std.unicode.utf16LeToUtf8(&buf, cls[0..n]);
    try testing.expectEqualStrings(want, buf[0..len]);
}

fn vWindowStyle(h: HWND) u32 {
    return @truncate(@as(usize, @bitCast(GetWindowLongPtrW(h, w32.GWL_STYLE))));
}

fn vPickerText(h: HWND, buf: []u8) []const u8 {
    var wb: [64]u16 = undefined;
    const n: usize = @intCast(GetWindowTextW(h, &wb, wb.len));
    const len = std.unicode.utf16LeToUtf8(buf, wb[0..n]) catch return "";
    return buf[0..len];
}

test "N3 (real Windows): a DatePicker realizes as SysDateTimePick32 with the short century format and a none box only when it allows none, shows the model's date, and is no island" {
    var sig = prism.Signal(u8).init(15);
    var dp = try prism.DatePicker.init(2025, 6, 15);
    try dp.calendar.bindDay(&sig);
    try testing.expect(realize_plan.realizes(.datepicker));
    // The none box only where the app allows none.
    var dpn = try prism.DatePicker.init(2025, 6, 15);
    dpn.allow_none = true;
    var wn = try Window.open("verify datepicker allow_none", 300, 200);
    defer {
        wn.close();
        wn.deinit();
    }
    try wn.present(&dpn.control);
    try testing.expect(vWindowStyle(vWidget(&wn, .datepicker)) & w32.DTS_SHOWNONE != 0);
    var kids = [_]*prism.Control{&dp.control};
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify datepicker", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    try testing.expect(vOwnerDraw(&w) == null);
    const h = vWidget(&w, .datepicker);
    try testing.expect(h != null);
    try vClassIs(h, "SysDateTimePick32");
    const st = vWindowStyle(h);
    try testing.expectEqual(w32.DTS_SHORTDATECENTURYFORMAT, st & w32.DTS_SHORTDATECENTURYFORMAT);
    try testing.expect(st & w32.DTS_SHOWNONE == 0);
    try testing.expect(st & w32.DTS_UPDOWN == 0);
    try testing.expectEqual([6]u16{ 0, 2025, 6, 15, 0, 0 }, blk: {
        var v = vPickerVal(h);
        v[4] = 0;
        v[5] = 0;
        break :blk v;
    });
    // One field at the control's own ideal size, in a slot measured to hold it; the embedded Calendar is not realized.
    var sz = SIZE{ .cx = 0, .cy = 0 };
    try testing.expect(SendMessageW(h, w32.DTM_GETIDEALSIZE, 0, @bitCast(@intFromPtr(&sz))) != 0);
    try testing.expect(sz.cx > 0 and sz.cy > 0);
    try testing.expect(w.pixel_metrics.date_picker_min != null and w.pixel_metrics.time_picker_min != null); // probed with the window's font and DPI
    const cr = vClientRect(h);
    try testing.expectEqual(sz.cx, cr.right);
    try testing.expectEqual(sz.cy, cr.bottom);
    try testing.expect(dp.control.rect.h >= @as(u16, @intCast(sz.cy)) and dp.control.rect.w >= @as(u16, @intCast(sz.cx)));
    var n_pickers: usize = 0;
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.kind == .calendar) return error.EmbeddedCalendarRealized;
        if (e.kind == .datepicker) n_pickers += 1;
    }
    try testing.expectEqual(@as(usize, 1), n_pickers);
}

test "N3 (real Windows): a TimePicker realizes as SysDateTimePick32 with DTS_TIMEFORMAT | DTS_UPDOWN and the locale's short time format" {
    var tp = prism.TimePicker.init(9, 5);
    try testing.expect(realize_plan.realizes(.timepicker));
    var w = try Window.open("verify timepicker", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tp.control);
    try testing.expect(vOwnerDraw(&w) == null);
    const h = vWidget(&w, .timepicker);
    try testing.expect(h != null);
    try vClassIs(h, "SysDateTimePick32");
    const st = vWindowStyle(h);
    try testing.expectEqual(w32.DTS_TIMEFORMAT, st & w32.DTS_TIMEFORMAT);
    try testing.expect(st & w32.DTS_UPDOWN != 0);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(vLocaleTime(9, 5, &buf), vPickerText(h, buf[32..])); // the locale's own short time format
    const v = vPickerVal(h);
    try testing.expectEqual([3]u16{ 0, 9, 5 }, [3]u16{ v[0], v[4], v[5] });
}

test "N3 (real Windows): a date picker's value reaches the model (a notification, the none box, and the control's own key), and a model change moves the control" {
    var sig = prism.Signal(u8).init(15);
    var dp = try prism.DatePicker.init(2025, 6, 15);
    dp.allow_none = true;
    try dp.calendar.bindDay(&sig);
    var w = try Window.open("verify datepicker bind", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&dp.control);
    const h = vWidget(&w, .datepicker);
    // A set on the control plus the notification it would send: the bound signal and the shown month follow.
    vPickerSet(h, 2025, 6, 20, 0, 0);
    vPickerNotify(&w, h, w32.GDT_VALID, 2025, 6, 20, 0, 0);
    try testing.expectEqual(@as(u8, 20), sig.get());
    // Another month: the model shows it, the day clamped where the month is shorter.
    vPickerSet(h, 2025, 2, 28, 0, 0);
    vPickerNotify(&w, h, w32.GDT_VALID, 2025, 2, 28, 0, 0);
    try testing.expectEqual(@as(u16, 2025), dp.getYear());
    try testing.expectEqual(@as(u8, 2), @backingInt(dp.getMonth()));
    try testing.expectEqual(@as(u8, 28), sig.get());
    // The none box cleared: the model has no day.
    vPickerNotify(&w, h, w32.GDT_NONE, 0, 0, 0, 0, 0);
    try testing.expectEqual(@as(u8, 0), sig.get());
    // The control's own keyboard: Up on the focused field changes the value, and the control itself sends the notification.
    sig.set(15);
    w.sync();
    _ = SetFocus(h);
    _ = SendMessageW(h, w32.WM_KEYDOWN, w32.VK_RIGHT, 1); // focus starts on the none box; Right moves to the first field
    const before = vPickerVal(h);
    _ = SendMessageW(h, w32.WM_KEYDOWN, w32.VK_UP, 1);
    vPump(50);
    const after = vPickerVal(h);
    try testing.expect(!std.mem.eql(u16, &before, &after));
    try testing.expectEqual(after[1], dp.getYear());
    try testing.expectEqual(after[2], @as(u16, @backingInt(dp.getMonth())));
    try testing.expectEqual(@as(u16, sig.get()), after[3]);
    // A model change moves the control: a day, then a month and a day, then none, then a day again.
    sig.set(9);
    w.sync();
    try testing.expectEqual(@as(u16, 9), vPickerVal(h)[3]);
    dp.calendar.showMonth(2026, .jan);
    dp.calendar.setDay(31);
    w.sync();
    try testing.expectEqual([4]u16{ 0, 2026, 1, 31 }, vPickerVal(h)[0..4].*);
    sig.set(0);
    w.sync();
    try testing.expectEqual(@as(u16, w32.GDT_NONE), vPickerVal(h)[0]);
    sig.set(4);
    w.sync();
    try testing.expectEqual([4]u16{ 0, 2026, 1, 4 }, vPickerVal(h)[0..4].*);
}

test "N3 (real Windows): a date picker whose model has no day shows none when it allows none, and the month's 1st (writing nothing back) when it does not" {
    var sig = prism.Signal(u8).init(0);
    var dp = try prism.DatePicker.init(2025, 6, 0);
    try dp.calendar.bindDay(&sig);
    var w = try Window.open("verify datepicker none", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&dp.control);
    const h = vWidget(&w, .datepicker);
    try testing.expectEqual([4]u16{ 0, 2025, 6, 1 }, vPickerVal(h)[0..4].*);
    w.sync();
    try testing.expectEqual(@as(u8, 0), sig.get());
    vPickerNotify(&w, h, w32.GDT_VALID, 2025, 6, 12, 0, 0);
    try testing.expectEqual(@as(u8, 12), sig.get());
    // Allowed: the same model is the box cleared, and it is the control's own none that reaches the model.
    var sig2 = prism.Signal(u8).init(0);
    var dp2 = try prism.DatePicker.init(2025, 6, 0);
    dp2.allow_none = true;
    try dp2.calendar.bindDay(&sig2);
    var w2 = try Window.open("verify datepicker allow none", 400, 300);
    defer {
        w2.close();
        w2.deinit();
    }
    try w2.present(&dp2.control);
    const h2 = vWidget(&w2, .datepicker);
    try testing.expectEqual(@as(u16, w32.GDT_NONE), vPickerVal(h2)[0]);
    vPickerNotify(&w2, h2, w32.GDT_VALID, 2025, 6, 7, 0, 0);
    try testing.expectEqual(@as(u8, 7), sig2.get());
    _ = SetFocus(h2);
    // A click on the none box clears it (the control's own mouse handling; the box is the first square of the field).
    const cr = vClientRect(h2);
    const at: isize = (@as(isize, @divTrunc(cr.bottom, 2)) << 16) | @as(isize, @divTrunc(cr.bottom, 2));
    _ = SendMessageW(h2, 0x0201, 1, at); // WM_LBUTTONDOWN
    _ = SendMessageW(h2, 0x0202, 0, at); // WM_LBUTTONUP
    vPump(50);
    try testing.expectEqual(@as(u8, 0), sig2.get());
}

test "N3 (real Windows): the time picker's format is the locale's short time, at minute resolution" {
    var fb: [80]u16 = undefined;
    const f = timePickerFormat(&fb);
    const len = std.mem.len(f);
    try testing.expect(len > 0);
    var os_fmt: [80]u16 = undefined;
    const on = GetLocaleInfoEx(null, LOCALE_SSHORTTIME, &os_fmt, os_fmt.len); // what the OS says the user's short time is, asked afresh
    try testing.expect(on > 1);
    try testing.expectEqualSlices(u16, os_fmt[0..@intCast(on - 1)], f[0..len]);
    for (f[0..len]) |c| try testing.expect(c != 's' and c != 'S'); // no seconds
    var tp = prism.TimePicker.init(17, 45);
    var w = try Window.open("verify timepicker locale", 300, 200);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tp.control);
    var buf: [64]u8 = undefined;
    const want = vLocaleTime(17, 45, &buf);
    try testing.expect(want.len > 0);
    try testing.expectEqualStrings(want, vPickerText(vWidget(&w, .timepicker), buf[32..]));
}

test "N3 (real Windows): a time picker's value reaches the model (a notification and the control's own Up key), and a model change moves the control" {
    var hs = prism.Signal(u8).init(9);
    var ms = prism.Signal(u8).init(30);
    var tp = prism.TimePicker.init(9, 30);
    try tp.bindHour(&hs);
    try tp.bindMinute(&ms);
    var w = try Window.open("verify timepicker bind", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tp.control);
    const h = vWidget(&w, .timepicker);
    vPickerSet(h, 2000, 1, 1, 17, 45);
    vPickerNotify(&w, h, w32.GDT_VALID, 2000, 1, 1, 17, 45);
    try testing.expectEqual(@as(u8, 17), hs.get());
    try testing.expectEqual(@as(u8, 45), ms.get());
    // The control's own keyboard: Up on the focused (hour) field moves the hour, and the control sends the notification.
    _ = SetFocus(h);
    _ = SendMessageW(h, w32.WM_KEYDOWN, w32.VK_UP, 1);
    vPump(50);
    try testing.expectEqual(@as(u8, 18), hs.get());
    try testing.expectEqual(@as(u16, 18), vPickerVal(h)[4]);
    // A model change moves the control.
    ms.set(7);
    hs.set(23);
    w.sync();
    const v = vPickerVal(h);
    try testing.expectEqual([2]u16{ 23, 7 }, [2]u16{ v[4], v[5] });
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(vLocaleTime(23, 7, &buf), vPickerText(h, buf[32..]));
}

/// Open `h`'s drop-down month calendar (F4 on the control, as a user would) and return its HWND.
fn vDropDown(h: HWND) HWND {
    _ = SetFocus(h);
    _ = SendMessageW(h, w32.WM_KEYDOWN, w32.VK_RIGHT, 1); // off the none box
    _ = SendMessageW(h, w32.WM_KEYDOWN, 0x73, 1); // F4
    vPump(300);
    return @ptrFromInt(@as(usize, @bitCast(SendMessageW(h, w32.DTM_GETMONTHCAL, 0, 0))));
}

fn vCloseDropDown(h: HWND) void {
    _ = SendMessageW(h, w32.WM_KEYDOWN, 0x1B, 1); // Escape
    vPump(100);
}

fn vShotHwnd(h: HWND, name: []const u8) !void {
    var prefix_buf: [200]u8 = undefined;
    const prefix = vShotPrefix(&prefix_buf) orelse return;
    var path_buf: [300]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}{s}.bmp", .{ prefix, name }) catch return;
    var cw: i32 = 0;
    const px = try vComposeClient(testing.allocator, h, &cw);
    defer testing.allocator.free(px);
    vSaveBmp(path, px, cw);
}

test "N3 (real Windows): a date picker's field stays the system's own, and its drop-down calendar takes the look's colours unthemed on a dark theme and its visual style on a light one" {
    var dp = try prism.DatePicker.init(2025, 6, 15);
    var tp = prism.TimePicker.init(9, 30);
    var kids = [_]*prism.Control{ &dp.control, &tp.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify picker theme", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.setTheme(&prism.theme.default);
    vSettle(&w);
    const h = vWidget(&w, .datepicker);
    const want = vInk(&prism.theme.default, &w.sys, .{});
    // The field: no lever reaches it (no WM_CTLCOLOR, no custom draw, no dark class), so it is painted by the OS as it is on a light window.
    try vShot(&w, "n3-dark");
    const get = struct {
        fn color(hh: HWND, role: u32) u32 {
            return @truncate(@as(usize, @bitCast(SendMessageW(hh, w32.DTM_GETMCCOLOR, role, 0))));
        }
    }.color;
    try testing.expectEqual(win32_theme.colorrefFromRgb(want.bg.?), get(h, w32.MCSC_MONTHBK));
    try testing.expectEqual(win32_theme.colorrefFromRgb(want.fg.?), get(h, w32.MCSC_TEXT));
    const mc = vDropDown(h);
    try testing.expect(mc != null);
    try vClassIs(mc, "SysMonthCal32");
    try testing.expect(GetWindowTheme(mc) == null); // unthemed: the visual style would ignore the colours
    const cr = vClientRect(mc);
    try testing.expectEqual(want.bg.?, vPixel(mc, cr.right - 6, cr.bottom - 30));
    try testing.expect(vShows(mc, cr, want.fg.?, 40));
    try vShotHwnd(mc, "n3-drop-dark");
    vCloseDropDown(h);
    // Light: the visual style and the system colours come back with it.
    w.setTheme(&prism.theme.light);
    vSettle(&w);
    const mc2 = vDropDown(h);
    try testing.expect(mc2 != null);
    try testing.expect(GetWindowTheme(mc2) != null);
    try testing.expectEqual(GetSysColor(@intCast(w32.COLOR_WINDOW)), get(h, w32.MCSC_MONTHBK));
    try vShotHwnd(mc2, "n3-drop-light");
    vCloseDropDown(h);
    try vShot(&w, "n3-light");
}

test "N3 (real Windows): a UI Automation client reads the native date and time pickers from Windows itself, and no prism provider covers them" {
    var dp = try prism.DatePicker.init(2025, 6, 15);
    var tp = prism.TimePicker.init(9, 30);
    var kids = [_]*prism.Control{ &dp.control, &tp.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify picker uia", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.sync();
    vPump(50);
    try testing.expect(vOwnerDraw(&w) == null);
    const ui = try UiaClient.open();
    defer ui.close();
    // Measured on Windows 11 (26300): each is a Pane (not ControlType Edit or Calendar) holding the OS's own parts: the date picker its "none" check box and
    // the drop-down Button, the time picker a Spinner with the MoreButton / LessButton. The OS gives none a Name of its own (`setAccessibleName` does, below). Prism's own provider would have
    // answered an Edit.
    var types: [2][8]i32 = @splat(@splat(0));
    var counts: [2]usize = .{ 0, 0 };
    for ([_]prism.WidgetKind{ .datepicker, .timepicker }, 0..) |k, ki| {
        var el: ?*com.IUIAutomationElement = null;
        try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, vWidget(&w, k), &el));
        defer com.release(el.?);
        var seen: [32]UiaNode = undefined;
        var n: usize = 0;
        ui.walk(el.?, 0, &seen, &n);
        try testing.expectEqual(@as(i32, 50033), seen[0].ctype);
        counts[ki] = @min(n, 8);
        for (seen[0..counts[ki]], 0..) |nd, i| types[ki][i] = nd.ctype;
    }
    try testing.expectEqualSlices(i32, &.{ 50033, 50000 }, types[0][0..counts[0]]); // Pane, Button (a CheckBox first where it allows none)
    try testing.expectEqualSlices(i32, &.{ 50033, 50016, 50000, 50000 }, types[1][0..counts[1]]); // Pane, Spinner, More, Less
}

test "N3 (real Windows): a native picker or calendar carries the control's name through Windows' own UI Automation provider, and loses it when the name is cleared" {
    var dp = try prism.DatePicker.init(2025, 6, 15);
    var tp = prism.TimePicker.init(9, 30);
    var cal = try prism.Calendar.init(2025, 6);
    dp.control.name = "Birthday";
    tp.control.name = "Alarm &time";
    tp.control.mnemonics = true;
    cal.control.name = "Due date";
    var kids = [_]*prism.Control{ &dp.control, &tp.control, &cal.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify picker names", 500, 600);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.sync();
    vPump(50);
    try testing.expect(vOwnerDraw(&w) == null);
    const ui = try UiaClient.open();
    defer ui.close();
    const nameOf = struct {
        fn get(u: UiaClient, h: HWND, buf: *[64]u8) ![]const u8 {
            var el: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, u.au.vtbl.ElementFromHandle(u.au, h, &el));
            defer com.release(el.?);
            const nd = UiaClient.describe(el.?, 0);
            @memcpy(buf[0..nd.name_len], nd.nameStr());
            return buf[0..nd.name_len];
        }
    }.get;
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Birthday", try nameOf(ui, vWidget(&w, .datepicker), &buf));
    try testing.expectEqualStrings("Alarm time", try nameOf(ui, vWidget(&w, .timepicker), &buf)); // the access-key marker is not part of the name
    try testing.expectEqualStrings("Due date", try nameOf(ui, vWidget(&w, .calendar), &buf)); // where Windows alone said "Calendar Control"
    // A renamed control follows on its next push; a cleared name gives the OS's own back.
    dp.control.name = "Anniversary";
    dp.control.invalidate(.visual);
    cal.control.name = "";
    cal.control.invalidate(.visual);
    w.sync();
    try testing.expectEqualStrings("Anniversary", try nameOf(ui, vWidget(&w, .datepicker), &buf));
    try testing.expectEqualStrings("Calendar Control", try nameOf(ui, vWidget(&w, .calendar), &buf));
}

/// The colour most pixels of an island's paint are, and how many pixels carry `want`.
fn vDominant(px: []const u32) struct { color: u32, count: usize } {
    var best: u32 = 0;
    var best_n: usize = 0;
    for (px, 0..) |p, i| {
        if (i > 4096) break; // a sample of the first rows is enough to find the field
        var n: usize = 0;
        for (px[0..@min(px.len, 4096)]) |q| {
            if (q & 0xFFFFFF == p & 0xFFFFFF) n += 1;
        }
        if (n > best_n) {
            best_n = n;
            best = p & 0xFFFFFF;
        }
    }
    return .{ .color = best, .count = best_n };
}

fn vCountColor(px: []const u32, want: u32) usize {
    var n: usize = 0;
    for (px) |p| {
        if (p & 0xFFFFFF == want) n += 1;
    }
    return n;
}

fn vBrushColor(brush: HBRUSH) u32 { // the RGB of a solid brush, `0x00RRGGBB`
    var lb: extern struct { style: u32, color: u32, hatch: usize } = undefined;
    _ = GetObjectW(brush, @sizeOf(@TypeOf(lb)), &lb);
    return win32_theme.rgbFromColorref(lb.color);
}

fn vThemedIsland(w: *Window, text: *prism.TextBlock, card: *prism.Card) !WidgetEntry {
    _ = text;
    try w.present(&card.control);
    return vOwnerDraw(w) orelse error.NoIsland;
}

test "W1: an island under a set theme paints that theme's bg and fg (both ways); the window background and brush follow" {
    test_host_colors = null;
    var text = prism.TextBlock.init("Island ink on the theme field");
    var card = prism.Card.init("themed", &text.control);
    var w = try Window.open("verify island theme", 480, 320);
    defer {
        w.close();
        w.deinit();
    }
    w.setTheme(&prism.theme.default); // green on black
    const isl = try vThemedIsland(&w, &text, &card);
    var pw: i32 = 0;
    var ph: i32 = 0;
    const dark = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(dark);
    try testing.expectEqual(@as(u32, 0x000000), vDominant(dark).color); // the theme's bg: black
    try testing.expect(vCountColor(dark, 0x00AA00) > 0); // its fg: green ink (text, border)
    try testing.expectEqual(@as(u32, 0x000000), vBrushColor(w.backgroundBrush()));
    // The other way: a light theme on the same island, the same window.
    w.setTheme(&prism.theme.light); // black on white
    const light = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(light);
    try testing.expectEqual(@as(u32, 0xAAAAAA), vDominant(light).color); // palette white
    try testing.expect(vCountColor(light, 0x000000) > 0); // black ink
    try testing.expectEqual(@as(u32, 0xAAAAAA), vBrushColor(w.backgroundBrush()));
}

test "W1: with no theme an island's pixels are the system colours (a fake table: light, dark apps mode, high contrast) and change after systemColorsChanged" {
    defer test_host_colors = null;
    var host = prism.theme.classic_system_colors;
    host.bg = 0x336699;
    host.fg = 0xFFEEDD;
    test_host_colors = host;
    var text = prism.TextBlock.init("Island ink on the system field");
    var card = prism.Card.init("system", &text.control);
    var w = try Window.open("verify island system", 480, 320);
    defer {
        w.close();
        w.deinit();
    }
    const isl = try vThemedIsland(&w, &text, &card);
    var pw: i32 = 0;
    var ph: i32 = 0;
    const light = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(light);
    try testing.expectEqual(@as(u32, 0x336699), vDominant(light).color);
    try testing.expect(vCountColor(light, 0xFFEEDD) > 0);
    try testing.expectEqual(@as(u32, 0x336699), vBrushColor(w.backgroundBrush()));
    const rect_before = isl.control.rect;
    const font_before = w.measure_ctx.font;

    // Dark apps mode: the fixed dark set, reported through the same call; nothing is measured again.
    test_host_colors = win32_theme.dark_system_colors;
    w.systemColorsChanged();
    const dark = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(dark);
    try testing.expectEqual(win32_theme.dark_system_colors.bg, vDominant(dark).color);
    try testing.expect(vCountColor(dark, win32_theme.dark_system_colors.fg) > 0);
    try testing.expectEqual(win32_theme.dark_system_colors.bg, vBrushColor(w.backgroundBrush()));
    try testing.expectEqual(rect_before, isl.control.rect); // colours only: no measure / arrange pass
    try testing.expect(font_before == w.measure_ctx.font);

    // High contrast: the OS palette, flagged.
    var hc = prism.theme.classic_system_colors;
    hc.bg = 0x000000;
    hc.fg = 0x00FF00;
    hc.high_contrast = true;
    hc.scheme = .dark;
    test_host_colors = hc;
    w.systemColorsChanged();
    const high = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(high);
    try testing.expectEqual(@as(u32, 0x000000), vDominant(high).color);
    try testing.expect(vCountColor(high, 0x00FF00) > 0);
}

test "W1: a set theme does not react to a system colour change, except that high contrast wins over it" {
    defer test_host_colors = null;
    var host = prism.theme.classic_system_colors;
    test_host_colors = host;
    var text = prism.TextBlock.init("Island ink on a set theme");
    var card = prism.Card.init("set", &text.control);
    var w = try Window.open("verify set theme", 480, 320);
    defer {
        w.close();
        w.deinit();
    }
    w.setTheme(&prism.theme.default);
    const isl = try vThemedIsland(&w, &text, &card);
    var pw: i32 = 0;
    var ph: i32 = 0;
    const before = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(before);
    host.bg = 0x445566; // the user changed the desktop
    host.fg = 0xCCBBAA;
    host.accent = 0x778899;
    test_host_colors = host;
    w.systemColorsChanged();
    const after = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(after);
    try testing.expectEqualSlices(u32, before, after); // byte-identical: the theme holds no host colour
    // High contrast is the user's accessibility setting: it wins over the author's theme.
    host.high_contrast = true;
    host.bg = 0x000000;
    host.fg = 0xFFFF00;
    test_host_colors = host;
    w.systemColorsChanged();
    const hc = try vPrintClient(testing.allocator, isl.hwnd, isl.control, &pw, &ph);
    defer testing.allocator.free(hc);
    try testing.expectEqual(@as(u32, 0x000000), vDominant(hc).color);
    try testing.expect(vCountColor(hc, 0xFFFF00) > 0);
    try testing.expectEqual(@as(usize, 0), vCountColor(hc, 0x00AA00)); // none of the theme's green
}

test "W1 darkmode (real Windows): available() matches the build and the ordinals; every ordinal resolves; the app-mode calls return without fault" {
    const build = dm.buildNumber();
    var all_present = true;
    for ([_]u16{ dm.ord.refresh_policy, dm.ord.should_apps_use_dark, dm.ord.allow_dark_for_window, dm.ord.set_preferred_app_mode, dm.ord.flush_menu_themes }) |o| {
        const present = dm.ordinalPresent(o);
        std.debug.print("  uxtheme ordinal {d}: {s}\n", .{ o, if (present) "resolved" else "MISSING" });
        if (!present) all_present = false;
    }
    const gate = dm.gateOpen(build, dm.killSwitchSet());
    std.debug.print("  build {d}, gate {}, ordinals {}, available() {}\n", .{ build, gate, all_present, dm.available() });
    try testing.expectEqual(gate and all_present, dm.available());
    if (!dm.available()) return;
    // The two calls the app makes around a window: neither faults, in either order.
    dm.setPreferredAppMode(.allow_dark);
    dm.setPreferredAppMode(.default);
    dm.flushMenuThemes();
    dm.refreshPolicy();
    // The OS's setting: ordinal 132 against the registry, in each mode, as measured.
    const reg = dm.appsUseDarkRegistry() and !dm.highContrast();
    for ([_]dm.AppMode{ .default, .allow_dark, .force_dark, .force_light }) |m| {
        dm.setPreferredAppMode(m);
        dm.refreshPolicy();
        std.debug.print("  mode {s}: shouldAppsUseDark() {} (registry {})\n", .{ @tagName(m), dm.shouldAppsUseDark(), reg });
    }
    dm.setPreferredAppMode(.allow_dark);
    dm.refreshPolicy();
    try testing.expectEqual(reg, dm.shouldAppsUseDark());
    dm.setPreferredAppMode(.default);
}

test "W1 darkmode (real Windows): a dark theme sets the title-bar flag, a light one clears it; the system theme follows the OS apps mode" {
    defer test_host_colors = null;
    test_host_colors = null;
    var w = try Window.open("verify dark title", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    if (!dm.available()) return error.SkipZigTest;
    std.debug.print("  system theme: scheme {s}, registry dark {}, title bar reads {?}\n", .{ @tagName(w.sys.scheme), dm.appsUseDarkRegistry(), dm.readTitleBar(w.hwnd) });
    // No theme: the OS's own scheme.
    try testing.expectEqual(dm.appsUseDarkRegistry() and !dm.highContrast(), w.sys.scheme == .dark);
    try testing.expectEqual(@as(?bool, w.sys.scheme == .dark and !w.sys.high_contrast), dm.readTitleBar(w.hwnd));
    // A dark theme on a light OS or a dark one: dark. A light theme: light.
    w.setTheme(&prism.theme.default);
    try testing.expectEqual(@as(?bool, true), dm.readTitleBar(w.hwnd));
    w.setTheme(&prism.theme.light);
    try testing.expectEqual(@as(?bool, false), dm.readTitleBar(w.hwnd));
    var forced = prism.theme.light;
    forced.native_hints.scheme = .dark; // the author's override wins over the colours
    w.setTheme(&forced);
    try testing.expectEqual(@as(?bool, true), dm.readTitleBar(w.hwnd));
    // Back to the system theme: the OS's again.
    w.setTheme(&prism.theme.system);
    try testing.expectEqual(@as(?bool, w.sys.scheme == .dark), dm.readTitleBar(w.hwnd));
}

/// The colour at the centre of a native child's own paint, `0x00RRGGBB`, taken after the OS has repainted it.
fn vFaceOf(h: HWND) !u32 {
    vRepaint(h);
    vPump(150);
    var cw: i32 = 0;
    const px = try vCaptureClient(testing.allocator, h, &cw);
    defer testing.allocator.free(px);
    const ch: i32 = @intCast(px.len / @as(usize, @intCast(cw)));
    return px[@intCast(@divTrunc(ch, 6) * cw + @divTrunc(cw, 2))] & 0xFFFFFF; // an upper-middle point: face, not the label
}

fn vLuma(rgb: u32) u32 {
    return (299 * ((rgb >> 16) & 0xFF) + 587 * ((rgb >> 8) & 0xFF) + 114 * (rgb & 0xFF)) / 1000;
}

test "W1 darkmode (real Windows): a dark theme gives a native push button the dark visual style, a light theme the light one, both on a live window and on a control realized after" {
    defer test_host_colors = null;
    test_host_colors = null;
    if (!dm.available()) return error.SkipZigTest;
    var btn = prism.Button.init("Run", &.{});
    var w = try Window.open("verify dark button", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    w.setTheme(&prism.theme.default); // dark BEFORE the control exists: `record` applies the class
    try w.present(&btn.control);
    const h = vWidget(&w, .button);
    const dark_face = try vFaceOf(h);
    std.debug.print("  button face, dark theme: 0x{x:0>6} (luma {d})\n", .{ dark_face, vLuma(dark_face) });
    w.setTheme(&prism.theme.light); // the walk resets it on a live control
    const light_face = try vFaceOf(h);
    std.debug.print("  button face, light theme: 0x{x:0>6} (luma {d})\n", .{ light_face, vLuma(light_face) });
    try testing.expect(vLuma(dark_face) < 90);
    try testing.expect(vLuma(light_face) > 200);
    w.setTheme(&prism.theme.default); // and back: a live control goes dark
    try testing.expect(vLuma(try vFaceOf(h)) < 90);
}

test "W1: a window opened with a theme is dark from its first capture: the title-bar flag, the background brush and the first paint" {
    defer test_host_colors = null;
    test_host_colors = null;
    var w = try Window.openThemed("verify first paint", 400, 300, &prism.theme.default); // black on green: dark
    defer {
        w.close();
        w.deinit();
    }
    if (dm.titleBarAttr(dm.buildNumber()) != null) try testing.expectEqual(@as(?bool, true), dm.readTitleBar(w.hwnd));
    try testing.expectEqual(@as(u32, 0x000000), vBrushColor(w.backgroundBrush()));
    vPump(100);
    var cw: i32 = 0;
    const px = try vCaptureClient(testing.allocator, w.hwnd, &cw);
    defer testing.allocator.free(px);
    try testing.expectEqual(@as(u32, 0x000000), px[0] & 0xFFFFFF); // the very first capture: the theme's black, not the class brush's face
    try testing.expectEqual(@as(u32, 0x000000), px[px.len - 1] & 0xFFFFFF);
}

test "StatusBar: the bar draws with the font the layout measured with, and a .fit part holds its text without clipping it (01M8QEP4K item 10)" {
    const panes = [_][]const u8{ "Ready", "Ln 1234, Col 56 in the file", "UTF-8" };
    const sizes = [_]prism.StatusBar.PaneWidth{ .fit, .fit, .{ .units = 8 } };
    var sb = prism.StatusBar.initSized(&panes, &sizes);
    var w = try Window.open("verify statusbar", 700, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&sb.control);
    const bar = vWidget(&w, .statusbar);
    try testing.expect(bar != null);
    // The font the bar really has is the one measure_ctx measured with.
    try testing.expect(@as(?*anyopaque, @ptrFromInt(@as(usize, @bitCast(SendMessageW(bar, w32.WM_GETFONT, 0, 0))))) == @as(?*anyopaque, w.measure_ctx.font));
    try testing.expectEqual(@as(LRESULT, 3), SendMessageW(bar, w32.SB_GETPARTS, 0, 0));
    const hdc = GetDC(bar);
    defer _ = ReleaseDC(bar, hdc);
    const font = w.measure_ctx.font;
    const prev = SelectObject(hdc, font);
    defer _ = SelectObject(hdc, prev);
    for (0..2) |i| { // the two .fit parts
        var r: RECT = undefined;
        try testing.expect(SendMessageW(bar, w32.SB_GETRECT, i, @bitCast(@intFromPtr(&r))) != 0);
        var wide: [64]u16 = undefined;
        const n = try std.unicode.utf8ToUtf16Le(&wide, panes[i]);
        var ext: SIZE = undefined;
        _ = GetTextExtentPoint32W(hdc, &wide, @intCast(n), &ext);
        // A part is wider than its text by its chrome: never narrower.
        try testing.expect(r.right - r.left > ext.cx);
        // The OS drew all of the text: the ink spans about the measured extent (a clipped part would be short of it by the clip).
        // The capture can run before the bar's first paint has landed: give it a few forced paints, never a fixed sleep.
        var ink_opt: ?@TypeOf((try vInkSpan(bar, .{ .left = 0, .top = 0, .right = 0, .bottom = 0 })).?) = null;
        var attempt: u32 = 0;
        while (attempt < 10 and ink_opt == null) : (attempt += 1) {
            ink_opt = try vInkSpan(bar, .{ .left = r.left + 3, .top = r.top + @divFloor(r.bottom - r.top, 4), .right = r.right - 3, .bottom = r.bottom - @divFloor(r.bottom - r.top, 4) });
            if (ink_opt == null) {
                verifyForcePaint(w.hwnd);
                vPump(60);
            }
        }
        const ink = ink_opt orelse return error.NoInk;
        const ink_w = ink.max_x - ink.min_x + 1;
        try testing.expect(@abs(ink_w - ext.cx) <= 6);
        // and it stops short of the part's far edge: the part is not exactly the text, nor smaller.
        try testing.expect(ink.max_x < r.right - 3);
    }
}

test "StatusBar: every part's text reads back as the model's, a truncated part carries its full text as the tip, and the bar is on screen (01M9RQX5F)" {
    const long = "last pane: a message far too long to fit in what is left of this narrow bar, so it must truncate";
    const panes = [_][]const u8{ "Ready", "Ln 1, Col 2", long };
    const sizes = [_]prism.StatusBar.PaneWidth{ .{ .units = 10 }, .fit, .{ .units = 0 } };
    var sb = prism.StatusBar.initSized(&panes, &sizes);
    // Taller than any work area (reference px, scaled by the window's DPI on open): only the fit in `open` keeps the bottom-docked bar on screen.
    var w = try Window.open("verify statusbar text", 400, 8000);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&sb.control);
    const bar = vWidget(&w, .statusbar);
    try testing.expect(bar != null);
    try testing.expectEqual(@as(LRESULT, 3), SendMessageW(bar, w32.SB_GETPARTS, 0, 0));
    for (panes, 0..) |want, i| {
        var wide: [256]u16 = undefined;
        const len: usize = @as(usize, @bitCast(SendMessageW(bar, w32.SB_GETTEXTLENGTHW, i, 0))) & 0xFFFF;
        try testing.expectEqual(want.len, len);
        _ = SendMessageW(bar, w32.SB_GETTEXTW, i, @bitCast(@intFromPtr(&wide)));
        var got: [256]u8 = undefined;
        const n = try std.unicode.utf16LeToUtf8(&got, wide[0..len]);
        try testing.expectEqualStrings(want, got[0..n]);
    }
    // Only the truncated last part has a tip, and it is the full text (a human hover confirms it is SHOWN).
    var tip: [256]u16 = undefined;
    _ = SendMessageW(bar, w32.SB_GETTIPTEXTW, (@as(usize, 256) << 16) | 2, @bitCast(@intFromPtr(&tip)));
    var tip8: [256]u8 = undefined;
    const tn = try std.unicode.utf16LeToUtf8(&tip8, tip[0 .. std.mem.indexOfScalar(u16, &tip, 0) orelse tip.len]);
    try testing.expectEqualStrings(long, tip8[0..tn]);
    // The whole window, and so the bar docked at its bottom, lies inside its monitor's work area.
    var wr: RECT = undefined;
    _ = GetWindowRect(w.hwnd, &wr);
    var mi = MONITORINFO{ .rcMonitor = undefined, .rcWork = undefined, .dwFlags = 0 };
    try testing.expect(GetMonitorInfoW(MonitorFromWindow(w.hwnd, 2), &mi) != 0);
    try testing.expect(scaleRefPx(8000, w.dpi) > mi.rcWork.bottom - mi.rcWork.top); // the premise: unfitted, the window would overrun the work area
    try testing.expect(wr.left >= mi.rcWork.left and wr.top >= mi.rcWork.top and wr.right <= mi.rcWork.right and wr.bottom <= mi.rcWork.bottom);
}

// -- 13: native controls inside a ScrollViewer reach the model through the host's forwarding --

var v_btn_clicks: u32 = 0;
fn vBtnClicked(_: *prism.Control, _: ?*anyopaque) void {
    v_btn_clicks += 1;
}

const VScrollObs = struct {
    var orig: isize = 0;
    var drawitems: u32 = 0;
    var customdraws: u32 = 0;
    fn proc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
        if (msg == w32.WM_DRAWITEM) drawitems += 1;
        if (msg == w32.WM_NOTIFY) {
            const hdr: *const NMHDR = @ptrFromInt(@as(usize, @bitCast(lp)));
            if (hdr.code == w32.NM_CUSTOMDRAW) customdraws += 1;
        }
        return CallWindowProcW(orig, hwnd, msg, wp, lp);
    }
};

test "controls in a ScrollViewer: a tree, a list view, a slider, a spinner and a themed button all reach the model through the scroll host's forwarding (01M8QEP4K item 13)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var leaves = [_]prism.TreeNode{.{ .label = "c1" }};
    var roots = [_]prism.TreeNode{ .{ .label = "A", .children = &leaves }, .{ .label = "B" }, .{ .label = "C" } };
    var tree = try prism.TreeView.init(arena.allocator(), &roots);
    defer tree.deinit();
    var table = try prism.TableView.init(arena.allocator(), &v_tbl_cols, &v_tbl_rows); // 40 rows: taller than the viewport, so the host scrolls
    var slider = try prism.Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 2 });
    var nud = try prism.NumericUpDown.init(.{ .min = 0, .max = 100, .step = 5, .value = 10 });
    var btn = prism.Button.init("Press", &.{.{ .verb = .invoke, .handler = vBtnClicked }});
    var kids = [_]*prism.Control{ &tree.control, &table.control, &slider.control, &nud.control, &btn.control };
    var stack = prism.StackPanel.init(&kids);
    var sv = prism.ScrollViewer.init(arena.allocator(), &stack.control);
    var w = try Window.open("verify scroll controls", 500, 500);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&sv.control);
    VScrollObs.drawitems = 0;
    VScrollObs.customdraws = 0;
    VScrollObs.orig = SetWindowLongPtrW(w.hwnd, w32.GWLP_WNDPROC, @bitCast(@intFromPtr(&VScrollObs.proc)));
    defer _ = SetWindowLongPtrW(w.hwnd, w32.GWLP_WNDPROC, VScrollObs.orig);

    const tv = vWidget(&w, .tree);
    const lv = verifyListOf(&w);
    const tb = vWidget(&w, .slider);
    const ud = vWidget(&w, .numericupdown);
    const bt = vWidget(&w, .button);
    try testing.expect(tv != null and lv != null and tb != null and bt != null);
    const host = GetParent(tv);
    try testing.expect(host != w.hwnd); // really under the scroll host
    try testing.expect(GetParent(lv) == host and GetParent(tb) == host and GetParent(bt) == host);

    // Tree: a native selection reaches the cursor.
    const second = nextTreeItem(tv, w32.TVGN_NEXT, nextTreeItem(tv, w32.TVGN_ROOT, null));
    try testing.expect(second != null);
    _ = SendMessageW(tv, w32.TVM_SELECTITEM, w32.TVGN_CARET, @bitCast(@intFromPtr(second)));
    try testing.expectEqual(@as(usize, 1), tree.cursor);

    // ListView: a native row selection reaches the row cursor.
    var st = LVITEMW{ .stateMask = w32.LVIS_SELECTED | w32.LVIS_FOCUSED, .state = w32.LVIS_SELECTED | w32.LVIS_FOCUSED };
    _ = SendMessageW(lv, w32.LVM_SETITEMSTATE, 2, @bitCast(@intFromPtr(&st)));
    try testing.expectEqual(@as(usize, 2), table.row_cursor.index());

    // Slider: the trackbar's WM_HSCROLL goes to the host and is handed up.
    const before_v = slider.currentValue();
    _ = SendMessageW(tb, w32.WM_KEYDOWN, w32.VK_RIGHT, 1);
    try testing.expect(slider.currentValue() > before_v);

    // Button: its click reaches the invoke handler.
    v_btn_clicks = 0;
    _ = SendMessageW(bt, w32.WM_LBUTTONDOWN, 1, verifyLParam(3, 3));
    _ = SendMessageW(bt, w32.WM_LBUTTONUP, 0, verifyLParam(3, 3));
    try testing.expectEqual(@as(u32, 1), v_btn_clicks);

    // NumericUpDown: Up in the buddy EDIT steps the spinner (UDS_ARROWKEYS); its UDN_DELTAPOS goes through the host.
    try testing.expect(ud != null);
    const before_n = nud.currentValue();
    _ = SendMessageW(ud, w32.WM_KEYDOWN, w32.VK_UP, 1);
    try testing.expect(nud.currentValue() > before_n);

    // The themed paint rides the same forwarding: a forced paint reaches the top level as WM_DRAWITEM (the owner-draw button) and
    // as NM_CUSTOMDRAW (the themed tree, list view and its header).
    verifyForcePaint(w.hwnd);
    try testing.expect(VScrollObs.drawitems > 0);
    try testing.expect(VScrollObs.customdraws > 0);

    // The host's own scrollbars still scroll it: a sent WM_VSCROLL moves the offset and the children with it.
    const y_before = vWindowLeftTop(tb).y;
    _ = SendMessageW(host, w32.WM_VSCROLL, w32.SB_LINEDOWN, 0);
    try testing.expectEqual(w.measure_ctx.line_h, sv.scroll_y); // a line of text, not one pixel (01M970B8V item 4)
    try testing.expect(vWindowLeftTop(tb).y < y_before);
}

// -- today's changes: panel gaps at the window's DPI, ListView full-row select, the OS clipboard --

/// The window font's own metrics, read independently of the layout code: the unit a panel's abstract spacing is scaled by.
fn vFontUnit(h: HWND) struct { w: i32, h: i32 } {
    const dc = GetDC(h);
    defer _ = ReleaseDC(h, dc);
    const font = createMessageFont(dpiForWindow(h)); // the window's font, made again independently of the layout code
    defer if (font) |f| {
        _ = DeleteObject(f);
    };
    const prev = SelectObject(dc, font);
    defer _ = SelectObject(dc, prev);
    var tm: TEXTMETRICW = undefined;
    _ = GetTextMetricsW(dc, &tm);
    return .{ .w = tm.tmAveCharWidth, .h = tm.tmHeight };
}

fn vLabels(w: *Window, out: []HWND) usize {
    var n: usize = 0;
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.kind == .label and n < out.len) {
            out[n] = e.hwnd;
            n += 1;
        }
    }
    return n;
}

test "panel spacing: a StackPanel gap and a Canvas position are the abstract units scaled by the window's own font, not raw pixels (01M8X8EN3 review)" {
    var w = try Window.open("verify panel gaps", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    const unit = vFontUnit(w.hwnd);
    try testing.expect(unit.w > 0 and unit.h > 0);
    {
        var a = prism.TextBlock.init("first");
        var b = prism.TextBlock.init("second");
        var kids = [_]*prism.Control{ &a.control, &b.control };
        var stack = prism.StackPanel.init(&kids);
        stack.spacing = 2;
        try w.present(&stack.control);
        var ls: [2]HWND = undefined;
        try testing.expectEqual(@as(usize, 2), vLabels(&w, &ls));
        var r0: RECT = undefined;
        var r1: RECT = undefined;
        _ = GetWindowRect(ls[0], &r0);
        _ = GetWindowRect(ls[1], &r1);
        try testing.expectEqual(2 * unit.h, r1.top - r0.bottom); // 2 units of line height, at this window's DPI
    }
    {
        var a = prism.TextBlock.init("placed");
        var kids = [_]*prism.Control{&a.control};
        var canvas = prism.Canvas.init(&kids);
        canvas.positions = &.{.{ .x = 3, .y = 2 }};
        try w.present(&canvas.control);
        var ls: [1]HWND = undefined;
        try testing.expectEqual(@as(usize, 1), vLabels(&w, &ls));
        var rl: RECT = undefined;
        _ = GetWindowRect(ls[0], &rl);
        var origin = POINT{ .x = 0, .y = 0 };
        _ = ClientToScreen(w.hwnd, &origin);
        try testing.expectEqual(3 * unit.w, rl.left - origin.x);
        try testing.expectEqual(2 * unit.h, rl.top - origin.y);
    }
}

test "ListView full-row select: the realized TableView's ListView carries LVS_EX_FULLROWSELECT and a hit in column 2 names the row (01M8X8EN4)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tv = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    var w = try Window.open("verify full row", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tv.control);
    const lv = verifyListOf(&w);
    try testing.expect(lv != null);
    const ex: usize = @bitCast(SendMessageW(lv, w32.LVM_GETEXTENDEDLISTVIEWSTYLE, 0, 0));
    try testing.expect(ex & w32.LVS_EX_FULLROWSELECT != 0);
    try testing.expect(ex & w32.LVS_EX_DOUBLEBUFFER != 0);
    // A point inside row 1's SECOND column: without full-row select the plain hit test answers "nowhere".
    var sub = RECT{ .left = 0, .top = 1, .right = 0, .bottom = 0 };
    try testing.expect(SendMessageW(lv, w32.LVM_GETSUBITEMRECT, 1, @bitCast(@intFromPtr(&sub))) != 0);
    var hit = ctxreq.HitTestInfo{ .x = sub.left + 2, .y = sub.top + 2 };
    _ = SendMessageW(lv, w32.LVM_HITTEST, 0, @bitCast(@intFromPtr(&hit)));
    try testing.expectEqual(@as(i32, 1), hit.item);
}

extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "user32" fn EnumClipboardFormats(UINT) callconv(.winapi) UINT;
extern "user32" fn GetClipboardData(UINT) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalSize(?*anyopaque) callconv(.winapi) usize;

/// One clipboard format's bytes, copied out of the OS.
const VClipFormat = struct { fmt: UINT, bytes: []u8 };

/// Formats the OS makes from another one: not copied, and not restored (the restore of the source brings them back).
fn vSynthesized(fmt: UINT, have: []const UINT) bool {
    const has = struct {
        fn f(list: []const UINT, x: UINT) bool {
            for (list) |v| if (v == x) return true;
            return false;
        }
    }.f;
    return switch (fmt) {
        2 => has(have, 8) or has(have, 17), // CF_BITMAP from a DIB
        9 => has(have, 8) or has(have, 17), // CF_PALETTE
        8 => has(have, 17), // CF_DIB from DIBV5
        17 => false,
        else => false,
    };
}

/// Save every HGLOBAL clipboard format. Null when the clipboard holds one that cannot be saved and restored faithfully (a bitmap handle
/// with no DIB, a metafile, an owner-display format): the caller skips rather than wipe the user's clipboard.
fn vSaveClipboard(alloc: std.mem.Allocator, owner: HWND) !?[]VClipFormat {
    var tries: u32 = 0;
    while (OpenClipboard(owner) == 0) : (tries += 1) {
        if (tries > 50) return if (GetLastError() == 5) error.ClipboardDenied else error.ClipboardBusy;
        Sleep(20);
    }
    defer _ = CloseClipboard();
    var fmts: [64]UINT = undefined;
    var n: usize = 0;
    var f: UINT = EnumClipboardFormats(0);
    while (f != 0 and n < fmts.len) : (f = EnumClipboardFormats(f)) {
        fmts[n] = f;
        n += 1;
    }
    var out = std.ArrayList(VClipFormat).empty;
    errdefer {
        for (out.items) |it| alloc.free(it.bytes);
        out.deinit(alloc);
    }
    for (fmts[0..n]) |fmt| {
        if (vSynthesized(fmt, fmts[0..n])) continue;
        // A GDI-handle or owner-display format is not an HGLOBAL: it cannot be copied out and set back.
        if (fmt == 2 or fmt == 3 or fmt == 9 or fmt == 14 or (fmt >= 0x80 and fmt <= 0x8E) or (fmt >= 0x300 and fmt < 0x400)) {
            for (out.items) |it| alloc.free(it.bytes);
            out.deinit(alloc);
            return null;
        }
        const h = GetClipboardData(fmt) orelse {
            for (out.items) |it| alloc.free(it.bytes);
            out.deinit(alloc);
            return null;
        };
        const size = GlobalSize(h);
        const mem = GlobalLock(h) orelse {
            for (out.items) |it| alloc.free(it.bytes);
            out.deinit(alloc);
            return null;
        };
        defer _ = GlobalUnlock(h);
        const copy = try alloc.alloc(u8, size);
        errdefer alloc.free(copy); // not yet in `out`, so the list's errdefer above would miss it if the append fails
        @memcpy(copy, @as([*]const u8, @ptrCast(mem))[0..size]);
        try out.append(alloc, .{ .fmt = fmt, .bytes = copy });
    }
    return try out.toOwnedSlice(alloc);
}

fn vRestoreClipboard(alloc: std.mem.Allocator, owner: HWND, saved: []VClipFormat) void {
    defer {
        for (saved) |it| alloc.free(it.bytes);
        alloc.free(saved);
    }
    var tries: u32 = 0;
    while (OpenClipboard(owner) == 0) : (tries += 1) {
        if (tries > 50) return;
        Sleep(20);
    }
    defer _ = CloseClipboard();
    _ = EmptyClipboard();
    for (saved) |it| {
        const h = GlobalAlloc(w32.GMEM_MOVEABLE, @max(it.bytes.len, 1)) orelse continue;
        if (GlobalLock(h)) |mem| {
            @memcpy(@as([*]u8, @ptrCast(mem))[0..it.bytes.len], it.bytes);
            _ = GlobalUnlock(h);
        }
        if (SetClipboardData(it.fmt, h) == null) _ = GlobalFree(h);
    }
}

/// CF_UNICODETEXT as UTF-8, or null when the clipboard has none.
fn vClipboardText(alloc: std.mem.Allocator, owner: HWND) !?[]u8 {
    var tries: u32 = 0;
    while (OpenClipboard(owner) == 0) : (tries += 1) {
        if (tries > 50) return error.ClipboardBusy;
        Sleep(20);
    }
    defer _ = CloseClipboard();
    const h = GetClipboardData(w32.CF_UNICODETEXT) orelse return null;
    const mem = GlobalLock(h) orelse return null;
    defer _ = GlobalUnlock(h);
    const wide: [*:0]const u16 = @ptrCast(@alignCast(mem));
    return try std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(wide));
}

test "clipboard: prism.clipboard.setText puts CF_UNICODETEXT on the OS clipboard with CRLF line ends, and the user's clipboard is restored after (01M8X8EN5)" {
    const alloc = testing.allocator;
    var w = try Window.open("verify clipboard", 300, 200);
    defer {
        w.close();
        w.deinit();
    }
    // Save what the user had; a clipboard we cannot restore faithfully is left alone.
    const saved = (vSaveClipboard(alloc, w.hwnd) catch |err| switch (err) {
        // The desktop denies this process the clipboard (a locked or disconnected session, another program holding it open): nothing
        // here can be observed, and nothing may be written to a clipboard we could not read first.
        error.ClipboardDenied => {
            std.debug.print("clipboard test skipped: OpenClipboard is denied to this process (ERROR_ACCESS_DENIED)\n", .{});
            return error.SkipZigTest;
        },
        else => return err,
    }) orelse {
        std.debug.print("clipboard test skipped: the clipboard holds a format that cannot be saved and restored\n", .{});
        return error.SkipZigTest;
    };
    defer vRestoreClipboard(alloc, w.hwnd, saved);

    prism.clipboard.install(.{ .ctx = &w, .set = clipboardSet });
    defer prism.clipboard.uninstall(&w);
    const sent = "first line\nsecond \u{e9}\u{4e16}\r\nthird\n";
    try testing.expectEqual(prism.clipboard.Result.ok, prism.clipboard.setText(sent));
    const got = (try vClipboardText(alloc, w.hwnd)) orelse return error.NoClipboardText;
    defer alloc.free(got);
    // A bare LF became CRLF, an existing CRLF stayed one CRLF, and the non-ASCII text survived.
    try testing.expectEqualStrings("first line\r\nsecond \u{e9}\u{4e16}\r\nthird\r\n", got);
    // Invalid UTF-8 is refused and the text already there is untouched.
    try testing.expectEqual(prism.clipboard.Result.failed, prism.clipboard.setText("bad \xff text"));
    const again = (try vClipboardText(alloc, w.hwnd)) orelse return error.NoClipboardText;
    defer alloc.free(again);
    try testing.expectEqualStrings(got, again);
}

// ── overlay shells, menus, light dismiss (01M970B8HX): in-process checks, messages sent from the test thread ──

extern "user32" fn IsMenu(HMENU) callconv(.winapi) BOOL;
extern "user32" fn GetMenu(HWND) callconv(.winapi) HMENU;

var v_fly_clicks: u32 = 0;
fn vFlyClicked(_: *prism.Control, _: ?*anyopaque) void {
    v_fly_clicks += 1;
}

/// A Popup holding one Button, on the heap so a test can free it the way a host does when it closes the popup.
const VFlyout = struct {
    btn: prism.Button,
    pop: prism.Popup,

    fn create(label: []const u8) !*VFlyout {
        const f = try testing.allocator.create(VFlyout);
        f.btn = prism.Button.init(label, &.{.{ .verb = .invoke, .handler = vFlyClicked }});
        f.pop = prism.Popup.init(&f.btn.control);
        return f;
    }
    fn destroy(f: *VFlyout) void {
        testing.allocator.destroy(f);
    }
};

/// The id its shell sees for `c`'s realized entry: widget index + 1, or null when it has no entry.
fn vCtlId(w: *Window, c: *const prism.Control) ?u16 {
    for (w.widgets[0..w.n_widgets], 0..) |e, i| if (e.control == c) return @intCast(i + 1);
    return null;
}

fn vEntryHwnd(w: *Window, c: *const prism.Control) HWND {
    for (w.widgets[0..w.n_widgets]) |e| if (e.control == c) return e.hwnd;
    return null;
}

test "popup shells: a closed Popup releases its widgets, so a freed Popup is never read by the next sync, and a flyout Button reaches the model (01M970B8HX items 1 and 5)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify shell release", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const main_n = w.n_widgets;
    const a = try VFlyout.create("A");
    _ = try layer.push(&a.pop.control, .{ .x = 10, .y = 10, .w = 140, .h = 60 }, null);
    w.sync();
    vPump(50);
    try testing.expectEqual(main_n + 1, w.n_widgets);
    const shell = w.shellHwndFor(&a.pop.control);
    try testing.expect(GetParent(vEntryHwnd(&w, &a.btn.control)) == shell);

    // Item 5: a Button inside a flyout reaches the model through the shell's WM_COMMAND (it used to answer only LBN_DBLCLK).
    v_fly_clicks = 0;
    _ = SendMessageW(shell, w32.WM_COMMAND, vCtlId(&w, &a.btn.control).?, @bitCast(@intFromPtr(vEntryHwnd(&w, &a.btn.control))));
    try testing.expectEqual(@as(u32, 1), v_fly_clicks);

    // Close it and free the host's controls: the shell keeps its HWND but none of the entries, so the next sync reads no freed control.
    try testing.expect(layer.remove(&a.pop.control));
    w.sync();
    try testing.expectEqual(main_n, w.n_widgets);
    try testing.expect(w.shellHwndFor(&a.pop.control) != null);
    try testing.expect(IsWindowVisible(shell) == 0);
    a.destroy();
    w.sync();
    vPump(20);

    // A reopen realizes afresh.
    const c = try VFlyout.create("C");
    defer c.destroy();
    _ = try layer.push(&c.pop.control, .{ .x = 10, .y = 10, .w = 140, .h = 60 }, null);
    w.sync();
    try testing.expectEqual(main_n + 1, w.n_widgets);
    _ = layer.remove(&c.pop.control);
    w.sync();
    try testing.expectEqual(main_n, w.n_widgets);
}

test "popup shells: closing the lower of two open shells re-realizes the upper at the freed slot, ids matching (01M970B8HX item 1)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify shell reflow", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const main_n = w.n_widgets;
    // Labels hold no focus target, so both shells are non-activating and stay open together.
    var la = prism.TextBlock.init("alpha");
    var lb = prism.TextBlock.init("beta");
    var pa = prism.Popup.init(&la.control);
    var pb = prism.Popup.init(&lb.control);
    _ = try layer.push(&pa.control, .{ .x = 10, .y = 10, .w = 140, .h = 40 }, null);
    _ = try layer.push(&pb.control, .{ .x = 200, .y = 10, .w = 140, .h = 40 }, null);
    w.sync();
    try testing.expectEqual(main_n + 2, w.n_widgets);
    try testing.expect(w.widgets[main_n + 1].control == &lb.control);
    try testing.expect(layer.remove(&pa.control));
    w.sync();
    try testing.expectEqual(main_n + 1, w.n_widgets);
    try testing.expect(w.widgets[main_n].control == &lb.control);
    try testing.expect(GetParent(w.widgets[main_n].hwnd) == w.shellHwndFor(&pb.control));
    try testing.expect(IsWindowVisible(w.widgets[main_n].hwnd) != 0);
    try testing.expectEqual(@as(usize, 1), w.n_surfaces);
}

test "reconcile: an activating shell shown while another is open closes the other through the model, and its surface is ended (01M970B8HX item 6)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify reconcile rerun", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const a = try VFlyout.create("A");
    defer a.destroy();
    const b = try VFlyout.create("B");
    defer b.destroy();
    _ = try layer.push(&a.pop.control, .{ .x = 10, .y = 10, .w = 140, .h = 60 }, null);
    w.sync();
    _ = try layer.push(&b.pop.control, .{ .x = 200, .y = 10, .w = 140, .h = 60 }, null);
    w.sync(); // showing B's shell activates it, and A's WA_INACTIVE arrives inside this reconcile
    vPump(50);
    w.sync();
    // Whatever the OS did with activation, the layer and the surfaces agree: a closed entry holds no visible shell.
    for ([_]*prism.Popup{ &a.pop, &b.pop }) |p| {
        const open = layer.contains(&p.control);
        try testing.expectEqual(open, w.surfaceIdx(&p.control) != null);
        try testing.expectEqual(open, IsWindowVisible(w.shellHwndFor(&p.control)) != 0);
    }
    try testing.expectEqual(layer.count, w.n_surfaces);
}

test "popup shells: a flyout List's double-click reaches the model and leaves the popup open (01M970B8HX item 5)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify shell list", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try prism.List.init(arena.allocator(), &v_candidates);
    var pop = prism.Popup.init(&list.control);
    _ = try layer.push(&pop.control, .{ .x = 10, .y = 10, .w = 160, .h = 120 }, null);
    w.sync();
    const lb = vEntryHwnd(&w, &list.control);
    try testing.expect(lb != null);
    const shell = w.shellHwndFor(&pop.control);
    _ = SendMessageW(shell, w32.WM_COMMAND, (@as(usize, w32.LBN_DBLCLK) << 16) | vCtlId(&w, &list.control).?, @bitCast(@intFromPtr(lb)));
    try testing.expect(layer.contains(&pop.control)); // a double-click is the List's, not a close of the flyout
}

test "popup shells: a reused shell is re-measured and re-arranged at its new size, and a completion LISTBOX is resized (01M970B8HX item 2)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify shell relayout", 600, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const f = try VFlyout.create("Go");
    defer f.destroy();
    _ = try layer.push(&f.pop.control, .{ .x = 10, .y = 10, .w = 140, .h = 60 }, null);
    w.sync();
    const btn = vEntryHwnd(&w, &f.btn.control);
    var r0: RECT = undefined;
    _ = GetWindowRect(btn, &r0);
    layer.entries[0].rect.w = 300;
    layer.entries[0].rect.h = 120;
    layer.gen +%= 1;
    w.sync();
    var r1: RECT = undefined;
    _ = GetWindowRect(btn, &r1);
    try testing.expect(r1.right - r1.left > r0.right - r0.left);
    try testing.expect(r1.bottom - r1.top > r0.bottom - r0.top);
    try testing.expectEqual(@as(i32, 160), (r1.right - r1.left) - (r0.right - r0.left)); // the shell's width grew by 160: so did its child

    var cp = prism.CompletionPopup.init(&v_candidates);
    cp.show();
    _ = try layer.push(&cp.control, .{ .x = 300, .y = 200, .w = 80, .h = 60 }, null);
    w.sync();
    const cshell = w.shellHwndFor(&cp.control);
    const lb = w.popup_shells[w.popupShellEntryIdx(&cp.control).?].data.listbox_hwnd;
    try testing.expect(lb != null);
    var lr0: RECT = undefined;
    _ = GetClientRect(lb, &lr0);
    layer.entries[layer.count - 1].rect.w = 200;
    layer.entries[layer.count - 1].rect.h = 90;
    layer.gen +%= 1;
    w.sync();
    const cc = Window.shellClientSize(cshell);
    var lr: RECT = undefined;
    _ = GetClientRect(lb, &lr);
    try testing.expectEqual(@as(i32, @intCast(cc.w)), lr.right); // the list fills the new client width
    try testing.expect(lr.bottom > lr0.bottom and lr.bottom <= @as(i32, @intCast(cc.h))); // and grew to the rows that fit
}

test "OS menu: a menu whose build fails closes through the model and leaves no invisible surface (01M970B8HX item 3)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify os menu fail", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    var items: [MAX_CM_ITEMS + 2]prism.ContextMenuItem = undefined;
    for (&items) |*it| it.* = .{ .menu_item = .{ .label = "row" } };
    var cm = prism.ContextMenu.init(&items); // more rows than the flat command-id space holds: the build fails (MenuFull)
    _ = try layer.push(&cm.control, .{ .x = 10, .y = 10, .w = 80, .h = 100 }, null);
    w.sync(); // posts the open
    vPump(200);
    try testing.expectEqual(@as(usize, 0), layer.count); // the entry left the layer
    try testing.expectEqual(@as(usize, 0), w.n_surfaces); // and no surface outlives it, holding the keyboard
    try testing.expect(w.pending_os_menu == null);
}

test "light dismiss: a press on a native child, an island or a scroll host's child closes a non-activating surface (01M970B8HX item 4)" {
    var label = prism.TextBlock.init("main");
    var card = prism.Card.init("island", &label.control);
    var tb = prism.TextBlock.init("under a host");
    var sv = prism.ScrollViewer.init(testing.allocator, &tb.control);
    var kids = [_]*prism.Control{ &card.control, &sv.control };
    var stack = prism.StackPanel.init(&kids);
    var layer = prism.OverlayLayer{};
    var tip = prism.Tooltip.init("tip");
    var w = try Window.open("verify light dismiss", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.setOverlay(&layer);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    const host = vWidget(&w, .scrollviewer);
    try testing.expect(host != null);

    // A press on the island's own window.
    _ = try layer.push(&tip.control, .{ .x = 50, .y = 50, .w = 60, .h = 20 }, null);
    w.sync();
    try testing.expectEqual(@as(usize, 1), layer.count);
    _ = SendMessageW(isl.hwnd, w32.WM_LBUTTONDOWN, 1, verifyLParam(3, 3));
    try testing.expectEqual(@as(usize, 0), layer.count);

    // A press on a native child of the top level: the OS reports it to the parent as WM_PARENTNOTIFY.
    _ = try layer.push(&tip.control, .{ .x = 50, .y = 50, .w = 60, .h = 20 }, null);
    w.sync();
    _ = SendMessageW(w.hwnd, w32.WM_PARENTNOTIFY, w32.WM_LBUTTONDOWN, 0);
    try testing.expectEqual(@as(usize, 0), layer.count);

    // The same notice from a child of a scroll host reaches the top level through the host, which is a pass-through container.
    _ = try layer.push(&tip.control, .{ .x = 50, .y = 50, .w = 60, .h = 20 }, null);
    w.sync();
    _ = SendMessageW(host, w32.WM_PARENTNOTIFY, w32.WM_LBUTTONDOWN, 0);
    try testing.expectEqual(@as(usize, 0), layer.count);

    // Anything but a primary press is not a dismiss.
    _ = try layer.push(&tip.control, .{ .x = 50, .y = 50, .w = 60, .h = 20 }, null);
    w.sync();
    _ = SendMessageW(w.hwnd, w32.WM_PARENTNOTIFY, w32.WM_RBUTTONDOWN, 0);
    try testing.expectEqual(@as(usize, 1), layer.count);
}

test "tooltip: a tip over 511 UTF-16 units shows in full (01M970B8HX item 8)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify long tip", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const long: [700]u8 = @splat('x');
    var tip = prism.Tooltip.init(&long);
    _ = try layer.push(&tip.control, .{ .x = 20, .y = 20, .w = 100, .h = 20 }, null);
    try w.showTooltipSurface(layer.entries[0]); // an error here is the tip never showing, retried every generation
    try testing.expect(w.tooltip_shown);
    var buf: [1100]u16 = undefined;
    var ti = win32_tooltip.trackToolInfo(w.hwnd, Window.TOOLTIP_TOOL_ID, @ptrCast(&buf));
    buf[0] = 0;
    _ = SendMessageW(w.tooltip_hwnd, w32.TTM_GETTEXTW, 0, @bitCast(@intFromPtr(&ti)));
    var n: usize = 0;
    while (n < buf.len and buf[n] != 0) n += 1;
    try testing.expect(n >= 700);
}

test "tooltip: the control is created TTS_NOPREFIX, so an '&' is text, not a mnemonic (01M970B8HX item 9)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify tip prefix", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    var amps8 = prism.Tooltip.init("&&&&&&&&");
    var amps16 = prism.Tooltip.init("&&&&&&&&&&&&&&&&");
    const e8 = prism.OverlayEntry{ .control = &amps8.control, .rect = .{ .x = 20, .y = 20, .w = 100, .h = 20 }, .anchor = null };
    const e16 = prism.OverlayEntry{ .control = &amps16.control, .rect = .{ .x = 20, .y = 20, .w = 100, .h = 20 }, .anchor = null };
    try w.showTooltipSurface(e8);
    const bubble8 = vBubbleWidth(&w);
    try w.showTooltipSurface(e16);
    const bubble16 = vBubbleWidth(&w);
    // Prefix processing would fold 16 ampersands to 8 and the two bubbles would match.
    try testing.expect(bubble16 > bubble8);
    try testing.expect((w.tooltip_hwnd != null) and (vStyleOf(w.tooltip_hwnd) & w32.TTS_NOPREFIX != 0));
}

fn vBubbleWidth(w: *Window) i32 {
    var empty = [_]u16{0};
    var ti = win32_tooltip.trackToolInfo(w.hwnd, Window.TOOLTIP_TOOL_ID, @ptrCast(&empty));
    const r = SendMessageW(w.tooltip_hwnd, w32.TTM_GETBUBBLESIZE, 0, @bitCast(@intFromPtr(&ti)));
    return @intCast(r & 0xFFFF);
}

fn vMenuNoop(_: ?*anyopaque) void {}

test "setMenu: a rebuild destroys the old bar, a failed one keeps the old bar and its tables and leaks nothing (01M970B8HX item 10)" {
    var w = try Window.open("verify setmenu", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    const leaves = [_]menu_mod.MenuItem{ .{ .label = "&Open", .action = vMenuNoop }, .{ .label = "&Save", .action = vMenuNoop } };
    const bar1 = [_]menu_mod.MenuItem{.{ .label = "&File", .children = &leaves }};
    try w.setMenu(&bar1);
    const first = w.hmenu;
    try testing.expect(first != null and GetMenu(w.hwnd) == first);
    try testing.expectEqual(@as(usize, 2), w.n_menu_cmds);

    // A rebuild: the new bar attaches and the old one is destroyed, not leaked.
    const bar2 = [_]menu_mod.MenuItem{.{ .label = "&Edit", .children = leaves[0..1] }};
    try w.setMenu(&bar2);
    const second = w.hmenu;
    try testing.expect(second != first and GetMenu(w.hwnd) == second);
    try testing.expect(IsMenu(first) == 0);
    try testing.expectEqual(@as(usize, 1), w.n_menu_cmds);

    // A build that fails (more leaves than the command table holds): the previous bar and tables are still the live ones.
    var many: [MAX_MENU_COMMANDS + 1]menu_mod.MenuItem = undefined;
    for (&many) |*m| m.* = .{ .label = "x", .action = vMenuNoop };
    const bar3 = [_]menu_mod.MenuItem{.{ .label = "&Big", .children = &many }};
    try testing.expectError(error.MenuFull, w.setMenu(&bar3));
    try testing.expect(w.hmenu == second and GetMenu(w.hwnd) == second and IsMenu(second) != 0);
    try testing.expectEqual(@as(usize, 1), w.n_menu_cmds);
}

test "light dismiss: a press on an island inside a non-activating flyout reaches its Button and does not release the shell under it (01M970B8HX fix)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify flyout island press", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const f = try VFlyout.create("Go");
    defer f.destroy();
    var card = prism.Card.init("c", &f.btn.control);
    var pop = prism.Popup.init(&card.control); // Popup(Card(Button)): the Card is an island, so the shell is non-activating
    _ = try layer.push(&pop.control, .{ .x = 10, .y = 10, .w = 240, .h = 200 }, null); // room for the Button under the Card's border and title
    w.sync();
    var isl: ?WidgetEntry = null;
    for (w.widgets[0..w.n_widgets]) |e| if (e.owner_draw and e.control == &card.control) {
        isl = e;
    };
    try testing.expect(isl != null);
    v_fly_clicks = 0;
    // The press lands on the Button's own cell, not the Card's border: a click lost to the border would leave the popup open too.
    const at = vIslandPointFor(&w, isl.?, &f.btn.control) orelse return error.ButtonNotReachable;
    _ = SendMessageW(isl.?.hwnd, w32.WM_MOUSEMOVE, 0, verifyLParam(at.x, at.y));
    _ = SendMessageW(isl.?.hwnd, w32.WM_LBUTTONDOWN, 1, verifyLParam(at.x, at.y));
    _ = SendMessageW(isl.?.hwnd, w32.WM_LBUTTONUP, 0, verifyLParam(at.x, at.y));
    try testing.expectEqual(@as(u32, 1), v_fly_clicks); // the Button fired
    try testing.expect(layer.contains(&pop.control)); // the press was inside the surface: no light dismiss
    try testing.expect(w.n_widgets > 1);
}

var v_shell_keys: u32 = 0;
var v_shell_last: ?prism.Keystroke = null;
fn vShellKey(_: *prism.Control, ks: prism.Keystroke) bool {
    v_shell_keys += 1;
    v_shell_last = ks;
    return true;
}

test "activating shell: Home reaches the entry's on_keystroke and the owner-draw island child is left invalid for repaint (01M970B9D; the shell InvalidateRect already covers a child)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify shell key repaint", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke, .handler = vFlyClicked }}); // a native focus target: the shell activates
    var inner = prism.TextBlock.init("island body");
    var card = prism.Card.init("c", &inner.control); // an island child of the shell
    var kids = [_]*prism.Control{ &btn.control, &card.control };
    var stack = prism.StackPanel.init(&kids);
    var pop = prism.Popup.init(&stack.control);
    pop.control.on_keystroke = vShellKey;
    _ = try layer.push(&pop.control, .{ .x = 10, .y = 10, .w = 240, .h = 200 }, null);
    w.sync();
    const isl = vEntryHwnd(&w, &card.control);
    try testing.expect(isl != null);
    const shell = w.shellHwndFor(&pop.control);
    try testing.expect(shell != null);
    try testing.expect(userData(PopupShellData, shell).?.activating);
    _ = ValidateRect(shell, null);
    _ = ValidateRect(isl, null);
    try testing.expectEqual(@as(BOOL, 0), GetUpdateRect(isl, null, 0));
    v_shell_keys = 0;
    _ = SendMessageW(shell, w32.WM_KEYDOWN, w32.VK_HOME, 1);
    try testing.expectEqual(@as(u32, 1), v_shell_keys);
    try testing.expect(v_shell_last != null and v_shell_last.? == .chord and v_shell_last.?.chord.key == .home); // Home reaches a shell
    try testing.expect(GetUpdateRect(isl, null, 0) != 0); // the island child repaints, not only the shell
}

var pn_top_count: u32 = 0;
fn pnTopProc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    if (msg == w32.WM_PARENTNOTIFY) pn_top_count += 1;
    return DefWindowProcW(hwnd, msg, wp, lp);
}
/// A pass-through container as `scrollHostProc` is: it hands a parent notice to its own parent and never calls DefWindowProc for it.
fn pnForwardProc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
    if (notify_fwd.forwardsToParent(msg, lp)) return SendMessageW(GetParent(hwnd), msg, wp, lp);
    return DefWindowProcW(hwnd, msg, wp, lp);
}

test "WM_PARENTNOTIFY: the OS tells a child's parent only, so a forwarding host delivers it to the top level once (01M970B8V, review F3 does not reproduce)" {
    // Measured on Windows: a notice from a grandchild reaches the top level exactly once through a forwarding container, and not at
    // all through one that swallows it. So the host's forward is what gets a descendant's press to the light dismiss, and
    // it does not double up with a delivery of the OS's own.
    const top_cls = std.unicode.utf8ToUtf16LeStringLiteral("PrismPNTop");
    const mid_cls = std.unicode.utf8ToUtf16LeStringLiteral("PrismPNForward");
    _ = RegisterClassExW(&WNDCLASSEXW{ .cbSize = @sizeOf(WNDCLASSEXW), .lpfnWndProc = pnTopProc, .hInstance = GetModuleHandleW(null), .lpszClassName = top_cls });
    _ = RegisterClassExW(&WNDCLASSEXW{ .cbSize = @sizeOf(WNDCLASSEXW), .lpfnWndProc = pnForwardProc, .hInstance = GetModuleHandleW(null), .lpszClassName = mid_cls });
    const top = CreateWindowExW(0, top_cls, null, w32.WS_POPUP, 0, 0, 200, 200, null, null, GetModuleHandleW(null), null);
    defer _ = DestroyWindow(top);
    const mid = CreateWindowExW(0, mid_cls, null, w32.WS_CHILD | w32.WS_VISIBLE, 0, 0, 100, 100, top, null, GetModuleHandleW(null), null);
    pn_top_count = 0;
    _ = CreateWindowExW(0, cls_static, null, w32.WS_CHILD | w32.WS_VISIBLE, 0, 0, 10, 10, mid, null, GetModuleHandleW(null), null);
    try testing.expectEqual(@as(u32, 1), pn_top_count);
}

/// An island pixel inside `target`'s cell, found by asking the island itself which control each cell lands on (so the click does not
/// depend on how a layout pass left the descendant's rect), or null when no cell of the island reaches it.
fn vIslandPointFor(w: *Window, isl: WidgetEntry, target: *const prism.Control) ?struct { x: i32, y: i32 } {
    const font = odFontFor(w.dpi);
    const Scan = struct {
        control: *prism.Control,
        target: *const prism.Control,
        grid: coords.IslandGrid,
        found: ?struct { x: i32, y: i32 } = null,
        fn run(self: *@This()) void {
            var y: u16 = 0;
            while (y < self.grid.h) : (y += 1) {
                var x: u16 = 0;
                while (x < self.grid.w) : (x += 1) {
                    if ((prism.hitTest(self.control, x, y) orelse self.control) == self.target) {
                        self.found = .{ .x = x, .y = y };
                        return;
                    }
                }
            }
        }
    };
    var scan = Scan{ .control = isl.control, .target = target, .grid = coords.islandGrid(islandClientSize(isl.hwnd), font) };
    coords.inIslandScope(isl.control, font, &scan, Scan.run);
    const cell = scan.found orelse return null;
    return .{ .x = cell.x * font.cellW() + 1, .y = cell.y * font.cellH() + 1 };
}

// ── 01M970B8V: realize errors, table-full, entry ownership, NumericUpDown text, toolbar caps, rebar pairing, DPI ─────────────────────

fn vChildCount(parent: HWND) usize {
    var n: usize = 0;
    var h = GetWindow(parent, w32.GW_CHILD);
    while (h != null) : (h = GetWindow(h, w32.GW_HWNDNEXT)) n += 1;
    return n;
}

test "realize: a full widget table refuses before any window is created, and a ToolBar needs a slot per button (01M970B8V item 2)" {
    var label = prism.TextBlock.init("x");
    var w = try Window.open("verify table full", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&label.control);
    const base = w.n_widgets;
    const kids = vChildCount(w.hwnd);
    defer w.n_widgets = base; // the fakery below ends before `deinit` walks the table
    w.n_widgets = w.widgets.len;
    var extra = prism.TextBlock.init("y");
    try testing.expectError(error.WidgetTableFull, w.realize(w.hwnd, &extra.control));
    try testing.expectEqual(kids, vChildCount(w.hwnd)); // refused BEFORE CreateWindowExW: no window made and then lost
    // A ToolBar of two buttons needs three slots; two free is not enough, and nothing of it exists.
    var b1 = prism.Button.init("One", &.{});
    var b2 = prism.Button.init("Two", &.{});
    var tb_kids = [_]*prism.Control{ &b1.control, &b2.control };
    var tb = prism.ToolBar.init(&tb_kids);
    w.n_widgets = w.widgets.len - 2;
    try testing.expectError(error.WidgetTableFull, w.realize(w.hwnd, &tb.control));
    try testing.expectEqual(kids, vChildCount(w.hwnd));
    w.n_widgets = w.widgets.len - 3;
    try w.realize(w.hwnd, &tb.control);
    try testing.expectEqual(w.widgets.len, w.n_widgets);
    try testing.expectEqual(kids + 1, vChildCount(w.hwnd));
}

test "realize: invalid UTF-8 in a control's text is an empty caption, not an error that abandons the walk (01M970B8V item 1)" {
    var a = prism.TextBlock.init("a\xff");
    var b = prism.TextBlock.init("after");
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify bad text", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    try testing.expect(vEntryHwnd(&w, &a.control) != null);
    try testing.expect(vEntryHwnd(&w, &b.control) != null); // the walk went on past the bad label
}

test "realize: an allocation failure under a tab page or a scroll host reaches present instead of vanishing (01M970B8V item 1)" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    var inner = prism.TextBlock.init("in a host");
    var sv = prism.ScrollViewer.init(testing.allocator, &inner.control);
    var w = try Window.open("verify realize oom", 400, 300);
    w.heap = failing.allocator();
    defer {
        w.close();
        w.deinit();
    }
    // Directly: the scroll host's own record cannot be allocated, so no host window outlives the failed realize.
    try testing.expectError(error.OutOfMemory, w.present(&sv.control));
    try testing.expectEqual(@as(usize, 0), vChildCount(w.hwnd));
    // Under a tab page: the page's realize used to swallow it (`catch {}`) and present succeeded with half a page.
    failing.fail_index = failing.alloc_index;
    var pages = [_]prism.TabPage{.{ .title = "One", .content = &sv.control }};
    var tc = prism.TabControl.init(&pages);
    try testing.expectError(error.OutOfMemory, w.present(&tc.control));
}

test "present: a second present tears the first realization down instead of stacking a second child set on it (01M970B8V item 1)" {
    var inner = prism.TextBlock.init("scrolled");
    var sv = prism.ScrollViewer.init(testing.allocator, &inner.control);
    var label = prism.TextBlock.init("top");
    var kids = [_]*prism.Control{ &label.control, &sv.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify re-present", 400, 300);
    w.heap = testing.allocator;
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const n1 = w.n_widgets;
    const kids1 = vChildCount(w.hwnd);
    const first_label = vEntryHwnd(&w, &label.control);
    try w.present(&stack.control);
    try testing.expectEqual(n1, w.n_widgets);
    try testing.expectEqual(kids1, vChildCount(w.hwnd)); // not doubled
    try testing.expect(IsWindow(first_label) == 0); // the old windows are gone, not shadowed
    try testing.expect(vCtlId(&w, &label.control) != null);
}

test "entries: a nested ScrollViewer's heap is freed by a rebuild and by deinit alike, and its host window with it (01M970B8V item 3)" {
    var leaf = prism.TextBlock.init("nested");
    var inner = prism.ScrollViewer.init(testing.allocator, &leaf.control);
    var kids = [_]*prism.Control{&inner.control};
    var stack = prism.StackPanel.init(&kids);
    var outer = prism.ScrollViewer.init(testing.allocator, &stack.control);
    var w = try Window.open("verify nested hosts", 400, 300);
    w.heap = testing.allocator; // the leak checker reports any record a teardown path did not free
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&outer.control);
    var hosts: usize = 0;
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.sh_data != null) hosts += 1;
    }
    try testing.expectEqual(@as(usize, 2), hosts);
    w.teardownRealization(); // the rebuild path: destroyEntry on every entry
    try testing.expectEqual(@as(usize, 0), w.n_widgets);
    try testing.expectEqual(@as(usize, 0), vChildCount(w.hwnd));
    try w.present(&outer.control); // and the path `deinit` takes frees the same subset (checked by the leak detector at test end)
}

test "NumericUpDown: a number typed into the buddy EDIT reaches the model and survives the next sync; an arrow step lands in the EDIT (01M970B8V item 6)" {
    var nud = try prism.NumericUpDown.init(.{ .min = 0, .max = 100, .step = 5, .value = 10 });
    var w = try Window.open("verify nud typing", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&nud.control);
    const ed = vEntryHwnd(&w, &nud.control);
    try testing.expect(ed != null);
    var text: [16]u16 = undefined;
    _ = SetWindowTextW(ed, std.unicode.utf8ToUtf16LeStringLiteral("42")); // what typing "42" leaves: EN_CHANGE reaches the parent
    try testing.expectEqual(@as(f32, 42), nud.currentValue());
    w.sync();
    var n: usize = @intCast(GetWindowTextW(ed, &text, text.len));
    try testing.expectEqualSlices(u16, &.{ '4', '2' }, text[0..n]); // the sync did not overwrite what the user typed
    // Text that is not an in-range number is the user mid-typing: the model keeps its value.
    _ = SetWindowTextW(ed, std.unicode.utf8ToUtf16LeStringLiteral("4x"));
    _ = SetWindowTextW(ed, std.unicode.utf8ToUtf16LeStringLiteral("500"));
    try testing.expectEqual(@as(f32, 42), nud.currentValue());
    // An arrow key steps the MODEL by `step` (the OS's own +1 is vetoed) and the EDIT shows it.
    _ = SetWindowTextW(ed, std.unicode.utf8ToUtf16LeStringLiteral("42"));
    _ = SendMessageW(ed, w32.WM_KEYDOWN, w32.VK_UP, 1);
    try testing.expectEqual(@as(f32, 47), nud.currentValue());
    n = @intCast(GetWindowTextW(ed, &text, text.len));
    try testing.expectEqualSlices(u16, &.{ '4', '7' }, text[0..n]);
}

test "NumericUpDown with its set_value cap unheld: typing and an arrow step leave the model, and the EDIT shows the model's number (b9 K2)" {
    const ADMIN: prism.Cap = @fromBackingInt(@intCast(7));
    var nud = try prism.NumericUpDown.init(.{ .min = 0, .max = 100, .step = 5, .value = 10 });
    nud.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    var w = try Window.open("verify nud caps", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&nud.control);
    const ed = vEntryHwnd(&w, &nud.control);
    try testing.expect(ed != null);
    var text: [16]u16 = undefined;
    _ = SetWindowTextW(ed, std.unicode.utf8ToUtf16LeStringLiteral("42"));
    try testing.expectEqual(@as(f32, 10), nud.currentValue());
    var n: usize = @intCast(GetWindowTextW(ed, &text, text.len));
    try testing.expectEqualSlices(u16, &.{ '1', '0' }, text[0..n]); // the refused number is put back
    _ = SendMessageW(ed, w32.WM_KEYDOWN, w32.VK_UP, 1);
    try testing.expectEqual(@as(f32, 10), nud.currentValue());
    n = @intCast(GetWindowTextW(ed, &text, text.len));
    try testing.expectEqualSlices(u16, &.{ '1', '0' }, text[0..n]);
    const held = [_]prism.Cap{ADMIN};
    nud.invoke_caps = .{ .held = &held };
    _ = SendMessageW(ed, w32.WM_KEYDOWN, w32.VK_UP, 1);
    try testing.expectEqual(@as(f32, 15), nud.currentValue());
}

test "Slider with its set_value cap unheld: a native thumb move leaves the model and the thumb snaps back (b9 K2)" {
    const ADMIN: prism.Cap = @fromBackingInt(@intCast(7));
    var sl = try prism.Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 2 });
    sl.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    var w = try Window.open("verify slider caps", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&sl.control);
    const tb = vEntryHwnd(&w, &sl.control);
    try testing.expect(tb != null);
    const before = SendMessageW(tb, w32.TBM_GETPOS, 0, 0);
    _ = SendMessageW(tb, w32.TBM_SETPOS, 1, trackbarPos(0.9));
    w.onSliderScroll(tb);
    try testing.expectEqual(@as(f32, 2), sl.currentValue());
    try testing.expectEqual(before, SendMessageW(tb, w32.TBM_GETPOS, 0, 0));
    const held = [_]prism.Cap{ADMIN};
    sl.invoke_caps = .{ .held = &held };
    _ = SendMessageW(tb, w32.TBM_SETPOS, 1, trackbarPos(0.9));
    w.onSliderScroll(tb);
    try testing.expectApproxEqAbs(@as(f32, 9), sl.currentValue(), 0.1);
}

var v_tb_hits: u32 = 0;
fn vTbHit(_: *prism.Control, _: ?*anyopaque) void {
    v_tb_hits += 1;
}

test "toolbar: a click on a cap-gated button presents its own invoke_caps and fires; one without the cap does not (01M970B8V item 7)" {
    const ADMIN: prism.Cap = @fromBackingInt(@intCast(7));
    const held = [_]prism.Cap{ADMIN};
    var gated = prism.Button.init("Gated", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = vTbHit }});
    gated.invoke_caps = .{ .held = &held };
    var denied = prism.Button.init("Denied", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = vTbHit }});
    var kids = [_]*prism.Control{ &gated.control, &denied.control };
    var tb = prism.ToolBar.init(&kids);
    var w = try Window.open("verify toolbar caps", 500, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tb.control);
    v_tb_hits = 0;
    w.onCommand(vCtlId(&w, &gated.control).?, 0);
    try testing.expectEqual(@as(u32, 1), v_tb_hits);
    w.onCommand(vCtlId(&w, &denied.control).?, 0); // the cap is not held: still Denied, the gate is intact
    try testing.expectEqual(@as(u32, 1), v_tb_hits);
}

test "rebar: a band is captioned by its own child's index when an earlier child is not a toolbar (01M970B8V item 12)" {
    var lead = prism.TextBlock.init("Lead"); // realized in the rebar as a STATIC: no band, but the caption list has its slot
    var go = prism.Button.init("Go", &.{});
    var tb_kids = [_]*prism.Control{&go.control};
    var tb = prism.ToolBar.init(&tb_kids);
    var rb_kids = [_]*prism.Control{ &lead.control, &tb.control };
    var rb = prism.Rebar.init(&rb_kids);
    var w = try Window.open("verify rebar pairing", 500, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&rb.control);
    const rebar = vWidget(&w, .rebar);
    try testing.expect(rebar != null);
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(rebar, w32.RB_GETBANDCOUNT, 0, 0));
    var buf: [32]u16 = @splat(0);
    var info = REBARBANDINFOW{ .fMask = w32.RBIM_TEXT, .lpText = @ptrCast(&buf), .cch = buf.len };
    _ = SendMessageW(rebar, w32.RB_GETBANDINFO_W, 0, @bitCast(@intFromPtr(&info)));
    try testing.expectEqual(@as(u16, 0), buf[0]); // the ToolBar's own (empty) caption, not the TextBlock's "Lead"
}

test "reprimeForDpi: a DPI change bumps the layout generation and the next layout carries it (01M970B8V)" {
    var label = prism.TextBlock.init("x");
    var w = try Window.open("verify dpi generation", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&label.control);
    const before = w.measure_ctx.generation;
    try testing.expectEqual(before, layoutPx(&w.measure_ctx, &w.pixel_metrics).generation);
    w.dpi = if (w.dpi == 144) 96 else 144; // the window "moved" from another DPI: the real one now differs from the one on record
    w.reprimeForDpi();
    try testing.expect(w.measure_ctx.generation != before);
    try testing.expectEqual(w.measure_ctx.generation, layoutPx(&w.measure_ctx, &w.pixel_metrics).generation);
}

test "open: a failed open hands the thread its DPI awareness context back (01M970B8V item 10)" {
    resolveDpiApi();
    const set = pSetThreadDpiAwarenessContext orelse return error.SkipZigTest;
    const DPI_UNAWARE: DpiAwarenessContext = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
    const orig = set(DPI_UNAWARE);
    defer _ = set(orig);
    const unaware_handle = set(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); // returns the context it replaced: the unaware one
    _ = set(DPI_UNAWARE);
    try testing.expectError(error.InvalidUtf8, Window.open("bad\xfftitle", 300, 200));
    const now = set(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); // the thread's context right after the failed open
    try testing.expect(now == unaware_handle);
}

test "light dismiss: a press inside one non-activating shell closes the other non-activating surfaces, posted, and spares its own (01M970B8V, b6 W1)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify dismiss others", 600, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const f = try VFlyout.create("Go");
    defer f.destroy();
    var card = prism.Card.init("c", &f.btn.control);
    var pop = prism.Popup.init(&card.control); // an island: its shell is non-activating
    var tip = prism.Tooltip.init("tip"); // a non-activating surface that no activation message can close behind the test's back
    _ = try layer.push(&tip.control, .{ .x = 300, .y = 10, .w = 60, .h = 20 }, null);
    _ = try layer.push(&pop.control, .{ .x = 10, .y = 10, .w = 240, .h = 200 }, null);
    w.sync();
    var isl: ?WidgetEntry = null;
    for (w.widgets[0..w.n_widgets]) |e| if (e.owner_draw and e.control == &card.control) {
        isl = e;
    };
    try testing.expect(isl != null);
    try testing.expect(layer.contains(&tip.control) and layer.contains(&pop.control));
    _ = SendMessageW(isl.?.hwnd, w32.WM_LBUTTONDOWN, 1, verifyLParam(3, 3));
    try testing.expect(layer.contains(&tip.control)); // posted, not run under the island's own message
    var queued: MSG = undefined;
    try testing.expect(PeekMessageW(&queued, w.hwnd, WM_PRISM_DISMISS_OTHERS, WM_PRISM_DISMISS_OTHERS, 0) != 0);
    try testing.expect(@as(HWND, @ptrFromInt(queued.wParam)) == w.shellHwndFor(&pop.control)); // sparing the pressed shell
    vPump(50);
    try testing.expect(!layer.contains(&tip.control)); // the other surface closed
    try testing.expect(layer.contains(&pop.control)); // the shell that was pressed did not
}

fn vProbeArrange(c: *prism.Control, r: prism.Rect) void {
    c.rect = r;
}
fn vProbeRender(_: *const prism.Control, _: *prism.Surface) void {}
fn vProbeChildren(_: *const prism.Control) []const *prism.Control {
    return &.{};
}

var v_close_win: ?*Window = null;
var v_close_target: ?*prism.Control = null;
var v_close_fired = false;
fn vCloseMeasure(c: *prism.Control, avail: prism.Size, _: prism.LayoutContext) prism.Size {
    _ = c;
    if (!v_close_fired) {
        v_close_fired = true;
        v_close_win.?.closeEntryFromView(v_close_target.?); // a model close made from INSIDE the reconcile pass that is realizing this
    }
    return .{ .w = avail.w, .h = 1 };
}
const v_close_vtable = prism.Control.VTable{ .measure = vCloseMeasure, .arrange = vProbeArrange, .render = vProbeRender, .children = vProbeChildren };

test "reconcile: a close made from inside a pass ends its surface and loses nothing, whatever the foreground (01M970B8HX item 6, b5 F2)" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify reconcile inner close", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    var la = prism.TextBlock.init("alpha");
    var pa = prism.Popup.init(&la.control);
    var trigger = prism.Control{ .vtable = &v_close_vtable };
    var pb = prism.Popup.init(&trigger);
    _ = try layer.push(&pa.control, .{ .x = 10, .y = 10, .w = 140, .h = 40 }, null);
    w.sync();
    try testing.expect(w.surfaceIdx(&pa.control) != null);
    v_close_win = &w;
    v_close_target = &pa.control;
    v_close_fired = false;
    // Showing B's shell measures its content, which closes A from inside the pass: `layer.remove` plus a nested reconcile request.
    _ = try layer.push(&pb.control, .{ .x = 200, .y = 10, .w = 140, .h = 40 }, null);
    w.sync();
    try testing.expect(v_close_fired);
    try testing.expect(!layer.contains(&pa.control));
    try testing.expect(w.surfaceIdx(&pa.control) == null); // A's surface was ended by the re-run pass, not left behind
    try testing.expect(w.surfaceIdx(&pb.control) != null); // and B's was still opened
    // Whether the change the in-pass close made is still unseen here depends on the foreground: with this window active, B's shell taking
    // activation sends it WM_KILLFOCUS, whose `releasePointers` runs a nested `sync` that sees the change and (being mid-reconcile) just
    // asks for another pass. Both are correct. What must hold is that nothing is lost or left pending once the next sync has run.
    w.sync();
    try testing.expect(!layer.changedSince(&w.overlay_seen)); // settled: no unseen change survives a sync
    try testing.expect(w.surfaceIdx(&pa.control) == null);
    try testing.expect(w.surfaceIdx(&pb.control) != null);
    try testing.expectEqual(layer.count, w.n_surfaces);
}

fn vLimitWidget(_: *const prism.Control) prism.NativeWidget {
    return .{ .payload = .{ .textarea = .{ .text_room = 8 } } };
}
fn vLimitMeasure(_: *prism.Control, _: prism.Size, _: prism.LayoutContext) prism.Size {
    return .{ .w = 20, .h = 4 };
}
const v_limit_vtable = prism.Control.VTable{ .measure = vLimitMeasure, .arrange = vProbeArrange, .render = vProbeRender, .children = vProbeChildren, .native = .{ .widget = vLimitWidget } };

var v_kind_label: bool = false;
fn vKindWidget(_: *const prism.Control) prism.NativeWidget {
    return if (v_kind_label) .{ .payload = .{ .label = .{} } } else .{ .payload = .{ .textarea = .{ .text_room = 8 } } };
}
const v_kind_vtable = prism.Control.VTable{ .measure = vLimitMeasure, .arrange = vProbeArrange, .render = vProbeRender, .children = vProbeChildren, .native = .{ .widget = vKindWidget } };

test "sync: an entry whose descriptor changed kind since realize is skipped, not read through the wrong union arm (b15 L2)" {
    var c = prism.Control{ .vtable = &v_kind_vtable };
    var w = try Window.open("verify sync kind", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    v_kind_label = false;
    try w.present(&c);
    try testing.expect(vEntryHwnd(&w, &c) != null);
    v_kind_label = true; // the realized TEXTAREA entry now describes a label
    c.needs_render = true;
    w.sync(); // without the guard its textarea arm reads `payload.textarea` of a label: a panic
    try testing.expect(!c.needs_render); // skipped, and the flag cleared so it is not retried every tick
    v_kind_label = false;
}

test "textarea EDIT: read_only follows the model after present, and the descriptor's text_room limits what the user can type (01M972P6N follow-up, b8 T2/T3)" {
    var ta = prism.TextArea.init();
    var w = try Window.open("verify textarea state", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&ta.control);
    const ed = vEntryHwnd(&w, &ta.control);
    try testing.expect(ed != null);
    const ro = struct {
        fn on(h: HWND) bool {
            const st: DWORD = @truncate(@as(usize, @bitCast(GetWindowLongPtrW(h, w32.GWL_STYLE))));
            return st & w32.ES_READONLY != 0;
        }
    }.on;
    try testing.expect(!ro(ed));
    ta.read_only = true; // after present: a runtime toggle (`prism_textarea_set_read_only`)
    ta.control.needs_render = true;
    w.sync();
    try testing.expect(ro(ed));
    ta.read_only = false;
    ta.control.needs_render = true;
    w.sync();
    try testing.expect(!ro(ed));

    // T3: a descriptor that states a limit makes the EDIT refuse typing at it.
    var lim = prism.Control{ .vtable = &v_limit_vtable };
    var w2 = try Window.open("verify textarea limit", 400, 300);
    defer {
        w2.close();
        w2.deinit();
    }
    try w2.present(&lim);
    const e2 = vEntryHwnd(&w2, &lim);
    try testing.expect(e2 != null);
    // The room is bytes; the limit is units: the current length plus twice the room (a newline is two units for one byte).
    try testing.expectEqual(@as(isize, 16), SendMessageW(e2, w32.EM_GETLIMITTEXT, 0, 0));
}

test "textarea EDIT: a model text push keeps the first visible line and the selection; only an at-bottom follow_tail log re-pins (01M970S55)" {
    var ta = prism.TextArea.init();
    var w = try Window.open("verify textarea scroll keep", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    for (0..100) |i| n += (std.fmt.bufPrint(buf[n..], "line {d}\n", .{i}) catch unreachable).len;
    try ta.setText(buf[0 .. n - 1]);
    try w.present(&ta.control);
    const ed = vEntryHwnd(&w, &ta.control);
    try testing.expect(ed != null);
    const first = struct {
        fn at(h: HWND) isize {
            return SendMessageW(h, w32.EM_GETFIRSTVISIBLELINE, 0, 0);
        }
    }.at;
    try testing.expect(SendMessageW(ed, w32.EM_GETLINECOUNT, 0, 0) >= 100);
    _ = SendMessageW(ed, w32.EM_SETSEL, 0, 0);
    _ = SendMessageW(ed, w32.EM_LINESCROLL, 0, 30);
    try testing.expectEqual(@as(isize, 30), first(ed));

    // A plain re-push with changed text: the view stays on line 30 (SetWindowTextW alone leaves it at 0).
    buf[n] = '!';
    try ta.setText(buf[0 .. n + 1]);
    ta.control.needs_render = true;
    w.sync();
    try testing.expectEqual(@as(isize, 30), first(ed));

    // A shrunk text clamps to the last line instead of overshooting.
    try ta.setText("a\nb\nc");
    ta.control.needs_render = true;
    w.sync();
    try testing.expect(first(ed) <= 2);

    // A follow_tail log paged up stays put; at the bottom it re-pins.
    try ta.setText(buf[0 .. n - 1]);
    ta.control.needs_render = true;
    w.sync();
    _ = SendMessageW(ed, w32.EM_LINESCROLL, 0, 1000); // the reader is at the bottom
    ta.follow_tail = true;
    buf[n] = '.';
    try ta.setText(buf[0 .. n + 1]);
    ta.control.needs_render = true;
    w.sync();
    try testing.expect(first(ed) > 40); // re-pinned: the last line is in view (the EDIT shows ~45 rows)
    _ = SendMessageW(ed, w32.EM_LINESCROLL, 0, -50);
    const paged = first(ed);
    try testing.expect(paged < 50);
    buf[n] = '?';
    try ta.setText(buf[0 .. n + 1]);
    ta.control.needs_render = true;
    w.sync();
    try testing.expectEqual(paged, first(ed));
}

test "textarea EDIT: a TextArea realized already holding 3 lines shows 3 lines, and a sync does not re-push (01M9RNJN8)" {
    var ta = prism.TextArea.init();
    var w = try Window.open("verify textarea realize", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try ta.setText("one\ntwo\nthree");
    try w.present(&ta.control);
    const ed = vEntryHwnd(&w, &ta.control);
    try testing.expect(ed != null);
    try testing.expectEqual(@as(isize, 3), SendMessageW(ed, w32.EM_GETLINECOUNT, 0, 0));
    ta.control.needs_render = true;
    w.sync();
    try testing.expectEqual(@as(isize, 3), SendMessageW(ed, w32.EM_GETLINECOUNT, 0, 0));
}

test "textarea EDIT: a real TextArea takes typing up to its byte cap through newlines, and refuses a wide char at the cap with the caret kept (b9 W2)" {
    var ta = prism.TextAreaTyped(16).init();
    var w = try Window.open("verify textarea room", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&ta.control);
    const ed = vEntryHwnd(&w, &ta.control);
    try testing.expect(ed != null);
    // 16 bytes as "abc\n" x 4 is 20 EDIT units: the old `cap`-units limit refused the 16th unit.
    for (0..4) |_| {
        for ("abc\r") |ch| _ = SendMessageW(ed, w32.WM_CHAR, ch, 1);
    }
    try testing.expectEqual(@as(usize, 16), ta.ed.len);
    _ = SendMessageW(ed, w32.WM_CHAR, 'z', 1); // full: refused
    try testing.expectEqual(@as(usize, 16), ta.ed.len);
    try testing.expectEqual(@as(i32, 20), GetWindowTextLengthW(ed));

    // Non-ASCII: one unit, three bytes. At 2 bytes of room the EDIT would take it; the model cannot, so it is undone.
    var tb = prism.TextAreaTyped(16).init();
    var w2 = try Window.open("verify textarea wide", 400, 300);
    defer {
        w2.close();
        w2.deinit();
    }
    try w2.present(&tb.control);
    const e2 = vEntryHwnd(&w2, &tb.control);
    for ("aaaaaaaaaaaaaa") |ch| _ = SendMessageW(e2, w32.WM_CHAR, ch, 1); // 14 bytes
    try testing.expectEqual(@as(usize, 14), tb.ed.len);
    _ = SendMessageW(e2, w32.WM_CHAR, 0x20AC, 1); // the euro sign
    try testing.expectEqual(@as(usize, 14), tb.ed.len);
    try testing.expectEqual(@as(i32, 14), GetWindowTextLengthW(e2));
    const sel: usize = @bitCast(SendMessageW(e2, w32.EM_GETSEL, 0, 0));
    try testing.expectEqual(@as(usize, 14), sel & 0xFFFF); // the caret stayed at the end
}

// -- 01M9RQX5D: the children draw with the OS message font at the window's DPI, the font layout measured with --

/// `lfMessageFont`'s `lfHeight` at `dpi`, asked of the OS directly (not through `createMessageFont`).
fn vMessageFontHeight(dpi: u16) i32 {
    resolveDpiApi();
    var ncm = std.mem.zeroes(NONCLIENTMETRICSW);
    ncm.cbSize = @sizeOf(NONCLIENTMETRICSW);
    const ok = if (pSystemParametersInfoForDpi) |f|
        f(w32.SPI_GETNONCLIENTMETRICS, ncm.cbSize, &ncm, 0, dpi)
    else
        SystemParametersInfoW(w32.SPI_GETNONCLIENTMETRICS, ncm.cbSize, &ncm, 0);
    return if (ok != 0) ncm.lfMessageFont.lfHeight else 0;
}

fn vChildFontHeight(h: HWND) i32 {
    const f: HFONT = @ptrFromInt(@as(usize, @bitCast(SendMessageW(h, w32.WM_GETFONT, 0, 0))));
    var lf: LOGFONTW = undefined;
    if (f == null or GetObjectW(f, @sizeOf(LOGFONTW), &lf) == 0) return 0;
    return lf.lfHeight;
}

test "fonts: every native child draws with the system message font at the window's DPI, and a DPI re-prime re-sends it (01M9RQX5D)" {
    var ti = prism.TextInput.init();
    var cb = prism.Checkbox.init("a checkbox label", false);
    var tb = prism.TextBlock.init("Some label text 123");
    var btn = prism.Button.init("A Button", &.{});
    var kids = [_]*prism.Control{ &tb.control, &btn.control, &ti.control, &cb.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify font dpi", 500, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    try testing.expect(w.measure_ctx.owns_font);
    const want = vMessageFontHeight(w.dpi);
    try testing.expect(want != 0);
    // Layout measured with the font it draws with: the measured line is at least the font's em.
    try testing.expect(w.measure_ctx.line_h >= @abs(want));
    var n_children: usize = 0;
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.hwnd == null) continue;
        n_children += 1;
        try testing.expect(@abs(want - vChildFontHeight(e.hwnd)) <= 1);
        try testing.expect(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.WM_GETFONT, 0, 0))) == @intFromPtr(w.measure_ctx.font));
    }
    try testing.expect(n_children >= 4);
    // WM_DPICHANGED's path: a (pretended) changed DPI makes a new font, hands it to every child, frees the old one.
    w.dpi = 1;
    w.reprimeForDpi();
    try testing.expect(w.measure_ctx.owns_font);
    for (w.widgets[0..w.n_widgets]) |e| {
        if (e.hwnd == null) continue;
        try testing.expect(@abs(vMessageFontHeight(w.dpi) - vChildFontHeight(e.hwnd)) <= 1);
        try testing.expect(@as(usize, @bitCast(SendMessageW(e.hwnd, w32.WM_GETFONT, 0, 0))) == @intFromPtr(w.measure_ctx.font));
    }
    // A completion shell's LISTBOX is a shell child, not a `widgets` entry, and the shell survives (hidden) for reuse: it must
    // follow the window's font too, on a DPI re-prime and on a re-present, or it keeps a font the window already deleted.
    var layer = prism.OverlayLayer{};
    w.setOverlay(&layer);
    var cp = prism.CompletionPopup.init(&v_candidates);
    cp.show();
    _ = try layer.push(&cp.control, .{ .x = 300, .y = 200, .w = 80, .h = 60 }, null);
    w.sync();
    const lb = w.popup_shells[w.popupShellEntryIdx(&cp.control).?].data.listbox_hwnd;
    try testing.expect(lb != null);
    try testing.expect(@as(usize, @bitCast(SendMessageW(lb, w32.WM_GETFONT, 0, 0))) == @intFromPtr(w.measure_ctx.font));
    w.dpi = 1;
    w.reprimeForDpi();
    try testing.expect(@as(usize, @bitCast(SendMessageW(lb, w32.WM_GETFONT, 0, 0))) == @intFromPtr(w.measure_ctx.font));
    try testing.expect(@abs(vMessageFontHeight(w.dpi) - vChildFontHeight(lb)) <= 1);
    try w.present(&stack.control); // a re-present frees the old font too
    try testing.expect(@as(usize, @bitCast(SendMessageW(lb, w32.WM_GETFONT, 0, 0))) == @intFromPtr(w.measure_ctx.font));
}

// ── a REAL Ctrl+C through the OS input queue (01M9RQX5G) ──
// The chord tests above call `ChordPump.listKey` directly; this one sends the keystrokes with `SendInput` and lets
// `pumpUntilClosed` (the real pump: `GetKeyState`, `dispatchChildChord`) decide. It needs the foreground, which an
// interop-launched exe may be refused: then it skips (and says so) rather than passes.

const KEYBDINPUT = extern struct { wVk: u16, wScan: u16 = 0, dwFlags: u32 = 0, time: u32 = 0, dwExtraInfo: usize = 0 };
const INPUT_KEYBD = extern struct { type: u32 = 1, ki: KEYBDINPUT, pad: [8]u8 = @splat(0) }; // x64 INPUT is 40 bytes
extern "user32" fn SendInput(u32, [*]const INPUT_KEYBD, i32) callconv(.winapi) u32;
extern "user32" fn SetForegroundWindow(HWND) callconv(.winapi) BOOL;
extern "user32" fn GetForegroundWindow() callconv(.winapi) HWND;
extern "user32" fn keybd_event(u8, u8, u32, usize) callconv(.winapi) void;

fn vKey(vk: usize, up: bool) INPUT_KEYBD {
    return .{ .ki = .{ .wVk = @intCast(vk), .dwFlags = if (up) 2 else 0 } };
}

const VSendCopy = struct {
    /// Set when the window lost the foreground before the keys were due: nothing was sent and the test skips.
    var skipped = std.atomic.Value(bool).init(false);
    /// The key sent with Ctrl: `VK_C` or `VK_INSERT`.
    var vk: usize = w32.VK_C;

    fn run(hwnd: HWND) void {
        Sleep(400); // the pump is up
        // The foreground is re-checked at the moment of sending, not trusted from the test's earlier check: Ctrl+C typed into
        // someone else's window is a CTRL_C_EVENT in a console, which can kill a gate run.
        if (GetForegroundWindow() != hwnd) {
            skipped.store(true, .release);
            _ = PostMessageW(hwnd, w32.WM_CLOSE, 0, 0);
            return;
        }
        const seq = [_]INPUT_KEYBD{ vKey(w32.VK_CONTROL, false), vKey(vk, false), vKey(vk, true), vKey(w32.VK_CONTROL, true) };
        _ = SendInput(seq.len, &seq, @sizeOf(INPUT_KEYBD));
        Sleep(400);
        _ = PostMessageW(hwnd, w32.WM_CLOSE, 0, 0);
    }
};

test "a REAL Ctrl+C (SendInput, the real pump) reaches a focused native table's on_keystroke as the chord Ctrl+C" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tv = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    tv.control.on_keystroke = verifyTreeKey;
    var w = try Window.open("verify real ctrl+c", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tv.control);
    const list = verifyListOf(&w);
    try testing.expect(list != null);
    // The foreground: a synthetic F24 tap (an Alt tap would open the system menu modally) lifts the lock-set-foreground restriction for this process.
    keybd_event(0x87, 0, 0, 0);
    keybd_event(0x87, 0, 2, 0);
    _ = SetForegroundWindow(w.hwnd);
    _ = SetFocus(list);
    vPump(100);
    if (GetForegroundWindow() != w.hwnd) {
        std.debug.print("SKIP: the window could not be made foreground; real Ctrl+C unverified\n", .{});
        return error.SkipZigTest;
    }
    g_tree_keys = 0;
    g_tree_last_key = null;
    VSendCopy.skipped.store(false, .release);
    const th = try std.Thread.spawn(.{}, VSendCopy.run, .{w.hwnd});
    w.pumpUntilClosed();
    th.join();
    if (VSendCopy.skipped.load(.acquire)) {
        std.debug.print("SKIP: the window lost the foreground before the keys were due; nothing was sent\n", .{});
        return error.SkipZigTest;
    }
    try testing.expectEqual(@as(u32, 1), g_tree_keys);
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.c, .{ .ctrl = true })), g_tree_last_key);
}

test "ChordPump.listKey: the built-in copy of a native table, tree and LISTBOX answers Ctrl+C and Ctrl+Insert (01M9V8718)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    prism.clipboard.install(.{ .set = verifyCaptureClip });
    defer prism.clipboard.uninstall(null);
    const ctrl_c = prism.Keystroke.with(.c, .{ .ctrl = true });
    const ctrl_ins = prism.Keystroke.with(.insert, .{ .ctrl = true });

    var tbl = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    tbl.setRowCursor(.at(1));
    tbl.on_copied = verifyOnCopied;
    var roots = [_]prism.TreeNode{ .{ .label = "A" }, .{ .label = "B" } };
    var tv = try prism.TreeView.init(arena.allocator(), &roots);
    tv.setCursor(1);
    var lst = try prism.List.init(arena.allocator(), &v_items_a);
    lst.setSelected(2, false);
    var kids = [_]*prism.Control{ &tbl.control, &tv.control, &lst.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify list copy", 400, 500);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const cases = [_]struct { kind: prism.WidgetKind, want: []const u8 }{
        .{ .kind = .table, .want = "r1\tv1" },
        .{ .kind = .tree, .want = "B" },
        .{ .kind = .listbox, .want = v_items_a[2] },
    };
    for (cases) |c| {
        const h = vWidget(&w, c.kind);
        try testing.expect(h != null);
        for ([_]prism.Keystroke{ ctrl_c, ctrl_ins }) |ks| {
            g_copy_len = 0;
            try testing.expect((Window.ChordPump{ .win = &w, .msg_hwnd = h }).listKey(ks));
            try testing.expectEqualStrings(c.want, g_copy_buf[0..g_copy_len]);
        }
    }
    try testing.expectEqual(@as(?prism.clipboard.Result, .ok), g_copy_told);
}

/// One window with a table, a tree and a list; focus `kind`'s native control; send Ctrl+`vk` through `SendInput`.
fn vRealCopy(kind: prism.WidgetKind, vk: usize, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try prism.TableView.init(arena.allocator(), &verify_ctx_cols, &verify_ctx_rows);
    tbl.setRowCursor(.at(1));
    var roots = [_]prism.TreeNode{ .{ .label = "A" }, .{ .label = "B" } };
    var tv = try prism.TreeView.init(arena.allocator(), &roots);
    tv.setCursor(1);
    var lst = try prism.List.init(arena.allocator(), &v_items_a);
    lst.setSelected(2, false);
    var kids = [_]*prism.Control{ &tbl.control, &tv.control, &lst.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify real copy", 400, 500);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const h = vWidget(&w, kind);
    try testing.expect(h != null);
    keybd_event(0x87, 0, 0, 0);
    keybd_event(0x87, 0, 2, 0);
    _ = SetForegroundWindow(w.hwnd);
    _ = SetFocus(h);
    vPump(100);
    if (GetForegroundWindow() != w.hwnd) {
        std.debug.print("SKIP: the window could not be made foreground; real copy unverified\n", .{});
        return error.SkipZigTest;
    }
    prism.clipboard.clearSlot(); // the pump installs the OS sink; the in-toolkit slot is what the copy filled
    VSendCopy.vk = vk;
    VSendCopy.skipped.store(false, .release);
    const th = try std.Thread.spawn(.{}, VSendCopy.run, .{w.hwnd});
    w.pumpUntilClosed();
    th.join();
    VSendCopy.vk = w32.VK_C;
    if (VSendCopy.skipped.load(.acquire)) {
        std.debug.print("SKIP: the window lost the foreground before the keys were due; nothing was sent\n", .{});
        return error.SkipZigTest;
    }
    try testing.expectEqualStrings(want, prism.clipboard.pasteText());
}

test "a REAL Ctrl+C / Ctrl+Insert (SendInput, the real pump) copies from a focused native table, tree and LISTBOX with the built-in copy" {
    try vRealCopy(.table, w32.VK_C, "r1\tv1");
    try vRealCopy(.tree, w32.VK_C, "B");
    try vRealCopy(.listbox, w32.VK_C, v_items_a[2]);
    try vRealCopy(.listbox, w32.VK_INSERT, v_items_a[2]);
}

// ── UI Automation through UI Automation itself (U2, 01M9V871T) ──────────────────────────────────────────────
// A real `CUIAutomation` client in this process walks a prism island through `ElementFromHandle` and the control-view tree walker,
// so the names, control types, rectangles and children asserted are what a screen reader is told, not what the provider says to
// itself. The client and the provider share this thread (an STA `Window.open` entered), so a call only completes while the thread
// can pump: each client call is a COM call into this same apartment.

const UiaNode = struct {
    name: [64]u8 = undefined,
    name_len: usize = 0,
    id: [32]u8 = undefined,
    id_len: usize = 0,
    ctype: i32 = 0,
    rect: com.Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    depth: u32 = 0,
    focused: bool = false,
    enabled: bool = true,
    fn nameStr(self: *const UiaNode) []const u8 {
        return self.name[0..self.name_len];
    }
    fn idStr(self: *const UiaNode) []const u8 {
        return self.id[0..self.id_len];
    }
};

const UiaClient = struct {
    au: *com.IUIAutomation,
    walker: *com.IUIAutomationTreeWalker,

    fn open() !UiaClient {
        const raw = com.createInstance(&com.CLSID_CUIAutomation, &com.IID_IUIAutomation) orelse return error.NoUiaClient;
        const au: *com.IUIAutomation = @ptrCast(@alignCast(raw));
        var walker: ?*com.IUIAutomationTreeWalker = null;
        if (au.vtbl.get_ControlViewWalker(au, &walker) != com.S_OK or walker == null) return error.NoWalker;
        return .{ .au = au, .walker = walker.? };
    }

    fn close(self: UiaClient) void {
        com.release(self.walker);
        com.release(self.au);
    }

    fn describe(el: *com.IUIAutomationElement, depth: u32) UiaNode {
        var n = UiaNode{ .depth = depth };
        var ct: i32 = 0;
        _ = el.vtbl.get_CurrentControlType(el, &ct);
        n.ctype = ct;
        var b: ?[*:0]u16 = null;
        if (el.vtbl.get_CurrentName(el, &b) == com.S_OK) {
            const s = com.bstrToUtf8(b, &n.name);
            n.name_len = s.len;
            com.freeBstr(b);
        }
        b = null;
        if (el.vtbl.get_CurrentAutomationId(el, &b) == com.S_OK) {
            const s = com.bstrToUtf8(b, &n.id);
            n.id_len = s.len;
            com.freeBstr(b);
        }
        _ = el.vtbl.get_CurrentBoundingRectangle(el, &n.rect);
        var f: i32 = 0;
        _ = el.vtbl.get_CurrentHasKeyboardFocus(el, &f);
        n.focused = f != 0;
        _ = el.vtbl.get_CurrentIsEnabled(el, &f);
        n.enabled = f != 0;
        return n;
    }

    /// Every element at or under `el`, pre-order, into `out`; the count.
    fn walk(self: UiaClient, el: *com.IUIAutomationElement, depth: u32, out: []UiaNode, n: *usize) void {
        if (n.* < out.len) {
            out[n.*] = describe(el, depth);
            n.* += 1;
        }
        var child: ?*com.IUIAutomationElement = null;
        if (self.walker.vtbl.GetFirstChildElement(self.walker, el, &child) != com.S_OK) return;
        while (child) |c| {
            self.walk(c, depth + 1, out, n);
            var next: ?*com.IUIAutomationElement = null;
            const hr = self.walker.vtbl.GetNextSiblingElement(self.walker, c, &next);
            com.release(c);
            child = if (hr == com.S_OK) next else null;
        }
    }
};

const UiaFixture = struct {
    card: prism.Card,
    text: prism.TextBlock,
    save: prism.Button,
    remember: prism.Checkbox,
    kids: [3]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,

    fn init(self: *UiaFixture) void {
        self.text = prism.TextBlock.init("Signed in as ada");
        self.save = prism.Button.init("Save", &.{.{ .verb = .invoke }});
        self.save.control.id = "save";
        self.remember = prism.Checkbox.init("Remember me", true);
        self.kids = .{ &self.text.control, &self.save.control, &self.remember.control };
        self.stack = prism.StackPanel.init(&self.kids);
        self.card = prism.Card.init("Account", &self.stack.control);
    }
};

test "uia: ElementFromHandle on a prism island walks its children with their names, control types, ids and rectangles" {
    var fx: UiaFixture = undefined;
    fx.init();
    var w = try Window.open("verify uia island", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    try w.present(&root.control);
    w.sync();
    vPump(50);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    try testing.expect(isl.control == &fx.card.control);

    const ui = try UiaClient.open();
    defer ui.close();
    var el: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, isl.hwnd, &el));
    defer com.release(el.?);
    var seen: [32]UiaNode = undefined;
    var n: usize = 0;
    ui.walk(el.?, 0, &seen, &n);
    try testing.expectEqual(@as(usize, 5), n);
    var wr: RECT = undefined;
    _ = GetWindowRect(isl.hwnd, &wr);
    const cell_h: i32 = odFontFor(w.dpi).cellH();
    // The island itself: the card, named by its title, a Group, covering exactly the island's window.
    try testing.expectEqualStrings("Account", seen[0].nameStr());
    try testing.expectEqual(@as(i32, 50026), seen[0].ctype);
    try testing.expectEqual(@as(i32, wr.left), seen[0].rect.left);
    try testing.expectEqual(@as(i32, wr.top), seen[0].rect.top);
    try testing.expectEqual(@as(i32, wr.right), seen[0].rect.right);
    try testing.expectEqual(@as(i32, wr.bottom), seen[0].rect.bottom);
    // Its panel, then the three controls, one cell row each, stacked, inside the island.
    try testing.expectEqual(@as(i32, 50026), seen[1].ctype);
    const want = [_]struct { name: []const u8, id: []const u8, ctype: i32 }{
        .{ .name = "Signed in as ada", .id = "", .ctype = 50020 }, // Text
        .{ .name = "Save", .id = "save", .ctype = 50000 }, // Button, with the author's id
        .{ .name = "Remember me", .id = "", .ctype = 50002 }, // CheckBox
    };
    for (want, 0..) |wnt, i| {
        const s = seen[2 + i];
        try testing.expectEqualStrings(wnt.name, s.nameStr());
        try testing.expectEqualStrings(wnt.id, s.idStr());
        try testing.expectEqual(wnt.ctype, s.ctype);
        try testing.expectEqual(@as(u32, 2), s.depth);
        try testing.expect(s.enabled);
        try testing.expectEqual(cell_h, s.rect.bottom - s.rect.top);
        try testing.expect(s.rect.left >= seen[0].rect.left and s.rect.right <= seen[0].rect.right);
        try testing.expect(s.rect.top >= seen[1].rect.top and s.rect.bottom <= seen[1].rect.bottom);
        if (i > 0) try testing.expectEqual(seen[1 + i].rect.bottom, s.rect.top);
    }
}

test {
    _ = @import("win32_uia.zig"); // the provider unit tests over a fake island (they need the Windows externs, so only this binary builds them)
    _ = uia.windows_only_tests;
}

/// What the MTA-thread test's wrapped `Host.build` saw: the thread each UI Automation read reached the island on.
const UiaMtaProbe = struct {
    var real_ctx: ?*anyopaque = null;
    var calls: std.atomic.Value(u32) = .init(0);
    var off_thread: std.atomic.Value(u32) = .init(0);
    var window_tid: std.atomic.Value(u32) = .init(0);
    var hwnd: std.atomic.Value(usize) = .init(0);

    fn build(ctx: *anyopaque, table: *prism.SemanticNodeTable) bool {
        _ = calls.fetchAdd(1, .monotonic);
        if (GetCurrentThreadId() != window_tid.load(.monotonic)) _ = off_thread.fetchAdd(1, .monotonic);
        return uiaBuild(real_ctx orelse ctx, table);
    }
};

test "uia threading: a window opened on an MTA thread gets no UseComThreading, and a client's calls still arrive on the window's thread" {
    var fx: UiaFixture = undefined;
    fx.init();
    UiaMtaProbe.calls.store(0, .monotonic);
    UiaMtaProbe.off_thread.store(0, .monotonic);
    const Win = struct {
        fn go(f: *UiaFixture, ready: *std.atomic.Value(bool), stop: *std.atomic.Value(bool), apt: *com.Apartment, opts_ok: *bool) void {
            const mta = com.initializeMultithreaded(); // as a .NET Main without [STAThread]: the thread is an MTA before any window
            defer if (mta) com.uninitialize();
            var w = Window.open("verify uia mta", 520, 380) catch return;
            defer {
                w.close();
                w.deinit();
            }
            var outer = [_]*prism.Control{&f.card.control};
            var root = prism.StackPanel.init(&outer);
            const isl = uiaOpenIsland(&w, &root.control, null) catch return;
            apt.* = com.threadApartment();
            const island = isl.od_data.?.uiaIsland(isl.hwnd) orelse return;
            opts_ok.* = !island.com_threading;
            UiaMtaProbe.window_tid.store(GetCurrentThreadId(), .monotonic);
            UiaMtaProbe.hwnd.store(@intFromPtr(isl.hwnd), .monotonic);
            UiaMtaProbe.real_ctx = island.host.ctx;
            island.host.build = UiaMtaProbe.build;
            ready.store(true, .release);
            _ = vPumpUntil(stop, 120_000);
        }
    };
    var ready = std.atomic.Value(bool).init(false);
    var stop = std.atomic.Value(bool).init(false);
    var apt: com.Apartment = .unknown;
    var opts_ok = false;
    const th = try std.Thread.spawn(.{}, Win.go, .{ &fx, &ready, &stop, &apt, &opts_ok });
    const end = GetTickCount64() + 20_000;
    while (!ready.load(.acquire) and GetTickCount64() < end) Sleep(5);
    var outcome: anyerror!void = {};
    if (ready.load(.acquire)) {
        const own = com.initializeMultithreaded();
        defer if (own) com.uninitialize();
        outcome = blk: {
            const ui = UiaClient.open() catch |e| break :blk e;
            defer ui.close();
            const hwnd: HWND = @ptrFromInt(UiaMtaProbe.hwnd.load(.acquire));
            var top: ?*com.IUIAutomationElement = null;
            if (ui.au.vtbl.ElementFromHandle(ui.au, hwnd, &top) != com.S_OK) break :blk error.NoElement;
            defer com.release(top.?);
            const save = uiaFind(ui, top.?, "Save") orelse break :blk error.NoSave;
            com.release(save);
        };
    }
    stop.store(true, .release);
    th.join();
    try outcome;
    try testing.expectEqual(com.Apartment.mta, apt);
    try testing.expect(opts_ok);
    try testing.expect(UiaMtaProbe.calls.load(.monotonic) > 0);
    try testing.expectEqual(@as(u32, 0), UiaMtaProbe.off_thread.load(.monotonic));
}

test "uia threading: windows opened on a host STA thread take no COM reference of their own: the host's one CoUninitialize ends the apartment" {
    const Host = struct {
        fn go(apt: *com.Apartment, freed: *bool) void {
            const host_ref = com.initializeApartment(); // the host's own STA, as a WinForms/WPF thread has
            var i: u32 = 0;
            while (i < 3) : (i += 1) {
                var w = Window.open("verify com refs", 320, 200) catch return;
                apt.* = com.threadApartment();
                w.close();
                w.deinit();
            }
            if (host_ref) com.uninitialize();
            // with no reference of ours left, the thread is in no apartment: an MTA join succeeds (RPC_E_CHANGED_MODE otherwise)
            freed.* = com.initializeMultithreaded();
            if (freed.*) com.uninitialize();
        }
    };
    var apt: com.Apartment = .unknown;
    var freed = false;
    const th = try std.Thread.spawn(.{}, Host.go, .{ &apt, &freed });
    th.join();
    try testing.expectEqual(com.Apartment.foreign_sta, apt);
    try testing.expect(freed);
}

test "uia: ElementFromPoint finds the control under a point: through UI Automation where the island is on top, and through the provider always" {
    var fx: UiaFixture = undefined;
    fx.init();
    var w = try Window.open("verify uia point", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    try w.present(&root.control);
    w.sync();
    // A point on the real screen is answered by whatever window is on top there: raise the test window above the owner's.
    _ = SetWindowPos(w.hwnd, @ptrFromInt(@as(usize, @bitCast(@as(isize, -1)))), 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE); // HWND_TOPMOST
    vPump(100);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    const ui = try UiaClient.open();
    defer ui.close();
    var el: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, isl.hwnd, &el));
    defer com.release(el.?);
    var seen: [8]UiaNode = undefined;
    var n: usize = 0;
    ui.walk(el.?, 0, &seen, &n);
    try testing.expectEqual(@as(usize, 5), n);
    const save = seen[3];
    try testing.expectEqualStrings("Save", save.nameStr());
    const pt = com.Point{ .x = @divTrunc(save.rect.left + save.rect.right, 2), .y = @divTrunc(save.rect.top + save.rect.bottom, 2) };

    // The provider's own hit test, called through its COM interface with the same screen point.
    const root_fr = uia.rootFragmentRoot(isl.od_data.?.uia orelse return error.NoUia) orelse return error.NoProvider;
    defer com.release(root_fr);
    var frag: ?*com.IRawElementProviderFragment = null;
    try testing.expectEqual(com.S_OK, root_fr.vtbl.ElementProviderFromPoint(root_fr, @floatFromInt(pt.x), @floatFromInt(pt.y), &frag));
    defer com.release(frag.?);
    var simple_raw: ?*anyopaque = null;
    try testing.expectEqual(com.S_OK, frag.?.vtbl.base.QueryInterface(frag.?, &com.IID_IRawElementProviderSimple, &simple_raw));
    const simple: *com.IRawElementProviderSimple = @ptrCast(@alignCast(simple_raw.?));
    defer com.release(simple);
    var v = com.VARIANT{};
    try testing.expectEqual(com.S_OK, simple.vtbl.GetPropertyValue(simple, 30005, &v)); // UIA_NamePropertyId
    try testing.expectEqual(com.VT_BSTR, v.vt);
    var nb: [32]u8 = undefined;
    try testing.expectEqualStrings("Save", com.bstrToUtf8(v.data.bstr, &nb));
    com.freeBstr(v.data.bstr);
    var outside: ?*com.IRawElementProviderFragment = null;
    try testing.expectEqual(com.S_OK, root_fr.vtbl.ElementProviderFromPoint(root_fr, -50, -50, &outside));
    try testing.expect(outside == null);

    // And UI Automation itself, when the island is what is on screen there (a window of the owner's above it answers for itself).
    if (WindowFromPoint(.{ .x = pt.x, .y = pt.y }) == isl.hwnd) {
        var hit: ?*com.IUIAutomationElement = null;
        try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromPoint(ui.au, pt, &hit));
        defer com.release(hit.?);
        const got = UiaClient.describe(hit.?, 0);
        try testing.expectEqualStrings("Save", got.nameStr());
        try testing.expectEqualStrings("save", got.idStr());
        try testing.expectEqual(@as(i32, 50000), got.ctype);
    } else std.debug.print("(the island is occluded at the point, e.g. a locked desktop; UI Automation's ElementFromPoint not asserted)\n", .{});
}

test "uia: an element the island no longer holds, and one whose island is gone, answer not-available" {
    var fx: UiaFixture = undefined;
    fx.init();
    var w = try Window.open("verify uia stale", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    try w.present(&root.control);
    w.sync();
    vPump(50);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    const ui = try UiaClient.open();
    defer ui.close();
    var el: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, isl.hwnd, &el));
    defer com.release(el.?);
    // Hold the Save and the Remember elements: walk to them by hand so they stay alive past the tree change.
    var panel: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetFirstChildElement(ui.walker, el.?, &panel));
    defer com.release(panel.?);
    var text: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetFirstChildElement(ui.walker, panel.?, &text));
    defer com.release(text.?);
    var save: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetNextSiblingElement(ui.walker, text.?, &save));
    defer com.release(save.?);
    try testing.expectEqualStrings("Save", UiaClient.describe(save.?, 0).nameStr());

    // The Save button leaves the panel: the same island, a tree without its key.
    fx.kids = .{ &fx.text.control, &fx.remember.control, &fx.remember.control };
    fx.stack.children = fx.kids[0..2];
    w.relayout();
    w.sync();
    vPump(20);
    var b: ?[*:0]u16 = null;
    try testing.expectEqual(com.UIA_E_ELEMENTNOTAVAILABLE, save.?.vtbl.get_CurrentName(save.?, &b));
    // The tree itself reads as it now is.
    var after: [8]UiaNode = undefined;
    var n: usize = 0;
    ui.walk(el.?, 0, &after, &n);
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expectEqualStrings("Remember me", after[3].nameStr());

    // The island is destroyed (a new present): every element UI Automation still holds answers not-available.
    var other = prism.TextBlock.init("another screen");
    try w.present(&other.control);
    w.sync();
    vPump(20);
    var ct: i32 = 0;
    try testing.expectEqual(com.UIA_E_ELEMENTNOTAVAILABLE, text.?.vtbl.get_CurrentControlType(text.?, &ct));
    b = null;
    try testing.expectEqual(com.UIA_E_ELEMENTNOTAVAILABLE, el.?.vtbl.get_CurrentName(el.?, &b));
}

/// A UIA integer property of `el` (client side), or null when the element does not support it.
fn uiaIntProperty(el: *com.IUIAutomationElement, id: i32) ?i32 {
    var v = com.VARIANT{};
    if (el.vtbl.GetCurrentPropertyValue(el, id, &v) != com.S_OK or v.vt != com.VT_I4) return null;
    return v.data.l;
}

test "uia: a hosted radio group is a Group holding the radios, which carry position and size; an unhosted group has no Group" {
    var sig = @import("prism").Signal(usize).init(1);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var kids = [_]*prism.Control{ &r0.control, &r1.control };
    var stack = prism.StackPanel.init(&kids);
    stack.control.name = "Size"; // the host: a named plain container holding exactly the group's radios
    var card = prism.Card.init("Options", &stack.control);
    var w = try Window.open("verify uia radios", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    r0.control.parent = &stack.control;
    r1.control.parent = &stack.control;
    stack.control.parent = &card.control;
    card.control.parent = &root.control;
    try w.present(&root.control);
    var ring_items = [_]*prism.Control{ &r0.control, &r1.control };
    var ring = prism.FocusRing.init(&ring_items);
    w.setFocusRing(&ring);
    w.sync();
    vPump(50);
    const isl = vOwnerDraw(&w) orelse return error.NoIsland;
    const ui = try UiaClient.open();
    defer ui.close();
    var el: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, isl.hwnd, &el));
    defer com.release(el.?);
    var seen: [8]UiaNode = undefined;
    var n: usize = 0;
    ui.walk(el.?, 0, &seen, &n);
    // card, the host Group named "Size" (the container itself), then the two radios under it (RadioButton 50013).
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expectEqual(@as(i32, 50026), seen[1].ctype);
    try testing.expectEqualStrings("Size", seen[1].nameStr());
    try testing.expectEqual(@as(u32, 1), seen[1].depth);
    try testing.expectEqual(@as(i32, 50013), seen[2].ctype);
    try testing.expectEqualStrings("Small", seen[2].nameStr());
    try testing.expectEqual(@as(u32, 2), seen[2].depth);
    try testing.expectEqualStrings("Large", seen[3].nameStr());
    try testing.expectEqual(@as(u32, 2), seen[3].depth);

    // position and size through UI Automation itself: walk to the radios by hand.
    var host: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetFirstChildElement(ui.walker, el.?, &host));
    defer com.release(host.?);
    var first: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetFirstChildElement(ui.walker, host.?, &first));
    defer com.release(first.?);
    var second: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetNextSiblingElement(ui.walker, first.?, &second));
    defer com.release(second.?);
    try testing.expectEqual(@as(?i32, 1), uiaIntProperty(first.?, 30152)); // PositionInSet
    try testing.expectEqual(@as(?i32, 2), uiaIntProperty(first.?, 30153)); // SizeOfSet
    try testing.expectEqual(@as(?i32, 2), uiaIntProperty(second.?, 30152));
    try testing.expectEqual(@as(?i32, 2), uiaIntProperty(second.?, 30153));
    try testing.expectEqual(@as(i32, 0), uiaIntProperty(host.?, 30153) orelse 0); // the host is in no set (UI Automation defaults to 0)

    // Unhosted: the container loses its name; the radios stay under it with no Group element of their own.
    stack.control.name = "";
    w.relayout();
    w.sync();
    vPump(50);
    var after: [8]UiaNode = undefined;
    var m: usize = 0;
    ui.walk(el.?, 0, &after, &m);
    try testing.expectEqual(@as(usize, 4), m); // the same nodes: the unnamed container is a plain element, not a host
    try testing.expectEqualStrings("", after[1].nameStr());
    try testing.expectEqual(@as(i32, 50013), after[2].ctype);
    try testing.expectEqual(@as(?i32, 2), uiaIntProperty(first.?, 30153)); // positions stay group-wide without a host
}

// ── UI Automation patterns and focus (U3, 01M9V871V) ─────────────────────────────────────────────────────────
// The same client, now driving: `GetCurrentPattern` hands back UI Automation's own client pattern objects, so each call below
// crosses the real UI Automation core into the provider, which acts through prism's cap-checked verbs and setters.

const uia_pat = struct {
    const text: i32 = 10014;
    const invoke: i32 = 10000;
    const selection: i32 = 10001;
    const value: i32 = 10002;
    const range: i32 = 10003;
    const expand: i32 = 10005;
    const grid: i32 = 10006;
    const grid_item: i32 = 10007;
    const selection_item: i32 = 10010;
    const table: i32 = 10012;
    const table_item: i32 = 10013;
    const toggle: i32 = 10015;
};

/// The Name of `el` into `buf`: one property read where `describe` reads eight.
fn uiaName(el: *com.IUIAutomationElement, buf: []u8) []const u8 {
    var b: ?[*:0]u16 = null;
    if (el.vtbl.get_CurrentName(el, &b) != com.S_OK) return "";
    defer com.freeBstr(b);
    return com.bstrToUtf8(b, buf);
}

/// The first element at or under `el` (pre-order) with this name; a new reference, or null.
fn uiaFind(ui: UiaClient, el: *com.IUIAutomationElement, name: []const u8) ?*com.IUIAutomationElement {
    var name_buf: [64]u8 = undefined;
    if (std.mem.eql(u8, uiaName(el, &name_buf), name)) {
        _ = el.vtbl.base.AddRef(el);
        return el;
    }
    var child: ?*com.IUIAutomationElement = null;
    if (ui.walker.vtbl.GetFirstChildElement(ui.walker, el, &child) != com.S_OK) return null;
    while (child) |c| {
        if (uiaFind(ui, c, name)) |hit| {
            com.release(c);
            return hit;
        }
        var next: ?*com.IUIAutomationElement = null;
        const hr = ui.walker.vtbl.GetNextSiblingElement(ui.walker, c, &next);
        com.release(c);
        child = if (hr == com.S_OK) next else null;
    }
    return null;
}

/// The client pattern `T` (its interface `iid`) of `el` for pattern id `pid`, or null when the element offers none.
fn uiaPattern(comptime T: type, el: *com.IUIAutomationElement, pid: i32, iid: *const com.GUID) ?*T {
    var unk: ?*anyopaque = null;
    if (el.vtbl.GetCurrentPattern(el, pid, &unk) != com.S_OK or unk == null) return null;
    const u: *com.IUnknownObj = @ptrCast(@alignCast(unk.?));
    defer com.release(u);
    var out: ?*anyopaque = null;
    if (u.vtbl.base.QueryInterface(u, iid, &out) != com.S_OK) return null;
    return @ptrCast(@alignCast(out.?));
}

/// Run `job.run()` on a worker thread in the multithreaded apartment while this thread pumps: the client then reaches the
/// provider as a screen reader does (a call from another thread, marshalled to the window's own through the message queue). A
/// client on the window's own thread blocks that thread in each call, and UI Automation then waits seconds per pattern for it.
fn uiaOnWorker(job: anytype) !void {
    const Job = @typeInfo(@TypeOf(job)).pointer.child;
    const Run = struct {
        fn go(j: *Job, done: *std.atomic.Value(bool), err: *?anyerror) void {
            const own = com.initializeMultithreaded();
            defer if (own) com.uninitialize();
            j.run() catch |e| {
                err.* = e;
            };
            done.store(true, .release);
        }
    };
    var done = std.atomic.Value(bool).init(false);
    var err: ?anyerror = null;
    const th = try std.Thread.spawn(.{}, Run.go, .{ job, &done, &err });
    // a job that must change the model from this thread (the window's own) while its client waits declares `tick`, called between pumps
    const finished = if (@hasDecl(Job, "tick")) blk: {
        const end = GetTickCount64() + 120_000;
        while (!done.load(.acquire) and GetTickCount64() < end) {
            vPump(5);
            job.tick();
        }
        break :blk done.load(.acquire);
    } else vPumpUntil(&done, 120_000);
    if (!finished) std.debug.print("uia worker: still running after 120s\n", .{});
    th.join();
    if (err) |e| return e;
}

fn uiaMust(ui: UiaClient, root: *com.IUIAutomationElement, name: []const u8) !*com.IUIAutomationElement {
    return uiaFind(ui, root, name) orelse {
        std.debug.print("uia: no element named \"{s}\"\n", .{name});
        return error.NoElement;
    };
}

const UiaPatFixture = struct {
    closes: u32 = 0,
    tag: prism.Tag = undefined,
    gated_tag: prism.Tag = undefined,
    held_tag: prism.Tag = undefined,
    check: prism.Checkbox = undefined,
    inner: prism.TextBlock = undefined,
    exp: prism.Expander = undefined,
    pager: prism.Pagination = undefined,
    step: prism.Stepper = undefined,
    one: prism.Button = undefined,
    two: prism.Button = undefined,
    kids: [9]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,
    card: prism.Card = undefined,
    ring_items: [6]*prism.Control = undefined,
    ring: prism.FocusRing = undefined,

    const ADMIN: prism.Cap = @fromBackingInt(@intCast(1));
    const admin_held = [_]prism.Cap{ADMIN};

    fn close(_: *prism.Control, ctx: ?*anyopaque) void {
        const n: *u32 = @ptrCast(@alignCast(ctx.?));
        n.* += 1;
    }

    fn init(self: *UiaPatFixture) void {
        self.tag = prism.Tag.initClosable("filter", .{ .verb = .invoke, .handler = close });
        self.tag.control.ctx = &self.closes;
        self.gated_tag = prism.Tag.initClosable("secret", .{ .verb = .invoke, .cap = ADMIN, .handler = close });
        self.gated_tag.control.ctx = &self.closes;
        // gated behind a cap the user's own activation presents (as the keyboard would): offered and runs
        self.held_tag = prism.Tag.initClosable("trusted", .{ .verb = .invoke, .cap = ADMIN, .handler = close });
        self.held_tag.control.ctx = &self.closes;
        self.held_tag.invoke_caps = .{ .held = &admin_held };
        self.check = prism.Checkbox.init("Wrap", false);
        self.inner = prism.TextBlock.init("inner");
        self.exp = prism.Expander.init("More", &self.inner.control);
        self.pager = prism.Pagination.init(5, 0);
        self.pager.control.name = "Pages";
        self.step = prism.Stepper.init(4, 0);
        self.step.control.name = "Steps";
        self.one = prism.Button.init("One", &.{.{ .verb = .invoke }});
        self.two = prism.Button.init("Two", &.{.{ .verb = .invoke }});
        self.kids = .{ &self.tag.control, &self.gated_tag.control, &self.held_tag.control, &self.check.control, &self.exp.control, &self.pager.control, &self.step.control, &self.one.control, &self.two.control };
        self.stack = prism.StackPanel.init(&self.kids);
        self.card = prism.Card.init("Patterns", &self.stack.control);
        self.ring_items = .{ &self.tag.control, &self.check.control, &self.exp.control, &self.pager.control, &self.one.control, &self.two.control };
        self.ring = prism.FocusRing.init(&self.ring_items);
    }
};

fn uiaOpenIsland(w: *Window, fx_root: *prism.Control, ring: ?*prism.FocusRing) !WidgetEntry {
    try w.present(fx_root);
    if (ring) |r| w.setFocusRing(r);
    w.sync();
    vPump(50);
    const e = vOwnerDraw(w) orelse return error.NoIsland;
    return e;
}

test "uia patterns: the client invokes a Tag's close, toggles a Checkbox, expands an Expander, sets a page and a step; a refused action says so" {
    var fx = UiaPatFixture{};
    fx.init();
    var w = try Window.open("verify uia patterns", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &fx.ring);
    const Job = struct {
        fx: *UiaPatFixture,
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const f = self.fx;
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);

            // Invoke: the closable Tag's close runs its handler once.
            const tag = try uiaMust(ui, top.?, "filter");
            defer com.release(tag);
            const inv = uiaPattern(com.IUIAutomationInvokePattern, tag, uia_pat.invoke, &com.IID_IUIAutomationInvokePattern) orelse return error.NoInvoke;
            defer com.release(inv);
            try testing.expectEqual(com.S_OK, inv.vtbl.Invoke(inv));
            try testing.expectEqual(@as(u32, 1), f.closes);

            // A close gated by a cap the viewer does not hold is not offered as a pattern at all.
            const secret = try uiaMust(ui, top.?, "secret");
            defer com.release(secret);
            try testing.expect(uiaPattern(com.IUIAutomationInvokePattern, secret, uia_pat.invoke, &com.IID_IUIAutomationInvokePattern) == null);
            // A close gated behind a cap the user's own activation holds (what the keyboard presents) is offered, and runs.
            const trusted = try uiaMust(ui, top.?, "trusted");
            defer com.release(trusted);
            const tinv = uiaPattern(com.IUIAutomationInvokePattern, trusted, uia_pat.invoke, &com.IID_IUIAutomationInvokePattern) orelse return error.NoInvoke;
            defer com.release(tinv);
            try testing.expectEqual(com.S_OK, tinv.vtbl.Invoke(tinv));
            try testing.expectEqual(@as(u32, 2), f.closes);
            f.held_tag.invoke_caps = .{}; // the user stops holding it: the call refuses
            try testing.expectEqual(com.E_ACCESSDENIED, tinv.vtbl.Invoke(tinv));
            try testing.expectEqual(@as(u32, 2), f.closes);
            // The close turns cap-gated after the client took its pattern: the action is refused, not run.
            f.tag.kind = .{ .closable = .{ .verb = .invoke, .cap = UiaPatFixture.ADMIN, .handler = UiaPatFixture.close } };
            try testing.expectEqual(com.E_ACCESSDENIED, inv.vtbl.Invoke(inv));
            try testing.expectEqual(@as(u32, 2), f.closes);

            // Toggle: the state flips through the checkbox's own toggle verb, and the next read shows it.
            const wrap = try uiaMust(ui, top.?, "Wrap");
            defer com.release(wrap);
            const tg = uiaPattern(com.IUIAutomationTogglePattern, wrap, uia_pat.toggle, &com.IID_IUIAutomationTogglePattern) orelse return error.NoToggle;
            defer com.release(tg);
            var st: i32 = -1;
            try testing.expectEqual(com.S_OK, tg.vtbl.get_CurrentToggleState(tg, &st));
            try testing.expectEqual(@as(i32, 0), st);
            try testing.expectEqual(com.S_OK, tg.vtbl.Toggle(tg));
            try testing.expect(f.check.isChecked());
            try testing.expectEqual(com.S_OK, tg.vtbl.get_CurrentToggleState(tg, &st));
            try testing.expectEqual(@as(i32, 1), st);

            // ExpandCollapse: the Expander opens and closes, the state follows.
            const more = try uiaMust(ui, top.?, "More");
            defer com.release(more);
            const ec = uiaPattern(com.IUIAutomationExpandCollapsePattern, more, uia_pat.expand, &com.IID_IUIAutomationExpandCollapsePattern) orelse return error.NoExpand;
            defer com.release(ec);
            try testing.expectEqual(com.S_OK, ec.vtbl.get_CurrentExpandCollapseState(ec, &st));
            try testing.expectEqual(@as(i32, 0), st);
            try testing.expectEqual(com.S_OK, ec.vtbl.Expand(ec));
            try testing.expect(f.exp.expanded);
            try testing.expectEqual(com.S_OK, ec.vtbl.get_CurrentExpandCollapseState(ec, &st));
            try testing.expectEqual(@as(i32, 1), st);
            try testing.expectEqual(com.S_OK, ec.vtbl.Collapse(ec));
            try testing.expect(!f.exp.expanded);

            // RangeValue on a Pagination (the page) and a Stepper (the step): SetValue moves the model; a value outside the range is refused.
            const pages = try uiaMust(ui, top.?, "Pages");
            defer com.release(pages);
            const pr = uiaPattern(com.IUIAutomationRangeValuePattern, pages, uia_pat.range, &com.IID_IUIAutomationRangeValuePattern) orelse return error.NoRange;
            defer com.release(pr);
            var d: f64 = -1;
            try testing.expectEqual(com.S_OK, pr.vtbl.get_CurrentMaximum(pr, &d));
            try testing.expectEqual(@as(f64, 4), d);
            try testing.expectEqual(com.S_OK, pr.vtbl.SetValue(pr, 3));
            try testing.expectEqual(@as(usize, 3), f.pager.currentPage());
            try testing.expectEqual(com.S_OK, pr.vtbl.get_CurrentValue(pr, &d));
            try testing.expectEqual(@as(f64, 3), d);
            try testing.expect(pr.vtbl.SetValue(pr, 9) != com.S_OK);
            try testing.expectEqual(@as(usize, 3), f.pager.currentPage());
            const steps = try uiaMust(ui, top.?, "Steps");
            defer com.release(steps);
            const sr = uiaPattern(com.IUIAutomationRangeValuePattern, steps, uia_pat.range, &com.IID_IUIAutomationRangeValuePattern) orelse return error.NoRange;
            defer com.release(sr);
            try testing.expectEqual(com.S_OK, sr.vtbl.SetValue(sr, 2));
            try testing.expectEqual(@as(usize, 2), f.step.currentStep());
        }
    };
    var job = Job{ .fx = &fx, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "uia patterns: Value.SetValue types into a field and picks a combo item, RangeValue sets a slider; a gated or read-only value refuses" {
    var field = prism.TextInput.init();
    field.control.name = "Path";
    var slider = try prism.Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 2 });
    slider.control.name = "Volume";
    var combo = prism.ComboBox.initNamed("Colour", &.{ "red", "green", "blue" });
    var label = prism.TextBlock.init("fixed");
    label.control.role = .field;
    var kids = [_]*prism.Control{ &field.control, &slider.control, &combo.control, &label.control };
    var stack = prism.StackPanel.init(&kids);
    var card = prism.Card.init("Values", &stack.control);
    var ring_items = [_]*prism.Control{ &field.control, &slider.control, &combo.control };
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify uia values", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &ring);
    const Job = struct {
        field: *prism.TextInput,
        slider: *prism.Slider,
        combo: *prism.ComboBox,
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);

            const path = try uiaMust(ui, top.?, "Path");
            defer com.release(path);
            const vp = uiaPattern(com.IUIAutomationValuePattern, path, uia_pat.value, &com.IID_IUIAutomationValuePattern) orelse return error.NoValue;
            defer com.release(vp);
            var ro: i32 = -1;
            try testing.expectEqual(com.S_OK, vp.vtbl.get_CurrentIsReadOnly(vp, &ro));
            try testing.expectEqual(@as(i32, 0), ro);
            try testing.expectEqual(com.S_OK, vp.vtbl.SetValue(vp, std.unicode.utf8ToUtf16LeStringLiteral("hello é")));
            try testing.expectEqualStrings("hello é", self.field.slice());
            var b: ?[*:0]u16 = null;
            try testing.expectEqual(com.S_OK, vp.vtbl.get_CurrentValue(vp, &b));
            var buf: [32]u8 = undefined;
            try testing.expectEqualStrings("hello é", com.bstrToUtf8(b, &buf));
            com.freeBstr(b);
            // a field whose `text` verb turns gated refuses without the cap
            self.field.control.actions = &.{.{ .verb = .text, .cap = UiaPatFixture.ADMIN }};
            try testing.expectEqual(com.E_ACCESSDENIED, vp.vtbl.SetValue(vp, std.unicode.utf8ToUtf16LeStringLiteral("nope")));
            try testing.expectEqualStrings("hello é", self.field.slice());

            const vol = try uiaMust(ui, top.?, "Volume");
            defer com.release(vol);
            const rp = uiaPattern(com.IUIAutomationRangeValuePattern, vol, uia_pat.range, &com.IID_IUIAutomationRangeValuePattern) orelse return error.NoRange;
            defer com.release(rp);
            try testing.expectEqual(com.S_OK, rp.vtbl.SetValue(rp, 7));
            try testing.expectEqual(@as(f32, 7), self.slider.currentValue());
            var d: f64 = 0;
            try testing.expectEqual(com.S_OK, rp.vtbl.get_CurrentValue(rp, &d));
            try testing.expectEqual(@as(f64, 7), d);

            const col = try uiaMust(ui, top.?, "Colour");
            defer com.release(col);
            const cp = uiaPattern(com.IUIAutomationValuePattern, col, uia_pat.value, &com.IID_IUIAutomationValuePattern) orelse return error.NoValue;
            defer com.release(cp);
            try testing.expectEqual(com.S_OK, cp.vtbl.SetValue(cp, std.unicode.utf8ToUtf16LeStringLiteral("blue")));
            try testing.expectEqual(@as(usize, 2), self.combo.selectedIndex());
            try testing.expectEqual(com.S_OK, cp.vtbl.get_CurrentValue(cp, &b));
            try testing.expectEqualStrings("blue", com.bstrToUtf8(b, &buf));
            com.freeBstr(b);

            // a text block that merely carries the field role has no way to type: read-only, and SetValue says so
            const fixed = try uiaMust(ui, top.?, "fixed");
            defer com.release(fixed);
            if (uiaPattern(com.IUIAutomationValuePattern, fixed, uia_pat.value, &com.IID_IUIAutomationValuePattern)) |fp| {
                defer com.release(fp);
                try testing.expectEqual(com.S_OK, fp.vtbl.get_CurrentIsReadOnly(fp, &ro));
                try testing.expectEqual(@as(i32, 1), ro);
                try testing.expect(fp.vtbl.SetValue(fp, std.unicode.utf8ToUtf16LeStringLiteral("x")) != com.S_OK);
            }
        }
    };
    var job = Job{ .field = &field, .slider = &slider, .combo = &combo, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "uia patterns: SelectionItem selects a list row and a radio (its container the group host); SetFocus moves the ring and the island's window" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try prism.List.init(arena.allocator(), &.{ "alpha", "beta", "gamma" });
    list.control.name = "Letters";
    var sig = prism.Signal(usize).init(0);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var rkids = [_]*prism.Control{ &r0.control, &r1.control };
    var rstack = prism.StackPanel.init(&rkids);
    rstack.control.name = "Size";
    var one = prism.Button.init("One", &.{.{ .verb = .invoke }});
    var two = prism.Button.init("Two", &.{.{ .verb = .invoke }});
    var plain = prism.TextBlock.init("Plain");
    var kids = [_]*prism.Control{ &list.control, &rstack.control, &one.control, &two.control, &plain.control };
    var stack = prism.StackPanel.init(&kids);
    var card = prism.Card.init("Select", &stack.control);
    var ring_items = [_]*prism.Control{ &r0.control, &r1.control, &one.control, &two.control };
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify uia selection", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    r0.control.parent = &rstack.control;
    r1.control.parent = &rstack.control;
    rstack.control.parent = &stack.control;
    stack.control.parent = &card.control;
    card.control.parent = &root.control;
    const isl = try uiaOpenIsland(&w, &root.control, &ring);
    const Job = struct {
        list: *prism.List,
        sig: *prism.Signal(usize),
        ring: *prism.FocusRing,
        one: *prism.Button,
        two: *prism.Button,
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);

            // a list row: Select sets the List's selection; IsSelected follows; the container is the List
            const beta = try uiaMust(ui, top.?, "beta");
            defer com.release(beta);
            const bp = uiaPattern(com.IUIAutomationSelectionItemPattern, beta, uia_pat.selection_item, &com.IID_IUIAutomationSelectionItemPattern) orelse return error.NoSelItem;
            defer com.release(bp);
            var sel: i32 = -1;
            try testing.expectEqual(com.S_OK, bp.vtbl.Select(bp));
            try testing.expectEqual(@as(?usize, 1), self.list.selectedIndex());
            try testing.expectEqual(com.S_OK, bp.vtbl.get_CurrentIsSelected(bp, &sel));
            try testing.expectEqual(@as(i32, 1), sel);
            var cont: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, bp.vtbl.get_CurrentSelectionContainer(bp, &cont));
            defer com.release(cont.?);
            var nb: [32]u8 = undefined;
            try testing.expectEqualStrings("Letters", uiaName(cont.?, &nb));

            // a radio: Select picks it; its SelectionContainer is the group host (the named container "Size")
            const large = try uiaMust(ui, top.?, "Large");
            defer com.release(large);
            const rp = uiaPattern(com.IUIAutomationSelectionItemPattern, large, uia_pat.selection_item, &com.IID_IUIAutomationSelectionItemPattern) orelse return error.NoSelItem;
            defer com.release(rp);
            try testing.expectEqual(com.S_OK, rp.vtbl.Select(rp));
            try testing.expectEqual(@as(usize, 1), self.sig.get());
            try testing.expectEqual(com.S_OK, rp.vtbl.get_CurrentIsSelected(rp, &sel));
            try testing.expectEqual(@as(i32, 1), sel);
            var rc: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, rp.vtbl.get_CurrentSelectionContainer(rp, &rc));
            defer com.release(rc.?);
            try testing.expectEqualStrings("Size", uiaName(rc.?, &nb));
            var ct: i32 = 0;
            _ = rc.?.vtbl.get_CurrentControlType(rc.?, &ct);
            try testing.expectEqual(@as(i32, 50026), ct);

            // SetFocus: the ring moves to the element and the island's window holds the keyboard; the element reports it
            const two_el = try uiaMust(ui, top.?, "Two");
            defer com.release(two_el);
            try testing.expectEqual(com.S_OK, two_el.vtbl.SetFocus(two_el));
            try testing.expect(self.ring.focused().? == &self.two.control);
            try testing.expect(UiaClient.describe(two_el, 0).focused);
            const one_el = try uiaMust(ui, top.?, "One");
            defer com.release(one_el);
            try testing.expectEqual(com.S_OK, one_el.vtbl.SetFocus(one_el));
            try testing.expect(self.ring.focused().? == &self.one.control);
            try testing.expect(!UiaClient.describe(two_el, 0).focused);
            // an element that takes no focus says so, and the ring stays
            const plain_el = try uiaMust(ui, top.?, "Plain");
            defer com.release(plain_el);
            try testing.expect(plain_el.vtbl.SetFocus(plain_el) != com.S_OK);
            try testing.expect(self.ring.focused().? == &self.one.control);
        }
    };
    var job = Job{ .list = &list, .sig = &sig, .ring = &ring, .one = &one, .two = &two, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
    try testing.expect(GetFocus() == isl.hwnd); // the island's window holds the keyboard
}

test "uia patterns: a TableView is a DataGrid: Grid.GetItem reaches a cell, GridItem gives its row and column, TableItem and Table name the column headers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]prism.Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Size", .width = 6 } };
    const rows = [_][]const []const u8{ &.{ "a.txt", "12" }, &.{ "b.zig", "340" }, &.{ "c.txt", "7" } };
    var tv = try prism.TableView.init(arena.allocator(), &cols, &rows);
    tv.control.name = "Files";
    var kids = [_]*prism.Control{&tv.control};
    var stack = prism.StackPanel.init(&kids);
    var card = prism.Card.init("Grid", &stack.control);
    var w = try Window.open("verify uia grid", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, null);
    const Job = struct {
        hwnd: HWND,
        fn names(arr: *com.IUIAutomationElementArray, want: []const []const u8) !void {
            var len: i32 = 0;
            try testing.expectEqual(com.S_OK, arr.vtbl.get_Length(arr, &len));
            try testing.expectEqual(@as(i32, @intCast(want.len)), len);
            for (want, 0..) |nm, i| {
                var el: ?*com.IUIAutomationElement = null;
                try testing.expectEqual(com.S_OK, arr.vtbl.GetElement(arr, @intCast(i), &el));
                defer com.release(el.?);
                var nb: [32]u8 = undefined;
                try testing.expectEqualStrings(nm, uiaName(el.?, &nb));
                var ct: i32 = 0;
                _ = el.?.vtbl.get_CurrentControlType(el.?, &ct);
                try testing.expectEqual(@as(i32, 50035), ct); // HeaderItem
            }
        }
        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            const grid_el = try uiaMust(ui, top.?, "Files");
            defer com.release(grid_el);
            var ct: i32 = 0;
            _ = grid_el.vtbl.get_CurrentControlType(grid_el, &ct);
            try testing.expectEqual(@as(i32, 50028), ct); // DataGrid

            const gp = uiaPattern(com.IUIAutomationGridPattern, grid_el, uia_pat.grid, &com.IID_IUIAutomationGridPattern) orelse return error.NoGrid;
            defer com.release(gp);
            var n: i32 = 0;
            try testing.expectEqual(com.S_OK, gp.vtbl.get_CurrentRowCount(gp, &n));
            try testing.expectEqual(@as(i32, 3), n);
            try testing.expectEqual(com.S_OK, gp.vtbl.get_CurrentColumnCount(gp, &n));
            try testing.expectEqual(@as(i32, 2), n);
            var cell: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, gp.vtbl.GetItem(gp, 1, 1, &cell));
            defer com.release(cell.?);
            var nb: [32]u8 = undefined;
            try testing.expectEqualStrings("Size", uiaName(cell.?, &nb));
            var none: ?*com.IUIAutomationElement = null;
            try testing.expect(gp.vtbl.GetItem(gp, 3, 0, &none) != com.S_OK and none == null);

            const vp = uiaPattern(com.IUIAutomationValuePattern, cell.?, uia_pat.value, &com.IID_IUIAutomationValuePattern) orelse return error.NoValue;
            defer com.release(vp);
            var b: ?[*:0]u16 = null;
            try testing.expectEqual(com.S_OK, vp.vtbl.get_CurrentValue(vp, &b));
            try testing.expectEqualStrings("340", com.bstrToUtf8(b, &nb));
            com.freeBstr(b);

            const gi = uiaPattern(com.IUIAutomationGridItemPattern, cell.?, uia_pat.grid_item, &com.IID_IUIAutomationGridItemPattern) orelse return error.NoGridItem;
            defer com.release(gi);
            try testing.expectEqual(com.S_OK, gi.vtbl.get_CurrentRow(gi, &n));
            try testing.expectEqual(@as(i32, 1), n);
            try testing.expectEqual(com.S_OK, gi.vtbl.get_CurrentColumn(gi, &n));
            try testing.expectEqual(@as(i32, 1), n);
            var owner: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, gi.vtbl.get_CurrentContainingGrid(gi, &owner));
            defer com.release(owner.?);
            try testing.expectEqualStrings("Files", uiaName(owner.?, &nb));

            // the column header of the cell's column, and every column's through the Table pattern
            const ti = uiaPattern(com.IUIAutomationTableItemPattern, cell.?, uia_pat.table_item, &com.IID_IUIAutomationTableItemPattern) orelse return error.NoTableItem;
            defer com.release(ti);
            var arr: ?*com.IUIAutomationElementArray = null;
            try testing.expectEqual(com.S_OK, ti.vtbl.GetCurrentColumnHeaderItems(ti, &arr));
            defer com.release(arr.?);
            try names(arr.?, &.{"Size"});
            const tp = uiaPattern(com.IUIAutomationTablePattern, grid_el, uia_pat.table, &com.IID_IUIAutomationTablePattern) orelse return error.NoTable;
            defer com.release(tp);
            var all: ?*com.IUIAutomationElementArray = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.GetCurrentColumnHeaders(tp, &all));
            defer com.release(all.?);
            try names(all.?, &.{ "Name", "Size" });
            try testing.expectEqual(com.S_OK, tp.vtbl.get_CurrentRowOrColumnMajor(tp, &n));
            try testing.expectEqual(@as(i32, 0), n);
        }
    };
    var job = Job{ .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "uia patterns: a Console's scrollback is a read-only Value on a Document" {
    var con = prism.Console.init();
    con.control.name = "Log";
    con.appendLine("build started");
    con.appendLine("build ok");
    var kids = [_]*prism.Control{&con.control};
    var stack = prism.StackPanel.init(&kids);
    var card = prism.Card.init("Output", &stack.control);
    var w = try Window.open("verify uia console", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, null);
    const Job = struct {
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            const log = try uiaMust(ui, top.?, "Log");
            defer com.release(log);
            var ct: i32 = 0;
            _ = log.vtbl.get_CurrentControlType(log, &ct);
            try testing.expectEqual(@as(i32, 50030), ct); // Document
            const vp = uiaPattern(com.IUIAutomationValuePattern, log, uia_pat.value, &com.IID_IUIAutomationValuePattern) orelse return error.NoValue;
            defer com.release(vp);
            var b: ?[*:0]u16 = null;
            try testing.expectEqual(com.S_OK, vp.vtbl.get_CurrentValue(vp, &b));
            var buf: [64]u8 = undefined;
            try testing.expectEqualStrings("build started\nbuild ok\n", com.bstrToUtf8(b, &buf));
            com.freeBstr(b);
            var ro: i32 = 0;
            try testing.expectEqual(com.S_OK, vp.vtbl.get_CurrentIsReadOnly(vp, &ro));
            try testing.expectEqual(@as(i32, 1), ro);
            try testing.expect(vp.vtbl.SetValue(vp, std.unicode.utf8ToUtf16LeStringLiteral("x")) != com.S_OK);
        }
    };
    var job = Job{ .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "uia patterns: a sorted TableView is addressed in display order: GetItem, GridItem.Row and Select name the row as shown" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]prism.Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Size", .width = 6 } };
    const rows = [_][]const []const u8{ &.{ "a.txt", "12" }, &.{ "b.zig", "340" }, &.{ "c.txt", "7" } };
    var tv = try prism.TableView.init(arena.allocator(), &cols, &rows);
    tv.control.name = "Files";
    tv.clickHeader(1);
    tv.clickHeader(1); // Size, descending as text: "7", "340", "12" (data rows 2, 1, 0)
    tv.setRowCursor(prism.DisplayRow.at(2));
    var kids = [_]*prism.Control{&tv.control};
    var stack = prism.StackPanel.init(&kids);
    var card = prism.Card.init("Sorted", &stack.control);
    var w = try Window.open("verify uia sorted grid", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, null);
    const Job = struct {
        tv: *prism.TableView,
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            const grid_el = try uiaMust(ui, top.?, "Files");
            defer com.release(grid_el);
            const gp = uiaPattern(com.IUIAutomationGridPattern, grid_el, uia_pat.grid, &com.IID_IUIAutomationGridPattern) orelse return error.NoGrid;
            defer com.release(gp);
            // display row 0 is the "7" row (data row 2)
            var cell: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, gp.vtbl.GetItem(gp, 0, 1, &cell));
            defer com.release(cell.?);
            const vp = uiaPattern(com.IUIAutomationValuePattern, cell.?, uia_pat.value, &com.IID_IUIAutomationValuePattern) orelse return error.NoValue;
            defer com.release(vp);
            var b: ?[*:0]u16 = null;
            try testing.expectEqual(com.S_OK, vp.vtbl.get_CurrentValue(vp, &b));
            var nb: [32]u8 = undefined;
            try testing.expectEqualStrings("7", com.bstrToUtf8(b, &nb));
            com.freeBstr(b);
            const gi = uiaPattern(com.IUIAutomationGridItemPattern, cell.?, uia_pat.grid_item, &com.IID_IUIAutomationGridItemPattern) orelse return error.NoGridItem;
            defer com.release(gi);
            var n: i32 = -1;
            try testing.expectEqual(com.S_OK, gi.vtbl.get_CurrentRow(gi, &n));
            try testing.expectEqual(@as(i32, 0), n);
            // Select the row the cell sits in: the displayed first row becomes the selected one (it was the third)
            var row_el: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.walker.vtbl.GetParentElement(ui.walker, cell.?, &row_el));
            defer com.release(row_el.?);
            const sp = uiaPattern(com.IUIAutomationSelectionItemPattern, row_el.?, uia_pat.selection_item, &com.IID_IUIAutomationSelectionItemPattern) orelse return error.NoSelItem;
            defer com.release(sp);
            try testing.expectEqual(com.S_OK, sp.vtbl.Select(sp));
            try testing.expectEqual(@as(usize, 0), self.tv.row_cursor.index());
            try testing.expectEqual(@as(usize, 2), self.tv.sortedRow(self.tv.row_cursor).index());
            var sel: i32 = 0;
            try testing.expectEqual(com.S_OK, sp.vtbl.get_CurrentIsSelected(sp, &sel));
            try testing.expectEqual(@as(i32, 1), sel);
        }
    };
    var job = Job{ .tv = &tv, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

// -- G4 (01M9VJ860): the group box stays ABOVE its members; WS_GROUP follows the group key --

/// The client area of `h` as the OS paints it for the top-level window (`PrintWindow`, full content), `0x00RRGGBB` per pixel, top-down.
fn vCaptureClient(alloc: std.mem.Allocator, h: HWND, w_out: *i32) ![]u32 {
    var cr: RECT = undefined;
    _ = GetClientRect(h, &cr);
    const cw = cr.right - cr.left;
    const ch = cr.bottom - cr.top;
    if (cw <= 0 or ch <= 0) return error.EmptyClient;
    const screen = GetDC(null);
    defer _ = ReleaseDC(null, screen);
    const mem = CreateCompatibleDC(screen);
    defer _ = DeleteDC(mem);
    var bmi = BITMAPINFO{ .bmiHeader = .{ .biWidth = cw, .biHeight = -ch } };
    var bits: ?*anyopaque = null;
    const bmp = CreateDIBSection(mem, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0);
    if (bmp == null or bits == null) return error.NoBitmap;
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer _ = SelectObject(mem, old);
    if (PrintWindow(h, mem, w32.PW_CLIENTONLY | w32.PW_RENDERFULLCONTENT) == 0) return error.PrintWindowFailed;
    const src: [*]const u32 = @ptrCast(@alignCast(bits.?));
    w_out.* = cw;
    return alloc.dupe(u32, src[0..@intCast(cw * ch)]);
}

/// Pixels in `r` (client px) that are dark ink (text, glyphs, frame lines), not the face or a white page.
fn vDarkInk(px: []const u32, stride: i32, r: prism.Rect) usize {
    var n: usize = 0;
    var y: i32 = r.y;
    while (y < r.y + @as(i32, r.h)) : (y += 1) {
        var x: i32 = r.x;
        while (x < r.x + @as(i32, r.w)) : (x += 1) {
            const p = px[@intCast(y * stride + x)];
            const sum = ((p >> 16) & 0xFF) + ((p >> 8) & 0xFF) + (p & 0xFF);
            if (sum < 3 * 120) n += 1;
        }
    }
    return n;
}

/// Repaint `h` now, as a hot-track hover or a theme change would.
fn vRepaint(h: HWND) void {
    _ = RedrawWindow(h, null, null, w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_UPDATENOW);
}

/// NVDA's `findGroupboxObject`, restated: walk `GW_HWNDPREV` from `ctl` for a visible BUTTON with the group box style whose
/// window rect contains `ctl`'s. Returns its window text length (the title) through `title_out`.
fn vFindGroupbox(ctl: HWND, title_out: []u8) ?HWND {
    var h = GetWindow(ctl, w32.GW_HWNDPREV);
    var cr: RECT = undefined;
    _ = GetWindowRect(ctl, &cr);
    while (h != null) : (h = GetWindow(h, w32.GW_HWNDPREV)) {
        var cls: [16]u16 = undefined;
        const n = GetClassNameW(h, &cls, cls.len);
        if (n != 6 or !std.mem.eql(u16, cls[0..6], std.unicode.utf8ToUtf16LeStringLiteral("Button"))) continue;
        const style: u64 = @bitCast(GetWindowLongPtrW(h, w32.GWL_STYLE));
        if (style & 0xF != w32.BS_GROUPBOX or style & w32.WS_VISIBLE == 0) continue;
        var gr: RECT = undefined;
        _ = GetWindowRect(h, &gr);
        if (gr.left > cr.left or gr.top > cr.top or gr.right < cr.right or gr.bottom < cr.bottom) continue;
        var tw: [64]u16 = undefined;
        const tn: usize = @intCast(GetWindowTextW(h, &tw, tw.len));
        var i: usize = 0;
        while (i < tn and i < title_out.len) : (i += 1) title_out[i] = @intCast(tw[i]);
        if (tn < title_out.len) title_out[tn] = 0;
        return h;
    }
    return null;
}

test "group box z-order: from each radio inside a GroupBox the GW_HWNDPREV walk finds the group box, whose title is the caption (G4, NVDA's lookup)" {
    var sig = @import("prism").Signal(usize).init(0);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var kids = [_]*prism.Control{ &r0.control, &r1.control };
    var stack = prism.StackPanel.init(&kids);
    var gb = prism.GroupBox.init("Size", &stack.control);
    var w = try Window.openThemed("verify group order", 400, 300, &prism.theme.light); // the ink test reads dark marks on a light page, whatever the desktop's mode
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&gb.control);
    const gh = verifyLabelHwnd(&w, &gb.control);
    try testing.expect(gh != null);
    for ([_]*prism.Control{ &r0.control, &r1.control }) |rc| {
        const rh = verifyLabelHwnd(&w, rc);
        try testing.expect(rh != null);
        var title: [16]u8 = @splat(0);
        const found = vFindGroupbox(rh, &title);
        try testing.expect(found != null);
        try testing.expect(found.? == gh);
        try testing.expectEqualStrings("Size", std.mem.sliceTo(&title, 0));
    }
}

test "group box paint: radios and a TabControl inside a GroupBox show their pixels; the tab stays below its pages (G4, the 01M8X8EN2 probe turned over)" {
    var sig = @import("prism").Signal(usize).init(0);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var rk = [_]*prism.Control{ &r0.control, &r1.control };
    var rstack = prism.StackPanel.init(&rk);
    var rbox = prism.GroupBox.init("Size", &rstack.control);
    var page = prism.TextBlock.init("page label");
    const pages = [_]prism.TabPage{.{ .title = "One", .content = &page.control }};
    var tc = prism.TabControl.init(&pages);
    var tbox = prism.GroupBox.init("Tabs", &tc.control);
    var ck = [_]*prism.Control{ &rbox.control, &tbox.control };
    var root = prism.StackPanel.init(&ck);
    var w = try Window.open("verify group paint", 500, 500);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&root.control);
    w.sync();
    vPump(100);
    const rb = verifyLabelHwnd(&w, &rbox.control);
    const tb = verifyLabelHwnd(&w, &tbox.control);
    const tab_h = verifyLabelHwnd(&w, &tc.control);
    const page_h = verifyLabelHwnd(&w, &page.control);
    try testing.expect(rb != null and tb != null and tab_h != null and page_h != null);
    // The group is above its children; the tab is still below its pages.
    try testing.expect(verifyAbove(w.hwnd, tb, tab_h));
    try testing.expect(verifyAbove(w.hwnd, page_h, tab_h));
    // Repaint the boxes (and the tab, as a hot-track hover does) THEN read what is on the window.
    vRepaint(rb);
    vRepaint(tb);
    vRepaint(tab_h);
    vPump(50);
    var stride: i32 = 0;
    const px = try vCaptureClient(testing.allocator, w.hwnd, &stride);
    defer testing.allocator.free(px);
    try testing.expect(vDarkInk(px, stride, r0.control.rect) > 0);
    try testing.expect(vDarkInk(px, stride, r1.control.rect) > 0);
    var strip = tc.control.rect; // the strip alone: the page's label sits in the rest of the tab's rect
    strip.h = @min(strip.h, tc.strip_h);
    try testing.expect(vDarkInk(px, stride, strip) > 0); // the strip's "One"
    try testing.expect(vDarkInk(px, stride, page.control.rect) > 0); // and its page
}

test "group box hit test: the group box answers HTTRANSPARENT and a point inside a radio reaches the radio (G4)" {
    var sig = @import("prism").Signal(usize).init(0);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var kids = [_]*prism.Control{ &r0.control, &r1.control };
    var stack = prism.StackPanel.init(&kids);
    var gb = prism.GroupBox.init("Size", &stack.control);
    var w = try Window.open("verify group hit", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&gb.control);
    vPump(100);
    const gh = verifyLabelHwnd(&w, &gb.control);
    const rh = verifyLabelHwnd(&w, &r1.control);
    try testing.expect(gh != null and rh != null);
    var rr: RECT = undefined;
    _ = GetWindowRect(rh, &rr);
    const pt = POINT{ .x = rr.left + 4, .y = @divTrunc(rr.top + rr.bottom, 2) };
    const lp: LPARAM = @bitCast((@as(isize, pt.y) << 16) | (@as(isize, pt.x) & 0xFFFF));
    try testing.expectEqual(@as(LRESULT, w32.HTTRANSPARENT), SendMessageW(gh, w32.WM_NCHITTEST, 0, lp));
    // The screen hit test is only meaningful while our window is what the desktop shows at the point: on a locked desktop the lock
    // screen answers instead, and the HTTRANSPARENT answer above is the whole measurement.
    const hit = WindowFromPoint(pt);
    if (hit != null and GetAncestor(hit, w32.GA_ROOT) == w.hwnd) try testing.expect(hit == rh);
}

test "WS_GROUP follows the group key: two radio groups realized back to back each open a run, and a non-radio after a run closes it (G4)" {
    var sa = @import("prism").Signal(usize).init(0);
    var sb = @import("prism").Signal(usize).init(0);
    var a0 = prism.RadioButton.init("A0", 0, &sa);
    var a1 = prism.RadioButton.init("A1", 1, &sa);
    var b0 = prism.RadioButton.init("B0", 0, &sb);
    var b1 = prism.RadioButton.init("B1", 1, &sb);
    var after = prism.TextBlock.init("after");
    var kids = [_]*prism.Control{ &a0.control, &a1.control, &b0.control, &b1.control, &after.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify ws_group", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    const want = [_]struct { c: *prism.Control, grp: bool }{
        .{ .c = &a0.control, .grp = true },
        .{ .c = &a1.control, .grp = false },
        .{ .c = &b0.control, .grp = true },
        .{ .c = &b1.control, .grp = false },
        .{ .c = &after.control, .grp = true },
    };
    for (want) |wt| {
        const h = verifyLabelHwnd(&w, wt.c);
        try testing.expect(h != null);
        const style: u64 = @bitCast(GetWindowLongPtrW(h, w32.GWL_STYLE));
        try testing.expectEqual(wt.grp, style & w32.WS_GROUP != 0);
    }
}

// -- M5 (01M9V871M): native mnemonics: canonical text to USER32 and Alt+letter from the pump --

fn vText(h: HWND, buf: []u8) []const u8 {
    var w: [64]u16 = undefined;
    const n: usize = @intCast(GetWindowTextW(h, &w, w.len));
    var i: usize = 0;
    while (i < n and i < buf.len) : (i += 1) buf[i] = @intCast(w[i]);
    return buf[0..i];
}

test "M5: a native BUTTON, checkbox, radio, group and STATIC hold the canonical text: marked '&x' as is, '&&' kept, and an unmarked label's '&' doubled so USER32 shows it literally" {
    var sig = @import("prism").Signal(usize).init(0);
    var marked = prism.Button.init("&Save", &.{});
    var literal = prism.Button.init("R&D", &.{});
    literal.control.mnemonics = false;
    var amp = prism.Button.init("Fish && Chips", &.{});
    var cb = prism.Checkbox.init("E&xit now", false);
    var radio = prism.RadioButton.init("&Large", 0, &sig);
    var cap = prism.TextBlock.init("A&B"); // a TextBlock is literal by default: STATIC would strip, so the '&' is doubled
    var opted = prism.TextBlock.init("&Name");
    opted.control.mnemonics = true;
    var inner = prism.TextBlock.init("x");
    var gb = prism.GroupBox.init("&Size", &inner.control);
    var kids = [_]*prism.Control{ &marked.control, &literal.control, &amp.control, &cb.control, &radio.control, &cap.control, &opted.control, &gb.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify m5 text", 400, 600);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("&Save", vText(verifyLabelHwnd(&w, &marked.control), &buf));
    try testing.expectEqualStrings("R&&D", vText(verifyLabelHwnd(&w, &literal.control), &buf));
    try testing.expectEqualStrings("Fish && Chips", vText(verifyLabelHwnd(&w, &amp.control), &buf));
    try testing.expectEqualStrings("E&xit now", vText(verifyLabelHwnd(&w, &cb.control), &buf));
    try testing.expectEqualStrings("&Large", vText(verifyLabelHwnd(&w, &radio.control), &buf));
    try testing.expectEqualStrings("A&&B", vText(verifyLabelHwnd(&w, &cap.control), &buf));
    try testing.expectEqualStrings("&Name", vText(verifyLabelHwnd(&w, &opted.control), &buf));
    try testing.expectEqualStrings("&Size", vText(verifyLabelHwnd(&w, &gb.control), &buf));
    // A sync push keeps the same form (a text change re-pushed through the same path).
    opted.control.mnemonics = false;
    opted.control.needs_render = true;
    w.sync();
    try testing.expectEqualStrings("&&Name", vText(verifyLabelHwnd(&w, &opted.control), &buf));
}

test "M5: a native tab strip holds the canonical text (it parses '&' like USER32), a status bar pane is sent as is (it does not)" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    const pages = [_]prism.TabPage{ .{ .title = "&One", .content = &a.control }, .{ .title = "T&&wo", .content = &b.control } };
    var tc = prism.TabControl.init(&pages);
    var w = try Window.open("verify m5 tabs", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    const th = vWidget(&w, .tab);
    try testing.expect(th != null);
    var text: [32]u16 = undefined;
    var item = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = @ptrCast(&text), .cchTextMax = text.len };
    const TCM_GETITEMW: UINT = 0x133C;
    try testing.expect(SendMessageW(th, TCM_GETITEMW, 0, @bitCast(@intFromPtr(&item))) != 0);
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("&One"), std.mem.sliceTo(&text, 0));
    try testing.expect(SendMessageW(th, TCM_GETITEMW, 1, @bitCast(@intFromPtr(&item))) != 0);
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("T&&wo"), std.mem.sliceTo(&text, 0));
    // A status bar pane: literal, so not doubled.
    var panes = [_][]const u8{"R&D done"};
    var sbar = prism.StatusBar.init(&panes);
    var w2 = try Window.open("verify m5 status", 400, 200);
    defer {
        w2.close();
        w2.deinit();
    }
    try w2.present(&sbar.control);
    const sh = vWidget(&w2, .statusbar);
    try testing.expect(sh != null);
    var got: [32]u16 = undefined;
    const SB_GETTEXTW: UINT = 0x040D;
    const n: usize = @as(usize, @intCast(SendMessageW(sh, SB_GETTEXTW, 0, @bitCast(@intFromPtr(&got))))) & 0xFFFF;
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("R&D done"), got[0..n]);
}

extern "user32" fn PostThreadMessageW(DWORD, UINT, WPARAM, LPARAM) callconv(.winapi) BOOL;

const VAltSend = struct {
    var skipped = std.atomic.Value(bool).init(false);
    /// The pumping thread: the pump is ended with WM_QUIT (the window stays up, so one test can send several chords).
    var tid: DWORD = 0;
    var vk: usize = 0;
    /// Press Escape after the chord (to leave a menu it opened) before closing.
    var then_escape = false;

    fn run(hwnd: HWND) void {
        Sleep(400);
        if (GetForegroundWindow() != hwnd) {
            skipped.store(true, .release);
            _ = PostThreadMessageW(tid, w32.WM_QUIT, 0, 0);
            return;
        }
        const seq = [_]INPUT_KEYBD{ vKey(w32.VK_MENU, false), vKey(vk, false), vKey(vk, true), vKey(w32.VK_MENU, true) };
        _ = SendInput(seq.len, &seq, @sizeOf(INPUT_KEYBD));
        Sleep(500);
        if (then_escape) {
            const esc = [_]INPUT_KEYBD{ vKey(0x1B, false), vKey(0x1B, true) };
            _ = SendInput(esc.len, &esc, @sizeOf(INPUT_KEYBD));
            Sleep(300);
        }
        _ = PostThreadMessageW(tid, w32.WM_QUIT, 0, 0);
    }
};

/// Put `focus` (null: the window itself) in the foreground and focus, send Alt+`vk` through the OS queue into the real pump. When the
/// window cannot be made foreground (a locked desktop, an interop-launched exe the OS refuses) nothing can be typed: the chord is
/// delivered to `Window.mnemonic` directly instead (the router, `SetFocus` and the model, not the pump's keyboard leg) and the
/// fallback is printed, so a run says which leg it covered.
fn vRealAlt(w: *Window, focus: HWND, vk: usize, then_escape: bool) !bool {
    keybd_event(0x87, 0, 0, 0);
    keybd_event(0x87, 0, 2, 0);
    _ = SetForegroundWindow(w.hwnd);
    _ = SetFocus(if (focus != null) focus else w.hwnd);
    vPump(100);
    if (GetForegroundWindow() != w.hwnd) {
        std.debug.print("NOTE: the window could not be made foreground; Alt+letter delivered to Window.mnemonic directly, the pump's key leg unverified\n", .{});
        _ = w.mnemonic(keys.mnemonicChar(vk).?);
        return false;
    }
    VAltSend.vk = vk;
    VAltSend.then_escape = then_escape;
    VAltSend.skipped.store(false, .release);
    VAltSend.tid = GetCurrentThreadId();
    const th = try std.Thread.spawn(.{}, VAltSend.run, .{w.hwnd});
    w.pumpUntilClosed();
    th.join();
    if (VAltSend.skipped.load(.acquire)) {
        std.debug.print("SKIP: the window lost the foreground before the keys were due; nothing was sent\n", .{});
        return error.SkipZigTest;
    }
    return true;
}

test "M5 real Alt+letter: clicks the marked button, moves focus from a caption to the next field, selects a tab, and a Window.mnemonic call the menu owns is declined" {
    v_btn_clicks = 0;
    var btn = prism.Button.init("&Save", &.{.{ .verb = .invoke, .handler = vBtnClicked }});
    var caption = prism.TextBlock.init("&Name");
    caption.control.mnemonics = true;
    var field = prism.TextInput.init();
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    const pages = [_]prism.TabPage{ .{ .title = "&One", .content = &a.control }, .{ .title = "T&wo", .content = &b.control } };
    var tc = prism.TabControl.init(&pages);
    var kids = [_]*prism.Control{ &btn.control, &caption.control, &field.control, &tc.control };
    var stack = prism.StackPanel.init(&kids);
    var ring_items = [_]*prism.Control{ &btn.control, &field.control, &tc.control };
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify m5 real alt", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.setFocusRing(&ring);
    const bh = vWidget(&w, .button);
    const eh = vWidget(&w, .edit);
    const th = vWidget(&w, .tab);
    try testing.expect(bh != null and eh != null and th != null);

    _ = try vRealAlt(&w, eh, 0x53, false); // Alt+S
    try testing.expectEqual(@as(u32, 1), v_btn_clicks);
    try testing.expect(GetFocus() == bh);

    _ = SetFocus(bh);
    _ = try vRealAlt(&w, bh, 0x4E, false); // Alt+N: the caption's chord focuses the next control that takes focus
    try testing.expect(GetFocus() == eh);

    try testing.expectEqual(@as(usize, 0), @as(usize, @intCast(SendMessageW(th, w32.TCM_GETCURSEL, 0, 0))));
    _ = try vRealAlt(&w, eh, 0x57, false); // Alt+W: the second tab
    try testing.expectEqual(@as(usize, 1), @as(usize, @intCast(SendMessageW(th, w32.TCM_GETCURSEL, 0, 0))));
    try testing.expect(GetFocus() == th);
}

var v_menu_opened: u32 = 0;
fn vMenuOpened(_: ?*anyopaque) void {
    v_menu_opened += 1;
}

test "M5 real Alt+letter: a letter the menu bar owns opens the menu and is not taken by a control that also marks it" {
    v_btn_clicks = 0;
    v_menu_opened = 0;
    var btn = prism.Button.init("&File", &.{.{ .verb = .invoke, .handler = vBtnClicked }});
    var ring_items = [_]*prism.Control{&btn.control};
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify m5 menu", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&btn.control);
    w.setFocusRing(&ring);
    const kids = [_]prism.menu.MenuItem{.{ .label = "Open", .action = vMenuNoop }};
    const bar = [_]prism.menu.MenuItem{.{ .label = "&File", .children = &kids, .on_open = vMenuOpened }};
    try w.setMenu(&bar);
    try testing.expect(w.menu_mnemonics.has('f'));
    try testing.expect(!w.mnemonic('f')); // declined without touching the button
    try testing.expectEqual(@as(u32, 0), v_btn_clicks);
    const real = try vRealAlt(&w, vWidget(&w, .button), 0x46, true); // Alt+F, then Escape out of the menu it opened
    try testing.expectEqual(@as(u32, 0), v_btn_clicks);
    if (real) try testing.expect(v_menu_opened >= 1); // only a typed Alt+F reaches the system's menu loop
}

test "M5 real Alt+letter: a GroupBox caption's chord lands on the group's stop, as Tab would (G4's WS_GROUP run)" {
    var sig = @import("prism").Signal(usize).init(1);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var kids = [_]*prism.Control{ &r0.control, &r1.control };
    var stack = prism.StackPanel.init(&kids);
    var gb = prism.GroupBox.init("&Size", &stack.control);
    var other = prism.Button.init("Other", &.{});
    var all = [_]*prism.Control{ &gb.control, &other.control };
    var outer = prism.StackPanel.init(&all);
    var ring_items = [_]*prism.Control{ &r0.control, &r1.control, &other.control };
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify m5 group", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&outer.control);
    w.setFocusRing(&ring);
    const stop = ring.stopOf(&r0.control).?;
    const want = verifyLabelHwnd(&w, stop);
    try testing.expect(want != null);
    _ = try vRealAlt(&w, verifyLabelHwnd(&w, &other.control), 0x53, false); // Alt+S
    try testing.expect(GetFocus() == want);
}

// ── batch 3 final-review fixes, Win32 native area (fix3-native) ─────────────────────────────────────────────────────────────────────

/// A caption chord and a model-side tab change, in a window whose controls are `hosted` under a ScrollViewer or not, with an app focus
/// ring or `ring` false (none set). `Window.mnemonic` is the router the pump offers an Alt+letter to.
fn vChordCase(hosted: bool, with_ring: bool) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var caption = prism.TextBlock.init("&Name");
    caption.control.mnemonics = true;
    var field = prism.TextInput.init();
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    const pages = [_]prism.TabPage{ .{ .title = "One", .content = &a.control }, .{ .title = "Two", .content = &b.control } };
    var tc = prism.TabControl.init(&pages);
    var kids = [_]*prism.Control{ &caption.control, &field.control, &tc.control };
    var stack = prism.StackPanel.init(&kids);
    var sv = prism.ScrollViewer.init(arena.allocator(), &stack.control);
    var ring_items = [_]*prism.Control{ &field.control, &tc.control };
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify fix3 chord", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(if (hosted) &sv.control else &stack.control);
    if (with_ring) w.setFocusRing(&ring);
    const eh = vWidget(&w, .edit);
    const th = vWidget(&w, .tab);
    try testing.expect(eh != null and th != null);
    try testing.expect((GetParent(eh) != w.hwnd) == hosted); // really under the scroll host, or really on the window
    _ = SetFocus(th);
    try testing.expect(w.mnemonic('n')); // the caption's chord: the field after it
    try testing.expect(GetFocus() == eh);
    tc.selectTab(1); // a model-side change: the strip follows
    w.sync();
    try testing.expectEqual(@as(isize, 1), SendMessageW(th, w32.TCM_GETCURSEL, 0, 0));
}

test "fix3 native 1 (real Windows): inside a ScrollViewer a caption chord focuses the hosted field and a model-side tab change moves the hosted strip" {
    try vChordCase(true, true);
}

test "fix3 native 2 (real Windows): with no app focus ring the caption chord and the tab follow still work, hosted or not" {
    try vChordCase(false, false);
    try vChordCase(true, false);
}

test "fix3 native 2 (real Windows): with no focus ring an Alt+letter clicks the marked button" {
    v_btn_clicks = 0;
    var btn = prism.Button.init("&Save", &.{.{ .verb = .invoke, .handler = vBtnClicked }});
    var w = try Window.open("verify fix3 no ring", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&btn.control);
    try testing.expect(w.focus_ring == null);
    try testing.expect(w.mnemonic('s'));
    try testing.expectEqual(@as(u32, 1), v_btn_clicks);
}

test "fix3 native 3 (real Windows): a fresh Alt press, a focus loss or a deactivation clears a stale alt_taken; an auto-repeat does not; the release of a taken Alt is swallowed once" {
    var btn = prism.Button.init("x", &.{});
    var w = try Window.open("verify fix3 alt", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&btn.control);
    w.alt_taken = true;
    w.altDown(w32.WM_SYSKEYDOWN, w32.VK_MENU, 1 << 30); // auto-repeat of the Alt that carried the chord
    try testing.expect(w.alt_taken);
    w.altDown(w32.WM_SYSKEYDOWN, w32.VK_MENU, 0); // a fresh press: a new Alt
    try testing.expect(!w.alt_taken);
    try testing.expect(!w.altUp(w32.WM_SYSKEYUP, w32.VK_MENU)); // so its lone release is the system's (the menu bar activates)
    w.alt_taken = true;
    try testing.expect(w.altUp(w32.WM_SYSKEYUP, w32.VK_MENU)); // the release of the Alt that carried a chord is swallowed ...
    try testing.expect(!w.alt_taken);
    try testing.expect(!w.altUp(w32.WM_SYSKEYUP, w32.VK_MENU)); // ... once
    w.alt_taken = true;
    _ = SendMessageW(w.hwnd, w32.WM_ACTIVATE, 1, 0); // activated: the Alt is still down
    try testing.expect(w.alt_taken);
    _ = SendMessageW(w.hwnd, w32.WM_ACTIVATE, w32.WA_INACTIVE, 0);
    try testing.expect(!w.alt_taken);
    w.alt_taken = true;
    _ = SendMessageW(w.hwnd, w32.WM_KILLFOCUS, 0, 0);
    try testing.expect(!w.alt_taken);
}

test "fix3 native 4 (real Windows): only the menu bar's top-level letters claim Alt+letter; a leaf's letter does not, so a button's &Cancel is reachable beside Edit > &Copy" {
    v_btn_clicks = 0;
    var btn = prism.Button.init("&Cancel", &.{.{ .verb = .invoke, .handler = vBtnClicked }});
    var w = try Window.open("verify fix3 menu letters", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&btn.control);
    const kids = [_]prism.menu.MenuItem{.{ .label = "&Copy", .action = vMenuNoop }};
    const bar = [_]prism.menu.MenuItem{.{ .label = "&Edit", .children = &kids }};
    try w.setMenu(&bar);
    try testing.expect(w.menu_mnemonics.has('e'));
    try testing.expect(!w.menu_mnemonics.has('c'));
    try testing.expect(!w.mnemonic('e')); // the bar's letter is the system's
    try testing.expect(w.mnemonic('c')); // the leaf's is not: the button takes it
    try testing.expectEqual(@as(u32, 1), v_btn_clicks);
}

test "fix3 native 5 record (real Windows): in a table with one styled column, the unstyled columns after it keep the control's colours (measured: comctl32 hands each cell the control's colours, no inheritance, so no code change)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]prism.Column{ .{ .title = "A", .width = 8 }, .{ .title = "B", .width = 8, .style = .{ .bg = .blue } }, .{ .title = "C", .width = 8 }, .{ .title = "D", .width = 8 } };
    const rows = [_][]const []const u8{ &.{ "a0", "b0", "c0", "d0" }, &.{ "a1", "b1", "c1", "d1" }, &.{ "a2", "b2", "c2", "d2" } };
    var tv = try prism.TableView.init(arena.allocator(), &cols, &rows);
    var w = try Window.open("verify fix3 subitem", 600, 300); // the system theme: the control's own colours
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tv.control);
    vSettle(&w);
    const tbl = vEntry(&w, .table).?;
    const blue = vInk(&prism.theme.default, &w.sys, .{ .bg = .blue }).bg.?;
    const cell = struct {
        fn at(h: HWND, row: usize, col: i32) RECT {
            var r: RECT = .{ .left = w32.LVIR_BOUNDS, .top = col, .right = 0, .bottom = 0 };
            _ = SendMessageW(h, w32.LVM_GETSUBITEMRECT, row, @bitCast(@intFromPtr(&r)));
            return r;
        }
    }.at;
    const r1 = cell(tbl.hwnd, 1, 1);
    const r2 = cell(tbl.hwnd, 1, 2);
    const r3 = cell(tbl.hwnd, 1, 3);
    const unstyled = vPixel(tbl.hwnd, r1.left - 3, r1.top + 2); // column 0's right edge: the table's own colours
    try testing.expect(unstyled != blue);
    try testing.expectEqual(vInk(&prism.theme.default, &w.sys, .{ .bg = .blue }).bg.?, vPixel(tbl.hwnd, r1.right - 3, r1.top + 2)); // the styled column
    try testing.expectEqual(unstyled, vPixel(tbl.hwnd, r2.right - 3, r2.top + 2)); // the column after it: the control's colours, not B's blue
    try testing.expectEqual(unstyled, vPixel(tbl.hwnd, r3.right - 3, r3.top + 2));
}

test "fix3 native 6 (real Windows): one click (MCN_SELCHANGE then MCN_SELECT) writes the model once; a sync keeps the zoom the user opened" {
    var sig = prism.Signal(u8).init(15);
    var cal = try prism.Calendar.init(2025, 6);
    try cal.bindDay(&sig);
    var w = try Window.open("verify fix3 calendar", 400, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&cal.control);
    const h = vWidget(&w, .calendar);
    // Record (measured): MCM_SETCURSEL with the day the control already selects does not reset the zoom the user opened, so `pushCalendar`
    // needs no guard of its own; the one real fault was the second write below.
    const MCM_SETCURRENTVIEW: UINT = 0x1020;
    const MCM_GETCURRENTVIEW: UINT = 0x1016;
    try testing.expect(SendMessageW(h, MCM_SETCURRENTVIEW, 0, 1) != 0); // MCMV_YEAR
    cal.control.invalidate(.visual);
    w.sync();
    try testing.expectEqual(@as(isize, 1), SendMessageW(h, MCM_GETCURRENTVIEW, 0, 0));
    // A click arrives as MCN_SELCHANGE then MCN_SELECT for the same day: the second writes nothing.
    vCalSet(h, 2025, 6, 20);
    vCalNotify(&w, h, w32.MCN_SELCHANGE, 2025, 6, 20);
    try testing.expectEqual(@as(u8, 20), sig.get());
    cal.control.needs_render = false;
    cal.control.needs_measure = false;
    vCalNotify(&w, h, w32.MCN_SELECT, 2025, 6, 20);
    try testing.expect(!cal.control.needs_render and !cal.control.needs_measure);
}

var v_time_changes: u32 = 0;
var v_time_last: [2]u8 = .{ 0, 0 };
fn vTimeChanged(_: *prism.Control, h: u8, m: u8, _: ?*anyopaque) void {
    v_time_changes += 1;
    v_time_last = .{ h, m };
}

test "fix3 native low (real Windows): a time picker's change sets hour and minute as one model update, one on_change with the final time" {
    v_time_changes = 0;
    var tp = prism.TimePicker.init(9, 30);
    tp.on_change = vTimeChanged;
    var w = try Window.open("verify fix3 time", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tp.control);
    const h = vWidget(&w, .timepicker);
    vPickerSet(h, 2000, 1, 1, 17, 45);
    vPickerNotify(&w, h, w32.GDT_VALID, 2000, 1, 1, 17, 45);
    try testing.expectEqual(@as(u32, 1), v_time_changes); // never the mixed 17:30
    try testing.expectEqual([2]u8{ 17, 45 }, v_time_last);
}

test "fix3 native 7 (real Windows): under a dark theme a popup shell's gaps are the window's colour, not the class's light one" {
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.openThemed("verify fix3 shell erase", 500, 400, &prism.theme.default);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    const f = try VFlyout.create("Go");
    defer f.destroy();
    _ = try layer.push(&f.pop.control, .{ .x = 10, .y = 10, .w = 200, .h = 120 }, null);
    w.sync();
    const shell = w.shellHwndFor(&f.pop.control);
    try testing.expect(shell != null);
    const screen = GetDC(null);
    defer _ = ReleaseDC(null, screen);
    const mem = CreateCompatibleDC(screen);
    defer _ = DeleteDC(mem);
    var bmi = BITMAPINFO{ .bmiHeader = .{ .biWidth = 4, .biHeight = -4 } };
    var bits: ?*anyopaque = null;
    const bmp = CreateDIBSection(mem, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0);
    try testing.expect(bmp != null and bits != null);
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer _ = SelectObject(mem, old);
    @as([*]u32, @ptrCast(@alignCast(bits.?)))[0] = 0x00FFFFFF; // white before the erase
    try testing.expectEqual(@as(LRESULT, 1), SendMessageW(shell, w32.WM_ERASEBKGND, @intFromPtr(mem), 0));
    const want = win32_theme.backgroundRgb(w.paintLook(), &w.sys);
    try testing.expect(want != 0x00FFFFFF);
    try testing.expectEqual(want, @as(u32, @as(*const u32, @ptrCast(@alignCast(bits.?))).*) & 0xFFFFFF);
}

test "fix3 native low: a NumericUpDown's field is themed as an edit (DarkMode_CFD) and its spinner as the Explorer family" {
    var nud = try prism.NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 1 });
    var w = try Window.open("verify fix3 nud theme", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&nud.control);
    const e = vEntry(&w, .numericupdown).?;
    try testing.expectEqualSlices(u16, dm.class_cfd, dm.controlClass(Window.themeKind(e, false)).?);
    try testing.expectEqualSlices(u16, dm.class_explorer, dm.controlClass(Window.themeKind(e, true)).?);
}

test "fix3 native long labels (real Windows): a marked label past the display cap reaches a button, a tab, a toolbar button and the accessible name whole" {
    const xs: [600]u8 = @splat('x');
    const long = "&Save " ++ xs ++ " && more"; // canonical 614 units; stripped "Save xxxx... & more" 612
    var btn = prism.Button.init(long, &.{});
    const pages = [_]prism.TabPage{.{ .title = long, .content = &btn.control }};
    var tc = prism.TabControl.init(&pages);
    tc.control.mnemonics = true;
    var w = try Window.open("verify fix3 long", 600, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    const th = vWidget(&w, .tab);
    var text: [1024]u16 = undefined;
    var item = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = @ptrCast(&text), .cchTextMax = text.len };
    try testing.expect(SendMessageW(th, 0x133C, 0, @bitCast(@intFromPtr(&item))) != 0); // TCM_GETITEMW
    try testing.expectEqual(@as(usize, 614), std.mem.sliceTo(&text, 0).len);
    const bh = vWidget(&w, .button);
    try testing.expect(bh != null);
    try testing.expectEqual(@as(i32, 614), GetWindowTextLengthW(bh));
    // The toolbar's text.
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const toolbar = verifyChild(parent, cls_toolbar, w32.TBSTYLE_FLAT | w32.TBSTYLE_LIST, 1, 200, 30);
    const buttons = [_]*prism.Control{&btn.control};
    try testing.expectEqual(@as(usize, 1), populateToolbar(toolbar, &.{long}, &buttons, 100));
    try testing.expectEqual(@as(LRESULT, 614), SendMessageW(toolbar, w32.TB_GETBUTTONTEXTW, 100, @bitCast(@intFromPtr(&text))));
    // The accessible name a native picker or calendar is given (`setAccessibleName`): the projection's stripped name, whole.
    var cal = try prism.Calendar.init(2025, 6);
    cal.control.name = long;
    cal.control.mnemonics = true;
    var w2 = try Window.open("verify fix3 long name", 600, 400);
    defer {
        w2.close();
        w2.deinit();
    }
    try w2.present(&cal.control);
    const ui = try UiaClient.open();
    defer ui.close();
    var el: ?*com.IUIAutomationElement = null;
    try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, vWidget(&w2, .calendar), &el));
    defer com.release(el.?);
    var name: [2048]u8 = undefined;
    const got = uiaName(el.?, &name);
    var sb: [4096]u8 = undefined;
    try testing.expectEqualStrings(prism.mnemonic.stripInto(&sb, long), got);
}

/// Width of item `i` of a toolbar (`TB_GETITEMRECT`) or a tab strip (`TCM_GETITEMRECT`).
fn vItemWidth(h: HWND, msg: UINT, i: usize) i32 {
    var r: RECT = undefined;
    _ = SendMessageW(h, msg, i, @bitCast(@intFromPtr(&r)));
    return r.right - r.left;
}

test "M5 record: ToolbarWindow32 parses '&' (a marked button is as wide as the stripped text), so does the tab strip, the status bar does not, a fresh window's UI state shows accelerators" {
    const parent = verifyMakeParent();
    try testing.expect(parent != null);
    defer _ = DestroyWindow(parent);
    const TB_GETITEMRECT: UINT = 0x041D;
    const TCM_GETITEMRECT: UINT = 0x130A;
    const WM_QUERYUISTATE: UINT = 0x0129;
    // Toolbar: three buttons, raw text. "&Open" (parsed: 4 glyphs) against "Open" and against "&&&&&&Open" (a literal '&&&&&&' would be wide).
    const names = [_][]const u8{ "WWWW", "&WWWW", "&&&&&&&&WWWW" };
    var tw: [3]i32 = undefined;
    for (names, 0..) |nm, i| { // one toolbar per name: a toolbar sizes every button to its widest text
        const tb = verifyChild(parent, cls_toolbar, w32.TBSTYLE_LIST | w32.TBSTYLE_FLAT, 10 + i, 380, 40);
        try testing.expect(tb != null);
        _ = SendMessageW(tb, w32.TB_BUTTONSTRUCTSIZE, @sizeOf(TBBUTTON), 0);
        var buf: [32]u16 = undefined;
        _ = wide_mod.toWideOrEmpty(&buf, nm);
        var btn = [1]TBBUTTON{.{ .idCommand = 100, .iString = @bitCast(@intFromPtr(&buf)) }};
        _ = SendMessageW(tb, w32.TB_ADDBUTTONSW, 1, @bitCast(@intFromPtr(&btn)));
        tw[i] = vItemWidth(tb, TB_GETITEMRECT, 0);
    }
    const t0 = tw[0];
    const t1 = tw[1];
    const t2 = tw[2];
    std.debug.print("RECORD toolbar widths: WWWW={d} &WWWW={d} &&&&&&&&WWWW={d}\n", .{ t0, t1, t2 });
    try testing.expectEqual(t0, t1); // '&' consumed as a prefix
    try testing.expect(t2 > t0); // '&&&&&&' is three literal '&'
    // Tab strip: the same three titles.
    const tab = verifyChild(parent, cls_tab, 0, 2, 380, 120);
    try testing.expect(tab != null);
    for (names, 0..) |nm, i| { // raw text, straight to the strip
        var tb16: [64]u16 = undefined;
        var it = TCITEMW{ .mask = w32.TCIF_TEXT, .pszText = toWideOrEmptyMut(&tb16, nm) };
        _ = SendMessageW(tab, w32.TCM_INSERTITEMW, i, @bitCast(@intFromPtr(&it)));
    }
    const s0 = vItemWidth(tab, TCM_GETITEMRECT, 0);
    const s1 = vItemWidth(tab, TCM_GETITEMRECT, 1);
    const s2 = vItemWidth(tab, TCM_GETITEMRECT, 2);
    std.debug.print("RECORD tab widths: WWWW={d} &WWWW={d} &&&&&&&&WWWW={d}\n", .{ s0, s1, s2 });
    try testing.expect(s1 == s0 and s2 > s0);
    // The status bar: one part holding the raw text.
    var ink_sb: [3]i32 = undefined;
    for ([_][]const u8{ "WWWW", "&WWWW", "&&&&&&&&&&&&WWWW" }, 0..) |txt, i| {
        const sb = verifyChild(parent, cls_status, 0, 30 + i, 380, 24);
        defer _ = DestroyWindow(sb); // one bar at a time: stacked bars would paint over each other's capture
        var parts = [1]i32{-1};
        _ = SendMessageW(sb, w32.SB_SETPARTS, 1, @bitCast(@intFromPtr(&parts)));
        var buf: [16]u16 = undefined;
        _ = wide_mod.toWideOrEmpty(&buf, txt);
        _ = SendMessageW(sb, w32.SB_SETTEXTW, 0, @bitCast(@intFromPtr(&buf)));
        vPump(150);
        verifyForcePaint(sb);
        const sp = (try vInkSpan(sb, .{ .left = 3, .top = 4, .right = 200, .bottom = 20 })) orelse {
            ink_sb[i] = -1;
            continue;
        };
        ink_sb[i] = sp.max_x - sp.min_x;
    }
    std.debug.print("RECORD status bar ink span: WWWW={d} &WWWW={d} &&&&&&&&&&&&WWWW={d}\n", .{ ink_sb[0], ink_sb[1], ink_sb[2] });
    // A capture that painted nothing (-1: a headless paint that did not land) proves nothing; one that did shows the bar parses '&' too.
    if (ink_sb[0] > 0 and ink_sb[1] > 0 and ink_sb[2] > 0) try testing.expect(ink_sb[1] > ink_sb[0] and ink_sb[2] > ink_sb[1]); // each '&' is a drawn glyph
    // UI state of a realized button.
    const b = verifyChild(parent, cls_button, w32.BS_PUSHBUTTON, 3, 80, 24);
    const ui: usize = @bitCast(SendMessageW(b, WM_QUERYUISTATE, 0, 0));
    std.debug.print("RECORD WM_QUERYUISTATE(button)=0x{x} (UISF_HIDEACCEL=0x2)\n", .{ui});
    try testing.expect(ui & 0x2 == 0);
}

test "M5: a native toolbar button holds the canonical text: marked '&x' as is, '&&' kept, a cleared flag doubles" {
    var open = prism.Button.init("&Open", &.{});
    var amp = prism.Button.init("Q&&A", &.{});
    var lit = prism.Button.init("R&D", &.{});
    lit.control.mnemonics = false;
    var kids = [_]*prism.Control{ &open.control, &amp.control, &lit.control };
    var bar = prism.ToolBar.init(&kids);
    var w = try Window.open("verify m5 toolbar", 400, 200);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&bar.control);
    const th = vWidget(&w, .toolbar);
    try testing.expect(th != null);
    const want = [_][]const u8{ "&Open", "Q&&A", "R&&D" };
    for (want, 0..) |wt, i| {
        var text: [32]u16 = undefined;
        var id: usize = 0;
        for (w.widgets[0..w.n_widgets], 0..) |e, k| if (e.hwnd == th and e.control == kids[i]) {
            id = k + 1;
        };
        try testing.expect(id != 0);
        const len: usize = @intCast(SendMessageW(th, w32.TB_GETBUTTONTEXTW, id, @bitCast(@intFromPtr(&text))));
        var narrow: [32]u8 = undefined;
        for (text[0..len], 0..) |c, j| narrow[j] = @intCast(c);
        try testing.expectEqualStrings(wt, narrow[0..len]);
    }
}

test "M5: a checkbox's and a radio's label changed at runtime is pushed by sync, canonical" {
    var sig = @import("prism").Signal(usize).init(0);
    var cb = prism.Checkbox.init("Old", false);
    var rb = prism.RadioButton.init("Old too", 0, &sig);
    var kids = [_]*prism.Control{ &cb.control, &rb.control };
    var stack = prism.StackPanel.init(&kids);
    var w = try Window.open("verify m5 relabel", 400, 200);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    var buf: [64]u8 = undefined;
    cb.label = "&New check";
    cb.control.needs_render = true;
    rb.label = "R&&D radio";
    rb.control.needs_render = true;
    w.sync();
    try testing.expectEqualStrings("&New check", vText(verifyLabelHwnd(&w, &cb.control), &buf));
    try testing.expectEqualStrings("R&&D radio", vText(verifyLabelHwnd(&w, &rb.control), &buf));
    cb.control.mnemonics = false;
    cb.control.needs_render = true;
    w.sync();
    try testing.expectEqualStrings("&&New check", vText(verifyLabelHwnd(&w, &cb.control), &buf));
}

var v_alt_keys: u32 = 0;
fn vAltKey(_: *prism.Control, ks: prism.Keystroke) bool {
    if (prism.mnemonic_router.chordChar(ks) == 'x') {
        v_alt_keys += 1;
        return true;
    }
    return false;
}

test "M5: Alt+letter is offered to the ring's focused control first (step 2a); a decline falls to the router" {
    v_btn_clicks = 0;
    v_alt_keys = 0;
    var btn = prism.Button.init("E&xit", &.{.{ .verb = .invoke, .handler = vBtnClicked }});
    var island = prism.TextBlock.init("island");
    island.control.on_keystroke = vAltKey;
    var kids = [_]*prism.Control{ &btn.control, &island.control };
    var stack = prism.StackPanel.init(&kids);
    var ring_items = [_]*prism.Control{ &island.control, &btn.control };
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify m5 step2a", 400, 200);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&stack.control);
    w.setFocusRing(&ring);
    _ = SetFocus(w.hwnd);
    try testing.expect(GetFocus() == w.hwnd);
    try testing.expect(w.mnemonic('x')); // the focused control took it
    try testing.expectEqual(@as(u32, 1), v_alt_keys);
    try testing.expectEqual(@as(u32, 0), v_btn_clicks); // the button's own mnemonic did not run
    try testing.expect(w.mnemonic('e') == false); // declined by the control, nothing marks 'e'
    island.control.on_keystroke = null;
    try testing.expect(w.mnemonic('x')); // no control use: the router clicks the button
    try testing.expectEqual(@as(u32, 1), v_btn_clicks);
}

test "M5: a model-side tab change (a bound Signal) moves the native strip and swaps the page on sync" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    const pages = [_]prism.TabPage{ .{ .title = "One", .content = &a.control }, .{ .title = "Two", .content = &b.control } };
    var sel = @import("prism").Signal(usize).init(0);
    var tc = prism.TabControl.init(&pages);
    try tc.bindSelected(&sel);
    var w = try Window.open("verify m5 tabsync", 400, 300);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&tc.control);
    const th = vWidget(&w, .tab);
    try testing.expect(th != null);
    try testing.expectEqual(@as(isize, 0), SendMessageW(th, w32.TCM_GETCURSEL, 0, 0));
    sel.set(1);
    w.sync();
    try testing.expectEqual(@as(isize, 1), SendMessageW(vWidget(&w, .tab), w32.TCM_GETCURSEL, 0, 0));
    try testing.expectEqual(@as(isize, 1), SendMessageW(vWidget(&w, .tab), w32.TCM_GETCURSEL, 0, 0));
    sel.set(0);
    w.sync();
    try testing.expectEqual(@as(isize, 0), SendMessageW(vWidget(&w, .tab), w32.TCM_GETCURSEL, 0, 0));
}

// ── W2 (01M9V871R): the per-control matrix on the real desktop ───────────────────────────────────────

extern "gdi32" fn GetPixel(HDC, i32, i32) callconv(.winapi) DWORD;
extern "kernel32" fn CreateFileW([*:0]const u16, DWORD, DWORD, ?*anyopaque, DWORD, DWORD, ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn WriteFile(?*anyopaque, [*]const u8, DWORD, *DWORD, ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(?*anyopaque) callconv(.winapi) BOOL;

/// Where a probe saves its captures (`PRISM_W2_SHOT=<prefix>`), or null: no file is written unless the env var is set.
fn vShotPrefix(buf: []u8) ?[]const u8 {
    var wbuf: [260]u16 = undefined;
    const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("PRISM_W2_SHOT"), &wbuf, wbuf.len);
    if (n == 0 or n >= wbuf.len) return null;
    const len = std.unicode.utf16LeToUtf8(buf, wbuf[0..n]) catch return null;
    return buf[0..len];
}

/// A 32-bit top-down BMP of `px` (`0x00RRGGBB`): a probe's picture of what the OS drew, for a person to look at.
fn vSaveBmp(path: []const u8, px: []const u32, w_px: i32) void {
    var wpath: [300]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wpath, path) catch return;
    wpath[n] = 0;
    const f = CreateFileW(@ptrCast(&wpath), 0x40000000, 0, null, 2, 0x80, null);
    if (f == null or @intFromPtr(f) == std.math.maxInt(usize)) return;
    defer _ = CloseHandle(f);
    const h_px: i32 = @intCast(px.len / @as(usize, @intCast(w_px)));
    var hdr: [54]u8 = @splat(0);
    hdr[0] = 'B';
    hdr[1] = 'M';
    std.mem.writeInt(u32, hdr[2..6], @intCast(54 + px.len * 4), .little);
    std.mem.writeInt(u32, hdr[10..14], 54, .little);
    std.mem.writeInt(u32, hdr[14..18], 40, .little);
    std.mem.writeInt(i32, hdr[18..22], w_px, .little);
    std.mem.writeInt(i32, hdr[22..26], -h_px, .little);
    std.mem.writeInt(u16, hdr[26..28], 1, .little);
    std.mem.writeInt(u16, hdr[28..30], 32, .little);
    var wrote: DWORD = 0;
    _ = WriteFile(f, &hdr, 54, &wrote, null);
    _ = WriteFile(f, @ptrCast(px.ptr), @intCast(px.len * 4), &wrote, null);
}

extern "user32" fn GetWindowDC(HWND) callconv(.winapi) HDC;
extern "gdi32" fn BitBlt(HDC, i32, i32, i32, i32, HDC, i32, i32, DWORD) callconv(.winapi) BOOL;

/// Lay every visible descendant of `parent` over the bitmap `mem` at its place (client px of `top`), reading each from its OWN device context:
/// what the control painted for itself. (A top-level `PrintWindow` takes a STATIC through `WM_PRINTCLIENT`, which does not draw what the screen
/// shows, so the picture of a window is its own paint with every child's laid over it.)
fn vLayerChildren(mem: HDC, top: HWND, parent: HWND, origin: POINT) void {
    var h = GetWindow(parent, w32.GW_CHILD);
    // GW_CHILD is the top of the z-order; paint bottom-up.
    var last: HWND = null;
    while (h != null) : (h = GetWindow(h, w32.GW_HWNDNEXT)) last = h;
    h = last;
    while (h != null) : (h = GetWindow(h, w32.GW_HWNDPREV)) {
        if (IsWindowVisible(h) == 0) continue;
        var r: RECT = undefined;
        _ = GetWindowRect(h, &r);
        const dc = GetWindowDC(h);
        if (dc != null) {
            _ = BitBlt(mem, r.left - origin.x, r.top - origin.y, r.right - r.left, r.bottom - r.top, dc, 0, 0, 0x00CC0020);
            _ = ReleaseDC(h, dc);
        }
        vLayerChildren(mem, top, h, origin);
    }
}

/// The window's client as its own controls painted it, saved as `<PRISM_W2_SHOT><name>.bmp` when that is set.
fn vShot(w: *Window, name: []const u8) !void {
    var prefix_buf: [200]u8 = undefined;
    const prefix = vShotPrefix(&prefix_buf) orelse return;
    var path_buf: [300]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}{s}.bmp", .{ prefix, name }) catch return;
    vRepaint(w.hwnd);
    vPump(250);
    vRepaint(w.hwnd);
    var cw: i32 = 0;
    const px = try vComposeClient(testing.allocator, w.hwnd, &cw);
    defer testing.allocator.free(px);
    vSaveBmp(path, px, cw);
}

/// The client area of `top` as its controls paint themselves: its own paint, each visible descendant's device context over it, `0x00RRGGBB`.
fn vComposeClient(alloc: std.mem.Allocator, top: HWND, w_out: *i32) ![]u32 {
    var cr: RECT = undefined;
    _ = GetClientRect(top, &cr);
    const cw = cr.right - cr.left;
    const ch = cr.bottom - cr.top;
    if (cw <= 0 or ch <= 0) return error.EmptyClient;
    const screen = GetDC(null);
    defer _ = ReleaseDC(null, screen);
    const mem = CreateCompatibleDC(screen);
    defer _ = DeleteDC(mem);
    var bmi = BITMAPINFO{ .bmiHeader = .{ .biWidth = cw, .biHeight = -ch } };
    var bits: ?*anyopaque = null;
    const bmp = CreateDIBSection(mem, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0);
    if (bmp == null or bits == null) return error.NoBitmap;
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer _ = SelectObject(mem, old);
    if (PrintWindow(top, mem, w32.PW_CLIENTONLY | w32.PW_RENDERFULLCONTENT) == 0) return error.PrintWindowFailed;
    var origin = POINT{ .x = 0, .y = 0 };
    _ = ClientToScreen(top, &origin);
    vLayerChildren(mem, top, top, origin);
    const src: [*]const u32 = @ptrCast(@alignCast(bits.?));
    w_out.* = cw;
    return alloc.dupe(u32, src[0..@intCast(cw * ch)]);
}

const Matrix2 = struct {
    arena: std.heap.ArenaAllocator,
    // text-ish
    label: prism.TextBlock = undefined,
    button: prism.Button = undefined,
    check: prism.Checkbox = undefined,
    sig: prism.Signal(usize) = undefined,
    radio: prism.RadioButton = undefined,
    edit: prism.TextInput = undefined,
    combo: prism.ComboBox = undefined,
    slider: prism.Slider = undefined,
    progress: prism.ProgressBar = undefined,
    nud: prism.NumericUpDown = undefined,
    gb_inner: prism.TextBlock = undefined,
    group: prism.GroupBox = undefined,
    kids_a: [10]*prism.Control = undefined,
    stack_a: prism.StackPanel = undefined,
    // list-ish
    list: prism.List = undefined,
    area: prism.TextArea = undefined,
    tree_kids: [2]prism.TreeNode = undefined,
    tree_roots: [2]prism.TreeNode = undefined,
    tree: prism.TreeView = undefined,
    table: prism.TableView = undefined,
    page_a: prism.TextBlock = undefined,
    tab_pages: [1]prism.TabPage = undefined,
    tab: prism.TabControl = undefined,
    tb_btn: prism.Button = undefined,
    tool_kids: [1]*prism.Control = undefined,
    toolbar: prism.ToolBar = undefined,
    status: prism.StatusBar = undefined,
    kids_b: [8]*prism.Control = undefined,
    stack_b: prism.StackPanel = undefined,

    const combo_items = [_][]const u8{ "Apples", "Oranges" };
    const list_items = [_][]const u8{ "alpha", "beta", "gamma" };
    const pages_store: [1][]const u8 = .{"One"};
    const panes = [_][]const u8{ "Ready", "Ln 1" };
    const cols = [_]prism.Column{ .{ .title = "Name", .width = 10 }, .{ .title = "Size", .width = 8 } };
    const rows = [_][]const []const u8{ &.{ "one", "1" }, &.{ "two", "2" }, &.{ "three", "3" } };

    fn build(m: *Matrix2) !void {
        const a = m.arena.allocator();
        m.label = prism.TextBlock.init("A label (STATIC)");
        m.button = prism.Button.init("Push button", &.{});
        m.check = prism.Checkbox.init("A check box", true);
        m.sig = prism.Signal(usize).init(0);
        m.radio = prism.RadioButton.init("A radio button", 0, &m.sig);
        m.edit = prism.TextInput.init();
        m.combo = prism.ComboBox.initNamed("combo", &combo_items);
        m.slider = try prism.Slider.initRange(0, 10, 1, 4);
        m.progress = prism.ProgressBar.init("progress");
        m.progress.setValue(0.6);
        m.nud = try prism.NumericUpDown.initRange(0, 50, 1, 7);
        m.gb_inner = prism.TextBlock.init("inside a group");
        m.group = prism.GroupBox.init("A group box", &m.gb_inner.control);
        m.kids_a = .{ &m.label.control, &m.button.control, &m.check.control, &m.radio.control, &m.edit.control, &m.combo.control, &m.slider.control, &m.progress.control, &m.nud.control, &m.group.control };
        m.stack_a = prism.StackPanel.init(&m.kids_a);

        m.list = try prism.List.init(a, &list_items);
        m.area = prism.TextArea.init();
        try m.area.setText("line one\nline two\nline three\nline four\nline five\nline six\nline seven");
        m.tree_kids = .{ .{ .label = "child 1" }, .{ .label = "child 2" } };
        m.tree_roots = .{ .{ .label = "Root A", .children = &m.tree_kids, .expanded = true }, .{ .label = "Root B" } };
        m.tree = try prism.TreeView.init(a, &m.tree_roots);
        m.table = try prism.TableView.init(a, &cols, &rows);
        m.page_a = prism.TextBlock.init("page one");
        m.tab_pages = .{.{ .title = "One", .content = &m.page_a.control }};
        m.tab = prism.TabControl.init(&m.tab_pages);
        m.tb_btn = prism.Button.init("Tool", &.{});
        m.tool_kids = .{&m.tb_btn.control};
        m.toolbar = prism.ToolBar.init(&m.tool_kids);
        m.status = prism.StatusBar.init(&panes);
        m.kids_b = .{ &m.list.control, &m.area.control, &m.tree.control, &m.table.control, &m.tab.control, &m.toolbar.control, &m.status.control, &m.status.control };
        m.stack_b = prism.StackPanel.init(m.kids_b[0..7]);
    }

    fn styleAll(m: *Matrix2, st: prism.Style) void {
        for (m.kids_a) |c| c.style = st;
        for (m.kids_b[0..7]) |c| c.style = st;
        m.gb_inner.control.style = st;
        m.page_a.control.style = st;
        m.tb_btn.control.style = st;
    }
};

fn vMatrixRun(tag: []const u8, theme: ?*const prism.Theme, st: prism.Style) !void {
    defer test_host_colors = null;
    test_host_colors = null;
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    m.styleAll(st);
    for ([_]struct { name: []const u8, root: *prism.Control }{ .{ .name = "A", .root = &m.stack_a.control }, .{ .name = "B", .root = &m.stack_b.control } }) |pass| {
        var w = try Window.openThemed("W2 matrix", 480, 520, theme);
        defer {
            w.close();
            w.deinit();
        }
        try w.present(pass.root);
        var nb: [64]u8 = undefined;
        try vShot(&w, try std.fmt.bufPrint(&nb, "{s}-{s}", .{ tag, pass.name }));
    }
}

/// A pixel of what `h` painted for itself (its own device context), `0x00RRGGBB`.
fn vPixel(h: HWND, x: i32, y: i32) u32 {
    const dc = GetDC(h);
    defer _ = ReleaseDC(h, dc);
    return win32_theme.rgbFromColorref(GetPixel(dc, x, y));
}

/// Does `h` show a pixel near `want` (`0x00RRGGBB`, each channel within `tol`) inside `r` (client px)? Text is antialiased: a glyph's core is the colour,
/// its edge a blend, so the test is for a pixel that is the colour, not for all of them.
fn vShows(h: HWND, r: RECT, want: u32, tol: i32) bool {
    const dc = GetDC(h);
    defer _ = ReleaseDC(h, dc);
    var y = r.top;
    while (y < r.bottom) : (y += 1) {
        var x = r.left;
        while (x < r.right) : (x += 1) {
            const c = win32_theme.rgbFromColorref(GetPixel(dc, x, y));
            if (@abs(@as(i32, @intCast(c >> 16 & 0xFF)) - @as(i32, @intCast(want >> 16 & 0xFF))) <= tol and
                @abs(@as(i32, @intCast(c >> 8 & 0xFF)) - @as(i32, @intCast(want >> 8 & 0xFF))) <= tol and
                @abs(@as(i32, @intCast(c & 0xFF)) - @as(i32, @intCast(want & 0xFF))) <= tol) return true;
        }
    }
    return false;
}

fn vClientRect(h: HWND) RECT {
    var r: RECT = undefined;
    _ = GetClientRect(h, &r);
    return r;
}

fn vEntry(w: *Window, kind: prism.WidgetKind) ?WidgetEntry {
    for (w.widgets[0..w.n_widgets]) |e| if (e.kind == kind) return e;
    return null;
}

/// The colour a `Color` token paints as under `theme` on `sys`, `0x00RRGGBB`: what the hooks are expected to hand a control.
fn vInk(theme: *const prism.Theme, sys: *const prism.SystemColors, st: prism.Style) win32_theme.Ink {
    return win32_theme.inkFor(theme, sys, st);
}

fn vSettle(w: *Window) void {
    vRepaint(w.hwnd);
    vPump(120);
    for (w.widgets[0..w.n_widgets]) |e| vRepaint(e.hwnd);
    vPump(60);
}

extern "uxtheme" fn GetWindowTheme(HWND) callconv(.winapi) ?*anyopaque;
extern "user32" fn SetEnvironmentVariableW([*:0]const u16, ?[*:0]const u16) callconv(.winapi) BOOL;

const MatrixHalf = enum { a, b };

/// Open a window on the matrix's text-ish half under `theme`, with `st` on every control, and settle it.
fn vOpenMatrix(m: *Matrix2, theme: ?*const prism.Theme, st: prism.Style, which: MatrixHalf) !Window {
    m.styleAll(st);
    var w = try Window.openThemed("W2 verify", 480, 520, theme);
    errdefer {
        w.close();
        w.deinit();
    }
    try w.present(if (which == .a) &m.stack_a.control else &m.stack_b.control);
    vSettle(&w);
    return w;
}

test "W2 (real Windows): no realized child is owner-drawn, under a dark theme, a light one, the system theme and a style" {
    for ([_]struct { t: ?*const prism.Theme, st: prism.Style }{
        .{ .t = &prism.theme.default, .st = .{} },
        .{ .t = &prism.theme.light, .st = .{} },
        .{ .t = null, .st = .{} },
        .{ .t = null, .st = .{ .fg = .red, .bg = .blue } },
    }) |look| {
        var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
        defer m.arena.deinit();
        try m.build();
        for ([_]MatrixHalf{ .a, .b }) |which| {
            var w = try vOpenMatrix(&m, look.t, look.st, which);
            defer {
                w.close();
                w.deinit();
            }
            var seen: usize = 0;
            for (w.widgets[0..w.n_widgets]) |e| {
                if (e.owner_draw) continue; // a prism island is its own window class, not a native control
                var cls_buf: [64]u16 = undefined;
                const cls = vWinClass(e.hwnd, &cls_buf);
                const style: u32 = @truncate(@as(usize, @bitCast(GetWindowLongPtrW(e.hwnd, w32.GWL_STYLE))));
                const is = struct {
                    fn named(got: []const u16, comptime want: []const u8) bool {
                        return std.mem.eql(u16, got, std.unicode.utf8ToUtf16LeStringLiteral(want));
                    }
                };
                if (is.named(cls, "Button")) try testing.expect(style & 0xF != w32.BS_OWNERDRAW);
                if (is.named(cls, "ListBox")) try testing.expectEqual(@as(u32, 0), style & 0x30); // LBS_OWNERDRAWFIXED | LBS_OWNERDRAWVARIABLE
                if (is.named(cls, "ComboBox")) try testing.expectEqual(@as(u32, 0), style & 0x30); // CBS_OWNERDRAWFIXED | CBS_OWNERDRAWVARIABLE
                if (is.named(cls, "SysTabControl32")) try testing.expectEqual(@as(u32, 0), style & 0x2000); // TCS_OWNERDRAWFIXED
                if (is.named(cls, "Static")) try testing.expect(style & 0x1F != 0xD); // SS_OWNERDRAW
                seen += 1;
            }
            try testing.expect(seen >= 7);
            // A push button is a plain BS_PUSHBUTTON (or BS_DEFPUSHBUTTON), whatever the window's theme.
            const bw = vWidget(&w, .button);
            if (bw != null) try testing.expect(@as(u32, @truncate(@as(usize, @bitCast(GetWindowLongPtrW(bw, w32.GWL_STYLE))))) & 0xF <= 1);
        }
    }
}

test "W2 (real Windows): the hooks reach the paint: a label, an edit and a list box take a set theme, a style over the system theme, and nothing under the OS's own" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    // A set theme: black field, green ink.
    {
        var w = try vOpenMatrix(&m, &prism.theme.default, .{}, .a);
        defer {
            w.close();
            w.deinit();
        }
        const want = vInk(&prism.theme.default, &w.sys, .{});
        for ([_]prism.WidgetKind{ .label, .edit, .numericupdown }) |k| {
            const e = vEntry(&w, k).?;
            try testing.expectEqual(want.bg.?, vPixel(e.hwnd, 2, 2));
        }
        const lbl = vEntry(&w, .label).?;
        try testing.expect(vShows(lbl.hwnd, vClientRect(lbl.hwnd), want.fg.?, 10)); // the glyphs
    }
    // A style over the system theme: only its fields; here both.
    {
        var w = try vOpenMatrix(&m, null, .{ .fg = .red, .bg = .blue }, .a);
        defer {
            w.close();
            w.deinit();
        }
        const want = vInk(&w.theme, &w.sys, .{ .fg = .red, .bg = .blue });
        const lbl = vEntry(&w, .label).?;
        try testing.expectEqual(want.bg.?, vPixel(lbl.hwnd, 2, 2));
        try testing.expect(vShows(lbl.hwnd, vClientRect(lbl.hwnd), want.fg.?, 10));
        const ed = vEntry(&w, .edit).?;
        try testing.expectEqual(want.bg.?, vPixel(ed.hwnd, 4, 4));
    }
    // High contrast (emulated: the window reads the host colours from a stand-in): every hook is silent, the OS's own colours show.
    {
        defer test_host_colors = null;
        var hc = prism.theme.classic_system_colors;
        hc.high_contrast = true;
        test_host_colors = hc;
        var w = try vOpenMatrix(&m, &prism.theme.default, .{ .fg = .red, .bg = .blue }, .a);
        defer {
            w.close();
            w.deinit();
        }
        const lbl = vEntry(&w, .label).?;
        try testing.expectEqual(win32_theme.rgbFromColorref(GetSysColor(@intCast(w32.COLOR_BTNFACE))), vPixel(lbl.hwnd, 2, 2));
        const cb = vEntry(&w, .checkbox).?;
        try testing.expect(!cb.classic); // high contrast keeps the visual style
        try testing.expect(GetWindowTheme(cb.hwnd) != null);
    }
}

test "W2 (real Windows): LVM_GETTEXTCOLOR / TVM_GETTEXTCOLOR read back what the look hands a table and a tree" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    // A set theme.
    {
        var w = try vOpenMatrix(&m, &prism.theme.default, .{}, .b);
        defer {
            w.close();
            w.deinit();
        }
        const want = vInk(&prism.theme.default, &w.sys, .{});
        const tbl = vEntry(&w, .table).?;
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.fg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tbl.hwnd, w32.LVM_GETTEXTCOLOR, 0, 0))))));
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.bg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tbl.hwnd, w32.LVM_GETBKCOLOR, 0, 0))))));
        const tree = vEntry(&w, .tree).?;
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.fg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tree.hwnd, w32.TVM_GETTEXTCOLOR, 0, 0))))));
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.bg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tree.hwnd, w32.TVM_GETBKCOLOR, 0, 0))))));
    }
    // A style (here, the system theme, so only its fields), then back: setting a new theme re-applies, and the system theme gives the OS's own.
    {
        var w = try vOpenMatrix(&m, null, .{ .fg = .red }, .b);
        defer {
            w.close();
            w.deinit();
        }
        const want = vInk(&w.theme, &w.sys, .{ .fg = .red });
        const tbl = vEntry(&w, .table).?;
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.fg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tbl.hwnd, w32.LVM_GETTEXTCOLOR, 0, 0))))));
        // The window changes its look: the colours follow without a re-realize.
        w.setTheme(&prism.theme.light);
        const lit = vInk(&prism.theme.light, &w.sys, .{ .fg = .red });
        try testing.expectEqual(win32_theme.colorrefFromRgb(lit.bg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tbl.hwnd, w32.LVM_GETBKCOLOR, 0, 0))))));
        m.styleAll(.{});
        w.systemColorsChanged();
        w.setTheme(&prism.theme.system);
        // The system theme on a light OS hands nothing (the OS's own text colour); on a dark one, the dark set.
        const sys_ink = vInk(&prism.theme.system, &w.sys, .{});
        const expect_fg = if (sys_ink.fg) |f| win32_theme.colorrefFromRgb(f) else GetSysColor(w32.COLOR_WINDOWTEXT);
        try testing.expectEqual(expect_fg, @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tbl.hwnd, w32.LVM_GETTEXTCOLOR, 0, 0))))));
    }
}

/// What the table-row test saw of one control: the pixel at (x, y) of its own paint.
fn vLumaAt(h: HWND, x: i32, y: i32) u32 {
    return vLuma(vPixel(h, x, y));
}

test "W2 (real Windows): the classic lever: a check box, radio, group box, trackbar and progress bar leave the visual style under a dark theme or a style colour, and keep it on a light unstyled window" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    const kinds = [_]prism.WidgetKind{ .checkbox, .radio, .group, .slider, .progress };
    // Dark theme: all five unthemed.
    {
        var w = try vOpenMatrix(&m, &prism.theme.default, .{}, .a);
        defer {
            w.close();
            w.deinit();
        }
        for (kinds) |k| try testing.expect(vEntry(&w, k).?.classic);
        for ([_]prism.WidgetKind{ .checkbox, .group, .slider }) |k| try testing.expect(GetWindowTheme(vEntry(&w, k).?.hwnd) == null);
        // The text of an unthemed radio button and check box is the look's ink: the green the visual style would have refused.
        const ink = vInk(&prism.theme.default, &w.sys, .{}).fg.?;
        for ([_]prism.WidgetKind{ .radio, .checkbox }) |k| {
            const e = vEntry(&w, k).?;
            try testing.expect(vShows(e.hwnd, vClientRect(e.hwnd), ink, 10));
        }
        // The progress bar took the look's colours: bar = fg, track = bg.
        const want = vInk(&prism.theme.default, &w.sys, .{});
        const pb = vEntry(&w, .progress).?;
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.fg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(pb.hwnd, 0x040F, 0, 0)))))); // PBM_GETBARCOLOR
        try testing.expectEqual(win32_theme.colorrefFromRgb(want.bg.?), @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(pb.hwnd, 0x040E, 0, 0)))))); // PBM_GETBKCOLOR
        // The trackbar's background is the look's (the hook answers its WM_CTLCOLORSTATIC once it has no visual style).
        const sl = vEntry(&w, .slider).?;
        try testing.expectEqual(want.bg.?, vPixel(sl.hwnd, 2, 2));
        // Back to a light theme with a light scheme: the visual style returns, live.
        w.setTheme(&prism.theme.light);
        vSettle(&w);
        for (kinds) |k| {
            const e = vEntry(&w, k).?;
            try testing.expect(!e.classic or k == .checkbox or k == .radio or k == .group);
        }
        try testing.expect(GetWindowTheme(vEntry(&w, .slider).?.hwnd) != null);
        // (A progress bar keeps no theme handle `GetWindowTheme` can see in either state: its colours going back to the system's say it.)
        const pb2 = vEntry(&w, .progress).?;
        try testing.expectEqual(w32.CLR_DEFAULT, @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(pb2.hwnd, 0x040F, 0, 0))))));
    }
    // A light theme from the start: the same two keep the visual style, a check box too (black on the window's own colour is what it draws).
    {
        var w = try vOpenMatrix(&m, &prism.theme.light, .{}, .a);
        defer {
            w.close();
            w.deinit();
        }
        for (kinds) |k| try testing.expect(!vEntry(&w, k).?.classic);
        for ([_]prism.WidgetKind{ .checkbox, .group, .slider }) |k| try testing.expect(GetWindowTheme(vEntry(&w, k).?.hwnd) != null); // (a radio button keeps none `GetWindowTheme` can see)
    }
    // A style colour over the system theme on a light OS would unstyle them; on this dark one the system set is dark already, so every one is.
    {
        var w = try vOpenMatrix(&m, null, .{ .fg = .red, .bg = .blue }, .a);
        defer {
            w.close();
            w.deinit();
        }
        for ([_]prism.WidgetKind{ .checkbox, .radio, .group }) |k| try testing.expect(GetWindowTheme(vEntry(&w, k).?.hwnd) == null);
        try testing.expect(vEntry(&w, .progress).?.classic);
    }
}

test "W2 (real Windows): a styled table row and column take their colours through the custom draw, the OS draws the rest and the selected row stays the OS's" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    const Pick = struct {
        fn third(_: *const prism.TableView, row: prism.DataRow, _: ?*anyopaque) prism.Style {
            return if (row.index() == 2) .{ .fg = .red } else .{};
        }
    };
    m.table.row_style = Pick.third;
    const cols = [_]prism.Column{ .{ .title = "Name", .width = 10 }, .{ .title = "Size", .width = 8, .style = .{ .bg = .blue } } };
    m.table.columns = &cols;
    var w = try vOpenMatrix(&m, &prism.theme.light, .{}, .b);
    defer {
        w.close();
        w.deinit();
    }
    // Light theme (white bg, black fg) except where styled. Row 0 is the cursor row: selected, so the OS's own colours.
    const tbl = vEntry(&w, .table).?;
    const red = vInk(&prism.theme.light, &w.sys, .{ .fg = .red }).fg.?;
    const blue = vInk(&prism.theme.light, &w.sys, .{ .bg = .blue }).bg.?;
    const base_bg = vInk(&prism.theme.light, &w.sys, .{}).bg.?;
    var r: RECT = .{ .left = w32.LVIR_BOUNDS, .top = 1, .right = 0, .bottom = 0 }; // row 1, column 1
    try testing.expect(SendMessageW(tbl.hwnd, w32.LVM_GETSUBITEMRECT, 1, @bitCast(@intFromPtr(&r))) != 0);
    // Column 1, row 1 (not selected, not the styled row): the column's blue behind its text, away from the glyphs.
    try testing.expectEqual(blue, vPixel(tbl.hwnd, r.right - 3, r.top + 2));
    // Column 0 of the same row, just left of column 1: the table's own (white) background.
    try testing.expectEqual(base_bg, vPixel(tbl.hwnd, r.left - 3, r.top + 2));
    // The third row's glyphs are red, in column 0 and column 1.
    var r2: RECT = .{ .left = w32.LVIR_BOUNDS, .top = 0, .right = 0, .bottom = 0 };
    try testing.expect(SendMessageW(tbl.hwnd, w32.LVM_GETSUBITEMRECT, 2, @bitCast(@intFromPtr(&r2))) != 0);
    try testing.expect(vShows(tbl.hwnd, r2, red, 40));
    // The first row's glyphs (selected) are not red.
    var rs: RECT = .{ .left = w32.LVIR_BOUNDS, .top = 0, .right = 0, .bottom = 0 };
    try testing.expect(SendMessageW(tbl.hwnd, w32.LVM_GETSUBITEMRECT, 0, @bitCast(@intFromPtr(&rs))) != 0);
    try testing.expect(!vShows(tbl.hwnd, rs, red, 40));
}

test "W2 (real Windows): a styled tree row takes its colours through the custom draw" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    const Pick = struct {
        fn child2(_: *const prism.TreeView, node: *const prism.TreeNode, _: ?*anyopaque) prism.Style {
            return if (std.mem.eql(u8, node.label, "child 2")) .{ .fg = .red, .bg = .blue } else .{};
        }
    };
    m.tree.row_style = Pick.child2;
    var w = try vOpenMatrix(&m, &prism.theme.light, .{}, .b);
    defer {
        w.close();
        w.deinit();
    }
    const tree = vEntry(&w, .tree).?;
    // Root A (row 0) is the cursor, child 1 is row 1, child 2 is row 2: the third visible item. Find it by walking.
    var item: HTREEITEM = nextTreeItem(tree.hwnd, w32.TVGN_ROOT, null);
    item = nextPreorder(tree.hwnd, item); // child 1
    item = nextPreorder(tree.hwnd, item); // child 2
    try testing.expect(item != null);
    var rc: RECT = undefined;
    @as(*HTREEITEM, @ptrCast(@alignCast(&rc))).* = item; // TVM_GETITEMRECT takes the HTREEITEM in the RECT's first bytes
    try testing.expect(SendMessageW(tree.hwnd, w32.TVM_GETITEMRECT, 1, @bitCast(@intFromPtr(&rc))) != 0);
    const red = vInk(&prism.theme.light, &w.sys, .{ .fg = .red }).fg.?;
    const blue = vInk(&prism.theme.light, &w.sys, .{ .bg = .blue }).bg.?;
    try testing.expect(vShows(tree.hwnd, rc, red, 40));
    try testing.expect(vShows(tree.hwnd, rc, blue, 0));
}

test "W2 (real Windows): the title-bar flag follows a dark theme and stays clear with PRISM_WIN32_NO_DARKMODE=1" {
    if (dm.titleBarAttr(dm.buildNumber()) == null) return error.SkipZigTest;
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    {
        var w = try vOpenMatrix(&m, &prism.theme.default, .{}, .a);
        defer {
            w.close();
            w.deinit();
        }
        try testing.expectEqual(@as(?bool, true), dm.readTitleBar(w.hwnd));
    }
    const name = std.unicode.utf8ToUtf16LeStringLiteral("PRISM_WIN32_NO_DARKMODE");
    _ = SetEnvironmentVariableW(name, std.unicode.utf8ToUtf16LeStringLiteral("1"));
    dm.resetForTest();
    defer {
        _ = SetEnvironmentVariableW(name, null);
        dm.resetForTest();
    }
    try testing.expect(!dm.available());
    var w = try vOpenMatrix(&m, &prism.theme.default, .{}, .a);
    defer {
        w.close();
        w.deinit();
    }
    try testing.expectEqual(@as(?bool, false), dm.readTitleBar(w.hwnd)); // the flag stays clear
    // The controls stay light too: no dark class on the push button, though the colour hooks (documented) still answer.
    const btn = vEntry(&w, .button).?;
    try testing.expect(vLumaAt(btn.hwnd, 40, 4) > 200);
}

/// A pixel of `h` including its non-client area (a scroll bar, a frame), `0x00RRGGBB`.
fn vWindowPixel(h: HWND, x: i32, y: i32) u32 {
    const dc = GetWindowDC(h);
    defer _ = ReleaseDC(h, dc);
    return win32_theme.rgbFromColorref(GetPixel(dc, x, y));
}

test "W2 (real Windows): every row of the design's section 4 table, under a dark theme, recorded as seen or not seen" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    const dark = &prism.theme.default; // black field, green ink: a dark theme
    const want = vInk(dark, &prism.theme.classic_system_colors, .{});
    const bg = want.bg.?;
    const out = std.debug.print;
    var seen: u32 = 0;
    var not_seen: u32 = 0;
    const Rec = struct {
        fn row(name: []const u8, ok: bool, note: []const u8, s: *u32, n: *u32) !void {
            std.debug.print("  [{s}] {s}: {s}\n", .{ if (ok) "SEEN" else "FAIL", name, note });
            if (ok) s.* += 1 else n.* += 1;
            try testing.expect(ok);
        }
        fn not(name: []const u8, why: []const u8, n: *u32) void {
            std.debug.print("  [NOT SEEN] {s}: {s}\n", .{ name, why });
            n.* += 1;
        }
    };
    out("\n  -- section 4 table, dark theme (default: green on black), Windows build {d} --\n", .{dm.buildNumber()});
    // The two halves share the matrix's controls, so each gets its own window in turn.
    var a = try vOpenMatrix(&m, dark, .{}, .a);
    var a_open = true;
    defer if (a_open) {
        a.close();
        a.deinit();
    };
    Rec.not("prism-drawn islands, popups, cell composites", "covered by the W1 island tests, not part of this matrix", &not_seen);
    {
        var cw: i32 = 0;
        const px = try vCaptureClient(testing.allocator, a.hwnd, &cw);
        defer testing.allocator.free(px);
        try Rec.row("window background, layout panels", px[px.len - 1] & 0xFFFFFF == bg, "client corner is the theme's bg", &seen, &not_seen);
    }
    try Rec.row("title bar and frame", dm.readTitleBar(a.hwnd) == true, "DwmGetWindowAttribute reads the dark flag", &seen, &not_seen);
    try Rec.row("STATIC", vPixel(vEntry(&a, .label).?.hwnd, 2, 2) == bg, "bg and fg answered", &seen, &not_seen);
    try Rec.row("EDIT (single line, and NumericUpDown's buddy)", vPixel(vEntry(&a, .edit).?.hwnd, 4, 4) == bg and vPixel(vEntry(&a, .numericupdown).?.hwnd, 4, 4) == bg, "bg answered; DarkMode_CFD on the field", &seen, &not_seen);
    try Rec.row("push button", vLumaAt(vEntry(&a, .button).?.hwnd, 40, 4) < 90, "dark by DarkMode_Explorer", &seen, &not_seen);
    {
        const cb = vEntry(&a, .combo).?;
        try Rec.row("combo face", vLumaAt(cb.hwnd, 6, 6) < 90, "dark by DarkMode_CFD", &seen, &not_seen);
    }
    {
        const nud = vEntry(&a, .numericupdown).?;
        const ok = nud.buddy_hwnd != null and vLumaAt(nud.buddy_hwnd, 6, 6) < 150;
        try Rec.row("updown spinner", ok, "arrows dark by DarkMode_Explorer", &seen, &not_seen);
    }
    {
        const e = vEntry(&a, .checkbox).?;
        const g = vEntry(&a, .group).?;
        const r = vEntry(&a, .radio).?;
        const ok = e.classic and g.classic and r.classic and vShows(e.hwnd, vClientRect(e.hwnd), want.fg.?, 10);
        try Rec.row("checkbox, radio, group box", ok, "unthemed (classic rendering); the look's ink on the text", &seen, &not_seen);
    }
    try Rec.row("trackbar", vPixel(vEntry(&a, .slider).?.hwnd, 2, 2) == bg, "bg answered once it has no visual style", &seen, &not_seen);
    {
        const pb = vEntry(&a, .progress).?;
        const bar = @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(pb.hwnd, 0x040F, 0, 0)))));
        try Rec.row("progress bar", bar == win32_theme.colorrefFromRgb(want.fg.?) and pb.classic, "unthemed; PBM_SETBARCOLOR / PBM_SETBKCOLOR", &seen, &not_seen);
    }
    // The second half.
    a.close();
    a.deinit();
    a_open = false;
    var bw_val = try vOpenMatrix(&m, dark, .{}, .b);
    const bw = &bw_val;
    defer {
        bw.close();
        bw.deinit();
    }
    {
        const lb = vEntry(bw, .listbox).?;
        const r = vClientRect(lb.hwnd);
        try Rec.row("LISTBOX", vPixel(lb.hwnd, r.right - 12, 3) == bg, "bg answered", &seen, &not_seen);
        const ta = vEntry(bw, .textarea).?;
        const tr = vClientRect(ta.hwnd);
        var wr: RECT = undefined;
        _ = GetWindowRect(ta.hwnd, &wr);
        const track_luma = vLuma(vWindowPixel(ta.hwnd, wr.right - wr.left - 8, @divTrunc(tr.bottom, 2)));
        try Rec.row("scroll bars of a field / list (by theme class)", track_luma < 90, "dark by DarkMode_Explorer (the TextArea's bar)", &seen, &not_seen);
    }
    {
        const tbl = vEntry(bw, .table).?;
        const lv = @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tbl.hwnd, w32.LVM_GETTEXTCOLOR, 0, 0)))));
        try Rec.row("ListView colours", lv == win32_theme.colorrefFromRgb(want.fg.?), "LVM_GETTEXTCOLOR reads back the look's fg", &seen, &not_seen);
        const tree = vEntry(bw, .tree).?;
        const tv = @as(u32, @truncate(@as(usize, @bitCast(SendMessageW(tree.hwnd, w32.TVM_GETBKCOLOR, 0, 0)))));
        try Rec.row("TreeView colours", tv == win32_theme.colorrefFromRgb(bg), "TVM_GETBKCOLOR reads back the look's bg", &seen, &not_seen);
        try Rec.row("ListView header", tbl.header_hwnd != null and vLumaAt(tbl.header_hwnd, 4, 4) > 200, "stays light, as documented (no colour hook on the header)", &seen, &not_seen);
    }
    Rec.not("ListView / TreeView selection and lines by DarkMode_Explorer", "the class is applied (win32_darkmode.controlClass); the selected row's pixels were not captured", &not_seen);
    {
        const tab = vEntry(bw, .tab).?;
        try Rec.row("tab control", vLumaAt(tab.hwnd, 40, 14) > 200, "stays in the system look: no class, hook or message darkens it", &seen, &not_seen);
        const sb = vEntry(bw, .statusbar).?;
        try Rec.row("status bar", vLumaAt(sb.hwnd, 6, 6) > 200, "stays in the system look (SB_SETBKCOLOR would leave black text on dark)", &seen, &not_seen);
    }
    Rec.not("standalone scroll bar, tooltip (DarkMode_Explorer)", "the class is applied; neither was on screen in this matrix", &not_seen);
    Rec.not("toolbar, rebar", "no lever; stays in the system look (not captured: the toolbar was not visible in this matrix)", &not_seen);
    Rec.not("date / time picker field", "no lever reaches it (no WM_CTLCOLOR, custom draw or dark class), so there is nothing to apply; its drop-down calendar and the month calendar are captured by the N3 and N2 tests", &not_seen);
    Rec.not("popup menus (setPreferredAppMode + flushMenuThemes)", "applied by applyLook; an open menu is modal and was not captured", &not_seen);
    Rec.not("menu bar, MessageBox", "system-drawn, stay light by construction; not captured", &not_seen);
    Rec.not("accent, border, bevel pair, hover, danger on native controls", "no lever, so no capture", &not_seen);
    out("  -- {d} rows seen, {d} not seen --\n", .{ seen, not_seen });
}

test "W2 (real Windows): a light theme on a dark OS returns every controlled kind to the light look" {
    var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer m.arena.deinit();
    try m.build();
    var a = try vOpenMatrix(&m, &prism.theme.light, .{}, .a);
    const light_bg = vInk(&prism.theme.light, &a.sys, .{}).bg.?;
    try testing.expectEqual(light_bg, vPixel(vEntry(&a, .label).?.hwnd, 2, 2));
    try testing.expectEqual(light_bg, vPixel(vEntry(&a, .edit).?.hwnd, 4, 4));
    try testing.expect(vLumaAt(vEntry(&a, .button).?.hwnd, 40, 4) > 200); // the dark class is taken back
    try testing.expect(vLumaAt(vEntry(&a, .combo).?.hwnd, 6, 6) > 200);
    try testing.expectEqual(@as(?bool, false), dm.readTitleBar(a.hwnd));
    a.close();
    a.deinit();
}

// ── UI Automation events (U4, 01M9V871W) ────────────────────────────────────────────────────────────────────
// A real client registers focus, property and structure handlers and the island raises from its snapshot diff: what a screen reader
// is told when the ring moves or a control changes. The handler runs on UI Automation's own thread; the sender's name is read there
// (a call back into the provider, answered by the pumping window thread) and logged for the worker to assert on.

const UiaLogEntry = struct {
    kind: enum { focus, property, structure, automation },
    id: i32 = 0, // the property id, the structure change type, the event id
    int: i32 = 0, // an integer new value (a toggle or expand state)
    real: f64 = 0, // a real new value (a range)
    name: [48]u8 = undefined,
    name_len: usize = 0,
    fn nameStr(self: *const UiaLogEntry) []const u8 {
        return self.name[0..self.name_len];
    }
};

const UiaSink = struct {
    focus_if: com.IUIAutomationFocusChangedEventHandler = .{ .vtbl = &focus_vtbl },
    prop_if: com.IUIAutomationPropertyChangedEventHandler = .{ .vtbl = &prop_vtbl },
    struct_if: com.IUIAutomationStructureChangedEventHandler = .{ .vtbl = &struct_vtbl },
    event_if: com.IUIAutomationEventHandler = .{ .vtbl = &event_vtbl },
    log: [64]UiaLogEntry = undefined,
    ready: [64]std.atomic.Value(bool) = @splat(.init(false)),
    n: std.atomic.Value(usize) = .init(0),

    fn from(this: *anyopaque, comptime field: []const u8) *UiaSink {
        const f: *@FieldType(UiaSink, field) = @ptrCast(@alignCast(this));
        return @fieldParentPtr(field, f);
    }

    fn put(self: *UiaSink, e: UiaLogEntry, sender: ?*com.IUIAutomationElement) void {
        var entry = e;
        if (sender) |s| entry.name_len = uiaName(s, &entry.name).len;
        const i = self.n.fetchAdd(1, .acq_rel);
        if (i >= self.log.len) return;
        self.log[i] = entry;
        self.ready[i].store(true, .release);
    }

    /// The number of events logged so far.
    fn count(self: *const UiaSink) usize {
        return @min(self.n.load(.acquire), 64);
    }

    /// Wait (the window thread pumps meanwhile) for an entry of this kind, id and sender name; its index, or null.
    fn waitFor(self: *UiaSink, kind: @FieldType(UiaLogEntry, "kind"), id: i32, name: []const u8) ?usize {
        const end = GetTickCount64() + 5000;
        while (GetTickCount64() < end) {
            if (self.find(kind, id, name)) |i| return i;
            Sleep(10);
        }
        return self.find(kind, id, name);
    }

    fn find(self: *UiaSink, kind: @FieldType(UiaLogEntry, "kind"), id: i32, name: []const u8) ?usize {
        for (0..self.count()) |i| {
            if (!self.ready[i].load(.acquire)) continue;
            const e = &self.log[i];
            if (e.kind == kind and (id < 0 or e.id == id) and (name.len == 0 or std.mem.eql(u8, e.nameStr(), name))) return i;
        }
        return null;
    }

    fn qi(this: *anyopaque, iid: *const com.GUID, out: *?*anyopaque, comptime field: []const u8) com.HRESULT {
        const self = from(this, field);
        out.* = null;
        if (iid.eql(&com.IID_IUnknown)) {
            out.* = &@field(self, field);
        } else if (iid.eql(&com.IID_IUIAutomationFocusChangedEventHandler)) {
            out.* = &self.focus_if;
        } else if (iid.eql(&com.IID_IUIAutomationPropertyChangedEventHandler)) {
            out.* = &self.prop_if;
        } else if (iid.eql(&com.IID_IUIAutomationStructureChangedEventHandler)) {
            out.* = &self.struct_if;
        } else if (iid.eql(&com.IID_IUIAutomationEventHandler)) {
            out.* = &self.event_if;
        } else return com.E_NOINTERFACE;
        return com.S_OK;
    }
    fn addRef(_: *anyopaque) callconv(.winapi) u32 {
        return 2; // the sink lives on the test's stack, past every handler call
    }
    fn release(_: *anyopaque) callconv(.winapi) u32 {
        return 1;
    }
    fn qiFocus(this: *anyopaque, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) com.HRESULT {
        return qi(this, iid, out, "focus_if");
    }
    fn qiProp(this: *anyopaque, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) com.HRESULT {
        return qi(this, iid, out, "prop_if");
    }
    fn qiStruct(this: *anyopaque, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) com.HRESULT {
        return qi(this, iid, out, "struct_if");
    }
    fn qiEvent(this: *anyopaque, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) com.HRESULT {
        return qi(this, iid, out, "event_if");
    }
    fn onFocus(this: *anyopaque, sender: ?*com.IUIAutomationElement) callconv(.winapi) com.HRESULT {
        from(this, "focus_if").put(.{ .kind = .focus }, sender);
        return com.S_OK;
    }
    fn onProp(this: *anyopaque, sender: ?*com.IUIAutomationElement, id: i32, v: com.VARIANT) callconv(.winapi) com.HRESULT {
        var e = UiaLogEntry{ .kind = .property, .id = id };
        if (v.vt == com.VT_I4) e.int = v.data.l;
        if (v.vt == com.VT_R8) e.real = v.data.r8;
        if (v.vt == com.VT_BOOL) e.int = if (v.data.b != 0) 1 else 0;
        from(this, "prop_if").put(e, sender);
        return com.S_OK;
    }
    fn onStruct(this: *anyopaque, sender: ?*com.IUIAutomationElement, kind: i32, _: ?*com.SAFEARRAY) callconv(.winapi) com.HRESULT {
        from(this, "struct_if").put(.{ .kind = .structure, .id = kind }, sender);
        return com.S_OK;
    }
    fn onEvent(this: *anyopaque, sender: ?*com.IUIAutomationElement, id: i32) callconv(.winapi) com.HRESULT {
        from(this, "event_if").put(.{ .kind = .automation, .id = id }, sender);
        return com.S_OK;
    }

    const focus_vtbl = com.IUIAutomationFocusChangedEventHandler.Vtbl{ .base = .{ .QueryInterface = qiFocus, .AddRef = addRef, .Release = release }, .HandleFocusChangedEvent = onFocus };
    const prop_vtbl = com.IUIAutomationPropertyChangedEventHandler.Vtbl{ .base = .{ .QueryInterface = qiProp, .AddRef = addRef, .Release = release }, .HandlePropertyChangedEvent = onProp };
    const struct_vtbl = com.IUIAutomationStructureChangedEventHandler.Vtbl{ .base = .{ .QueryInterface = qiStruct, .AddRef = addRef, .Release = release }, .HandleStructureChangedEvent = onStruct };
    const event_vtbl = com.IUIAutomationEventHandler.Vtbl{ .base = .{ .QueryInterface = qiEvent, .AddRef = addRef, .Release = release }, .HandleAutomationEvent = onEvent };

    /// The Text pattern's two events on `top`'s subtree.
    fn attachText(self: *UiaSink, ui: UiaClient, top: *com.IUIAutomationElement) !void {
        try testing.expectEqual(com.S_OK, ui.au.vtbl.AddAutomationEventHandler(ui.au, uia_evt.text_selection_changed, top, com.TreeScope_Subtree, null, &self.event_if));
        try testing.expectEqual(com.S_OK, ui.au.vtbl.AddAutomationEventHandler(ui.au, uia_evt.text_changed, top, com.TreeScope_Subtree, null, &self.event_if));
    }

    /// Register every handler on `top`'s subtree (and focus globally), for the property ids a screen reader follows.
    fn attach(self: *UiaSink, ui: UiaClient, top: *com.IUIAutomationElement) !void {
        const props = [_]i32{ uia_prop.name, uia_prop.enabled, uia_prop.value, uia_prop.range_value, uia_prop.toggle_state, uia_prop.expand_state, uia_prop.is_selected };
        const arr = com.safeArrayOfI4(&props) orelse return error.NoArray;
        try testing.expectEqual(com.S_OK, ui.au.vtbl.AddFocusChangedEventHandler(ui.au, null, &self.focus_if));
        try testing.expectEqual(com.S_OK, ui.au.vtbl.AddPropertyChangedEventHandler(ui.au, top, com.TreeScope_Subtree, null, &self.prop_if, arr));
        try testing.expectEqual(com.S_OK, ui.au.vtbl.AddStructureChangedEventHandler(ui.au, top, com.TreeScope_Subtree, null, &self.struct_if));
        try testing.expectEqual(com.S_OK, ui.au.vtbl.AddAutomationEventHandler(ui.au, uia_evt.element_selected, top, com.TreeScope_Subtree, null, &self.event_if));
    }
};

const uia_prop = struct {
    const name: i32 = 30005;
    const enabled: i32 = 30010;
    const value: i32 = 30045;
    const range_value: i32 = 30047;
    const toggle_state: i32 = 30086;
    const expand_state: i32 = 30070;
    const is_selected: i32 = 30079;
};
const uia_evt = struct {
    const focus: i32 = 20005;
    const element_selected: i32 = 20012;
    const text_selection_changed: i32 = 20014;
    const text_changed: i32 = 20015;
};

test "uia events: a ring move raises focus, a toggle, an expand and a page raise property changes, an expander's content raises structure" {
    var fx = UiaPatFixture{};
    fx.init();
    var w = try Window.open("verify uia events", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &fx.ring);
    var sink = UiaSink{};
    const Job = struct {
        sink: *UiaSink,
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const s = self.sink;
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            defer _ = ui.au.vtbl.RemoveAllEventHandlers(ui.au);
            // the client reads the tree first, as a screen reader does, then listens
            const one = try uiaMust(ui, top.?, "One");
            defer com.release(one);
            const wrap = try uiaMust(ui, top.?, "Wrap");
            defer com.release(wrap);
            const more = try uiaMust(ui, top.?, "More");
            defer com.release(more);
            const pages = try uiaMust(ui, top.?, "Pages");
            defer com.release(pages);
            try s.attach(ui, top.?);

            // a ring move: focus changed names the element that took it
            try testing.expectEqual(com.S_OK, one.vtbl.SetFocus(one));
            try testing.expect(s.waitFor(.focus, -1, "One") != null);

            // a toggle: ToggleState changed on the checkbox, now on
            const tg = uiaPattern(com.IUIAutomationTogglePattern, wrap, uia_pat.toggle, &com.IID_IUIAutomationTogglePattern) orelse return error.NoToggle;
            defer com.release(tg);
            try testing.expectEqual(com.S_OK, tg.vtbl.Toggle(tg));
            const t = s.waitFor(.property, uia_prop.toggle_state, "Wrap") orelse return error.NoToggleEvent;
            try testing.expectEqual(@as(i32, 1), s.log[t].int);

            // an expand: ExpandCollapseState changed (expanded), and the content it reveals is a structure change
            const ec = uiaPattern(com.IUIAutomationExpandCollapsePattern, more, uia_pat.expand, &com.IID_IUIAutomationExpandCollapsePattern) orelse return error.NoExpand;
            defer com.release(ec);
            try testing.expectEqual(com.S_OK, ec.vtbl.Expand(ec));
            const x = s.waitFor(.property, uia_prop.expand_state, "More") orelse return error.NoExpandEvent;
            try testing.expectEqual(@as(i32, 1), s.log[x].int);
            try testing.expect(s.waitFor(.structure, com.StructureChange.child_added, "") != null);

            // a page: RangeValue's value changed, the new page
            const pr = uiaPattern(com.IUIAutomationRangeValuePattern, pages, uia_pat.range, &com.IID_IUIAutomationRangeValuePattern) orelse return error.NoRange;
            defer com.release(pr);
            try testing.expectEqual(com.S_OK, pr.vtbl.SetValue(pr, 3));
            const p = s.waitFor(.property, uia_prop.range_value, "Pages") orelse return error.NoRangeEvent;
            try testing.expectEqual(@as(f64, 3), s.log[p].real);
        }
    };
    var job = Job{ .sink = &sink, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

// ── UI Automation Text pattern (01M9VPQDG) ──────────────────────────────────────────────────────────────────
// A real client reads a Console, a TextArea and a TextInput through IUIAutomationTextPattern / IUIAutomationTextRange: by line and by
// word, moving the caret with Select, and hearing TextChanged and TextSelectionChanged.

fn uiaRangeText(r: *com.IUIAutomationTextRange, buf: []u8) ![]const u8 {
    var b: ?[*:0]u16 = null;
    try testing.expectEqual(com.S_OK, r.vtbl.GetText(r, -1, &b));
    defer com.freeBstr(b);
    return com.bstrToUtf8(b, buf);
}

/// A new range collapsed at the start of `doc`.
fn uiaCollapsed(doc: *com.IUIAutomationTextRange) !*com.IUIAutomationTextRange {
    var c: ?*com.IUIAutomationTextRange = null;
    try testing.expectEqual(com.S_OK, doc.vtbl.Clone(doc, &c));
    try testing.expectEqual(com.S_OK, c.?.vtbl.MoveEndpointByRange(c.?, 1, c.?, 0)); // End to Start
    return c.?;
}

const uia_unit = struct {
    const character: i32 = 0;
    const word: i32 = 2;
    const line: i32 = 3;
    const document: i32 = 6;
};

const UiaTextFixture = struct {
    log: prism.Console = undefined,
    notes: prism.TextArea = undefined,
    name: prism.TextInput = undefined,
    secret: prism.TextInput = undefined,
    kids: [4]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,
    card: prism.Card = undefined,
    ring_items: [3]*prism.Control = undefined,
    ring: prism.FocusRing = undefined,

    fn init(self: *UiaTextFixture) !void {
        self.log = prism.Console.init();
        self.log.control.name = "Log";
        self.log.appendLine("build started");
        self.log.appendLine("build ok");
        self.log.appendLine("last line");
        self.notes = prism.TextArea.init();
        self.notes.control.name = "Notes";
        try self.notes.setText("alpha beta\ngamma delta\nepsilon");
        self.name = prism.TextInput.init();
        self.name.control.name = "Name";
        self.name.setText("ada");
        self.secret = prism.TextInput.init();
        self.secret.control.name = "Secret";
        self.secret.mask = true;
        self.secret.setText("hunter2");
        self.kids = .{ &self.log.control, &self.notes.control, &self.name.control, &self.secret.control };
        self.stack = prism.StackPanel.init(&self.kids);
        self.card = prism.Card.init("Text", &self.stack.control);
        self.ring_items = .{ &self.notes.control, &self.name.control, &self.secret.control };
        self.ring = prism.FocusRing.init(&self.ring_items);
    }
};

test "uia text: a client reads a Console by line and word, moves a TextArea's caret and selection, and hears TextChanged and TextSelectionChanged; a password field has no text" {
    var fx = UiaTextFixture{};
    try fx.init();
    var w = try Window.open("verify uia text", 640, 480);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &fx.ring);
    var sink = UiaSink{};
    const Job = struct {
        fx: *UiaTextFixture,
        win: *Window,
        sink: *UiaSink,
        hwnd: HWND,
        /// 0: nothing asked; 1: the worker asks the window's thread to print another line; 2: done.
        req: std.atomic.Value(u32) = .init(0),

        pub fn tick(self: *@This()) void {
            if (self.req.load(.acquire) != 1) return;
            self.fx.log.appendLine("later output");
            self.win.sync();
            self.req.store(2, .release);
        }

        fn run(self: *@This()) !void {
            const s = self.sink;
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            defer _ = ui.au.vtbl.RemoveAllEventHandlers(ui.au);
            var buf: [256]u8 = undefined;
            var moved: i32 = 0;

            // ── the Console: read-only, one Document of its scrollback, caret at the end ──
            const log = try uiaMust(ui, top.?, "Log");
            defer com.release(log);
            const ltp = uiaPattern(com.IUIAutomationTextPattern, log, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(ltp);
            var supported: i32 = -1;
            try testing.expectEqual(com.S_OK, ltp.vtbl.get_SupportedTextSelection(ltp, &supported));
            try testing.expectEqual(@as(i32, 0), supported); // none: a client cannot select in a scrollback
            var ldoc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, ltp.vtbl.get_DocumentRange(ltp, &ldoc));
            defer com.release(ldoc.?);
            try testing.expectEqualStrings("build started\nbuild ok\nlast line\n", try uiaRangeText(ldoc.?, &buf));
            var enc: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ldoc.?.vtbl.GetEnclosingElement(ldoc.?, &enc));
            defer com.release(enc.?);
            try testing.expectEqualStrings("Log", uiaName(enc.?, &buf));

            // by line, forward and back; the empty line the caret sits on closes the document
            const lr = try uiaCollapsed(ldoc.?);
            defer com.release(lr);
            try testing.expectEqual(com.S_OK, lr.vtbl.ExpandToEnclosingUnit(lr, uia_unit.line));
            try testing.expectEqualStrings("build started\n", try uiaRangeText(lr, &buf));
            try testing.expectEqual(com.S_OK, lr.vtbl.Move(lr, uia_unit.line, 1, &moved));
            try testing.expectEqual(@as(i32, 1), moved);
            try testing.expectEqualStrings("build ok\n", try uiaRangeText(lr, &buf));
            try testing.expectEqual(com.S_OK, lr.vtbl.Move(lr, uia_unit.line, 9, &moved));
            try testing.expectEqual(@as(i32, 2), moved);
            try testing.expectEqualStrings("", try uiaRangeText(lr, &buf));
            try testing.expectEqual(com.S_OK, lr.vtbl.Move(lr, uia_unit.line, -1, &moved));
            try testing.expectEqualStrings("", try uiaRangeText(lr, &buf)); // an empty range is an insertion point: it moved back one line start, still empty
            try testing.expectEqual(com.S_OK, lr.vtbl.ExpandToEnclosingUnit(lr, uia_unit.line));
            try testing.expectEqualStrings("last line\n", try uiaRangeText(lr, &buf));

            // by word, and by character
            const wr = try uiaCollapsed(ldoc.?);
            defer com.release(wr);
            try testing.expectEqual(com.S_OK, wr.vtbl.ExpandToEnclosingUnit(wr, uia_unit.word));
            try testing.expectEqualStrings("build ", try uiaRangeText(wr, &buf));
            try testing.expectEqual(com.S_OK, wr.vtbl.Move(wr, uia_unit.word, 1, &moved));
            try testing.expectEqualStrings("started\n", try uiaRangeText(wr, &buf));
            try testing.expectEqual(com.S_OK, wr.vtbl.ExpandToEnclosingUnit(wr, uia_unit.character));
            try testing.expectEqualStrings("s", try uiaRangeText(wr, &buf));

            // endpoints compare and move; a clone compares equal
            var cmp: i32 = -9;
            var dup: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, ldoc.?.vtbl.Clone(ldoc.?, &dup));
            defer com.release(dup.?);
            try testing.expectEqual(com.S_OK, dup.?.vtbl.Compare(dup.?, ldoc.?, &cmp));
            try testing.expectEqual(@as(i32, 1), cmp);
            try testing.expectEqual(com.S_OK, dup.?.vtbl.MoveEndpointByUnit(dup.?, 0, uia_unit.line, 1, &moved)); // Start by one line
            try testing.expectEqualStrings("build ok\nlast line\n", try uiaRangeText(dup.?, &buf));
            try testing.expectEqual(com.S_OK, dup.?.vtbl.Compare(dup.?, ldoc.?, &cmp));
            try testing.expectEqual(@as(i32, 0), cmp);
            try testing.expectEqual(com.S_OK, dup.?.vtbl.CompareEndpoints(dup.?, 0, ldoc.?, 0, &cmp));
            try testing.expectEqual(@as(i32, 1), cmp); // its start is after the document's
            try testing.expectEqual(com.S_OK, dup.?.vtbl.CompareEndpoints(dup.?, 1, ldoc.?, 1, &cmp));
            try testing.expectEqual(@as(i32, 0), cmp); // the same end

            // geometry: boxes inside the element, one per line the range touches
            var er: com.Rect = undefined;
            try testing.expectEqual(com.S_OK, log.vtbl.get_CurrentBoundingRectangle(log, &er));
            var rects: ?*com.SAFEARRAY = null;
            try testing.expectEqual(com.S_OK, dup.?.vtbl.GetBoundingRectangles(dup.?, &rects));
            var rv: [32]f64 = undefined;
            const got = com.takeDoubles(rects.?, &rv);
            try testing.expectEqual(@as(usize, 8), got.len); // two lines, four numbers each
            try testing.expect(got[0] >= @as(f64, @floatFromInt(er.left)) and got[1] >= @as(f64, @floatFromInt(er.top)));
            try testing.expect(got[5] > got[1]); // the second line is lower
            try testing.expect(got[2] > 0 and got[3] > 0);
            // a point on the first line finds the first line (screen coordinates, as a magnifier or a mouse review asks)
            var at: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, ltp.vtbl.RangeFromPoint(ltp, .{ .x = er.left + 2, .y = er.top + 2 }, &at));
            defer com.release(at.?);
            try testing.expectEqual(com.S_OK, at.?.vtbl.ExpandToEnclosingUnit(at.?, uia_unit.line));
            try testing.expectEqualStrings("build started\n", try uiaRangeText(at.?, &buf));
            // selecting in a read-only scrollback is refused, the caret is its end, and a visible range is the lines shown
            try testing.expect(lr.vtbl.Select(lr) != com.S_OK);
            var sel: ?*com.IUIAutomationTextRangeArray = null;
            try testing.expectEqual(com.S_OK, ltp.vtbl.GetSelection(ltp, &sel));
            defer com.release(sel.?);
            var n: i32 = 0;
            try testing.expectEqual(com.S_OK, sel.?.vtbl.get_Length(sel.?, &n));
            try testing.expectEqual(@as(i32, 1), n);
            var vis: ?*com.IUIAutomationTextRangeArray = null;
            try testing.expectEqual(com.S_OK, ltp.vtbl.GetVisibleRanges(ltp, &vis));
            defer com.release(vis.?);
            try testing.expectEqual(com.S_OK, vis.?.vtbl.get_Length(vis.?, &n));
            try testing.expectEqual(@as(i32, 1), n);

            // ── listen, then the TextArea: caret and selection set from the client ──
            try s.attachText(ui, top.?);
            const notes = try uiaMust(ui, top.?, "Notes");
            defer com.release(notes);
            const ntp = uiaPattern(com.IUIAutomationTextPattern, notes, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(ntp);
            try testing.expectEqual(com.S_OK, ntp.vtbl.get_SupportedTextSelection(ntp, &supported));
            try testing.expectEqual(@as(i32, 1), supported);
            var ndoc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, ntp.vtbl.get_DocumentRange(ntp, &ndoc));
            defer com.release(ndoc.?);
            try testing.expectEqualStrings("alpha beta\ngamma delta\nepsilon", try uiaRangeText(ndoc.?, &buf));

            const nr = try uiaCollapsed(ndoc.?);
            defer com.release(nr);
            try testing.expectEqual(com.S_OK, nr.vtbl.ExpandToEnclosingUnit(nr, uia_unit.word)); // a collapsed range would Move as an insertion point
            try testing.expectEqual(com.S_OK, nr.vtbl.Move(nr, uia_unit.word, 1, &moved)); // "alpha " -> "beta\n"
            try testing.expectEqualStrings("beta\n", try uiaRangeText(nr, &buf));
            const before = s.count();
            try testing.expectEqual(com.S_OK, nr.vtbl.Select(nr));
            try testing.expectEqual(@as(usize, 6), self.fx.notes.selRange().?.lo); // the model's own selection
            try testing.expectEqual(@as(usize, 11), self.fx.notes.selRange().?.hi);
            try testing.expect(s.waitFor(.automation, uia_evt.text_selection_changed, "Notes") != null);
            try testing.expect(s.count() > before);
            try testing.expect(s.find(.automation, uia_evt.text_changed, "Notes") == null); // a selection is not a change of the text
            var cur: ?*com.IUIAutomationTextRangeArray = null;
            try testing.expectEqual(com.S_OK, ntp.vtbl.GetSelection(ntp, &cur));
            defer com.release(cur.?);
            var one: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, cur.?.vtbl.GetElement(cur.?, 0, &one));
            defer com.release(one.?);
            try testing.expectEqualStrings("beta\n", try uiaRangeText(one.?, &buf));

            // the caret to the start of the next line: a collapsed selection
            try testing.expectEqual(com.S_OK, nr.vtbl.Move(nr, uia_unit.line, 1, &moved)); // "gamma delta\n"
            try testing.expectEqual(com.S_OK, nr.vtbl.MoveEndpointByRange(nr, 1, nr, 0));
            try testing.expectEqual(com.S_OK, nr.vtbl.Select(nr));
            try testing.expect(self.fx.notes.selRange() == null);
            try testing.expectEqual(@as(usize, 11), self.fx.notes.ed.caret);

            // ── a field: SetValue changes its text (TextChanged) and puts the caret at its end ──
            const name = try uiaMust(ui, top.?, "Name");
            defer com.release(name);
            const vp = uiaPattern(com.IUIAutomationValuePattern, name, uia_pat.value, &com.IID_IUIAutomationValuePattern) orelse return error.NoValue;
            defer com.release(vp);
            try testing.expectEqual(com.S_OK, vp.vtbl.SetValue(vp, std.unicode.utf8ToUtf16LeStringLiteral("grace hopper")));
            try testing.expect(s.waitFor(.automation, uia_evt.text_changed, "Name") != null);
            const ttp = uiaPattern(com.IUIAutomationTextPattern, name, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(ttp);
            var tdoc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, ttp.vtbl.get_DocumentRange(ttp, &tdoc));
            defer com.release(tdoc.?);
            try testing.expectEqualStrings("grace hopper", try uiaRangeText(tdoc.?, &buf));
            try testing.expectEqual(com.S_OK, tdoc.?.vtbl.Select(tdoc.?));
            try testing.expectEqual(@as(usize, 12), self.fx.name.ed.caret);
            try testing.expectEqual(@as(?usize, 0), self.fx.name.ed.anchor);
            try testing.expectEqual(com.S_OK, tdoc.?.vtbl.ScrollIntoView(tdoc.?, 1)); // a one-line field cannot scroll its text; it is shown, so nothing to do

            // ── a password field has no Text pattern, and says so ──
            const secret = try uiaMust(ui, top.?, "Secret");
            defer com.release(secret);
            try testing.expect(uiaPattern(com.IUIAutomationTextPattern, secret, uia_pat.text, &com.IID_IUIAutomationTextPattern) == null);
            var pw: i32 = 0;
            try testing.expectEqual(com.S_OK, secret.vtbl.get_CurrentIsPassword(secret, &pw));
            try testing.expectEqual(@as(i32, 1), pw);

            // ── the Console grows: TextChanged on it, and its range sees the new line ──
            self.req.store(1, .release);
            const end = GetTickCount64() + 5000;
            while (self.req.load(.acquire) != 2 and GetTickCount64() < end) Sleep(5);
            try testing.expectEqual(@as(u32, 2), self.req.load(.acquire));
            try testing.expect(s.waitFor(.automation, uia_evt.text_changed, "Log") != null);
            try testing.expect(s.find(.automation, uia_evt.text_selection_changed, "Log") == null); // a scrollback has no selection to move
            var again: ?*com.IUIAutomationTextRange = null; // a range keeps its bytes (the old one is the old document); a fresh one sees the new line
            try testing.expectEqual(com.S_OK, ltp.vtbl.get_DocumentRange(ltp, &again));
            defer com.release(again.?);
            try testing.expectEqualStrings("build started\nbuild ok\nlast line\nlater output\n", try uiaRangeText(again.?, &buf));
        }
    };
    var job = Job{ .fx = &fx, .win = &w, .sink = &sink, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

/// The text of the first visible range of `tp` (the rows the control shows).
fn uiaVisibleText(tp: *com.IUIAutomationTextPattern, buf: []u8) ![]const u8 {
    var vis: ?*com.IUIAutomationTextRangeArray = null;
    try testing.expectEqual(com.S_OK, tp.vtbl.GetVisibleRanges(tp, &vis));
    defer com.release(vis.?);
    var n: i32 = 0;
    try testing.expectEqual(com.S_OK, vis.?.vtbl.get_Length(vis.?, &n));
    try testing.expectEqual(@as(i32, 1), n);
    var one: ?*com.IUIAutomationTextRange = null;
    try testing.expectEqual(com.S_OK, vis.?.vtbl.GetElement(vis.?, 0, &one));
    defer com.release(one.?);
    return uiaRangeText(one.?, buf);
}

/// A paragraph of numbered words (it wraps in any window), then one numbered line per row.
const uia_para = "w00 w01 w02 w03 w04 w05 w06 w07 w08 w09 w10 w11 w12 w13 w14 w15 w16 w17 w18 w19 w20 w21 w22 w23 w24 w25 w26 w27 w28 w29 w30 w31 w32 w33 w34 w35 w36 w37 w38 w39";
const uia_wrapped_text = uia_para ++ "\nL01\nL02\nL03\nL04\nL05\nL06\nL07\nL08\nL09\nL10\nL11\nL12\nL13\nL14\nL15\nL16\nL17\nL18\nL19\nL20\nL21\nL22\nL23\nL24\nL25\nL26\nL27\nL28\nL29\nL30";

test "uia text: a client reads a wrapped TextArea by screen row, and ScrollIntoView changes the visible range" {
    var notes = prism.TextArea.init();
    notes.control.name = "Wrapped";
    try notes.setText(uia_wrapped_text);
    var ring_items = [_]*prism.Control{&notes.control};
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify uia wrapped", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var inner = [_]*prism.Control{&notes.control};
    const cols = [_]prism.Track{.{ .star = 1 }};
    const rows = [_]prism.Track{.{ .fixed = 6 }}; // a few rows tall: the text is far taller, so the area scrolls
    const place = [_]prism.GridPos{.{}};
    var grid = try prism.Grid.init(&cols, &rows, &inner, &place);
    var card = prism.Card.init("Wrapped text", &grid.control);
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &ring);
    const Job = struct {
        hwnd: HWND,

        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            var buf: [2048]u8 = undefined;
            var buf2: [2048]u8 = undefined;
            var moved: i32 = 0;
            const el = try uiaMust(ui, top.?, "Wrapped");
            defer com.release(el);
            const tp = uiaPattern(com.IUIAutomationTextPattern, el, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(tp);
            var doc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.get_DocumentRange(tp, &doc));
            defer com.release(doc.?);
            try testing.expectEqualStrings(uia_wrapped_text, try uiaRangeText(doc.?, &buf));

            // ── the Line unit is the screen row: the first one stops inside the paragraph, at a soft break, with no newline ──
            const first = try uiaCollapsed(doc.?);
            defer com.release(first);
            try testing.expectEqual(com.S_OK, first.vtbl.ExpandToEnclosingUnit(first, uia_unit.line));
            const row0 = try std.testing.allocator.dupe(u8, try uiaRangeText(first, &buf));
            defer std.testing.allocator.free(row0);
            try testing.expect(row0.len > 0 and row0.len < uia_para.len); // a row, not the whole paragraph
            try testing.expect(std.mem.startsWith(u8, uia_para, row0));
            try testing.expect(std.mem.indexOfScalar(u8, row0, '\n') == null);
            try testing.expectEqual(com.S_OK, first.vtbl.Move(first, uia_unit.line, 1, &moved));
            try testing.expectEqual(@as(i32, 1), moved);
            const row1 = try std.testing.allocator.dupe(u8, try uiaRangeText(first, &buf));
            defer std.testing.allocator.free(row1);
            try testing.expect(row1.len > 0 and std.mem.startsWith(u8, uia_para[row0.len..], row1));
            try testing.expect(std.mem.indexOfScalar(u8, row1, '\n') == null);

            // the area starts scrolled to the caret at the end; rows above the view have no box, so show the start first
            const home = try uiaCollapsed(doc.?);
            defer com.release(home);
            try testing.expectEqual(com.S_OK, home.vtbl.ScrollIntoView(home, 1));
            vPump(100);
            // one box per row: the two rows are two boxes, the second lower, and a point on the second finds the second row
            try testing.expectEqual(com.S_OK, first.vtbl.MoveEndpointByUnit(first, 0, uia_unit.line, -1, &moved)); // Start back one row: rows 0 and 1
            try testing.expectEqualStrings(uia_para[0 .. row0.len + row1.len], try uiaRangeText(first, &buf));
            var rects: ?*com.SAFEARRAY = null;
            try testing.expectEqual(com.S_OK, first.vtbl.GetBoundingRectangles(first, &rects));
            var rv: [32]f64 = undefined;
            const got = com.takeDoubles(rects.?, &rv);
            try testing.expectEqual(@as(usize, 8), got.len);
            try testing.expect(got[5] > got[1] and got[2] > 0 and got[6] > 0);
            var at: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.RangeFromPoint(tp, .{ .x = @as(i32, @intFromFloat(got[4])) + 2, .y = @as(i32, @intFromFloat(got[5] + got[7] / 2)) }, &at));
            defer com.release(at.?);
            try testing.expectEqual(com.S_OK, at.?.vtbl.ExpandToEnclosingUnit(at.?, uia_unit.line));
            try testing.expectEqualStrings(row1, try uiaRangeText(at.?, &buf));

            // ── ScrollIntoView: a row far down at the top, then the first row at the top, then a row at the bottom ──
            const far = try uiaCollapsed(doc.?);
            defer com.release(far);
            try testing.expectEqual(com.S_OK, far.vtbl.Move(far, uia_unit.line, 9999, &moved));
            try testing.expectEqual(com.S_OK, far.vtbl.Move(far, uia_unit.line, -20, &moved)); // L11 (30 numbered rows; the last is L30)
            try testing.expectEqual(com.S_OK, far.vtbl.ExpandToEnclosingUnit(far, uia_unit.line));
            try testing.expectEqualStrings("L11\n", try uiaRangeText(far, &buf));
            try testing.expectEqual(com.S_OK, far.vtbl.ScrollIntoView(far, 1));
            vPump(100);
            try testing.expect(std.mem.startsWith(u8, try uiaVisibleText(tp, &buf), "L11\n"));
            try testing.expectEqual(com.S_OK, home.vtbl.ScrollIntoView(home, 1));
            vPump(100);
            const shown0 = try std.testing.allocator.dupe(u8, try uiaVisibleText(tp, &buf));
            defer std.testing.allocator.free(shown0);
            try testing.expect(std.mem.startsWith(u8, shown0, row0)); // back at the start of the paragraph
            try testing.expectEqual(com.S_OK, far.vtbl.ScrollIntoView(far, 0)); // L11 at the bottom
            vPump(100);
            const shown1 = try uiaVisibleText(tp, &buf2);
            try testing.expect(std.mem.endsWith(u8, shown1, "L11\n"));
            try testing.expect(!std.mem.eql(u8, shown0, shown1)); // the visible range moved
            try testing.expect(std.mem.indexOf(u8, shown1, "L12") == null);
        }
    };
    var job = Job{ .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "uia text: a client reads a TextInput drawn narrower than its text: the visible range follows the caret, Select and ScrollIntoView move it, and a point finds the character under it" {
    var field = prism.TextInput.init();
    field.control.name = "Long";
    const long = "0123456789abcdefghijklmnopqrstuvwxyz";
    field.setText(long);
    var ring_items = [_]*prism.Control{&field.control};
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify uia hscroll", 520, 200);
    defer {
        w.close();
        w.deinit();
    }
    var inner = [_]*prism.Control{&field.control};
    const cols = [_]prism.Track{.{ .fixed = 14 }}; // fourteen columns for thirty-six characters
    const rows = [_]prism.Track{.{ .fixed = 1 }};
    const place = [_]prism.GridPos{.{}};
    var grid = try prism.Grid.init(&cols, &rows, &inner, &place);
    var card = prism.Card.init("Sideways", &grid.control);
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &ring);
    const Job = struct {
        hwnd: HWND,

        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            var buf: [256]u8 = undefined;
            var moved: i32 = 0;
            const el = try uiaMust(ui, top.?, "Long");
            defer com.release(el);
            const tp = uiaPattern(com.IUIAutomationTextPattern, el, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(tp);
            var doc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.get_DocumentRange(tp, &doc));
            defer com.release(doc.?);
            try testing.expectEqualStrings(long, try uiaRangeText(doc.?, &buf));

            // the caret is at the end, so the tail is what is drawn: the visible range is the end of the text, not all of it
            const tail = try std.testing.allocator.dupe(u8, try uiaVisibleText(tp, &buf));
            defer std.testing.allocator.free(tail);
            try testing.expect(tail.len > 0 and tail.len < long.len);
            try testing.expect(std.mem.endsWith(u8, long, tail));

            // the start of the text is scrolled off: it has no box; the end has one
            const home = try uiaCollapsed(doc.?);
            defer com.release(home);
            var rects: ?*com.SAFEARRAY = null;
            try testing.expectEqual(com.S_OK, home.vtbl.GetBoundingRectangles(home, &rects));
            var rv: [32]f64 = undefined;
            try testing.expectEqual(@as(usize, 0), com.takeDoubles(rects.?, &rv).len);

            // ScrollIntoView on the start: the visible range now begins the text
            try testing.expectEqual(com.S_OK, home.vtbl.ScrollIntoView(home, 1));
            vPump(100);
            const head = try std.testing.allocator.dupe(u8, try uiaVisibleText(tp, &buf));
            defer std.testing.allocator.free(head);
            try testing.expect(head.len > 0 and head.len < long.len);
            try testing.expect(std.mem.startsWith(u8, long, head));
            try testing.expect(!std.mem.eql(u8, head, tail));
            try testing.expectEqual(com.S_OK, home.vtbl.GetBoundingRectangles(home, &rects));
            try testing.expectEqual(@as(usize, 4), com.takeDoubles(rects.?, &rv).len); // now it has its box

            // a point on a character finds it: the third character is at the box of the range [2, 3)
            const third = try uiaCollapsed(doc.?);
            defer com.release(third);
            try testing.expectEqual(com.S_OK, third.vtbl.Move(third, uia_unit.character, 2, &moved));
            try testing.expectEqual(com.S_OK, third.vtbl.ExpandToEnclosingUnit(third, uia_unit.character));
            try testing.expectEqualStrings("2", try uiaRangeText(third, &buf));
            try testing.expectEqual(com.S_OK, third.vtbl.GetBoundingRectangles(third, &rects));
            const got = com.takeDoubles(rects.?, &rv);
            try testing.expectEqual(@as(usize, 4), got.len);
            var at: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.RangeFromPoint(tp, .{ .x = @as(i32, @intFromFloat(got[0] + got[2] / 2)), .y = @as(i32, @intFromFloat(got[1] + got[3] / 2)) }, &at));
            defer com.release(at.?);
            try testing.expectEqual(com.S_OK, at.?.vtbl.ExpandToEnclosingUnit(at.?, uia_unit.character));
            try testing.expectEqualStrings("2", try uiaRangeText(at.?, &buf));

            // ScrollIntoView on the end at the right edge, then Select at the start: moving the caret brings the view back
            const end = try uiaCollapsed(doc.?);
            defer com.release(end);
            try testing.expectEqual(com.S_OK, end.vtbl.MoveEndpointByUnit(end, 1, uia_unit.document, 1, &moved)); // End to the document's end
            try testing.expectEqual(com.S_OK, end.vtbl.MoveEndpointByRange(end, 0, end, 1)); // Start to End: collapsed at the end
            try testing.expectEqual(com.S_OK, end.vtbl.ScrollIntoView(end, 0));
            vPump(100);
            try testing.expect(std.mem.endsWith(u8, try uiaVisibleText(tp, &buf), "z"));
            try testing.expectEqual(com.S_OK, home.vtbl.Select(home));
            vPump(100);
            try testing.expect(std.mem.startsWith(u8, try uiaVisibleText(tp, &buf), "0123456789"));
            try testing.expectEqual(com.S_OK, end.vtbl.Select(end));
            vPump(100);
            try testing.expect(std.mem.endsWith(u8, try uiaVisibleText(tp, &buf), "z"));
        }
    };
    var job = Job{ .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "island pointer (real Windows): a drag held past a TextInput's left edge keeps scrolling on the sync tick, one step per repeat, and stops at the release" {
    var field = prism.TextInput.init();
    field.control.name = "Drag";
    field.setText("0123456789abcdefghijklmnopqrstuvwxyz");
    var ring_items = [_]*prism.Control{&field.control};
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify island drag repeat", 520, 200);
    defer {
        w.close();
        w.deinit();
    }
    var inner = [_]*prism.Control{&field.control};
    const cols = [_]prism.Track{.{ .fixed = 14 }};
    const rows = [_]prism.Track{.{ .fixed = 1 }};
    const place = [_]prism.GridPos{.{}};
    var grid = try prism.Grid.init(&cols, &rows, &inner, &place);
    var card = prism.Card.init("Drag", &grid.control);
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &ring);
    w.startSync(); // the tick that repeats a held press
    const font = odFontFor(w.dpi);
    const at = vIslandPointFor(&w, isl, &field.control) orelse return error.FieldNotReachable;
    const mk = struct {
        fn lp(x: i32, y: i32) isize {
            return (@as(isize, y) << 16) | @as(isize, x & 0xFFFF);
        }
    }.lp;
    // press on the sixth shown character, then take the pointer left of the island
    const press_x = at.x + 5 * @as(i32, @intCast(font.cellW()));
    try testing.expect(field.first > 0);
    _ = SendMessageW(isl.hwnd, w32.WM_LBUTTONDOWN, 1, mk(press_x, at.y));
    vPump(20);
    const anchor = field.ed.caret;
    try testing.expectEqual(@as(?usize, null), field.ed.anchor);
    _ = SendMessageW(isl.hwnd, w32.WM_MOUSEMOVE, 1, mk(-60, at.y));
    vPump(30);
    const edge = field.ed.caret; // a real move past the edge only clamped to the first shown boundary
    try testing.expect(edge <= anchor);
    // held still: the 50 ms tick repeats it, a cluster per repeat
    vPump(600);
    // one step per 50 ms tick, the timer's rounding included: 600 ms is about eleven, a halved rate (every other tick) about six
    try testing.expect(field.ed.caret + 9 <= edge);
    try testing.expectEqual(@as(?usize, anchor), field.ed.anchor);
    try testing.expect(field.first < edge);
    // the release ends it: no further steps
    _ = SendMessageW(isl.hwnd, w32.WM_LBUTTONUP, 0, mk(-60, at.y));
    vPump(30);
    const stopped = field.ed.caret;
    vPump(300);
    try testing.expectEqual(stopped, field.ed.caret);
}

test "uia text: a client follows a Repl's typing and reads its geometry: the input row has its box and a point, the undrawn partial line none, and ScrollIntoView scrolls a Repl and a Console" {
    var shell = prism.Repl.init();
    shell.control.name = "Shell";
    shell.console.prompt = "% ";
    var log = prism.Console.init();
    log.control.name = "Output";
    var nb: [8]u8 = undefined;
    for (0..10) |i| {
        shell.console.appendLine(std.fmt.bufPrint(&nb, "r{d:0>2}", .{i}) catch "");
        log.appendLine(std.fmt.bufPrint(&nb, "c{d:0>2}", .{i}) catch "");
    }
    shell.console.append("par"); // an open partial line: never drawn
    var ring_items = [_]*prism.Control{&shell.control};
    var ring = prism.FocusRing.init(&ring_items);
    var w = try Window.open("verify uia repl", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var inner = [_]*prism.Control{ &shell.control, &log.control };
    const cols = [_]prism.Track{.{ .star = 1 }};
    const rows = [_]prism.Track{ .{ .fixed = 5 }, .{ .fixed = 5 } };
    const place = [_]prism.GridPos{ .{ .row = 0 }, .{ .row = 1 } };
    var grid = try prism.Grid.init(&cols, &rows, &inner, &place);
    var card = prism.Card.init("Repl", &grid.control);
    var outer = [_]*prism.Control{&card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &ring);
    var sink = UiaSink{};
    const Job = struct {
        shell: *prism.Repl,
        win: *Window,
        sink: *UiaSink,
        hwnd: HWND,
        /// 0: nothing asked; 1: the window's thread types "ls"; 2: done.
        req: std.atomic.Value(u32) = .init(0),

        pub fn tick(self: *@This()) void {
            if (self.req.load(.acquire) != 1) return;
            self.shell.console.appendInput("ls");
            self.win.sync();
            self.req.store(2, .release);
        }

        /// The texts of the visible ranges of `tp`.
        fn visibleTexts(tp: *com.IUIAutomationTextPattern, bufs: *[2][128]u8, texts: *[2][]const u8) !usize {
            var vis: ?*com.IUIAutomationTextRangeArray = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.GetVisibleRanges(tp, &vis));
            defer com.release(vis.?);
            var n: i32 = 0;
            try testing.expectEqual(com.S_OK, vis.?.vtbl.get_Length(vis.?, &n));
            for (0..@min(@as(usize, @intCast(n)), 2)) |i| {
                var one: ?*com.IUIAutomationTextRange = null;
                try testing.expectEqual(com.S_OK, vis.?.vtbl.GetElement(vis.?, @intCast(i), &one));
                defer com.release(one.?);
                texts[i] = try uiaRangeText(one.?, &bufs[i]);
            }
            return @intCast(n);
        }

        fn run(self: *@This()) !void {
            const s = self.sink;
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            defer _ = ui.au.vtbl.RemoveAllEventHandlers(ui.au);
            var buf: [256]u8 = undefined;
            var bufs: [2][128]u8 = undefined;
            var texts: [2][]const u8 = undefined;
            var moved: i32 = 0;
            const el = try uiaMust(ui, top.?, "Shell");
            defer com.release(el);
            const tp = uiaPattern(com.IUIAutomationTextPattern, el, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(tp);
            var supported: i32 = -1;
            try testing.expectEqual(com.S_OK, tp.vtbl.get_SupportedTextSelection(tp, &supported));
            try testing.expectEqual(@as(i32, 1), supported); // the input caret is the one selection
            var doc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.get_DocumentRange(tp, &doc));
            defer com.release(doc.?);
            try testing.expectEqualStrings("r00\nr01\nr02\nr03\nr04\nr05\nr06\nr07\nr08\nr09\npar\n% ", try uiaRangeText(doc.?, &buf));

            // the visible ranges: the four scrollback lines drawn, apart from the input row; the undrawn partial line is in neither
            try testing.expectEqual(@as(usize, 2), try visibleTexts(tp, &bufs, &texts));
            try testing.expectEqualStrings("r06\nr07\nr08\nr09\n", texts[0]);
            try testing.expectEqualStrings("% ", texts[1]);
            try s.attachText(ui, top.?);

            self.req.store(1, .release);
            const end = GetTickCount64() + 5000;
            while (self.req.load(.acquire) != 2 and GetTickCount64() < end) Sleep(5);
            try testing.expectEqual(@as(u32, 2), self.req.load(.acquire));
            try testing.expect(s.waitFor(.automation, uia_evt.text_changed, "Shell") != null);
            try testing.expect(s.waitFor(.automation, uia_evt.text_selection_changed, "Shell") != null); // the input caret moved with the typing
            var again: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.get_DocumentRange(tp, &again));
            defer com.release(again.?);
            try testing.expectEqualStrings("r00\nr01\nr02\nr03\nr04\nr05\nr06\nr07\nr08\nr09\npar\n% ls", try uiaRangeText(again.?, &buf));
            var sel: ?*com.IUIAutomationTextRangeArray = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.GetSelection(tp, &sel));
            defer com.release(sel.?);
            var one: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, sel.?.vtbl.GetElement(sel.?, 0, &one));
            defer com.release(one.?);
            try testing.expectEqualStrings("", try uiaRangeText(one.?, &buf));
            var cmp: i32 = -9;
            try testing.expectEqual(com.S_OK, one.?.vtbl.CompareEndpoints(one.?, 0, again.?, 1, &cmp));
            try testing.expectEqual(@as(i32, 0), cmp);

            // the caret has a box, on the control's bottom row, and a point there finds the input row (not the undrawn partial line)
            var er: com.Rect = undefined;
            try testing.expectEqual(com.S_OK, el.vtbl.get_CurrentBoundingRectangle(el, &er));
            var rects: ?*com.SAFEARRAY = null;
            try testing.expectEqual(com.S_OK, one.?.vtbl.GetBoundingRectangles(one.?, &rects));
            var rv: [16]f64 = undefined;
            const got = com.takeDoubles(rects.?, &rv);
            try testing.expectEqual(@as(usize, 4), got.len);
            try testing.expect(got[3] > 0 and got[1] + got[3] <= @as(f64, @floatFromInt(er.bottom)) + 1);
            try testing.expect(got[1] >= @as(f64, @floatFromInt(er.bottom)) - 2 * got[3]); // the last row of the control
            var at: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, tp.vtbl.RangeFromPoint(tp, .{ .x = @as(i32, @intFromFloat(got[0])) - 1, .y = @as(i32, @intFromFloat(got[1] + got[3] / 2)) }, &at));
            defer com.release(at.?);
            try testing.expectEqual(com.S_OK, at.?.vtbl.ExpandToEnclosingUnit(at.?, uia_unit.line));
            try testing.expectEqualStrings("% ls", try uiaRangeText(at.?, &buf));

            // ScrollIntoView on the Repl: the scrollback moves (the input row stays its own range), top and bottom
            const first = try uiaCollapsed(doc.?);
            defer com.release(first);
            try testing.expectEqual(com.S_OK, first.vtbl.ScrollIntoView(first, 1));
            vPump(100);
            try testing.expectEqual(@as(usize, 2), try visibleTexts(tp, &bufs, &texts));
            try testing.expectEqualStrings("r00\nr01\nr02\nr03\n", texts[0]);
            try testing.expectEqualStrings("% ls", texts[1]);
            try testing.expectEqual(com.S_OK, first.vtbl.Move(first, uia_unit.line, 5, &moved));
            try testing.expectEqual(com.S_OK, first.vtbl.ScrollIntoView(first, 0)); // r05 at the bottom
            vPump(100);
            _ = try visibleTexts(tp, &bufs, &texts);
            try testing.expectEqualStrings("r02\nr03\nr04\nr05\n", texts[0]);

            // ... and on a Console: c04 at the top
            const out = try uiaMust(ui, top.?, "Output");
            defer com.release(out);
            const otp = uiaPattern(com.IUIAutomationTextPattern, out, uia_pat.text, &com.IID_IUIAutomationTextPattern) orelse return error.NoText;
            defer com.release(otp);
            var odoc: ?*com.IUIAutomationTextRange = null;
            try testing.expectEqual(com.S_OK, otp.vtbl.get_DocumentRange(otp, &odoc));
            defer com.release(odoc.?);
            try testing.expectEqualStrings("c00\nc01\nc02\nc03\nc04\nc05\nc06\nc07\nc08\nc09\n", try uiaRangeText(odoc.?, &buf)); // no input row
            const oc = try uiaCollapsed(odoc.?);
            defer com.release(oc);
            try testing.expectEqual(com.S_OK, oc.vtbl.Move(oc, uia_unit.line, 4, &moved));
            try testing.expectEqual(com.S_OK, oc.vtbl.ScrollIntoView(oc, 1));
            vPump(100);
            try testing.expectEqual(@as(usize, 1), try visibleTexts(otp, &bufs, &texts));
            try testing.expectEqualStrings("c04\nc05\nc06\nc07\n", texts[0]);
        }
    };
    var job = Job{ .shell = &shell, .win = &w, .sink = &sink, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

fn uiaNobodyListens() bool {
    return false;
}

test "uia events: none is raised, built or logged while no client listens; the same changes raise once one does" {
    var fx = UiaPatFixture{};
    fx.init();
    var w = try Window.open("verify uia quiet", 520, 380);
    defer {
        w.close();
        w.deinit();
    }
    var outer = [_]*prism.Control{&fx.card.control};
    var root = prism.StackPanel.init(&outer);
    const isl = try uiaOpenIsland(&w, &root.control, &fx.ring);
    var sink = UiaSink{};
    const Job = struct {
        sink: *UiaSink,
        island: *uia.Island,
        hwnd: HWND,
        fn run(self: *@This()) !void {
            const s = self.sink;
            const ui = try UiaClient.open();
            defer ui.close();
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.hwnd, &top));
            defer com.release(top.?);
            defer _ = ui.au.vtbl.RemoveAllEventHandlers(ui.au);
            const wrap = try uiaMust(ui, top.?, "Wrap");
            defer com.release(wrap);
            const one = try uiaMust(ui, top.?, "One");
            defer com.release(one);
            try s.attach(ui, top.?);
            const tg = uiaPattern(com.IUIAutomationTogglePattern, wrap, uia_pat.toggle, &com.IID_IUIAutomationTogglePattern) orelse return error.NoToggle;
            defer com.release(tg);

            // handlers are registered, but the island is told nobody listens: toggles and a ring move raise nothing at all
            self.island.host.listening = uiaNobodyListens;
            try testing.expectEqual(com.S_OK, tg.vtbl.Toggle(tg));
            try testing.expectEqual(com.S_OK, tg.vtbl.Toggle(tg));
            try testing.expectEqual(com.S_OK, one.vtbl.SetFocus(one));
            Sleep(400);
            try testing.expectEqual(@as(u32, 0), self.island.raised);
            try testing.expect(s.find(.property, uia_prop.toggle_state, "") == null);
            // and the table a read sees is still the tree as the last sync left it (marked stale, rebuilt by the read)
            var st: i32 = -1;
            try testing.expectEqual(com.S_OK, tg.vtbl.get_CurrentToggleState(tg, &st));
            try testing.expectEqual(@as(i32, 0), st);

            // a client is listening again: the next change raises, and only what changed since (not the two toggles missed)
            self.island.host.listening = uia.clientsListening;
            try testing.expectEqual(com.S_OK, tg.vtbl.Toggle(tg));
            const t = s.waitFor(.property, uia_prop.toggle_state, "Wrap") orelse return error.NoToggleEvent;
            try testing.expectEqual(@as(i32, 1), s.log[t].int);
            try testing.expect(self.island.raised > 0);
        }
    };
    var job = Job{ .sink = &sink, .island = isl.od_data.?.uiaIsland(isl.hwnd) orelse return error.NoUia, .hwnd = isl.hwnd };
    try uiaOnWorker(&job);
}

test "uia events: a popup shell's controls are reachable from the shell, and the top-level window's from its handle" {
    var fx = UiaFixture{ .card = undefined, .text = undefined, .save = undefined, .remember = undefined };
    fx.init();
    var main_label = prism.TextBlock.init("main");
    var layer = prism.OverlayLayer{};
    var w = try Window.open("verify uia popup", 500, 400);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&main_label.control);
    w.setOverlay(&layer);
    var pop = prism.Popup.init(&fx.card.control);
    _ = try layer.push(&pop.control, .{ .x = 10, .y = 10, .w = 260, .h = 160 }, null);
    w.sync();
    vPump(80);
    const shell = w.shellHwndFor(&pop.control);
    try testing.expect(shell != null);
    const Job = struct {
        shell: HWND,
        top: HWND,
        fn run(self: *@This()) !void {
            const ui = try UiaClient.open();
            defer ui.close();
            var el: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.shell, &el));
            defer com.release(el.?);
            const save = try uiaMust(ui, el.?, "Save");
            defer com.release(save);
            const rem = try uiaMust(ui, el.?, "Remember me");
            defer com.release(rem);
            try testing.expect(uiaPattern(com.IUIAutomationTogglePattern, rem, uia_pat.toggle, &com.IID_IUIAutomationTogglePattern) != null);
            var top: ?*com.IUIAutomationElement = null;
            try testing.expectEqual(com.S_OK, ui.au.vtbl.ElementFromHandle(ui.au, self.top, &top));
            defer com.release(top.?);
            const lbl = uiaFind(ui, top.?, "main");
            try testing.expect(lbl != null);
            if (lbl) |l| com.release(l);
        }
    };
    var job = Job{ .shell = shell, .top = w.hwnd };
    try uiaOnWorker(&job);
}

fn vEnv(name: [*:0]const u16, buf: []u8) ?[]const u8 {
    var wbuf: [300]u16 = undefined;
    const n = GetEnvironmentVariableW(name, &wbuf, wbuf.len);
    if (n == 0 or n >= wbuf.len) return null;
    const len = std.unicode.utf16LeToUtf8(buf, wbuf[0..n]) catch return null;
    return buf[0..len];
}

/// Does `<dir>\<name>` exist?
fn vFileIn(dir: []const u8, name: []const u8) bool {
    var path: [400]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "{s}\\{s}", .{ dir, name }) catch return false;
    var wpath: [400]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wpath, p) catch return false;
    wpath[n] = 0;
    const f = CreateFileW(@ptrCast(&wpath), 0x80000000, 7, null, 3, 0x80, null);
    if (f == null or @intFromPtr(f) == std.math.maxInt(usize)) return false;
    _ = CloseHandle(f);
    return true;
}

/// Create `<dir>\<name>` holding `text`.
fn vWriteIn(dir: []const u8, name: []const u8, text: []const u8) void {
    var path: [400]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "{s}\\{s}", .{ dir, name }) catch return;
    var wpath: [400]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wpath, p) catch return;
    wpath[n] = 0;
    const f = CreateFileW(@ptrCast(&wpath), 0x40000000, 0, null, 2, 0x80, null);
    if (f == null or @intFromPtr(f) == std.math.maxInt(usize)) return;
    defer _ = CloseHandle(f);
    var wrote: DWORD = 0;
    _ = WriteFile(f, text.ptr, @intCast(text.len), &wrote, null);
}

// The window `tools/nvda/win32-nvda-check.sh` reads with a portable NVDA (U4, 01M9V871W): an island (a Card with a button and a checkbox) beside a native
// radio group in a GroupBox, and a Console of three lines and a soft-wrapped TextArea in a Card of their own (read line by line, 01M9VPQDG and 01M9VVWG4). Held open until `<PRISM_NVDA_DIR>\stop` exists (or 4 minutes); nothing runs without the variable.
test "nvda target: the window the NVDA drive reads, held open while PRISM_NVDA_DIR holds no stop file" {
    var dir_buf: [300]u8 = undefined;
    const dir = vEnv(std.unicode.utf8ToUtf16LeStringLiteral("PRISM_NVDA_DIR"), &dir_buf) orelse return error.SkipZigTest;
    var fx = UiaFixture{ .card = undefined, .text = undefined, .save = undefined, .remember = undefined };
    fx.init();
    var sig = prism.Signal(usize).init(0);
    var r0 = prism.RadioButton.init("Small", 0, &sig);
    var r1 = prism.RadioButton.init("Large", 1, &sig);
    var rkids = [_]*prism.Control{ &r0.control, &r1.control };
    var rstack = prism.StackPanel.init(&rkids);
    var gb = prism.GroupBox.init("Size", &rstack.control);
    var log = prism.Console.init(); // read line by line through the Text pattern (01M9VPQDG)
    log.control.name = "Log";
    log.appendLine("build started");
    log.appendLine("build ok");
    log.appendLine("tests passed");
    var notes = prism.TextArea.init(); // one paragraph that soft-wraps: read by line, NVDA speaks a screen row (01M9VVWG4)
    notes.control.name = "Notes";
    try notes.setText("aa01 aa02 aa03 aa04 aa05 aa06 aa07 aa08 aa09 aa10 aa11 aa12 aa13 aa14 aa15 aa16 aa17 aa18 aa19 aa20 aa21 aa22 aa23 aa24 aa25 aa26 aa27 aa28 aa29 aa30 aa31 aa32 aa33 aa34 aa35 aa36 aa37 aa38 aa39 aa40");
    var lkids = [_]*prism.Control{ &log.control, &notes.control };
    var lstack = prism.StackPanel.init(&lkids);
    var lcard = prism.Card.init("Output", &lstack.control);
    var kids = [_]*prism.Control{ &fx.card.control, &gb.control, &lcard.control };
    var root = prism.StackPanel.init(&kids);
    var items = [_]*prism.Control{ &fx.save.control, &fx.remember.control };
    var ring = prism.FocusRing.init(&items);
    var w = try Window.open("prism nvda target", 520, 420);
    defer {
        w.close();
        w.deinit();
    }
    try w.present(&root.control);
    w.setFocusRing(&ring);
    w.sync();
    vPump(200);
    var hb: [64]u8 = undefined;
    vWriteIn(dir, "target.txt", std.fmt.bufPrint(&hb, "{x}\n", .{@intFromPtr(w.hwnd)}) catch "");
    const end = GetTickCount64() + 240_000;
    while (GetTickCount64() < end and !vFileIn(dir, "stop")) vPump(100);
}

// `PRISM_W2_SHOT=<prefix>` saves the matrix under four looks as `<prefix><look>-A.bmp` / `-B.bmp`: what each native control painted for itself
// (`vComposeClient`), for a person to look at when the docs table is refreshed. Nothing runs without the variable.
test "W2 pictures: the control matrix under a dark theme, a light theme, the system theme and a style, saved when PRISM_W2_SHOT is set" {
    var prefix_buf: [200]u8 = undefined;
    if (vShotPrefix(&prefix_buf) == null) return error.SkipZigTest;
    const looks = [_]struct { name: []const u8, t: ?*const prism.Theme, st: prism.Style }{
        .{ .name = "dark", .t = &prism.theme.default, .st = .{} },
        .{ .name = "light", .t = &prism.theme.light, .st = .{} },
        .{ .name = "system", .t = null, .st = .{} },
        .{ .name = "style", .t = null, .st = .{ .fg = .red, .bg = .blue } },
    };
    for (looks) |look| {
        var m = Matrix2{ .arena = std.heap.ArenaAllocator.init(testing.allocator) };
        defer m.arena.deinit();
        try m.build();
        for ([_]MatrixHalf{ .a, .b }) |which| {
            var w = try vOpenMatrix(&m, look.t, look.st, which);
            defer {
                w.close();
                w.deinit();
            }
            var nb: [64]u8 = undefined;
            try vShot(&w, try std.fmt.bufPrint(&nb, "{s}-{s}", .{ look.name, if (which == .a) "A" else "B" }));
        }
    }
}
