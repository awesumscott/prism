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

const WS_OVERLAPPEDWINDOW: DWORD = 0x00CF0000; // caption + sysmenu + thickframe + min/max box
const WS_CHILD: DWORD = 0x40000000;
const WS_VISIBLE: DWORD = 0x10000000;
const SS_LEFT: DWORD = 0x0000;
const BS_PUSHBUTTON: DWORD = 0x0000;
const BS_AUTOCHECKBOX: DWORD = 0x0003;
const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
const SW_SHOW: i32 = 5;
const WM_DESTROY: UINT = 0x0002;
const WM_SIZE: UINT = 0x0005;
const WM_COMMAND: UINT = 0x0111;
const WM_SETFONT: UINT = 0x0030;
const BM_SETCHECK: UINT = 0x00F1;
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

// BASELINE pixel layout metrics. Native widgets are placed in pixels, so the layout pass runs with a
// pixel `LayoutContext` (a control's `measure` then returns pixel sizes). This is a fixed cell→pixel
// approximation (no GDI text measurement yet — that's the noted hard cost); real per-font measurement
// via GetTextExtentPoint32W is a later refinement.
const CHAR_W: u16 = 8;
const CHAR_H: u16 = 20;
fn pxTextWidth(s: []const u8) u16 {
    return prism.unicode.displayWidth(s) *| CHAR_W;
}
const layout_px = prism.LayoutContext{ .textWidth = pxTextWidth, .line_height = CHAR_H, .unit_w = CHAR_W, .unit_h = CHAR_H };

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
        self.layoutTree();
        try self.realize(root);
    }

    fn layoutTree(self: *Window) void {
        const root = self.root orelse return;
        var rc: RECT = undefined;
        _ = GetClientRect(self.hwnd, &rc);
        const w: u16 = @intCast(@max(0, rc.right - rc.left));
        const h: u16 = @intCast(@max(0, rc.bottom - rc.top));
        _ = root.measure(.{ .w = w, .h = h }, layout_px);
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

    /// A child widget was activated: drive its control by verb (button → invoke, checkbox → toggle), so
    /// the click runs the SAME cap-checked action path an agent or the keyboard would.
    fn onCommand(self: *Window, id: u16) void {
        if (id == 0 or id > self.n_widgets) return;
        const e = self.widgets[id - 1];
        const verb: prism.Verb = switch (e.kind) {
            .button => .invoke,
            .checkbox => .toggle, // the native auto-checkbox already flipped its own display; mirror it
            .label => return,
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
