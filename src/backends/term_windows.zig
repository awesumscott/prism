//! Windows console backend. Same I/O surface as the POSIX one (`init`/`deinit`/`querySize`/`readByte`/
//! `present`) so the shared loop drives it unchanged. Rendering is identical — Windows 10+ honours the
//! same ANSI/VT escapes once `ENABLE_VIRTUAL_TERMINAL_PROCESSING` is on, so the compositor's output is
//! reused verbatim. INPUT is read as console *records* (`ReadConsoleInputW`), not a VT byte stream: that
//! delivers resize as a first-class `WINDOW_BUFFER_SIZE_EVENT` (so the layout reflows) and never blocks
//! on non-character events; key events are translated here (arrows → the `ESC[…` sequences the shared
//! loop already understands). Raw `kernel32` externs; compile-verified by cross-compiling.

const std = @import("std");
const prism = @import("prism");
const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const DWORD = windows.DWORD;
const BOOL = c_int; // Win32 BOOL is a 32-bit int; the plain type so `== 0` works (std's is wrapped)

const STD_INPUT_HANDLE: DWORD = 0xFFFFFFF6; // (DWORD)-10
const STD_OUTPUT_HANDLE: DWORD = 0xFFFFFFF5; // (DWORD)-11
// input modes
const ENABLE_PROCESSED_INPUT: DWORD = 0x0001;
const ENABLE_LINE_INPUT: DWORD = 0x0002;
const ENABLE_ECHO_INPUT: DWORD = 0x0004;
const ENABLE_WINDOW_INPUT: DWORD = 0x0008; // we WANT these: resize → WINDOW_BUFFER_SIZE_EVENT records
const ENABLE_MOUSE_INPUT: DWORD = 0x0010;
const ENABLE_QUICK_EDIT_MODE: DWORD = 0x0040; // swallows mouse records for text selection: must be off
const ENABLE_EXTENDED_FLAGS: DWORD = 0x0080; // required for the quick-edit bit to be honoured
// output modes
const ENABLE_PROCESSED_OUTPUT: DWORD = 0x0001;
const ENABLE_VIRTUAL_TERMINAL_PROCESSING: DWORD = 0x0004;
const WAIT_OBJECT_0: DWORD = 0x0;
const CP_UTF8: c_uint = 65001;

const KEY_EVENT: u16 = 0x0001;
const MOUSE_EVENT: u16 = 0x0002;
const WINDOW_BUFFER_SIZE_EVENT: u16 = 0x0004;

const COORD = extern struct { X: i16, Y: i16 };
const SMALL_RECT = extern struct { Left: i16, Top: i16, Right: i16, Bottom: i16 };
const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
    dwSize: COORD,
    dwCursorPosition: COORD,
    wAttributes: u16,
    srWindow: SMALL_RECT,
    dwMaximumWindowSize: COORD,
};
const MOUSE_EVENT_RECORD = extern struct {
    dwMousePosition: COORD,
    dwButtonState: DWORD,
    dwControlKeyState: DWORD,
    dwEventFlags: DWORD,
};
const KEY_EVENT_RECORD = extern struct {
    bKeyDown: BOOL,
    wRepeatCount: u16,
    wVirtualKeyCode: u16,
    wVirtualScanCode: u16,
    uChar: u16, // UnicodeChar
    dwControlKeyState: DWORD,
};
const INPUT_RECORD = extern struct {
    EventType: u16,
    _pad: u16 = 0,
    Event: extern union {
        key: KEY_EVENT_RECORD,
        size: extern struct { dwSize: COORD },
        mouse: MOUSE_EVENT_RECORD,
        _bytes: [16]u8,
    },
};

extern "kernel32" fn GetStdHandle(nStdHandle: DWORD) callconv(.winapi) HANDLE;
extern "kernel32" fn GetConsoleMode(h: HANDLE, mode: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleMode(h: HANDLE, mode: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleOutputCP(cp: c_uint) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn ReadConsoleInputW(h: HANDLE, buf: *INPUT_RECORD, len: DWORD, read: *DWORD) callconv(.winapi) BOOL;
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
    // a tiny pending queue so one key can yield a multi-byte sequence (arrow → ESC [ X) across reads
    pending: [prism.enix_term.win_mouse_report_max]u8 = undefined,
    pend_len: u8 = 0,
    pend_pos: u8 = 0,
    /// Console mouse records are translated into SGR reports (`prism.enix_term.winMouseReport`) while on.
    mouse: bool = false,
    mouse_state: prism.enix_term.WinMouseState = .{},

    pub fn init() !Terminal {
        const in = GetStdHandle(STD_INPUT_HANDLE);
        const out = GetStdHandle(STD_OUTPUT_HANDLE);
        var orig_in: DWORD = 0;
        var orig_out: DWORD = 0;
        if (GetConsoleMode(in, &orig_in) == 0 or GetConsoleMode(out, &orig_out) == 0) return error.NotATerminal;
        // raw input: no line/echo/Ctrl-C processing, no mouse records until `setMouse`; DO get window-resize records. We read
        // records (not a VT byte stream), so we translate keys ourselves below.
        const clear = ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT | ENABLE_MOUSE_INPUT;
        _ = SetConsoleMode(in, (orig_in & ~clear) | ENABLE_WINDOW_INPUT);
        // output: enable VT processing so the same ANSI escapes the compositor emits render.
        _ = SetConsoleMode(out, orig_out | ENABLE_PROCESSED_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        _ = SetConsoleOutputCP(CP_UTF8);
        prism.glyphs.setDetected(.unicode); // modern conhost / Windows Terminal renders Unicode
        var t = Terminal{ .in = in, .out = out, .orig_in = orig_in, .orig_out = orig_out };
        t.fetchSize(); // initial size; thereafter resize records keep it current
        writeAll(out, "\x1b[?1049h\x1b[?25l\x1b[2J"); // alt screen + hide cursor + clear
        return t;
    }

    /// Turn mouse reporting on or off for the loop (`RunOptions.mouse`). On Windows the console delivers
    /// `MOUSE_EVENT_RECORD`s once `ENABLE_MOUSE_INPUT` is set and quick-edit (which swallows them for text
    /// selection) is off; `readByte` turns each record into the SGR report the shared decoder reads. No VT
    /// enable bytes are written, so the console's own selection is left alone until this is called.
    pub fn setMouse(self: *Terminal, on: bool) void {
        var mode: DWORD = 0;
        if (GetConsoleMode(self.in, &mode) == 0) return;
        const next = if (on)
            (mode | ENABLE_MOUSE_INPUT | ENABLE_EXTENDED_FLAGS) & ~ENABLE_QUICK_EDIT_MODE
        else
            self.orig_in & ~(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT | ENABLE_MOUSE_INPUT) | ENABLE_WINDOW_INPUT;
        _ = SetConsoleMode(self.in, next);
        self.mouse = on;
        self.mouse_state = .{};
    }

    pub fn deinit(self: *Terminal) void {
        writeAll(self.out, "\x1b[?25h\x1b[?1049l"); // show cursor + back to the main screen
        _ = SetConsoleMode(self.in, self.orig_in);
        _ = SetConsoleMode(self.out, self.orig_out);
    }

    /// Read the current viewport once (for init). Not polled in the loop — under ConPTY this can lag a
    /// live resize, so the size is kept current by `WINDOW_BUFFER_SIZE_EVENT` records instead.
    fn fetchSize(self: *Terminal) void {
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

    /// The shared loop polls this; on Windows it's a no-op — the size is event-driven (set in `init`,
    /// then updated by resize records in `readByte`), and re-reading here could clobber the authoritative
    /// event size with a stale viewport.
    pub fn querySize(self: *Terminal) void {
        _ = self;
    }

    /// One input byte if available within the tick window, else null. Reads console *records*: a resize
    /// record refreshes the size (so the loop reflows) and yields null; a key-down becomes its byte (or,
    /// for arrows, an `ESC [ X` sequence queued for the next reads); everything else (key-up, focus, …)
    /// is consumed and ignored — so we never block on a non-character event.
    pub fn readByte(self: *Terminal) ?u8 {
        if (self.pend_pos < self.pend_len) {
            defer self.pend_pos += 1;
            return self.pending[self.pend_pos];
        }
        if (WaitForSingleObject(self.in, 100) != WAIT_OBJECT_0) return null;
        var rec: INPUT_RECORD = undefined;
        var n: DWORD = 0;
        if (ReadConsoleInputW(self.in, &rec, 1, &n) == 0 or n == 0) return null;
        switch (rec.EventType) {
            WINDOW_BUFFER_SIZE_EVENT => {
                const sz = rec.Event.size.dwSize; // the new size is carried IN the record (authoritative)
                if (sz.X > 0 and sz.Y > 0) {
                    self.w = @intCast(sz.X);
                    self.h = @intCast(sz.Y);
                }
                return null;
            },
            KEY_EVENT => {
                const ke = rec.Event.key;
                if (ke.bKeyDown == 0) return null; // ignore key-up
                if (prism.enix_term.winContextKeySeq(ke.wVirtualKeyCode, ke.dwControlKeyState)) |seq| {
                    @memcpy(self.pending[0 .. seq.len - 1], seq[1..]); // the first byte (ESC) is returned now
                    self.pend_len = @intCast(seq.len - 1);
                    self.pend_pos = 0;
                    return seq[0];
                }
                // Arrows, PgUp/PgDn, Home/End, Insert/Delete, F1..F12 with their modifiers, and Alt+character:
                // the VT bytes a POSIX terminal sends, so the shared `Decoder` yields the same events.
                var kseq: [prism.enix_term.win_key_seq_max]u8 = undefined;
                const seq = prism.enix_term.winKeySeq(ke.wVirtualKeyCode, ke.dwControlKeyState, ke.uChar, &kseq);
                if (seq.len != 0) { // the first byte (ESC) is returned now, the rest queued
                    @memcpy(self.pending[0 .. seq.len - 1], seq[1..]);
                    self.pend_len = @intCast(seq.len - 1);
                    self.pend_pos = 0;
                    return seq[0];
                }
                if (ke.uChar != 0 and ke.uChar < 0x80) return @intCast(ke.uChar); // ASCII (incl. \r \t Esc ^C)
                return null;
            },
            MOUSE_EVENT => {
                if (!self.mouse) return null;
                const me = rec.Event.mouse;
                var info: CONSOLE_SCREEN_BUFFER_INFO = undefined;
                var ox: i32 = 0;
                var oy: i32 = 0;
                if (GetConsoleScreenBufferInfo(self.out, &info) != 0) { // the record's cell is buffer-relative
                    ox = info.srWindow.Left;
                    oy = info.srWindow.Top;
                }
                var out: [prism.enix_term.win_mouse_report_max]u8 = undefined;
                const rep = prism.enix_term.winMouseReport(&self.mouse_state, .{
                    .x = @as(i32, me.dwMousePosition.X) - ox,
                    .y = @as(i32, me.dwMousePosition.Y) - oy,
                    .buttons = me.dwButtonState,
                    .flags = me.dwEventFlags,
                    .ctrl = me.dwControlKeyState,
                }, &out);
                if (rep.len == 0) return null;
                @memcpy(self.pending[0..rep.len], rep);
                self.pend_len = @intCast(rep.len);
                self.pend_pos = 1;
                return self.pending[0];
            },
            else => return null, // focus / menu
        }
    }

    pub fn present(self: *Terminal, bytes: []const u8) void {
        writeAll(self.out, bytes);
    }
};
