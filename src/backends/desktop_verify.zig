//! `desktop-verify`: the desktop host's shell on a real window ("desktop-host.md" "What each tier can prove", the shell
//! bullet). One driver, two platforms, chosen at comptime.
//!
//! Windows (`zig build desktop-verify -Ddesktop=wgz`): a test exe, cross-built and run from WSL through interop, that opens
//! the wgz shell's window over a small tree and drives it the way an interop-launched process can: Win32 messages posted to
//! the window (never `SendInput`, never a screen read: a process started through interop gets no foreground), and the window
//! read back with `PrintWindow`.
//!
//! Linux (`zig build desktop-verify-x11 -Ddesktop=wgz`): a native test exe that starts an Xvfb of its own (a free display number it
//! picks, unix socket not listened on), points `DISPLAY` at it and the Vulkan loader at lavapipe (so no GPU or desktop is needed), and drives the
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
//! - IME (the Windows and Linux drivers each use wgz's fake IME, the Linux one in both its fcitx5 and ibus flavours, one run each: `wgz.win32.testing.FakeIme`, `wgz.linux.testing.ime`): a composition
//!   reaches the focused TextInput as its preedit with the text untouched and the capture equal to `pixels()`; a commit replaces
//!   it; a composition left by a focus move is committed into its field and the IME is told to discard it, and the new field
//!   gets none of it;
//! - a close request (`WM_CLOSE`, or `WM_DELETE_WINDOW`) ends `run`;
//! - every prism callback ran on the thread that called `run`;
//! - a window the window thread cannot make (a title that is not UTF-8) is `run`'s error, not a crash;
//! - Linux: no `DISPLAY`, or a display with no server behind it, is `error.NoWindowSystem`.

const std = @import("std");
const w32 = @import("win32_consts.zig");
const prism = @import("prism");
const core = @import("prism_desktop");
const shell = @import("desktop_shell");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;
/// What the driver needs of a platform: `begin`/`end` (a server, a connection), `prepare` (once, as the window settles), `key`,
/// `char`, `mouse`, `requestClose` and `compare` (the capture against `pixels()`).
const Plat = if (is_windows) Win else X11;
const Key = enum { arrow_left, arrow_right, a, space };
const Mouse = enum { move, down, up };
const Compare = enum { equal, different, no_capture };

/// Down/up pairs the stress step posts to the held-key line, and as many Slider arrows after them.
const stress_n = 50;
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

const img_w = 120;
const img_h = 90;
var img_px: [img_w * img_h]u32 = @splat(0);

/// Two buffers, flipped per update (a `Signal` slice must not be rewritten in place: `set` would compare it with itself).
var held_buf: [2][64]u8 = undefined;
var held_bi: u1 = 0;
var held_sig = prism.Signal([]const u8).init("");

/// The status line the stress step watches, as the web demo's is: a count of held keys in a bound TextBlock.
fn showHeld() void {
    held_bi ^= 1;
    held_sig.set(std.mem.print(&held_buf[held_bi], "keys held: {d}  downs: {d}  slider: {d}", .{ edge_downs -% edge_ups, edge_downs, slider_val }) catch "keys held");
}

var slider_val: u32 = 0;

fn onSlide(_: *prism.Control, v: f32, _: ?*anyopaque) void {
    note();
    slider_val = @intFromFloat(@round(v));
    showHeld();
}

fn onEdge(_: *prism.Control, edge: prism.KeyEdge) bool {
    note();
    if (edge.key != .arrow_left) return false;
    switch (edge.action) {
        .down => edge_downs += 1,
        .up => edge_ups += 1,
        .repeat => return true,
    }
    showHeld();
    return true;
}

fn onInvoke(_: *prism.Control, _: ?*anyopaque) void {
    note();
    invokes += 1;
}

const invoke_actions = [_]prism.Action{.{ .verb = .invoke, .handler = onInvoke }};

// ── the driver ─────────────────────────────────────────────────────────────────────────────────────

const Step = enum { settle, capture_first, keys, text, damage, preedit, preedit_cancel, translated_key, click, stress, close, done };

const Driver = struct {
    ti: prism.TextInput = prism.TextInput.init(),
    /// The second field of the IME's cancel step: the composition in `ti` is left behind for it.
    ti2: prism.TextInput = prism.TextInput.init(),
    btn: prism.Button = prism.Button.init("go", &invoke_actions),
    img: prism.Image = prism.Image.init("pic"),
    /// The area the stress comparison leaves out: the Image, once it animates (the step's second half).
    skip: core.PixelRect = .{},
    status: prism.TextBlock = prism.TextBlock.init(""),
    slider: prism.Slider = prism.Slider.init(.{ .min = 0, .max = 100, .step = 5, .value = 0, .name = "level" }) catch unreachable,
    items: [5]*prism.Control = undefined,
    ring: prism.FocusRing = undefined,
    kids: [6]*prism.Control = undefined,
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
    s_iter: u32 = 0,
    s_focused_at: u32 = 0,
    s_phase: enum { change, release, settle, snapshot, full, check } = .change,
    s_stale: u32 = 0,
    s_snap: []u32 = &.{},
    s_wait: u32 = 0,
    s_gap: u32 = 0,
    s_quiet: u32 = 0,
    s_last: u64 = 0,
    s_tries: u32 = 0,
    s_transient: u32 = 0,
    s_persistent: u32 = 0,
    s_worst: u32 = 0,
    log_buf: [256]u8 = undefined,
    /// The IME steps: the field's text before the composition, the resets (cancels) the IME had before the focus move, and the tick the
    /// cancel was seen.
    ime_before: [32]u8 = undefined,
    ime_before_len: usize = 0,
    ime_cancels: u32 = 0,
    ime_seen_at: u32 = 0,

    fn setup(self: *Driver) !void {
        self.items = .{ &self.ti.control, &self.ti2.control, &self.btn.control, &self.img.control, &self.slider.control };
        self.ring = prism.FocusRing.init(&self.items);
        self.kids = .{ &self.ti.control, &self.ti2.control, &self.btn.control, &self.img.control, &self.status.control, &self.slider.control };
        held_sig = prism.Signal([]const u8).init("");
        try self.status.bindText(&held_sig);
        self.slider.on_change = onSlide;
        showHeld();
        self.stack = prism.StackPanel.init(&self.kids);
        self.img.bindPixels(img_w, img_h, &img_px);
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
        const scale = sess.surfaceScale();
        return .{ .x = (@as(i32, r.x) + r.w / 2) * @as(i32, @intCast(scale.w)), .y = (@as(i32, r.y) + r.h / 2) * @as(i32, @intCast(scale.h)) };
    }

    /// One step, from the session's tick. `app` frames run after this returns, in the same tick.
    fn tick(self: *Driver) void {
        const w = self.win orelse return;
        if (self.failure != null or self.step == .done) return;
        self.in_step += 1;
        const app = w.app;
        if (self.step == .stress and self.s_iter >= stress_n) { // the Slider half: the Image repaints every tick, as the web demo's plasma does
            for (&img_px, 0..) |*px, i| px.* = @as(u32, @truncate(i)) *% 0x010203 +% self.in_step *% 0x070707;
            self.img.control.invalidate(.visual);
            const sess = app.session;
            self.skip = sess.surfaceRect(self.img.control.rect);
        }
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
                self.advance(.preedit);
            },
            .preedit => self.preeditTick(w),
            .preedit_cancel => self.cancelTick(),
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
                if (invokes == 2) self.advance(.stress) else if (self.timedOut("the posted click to invoke the Button")) return;
            },
            .stress => self.stressTick(w),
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

    /// The IME's text: "にほ" being composed, then "日本" committed over it.
    const ime_composing = "\xE3\x81\xAB\xE3\x81\xBB";
    const ime_committed = "\xE6\x97\xA5\xE6\x9C\xAC";

    /// A composition reaches the TextInput as its preedit, the text unchanged and the window showing what the session painted;
    /// a commit replaces it.
    fn preeditTick(self: *Driver, w: shell.Window) void {
        if (self.in_step == 1) {
            _ = self.ring.focus(&self.ti.control);
            self.ime_before_len = self.ti.slice().len;
            @memcpy(self.ime_before[0..self.ime_before_len], self.ti.slice());
            return;
        }
        const before = self.ime_before[0..self.ime_before_len];
        if (!self.sent2) {
            if (!Plat.imeReady(self)) {
                _ = self.timedOut("the IME to attach to the TextInput");
                return;
            }
            if (self.once()) Plat.compose(self, ime_composing, ime_composing.len);
            if (!std.mem.eql(u8, self.ti.preedit.slice(), ime_composing)) {
                _ = self.timedOut("the fake IME's preedit to reach the TextInput");
                return;
            }
            if (!std.mem.eql(u8, self.ti.slice(), before)) return self.fail("a composition changed the TextInput's text to \"{s}\"", .{self.ti.slice()});
            if (Plat.compare(self, w) != .equal) {
                _ = self.timedOut("the capture of the composition to equal pixels()");
                return;
            }
            self.sent2 = true;
            Plat.commit(self, ime_committed);
        }
        const text = self.ti.slice();
        if (text.len == before.len + ime_committed.len and std.mem.endsWith(u8, text, ime_committed) and !self.ti.preedit.active()) {
            self.advance(.preedit_cancel);
        } else _ = self.timedOut("the commit to replace the preedit");
    }

    /// A composition in the TextInput, then a click on the second field: the composition is committed into the first (the focus
    /// moved under it), the IME is told to discard what it still holds, and the second field gets nothing.
    fn cancelTick(self: *Driver) void {
        if (self.in_step == 1) {
            _ = self.ring.focus(&self.ti.control);
            self.ime_cancels = Plat.cancels(self);
            self.ime_before_len = self.ti.slice().len;
            @memcpy(self.ime_before[0..self.ime_before_len], self.ti.slice());
            return;
        }
        if (!self.sent2) {
            if (!Plat.imeReady(self)) {
                _ = self.timedOut("the IME to attach to the TextInput");
                return;
            }
            if (self.once()) Plat.compose(self, ime_composing, ime_composing.len);
            if (!self.ti.preedit.active()) {
                _ = self.timedOut("the fake IME's preedit to reach the TextInput");
                return;
            }
            self.sent2 = true;
            const c = self.center(&self.ti2.control);
            Plat.mouse(self, .move, c.x, c.y);
            Plat.mouse(self, .down, c.x, c.y);
            Plat.mouse(self, .up, c.x, c.y);
            return;
        }
        if (self.ring.focused() != &self.ti2.control or Plat.cancels(self) == self.ime_cancels) {
            _ = self.timedOut("the focus move to cancel the IME's composition");
            return;
        }
        // The IME was told. Whatever it still sent is in by now: let a few ticks pass, then look at both fields.
        if (self.ime_seen_at == 0) self.ime_seen_at = self.in_step;
        if (self.in_step < self.ime_seen_at + 20) return;
        const before = self.ime_before[0..self.ime_before_len];
        if (!std.mem.startsWith(u8, self.ti.slice(), before) or !std.mem.eql(u8, self.ti.slice()[before.len..], ime_composing))
            return self.fail("the composition left by a focus move should be committed into its field; it holds \"{s}\" after \"{s}\"", .{ self.ti.slice(), before });
        if (self.ti.preedit.active() or self.ti2.preedit.active()) return self.fail("a preedit is still showing after the cancel", .{});
        if (self.ti2.slice().len != 0) return self.fail("the new field got \"{s}\" from the cancelled composition", .{self.ti2.slice()});
        if (!Plat.cancelsOk(Plat.cancels(self) - self.ime_cancels)) return self.fail("the IME was cancelled {d} times by one focus move", .{Plat.cancels(self) - self.ime_cancels});
        _ = self.ring.focus(&self.btn.control);
        self.advance(.translated_key);
    }

    /// Many small changes to the status line, each followed by a wait for the uploads to stop and a comparison of the capture
    /// with `pixels()`. First a held key (the arrow edge on the Image, `stress_n` down/up pairs with 0 to 3 ticks between
    /// them), then the Slider (posted arrows). A capture that differs is re-read for a few ticks: one that comes right is
    /// transient (a late present), one that does not is persistent (a region never uploaded).
    fn stressTick(self: *Driver, w: shell.Window) void {
        if (self.s_iter >= stress_n * 2) {
            std.debug.print("desktop-verify: stress {d} changes: {d} stale against a whole repaint, {d} captures differed from pixels() ({d} of them for good); worst {d} px\n", .{ self.s_iter, self.s_stale, self.s_transient + self.s_persistent, self.s_persistent, self.s_worst });
            if (self.s_stale != 0 or self.s_persistent != 0 or self.s_transient != 0) return self.fail("stress: {d} stale against a whole repaint, {d} captures differed from pixels() ({d} persistent)", .{ self.s_stale, self.s_transient + self.s_persistent, self.s_persistent });
            return self.advance(.close);
        }
        const on_slider = self.s_iter >= stress_n;
        switch (self.s_phase) {
            .change => {
                if (self.s_iter == self.s_focused_at) {
                    self.s_focused_at = if (self.s_iter == 0) stress_n else std.math.maxInt(u32);
                    _ = self.ring.focus(if (on_slider) &self.slider.control else &self.img.control);
                    self.s_wait = 6; // the focus ring's own repaint settles first
                }
                if (self.s_wait > 0) {
                    self.s_wait -= 1;
                    return;
                }
                const n = self.s_iter % stress_n;
                self.s_gap = n % 4;
                if (on_slider) {
                    Plat.key(self, if (n % 2 == 0) .arrow_right else .arrow_left, true);
                    Plat.key(self, if (n % 2 == 0) .arrow_right else .arrow_left, false);
                } else {
                    Plat.key(self, .arrow_left, true);
                }
                self.s_phase = if (on_slider) .settle else .release;
                self.s_wait = self.s_gap;
                self.s_quiet = 0;
            },
            .release => {
                if (self.s_wait > 0) {
                    self.s_wait -= 1;
                    return;
                }
                Plat.key(self, .arrow_left, false);
                self.s_phase = .settle;
                self.s_quiet = 0;
                self.s_wait = 0;
            },
            .settle => {
                // Uploads stopped for a few ticks, and the session has seen every posted message (the count it shows is final).
                // The Image uploads every tick, so quiet is ticks since the change, not uploads stopping.
                self.s_quiet += 1;
                if (self.s_quiet < 8) return;
                self.s_phase = .snapshot;
                self.s_tries = 0;
            },
            .snapshot => {
                // What the session shows is what a whole repaint of the tree would show: a control that changed without being
                // invalidated (a bound text whose signal saw "no change") keeps its old pixels, and the capture equals them.
                const px = w.app.session.pixels();
                if (self.s_snap.len != px.len) {
                    if (self.s_snap.len > 0) std.testing.allocator.free(self.s_snap);
                    self.s_snap = std.testing.allocator.alloc(u32, px.len) catch return self.fail("out of memory", .{});
                }
                @memcpy(self.s_snap, px);
                w.app.session.repaintAll();
                self.s_phase = .full;
            },
            .full => {
                const now = w.app.session.pixels();
                var bad: u32 = 0;
                var first: usize = 0;
                for (self.s_snap, now, 0..) |a, b, i| {
                    if (self.skip.contains(@intCast(i % w.app.w), @intCast(i / w.app.w))) continue;
                    if (a != b) {
                        if (bad == 0) first = i;
                        bad += 1;
                    }
                }
                if (bad != 0) {
                    self.s_stale += 1;
                    self.s_worst = @max(self.s_worst, bad);
                    std.debug.print("desktop-verify: stress iter {d}: the session's pixels differ from a whole repaint in {d} px, first ({d},{d}); status \"{s}\"\n", .{ self.s_iter, bad, first % w.app.w, first / w.app.w, held_sig.get() });
                }
                self.s_phase = .check;
            },
            .check => {
                const r = Plat.compare(self, w);
                if (r == .equal) {
                    if (self.s_tries > 0) self.s_transient += 1;
                    self.next();
                } else if (r == .different) {
                    self.s_tries += 1;
                    if (self.s_tries >= 12) {
                        self.s_persistent += 1;
                        self.next();
                    }
                } else if (self.timedOut("the stress capture")) return;
            },
        }
    }

    fn next(self: *Driver) void {
        self.s_iter += 1;
        self.in_step = 0;
        self.s_phase = .change;
        self.s_wait = 0;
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
    const RECT = w32.RECT;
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

    const PW_RENDERFULLCONTENT = 2;

    fn hwnd(id: usize) HWND {
        return @ptrFromInt(id);
    }

    const FakeIme = @import("wgz").win32.testing.FakeIme;
    /// wgz's in-process IME. Its `attach` and `detach` are the window thread's (wgz's thread contract), so the shell's
    /// window-thread hooks make them: attached before the shell publishes the window, detached as the thread leaves.
    var fake_ime: FakeIme = .{};
    /// Whether `n` cancels is what one focus move during a composition costs: a `CPS_CANCEL` from `cancelComposition`, and
    /// another when the window thread sees text input go off between the core's null and the new rect (a pump between the two).
    fn cancelsOk(n: u32) bool {
        return n >= 1 and n <= 2;
    }

    fn begin() !void {}
    fn end() void {}
    /// A process started through interop has no foreground, so the child never has the keyboard focus, and wgz cancels a
    /// composition that reaches a window without it: the focus message the window would get is posted to it.
    fn prepare(d: *Driver) void {
        post(d, w32.WM_SETFOCUS, 0, 0);
    }

    const on_window: ?*const fn (?*anyopaque, shell.ChildPtr) void = windowUp;
    const on_window_end: ?*const fn (?*anyopaque, shell.ChildPtr) void = windowEnd;

    fn windowUp(_: ?*anyopaque, child: shell.ChildPtr) void {
        fake_ime.attach(child, .{ .result = .sent });
    }

    fn windowEnd(_: ?*anyopaque, _: shell.ChildPtr) void {
        fake_ime.detach();
    }

    /// Text input is on and the fake holds the window's input context.
    fn imeReady(_: *Driver) bool {
        return fake_ime.attached();
    }

    /// The caret is a byte offset into `text`.
    fn compose(d: *Driver, text: []const u8, cursor: usize) void {
        if (!fake_ime.compose(text, cursor, null)) d.fail("the fake IME is detached: no composition was sent", .{});
    }

    fn commit(d: *Driver, text: []const u8) void {
        if (!fake_ime.commit(text, null)) d.fail("the fake IME is detached: no commit was sent", .{});
    }

    /// How many times the window told the IME to discard its composition.
    fn cancels(_: *Driver) u32 {
        return fake_ime.cancels();
    }

    fn post(self: *Driver, msg: u32, wparam: usize, lparam: isize) void {
        if (PostMessageW(hwnd(self.win.?.child_window), msg, wparam, lparam) == 0) self.fail("PostMessageW {x} failed", .{msg});
    }

    fn keyMsg(self: *Driver, vk: usize, scan: u32, extended: bool, down: bool) void {
        var l: u32 = 1 | (scan << 16) | (if (extended) @as(u32, 1) << 24 else 0);
        if (!down) l |= (@as(u32, 1) << 30) | (@as(u32, 1) << 31);
        post(self, if (down) w32.WM_KEYDOWN else w32.WM_KEYUP, vk, @as(i32, @bitCast(l)));
    }

    fn point(x: i32, y: i32) isize {
        return @as(isize, @as(u16, @truncate(@as(u32, @bitCast(x))))) | (@as(isize, @as(u16, @truncate(@as(u32, @bitCast(y))))) << 16);
    }

    fn key(self: *Driver, k: Key, down: bool) void {
        switch (k) {
            .arrow_left => keyMsg(self, 0x25, 0x4B, true, down), // VK_LEFT, extended
            .arrow_right => keyMsg(self, 0x27, 0x4D, true, down), // VK_RIGHT, extended
            .a => keyMsg(self, 0x41, 0x1E, false, down),
            .space => keyMsg(self, 0x20, 0x39, false, down),
        }
    }

    /// A character, as the pump's `TranslateMessage` makes it for a real key.
    fn char(self: *Driver, c: u8) void {
        switch (c) {
            'b' => post(self, w32.WM_CHAR, 'b', 0x300001),
            'c' => post(self, w32.WM_CHAR, 'c', 0x2E0001),
            else => unreachable,
        }
    }

    fn mouse(self: *Driver, what: Mouse, x: i32, y: i32) void {
        switch (what) {
            .move => post(self, w32.WM_MOUSEMOVE, 0, point(x, y)),
            .down => post(self, w32.WM_LBUTTONDOWN, 1, point(x, y)),
            .up => post(self, w32.WM_LBUTTONUP, 0, point(x, y)),
        }
    }

    fn requestClose(self: *Driver, w: shell.Window) void {
        if (PostMessageW(hwnd(w.host_window), w32.WM_CLOSE, 0, 0) == 0) self.fail("PostMessageW WM_CLOSE failed", .{});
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
                if (self.skip.contains(@intCast(x), @intCast(y))) continue;
                if (g & 0xFFFFFF == 0) black += 1;
                if ((g ^ e) & 0xFFFFFF != 0) {
                    bad += 1;
                    if (first == null) first = .{ .x = @intCast(x), .y = @intCast(y), .got = g, .want = e };
                }
            }
        }
        if (bad == 0) return .equal;
        self.s_worst = @max(self.s_worst, bad);
        if (self.step == .stress) std.debug.print("desktop-verify: stress iter {d} try {d}: {d} px differ, first ({d},{d}); stats {any}; damage {any}\n", .{ self.s_iter, self.s_tries, bad, first.?.x, first.?.y, self.win.?.stats.last_upload, self.win.?.app.session.damage() });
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

    const ime = wgz.linux.testing.ime;
    /// wgz's fake IME daemon, found by the window the way a real one is: through the environment. Which one it plays (fcitx5 or
    /// ibus: the two interfaces a window talks) is `flavor`, which a test sets before `begin`.
    var daemon: ?*ime.Fake = null;
    var flavor: ime.Flavor = .fcitx;
    var ime_env: ime.Env = undefined;
    var ime_env_set = false;
    /// Whether `n` resets is what one focus move during a composition costs the daemon: one from `cancelComposition`, and one
    /// more when the window thread sees text input go off between the core's null and the new rect.
    fn cancelsOk(n: u32) bool {
        return n >= 1 and n <= 2;
    }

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

    /// Test displays start here, well above what a desktop session or WSLg uses.
    const first_display = 90;

    /// The first display number from `start` that has neither `<tmp>/.X<n>-lock` nor `<tmp>/.X11-unix/X<n>`: either one means
    /// an X server of someone else's is (or was) there. Null when none of 200 numbers is free.
    fn displayNumber(io: std.Io, tmp: []const u8, start: u32) ?u32 {
        var n = start;
        while (n < start + 200) : (n += 1) {
            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const lock = std.fmt.bufPrint(&buf, "{s}/.X{d}-lock", .{ tmp, n }) catch return null;
            if (exists(io, lock)) continue;
            const sock = std.fmt.bufPrint(&buf, "{s}/.X11-unix/X{d}", .{ tmp, n }) catch return null;
            if (exists(io, sock)) continue;
            return n;
        }
        return null;
    }

    fn exists(io: std.Io, path: []const u8) bool {
        std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
        return true;
    }

    var server: std.process.Child = undefined;
    var serving = false;
    var poke: Conn = undefined;
    var connected = false;
    var xtest: u8 = 0;
    var saved_display: ?[:0]u8 = null;
    var saved_xauth: ?[:0]u8 = null;
    var saved_vk_icd: ?[:0]u8 = null;
    var saved_vk_driver: ?[:0]u8 = null;
    /// `DISPLAY`, `XAUTHORITY` and the two Vulkan driver variables are `begin`'s to change, so `end` puts them back (to empty when they were unset).
    var env_set = false;

    /// Unset or empty (`restore` leaves an empty value behind, and wgz reads that as unset).
    fn isUnset(name: [*:0]const u8) bool {
        const v = std.c.getenv(name) orelse return true;
        return v[0] == 0;
    }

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
        // The display number is chosen here, high and free of both a lock file and a socket (`displayNumber`): `-displayfd`
        // would take 0 under WSLg, whose X server has `/tmp/.X11-unix/X0` and no lock, and Xvfb's abstract socket is tried
        // before the file one, so the desktop's own clients would land in the test's server.
        // `-terminate`, not `-noreset`: the server exits once its last client has gone. `poke` is connected from here until
        // `end`, so that is `end`, or this process dying by any path that skips it (a panic, a kill by the build runner): the
        // kernel closes its sockets and no Xvfb outlives the test.
        var name: [24]u8 = undefined;
        var display: [:0]const u8 = undefined;
        var attempt: u32 = 0;
        const base: u32 = first_display + @as(u32, @intCast(@mod(linux.getpid(), 100)));
        while (true) : (attempt += 1) {
            if (attempt == 8) return error.XvfbNoDisplay;
            const n = displayNumber(io, "/tmp", base + attempt * 7) orelse return error.XvfbNoDisplay;
            display = try std.fmt.bufPrintSentinel(&name, ":{d}", .{n}, 0);
            const argv = [_][]const u8{ exe, display, "-screen", "0", "1024x768x24", "-terminate", "-nolisten", "unix" };
            server = std.process.spawn(io, .{ .argv = &argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch |e| {
                std.debug.print("desktop-verify (X11) needs Xvfb (on PATH, or named by WGZ_XVFB), which could not be started: {s}\n", .{@errorName(e)});
                return error.XvfbUnavailable;
            };
            serving = true;
            // Ready when a client can connect; a server that exited (the number was taken meanwhile) is a number to skip.
            var waited: u32 = 0;
            const up = while (waited < 400) : (waited += 1) {
                if (Conn.connect(std.testing.allocator, .{ .display = display, .authority_file = no_auth })) |c| {
                    poke = c;
                    break true;
                } else |_| {}
                var status: i32 = 0;
                if (linux.waitpid(server.id.?, &status, linux.W.NOHANG) != 0) {
                    server.id = null;
                    break false;
                }
                std.testing.io.sleep(.fromMilliseconds(50), .awake) catch {};
            } else false;
            if (up) break;
            serving = false;
            if (server.id) |pid| {
                _ = linux.kill(pid, .TERM);
                _ = server.wait(io) catch {};
            }
        }
        connected = true;
        errdefer end();

        saved_display = save("DISPLAY");
        saved_xauth = save("XAUTHORITY");
        saved_vk_icd = save("VK_ICD_FILENAMES");
        saved_vk_driver = save("VK_DRIVER_FILES");
        env_set = true;
        _ = setenv("DISPLAY", display.ptr, 1);
        _ = setenv("XAUTHORITY", no_auth, 1); // the server takes any client; a cookie file of the desktop's would be the wrong one
        // No GPU in a headless run: lavapipe presents to any X server. A caller's own choice is left alone.
        if (isUnset("VK_ICD_FILENAMES") and isUnset("VK_DRIVER_FILES")) {
            if (findLavapipe(io, &icd_dirs, &icd_buf)) |icd| {
                _ = setenv("VK_ICD_FILENAMES", icd.ptr, 1);
                _ = setenv("VK_DRIVER_FILES", icd.ptr, 1);
            }
        }
        xtest = (try poke.queryExtension("XTEST") orelse {
            std.debug.print("desktop-verify (X11): the Xvfb started has no XTEST extension\n", .{});
            return error.XvfbNoXtest;
        }).major_opcode;
        // The IME: neither the session's real daemon nor the user's ibus files, a fake of wgz's in their place. The window reads
        // the environment at the pump after its first `setTextInput(true)` with focus, so this is before the window exists.
        ime_env = try ime.Env.isolate(std.testing.allocator);
        ime_env_set = true;
        daemon = try ime.Fake.start(std.testing.allocator, .{ .flavor = flavor });
        ime_env.use(daemon.?);
    }

    fn end() void {
        const io = std.testing.io;
        if (daemon) |f| f.stop();
        daemon = null;
        if (ime_env_set) ime_env.restore();
        ime_env_set = false;
        if (connected) poke.deinit();
        connected = false;
        if (env_set) {
            restore("DISPLAY", saved_display);
            restore("XAUTHORITY", saved_xauth);
            restore("VK_ICD_FILENAMES", saved_vk_icd);
            restore("VK_DRIVER_FILES", saved_vk_driver);
            saved_display = null;
            saved_xauth = null;
            saved_vk_icd = null;
            saved_vk_driver = null;
            env_set = false;
        }
        if (serving) {
            if (server.id) |pid| {
                _ = linux.kill(pid, .TERM);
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

    const on_window: ?*const fn (?*anyopaque, shell.ChildPtr) void = null;
    const on_window_end: ?*const fn (?*anyopaque, shell.ChildPtr) void = null;

    /// The daemon has the window's input context focused and has its caret rectangle: text input is on.
    fn imeReady(_: *Driver) bool {
        const f = daemon orelse return false;
        return f.count(.focus_in) > f.count(.focus_out) and f.last(.cursor) != null;
    }

    /// The caret is a byte offset into `text`.
    fn compose(d: *Driver, text: []const u8, cursor: usize) void {
        daemon.?.emitPreedit(text, @intCast(cursor)) catch d.fail("the fake IME could not send a preedit", .{});
    }

    fn commit(d: *Driver, text: []const u8) void {
        daemon.?.emitCommit(text) catch d.fail("the fake IME could not send a commit", .{});
    }

    /// How many times the window told the daemon to discard its composition (`Reset`).
    fn cancels(_: *Driver) u32 {
        return @intCast(daemon.?.count(.reset));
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
            .arrow_right => wgz.input.evdevFromKey(.arrow_right),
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
            if (d.skip.contains(@intCast(i % sw), @intCast(i / sw))) continue;
            if (got & 0xFFFFFF == 0) black += 1;
            if ((got ^ want[i]) & 0xFFFFFF != 0) {
                bad += 1;
                if (first == null) first = .{ .i = i, .got = got };
            }
        }
        if (bad == 0) return .equal;
        d.s_worst = @max(d.s_worst, bad);
        if (d.step == .stress) std.debug.print("desktop-verify: stress iter {d} try {d}: {d} px differ, first ({d},{d})\n", .{ d.s_iter, d.s_tries, bad, first.?.i % sw, first.?.i / sw });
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
    if (!is_windows) X11.flavor = .fcitx;
    try verifyShell();
}

test "the wgz shell (Linux): the same drive with the IME speaking ibus's interface" {
    if (is_windows) return error.SkipZigTest;
    X11.flavor = .ibus;
    defer X11.flavor = .fcitx;
    try verifyShell();
}

fn verifyShell() !void {
    main_tid = std.Thread.getCurrentId();
    callbacks = 0;
    foreign_callbacks = 0;
    edge_downs = 0;
    edge_ups = 0;
    invokes = 0;
    slider_val = 0;
    driver = .{};
    defer if (driver.s_snap.len > 0) std.testing.allocator.free(driver.s_snap); // above `run`, so an error from it frees too
    try driver.setup();
    try Plat.begin();
    defer Plat.end();
    try shell.run(std.testing.allocator, &driver.stack.control, .{ .session = .{ .ring = &driver.ring, .on_tick = onSessionTick } }, .{
        .title = "prism desktop-verify",
        .width = 360,
        .height = 240,
        .on_open = onOpen,
        .on_window = Plat.on_window,
        .on_window_end = Plat.on_window_end,
    });
    if (driver.failure) |f| {
        std.debug.print("desktop-verify FAILED at step {s}: {s}\n", .{ @tagName(driver.step), f });
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(Step.close, driver.step);
    try std.testing.expect(callbacks > 10);
    if (foreign_callbacks != 0) std.debug.print("desktop-verify FAILED: {d} of {d} callbacks ran on a thread other than the one that called run\n", .{ foreign_callbacks, callbacks });
    try std.testing.expectEqual(@as(u32, 0), foreign_callbacks);
    std.debug.print("desktop-verify: PASS ({d} callbacks, all on the calling thread; IME: preedit, commit and cancel through wgz's fake)\n", .{callbacks});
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

test "the wgz shell (Linux): the test's display number skips a lock file and a socket, and starts high" {
    if (comptime is_windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    try tmp.dir.createDir(io, ".X11-unix", .default_dir);
    try std.testing.expectEqual(@as(?u32, 0), X11.displayNumber(io, dir, 0)); // nothing there: the first is free
    try tmp.dir.writeFile(io, .{ .sub_path = ".X11-unix/X0", .data = "" }); // WSLg: a socket and no lock
    try tmp.dir.writeFile(io, .{ .sub_path = ".X1-lock", .data = "" }); // a server that left a lock and no socket
    try tmp.dir.writeFile(io, .{ .sub_path = ".X11-unix/X2", .data = "" });
    try std.testing.expectEqual(@as(?u32, 3), X11.displayNumber(io, dir, 0));
    try std.testing.expect(X11.first_display >= 90);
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

test "the wgz shell (Linux): begin/end put the Vulkan driver variables back" {
    if (comptime is_windows) return error.SkipZigTest;
    const icd = X11.save("VK_ICD_FILENAMES");
    const drv = X11.save("VK_DRIVER_FILES");
    defer X11.restore("VK_ICD_FILENAMES", icd);
    defer X11.restore("VK_DRIVER_FILES", drv);
    _ = X11.setenv("VK_ICD_FILENAMES", "", 1);
    _ = X11.setenv("VK_DRIVER_FILES", "", 1);
    X11.begin() catch |e| switch (e) {
        error.XvfbUnavailable => return error.SkipZigTest,
        else => return e,
    };
    if (X11.isUnset("VK_ICD_FILENAMES") and X11.isUnset("VK_DRIVER_FILES")) {
        // `begin` forces lavapipe only when it finds its manifest: without one it changed nothing, and restoring nothing
        // would pass whatever `end` does. Say so, instead of passing.
        X11.end();
        return error.SkipZigTest;
    }
    X11.end();
    try std.testing.expect(X11.isUnset("VK_ICD_FILENAMES"));
    try std.testing.expect(X11.isUnset("VK_DRIVER_FILES"));
}
