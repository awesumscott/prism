//! win32-drive: the out-of-process half of the real-Windows validation checklist (tracker 01M8QEP4K; task 01M8XMDMH).
//!
//! A cross-built Windows exe, run through WSL interop (`scripts/win32-drive.sh`). It starts the win32 gallery
//! (`prism-win32_gallery.exe`), its no-manifest twin (`prism-win32_gallery_nomanifest.exe`) and optionally
//! `trk-gui --mode native`, finds their top-level windows, and drives them with SendMessage/PostMessage ONLY:
//! never SendInput, never the foreground, never a screen read (an interop-launched exe is never the foreground
//! window; PrintWindow(PW_RENDERFULLCONTENT) captures a window that is behind or off-screen).
//!
//! What it does per gallery exe: reads the event log (the log pane is a native multi-line EDIT, read with
//! WM_GETTEXT), walks every tab page (TCM_SETCURSEL, then the TCN_SELCHANGE WM_NOTIFY the user's click would raise,
//! its NMHDR written into the gallery's own address space), saves a PNG of each page, then asserts checklist
//! item 17 (the native combo's dropdown opens and its list has room for the rows, with and without the comctl32-v6
//! manifest) and proves a click reaches the model by reading it back off the log (item 16's "Swap items").
//! Item 19 (trk-gui's native table) is driven by key messages and must stay alive and exit 0 on WM_CLOSE.
//!
//! Every process it starts is in one kill-on-close job object and is terminated on the way out, so a failed or
//! crashed run leaves no window behind. Exit code: 0 only when no check failed.
//!
//! `--web-demo EXE` (tracker 01M8XMCPN, docs/desktop-host.md) drives the desktop window host instead: `web_demo --mode window`
//! built with `-Ddesktop=wgz`. It asserts the window opens and renders (a PrintWindow capture of many colours, whose
//! animated picture changes between captures), that posted mouse and character messages reach the program (a click on
//! the TextInput and two posted characters change its row; a click on Pause freezes the picture), and that a posted
//! WM_CLOSE ends the process with exit code 0. `scripts/desktop-drive.sh` builds and runs it.
//!
//! Not in scripts/gate.sh: it needs a Windows desktop session. `zig build win32-drive` cross-builds it.

const std = @import("std");
const Allocator = std.mem.Allocator;

// ── Win32 surface (only what this tool uses) ─────────────────────────────────────────────────────────

const HANDLE = *anyopaque;
const HWND = *anyopaque;
const HDC = *anyopaque;
const BOOL = i32;
const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const POINT = extern struct { x: i32, y: i32 };
const WNDENUMPROC = *const fn (?HWND, isize) callconv(.winapi) BOOL;

const STARTUPINFOW = extern struct {
    cb: u32 = @sizeOf(STARTUPINFOW),
    lpReserved: ?[*:0]u16 = null,
    lpDesktop: ?[*:0]u16 = null,
    lpTitle: ?[*:0]u16 = null,
    dwX: u32 = 0,
    dwY: u32 = 0,
    dwXSize: u32 = 0,
    dwYSize: u32 = 0,
    dwXCountChars: u32 = 0,
    dwYCountChars: u32 = 0,
    dwFillAttribute: u32 = 0,
    dwFlags: u32 = 0,
    wShowWindow: u16 = 0,
    cbReserved2: u16 = 0,
    lpReserved2: ?*u8 = null,
    hStdInput: ?HANDLE = null,
    hStdOutput: ?HANDLE = null,
    hStdError: ?HANDLE = null,
};
const PROCESS_INFORMATION = extern struct { hProcess: ?HANDLE = null, hThread: ?HANDLE = null, dwProcessId: u32 = 0, dwThreadId: u32 = 0 };
const JOBOBJECT_EXTENDED_LIMIT_INFORMATION = extern struct {
    per_process_user_time: i64 = 0,
    per_job_user_time: i64 = 0,
    limit_flags: u32 = 0,
    min_working_set: usize = 0,
    max_working_set: usize = 0,
    active_process_limit: u32 = 0,
    affinity: usize = 0,
    priority_class: u32 = 0,
    scheduling_class: u32 = 0,
    io_counters: [6]u64 = @splat(0),
    process_memory_limit: usize = 0,
    job_memory_limit: usize = 0,
    peak_process_memory: usize = 0,
    peak_job_memory: usize = 0,
};
const BITMAPINFOHEADER = extern struct {
    size: u32 = @sizeOf(BITMAPINFOHEADER),
    width: i32,
    height: i32,
    planes: u16 = 1,
    bit_count: u16 = 32,
    compression: u32 = 0,
    size_image: u32 = 0,
    x_ppm: i32 = 0,
    y_ppm: i32 = 0,
    clr_used: u32 = 0,
    clr_important: u32 = 0,
};
const NMHDR = extern struct { hwndFrom: ?HWND, idFrom: usize, code: u32 };
/// TCITEMW on x64 (commctrl.h).
const TCITEMW = extern struct {
    mask: u32,
    dwState: u32,
    dwStateMask: u32,
    pszText: ?[*]u16,
    cchTextMax: i32,
    iImage: i32,
    lParam: isize,
};

extern "kernel32" fn CreateProcessW(?[*:0]const u16, ?[*:0]u16, ?*anyopaque, ?*anyopaque, BOOL, u32, ?*anyopaque, ?[*:0]const u16, *STARTUPINFOW, *PROCESS_INFORMATION) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateProcess(HANDLE, u32) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(HANDLE, u32) callconv(.winapi) u32;
extern "kernel32" fn GetExitCodeProcess(HANDLE, *u32) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CreateJobObjectW(?*anyopaque, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(HANDLE, i32, *anyopaque, u32) callconv(.winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(HANDLE, HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn VirtualAllocEx(HANDLE, ?*anyopaque, usize, u32, u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn VirtualFreeEx(HANDLE, *anyopaque, usize, u32) callconv(.winapi) BOOL;
extern "kernel32" fn WriteProcessMemory(HANDLE, *anyopaque, *const anyopaque, usize, ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn ReadProcessMemory(HANDLE, *const anyopaque, *anyopaque, usize, ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?HANDLE) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WriteFile(HANDLE, [*]const u8, u32, ?*u32, ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn CreateDirectoryW([*:0]const u16, ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetStdHandle(u32) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

extern "user32" fn EnumWindows(WNDENUMPROC, isize) callconv(.winapi) BOOL;
extern "user32" fn EnumChildWindows(?HWND, WNDENUMPROC, isize) callconv(.winapi) BOOL;
extern "user32" fn GetWindowThreadProcessId(HWND, ?*u32) callconv(.winapi) u32;
extern "user32" fn GetClassNameW(HWND, [*]u16, i32) callconv(.winapi) i32;
extern "user32" fn IsWindowVisible(HWND) callconv(.winapi) BOOL;
extern "user32" fn IsWindow(HWND) callconv(.winapi) BOOL;
extern "user32" fn IsIconic(HWND) callconv(.winapi) BOOL;
extern "user32" fn GetParent(HWND) callconv(.winapi) ?HWND;
extern "user32" fn GetDlgCtrlID(HWND) callconv(.winapi) i32;
extern "user32" fn GetWindowRect(HWND, *RECT) callconv(.winapi) BOOL;
extern "user32" fn ClientToScreen(HWND, *POINT) callconv(.winapi) BOOL;
extern "user32" fn SendMessageTimeoutW(HWND, u32, usize, isize, u32, u32, *usize) callconv(.winapi) isize;
extern "user32" fn PostMessageW(HWND, u32, usize, isize) callconv(.winapi) BOOL;
extern "user32" fn PrintWindow(HWND, HDC, u32) callconv(.winapi) BOOL;
extern "user32" fn GetWindowDC(?HWND) callconv(.winapi) ?HDC;
extern "user32" fn ReleaseDC(?HWND, HDC) callconv(.winapi) i32;
extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) BOOL;
extern "gdi32" fn CreateCompatibleDC(?HDC) callconv(.winapi) ?HDC;
extern "gdi32" fn CreateCompatibleBitmap(HDC, i32, i32) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn SelectObject(HDC, *anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteObject(*anyopaque) callconv(.winapi) BOOL;
extern "gdi32" fn DeleteDC(HDC) callconv(.winapi) BOOL;
extern "gdi32" fn GetDIBits(HDC, *anyopaque, u32, u32, ?*anyopaque, *BITMAPINFOHEADER, u32) callconv(.winapi) i32;

const WM_CLOSE: u32 = 0x0010;
const WM_SYSCOMMAND: u32 = 0x0112;
const SC_MINIMIZE: usize = 0xF020;
const WM_GETTEXT: u32 = 0x000D;
const WM_GETTEXTLENGTH: u32 = 0x000E;
const WM_NOTIFY: u32 = 0x004E;
const WM_KEYDOWN: u32 = 0x0100;
const WM_KEYUP: u32 = 0x0101;
const WM_CHAR: u32 = 0x0102;
const WM_MOUSEMOVE: u32 = 0x0200;
const WM_LBUTTONDOWN: u32 = 0x0201;
const WM_LBUTTONUP: u32 = 0x0202;
const BM_CLICK: u32 = 0x00F5;
const CB_GETCOUNT: u32 = 0x0146;
const CB_GETCURSEL: u32 = 0x0147;
const CB_GETDROPPEDSTATE: u32 = 0x0157;
const CB_GETITEMHEIGHT: u32 = 0x0154;
const CB_SHOWDROPDOWN: u32 = 0x014F;
const TCM_GETITEMCOUNT: u32 = 0x1304;
const TCM_GETCURSEL: u32 = 0x130B;
const TCM_SETCURSEL: u32 = 0x130C;
const TCM_GETITEMW: u32 = 0x133C;
const TCN_SELCHANGE: u32 = 0xFFFFFDD9;
const LVM_GETITEMCOUNT: u32 = 0x1004;
const LVM_GETNEXTITEM: u32 = 0x100C;
const SMTO_ABORTIFHUNG: u32 = 0x0002;
const PW_RENDERFULLCONTENT: u32 = 0x0002;
const STILL_ACTIVE: u32 = 259;
const VK_NEXT: usize = 0x22;
const VK_END: usize = 0x23;
const VK_HOME: usize = 0x24;
const VK_DOWN: usize = 0x28;
const VK_LEFT: usize = 0x25;
const VK_RIGHT: usize = 0x27;

// ── output and the verdict ───────────────────────────────────────────────────────────────────────────

var n_pass: u32 = 0;
var n_fail: u32 = 0;
var n_skip: u32 = 0;

fn out(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch buf[0..];
    if (GetStdHandle(@bitCast(@as(i32, -11)))) |h| _ = WriteFile(h, s.ptr, @intCast(s.len), null, null);
}

fn check(ok: bool, comptime fmt: []const u8, args: anytype) void {
    if (ok) n_pass += 1 else n_fail += 1;
    out("{s} ", .{if (ok) "PASS" else "FAIL"});
    out(fmt ++ "\n", args);
}

fn skip(comptime fmt: []const u8, args: anytype) void {
    n_skip += 1;
    out("SKIP ", .{});
    out(fmt ++ "\n", args);
}

// ── window helpers ───────────────────────────────────────────────────────────────────────────────────

const Collect = struct { list: *std.ArrayList(HWND), alloc: Allocator, pid: u32 = 0 };

fn collectCb(h: ?HWND, lp: isize) callconv(.winapi) BOOL {
    const c: *Collect = @ptrFromInt(@as(usize, @bitCast(lp)));
    const w = h orelse return 1;
    if (c.pid != 0) {
        var pid: u32 = 0;
        _ = GetWindowThreadProcessId(w, &pid);
        if (pid != c.pid) return 1;
    }
    c.list.append(c.alloc, w) catch return 0;
    return 1;
}

/// Every top-level window of `pid`.
fn topWindows(alloc: Allocator, pid: u32) []HWND {
    var list: std.ArrayList(HWND) = .empty;
    var c: Collect = .{ .list = &list, .alloc = alloc, .pid = pid };
    _ = EnumWindows(collectCb, @bitCast(@intFromPtr(&c)));
    return list.items;
}

/// Every descendant of `parent`.
fn descendants(alloc: Allocator, parent: HWND) []HWND {
    var list: std.ArrayList(HWND) = .empty;
    var c: Collect = .{ .list = &list, .alloc = alloc };
    _ = EnumChildWindows(parent, collectCb, @bitCast(@intFromPtr(&c)));
    return list.items;
}

fn classOf(h: HWND, buf: *[64]u8) []const u8 {
    var w: [64]u16 = undefined;
    const n = GetClassNameW(h, &w, 64);
    if (n <= 0) return "";
    const len = std.unicode.utf16LeToUtf8(buf, w[0..@intCast(n)]) catch return "";
    return buf[0..len];
}

fn hasClass(h: HWND, name: []const u8) bool {
    var b: [64]u8 = undefined;
    return std.ascii.eqlIgnoreCase(classOf(h, &b), name);
}

/// SendMessage that cannot hang the driver: null when the target did not answer in 5 s.
fn send(h: HWND, msg: u32, wp: usize, lp: isize) ?isize {
    var res: usize = 0;
    if (SendMessageTimeoutW(h, msg, wp, lp, SMTO_ABORTIFHUNG, 5000, &res) == 0) return null;
    return @bitCast(res);
}

fn windowText(alloc: Allocator, h: HWND) []const u8 {
    const len_raw = send(h, WM_GETTEXTLENGTH, 0, 0) orelse return "";
    if (len_raw <= 0) return "";
    const len: usize = @intCast(len_raw);
    const w = alloc.alloc(u16, len + 1) catch return "";
    const got = send(h, WM_GETTEXT, len + 1, @bitCast(@intFromPtr(w.ptr))) orelse return "";
    if (got <= 0) return "";
    return std.unicode.utf16LeToUtf8Alloc(alloc, w[0..@intCast(got)]) catch "";
}

fn wide(alloc: Allocator, s: []const u8) ![:0]u16 {
    return std.unicode.utf8ToUtf16LeAllocZ(alloc, s);
}

// ── processes ────────────────────────────────────────────────────────────────────────────────────────

var job: ?HANDLE = null;

fn makeJob() void {
    const j = CreateJobObjectW(null, null) orelse return;
    var info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = .{ .limit_flags = 0x2000 }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    if (SetInformationJobObject(j, 9, &info, @sizeOf(@TypeOf(info))) == 0) return;
    job = j;
}

const Proc = struct {
    h: HANDLE,
    pid: u32,
    name: []const u8,
    closed: bool = false,

    fn exitCode(self: *const Proc) ?u32 {
        var code: u32 = 0;
        if (GetExitCodeProcess(self.h, &code) == 0) return null;
        return if (code == STILL_ACTIVE) null else code;
    }

    /// Terminate if still running, then release the handle. Safe to call twice.
    fn kill(self: *Proc) void {
        if (self.closed) return;
        self.closed = true;
        if (self.exitCode() == null) {
            _ = TerminateProcess(self.h, 1);
            _ = WaitForSingleObject(self.h, 5000);
        }
        _ = CloseHandle(self.h);
    }
};

fn launch(alloc: Allocator, name: []const u8, exe: []const u8, extra: []const u8, cwd: ?[]const u8) ?Proc {
    const cmd = std.mem.print(alloc.alloc(u8, exe.len + extra.len + 8) catch return null, "\"{s}\" {s}", .{ exe, extra }) catch return null;
    const cmd_w = wide(alloc, cmd) catch return null;
    const cwd_w: ?[:0]u16 = if (cwd) |c| wide(alloc, c) catch return null else null;
    var si: STARTUPINFOW = .{ .dwFlags = 1, .wShowWindow = 4 }; // STARTF_USESHOWWINDOW, SW_SHOWNOACTIVATE
    var pi: PROCESS_INFORMATION = .{};
    if (CreateProcessW(null, cmd_w.ptr, null, null, 0, 0, null, if (cwd_w) |c| c.ptr else null, &si, &pi) == 0) {
        check(false, "{s}: CreateProcess failed for {s}", .{ name, exe });
        return null;
    }
    if (pi.hThread) |t| _ = CloseHandle(t);
    const ph = pi.hProcess.?;
    if (job) |j| _ = AssignProcessToJobObject(j, ph);
    return .{ .h = ph, .pid = pi.dwProcessId, .name = name };
}

/// The visible top-level window of class `class` that belongs to `p`, polled up to `ms`.
fn waitWindow(alloc: Allocator, p: *const Proc, class: []const u8, ms: u64) ?HWND {
    const end = GetTickCount64() + ms;
    while (GetTickCount64() < end) {
        for (topWindows(alloc, p.pid)) |w| {
            if (IsWindowVisible(w) != 0 and hasClass(w, class)) return w;
        }
        if (p.exitCode() != null) return null;
        Sleep(100);
    }
    return null;
}

// ── a remote scratch page in the target (for the pointer-carrying messages that are not marshaled) ───

const Remote = struct {
    proc: HANDLE,
    base: *anyopaque,

    fn init(p: *const Proc) ?Remote {
        const b = VirtualAllocEx(p.h, null, 4096, 0x3000, 0x04) orelse return null; // COMMIT|RESERVE, READWRITE
        return .{ .proc = p.h, .base = b };
    }
    fn deinit(self: Remote) void {
        _ = VirtualFreeEx(self.proc, self.base, 0, 0x8000);
    }
    fn at(self: Remote, off: usize) *anyopaque {
        return @ptrFromInt(@intFromPtr(self.base) + off);
    }
    fn write(self: Remote, off: usize, bytes: []const u8) bool {
        return WriteProcessMemory(self.proc, self.at(off), bytes.ptr, bytes.len, null) != 0;
    }
    fn read(self: Remote, off: usize, dst: []u8) bool {
        return ReadProcessMemory(self.proc, self.at(off), dst.ptr, dst.len, null) != 0;
    }
};

// ── the tab strip ────────────────────────────────────────────────────────────────────────────────────

const Tabs = struct {
    hwnd: HWND,
    parent: HWND,
    titles: [][]const u8,
};

/// The widest SysTabControl32 under `win`, its titles read through the target's own memory.
fn findTabs(alloc: Allocator, p: *const Proc, win: HWND) ?Tabs {
    var best: ?HWND = null;
    var best_n: isize = 0;
    for (descendants(alloc, win)) |h| {
        if (!hasClass(h, "SysTabControl32")) continue;
        const n = send(h, TCM_GETITEMCOUNT, 0, 0) orelse continue;
        if (n > best_n) {
            best = h;
            best_n = n;
        }
    }
    const tab = best orelse return null;
    const rem = Remote.init(p) orelse return null;
    defer rem.deinit();
    const count: usize = @intCast(best_n);
    const titles = alloc.alloc([]const u8, count) catch return null;
    for (titles, 0..) |*t, i| {
        t.* = "?";
        var item: TCITEMW = .{ .mask = 1, .dwState = 0, .dwStateMask = 0, .pszText = @ptrCast(@alignCast(rem.at(256))), .cchTextMax = 100, .iImage = 0, .lParam = 0 };
        if (!rem.write(0, std.mem.asBytes(&item))) continue;
        const ok = send(tab, TCM_GETITEMW, i, @bitCast(@intFromPtr(rem.base))) orelse continue;
        if (ok == 0) continue;
        var raw: [200]u8 = undefined;
        if (!rem.read(256, &raw)) continue;
        const w16: [*]const u16 = @ptrCast(@alignCast(&raw));
        var n: usize = 0;
        while (n < 100 and w16[n] != 0) n += 1;
        t.* = std.unicode.utf16LeToUtf8Alloc(alloc, w16[0..n]) catch "?";
    }
    return .{ .hwnd = tab, .parent = GetParent(tab) orelse win, .titles = titles };
}

/// Select page `i` with the strip's own arrow-key handling (VK_LEFT/VK_RIGHT sent to the control), which raises the
/// genuine TCN_SELCHANGE in the owner and scrolls the strip. (A WM_NOTIFY sent from outside the process is refused with
/// ERROR_ACCESS_DENIED, and a tab click needs item rects the strip may have scrolled out of view.)
fn selectPage(t: Tabs, i: usize) bool {
    var guard: usize = 0;
    while (guard < 40) : (guard += 1) {
        const cur = send(t.hwnd, TCM_GETCURSEL, 0, 0) orelse return false;
        if (cur == @as(isize, @intCast(i))) break;
        const key: usize = if (cur < @as(isize, @intCast(i))) VK_RIGHT else VK_LEFT;
        _ = send(t.hwnd, WM_KEYDOWN, key, 1);
        _ = send(t.hwnd, WM_KEYUP, key, @bitCast(@as(usize, 0xC0000001)));
        Sleep(60);
    }
    Sleep(250); // the page's show/hide and repaint
    const cur = send(t.hwnd, TCM_GETCURSEL, 0, 0) orelse return false;
    return cur == @as(isize, @intCast(i));
}

// ── PNG capture ──────────────────────────────────────────────────────────────────────────────────────

fn writePngChunk(w: *std.Io.Writer, tag: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    try w.writeAll(&len);
    try w.writeAll(tag);
    try w.writeAll(data);
    var crc = std.hash.Crc32.init();
    crc.update(tag);
    crc.update(data);
    var c: [4]u8 = undefined;
    std.mem.writeInt(u32, &c, crc.final(), .big);
    try w.writeAll(&c);
}

fn encodePng(alloc: Allocator, rgb: []const u8, w: u32, h: u32) ![]u8 {
    const stride = w * 3;
    var aw: std.Io.Writer.Allocating = try .initCapacity(alloc, 1 << 16);
    const zbuf = try alloc.alloc(u8, std.compress.flate.max_window_len);
    var comp = try std.compress.flate.Compress.init(&aw.writer, zbuf, .zlib, .level_1);
    const zero = [_]u8{0}; // filter type 0 per scanline
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        try comp.writer.writeAll(&zero);
        try comp.writer.writeAll(rgb[y * stride ..][0..stride]);
    }
    try comp.finish();
    const idat = aw.written();

    var pw: std.Io.Writer.Allocating = try .initCapacity(alloc, idat.len + 1024);
    try pw.writer.writeAll("\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], w, .big);
    std.mem.writeInt(u32, ihdr[4..8], h, .big);
    ihdr[8..13].* = .{ 8, 2, 0, 0, 0 }; // 8-bit RGB
    try writePngChunk(&pw.writer, "IHDR", &ihdr);
    try writePngChunk(&pw.writer, "IDAT", idat);
    try writePngChunk(&pw.writer, "IEND", "");
    return pw.written();
}

fn writeFile(alloc: Allocator, path: []const u8, bytes: []const u8) bool {
    const pw = wide(alloc, path) catch return false;
    const h = CreateFileW(pw.ptr, 0x40000000, 0, null, 2, 0x80, null) orelse return false; // GENERIC_WRITE, CREATE_ALWAYS
    if (@intFromPtr(h) == std.math.maxInt(usize)) return false;
    defer _ = CloseHandle(h);
    var off: usize = 0;
    while (off < bytes.len) {
        const n: u32 = @intCast(@min(bytes.len - off, 1 << 20));
        var wrote: u32 = 0;
        if (WriteFile(h, bytes[off..].ptr, n, &wrote, null) == 0 or wrote == 0) return false;
        off += wrote;
    }
    return true;
}

/// A capture kept in memory: RGB rows, and where the window rect sits on the screen (to map child rects into it).
const Shot = struct {
    rgb: []const u8,
    w: u32,
    h: u32,
    left: i32,
    top: i32,

    fn at(self: Shot, x: i32, y: i32) ?[3]u8 {
        if (x < 0 or y < 0 or x >= @as(i32, @intCast(self.w)) or y >= @as(i32, @intCast(self.h))) return null;
        const i = (@as(usize, @intCast(y)) * self.w + @as(usize, @intCast(x))) * 3;
        return self.rgb[i..][0..3].*;
    }
};

fn fail(comptime fmt: []const u8, args: anytype) ?Shot {
    check(false, fmt, args);
    return null;
}

/// PrintWindow(PW_RENDERFULLCONTENT) of `hwnd` into `path`. Also asserts the capture is not one flat colour.
fn capturePng(alloc: Allocator, hwnd: HWND, path: []const u8) ?Shot {
    var r: RECT = undefined;
    if (GetWindowRect(hwnd, &r) == 0) return fail("capture {s}: GetWindowRect failed", .{path});
    const w: u32 = @intCast(@max(r.right - r.left, 0));
    const h: u32 = @intCast(@max(r.bottom - r.top, 0));
    if (w == 0 or h == 0) return fail("capture {s}: empty window rect {d}x{d}", .{ path, w, h });
    const wdc = GetWindowDC(hwnd) orelse return fail("capture {s}: GetWindowDC failed", .{path});
    defer _ = ReleaseDC(hwnd, wdc);
    const mem = CreateCompatibleDC(wdc) orelse return fail("capture {s}: CreateCompatibleDC failed", .{path});
    defer _ = DeleteDC(mem);
    const bmp = CreateCompatibleBitmap(wdc, @intCast(w), @intCast(h)) orelse return fail("capture {s}: CreateCompatibleBitmap failed", .{path});
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer if (old) |o| {
        _ = SelectObject(mem, o);
    };
    if (PrintWindow(hwnd, mem, PW_RENDERFULLCONTENT) == 0) return fail("capture {s}: PrintWindow failed", .{path});
    const px = alloc.alloc(u8, @as(usize, w) * h * 4) catch return fail("capture {s}: out of memory", .{path});
    var bi: BITMAPINFOHEADER = .{ .width = @intCast(w), .height = -@as(i32, @intCast(h)) };
    if (GetDIBits(mem, bmp, 0, h, px.ptr, &bi, 0) != @as(i32, @intCast(h))) return fail("capture {s}: GetDIBits failed", .{path});
    const rgb = alloc.alloc(u8, @as(usize, w) * h * 3) catch return fail("capture {s}: out of memory", .{path});
    var flat = true;
    var i: usize = 0;
    while (i < @as(usize, w) * h) : (i += 1) {
        rgb[i * 3 + 0] = px[i * 4 + 2];
        rgb[i * 3 + 1] = px[i * 4 + 1];
        rgb[i * 3 + 2] = px[i * 4 + 0];
        if (flat and !std.mem.eql(u8, px[i * 4 ..][0..3], px[0..3])) flat = false;
    }
    const png = encodePng(alloc, rgb, w, h) catch return fail("capture {s}: PNG encode failed", .{path});
    if (!writeFile(alloc, path, png)) return fail("capture {s}: could not write the file", .{path});
    check(!flat, "capture {s} ({d}x{d}, {d} bytes){s}", .{ path, w, h, png.len, if (flat) " is ONE FLAT COLOUR" else "" });
    return .{ .rgb = rgb, .w = w, .h = h, .left = r.left, .top = r.top };
}

/// One visible child of the gallery window, as its page shows it: class and the rect in the top-level client's pixels.
const Child = struct { class: [64]u8, class_len: usize, top_level: bool, l: i32, t: i32, r: i32, b: i32 };

fn visibleChildren(alloc: Allocator, win: HWND) []Child {
    var list: std.ArrayList(Child) = .empty;
    var org: POINT = .{ .x = 0, .y = 0 };
    _ = ClientToScreen(win, &org);
    for (descendants(alloc, win)) |h| {
        if (IsWindowVisible(h) == 0) continue;
        var rc: RECT = undefined;
        if (GetWindowRect(h, &rc) == 0) continue;
        var cb: [64]u8 = undefined;
        const n = classOf(h, &cb).len;
        list.append(alloc, .{
            .class = cb,
            .class_len = n,
            .top_level = if (GetParent(h)) |p| p == win else false,
            .l = rc.left - org.x,
            .t = rc.top - org.y,
            .r = rc.right - org.x,
            .b = rc.bottom - org.y,
        }) catch break;
    }
    return list.items;
}

/// The layout readback of the current page: one line per visible child, saved beside the page's PNG.
fn layoutText(alloc: Allocator, kids: []const Child) []const u8 {
    var aw: std.Io.Writer.Allocating = .init(alloc);
    for (kids) |k| aw.writer.print("{s:<24} ({d},{d})-({d},{d}) {d}x{d}\n", .{ k.class[0..k.class_len], k.l, k.t, k.r, k.b, k.r - k.l, k.b - k.t }) catch break;
    return aw.written();
}

const SPINNER = "msctls_updown32";

fn isClass(k: Child, name: []const u8) bool {
    return std.mem.eql(u8, k.class[0..k.class_len], name);
}

/// What the page must look like, read back from the live child windows (and the capture): win32 gallery faults 1-3 (01M8XW22X).
///  - no owner-draw island overlaps another top-level child (the Repl against the caption above it; controls nested in a group box,
///    a scroll host or a tab strip overlap their container by design, so only an island's slot is held to this);
///  - a visible spinner has an EDIT beside it that it is aligned with (a spinner left showing from another page floats alone);
///  - a one-row owner-draw island (a Separator rule) shows the window colour at its corner, not the cell theme's black.
fn checkPageLayout(tag: []const u8, page: []const u8, kids: []const Child, shot: ?Shot, win: HWND) void {
    var overlaps: usize = 0;
    var first: [2]usize = .{ 0, 0 };
    for (kids, 0..) |a, i| {
        if (!a.top_level or isClass(a, "SysTabControl32") or isClass(a, SPINNER)) continue;
        for (kids[i + 1 ..], i + 1..) |b, j| {
            if (!b.top_level or isClass(b, "SysTabControl32") or isClass(b, SPINNER) or !(isClass(a, "PrismOwnerDraw") or isClass(b, "PrismOwnerDraw"))) continue;
            if (a.l < b.r and b.l < a.r and a.t < b.b and b.t < a.b) {
                if (overlaps == 0) first = .{ i, j };
                overlaps += 1;
            }
        }
    }
    if (overlaps == 0) {
        check(true, "{s}: page '{s}': no owner-draw island overlaps a sibling", .{ tag, page });
    } else {
        const a = kids[first[0]];
        const b = kids[first[1]];
        check(false, "{s}: page '{s}': {d} overlapping child pair(s), first {s} ({d},{d})-({d},{d}) over {s} ({d},{d})-({d},{d})", .{ tag, page, overlaps, a.class[0..a.class_len], a.l, a.t, a.r, a.b, b.class[0..b.class_len], b.l, b.t, b.r, b.b });
    }

    var stray: usize = 0;
    for (kids) |k| {
        if (!isClass(k, SPINNER)) continue;
        var has_buddy = false;
        for (kids) |e| {
            if (isClass(e, "Edit") and e.l < k.r and k.l < e.r and e.t < k.b and k.t < e.b) has_buddy = true;
        }
        if (!has_buddy) stray += 1;
    }
    check(stray == 0, "{s}: page '{s}': {d} spinner(s) showing without their EDIT beside them", .{ tag, page, stray });

    const sh = shot orelse return;
    var org: POINT = .{ .x = 0, .y = 0 };
    _ = ClientToScreen(win, &org);
    // A group box paints only its frame and caption; its interior shows whatever is already on screen. A page switch must leave
    // the tab body there, not the pixels of the page that was hiding (01M8XYSE8): every group box's inside corner is the body colour.
    var body: ?[3]u8 = null;
    for (kids) |k| {
        if (!isClass(k, "SysTabControl32")) continue;
        body = sh.at(org.x - sh.left + k.l + 10, org.y - sh.top + k.b - 10);
        break;
    }
    // A missing sample must not switch the check off unnoticed: no tab control, or its corner outside the capture, is a failure.
    if (body == null) check(false, "{s}: page '{s}': could not sample the tab body colour (no SysTabControl32 child, or its corner is outside the capture)", .{ tag, page });
    if (body) |want| {
        var boxes: usize = 0;
        var stale: usize = 0;
        for (kids) |k| {
            if (!k.top_level or !isClass(k, "Button") or k.b - k.t < 60 or k.r - k.l < 400) continue; // a group box, not a push button
            boxes += 1;
            const px = sh.at(org.x - sh.left + k.l + 4, org.y - sh.top + k.b - 4) orelse continue;
            const d = @abs(@as(i32, px[0]) - want[0]) + @abs(@as(i32, px[1]) - want[1]) + @abs(@as(i32, px[2]) - want[2]);
            if (d > 12) {
                stale += 1;
                out("     group box ({d},{d})-({d},{d}) corner is {d},{d},{d}, the tab body is {d},{d},{d}\n", .{ k.l, k.t, k.r, k.b, px[0], px[1], px[2], want[0], want[1], want[2] });
            }
        }
        // The gallery's Cntnrs page carries the Alignment group box; finding none there means the layout moved, not that the check is moot.
        if (boxes == 0 and std.mem.eql(u8, page, "Cntnrs")) check(false, "{s}: page '{s}': could not locate a group box (a top-level Button >= 400x60) to check", .{ tag, page });
        if (boxes > 0) check(stale == 0, "{s}: page '{s}': {d} of {d} group boxes show another page's pixels inside", .{ tag, page, stale, boxes });
    }
    // The scene pages (Text, Values, Cntnrs ...) carry cell composites that are black by design; the rules live on Basic and the Win32 pages.
    if (!std.mem.eql(u8, page, "Basic") and !std.mem.startsWith(u8, page, "W32 ")) return;
    var rules: usize = 0;
    var black: usize = 0;
    for (kids) |k| {
        // A rule is a full-width, one-row island (the Separators); other short composites (a Badge, a Tag) are cell pictures by design.
        if (!isClass(k, "PrismOwnerDraw") or k.b - k.t > 64 or k.r - k.l < 20 * (k.b - k.t)) continue;
        rules += 1;
        const px = sh.at(org.x - sh.left + k.l + 2, org.y - sh.top + k.t + 2) orelse continue;
        if (px[0] < 32 and px[1] < 32 and px[2] < 32) {
            black += 1;
            out("     black rule island ({d},{d})-({d},{d})\n", .{ k.l, k.t, k.r, k.b });
        }
    }
    if (rules > 0) check(black == 0, "{s}: page '{s}': {d} of {d} one-row islands (rules) are black at their corner", .{ tag, page, black, rules });
}

// ── the gallery's event log ──────────────────────────────────────────────────────────────────────────

/// The log pane: a multi-line EDIT whose text opens with the log's banner line.
fn findLog(alloc: Allocator, win: HWND) ?HWND {
    for (descendants(alloc, win)) |h| {
        if (!hasClass(h, "Edit")) continue;
        if (std.mem.startsWith(u8, windowText(alloc, h), "event log")) return h;
    }
    return null;
}

/// Poll the log until `needle` shows up (or `ms` pass); returns whether it did.
fn logHas(alloc: Allocator, log: HWND, needle: []const u8, ms: u64) bool {
    const end = GetTickCount64() + ms;
    while (true) {
        if (std.mem.find(u8, windowText(alloc, log), needle) != null) return true;
        if (GetTickCount64() >= end) return false;
        Sleep(100);
    }
}

fn slug(alloc: Allocator, s: []const u8) []const u8 {
    const o = alloc.dupe(u8, s) catch return "page";
    for (o) |*c| {
        if (!std.ascii.isAlphanumeric(c.*)) c.* = '_';
    }
    return o;
}

/// The visible descendants: how many, and a hash of their handles (each page owns its own HWNDs, so a page that
/// really swapped in changes the hash).
const Visible = struct { n: usize, sig: u64 };

fn visibleSet(alloc: Allocator, win: HWND) Visible {
    var v: Visible = .{ .n = 0, .sig = 0 };
    for (descendants(alloc, win)) |h| {
        if (IsWindowVisible(h) == 0) continue;
        v.n += 1;
        v.sig +%= std.hash.Wyhash.hash(0, std.mem.asBytes(&h));
    }
    return v;
}

// ── checklist item 17: the native combo's dropdown ───────────────────────────────────────────────────

/// The visible dropdown list window (class ComboLBox) of `pid`, polled for up to `ms`.
fn findDropList(alloc: Allocator, pid: u32, ms: u64) ?HWND {
    const end = GetTickCount64() + ms;
    while (true) {
        for (topWindows(alloc, pid)) |w| {
            if (IsWindowVisible(w) != 0 and hasClass(w, "ComboLBox")) return w;
        }
        if (GetTickCount64() >= end) return null;
        Sleep(50);
    }
}

fn item17(alloc: Allocator, p: *const Proc, win: HWND, tag: []const u8, dir: []const u8) void {
    var combo: ?HWND = null;
    for (descendants(alloc, win)) |h| {
        if (hasClass(h, "ComboBox") and IsWindowVisible(h) != 0) {
            combo = h;
            break;
        }
    }
    const cb = combo orelse return check(false, "{s} item 17: no visible ComboBox on the page", .{tag});
    const count = send(cb, CB_GETCOUNT, 0, 0) orelse -1;
    check(count == 4, "{s} item 17: the combo holds 4 rows (CB_GETCOUNT = {d})", .{ tag, count });
    const item_h = send(cb, CB_GETITEMHEIGHT, 0, 0) orelse -1;
    var cr: RECT = undefined;
    _ = GetWindowRect(cb, &cr);

    _ = send(cb, CB_SHOWDROPDOWN, 1, 0);
    var dropped: isize = 0;
    const end = GetTickCount64() + 2000;
    while (GetTickCount64() < end) {
        dropped = send(cb, CB_GETDROPPEDSTATE, 0, 0) orelse 0;
        if (dropped != 0) break;
        Sleep(50);
    }
    check(dropped != 0, "{s} item 17: CB_SHOWDROPDOWN opens the dropdown (CB_GETDROPPEDSTATE = {d})", .{ tag, dropped });

    const list = findDropList(alloc, p.pid, 2000);
    check(list != null, "{s} item 17: a visible ComboLBox window exists while dropped", .{tag});
    if (list) |l| {
        var lr: RECT = undefined;
        _ = GetWindowRect(l, &lr);
        const lh = lr.bottom - lr.top;
        const lw = lr.right - lr.left;
        const cw = cr.right - cr.left;
        out("     {s} list rect ({d},{d})-({d},{d}) {d}x{d}; combo {d} wide; row height {d}\n", .{ tag, lr.left, lr.top, lr.right, lr.bottom, lw, lh, cw, item_h });
        check(item_h > 0 and lh >= @as(i32, @intCast(item_h)) * 4, "{s} item 17: the list is tall enough for its 4 rows ({d} >= 4 x {d})", .{ tag, lh, item_h });
        check(lw >= cw - @divTrunc(cw, 10), "{s} item 17: the list is as wide as the combo ({d} >= {d})", .{ tag, lw, cw });
        // The list is visible (and has its final rect) from the first frame of its drop animation, before it has painted
        // a row: a capture taken at once was one flat colour in 10 of 12 captures (6 runs), none in 6 after this wait.
        Sleep(600);
        _ = capturePng(alloc, l, outPath(alloc, dir, "{s}-17-dropdown-list.png", .{tag}));
    }
    _ = send(cb, CB_SHOWDROPDOWN, 0, 0);
    Sleep(200);
    const after = send(cb, CB_GETDROPPEDSTATE, 0, 0) orelse -1;
    check(after == 0, "{s} item 17: CB_SHOWDROPDOWN 0 closes it (CB_GETDROPPEDSTATE = {d})", .{ tag, after });
    check(findDropList(alloc, p.pid, 0) == null, "{s} item 17: no ComboLBox window is left over", .{tag});
}

/// "Swap items" must reach the model through a click: the log says so and the combo now holds 3 rows (items 16).
fn swapClick(alloc: Allocator, win: HWND, log: HWND, tag: []const u8) void {
    var btn: ?HWND = null;
    var combo: ?HWND = null;
    for (descendants(alloc, win)) |h| {
        if (IsWindowVisible(h) == 0) continue;
        if (hasClass(h, "Button") and std.mem.startsWith(u8, windowText(alloc, h), "Swap items")) btn = h;
        if (hasClass(h, "ComboBox")) combo = h;
    }
    const b = btn orelse return check(false, "{s} item 16: no 'Swap items' button on the page", .{tag});
    _ = send(b, BM_CLICK, 0, 0);
    check(logHas(alloc, log, "swap: list now", 3000), "{s} item 16: a BM_CLICK on 'Swap items' reads back as a 'swap:' line in the log", .{tag});
    if (combo) |c| {
        const n = send(c, CB_GETCOUNT, 0, 0) orelse -1;
        check(n == 3, "{s} item 16: the combo was refilled with 3 rows (CB_GETCOUNT = {d})", .{ tag, n });
    }
}

// ── one gallery exe ──────────────────────────────────────────────────────────────────────────────────

fn outPath(alloc: Allocator, dir: []const u8, comptime fmt: []const u8, args: anytype) []const u8 {
    const body = std.mem.print(alloc.alloc(u8, 256) catch return "x.png", fmt, args) catch return "x.png";
    return std.mem.print(alloc.alloc(u8, dir.len + body.len + 2) catch return "x.png", "{s}\\{s}", .{ dir, body }) catch "x.png";
}

fn driveGallery(alloc: Allocator, tag: []const u8, exe: []const u8, dir: []const u8) void {
    var p = launch(alloc, tag, exe, "", null) orelse return;
    defer p.kill();
    const win = waitWindow(alloc, &p, "PrismWindow", 20000) orelse {
        return check(false, "{s}: no PrismWindow within 20 s (process exit {?d})", .{ tag, p.exitCode() });
    };
    check(true, "{s}: started pid {d}, window found", .{ tag, p.pid });

    const log = blk: {
        const end = GetTickCount64() + 10000;
        while (GetTickCount64() < end) {
            if (findLog(alloc, win)) |l| break :blk l;
            Sleep(100);
        }
        break :blk null;
    } orelse return check(false, "{s}: the event log EDIT was not found", .{tag});
    check(logHas(alloc, log, "ready: 5 pages", 5000), "{s}: the log reads back its 'ready' line", .{tag});
    check(logHas(alloc, log, "on_tick hook is live", 8000), "{s}: the sync timer reaches the app (log: 'on_tick hook is live')", .{tag});

    const tabs = findTabs(alloc, &p, win) orelse return check(false, "{s}: no tab strip with pages found", .{tag});
    check(tabs.titles.len >= 13, "{s}: the tab strip has {d} pages (13 expected: 8 scene + 5 W32)", .{ tag, tabs.titles.len });
    var cursor_page: ?usize = null;
    var prev_sig: u64 = 0;
    for (tabs.titles, 0..) |t, i| {
        if (!selectPage(tabs, i)) {
            check(false, "{s}: page {d} '{s}' did not become the selected tab", .{ tag, i, t });
            continue;
        }
        const vis = visibleSet(alloc, win);
        check(vis.n > 3 and vis.sig != prev_sig, "{s}: page {d} '{s}' is showing: {d} visible child windows, a different set from the previous page", .{ tag, i, t, vis.n });
        prev_sig = vis.sig;
        const shot = capturePng(alloc, win, outPath(alloc, dir, "{s}-{d:0>2}-{s}.png", .{ tag, i, slug(alloc, t) }));
        const kids = visibleChildren(alloc, win);
        checkPageLayout(tag, t, kids, shot, win);
        _ = writeFile(alloc, outPath(alloc, dir, "{s}-{d:0>2}-{s}-layout.txt", .{ tag, i, slug(alloc, t) }), layoutText(alloc, kids));
        if (std.mem.eql(u8, t, "W32 Cursor")) cursor_page = i;
    }
    check(p.exitCode() == null, "{s}: still alive after the page walk", .{tag});

    if (cursor_page) |i| {
        _ = selectPage(tabs, i);
        item17(alloc, &p, win, tag, dir);
        swapClick(alloc, win, log, tag);
    } else check(false, "{s}: no 'W32 Cursor' page to run item 17 on", .{tag});

    const text = windowText(alloc, log);
    if (!writeFile(alloc, outPath(alloc, dir, "{s}-log.txt", .{tag}), text)) check(false, "{s}: could not save the log", .{tag});
    check(p.exitCode() == null, "{s}: still alive at the end", .{tag});
}

// ── checklist item 19: trk-gui --mode native ─────────────────────────────────────────────────────────

fn driveTrkGui(alloc: Allocator, exe: []const u8, args: []const u8, cwd: ?[]const u8, dir: []const u8) void {
    var p = launch(alloc, "trk-gui", exe, args, cwd) orelse return;
    defer p.kill();
    const win = waitWindow(alloc, &p, "PrismWindow", 20000) orelse {
        return check(false, "trk-gui: no PrismWindow within 20 s (process exit {?d})", .{p.exitCode()});
    };
    check(true, "trk-gui item 19: --mode native started, pid {d}", .{p.pid});

    var table: ?HWND = null;
    const end = GetTickCount64() + 10000;
    while (GetTickCount64() < end and table == null) {
        for (descendants(alloc, win)) |h| {
            if (!hasClass(h, "SysListView32") or IsWindowVisible(h) == 0) continue;
            if ((send(h, LVM_GETITEMCOUNT, 0, 0) orelse 0) > 0) table = h;
        }
        if (table == null) Sleep(200);
    }
    const t = table orelse return check(false, "trk-gui item 19: no SysListView32 with rows within 10 s", .{});
    const rows = send(t, LVM_GETITEMCOUNT, 0, 0) orelse 0;
    check(rows > 1, "trk-gui item 19: the table holds {d} rows", .{rows});
    _ = capturePng(alloc, win, outPath(alloc, dir, "trkgui-00-table.png", .{}));

    // Drive the table with key messages (posted, so no focus is needed): down, page, end, home, down.
    const keys = [_]usize{ VK_DOWN, VK_DOWN, VK_DOWN, VK_NEXT, VK_END, VK_HOME, VK_DOWN };
    const sel0 = send(t, LVM_GETNEXTITEM, @bitCast(@as(isize, -1)), 2) orelse -1; // LVNI_SELECTED
    var alive = true;
    for (keys) |k| {
        _ = PostMessageW(t, WM_KEYDOWN, k, 1);
        _ = PostMessageW(t, WM_KEYUP, k, @bitCast(@as(usize, 0xC0000001)));
        Sleep(150);
        if (p.exitCode() != null) alive = false;
    }
    Sleep(400);
    const sel1 = send(t, LVM_GETNEXTITEM, @bitCast(@as(isize, -1)), 2) orelse -1;
    check(alive and p.exitCode() == null, "trk-gui item 19: alive after {d} key messages into the table (selection {d} -> {d})", .{ keys.len, sel0, sel1 });
    check(sel1 >= 0, "trk-gui item 19: the table has a selection after the walk ({d})", .{sel1});
    _ = capturePng(alloc, win, outPath(alloc, dir, "trkgui-01-after-keys.png", .{}));

    // The arc tree tab, then back: the other native widget set of the same window.
    if (findTabs(alloc, &p, win)) |tabs| {
        for ([_]usize{ 1, 0 }) |i| {
            if (i >= tabs.titles.len) continue;
            if (selectPage(tabs, i)) {
                _ = capturePng(alloc, win, outPath(alloc, dir, "trkgui-02-tab{d}.png", .{i}));
            } else check(false, "trk-gui item 19: tab {d} did not select", .{i});
        }
        check(p.exitCode() == null, "trk-gui item 19: alive after switching tabs", .{});
    }

    _ = PostMessageW(win, WM_CLOSE, 0, 0);
    const wait_end = GetTickCount64() + 10000;
    while (p.exitCode() == null and GetTickCount64() < wait_end) Sleep(100);
    if (p.exitCode()) |code| {
        check(code == 0, "trk-gui item 19: exits {d} after WM_CLOSE (0 expected)", .{code});
    } else check(false, "trk-gui item 19: still running 10 s after WM_CLOSE", .{});
}

// ── the desktop window host: web_demo --mode window (tracker 01M8XMCPN) ─────────────────────────────

/// The largest visible top-level window of `p`, polled up to `ms` (wgz's window class is its own; the size picks it).
fn waitAnyWindow(alloc: Allocator, p: *const Proc, ms: u64) ?HWND {
    const end = GetTickCount64() + ms;
    while (GetTickCount64() < end) {
        var best: ?HWND = null;
        var best_area: i64 = 0;
        for (topWindows(alloc, p.pid)) |w| {
            if (IsWindowVisible(w) == 0) continue;
            var r: RECT = undefined;
            if (GetWindowRect(w, &r) == 0) continue;
            const area = @as(i64, r.right - r.left) * (r.bottom - r.top);
            if (area > best_area) {
                best_area = area;
                best = w;
            }
        }
        if (best != null) return best;
        if (p.exitCode() != null) return null;
        Sleep(100);
    }
    return null;
}

fn pointParam(x: i32, y: i32) isize {
    return @as(isize, @as(u16, @truncate(@as(u32, @bitCast(x))))) | (@as(isize, @as(u16, @truncate(@as(u32, @bitCast(y))))) << 16);
}

/// How many pixels of `a` and `b` (same size) differ inside the rect.
fn diffPixels(a: Shot, b: Shot, x0: i32, y0: i32, x1: i32, y1: i32) usize {
    var n: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const pa = a.at(x, y) orelse continue;
            const pb = b.at(x, y) orelse continue;
            if (!std.mem.eql(u8, &pa, &pb)) n += 1;
        }
    }
    return n;
}

/// Distinct colours in the rect, capped at `cap`.
fn distinctColours(s: Shot, x0: i32, y0: i32, x1: i32, y1: i32, cap: usize) usize {
    var seen: [256]u32 = undefined;
    var n: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const p = s.at(x, y) orelse continue;
            const v = @as(u32, p[0]) << 16 | @as(u32, p[1]) << 8 | p[2];
            if (std.mem.indexOfScalar(u32, seen[0..n], v) != null) continue;
            if (n == seen.len or n >= cap) return n;
            seen[n] = v;
            n += 1;
        }
    }
    return n;
}

/// Where the demo's controls sit in the surface, in 1/480ths of its width (the 60 cells of the 8 px face at the
/// window's scale 1; measured from a capture, so it holds at any scale).
const web_demo_layout = struct {
    const textinput_y = 12;
    const textinput_h = 26;
    const textinput_x = 100;
    const pause_x = 240;
    const pause_y = 66;
};

fn driveWebDemo(alloc: Allocator, exe: []const u8, dir: []const u8) void {
    var p = launch(alloc, "web_demo", exe, "--mode window", null) orelse return;
    defer p.kill();
    const host = waitAnyWindow(alloc, &p, 30000) orelse {
        return check(false, "web_demo --mode window: no visible window within 30 s (process exit {?d})", .{p.exitCode()});
    };
    check(true, "web_demo --mode window: started pid {d}, a window opened", .{p.pid});
    // The surface lives on the host's child window: its client rect is what the session draws.
    var child: ?HWND = null;
    {
        const end = GetTickCount64() + 10000;
        while (GetTickCount64() < end and child == null) {
            for (descendants(alloc, host)) |h| if (IsWindowVisible(h) != 0) {
                child = h;
                break;
            };
            if (child == null) Sleep(100);
        }
    }
    const kid = child orelse return check(false, "web_demo --mode window: the host window has no child surface window", .{});
    Sleep(1500); // the first frames and the creation-time resizes

    var hr: RECT = undefined;
    var cr: RECT = undefined;
    _ = GetWindowRect(host, &hr);
    _ = GetWindowRect(kid, &cr);
    const cx0 = cr.left - hr.left; // the surface's client origin in the host capture
    const cy0 = cr.top - hr.top;
    const cw = cr.right - cr.left;
    const ch = cr.bottom - cr.top;
    check(cw >= 480 and ch >= 192, "web_demo window: the surface is {d}x{d} px (60x24 cells of the 8 px face is 480x192 at scale 1)", .{ cw, ch });

    const first = capturePng(alloc, host, outPath(alloc, dir, "webdemo-00-open.png", .{})) orelse return;
    const colours = distinctColours(first, cx0, cy0, cx0 + cw, cy0 + ch, 64);
    check(colours >= 16, "web_demo window: the capture renders {d}+ distinct colours in the client area", .{colours});
    Sleep(400);
    const second = capturePng(alloc, host, outPath(alloc, dir, "webdemo-01-later.png", .{})) orelse return;
    const moved = diffPixels(first, second, cx0, cy0, cx0 + cw, cy0 + ch);
    check(moved > 1000, "web_demo window: the on_tick picture animates between captures ({d} pixels changed)", .{moved});

    // Typing: a click on the TextInput (the first row), then two posted characters. The row's pixels change.
    const ti_x = @divTrunc(web_demo_layout.textinput_x * cw, 480);
    const ti_y = @divTrunc(web_demo_layout.textinput_y * cw, 480);
    _ = PostMessageW(kid, WM_MOUSEMOVE, 0, pointParam(ti_x, ti_y));
    _ = PostMessageW(kid, WM_LBUTTONDOWN, 1, pointParam(ti_x, ti_y));
    _ = PostMessageW(kid, WM_LBUTTONUP, 0, pointParam(ti_x, ti_y));
    Sleep(600);
    const before_text = capturePng(alloc, host, outPath(alloc, dir, "webdemo-02-focused.png", .{})) orelse return;
    _ = PostMessageW(kid, WM_CHAR, 'h', 0x230001);
    _ = PostMessageW(kid, WM_CHAR, 'i', 0x170001);
    Sleep(600);
    const after_text = capturePng(alloc, host, outPath(alloc, dir, "webdemo-03-typed.png", .{})) orelse return;
    const typed = diffPixels(before_text, after_text, cx0, cy0, cx0 + cw, cy0 + @divTrunc(web_demo_layout.textinput_h * cw, 480));
    check(typed > 4, "web_demo window: two posted WM_CHARs changed the TextInput row ({d} pixels)", .{typed});

    // Pause: a click on its button stops the picture.
    const px = @divTrunc(web_demo_layout.pause_x * cw, 480);
    const py = @divTrunc(web_demo_layout.pause_y * cw, 480);
    _ = PostMessageW(kid, WM_MOUSEMOVE, 0, pointParam(px, py));
    _ = PostMessageW(kid, WM_LBUTTONDOWN, 1, pointParam(px, py));
    _ = PostMessageW(kid, WM_LBUTTONUP, 0, pointParam(px, py));
    Sleep(800);
    const still_a = capturePng(alloc, host, outPath(alloc, dir, "webdemo-04-paused-a.png", .{})) orelse return;
    Sleep(500);
    const still_b = capturePng(alloc, host, outPath(alloc, dir, "webdemo-05-paused-b.png", .{})) orelse return;
    const drift = diffPixels(still_a, still_b, cx0, cy0, cx0 + cw, cy0 + ch);
    check(drift == 0, "web_demo window: after the posted click on Pause two captures 500 ms apart are identical ({d} pixels differ)", .{drift});
    check(p.exitCode() == null, "web_demo window: still alive before the close", .{});

    _ = PostMessageW(host, WM_CLOSE, 0, 0);
    const wait_end = GetTickCount64() + 10000;
    while (p.exitCode() == null and GetTickCount64() < wait_end) Sleep(100);
    if (p.exitCode()) |code| {
        check(code == 0, "web_demo window: exits {d} after a posted WM_CLOSE (0 expected)", .{code});
    } else check(false, "web_demo window: still running 10 s after WM_CLOSE", .{});
}

/// A minimized window is closed from the taskbar: the close request must reach the session while the surface is zero-sized
/// (wgz f189c1b ticks a zero-sized window), so `run` returns and the process exits 0 without a restore.
fn driveWebDemoMinimizedClose(alloc: Allocator, exe: []const u8) void {
    var p = launch(alloc, "web_demo", exe, "--mode window", null) orelse return;
    defer p.kill();
    const host = waitAnyWindow(alloc, &p, 30000) orelse {
        return check(false, "web_demo minimized close: no visible window within 30 s (process exit {?d})", .{p.exitCode()});
    };
    Sleep(1500);
    _ = PostMessageW(host, WM_SYSCOMMAND, SC_MINIMIZE, 0);
    var iconic = false;
    {
        const end = GetTickCount64() + 5000;
        while (GetTickCount64() < end and !iconic) {
            iconic = IsIconic(host) != 0;
            if (!iconic) Sleep(50);
        }
    }
    check(iconic, "web_demo minimized close: a posted SC_MINIMIZE leaves the window iconic", .{});
    Sleep(1000); // the zero-sized metrics reach the session and a few ticks run
    check(p.exitCode() == null, "web_demo minimized close: still alive while minimized", .{});
    _ = PostMessageW(host, WM_CLOSE, 0, 0);
    const wait_end = GetTickCount64() + 5000;
    while (p.exitCode() == null and GetTickCount64() < wait_end) Sleep(50);
    if (p.exitCode()) |code| {
        check(code == 0, "web_demo minimized close: exits {d} within 5 s of a posted WM_CLOSE while still minimized (0 expected)", .{code});
    } else check(false, "web_demo minimized close: still running 5 s after WM_CLOSE while minimized", .{});
}

// ── win ─────────────────────────────────────────────────────────────────────────────────────────────

const usage =
    \\usage: win32-drive --out DIR --gallery EXE --nomanifest EXE [--trk-gui EXE [--trk-args "..."] [--trk-cwd DIR]]
    \\  Windows paths. DIR is created if missing (one level). --trk-gui is optional; item 19 SKIPs without it.
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const alloc = init.arena.allocator();
    var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, alloc);
    _ = it.skip();
    var dir: ?[]const u8 = null;
    var gallery: ?[]const u8 = null;
    var nomanifest: ?[]const u8 = null;
    var trk: ?[]const u8 = null;
    var trk_args: []const u8 = "--mode native";
    var trk_cwd: ?[]const u8 = null;
    var web_demo: ?[]const u8 = null;
    while (it.next()) |a| {
        const v = it.next() orelse {
            out("{s}", .{usage});
            return 2;
        };
        if (std.mem.eql(u8, a, "--out")) dir = v else if (std.mem.eql(u8, a, "--gallery")) gallery = v else if (std.mem.eql(u8, a, "--nomanifest")) nomanifest = v else if (std.mem.eql(u8, a, "--trk-gui")) trk = v else if (std.mem.eql(u8, a, "--trk-args")) trk_args = v else if (std.mem.eql(u8, a, "--trk-cwd")) trk_cwd = v else if (std.mem.eql(u8, a, "--web-demo")) web_demo = v else {
            out("{s}", .{usage});
            return 2;
        }
    }
    if (dir == null or (gallery == null) != (nomanifest == null) or (gallery == null and web_demo == null)) {
        out("{s}", .{usage});
        return 2;
    }
    _ = SetProcessDpiAwarenessContext(-4); // per-monitor v2, so window rects and captures are physical pixels
    makeJob();
    if (wide(alloc, dir.?)) |w| _ = CreateDirectoryW(w.ptr, null) else |_| {}

    if (gallery) |g| {
        driveGallery(alloc, "gallery", g, dir.?);
        driveGallery(alloc, "nomanifest", nomanifest.?, dir.?);
        if (trk) |exe| {
            driveTrkGui(alloc, exe, trk_args, trk_cwd, dir.?);
        } else skip("trk-gui item 19: no --trk-gui given", .{});
    }
    if (web_demo) |exe| {
        driveWebDemo(alloc, exe, dir.?);
        driveWebDemoMinimizedClose(alloc, exe);
    }

    out("win32-drive: {d} passed, {d} failed, {d} skipped\n", .{ n_pass, n_fail, n_skip });
    return if (n_fail == 0) 0 else 1;
}
