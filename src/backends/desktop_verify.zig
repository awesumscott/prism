//! `desktop-verify`: the desktop host's shell on a real window ("desktop-host.md" "What each tier can prove", the shell
//! bullet). One driver, two platforms, chosen at comptime.
//!
//! Windows (`zig build desktop-verify -Ddesktop=wgz`): a test exe, cross-built and run from WSL through interop, that opens
//! the wgz shell's window over a small tree and drives it the way an interop-launched process can: Win32 messages posted to
//! the window (never `SendInput`, never a screen read: a process started through interop gets no foreground), and the window
//! read back with `PrintWindow`.
//!
//! Linux (`zig build desktop-verify-x11 -Ddesktop=wgz`): a native test exe that starts an Xvfb of its own (`-displayfd`, abstract
//! socket only), points `DISPLAY` at it and the Vulkan loader at lavapipe (so no GPU or desktop is needed), and drives the
//! window from a second X connection through XTEST (key and pointer events the server makes itself, so they take the whole
//! input path: XKB for keys and characters, XInput 2 for the pointer), `SetInputFocus` (Xvfb has no window manager), and a
//! `WM_DELETE_WINDOW` client message for the close; the window is read back with `GetImage`. The connection is wgz's own wire
//! client (`Conn`), reached through the type of `ChildWindow.conn`; wgz exports no test rig.
//!
//! The drive runs on the session thread, from the session's own tick, one step a tick:
//! - the first frame is uploaded whole, and the capture of the window equals `pixels()`;
//! - a key reaches a control's `on_key_edge`; characters enter a focused `TextInput` once (the same key's `down` is not
//!   translated); a Space reaches a Button as the translated key; a click reaches it as a pointer;
//! - after the typing and a focus move, the last upload is the session's damage rect and under half the surface, and
//!   the capture still equals `pixels()` (the uploads before it are counted, not measured);
//! - a close request (`WM_CLOSE`, or `WM_DELETE_WINDOW`) ends `run`;
//! - every prism callback ran on the thread that called `run`;
//! - a window the window thread cannot make (a title that is not UTF-8) is `run`'s error, not a crash;
//! - Linux: no `DISPLAY`, or a display with no server behind it, is `error.NoWindowSystem`.

const std = @import("std");
const prism = @import("prism");
const core = @import("prism_desktop");
const shell = @import("desktop_shell");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;
/// What the driver needs of a platform: `begin`/`end` (a server, a connection), `prepare` (once, as the window settles), `key`,
/// `char`, `mouse`, `requestClose` and `compare` (the capture against `pixels()`).
const Plat = if (is_windows) Win else X11;
const Key = enum { arrow_left, a, space };
const Mouse = enum { move, down, up };
const Compare = enum { equal, different, no_capture };

const ticks_per_step = 240; // a tick is a refresh interval: seconds, with room for a slow capture

// ── what the controls recorded, and on which thread ──────────────────────────────────────────────────

var main_tid: std.Thread.Id = undefined;
var foreign_callbacks: u32 = 0; // callbacks that ran on another thread than `run`'s caller
var callbacks: u32 = 0;
var edge_downs: u32 = 0;
var edge_ups: u32 = 0;
var invokes: u32 = 0;

fn note() void {
    callbacks += 1;
    if (std.Thread.getCurrentId() != main_tid) foreign_callbacks += 1;
}

fn onEdge(_: *prism.Control, edge: prism.KeyEdge) bool {
    note();
    if (edge.key != .arrow_left) return false;
    switch (edge.action) {
        .down => edge_downs += 1,
        .up => edge_ups += 1,
        .repeat => {},
    }
    return true;
}

fn onInvoke(_: *prism.Control, _: ?*anyopaque) void {
    note();
    invokes += 1;
}

const invoke_actions = [_]prism.Action{.{ .verb = .invoke, .handler = onInvoke }};

// ── the driver ─────────────────────────────────────────────────────────────────────────────────────

const Step = enum { settle, capture_first, keys, text, translated_key, click, damage, close, done };

const Driver = struct {
    ti: prism.TextInput = prism.TextInput.init(),
    btn: prism.Button = prism.Button.init("go", &invoke_actions),
    img: prism.Image = prism.Image.init("pic"),
    items: [3]*prism.Control = undefined,
    ring: prism.FocusRing = undefined,
    kids: [3]*prism.Control = undefined,
    stack: prism.StackPanel = undefined,

    win: ?shell.Window = null,
    step: Step = .settle,
    in_step: u32 = 0,
    quiet: u32 = 0,
    last_uploads: u64 = 0,
    uploads_before: u64 = 0,
    failure: ?[]const u8 = null,
    sent: bool = false,
    sent2: bool = false,
    flags: u32 = 2, // Windows: PW_RENDERFULLCONTENT
    log_buf: [256]u8 = undefined,

    fn setup(self: *Driver) void {
        self.items = .{ &self.ti.control, &self.btn.control, &self.img.control };
        self.ring = prism.FocusRing.init(&self.items);
        self.kids = self.items;
        self.stack = prism.StackPanel.init(&self.kids);
        self.img.control.on_key_edge = onEdge;
    }

    fn fail(self: *Driver, comptime fmt: []const u8, args: anytype) void {
        if (self.failure == null) self.failure = std.fmt.bufPrint(&self.log_buf, fmt, args) catch "failure (message too long)";
        if (self.win) |w| w.app.closing = true;
    }

    fn advance(self: *Driver, to: Step) void {
        std.debug.print("desktop-verify: step {s} ok\n", .{@tagName(self.step)});
        self.step = to;
        self.in_step = 0;
        self.sent = false;
        self.sent2 = false;
    }

    /// True once per step, so a step's messages are posted once.
    fn once(self: *Driver) bool {
        if (self.sent) return false;
        self.sent = true;
        return true;
    }

    fn timedOut(self: *Driver, what: []const u8) bool {
        if (self.in_step < ticks_per_step) return false;
        if (self.win) |w| std.debug.print("desktop-verify: stats at timeout: {any}, surface {d}x{d}, quiet {d}\n", .{ w.stats.*, w.app.w, w.app.h, self.quiet });
        self.fail("step {s}: timed out waiting for {s}", .{ @tagName(self.step), what });
        return true;
    }

    /// Whether uploads stopped for a few ticks: the window settled (the creation resizes and the first paints are over).
    fn quietNow(self: *Driver, w: shell.Window) bool {
        if (w.stats.uploads == self.last_uploads and w.stats.uploads > 0) self.quiet += 1 else self.quiet = 0;
        self.last_uploads = w.stats.uploads;
        return self.quiet >= 12 and w.stats.copies >= 1;
    }

    fn center(self: *Driver, c: *const prism.Control) struct { x: i32, y: i32 } {
        const r = c.rect;
        const sess = self.win.?.app.session;
        const cell = sess.cellSize();
        const sx: i32 = if (sess.look == .cell) @intCast(cell.w) else 1;
        const sy: i32 = if (sess.look == .cell) @intCast(cell.h) else 1;
        return .{ .x = (@as(i32, r.x) + r.w / 2) * sx, .y = (@as(i32, r.y) + r.h / 2) * sy };
    }

    /// One step, from the session's tick. `app` frames run after this returns, in the same tick.
    fn tick(self: *Driver) void {
        const w = self.win orelse return;
        if (self.failure != null or self.step == .done) return;
        self.in_step += 1;
        const app = w.app;
        switch (self.step) {
            .settle => {
                if (self.in_step == 1) Plat.prepare(self);
                if (self.timedOut("the first frames to settle")) return;
                if (!self.quietNow(w)) return;
                if (w.stats.last_upload.w == 0) return;
                const whole = core.PixelRect{ .w = app.w, .h = app.h };
                if (!std.meta.eql(w.stats.last_upload, whole)) return self.fail("the last upload before settling was {any}, not the whole surface {any}", .{ w.stats.last_upload, whole });
                self.advance(.capture_first);
            },
            .capture_first => {
                if (Plat.compare(self, w) == .equal) {
                    _ = self.ring.focus(&self.img.control);
                    self.advance(.keys);
                } else if (self.timedOut("the window capture to equal pixels()")) return;
            },
            .keys => {
                if (self.once()) {
                    Plat.key(self, .arrow_left, true);
                    Plat.key(self, .arrow_left, false);
                }
                if (edge_downs == 1 and edge_ups == 1) {
                    _ = self.ring.focus(&self.ti.control);
                    self.advance(.text);
                } else if (self.timedOut("the posted arrow key to reach on_key_edge")) return;
            },
            .text => {
                // Text input turns on in the frame after the focus moved; the flag gates `text` at once.
                if (self.in_step == 6 and self.once()) {
                    self.uploads_before = w.stats.uploads;
                    Plat.key(self, .a, true); // on Windows the pump's TranslateMessage makes its WM_CHAR, the one "a"; the key itself is not translated
                    Plat.key(self, .a, false);
                }
                if (self.in_step < 6) return;
                // The characters follow once the "a" is in, so the order is the posted one.
                if (self.ti.slice().len == 1 and !self.sent2) {
                    self.sent2 = true;
                    Plat.char(self, 'b');
                    Plat.char(self, 'c');
                }
                if (self.ti.slice().len >= 3 and self.in_step > 40) {
                    if (!std.mem.eql(u8, self.ti.slice(), "abc")) return self.fail("typed \"abc\", the TextInput holds \"{s}\"", .{self.ti.slice()});
                    _ = self.ring.focus(&self.btn.control);
                    self.quiet = 0;
                    self.advance(.damage);
                } else if (self.timedOut("the posted characters to reach the TextInput")) return;
            },
            .damage => {
                // One control changed. The window shows what the session painted (the capture equals `pixels()`), the typing
                // uploaded something, and the last upload is the session's damage rect, under half the surface. Only the
                // last upload's rect is known (`Stats` keeps no history), so an earlier whole upload would not show here.
                if (!self.quietNow(w)) return self.checkDamageTimeout();
                if (Plat.compare(self, w) != .equal) {
                    _ = self.timedOut("the capture after the change to equal pixels()");
                    return;
                }
                const up = w.stats.last_upload;
                if (w.stats.uploads == self.uploads_before) return self.fail("the typed text uploaded nothing", .{});
                if (!std.meta.eql(up, app.session.damage())) return self.fail("uploaded {any}, the session's damage is {any}", .{ up, app.session.damage() });
                if (@as(u64, up.w) * up.h * 2 > @as(u64, app.w) * app.h) return self.fail("the upload {any} is not a fraction of the surface {d}x{d}", .{ up, app.w, app.h });
                self.advance(.translated_key);
            },
            .translated_key => {
                if (self.once()) {
                    Plat.key(self, .space, true); // Space on a focused Button: the translated key
                    Plat.key(self, .space, false);
                }
                if (invokes == 1) self.advance(.click) else if (self.timedOut("the posted Space to invoke the Button")) return;
            },
            .click => {
                if (self.once()) {
                    const c = self.center(&self.btn.control);
                    Plat.mouse(self, .move, c.x, c.y);
                    Plat.mouse(self, .down, c.x, c.y);
                    Plat.mouse(self, .up, c.x, c.y);
                }
                if (invokes == 2) self.advance(.close) else if (self.timedOut("the posted click to invoke the Button")) return;
            },
            .close => {
                if (self.once()) {
                    Plat.requestClose(self, w);
                }
                // `run` returns by itself; the timeout is the failure and ends it by hand.
                if (self.timedOut("the close request to end the run")) return;
            },
            .done => {},
        }
    }

    fn checkDamageTimeout(self: *Driver) void {
        _ = self.timedOut("the uploads to settle after the change");
    }
};

/// The Windows platform: posted messages, `PrintWindow`.
const Win = struct {
    const HWND = *anyopaque;
    const HDC = *anyopaque;
    const HGDIOBJ = *anyopaque;
    const POINT = extern struct { x: i32, y: i32 };
    const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
    const BITMAPINFOHEADER = extern struct {
        biSize: u32 = @sizeOf(BITMAPINFOHEADER),
        biWidth: i32,
        biHeight: i32,
        biPlanes: u16 = 1,
        biBitCount: u16 = 32,
        biCompression: u32 = 0,
        biSizeImage: u32 = 0,
        biXPelsPerMeter: i32 = 0,
        biYPelsPerMeter: i32 = 0,
        biClrUsed: u32 = 0,
        biClrImportant: u32 = 0,
    };
    extern "user32" fn PostMessageW(?HWND, u32, usize, isize) callconv(.winapi) i32;
    extern "user32" fn PrintWindow(HWND, HDC, u32) callconv(.winapi) i32;
    extern "user32" fn GetWindowRect(HWND, *RECT) callconv(.winapi) i32;
    extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) i32;
    extern "user32" fn ClientToScreen(HWND, *POINT) callconv(.winapi) i32;
    extern "gdi32" fn CreateCompatibleDC(?HDC) callconv(.winapi) ?HDC;
    extern "gdi32" fn CreateDIBSection(?HDC, *const BITMAPINFOHEADER, u32, *?*anyopaque, ?*anyopaque, u32) callconv(.winapi) ?HGDIOBJ;
    extern "gdi32" fn SelectObject(HDC, HGDIOBJ) callconv(.winapi) ?HGDIOBJ;
    extern "gdi32" fn DeleteObject(HGDIOBJ) callconv(.winapi) i32;
    extern "gdi32" fn DeleteDC(HDC) callconv(.winapi) i32;

    const WM_CLOSE = 0x0010;
    const WM_KEYDOWN = 0x0100;
    const WM_KEYUP = 0x0101;
    const WM_CHAR = 0x0102;
    const WM_MOUSEMOVE = 0x0200;
    const WM_LBUTTONDOWN = 0x0201;
    const WM_LBUTTONUP = 0x0202;
    const PW_RENDERFULLCONTENT = 2;

    fn hwnd(id: usize) HWND {
        return @ptrFromInt(id);
    }

    fn begin() !void {}
    fn end() void {}
    fn prepare(_: *Driver) void {}

    fn post(self: *Driver, msg: u32, wparam: usize, lparam: isize) void {
        if (PostMessageW(hwnd(self.win.?.child_window), msg, wparam, lparam) == 0) self.fail("PostMessageW {x} failed", .{msg});
    }

    fn keyMsg(self: *Driver, vk: usize, scan: u32, extended: bool, down: bool) void {
        var l: u32 = 1 | (scan << 16) | (if (extended) @as(u32, 1) << 24 else 0);
        if (!down) l |= (@as(u32, 1) << 30) | (@as(u32, 1) << 31);
        post(self, if (down) WM_KEYDOWN else WM_KEYUP, vk, @as(i32, @bitCast(l)));
    }

    fn point(x: i32, y: i32) isize {
        return @as(isize, @as(u16, @truncate(@as(u32, @bitCast(x))))) | (@as(isize, @as(u16, @truncate(@as(u32, @bitCast(y))))) << 16);
    }

    fn key(self: *Driver, k: Key, down: bool) void {
        switch (k) {
            .arrow_left => keyMsg(self, 0x25, 0x4B, true, down), // VK_LEFT, extended
            .a => keyMsg(self, 0x41, 0x1E, false, down),
            .space => keyMsg(self, 0x20, 0x39, false, down),
        }
    }

    /// A character, as the pump's `TranslateMessage` makes it for a real key.
    fn char(self: *Driver, c: u8) void {
        switch (c) {
            'b' => post(self, WM_CHAR, 'b', 0x300001),
            'c' => post(self, WM_CHAR, 'c', 0x2E0001),
            else => unreachable,
        }
    }

    fn mouse(self: *Driver, what: Mouse, x: i32, y: i32) void {
        switch (what) {
            .move => post(self, WM_MOUSEMOVE, 0, point(x, y)),
            .down => post(self, WM_LBUTTONDOWN, 1, point(x, y)),
            .up => post(self, WM_LBUTTONUP, 0, point(x, y)),
        }
    }

    fn requestClose(self: *Driver, w: shell.Window) void {
        if (PostMessageW(hwnd(w.host_window), WM_CLOSE, 0, 0) == 0) self.fail("PostMessageW WM_CLOSE failed", .{});
    }

    /// Reads the window with `PrintWindow` and compares its client area with `pixels()`: exact words.
    fn compare(self: *Driver, w: shell.Window) Compare {
        const app = w.app;
        const sw: u32 = app.w;
        const sh: u32 = app.h;
        var client: RECT = undefined;
        _ = GetClientRect(hwnd(w.child_window), &client);
        if (client.right != sw or client.bottom != sh) return .different; // a resize in flight
        var wr: RECT = undefined;
        if (GetWindowRect(hwnd(w.host_window), &wr) == 0) return .no_capture;
        var origin: POINT = .{ .x = 0, .y = 0 };
        _ = ClientToScreen(hwnd(w.child_window), &origin);
        const bw: u32 = @intCast(wr.right - wr.left);
        const bh: u32 = @intCast(wr.bottom - wr.top);
        const ox: i32 = origin.x - wr.left;
        const oy: i32 = origin.y - wr.top;
        if (ox < 0 or oy < 0 or ox + @as(i32, @intCast(sw)) > bw or oy + @as(i32, @intCast(sh)) > bh) return .no_capture;

        const dc = CreateCompatibleDC(null) orelse return .no_capture;
        defer _ = DeleteDC(dc);
        var bits: ?*anyopaque = null;
        const hdr: BITMAPINFOHEADER = .{ .biWidth = @intCast(bw), .biHeight = -@as(i32, @intCast(bh)) };
        const bmp = CreateDIBSection(null, &hdr, 0, &bits, null, 0) orelse return .no_capture;
        defer _ = DeleteObject(bmp);
        const old = SelectObject(dc, bmp) orelse return .no_capture;
        defer _ = SelectObject(dc, old);
        const px: [*]u32 = @ptrCast(@alignCast(bits.?));
        const total = @as(usize, bw) * bh;
        @memset(px[0..total], 0xFFFF00FF); // magenta: untouched
        if (PrintWindow(hwnd(w.host_window), dc, self.flags) == 0) return .no_capture;

        const want = app.session.pixels();
        var bad: u32 = 0;
        var first: ?struct { x: u32, y: u32, got: u32, want: u32 } = null;
        var black: u32 = 0;
        for (0..sh) |y| {
            const row = px[(@as(usize, @intCast(oy)) + y) * bw + @as(usize, @intCast(ox)) ..][0..sw];
            for (row, want[y * sw ..][0..sw], 0..) |g, e, x| {
                if (g & 0xFFFFFF == 0) black += 1;
                if ((g ^ e) & 0xFFFFFF != 0) {
                    bad += 1;
                    if (first == null) first = .{ .x = @intCast(x), .y = @intCast(y), .got = g, .want = e };
                }
            }
        }
        if (bad == 0) return .equal;
        if (self.in_step % 40 == 1 or self.in_step == ticks_per_step - 1) {
            const f = first.?;
            std.debug.print("desktop-verify: capture differs in {d} of {d} pixels (black {d}); first at ({d},{d}) got {x:0>8} want {x:0>8}; flags {d}\n", .{ bad, sw * sh, black, f.x, f.y, f.got, f.want, self.flags });
        }
        // A capture that is all black says the flags read nothing: fall back to the plain ones.
        if (black == sw * sh and self.flags != 0) self.flags = 0;
        return .different;
    }
};

/// The Linux platform: an Xvfb of the test's own, XTEST, `GetImage`.
const X11 = struct {
    const wgz = @import("wgz");
    const linux = std.os.linux;
    /// wgz's X11 wire client, reached through its public field types (`ChildWindow.conn` is a `*Conn`).
    const Conn = std.meta.Child(@FieldType(wgz.linux.ChildWindow, "conn"));

    extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

    const no_auth = "/nonexistent/Xauthority";
    /// Where a distribution puts Vulkan ICD manifests; lavapipe's is `lvp_icd.json` on Debian and `lvp_icd.x86_64.json` on
    /// Fedora and Arch, so it is found by `lvp_icd*.json`, not by one name.
    const icd_dirs = [_][]const u8{ "/usr/share/vulkan/icd.d", "/etc/vulkan/icd.d" };
    var icd_buf: [std.fs.max_path_bytes]u8 = undefined;

    fn isLavapipeManifest(name: []const u8) bool {
        return std.mem.startsWith(u8, name, "lvp_icd") and std.mem.endsWith(u8, name, ".json");
    }

    /// The first `lvp_icd*.json` in `dirs` (in order), as a path in `out`; null when none is there.
    fn findLavapipe(io: std.Io, dirs: []const []const u8, out: []u8) ?[:0]const u8 {
        for (dirs) |dir_path| {
            var dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch continue;
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch null) |entry| {
                if (!isLavapipeManifest(entry.name)) continue;
                return std.fmt.bufPrintSentinel(out, "{s}/{s}", .{ dir_path, entry.name }, 0) catch continue;
            }
        }
        return null;
    }

    var server: std.process.Child = undefined;
    var serving = false;
    var poke: Conn = undefined;
    var connected = false;
    var xtest: u8 = 0;
    var saved_display: ?[:0]u8 = null;
    var saved_xauth: ?[:0]u8 = null;
    /// `DISPLAY` and `XAUTHORITY` were pointed at the server, so `end` puts them back (to empty when they were unset).
    var env_set = false;

    fn save(name: [*:0]const u8) ?[:0]u8 {
        const v = std.c.getenv(name) orelse return null;
        return std.testing.allocator.dupeSentinel(u8, std.mem.span(v), 0) catch null;
    }

    /// Puts `name` back: its saved value, or empty (as good as unset to wgz; never `unsetenv`, see wgz's xvfb.zig).
    fn restore(name: [*:0]const u8, saved: ?[:0]u8) void {
        _ = setenv(name, if (saved) |v| v.ptr else "", 1);
        if (saved) |v| std.testing.allocator.free(v);
    }

    /// Starts Xvfb (the one on `PATH`, or `WGZ_XVFB`'s), points `DISPLAY` at it, forces lavapipe when the caller named no
    /// driver, and connects the second client.
    fn begin() !void {
        const io = std.testing.io;
        var exe: []const u8 = "Xvfb";
        if (std.c.getenv("WGZ_XVFB")) |p| if (p[0] != 0) {
            exe = std.mem.span(p);
        };
        // `-terminate`, not `-noreset`: the server exits once its last client has gone. `poke` is connected from here until
        // `end`, so that is `end`, or this process dying by any path that skips it (a panic, a kill by the build runner): the
        // kernel closes its sockets and no Xvfb outlives the test.
        const argv = [_][]const u8{ exe, "-displayfd", "1", "-screen", "0", "1024x768x24", "-terminate", "-nolisten", "unix" };
        server = std.process.spawn(io, .{ .argv = &argv, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore }) catch |e| {
            std.debug.print("desktop-verify (X11) needs Xvfb (on PATH, or named by WGZ_XVFB), which could not be started: {s}\n", .{@errorName(e)});
            return error.XvfbUnavailable;
        };
        serving = true;
        errdefer end();
        var line: [16]u8 = undefined;
        var len: usize = 0;
        const fd = server.stdout.?.handle;
        while (std.mem.indexOfScalar(u8, line[0..len], '\n') == null) {
            var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN }};
            const ready = linux.poll(&pfd, 1, 20_000);
            if (linux.errno(ready) != .SUCCESS or ready == 0) return error.XvfbNoDisplay;
            const got = linux.read(fd, line[len..].ptr, line.len - len);
            if (linux.errno(got) != .SUCCESS or got == 0 or len + got == line.len) return error.XvfbNoDisplay;
            len += got;
        }
        const number = try std.fmt.parseInt(u16, line[0..std.mem.indexOfScalar(u8, line[0..len], '\n').?], 10);
        var name: [24]u8 = undefined;
        const display = try std.fmt.bufPrintSentinel(&name, ":{d}", .{number}, 0);

        saved_display = save("DISPLAY");
        saved_xauth = save("XAUTHORITY");
        env_set = true;
        _ = setenv("DISPLAY", display.ptr, 1);
        _ = setenv("XAUTHORITY", no_auth, 1); // the server takes any client; a cookie file of the desktop's would be the wrong one
        // No GPU in a headless run: lavapipe presents to any X server. A caller's own choice is left alone.
        if (std.c.getenv("VK_ICD_FILENAMES") == null and std.c.getenv("VK_DRIVER_FILES") == null) {
            if (findLavapipe(io, &icd_dirs, &icd_buf)) |icd| {
                _ = setenv("VK_ICD_FILENAMES", icd.ptr, 1);
                _ = setenv("VK_DRIVER_FILES", icd.ptr, 1);
            }
        }
        poke = try Conn.connect(std.testing.allocator, .{ .display = display, .authority_file = no_auth });
        connected = true;
        xtest = (try poke.queryExtension("XTEST") orelse {
            std.debug.print("desktop-verify (X11): the Xvfb started has no XTEST extension\n", .{});
            return error.XvfbNoXtest;
        }).major_opcode;
    }

    fn end() void {
        const io = std.testing.io;
        if (connected) poke.deinit();
        connected = false;
        if (env_set) {
            restore("DISPLAY", saved_display);
            restore("XAUTHORITY", saved_xauth);
            saved_display = null;
            saved_xauth = null;
            env_set = false;
        }
        if (serving) {
            if (server.id) |pid| {
                _ = linux.kill(pid, .TERM);
                server.stdout.?.close(io);
                server.stdout = null;
                _ = server.wait(io) catch {};
            }
        }
        serving = false;
    }

    /// Once, as the window settles: Xvfb has no window manager, so the keyboard focus is set by hand, on the child.
    fn prepare(d: *Driver) void {
        poke.setInputFocus(@intCast(d.win.?.child_window), 2) catch return d.fail("SetInputFocus failed", .{});
        poke.sync() catch d.fail("SetInputFocus was refused", .{});
    }

    /// `XTestFakeInput`; the error set is the one `Conn.request` switches on.
    fn fakeInput(w: *std.Io.Writer, opcode: u8, ty: u8, detail: u8, root: u32, x: i16, y: i16) error{ WriteFailed, RequestTooLong }!void {
        try w.writeAll(&.{ opcode, 2, 9, 0, ty, detail, 0, 0 });
        try w.writeInt(u32, 0, .little); // now
        try w.writeInt(u32, root, .little);
        try w.splatByteAll(0, 8);
        try w.writeInt(i16, x, .little);
        try w.writeInt(i16, y, .little);
        try w.splatByteAll(0, 8);
    }

    /// A core event type (2 key press, 3 release, 4 button press, 5 release, 6 motion), its detail, the position for motion;
    /// returns once the server has handled it.
    fn fake(d: *Driver, ty: u8, detail: u8, x: i16, y: i16) void {
        _ = poke.request(fakeInput, .{ xtest, ty, detail, poke.setup.root, x, y }) catch return d.fail("XTEST request failed", .{});
        poke.sync() catch d.fail("XTEST FakeInput was refused", .{});
    }

    fn key(d: *Driver, k: Key, down: bool) void {
        const code = switch (k) {
            .arrow_left => wgz.input.evdevFromKey(.arrow_left),
            .a => wgz.input.evdevFromKey(.a),
            .space => wgz.input.evdevFromKey(.space),
        };
        keycode(d, @intCast(code.? + 8), down);
    }

    fn keycode(d: *Driver, code: u8, down: bool) void {
        fake(d, if (down) 2 else 3, code, 0, 0);
    }

    /// A character, typed as a real key press on the server's keymap.
    fn char(d: *Driver, c: u8) void {
        const code = switch (c) {
            'b' => wgz.input.evdevFromKey(.b),
            'c' => wgz.input.evdevFromKey(.c),
            else => unreachable,
        };
        keycode(d, @intCast(code.? + 8), true);
        keycode(d, @intCast(code.? + 8), false);
    }

    /// The pointer at (`x`, `y`) of the child window: the host's origin on the root (no window manager, so none is added) plus it.
    fn mouse(d: *Driver, what: Mouse, x: i32, y: i32) void {
        switch (what) {
            .move => {
                const g = poke.geometry(@intCast(d.win.?.host_window)) catch return d.fail("GetGeometry of the host failed", .{});
                fake(d, 6, 0, @intCast(@as(i32, g.x) + x), @intCast(@as(i32, g.y) + y));
            },
            .down => fake(d, 4, 1, 0, 0),
            .up => fake(d, 5, 1, 0, 0),
        }
    }

    /// What a window manager's close button sends: `WM_PROTOCOLS` with `WM_DELETE_WINDOW`, to the host window.
    fn requestClose(d: *Driver, w: shell.Window) void {
        var atoms: [2]u32 = undefined;
        poke.internAtoms(&.{ "WM_PROTOCOLS", "WM_DELETE_WINDOW" }, &atoms) catch return d.fail("InternAtom failed", .{});
        var ev: [32]u8 = @splat(0);
        ev[0] = 33; // ClientMessage
        ev[1] = 32; // format
        std.mem.writeInt(u32, ev[4..8], @intCast(w.host_window), .little);
        std.mem.writeInt(u32, ev[8..12], atoms[0], .little);
        std.mem.writeInt(u32, ev[12..16], atoms[1], .little);
        poke.sendEvent(@intCast(w.host_window), false, 0, &ev) catch return d.fail("SendEvent failed", .{});
        poke.flush() catch return d.fail("flush failed", .{});
        poke.sync() catch d.fail("SendEvent was refused", .{});
    }

    /// Reads the child window with `GetImage` and compares it with `pixels()`: exact words (the screen stores blue first, so a
    /// pixel's four bytes are the session's word with a zero top byte).
    fn compare(d: *Driver, w: shell.Window) Compare {
        const app = w.app;
        const sw: u16 = app.w;
        const sh: u16 = app.h;
        const child: u32 = @intCast(w.child_window);
        const g = poke.geometry(child) catch return .no_capture;
        if (g.width != sw or g.height != sh) return .different; // a resize in flight
        const px = poke.getImage(child, 0, 0, sw, sh) catch return .no_capture;
        defer poke.alloc.free(px);
        if (px.len != @as(usize, sw) * sh * 4) return .no_capture;
        const want = app.session.pixels();
        var bad: u32 = 0;
        var black: u32 = 0;
        var first: ?struct { i: usize, got: u32 } = null;
        for (0..@as(usize, sw) * sh) |i| {
            const got = std.mem.readInt(u32, px[i * 4 ..][0..4], .little);
            if (got & 0xFFFFFF == 0) black += 1;
            if ((got ^ want[i]) & 0xFFFFFF != 0) {
                bad += 1;
                if (first == null) first = .{ .i = i, .got = got };
            }
        }
        if (bad == 0) return .equal;
        if (d.in_step % 40 == 1 or d.in_step == ticks_per_step - 1) {
            const f = first.?;
            std.debug.print("desktop-verify: capture differs in {d} of {d} pixels (black {d}); first at ({d},{d}) got {x:0>8} want {x:0>8}\n", .{ bad, @as(u32, sw) * sh, black, f.i % sw, f.i / sw, f.got, want[f.i] });
        }
        return .different;
    }
};

var driver: Driver = .{};

fn onSessionTick(_: ?*anyopaque, _: prism.Tick) void {
    note();
    driver.tick();
}

fn onOpen(_: ?*anyopaque, w: shell.Window) void {
    note();
    driver.win = w;
}

test "the wgz shell: a window that cannot be made is an error, not a crash" {
    // A title that is not UTF-8 (a C caller's bytes) fails on the window thread before any window exists; the session
    // must neither wait forever nor wake a host that was never made.
    var btn = prism.Button.init("x", &.{});
    try std.testing.expectError(error.InvalidUtf8, shell.run(std.testing.allocator, &btn.control, .{}, .{ .title = "\xff" }));
}

test "the wgz shell: input, present by damage, capture equals pixels(), close, one thread" {
    main_tid = std.Thread.getCurrentId();
    driver = .{};
    driver.setup();
    try Plat.begin();
    defer Plat.end();
    try shell.run(std.testing.allocator, &driver.stack.control, .{ .session = .{ .ring = &driver.ring, .on_tick = onSessionTick } }, .{
        .title = "prism desktop-verify",
        .width = 360,
        .height = 240,
        .on_open = onOpen,
    });
    if (driver.failure) |f| {
        std.debug.print("desktop-verify FAILED at step {s}: {s}\n", .{ @tagName(driver.step), f });
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(Step.close, driver.step);
    try std.testing.expect(callbacks > 10);
    if (foreign_callbacks != 0) std.debug.print("desktop-verify FAILED: {d} of {d} callbacks ran on a thread other than the one that called run\n", .{ foreign_callbacks, callbacks });
    try std.testing.expectEqual(@as(u32, 0), foreign_callbacks);
    std.debug.print("desktop-verify: PASS ({d} callbacks, all on the calling thread)\n", .{callbacks});
}

test "the wgz shell (Linux): lavapipe's ICD is found by lvp_icd*.json, whatever the distribution calls it" {
    if (comptime is_windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "lvp_icd.x86_64.json", .data = "{}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "other_icd.json", .data = "{}" });
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    var out: [std.fs.max_path_bytes]u8 = undefined;
    const missing = "/nonexistent/icd.d";
    const found = X11.findLavapipe(io, &.{ missing, dir_path }, &out) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.endsWith(u8, found, "/lvp_icd.x86_64.json"));
    try std.testing.expect(X11.findLavapipe(io, &.{missing}, &out) == null);
}

test "the wgz shell (Linux): no DISPLAY, or a display with no server, is NoWindowSystem" {
    if (comptime is_windows) return error.SkipZigTest;
    const saved = X11.save("DISPLAY");
    defer X11.restore("DISPLAY", saved);
    var btn = prism.Button.init("x", &.{});
    _ = X11.setenv("DISPLAY", "", 1); // empty is as good as unset to wgz
    try std.testing.expectError(error.NoWindowSystem, shell.run(std.testing.allocator, &btn.control, .{}, .{}));
    _ = X11.setenv("DISPLAY", ":9999", 1); // no server listens there
    try std.testing.expectError(error.NoWindowSystem, shell.run(std.testing.allocator, &btn.control, .{}, .{}));
}

test "the wgz shell (Linux): a window with no Vulkan driver behind it is GraphicsUnavailable, not a crash" {
    if (comptime is_windows) return error.SkipZigTest;
    try X11.begin();
    defer X11.end();
    const saved_icd = X11.save("VK_ICD_FILENAMES");
    const saved_drv = X11.save("VK_DRIVER_FILES");
    defer X11.restore("VK_ICD_FILENAMES", saved_icd);
    defer X11.restore("VK_DRIVER_FILES", saved_drv);
    _ = X11.setenv("VK_ICD_FILENAMES", "/nonexistent/icd.json", 1);
    _ = X11.setenv("VK_DRIVER_FILES", "/nonexistent/icd.json", 1);
    var btn = prism.Button.init("x", &.{});
    try std.testing.expectError(error.GraphicsUnavailable, shell.run(std.testing.allocator, &btn.control, .{}, .{}));
}
