//! POSIX terminal backend — Linux, macOS, the BSDs. termios raw mode + ANSI escapes; the I/O surface
//! the shared loop (`terminal.zig`) drives: `init`/`deinit`, `querySize`, `readByte`, `present`. Raw mode and the
//! window size need a real TTY and are compile-verified per target; `readFd` and the locale rules are host-tested.

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");
const ReadOutcome = prism.enix_term.ReadOutcome;
const posix = std.posix;

fn writeAll(fd: posix.fd_t, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        // The raw syscall returns `usize` on Linux (errors = huge -errno) and `isize` on Darwin
        // (errors = -1); `@bitCast` to isize normalizes both — ≤ 0 means error/EOF, else bytes written.
        const n: isize = @bitCast(posix.system.write(fd, bytes.ptr + off, bytes.len - off));
        if (n <= 0) return;
        off += @intCast(n);
    }
}

/// Is the terminal UTF-8? On Linux we read the locale from `/proc/self/environ` (this Zig has no
/// `posix.getenv`); macOS/BSD have no `/proc` and their terminals are UTF-8 by convention, so assume
/// so there. Precedence LC_ALL ▸ LC_CTYPE ▸ LANG; a set-but-non-UTF-8 (or unset) locale ⇒ ASCII.
pub fn unicodeAvailable() bool {
    if (builtin.target.os.tag != .linux) return true; // macOS/BSD terminals are UTF-8 by default
    var buf: [16384]u8 = undefined;
    const fd = posix.openat(posix.AT.FDCWD, "/proc/self/environ", .{}, 0) catch return false;
    defer _ = posix.system.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const n = posix.read(fd, buf[len..]) catch break;
        if (n == 0) break;
        len += n;
    }
    return unicodeIn(buf[0..len]);
}

/// Whether the NUL-separated `KEY=VALUE` environment names a UTF-8 locale: the first of LC_ALL, LC_CTYPE, LANG that is
/// set and non-empty decides (an empty one falls through), and none set is ASCII.
fn unicodeIn(env: []const u8) bool {
    for ([_][]const u8{ "LC_ALL=", "LC_CTYPE=", "LANG=" }) |prefix| {
        const val = findEnv(env, prefix) orelse continue;
        if (val.len == 0) continue; // empty ⇒ fall through to the next-precedence var
        return containsUtf8(val);
    }
    return false;
}
fn findEnv(env: []const u8, prefix: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |entry| {
        if (std.mem.startsWith(u8, entry, prefix)) return entry[prefix.len..];
    }
    return null;
}
fn containsUtf8(v: []const u8) bool {
    var i: usize = 0;
    while (i < v.len) : (i += 1) {
        if (std.ascii.startsWithIgnoreCase(v[i..], "utf-8") or std.ascii.startsWithIgnoreCase(v[i..], "utf8")) return true;
    }
    return false;
}

/// The loop tick: how long `readByte` waits for a byte before reporting `.idle`.
const tick_ms = 100;

/// Assumes `fd` is a pty or a pipe, where `poll` works. macOS's `poll` answers `POLLNVAL` for a device (a bare tty
/// device node rather than a pty) and would end the loop as `.quit`; this was not tried on a Mac (none to test on).
///
/// One byte from `fd` within `timeout_ms`: `.idle` when none arrived (or the call was interrupted), `.quit` at end of
/// input: the peer closed (a read of 0 bytes after `POLLHUP`), or a read error (`POLLERR`, a closed descriptor).
pub fn readFd(fd: posix.fd_t, timeout_ms: i32) ReadOutcome {
    var fds = [1]posix.pollfd{.{ .fd = fd, .events = posix.POLL.IN, .revents = 0 }};
    const ready = posix.poll(&fds, timeout_ms) catch |e| return if (e == error.SignalInterrupt) .idle else .quit;
    if (ready == 0) return .idle;
    var b: [1]u8 = undefined;
    const n = posix.read(fd, &b) catch |e| return if (e == error.WouldBlock) .idle else .quit;
    return if (n == 1) .{ .byte = b[0] } else .quit; // 0: end of file
}

pub const Terminal = struct {
    in: posix.fd_t,
    out: posix.fd_t,
    orig: posix.termios,
    w: u16 = 80,
    h: u16 = 24,

    /// The platform-independent set `run_app.RunError` carries: no terminal on stdin, or no raw mode.
    pub const InitError = error{ NotATerminal, TerminalSetupFailed };

    pub fn init() InitError!Terminal {
        const in = posix.STDIN_FILENO;
        const out = posix.STDOUT_FILENO;
        const orig = posix.tcgetattr(in) catch return error.NotATerminal;
        var raw = orig;
        // Raw-ish mode: no canonical line buffering, no echo, we own Ctrl-C/flow-control.
        raw.lflag.ICANON = false;
        raw.lflag.ECHO = false;
        raw.lflag.ISIG = false;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        // A blocking one-byte read: `readFd` polls for the loop tick itself, so a read that returns 0 is the end of the input,
        // never a timeout (with VMIN 0 / VTIME 1 the two cannot be told apart, and a closed terminal spun the loop).
        raw.cc[@backingInt(posix.V.MIN)] = 1;
        raw.cc[@backingInt(posix.V.TIME)] = 0;
        posix.tcsetattr(in, .FLUSH, raw) catch return error.TerminalSetupFailed;
        // Tell the library what this terminal can render, so `.auto` glyph controls downgrade to ASCII
        // on a non-UTF-8 terminal with no app code (an ANSI terminal is UTF-8 or 7-bit here).
        prism.glyphs.setDetected(if (unicodeAvailable()) .unicode else .ascii7);
        var t = Terminal{ .in = in, .out = out, .orig = orig };
        t.querySize();
        writeAll(out, "\x1b[?1049h\x1b[?25l\x1b[2J"); // alt screen + hide cursor + clear
        return t;
    }

    pub fn deinit(self: *Terminal) void {
        writeAll(self.out, "\x1b[?25h\x1b[?1049l"); // show cursor + back to the main screen
        posix.tcsetattr(self.in, .FLUSH, self.orig) catch {};
    }

    /// Turn mouse reporting on or off (SGR button-event tracking, `RunOptions.mouse`).
    pub fn setMouse(self: *Terminal, on: bool) void {
        self.present(if (on) prism.enix_term.mouse_on else prism.enix_term.mouse_off);
    }

    pub fn querySize(self: *Terminal) void {
        var ws: posix.winsize = undefined;
        const rc = posix.system.ioctl(self.out, posix.T.IOCGWINSZ, @intFromPtr(&ws)); // raw syscall (0 = ok)
        if (rc == 0 and ws.col > 0 and ws.row > 0) {
            self.w = ws.col;
            self.h = ws.row;
        }
    }

    /// One byte if available within the loop tick (100 ms), `.idle` otherwise; `.quit` when the input has ended (EOF, a hung-up
    /// terminal, a read error), which is not a keypress any control gets a vote on.
    pub fn readByte(self: *Terminal) ReadOutcome {
        return readFd(self.in, tick_ms);
    }

    pub fn present(self: *Terminal, bytes: []const u8) void {
        writeAll(self.out, bytes);
    }
};

const testing = std.testing;

test "unicodeIn: LC_ALL beats LC_CTYPE beats LANG, and an empty one falls through" {
    try testing.expect(unicodeIn("LANG=en_US.UTF-8\x00"));
    try testing.expect(!unicodeIn("LANG=C\x00"));
    try testing.expect(!unicodeIn("PATH=/bin\x00"));
    try testing.expect(!unicodeIn("LC_ALL=C\x00LANG=en_US.UTF-8\x00")); // LC_ALL decides, even over a UTF-8 LANG
    try testing.expect(unicodeIn("LC_ALL=en_US.utf8\x00LANG=C\x00"));
    try testing.expect(!unicodeIn("LC_CTYPE=C\x00LANG=en_US.UTF-8\x00")); // LC_CTYPE over LANG
    try testing.expect(unicodeIn("LC_ALL=\x00LC_CTYPE=\x00LANG=de_DE.UTF-8\x00")); // empty falls through to LANG
    try testing.expect(unicodeIn("LC_ALL=\x00LC_CTYPE=C.UTF-8\x00LANG=C\x00"));
}

test "findEnv and containsUtf8" {
    try testing.expectEqualStrings("b", findEnv("A=a\x00B=b\x00", "B=").?);
    try testing.expect(findEnv("A=a\x00", "B=") == null);
    try testing.expect(containsUtf8("xx.UTF-8") and containsUtf8("en_US.utf8") and !containsUtf8("ISO-8859-1"));
}

test "readFd: a byte is a byte, an open silent pipe is idle, a closed pipe is quit (not idle forever)" {
    var fds: [2]i32 = undefined;
    try testing.expectEqual(@as(usize, 0), @as(usize, @intCast(posix.system.pipe(&fds))));
    const r = fds[0];
    const w = fds[1];
    defer _ = posix.system.close(r);
    try testing.expectEqual(ReadOutcome.idle, readFd(r, 1)); // nothing yet
    _ = posix.system.write(w, "a", 1);
    try testing.expectEqual(ReadOutcome{ .byte = 'a' }, readFd(r, 1));
    try testing.expectEqual(ReadOutcome.idle, readFd(r, 1));
    _ = posix.system.write(w, "b", 1);
    _ = posix.system.close(w); // the writer goes away with a byte still queued
    try testing.expectEqual(ReadOutcome{ .byte = 'b' }, readFd(r, 1)); // what was sent is still read
    try testing.expectEqual(ReadOutcome.quit, readFd(r, 1)); // then end of input
    try testing.expectEqual(ReadOutcome.quit, readFd(r, 1)); // and it stays ended
}

test "readFd: a descriptor that is not open is quit" {
    var fds: [2]i32 = undefined;
    try testing.expectEqual(@as(usize, 0), @as(usize, @intCast(posix.system.pipe(&fds))));
    _ = posix.system.close(fds[1]);
    _ = posix.system.close(fds[0]); // closed again below its use: poll reports it invalid
    try testing.expectEqual(ReadOutcome.quit, readFd(fds[0], 1));
}
