//! Win32 native-widget backend (the `prism_win32` module) — BASELINE. The native projection's idea: the
//! same `Control` tree drives real USER32 widgets (an HWND per node) instead of a cell `Surface`. This
//! first slice is just the top-level **window + title bar wrapper**: register a class, create a captioned
//! overlapped window (the OS draws the title bar — caption text, system menu, min/max/close, resize
//! frame), show it, and pump messages until it's closed. Body controls (child HWNDs mapped from the tree)
//! come later; this is the chrome the rest grows on. Raw `user32`/`kernel32` externs (like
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
const BM_SETCHECK: UINT = 0x00F1;
const SYNC_TIMER_ID: UINT_PTR = 1; // our reactive-sync tick (Window.startSync installs it)
const SYNC_TIMER_MS: UINT = 50; // ~20 Hz: cheap, and sync only touches controls flagged dirty
const COLOR_WINDOW: usize = 5;
const IDC_ARROW: usize = 32512;
const DEFAULT_GUI_FONT: i32 = 17;
const GWLP_USERDATA: i32 = -21;
const MAX_WIDGETS = 128;

// A realized widget: the control it came from, its child HWND, and its kind (for resize + WM_COMMAND).
const WidgetEntry = struct { control: *prism.Control, hwnd: HWND, kind: prism.WidgetKind };

// The standard child-control window classes.
const cls_static: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("STATIC");
const cls_button: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("BUTTON");
const cls_edit: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("EDIT");
const cls_progress: [*:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("msctls_progress32");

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

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("PrismWindow");
var class_registered = false;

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
            // A child widget was activated (button click / checkbox toggle). LOWORD(wParam) is the
            // control id we assigned = its widget index + 1 ⇒ drive the bound control by verb.
            if (windowFromHwnd(hwnd)) |w| w.onCommand(@truncate(wparam));
            return 0;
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

pub const Window = struct {
    hwnd: HWND,
    hinst: HINSTANCE,
    root: ?*prism.Control = null, // the projected tree (for resize relayout)
    n_widgets: usize = 0,
    widgets: [MAX_WIDGETS]WidgetEntry = undefined, // control → child-HWND map (resize + WM_COMMAND)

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
                .hbrBackground = @ptrFromInt(COLOR_WINDOW + 1), // the standard window-background brush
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

    /// Update the title-bar caption text.
    pub fn setTitle(self: *Window, title: []const u8) !void {
        var buf: [256]u16 = undefined;
        _ = SetWindowTextW(self.hwnd, try toWide(&buf, title));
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
                // INTERIM placeholder (STATIC, no new constants) — proper native mappings
                // (radio→BS_AUTORADIOBUTTON, combo→COMBOBOX, slider→trackbar, group→BS_GROUPBOX,
                // tab→SysTabControl32) land with the wave-2 win32 feature-surface agent.
                .radio, .combo, .slider, .group, .tab => .{ cls_static, WS_CHILD | WS_VISIBLE | SS_LEFT },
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
                if (spec.kind == .checkbox and spec.checked) _ = SendMessageW(child, BM_SETCHECK, 1, 0);
                if (spec.kind == .progress) {
                    _ = SendMessageW(child, PBM_SETRANGE32, 0, PROGRESS_RANGE);
                    _ = SendMessageW(child, PBM_SETPOS, progressPos(spec.value), 0);
                }
                if (self.n_widgets < self.widgets.len) {
                    self.widgets[self.n_widgets] = .{ .control = c, .hwnd = child, .kind = spec.kind };
                    self.n_widgets += 1;
                }
            }
        }
        for (c.vtable.children(c)) |child| try self.realize(child);
    }

    /// Re-lay-out the tree for the current client size and move every child widget to its new rect.
    fn relayout(self: *Window) void {
        if (self.root == null) return;
        self.layoutTree();
        for (self.widgets[0..self.n_widgets]) |e| {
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
                .label, .button, .edit => {
                    var buf: [512]u16 = undefined;
                    if (toWide(&buf, spec.text)) |wide| {
                        _ = SetWindowTextW(e.hwnd, wide);
                    } else |_| {}
                },
                .checkbox => {
                    _ = SendMessageW(e.hwnd, BM_SETCHECK, if (spec.checked) 1 else 0, 0);
                },
                .progress => {
                    _ = SendMessageW(e.hwnd, PBM_SETPOS, progressPos(spec.value), 0);
                },
                .radio, .combo, .slider, .group, .tab => {}, // INTERIM — sync lands with the win32 agent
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

    /// A child widget was activated: drive its control by verb (button → invoke, checkbox → toggle), so
    /// the click runs the SAME cap-checked action path an agent or the keyboard would.
    fn onCommand(self: *Window, id: u16) void {
        if (id == 0 or id > self.n_widgets) return;
        const e = self.widgets[id - 1];
        const verb: prism.Verb = switch (e.kind) {
            .button => .invoke,
            .checkbox => .toggle, // the native auto-checkbox already flipped its own display; mirror it
            .label, .edit, .progress => return, // not WM_COMMAND-activated leaves (EDIT change handled elsewhere)
            .radio, .combo, .slider, .group, .tab => return, // INTERIM — command routing lands with the win32 agent
        };
        prism.invokeAction(e.control, verb, .{}) catch {}; // denied (cap-gated) ⇒ no effect
    }

    /// Run the standard message loop until the window is closed (WM_QUIT). Blocks.
    pub fn pumpUntilClosed(self: *Window) void {
        _ = self;
        var msg: MSG = undefined;
        while (GetMessageW(&msg, null, 0, 0) > 0) {
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
    }
};
