//! POSIX terminal backend — Linux, macOS, the BSDs. termios raw mode + ANSI escapes; the I/O surface
//! the shared loop (`terminal.zig`) drives: `init`/`deinit`, `querySize`, `readByte`, `present`. Not
//! host-tested (needs a real TTY); compile-verified per target.

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");
const posix = std.posix;

// `TIOCGWINSZ` is an `_IOR('t',104,winsize)` — same value across the BSDs/macOS, different on Linux.
const TIOCGWINSZ: u32 = switch (builtin.target.os.tag) {
    .linux => 0x5413,
    else => 0x40087468, // macOS + *BSD
};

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
    const env = buf[0..len]; // NUL-separated KEY=VALUE entries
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

pub const Terminal = struct {
    in: posix.fd_t,
    out: posix.fd_t,
    orig: posix.termios,
    w: u16 = 80,
    h: u16 = 24,

    pub fn init() !Terminal {
        const in = posix.STDIN_FILENO;
        const out = posix.STDOUT_FILENO;
        const orig = try posix.tcgetattr(in);
        var raw = orig;
        // Raw-ish mode: no canonical line buffering, no echo, we own Ctrl-C/flow-control.
        raw.lflag.ICANON = false;
        raw.lflag.ECHO = false;
        raw.lflag.ISIG = false;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        // read() returns after up to VTIME tenths of a second with whatever's there (the loop tick).
        raw.cc[@backingInt(posix.V.MIN)] = 0;
        raw.cc[@backingInt(posix.V.TIME)] = 1;
        try posix.tcsetattr(in, .FLUSH, raw);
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
        const rc = posix.system.ioctl(self.out, TIOCGWINSZ, @intFromPtr(&ws)); // raw syscall (0 = ok)
        if (rc == 0 and ws.col > 0 and ws.row > 0) {
            self.w = ws.col;
            self.h = ws.row;
        }
    }

    /// One byte if available within the VTIME window, else null (the loop keeps ticking).
    pub fn readByte(self: *Terminal) ?u8 {
        var b: [1]u8 = undefined;
        const n = posix.read(self.in, &b) catch return null;
        return if (n == 1) b[0] else null;
    }

    pub fn present(self: *Terminal, bytes: []const u8) void {
        writeAll(self.out, bytes);
    }
};
