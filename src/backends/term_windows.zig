//! Windows console backend. Same I/O surface as the POSIX one (`init`/`deinit`/`querySize`/`readByte`/
//! `present`) so the shared loop drives it unchanged. The *rendering* is identical: on Windows 10+ the
//! console understands the same ANSI/VT escapes once `ENABLE_VIRTUAL_TERMINAL_PROCESSING` is on, so the
//! compositor's byte output is reused verbatim — only setup + I/O differ (raw mode, sizing, read with a
//! timeout). Raw `kernel32` externs (Zig's higher-level console bindings churn, like POSIX's getenv).
//! Compile-verified by cross-compiling; runtime-verified on a real Windows console.

const std = @import("std");
const prism = @import("prism");
const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const DWORD = windows.DWORD;
const BOOL = c_int; // Win32 BOOL is a 32-bit int; use the plain type so `== 0` works (std's is wrapped)

const STD_INPUT_HANDLE: DWORD = 0xFFFFFFF6; // (DWORD)-10
const STD_OUTPUT_HANDLE: DWORD = 0xFFFFFFF5; // (DWORD)-11
// input modes
const ENABLE_PROCESSED_INPUT: DWORD = 0x0001;
const ENABLE_LINE_INPUT: DWORD = 0x0002;
const ENABLE_ECHO_INPUT: DWORD = 0x0004;
const ENABLE_WINDOW_INPUT: DWORD = 0x0008; // resize records → input queue (we DON'T want them there)
const ENABLE_MOUSE_INPUT: DWORD = 0x0010; // mouse records → input queue (likewise)
const ENABLE_VIRTUAL_TERMINAL_INPUT: DWORD = 0x0200;
// output modes
const ENABLE_PROCESSED_OUTPUT: DWORD = 0x0001;
const ENABLE_VIRTUAL_TERMINAL_PROCESSING: DWORD = 0x0004;
const WAIT_OBJECT_0: DWORD = 0x0;
const CP_UTF8: c_uint = 65001;

const COORD = extern struct { X: i16, Y: i16 };
const SMALL_RECT = extern struct { Left: i16, Top: i16, Right: i16, Bottom: i16 };
const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
    dwSize: COORD,
    dwCursorPosition: COORD,
    wAttributes: u16,
    srWindow: SMALL_RECT,
    dwMaximumWindowSize: COORD,
};

extern "kernel32" fn GetStdHandle(nStdHandle: DWORD) callconv(.winapi) HANDLE;
extern "kernel32" fn GetConsoleMode(h: HANDLE, mode: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleMode(h: HANDLE, mode: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleOutputCP(cp: c_uint) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleCP(cp: c_uint) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: DWORD, read: *DWORD, ov: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, n: DWORD, written: *DWORD, ov: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleScreenBufferInfo(h: HANDLE, info: *CONSOLE_SCREEN_BUFFER_INFO) callconv(.winapi) BOOL;

fn writeAll(h: HANDLE, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        var written: DWORD = 0;
        if (WriteFile(h, bytes.ptr + off, @intCast(bytes.len - off), &written, null) == 0 or written == 0) return;
        off += written;
    }
}

pub const Terminal = struct {
    in: HANDLE,
    out: HANDLE,
    orig_in: DWORD,
    orig_out: DWORD,
    w: u16 = 80,
    h: u16 = 24,

    pub fn init() !Terminal {
        const in = GetStdHandle(STD_INPUT_HANDLE);
        const out = GetStdHandle(STD_OUTPUT_HANDLE);
        var orig_in: DWORD = 0;
        var orig_out: DWORD = 0;
        if (GetConsoleMode(in, &orig_in) == 0 or GetConsoleMode(out, &orig_out) == 0) return error.NotATerminal;
        // raw input: no line buffering / echo / Ctrl-C processing; deliver special keys as VT sequences.
        // Also clear mouse + window-resize input so only keystrokes wake `readByte` — otherwise those
        // events signal the handle and `ReadFile` blocks on a non-character record, so the size poll
        // (and thus resize redraw) wouldn't run until the next keypress.
        const clear = ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT | ENABLE_MOUSE_INPUT | ENABLE_WINDOW_INPUT;
        const raw_in = (orig_in & ~clear) | ENABLE_VIRTUAL_TERMINAL_INPUT;
        _ = SetConsoleMode(in, raw_in);
        // output: enable VT processing so the same ANSI escapes the compositor emits render.
        _ = SetConsoleMode(out, orig_out | ENABLE_PROCESSED_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        _ = SetConsoleOutputCP(CP_UTF8); // UTF-8 byte stream, both directions
        _ = SetConsoleCP(CP_UTF8);
        prism.glyphs.setDetected(.unicode); // modern conhost / Windows Terminal renders Unicode
        var t = Terminal{ .in = in, .out = out, .orig_in = orig_in, .orig_out = orig_out };
        t.querySize();
        writeAll(out, "\x1b[?1049h\x1b[?25l\x1b[2J"); // alt screen + hide cursor + clear
        return t;
    }

    pub fn deinit(self: *Terminal) void {
        writeAll(self.out, "\x1b[?25h\x1b[?1049l"); // show cursor + back to the main screen
        _ = SetConsoleMode(self.in, self.orig_in);
        _ = SetConsoleMode(self.out, self.orig_out);
    }

    pub fn querySize(self: *Terminal) void {
        var info: CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (GetConsoleScreenBufferInfo(self.out, &info) != 0) {
            const w = info.srWindow.Right - info.srWindow.Left + 1;
            const h = info.srWindow.Bottom - info.srWindow.Top + 1;
            if (w > 0 and h > 0) {
                self.w = @intCast(w);
                self.h = @intCast(h);
            }
        }
    }

    /// One byte if input arrives within the tick window, else null. No VMIN/VTIME on Windows, so we
    /// wait on the input handle (signaled when input is ready) with a timeout, then read one byte.
    pub fn readByte(self: *Terminal) ?u8 {
        if (WaitForSingleObject(self.in, 100) != WAIT_OBJECT_0) return null;
        var b: [1]u8 = undefined;
        var read: DWORD = 0;
        if (ReadFile(self.in, &b, 1, &read, null) == 0 or read != 1) return null;
        return b[0];
    }

    pub fn present(self: *Terminal, bytes: []const u8) void {
        writeAll(self.out, bytes);
    }
};
