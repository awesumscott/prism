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

/// Is the terminal a UTF-8 one? Heuristic on the POSIX locale env (the standard tell), so the app can
/// pick Unicode glyphs where they'll render and fall back to ASCII otherwise. Lives in the backend
/// because the platform-free library can't read the environment — and this Zig has no `posix.getenv`,
/// so we read `/proc/self/environ` directly (Linux; this backend is Linux-only anyway). Precedence
/// LC_ALL ▸ LC_CTYPE ▸ LANG; a set-but-non-UTF-8 (or unset) locale ⇒ ASCII (the safe baseline).
pub fn unicodeAvailable() bool {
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
        raw.cc[@intFromEnum(posix.V.MIN)] = 0;
        raw.cc[@intFromEnum(posix.V.TIME)] = 1;
        try posix.tcsetattr(in, .FLUSH, raw);
        // Tell the library what this terminal can render, so `.auto` glyph controls downgrade to ASCII
        // on a non-UTF-8 terminal with no app code (an app can still force a tier via `prism.glyphs`).
        // (An ANSI terminal is UTF-8 or 7-bit here; the `.cp437` tier is for a VGA-text backend.)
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

// ── live-demo state: the buttons' action handlers are plain fn pointers, so they reach the shared
// counter + its bound signal through file-scope handles. The signal text is double-buffered because
// `Signal.set` compares by CONTENT — the previous value must stay intact across the compare.
var g_counter: i32 = 0;
var g_count_sig: ?*prism.Signal([]const u8) = null;
var g_count_buf: [2][32]u8 = undefined;
var g_count_bi: u1 = 0;
fn refreshCounter() void {
    if (g_count_sig) |s| {
        const t = std.fmt.bufPrint(&g_count_buf[g_count_bi], "counter: {d}", .{g_counter}) catch "counter";
        s.set(t);
        g_count_bi ^= 1;
    }
}
fn onInc(_: *prism.Control) void {
    g_counter += 1;
    refreshCounter();
}
fn onDec(_: *prism.Control) void {
    g_counter -= 1;
    refreshCounter();
}
fn onReset(_: *prism.Control) void {
    g_counter = 0;
    refreshCounter();
}
var g_wrap_sig: ?*prism.Signal([]const u8) = null;
fn onWrap(_: *prism.Control, on: bool) void {
    if (g_wrap_sig) |s| s.set(if (on) "wrap: on" else "wrap: off"); // distinct literals ⇒ no double-buffer
}

/// The interactive showcase: a `Border` ▸ `StackPanel` ▸ `Grid` dashboard of focusable `Button`s and a
/// `Signal`-bound counter, with Unicode cluster text. Tab cycles focus (the focused button highlights);
/// Enter/Space invokes the focused button's cap-checked action, whose handler writes the bound signal,
/// so you watch reactivity + focus + the minimal diff over a real TTY. The dirty-flag `Scheduler` means
/// an idle tick paints nothing. The terminal is re-sized each frame. `q`/Esc/Ctrl-C quits.
pub fn runLive() !void {
    const alloc = std.heap.page_allocator;
    var term = try Terminal.init();
    defer term.deinit();

    // (Glyph mode was auto-detected in Terminal.init — Checkbox follows it with no wiring here.)
    var count = prism.Signal([]const u8).init("counter: 0");
    g_count_sig = &count;
    var wrap = prism.Signal([]const u8).init("wrap: off");
    g_wrap_sig = &wrap;

    var title = prism.TextBlock.init("the enix annex · prism — live");
    title.fg = .green;
    var blank = prism.TextBlock.init("");

    // a Grid: column 0 = focusable controls (buttons + a checkbox), column 1 = a bound value / sample.
    var btn_inc = prism.Button.init("Increment", &.{.{ .verb = .invoke, .handler = onInc }});
    var btn_dec = prism.Button.init("Decrement", &.{.{ .verb = .invoke, .handler = onDec }});
    var btn_reset = prism.Button.init("Reset", &.{.{ .verb = .invoke, .handler = onReset }});
    var cb_wrap = prism.Checkbox.init("Wrap text", false);
    cb_wrap.on_change = onWrap;
    var v_count = prism.TextBlock.init("");
    v_count.bindText(&count);
    v_count.fg = .cyan;
    var v_uni = prism.TextBlock.init("日本 café ☕ 😀 🇺🇸");
    var v_wrap = prism.TextBlock.init("");
    v_wrap.bindText(&wrap);
    v_wrap.fg = .cyan;
    var v_hint = prism.TextBlock.init("Tab: move focus · Enter/Space: activate · q: quit");

    const cols = [_]prism.Track{ .{ .fixed = 16 }, .{ .star = 1 } };
    const rows = [_]prism.Track{ .auto, .auto, .auto, .auto };
    const kids = [_]*prism.Control{
        &btn_inc.control,   &v_count.control,
        &btn_dec.control,   &v_uni.control,
        &cb_wrap.control,   &v_wrap.control,
        &btn_reset.control, &v_hint.control,
    };
    const place = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
        .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
        .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
    };
    var grid = prism.Grid.init(&cols, &rows, &kids, &place);
    var stack = prism.StackPanel.init(&.{ &title.control, &blank.control, &grid.control });
    var border = prism.Border.init(&stack.control);
    border.fg = .blue;

    // explicit tab order: the three buttons then the checkbox (Space toggles it)
    const focus_items = [_]*prism.Control{ &btn_inc.control, &btn_dec.control, &btn_reset.control, &cb_wrap.control };
    var ring = prism.FocusRing.init(&focus_items);

    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    var force_full = true;
    var sched = prism.Scheduler.init(&border.control);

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
            // Tab cycles focus; Enter/Space route to the focused button → its cap-checked invoke. A
            // consumed key invalidated something (focus move or the bound signal) ⇒ the next frame paints.
            _ = ring.handleKey(k);
        }
    }
}
