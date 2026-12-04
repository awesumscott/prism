//! `zig build desktop-verify -Ddesktop=wgz`: the desktop host's shell on a real Windows desktop ("desktop-host.md"
//! "What each tier can prove", the shell bullet). A Windows test exe, cross-built and run from WSL through interop,
//! that opens the wgz shell's window over a small tree and drives it the way an interop-launched process can:
//! Win32 messages posted to the window (never `SendInput`, never a screen read: a process started through interop
//! gets no foreground), and the window read back with `PrintWindow`.
//!
//! The drive runs on the session thread, from the session's own tick, one step a tick:
//! - the first frame is uploaded whole, and the capture of the window equals `pixels()`;
//! - a posted key reaches a control's `on_key_edge`; posted characters enter a focused `TextInput` once (the same
//!   key's `down` is not translated); a posted Space reaches a Button as the translated key; a posted click
//!   reaches it as a pointer;
//! - after the typing and a focus move, the last upload is the session's damage rect and under half the surface, and
//!   the capture still equals `pixels()` (the uploads before it are counted, not measured);
//! - a posted `WM_CLOSE` ends `run`;
//! - every prism callback ran on the thread that called `run`;
//! - a window the window thread cannot make (a title that is not UTF-8) is `run`'s error, not a crash.

const std = @import("std");
const prism = @import("prism");
const core = @import("prism_desktop");
const shell = @import("desktop_shell");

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
    flags: u32 = PW_RENDERFULLCONTENT,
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

    fn post(self: *Driver, msg: u32, wparam: usize, lparam: isize) void {
        if (PostMessageW(self.win.?.child_hwnd, msg, wparam, lparam) == 0) self.fail("PostMessageW {x} failed", .{msg});
    }

    fn key(self: *Driver, vk: usize, scan: u32, extended: bool, down: bool) void {
        var l: u32 = 1 | (scan << 16) | (if (extended) @as(u32, 1) << 24 else 0);
        if (!down) l |= (@as(u32, 1) << 30) | (@as(u32, 1) << 31);
        self.post(if (down) WM_KEYDOWN else WM_KEYUP, vk, @as(i32, @bitCast(l)));
    }

    fn point(x: i32, y: i32) isize {
        return @as(isize, @as(u16, @truncate(@as(u32, @bitCast(x))))) | (@as(isize, @as(u16, @truncate(@as(u32, @bitCast(y))))) << 16);
    }

    /// One step, from the session's tick. `app` frames run after this returns, in the same tick.
    fn tick(self: *Driver) void {
        const w = self.win orelse return;
        if (self.failure != null or self.step == .done) return;
        self.in_step += 1;
        const app = w.app;
        switch (self.step) {
            .settle => {
                if (self.timedOut("the first frames to settle")) return;
                if (!self.quietNow(w)) return;
                if (w.stats.last_upload.w == 0) return;
                const whole = core.PixelRect{ .w = app.w, .h = app.h };
                if (!std.meta.eql(w.stats.last_upload, whole)) return self.fail("the last upload before settling was {any}, not the whole surface {any}", .{ w.stats.last_upload, whole });
                self.advance(.capture_first);
            },
            .capture_first => {
                if (self.compare(w) == .equal) {
                    _ = self.ring.focus(&self.img.control);
                    self.advance(.keys);
                } else if (self.timedOut("the window capture to equal pixels()")) return;
            },
            .keys => {
                if (self.once()) {
                    self.key(0x25, 0x4B, true, true); // VK_LEFT, extended
                    self.key(0x25, 0x4B, true, false);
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
                    self.key(0x41, 0x1E, false, true); // A: the pump's TranslateMessage makes its WM_CHAR, the one "a"; the key itself is not translated
                    self.key(0x41, 0x1E, false, false);
                }
                if (self.in_step < 6) return;
                // The characters follow once the "a" is in, so the order is the posted one.
                if (self.ti.slice().len == 1 and !self.sent2) {
                    self.sent2 = true;
                    self.post(WM_CHAR, 'b', 0x300001);
                    self.post(WM_CHAR, 'c', 0x2E0001);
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
                if (self.compare(w) != .equal) {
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
                    self.key(0x20, 0x39, false, true); // Space on a focused Button: the translated key
                    self.key(0x20, 0x39, false, false);
                }
                if (invokes == 1) self.advance(.click) else if (self.timedOut("the posted Space to invoke the Button")) return;
            },
            .click => {
                if (self.once()) {
                    const c = self.center(&self.btn.control);
                    self.post(WM_MOUSEMOVE, 0, point(c.x, c.y));
                    self.post(WM_LBUTTONDOWN, 1, point(c.x, c.y));
                    self.post(WM_LBUTTONUP, 0, point(c.x, c.y));
                }
                if (invokes == 2) self.advance(.close) else if (self.timedOut("the posted click to invoke the Button")) return;
            },
            .close => {
                if (self.once()) {
                    if (PostMessageW(w.host_hwnd, WM_CLOSE, 0, 0) == 0) return self.fail("PostMessageW WM_CLOSE failed", .{});
                }
                // `run` returns by itself; the timeout is the failure and ends it by hand.
                if (self.timedOut("WM_CLOSE to end the run")) return;
            },
            .done => {},
        }
    }

    fn checkDamageTimeout(self: *Driver) void {
        _ = self.timedOut("the uploads to settle after the change");
    }

    const Compare = enum { equal, different, no_capture };

    /// Reads the window with `PrintWindow` and compares its client area with `pixels()`: exact words.
    fn compare(self: *Driver, w: shell.Window) Compare {
        const app = w.app;
        const sw: u32 = app.w;
        const sh: u32 = app.h;
        var client: RECT = undefined;
        _ = GetClientRect(w.child_hwnd, &client);
        if (client.right != sw or client.bottom != sh) return .different; // a resize in flight
        var wr: RECT = undefined;
        if (GetWindowRect(w.host_hwnd, &wr) == 0) return .no_capture;
        var origin: POINT = .{ .x = 0, .y = 0 };
        _ = ClientToScreen(w.child_hwnd, &origin);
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
        if (PrintWindow(w.host_hwnd, dc, self.flags) == 0) return .no_capture;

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
