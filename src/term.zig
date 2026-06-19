//! The interactive terminal backend (slice 4): raw mode, alt screen, size query, the live
//! render loop. Kept OUT of `prism.zig` so the library stays platform-free + host-tested — this is
//! the POSIX-coupled backend, not host-tested (needs a real TTY). Compile-verified; run it with
//! `zig build run -- live`.

const std = @import("std");
const prism = @import("prism");
const posix = std.posix;

fn writeAll(fd: posix.fd_t, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = posix.system.write(fd, bytes.ptr + off, bytes.len - off); // raw syscall (usize)
        if (n == 0 or n > bytes.len - off) return; // 0 or an error (-errno as a huge usize) ⇒ stop
        off += n;
    }
}

const TIOCGWINSZ: u32 = 0x5413; // linux: get window size (avoids std-version constant churn)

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
        raw.cc[@intFromEnum(posix.V.MIN)] = 0;
        raw.cc[@intFromEnum(posix.V.TIME)] = 1;
        try posix.tcsetattr(in, .FLUSH, raw);
        var t = Terminal{ .in = in, .out = out, .orig = orig };
        t.querySize();
        writeAll(out, "\x1b[?1049h\x1b[?25l\x1b[2J"); // alt screen + hide cursor + clear
        return t;
    }

    pub fn deinit(self: *Terminal) void {
        writeAll(self.out, "\x1b[?25h\x1b[?1049l"); // show cursor + back to the main screen
        posix.tcsetattr(self.in, .FLUSH, self.orig) catch {};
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

/// The live loop: lay out + render to a back buffer, diff against the front, write the minimal delta,
/// swap. Every keypress updates a bound `Signal` (so you watch reactivity + the minimal diff over a
/// real TTY); the terminal is re-sized each frame (resize ⇒ full repaint). `q`/Esc/Ctrl-C quits.
pub fn runLive() !void {
    const alloc = std.heap.page_allocator;
    var term = try Terminal.init();
    defer term.deinit();

    var sbuf: [2][96]u8 = undefined; // double-buffer the status text (the Signal compares by content)
    var sb: u1 = 0;
    var status = prism.Signal([]const u8).init("press keys - q to quit");

    var title = prism.TextBlock.init("the enix annex - prism live");
    title.fg = .green;
    var blank = prism.TextBlock.init("");
    var line = prism.TextBlock.init("");
    line.bindText(&status);
    var hint = prism.TextBlock.init("(Signal -> invalidate -> minimal diff, over a real TTY)");
    var panel = prism.StackPanel.init(&.{ &title.control, &blank.control, &line.control, &hint.control });

    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    var keys: usize = 0;
    var force_full = true;
    var sched = prism.Scheduler.init(&panel.control); // slice 5c: only relayout/repaint when dirty

    while (true) {
        const ow = term.w;
        const oh = term.h;
        term.querySize();
        if (term.w != ow or term.h != oh) {
            front.deinit(alloc);
            back.deinit(alloc);
            front = try prism.Surface.init(alloc, term.w, term.h);
            back = try prism.Surface.init(alloc, term.w, term.h);
            sched.invalidateAll(); // resize ⇒ full relayout next frame
            force_full = true;
        }

        // The scheduler renders into `back` only if something's dirty; an idle tick paints nothing and
        // we skip the diff + present entirely (no per-tick relayout when the UI is quiescent).
        if (sched.frame(&back, .{ .x = 0, .y = 0, .w = term.w, .h = term.h }) or force_full) {
            if (force_full) {
                term.present("\x1b[2J");
                @memset(front.cells, .{}); // diff against a blank front ⇒ everything repaints
                force_full = false;
            }
            var delta = prism.AnsiBuf{};
            prism.diffToAnsi(&front, &back, &delta);
            term.present(delta.slice());

            const tmp = front; // swap (the just-presented frame becomes the new baseline)
            front = back;
            back = tmp;
        }

        if (term.readByte()) |k| {
            if (k == 'q' or k == 27 or k == 3) break; // q / Esc / Ctrl-C
            keys += 1;
            const printable: u8 = if (k >= 0x20 and k < 0x7f) k else '?';
            const msg = std.fmt.bufPrint(&sbuf[sb], "key #{d}: '{c}' (0x{x:0>2}) - q to quit", .{ keys, printable, k }) catch "key";
            status.set(msg); // a real change marks dirty ⇒ the next frame paints; a repeat is a no-op
            sb ^= 1;
        }
    }
}
