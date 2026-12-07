//! The desktop host's wgz shell ("desktop-host.md" items 3 to 5): a window, a present and a loop around the
//! platform-free `DesktopApp`, holding no policy and no prism state. Windows (`wgz.win32`) and Linux on X11
//! (`wgz.linux`, the same `HostWindow` and `ChildWindow` names), chosen at comptime; a platform gains a shell
//! here when wgz has its window.
//!
//! Two threads. The caller's thread is the session's: it builds the `DesktopApp`, runs wgz's `FrameLoop` on
//! itself, drains the window's input queue into the app from the loop's tick and presents from the loop's
//! frame, so every prism callback fires on the thread that entered `run` (`c-abi.md` section 8). The window
//! thread creates the `HostWindow` and its `ChildWindow` and the GPU instance and surface (wgz's X11 child makes the surface's
//! own server connection, which its `pump` reads, so the surface is the window thread's to make), then pumps their messages
//! and does nothing else, so a drag-resize or a menu's modal loop does not stop frames. wgz's queue carries the events across.
//!
//! The present is a copy: one texture the size of the surface, in the surface's byte order, always whole. A
//! painted frame uploads the session's damage rect into it in place; every frame the loop presents, painted or
//! owed, copies the whole texture into the acquired surface texture. No pipeline, no shader.

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");
const core = @import("prism_desktop");
const adapt = @import("desktop_wgz");
const wgz = @import("wgz");

const gpu = wgz.gpu;
const input = wgz.input;
const fl = wgz.frame_loop;
const sync = wgz.sync;

pub const PixelRect = core.PixelRect;

/// Whether this target has a wgz window to host.
pub const supported = is_windows or is_linux;

const is_windows = builtin.os.tag == .windows;
const is_linux = builtin.os.tag == .linux and !builtin.abi.isAndroid();
/// wgz's window namespace for this target; the two have the same `HostWindow` and `ChildWindow` method names.
const plat = if (is_windows) wgz.win32 else if (is_linux) wgz.linux else struct {};

const HostPtr = if (supported) *plat.HostWindow else *anyopaque;
const ChildPtr = if (supported) *plat.ChildWindow else *anyopaque;

/// What the present has done, for a test or a program that wants to know. Written on the session thread only.
pub const Stats = struct {
    /// Texture writes, and the pixels they carried.
    uploads: u64 = 0,
    uploaded_px: u64 = 0,
    /// The rect of the last write.
    last_upload: PixelRect = .{},
    /// Surface frames the loop presented (each a whole-texture copy).
    copies: u64 = 0,
    /// Times the texture was (re)created.
    textures: u32 = 0,
};

/// The open window, as `Options.on_open` sees it (on the session thread, before the loop runs).
pub const Window = struct {
    /// The top-level window and the child window the surface lives on: Win32 `HWND`s, or X window ids.
    host_window: usize,
    child_window: usize,
    /// wgz's child window, for a test that drives its IME.
    child: ChildPtr,
    app: *core.DesktopApp,
    stats: *const Stats,
};

pub const Options = struct {
    title: []const u8 = "prism",
    /// The client area at scale 1; the window opens at this times its display's scale.
    width: u32 = 640,
    height: u32 = 480,
    on_open: ?*const fn (ctx: ?*anyopaque, w: Window) void = null,
    on_open_ctx: ?*anyopaque = null,
};

pub const Error = error{
    /// This target has no wgz window yet, or (Linux) there is no X server to open one on: `DISPLAY` is unset or
    /// malformed, the server cannot be reached, or it refuses the connection.
    NoWindowSystem,
    WindowFailed,
    /// Linux: the window exists but has no GPU surface: `libxcb.so.1` or the Vulkan loader or a driver is missing
    /// (the cause is logged), or the server lacks an extension wgz needs (XInput 2.2, XKEYBOARD).
    GraphicsUnavailable,
    /// The surface offers no format the present can copy or convert.
    UnsupportedSurfaceFormat,
    /// The frame loop reported an error (the device's message is logged).
    FrameFailed,
};

/// What `run` can return: every wgz error is mapped to one of these at the boundary (adapter, device and surface
/// failures are `GraphicsUnavailable`), on both platforms.
pub const RunError = Error || error{ InvalidUtf8, OutOfMemory };

/// `e` if it is one of `RunError`, else `fallback`.
fn mapError(e: anyerror, fallback: RunError) RunError {
    return switch (e) {
        error.NoWindowSystem => error.NoWindowSystem,
        error.WindowFailed => error.WindowFailed,
        error.GraphicsUnavailable => error.GraphicsUnavailable,
        error.UnsupportedSurfaceFormat => error.UnsupportedSurfaceFormat,
        error.FrameFailed => error.FrameFailed,
        error.InvalidUtf8 => error.InvalidUtf8,
        error.OutOfMemory => error.OutOfMemory,
        else => fallback,
    };
}

/// How the surface's words differ from the session's.
const Layout = enum { bgra, rgba };

fn layoutOf(f: gpu.TextureFormat) ?Layout {
    return switch (f) {
        .bgra8_unorm, .bgra8_unorm_srgb => .bgra,
        .rgba8_unorm, .rgba8_unorm_srgb => .rgba,
        else => null,
    };
}

/// The session's `0x00RRGGBB` words for an `rgba8` surface: bytes R, G, B, opaque. `dst` is `src` row by row.
fn toRgba(dst: []u32, src: []const u32) void {
    for (dst, src) |*d, s| d.* = 0xFF00_0000 | ((s & 0xFF) << 16) | (s & 0xFF00) | ((s >> 16) & 0xFF);
}

/// Opens a window for `root`'s session and runs it on the calling thread until the window is closed or the
/// program quits. `alloc` is used from both threads and must be thread safe.
pub fn run(alloc: std.mem.Allocator, root: *prism.Control, cfg: core.Config, opts: Options) RunError!void {
    if (comptime !supported) return error.NoWindowSystem;
    var shell: Shell = .{ .alloc = alloc, .opts = opts, .root = root, .cfg = cfg };
    return shell.runAll();
}

/// Takes every event the loop has queued, reporting each frame or device error; true when there was one. The shell
/// drains each tick: the loop's event queue is bounded (256) and every reconfigure adds one, so a queue left until
/// `run` ends fills during a drag-resize and drops the errors that come after.
fn drainLoopEvents(loop: *fl.FrameLoop, comptime report: fn (what: []const u8, msg: []const u8) void) bool {
    var failed = false;
    while (loop.pollEvent()) |ev| switch (ev) {
        .frame_error => |m| {
            report("frame error", m);
            failed = true;
        },
        .gpu_error => {
            report("gpu error", ev.gpuMessage());
            failed = true;
        },
        else => {},
    };
    return failed;
}

/// Where the window thread and the session thread meet, so neither touches the other's objects once they are gone. The
/// window thread publishes its windows (`up`) or its failure (`fail`); the session, once its surface is released, asks
/// it to leave (`release`), waking it only if it published windows; the window thread destroys them only after
/// `release` is done with them (`awaitRelease`). Platform-free, so the order is host-tested.
const Handoff = struct {
    ready: std.atomic.Value(u8) = .init(starting),
    stage: std.atomic.Value(u8) = .init(running),

    const starting = 0;
    const published = 1;
    const failed = 2;
    const running = 0;
    const leaving = 1;
    const released = 2;

    /// Window thread: its windows exist and the session may read them.
    fn up(h: *Handoff) void {
        h.ready.store(published, .release);
    }
    /// Window thread: it made no windows, or destroyed what it made, and is ending.
    fn fail(h: *Handoff) void {
        h.ready.store(failed, .release);
    }
    /// Session: waits for the window thread; true when it published windows, false when it failed.
    fn awaitWindow(h: *Handoff) bool {
        while (h.ready.load(.acquire) == starting) sync.sleepMs(1);
        return h.ready.load(.acquire) == published;
    }
    /// Window thread: the session asked it to leave.
    fn leaveAsked(h: *Handoff) bool {
        return h.stage.load(.acquire) != running;
    }
    /// Session, last: asks the window thread to leave and wakes it, if it published windows (a failed one has none to
    /// wake with). The window thread may see `leaving` before the wake and is held in `awaitRelease` until `released`.
    fn release(h: *Handoff, ctx: anytype, comptime wake: fn (@TypeOf(ctx)) void) void {
        h.stage.store(leaving, .release);
        if (h.ready.load(.acquire) == published) wake(ctx);
        h.stage.store(released, .release);
    }
    /// Window thread, once `leaveAsked`: waits until `release` is done with its objects (one wake call).
    fn awaitRelease(h: *Handoff) void {
        while (h.stage.load(.acquire) != released) std.atomic.spinLoopHint();
    }
};

/// `rect` clipped to a `w` by `h` surface: the part to upload, and the word range of the surface it spans (from its first
/// pixel to its last, `len` words, so the rows in between are carried whole). Null when nothing is left.
const Clip = struct { x: u16, y: u16, w: u16, h: u16, start: usize, len: usize };
fn clipUpload(rect: PixelRect, w: u16, h: u16) ?Clip {
    const x = @min(rect.x, w);
    const y = @min(rect.y, h);
    const rw = @min(rect.w, w - x);
    const rh = @min(rect.h, h - y);
    if (rw == 0 or rh == 0) return null;
    return .{ .x = x, .y = y, .w = rw, .h = rh, .start = @as(usize, y) * w + x, .len = (@as(usize, rh) - 1) * w + rw };
}

/// The words as the texture wants them: as they are for bgra, else converted into `scratch` (at least `words.len` long).
fn stage(layout: Layout, words: []const u32, scratch: []u32) []const u32 {
    if (layout == .bgra) return words;
    toRgba(scratch[0..words.len], words);
    return scratch[0..words.len];
}

const Shell = struct {
    alloc: std.mem.Allocator,
    opts: Options,
    root: *prism.Control,
    cfg: core.Config,

    // Window thread to session thread.
    host: HostPtr = undefined,
    child: ChildPtr = undefined,
    /// Made on the window thread before it publishes its windows; the session owns and releases them.
    instance: gpu.Instance = undefined,
    surf: wgz.surface.Surface = undefined,
    window_err: ?anyerror = null,
    /// The window went without being asked (destroyed, or a `WM_QUIT` reached the window thread).
    window_gone: std.atomic.Value(bool) = .init(false),
    handoff: Handoff = .{},

    // The session thread's.
    app: *core.DesktopApp = undefined,
    loop: fl.FrameLoop = .{},
    primary: adapt.PrimaryPointer = .{},
    metrics: input.Metrics = .{ .width = 0, .height = 0 },
    device: gpu.Device = undefined,
    queue: gpu.Queue = undefined,
    layout: Layout = .bgra,
    format: gpu.TextureFormat = .bgra8_unorm,
    tex: ?gpu.Texture = null,
    tex_w: u32 = 0,
    tex_h: u32 = 0,
    scratch: []u32 = &.{},
    stats: Stats = .{},
    err: ?anyerror = null,
    /// The loop reported a frame or device error (each logged); `run` returns `FrameFailed` at the end.
    frame_failed: bool = false,
    /// The loop's frame and the session's size disagreed (a resize between the two): ask for another frame.
    skewed: bool = false,

    fn runAll(self: *Shell) RunError!void {
        const wt = std.Thread.spawn(.{}, windowMain, .{self}) catch return error.WindowFailed;
        const result: RunError!void = self.sessionMain() catch |e| mapError(e, error.FrameFailed);
        self.handoff.release(self, wakeWindow);
        wt.join();
        if (self.window_err) |e| return mapError(e, error.WindowFailed);
        return result;
    }

    // ── the window thread ─────────────────────────────────────────────────────────────────────────

    fn windowMain(self: *Shell) void {
        self.windowRun() catch |e| {
            self.window_err = e;
            self.handoff.fail();
        };
    }

    /// `Handoff.release`'s wake: called only when the window thread published its windows, which it keeps until then.
    fn wakeWindow(self: *Shell) void {
        if (comptime supported) self.host.wake();
    }

    /// Maps what wgz's X11 window creation reports onto the shell's errors.
    fn linuxWindowError(e: anyerror) anyerror {
        return switch (e) {
            error.NoDisplay, error.ConnectFailed, error.AuthFailed => error.NoWindowSystem,
            error.MissingExtension => blk: {
                std.log.warn("desktop shell: the X server lacks an extension wgz needs (XInput 2.2 and XKEYBOARD)", .{});
                break :blk error.GraphicsUnavailable;
            },
            error.OutOfMemory => error.OutOfMemory,
            else => error.WindowFailed,
        };
    }

    fn windowRun(self: *Shell) !void {
        const w = plat;
        const host: *w.HostWindow = if (comptime is_windows) blk: {
            const title = try std.unicode.utf8ToUtf16LeAllocZ(self.alloc, self.opts.title);
            defer self.alloc.free(title);
            break :blk w.HostWindow.create(self.alloc, title.ptr, self.opts.width, self.opts.height, true) catch return error.WindowFailed;
        } else blk: {
            // The title is UTF-8 on the wire; refuse what is not, as the Windows conversion does.
            if (!std.unicode.utf8ValidateSlice(self.opts.title)) return error.InvalidUtf8;
            break :blk w.HostWindow.create(self.alloc, self.opts.title, self.opts.width, self.opts.height, true, .auto) catch |e| return linuxWindowError(e);
        };
        defer host.destroy();
        const child: *w.ChildWindow = if (comptime is_windows)
            w.ChildWindow.create(self.alloc, host.hwnd, .{ .width = self.opts.width, .height = self.opts.height, .keyboard = true, .preedit = true }) catch return error.WindowFailed
        else
            w.ChildWindow.create(self.alloc, .{ .host = host }, .{ .width = self.opts.width, .height = self.opts.height, .keyboard = true, .preedit = true }) catch |e| return linuxWindowError(e);
        defer child.destroy();
        host.attach(child);
        child.setMetricsHook(onMetrics, self);
        // An X server with no compositor discards a covered window's contents and says so with an Expose.
        if (comptime is_linux) child.setDamageHook(onDamage, self);
        const scale = child.metrics().scale;
        if (scale != 1.0) host.resizeClient(scaled(self.opts.width, scale), scaled(self.opts.height, scale));
        // The surface is made here, not on the session thread: on X11 `createSurface` opens the child's second connection,
        // which this thread's `pump` drains, and wgz makes it a window-thread call.
        const instance = gpu.Instance.init() catch |e| return graphicsFailed("instance", e);
        errdefer instance.deinit();
        self.surf = child.createSurface(instance) catch |e| return graphicsFailed("surface", e);
        self.instance = instance;
        self.host = host;
        self.child = child;
        self.handoff.up();
        while (!self.handoff.leaveAsked()) {
            if (!host.pump()) break;
            _ = host.takeCloseRequest(); // the same request is in the input queue, where the session reads it
            if (self.handoff.leaveAsked()) break;
            host.wait(std.math.maxInt(u32));
        }
        if (!self.handoff.leaveAsked()) {
            // The window went unasked. The session closes and stops its loop; until it has released its surface it
            // still reads the child's queue, so the objects stay. The stop is asked again each pass: a stop before
            // `run` has claimed the loop is not remembered.
            self.window_gone.store(true, .release);
            while (!self.handoff.leaveAsked()) {
                self.loop.requestStop();
                _ = host.pump();
                host.wait(10);
            }
        }
        // The session has unconfigured and released its surface; once `release` is done with the host, the window goes.
        self.handoff.awaitRelease();
    }

    fn hostId(self: *Shell) usize {
        return if (comptime is_windows) @intFromPtr(self.host.hwnd) else self.host.window;
    }

    fn childId(self: *Shell) usize {
        return if (comptime is_windows) @intFromPtr(self.child.hwnd) else self.child.window;
    }

    fn scaled(n: u32, scale: f32) u32 {
        return @intFromFloat(@max(1, @round(@as(f32, @floatFromInt(n)) * scale)));
    }

    /// Window thread, inside the window procedure: the surface follows the window at once, the session when its tick
    /// reads the same event from the queue.
    fn onMetrics(ctx: ?*anyopaque, m: input.Metrics) void {
        const self: *Shell = @ptrCast(@alignCast(ctx.?));
        self.loop.resize(m);
    }

    /// Linux, window thread: the server threw the window's contents away; another frame (the texture is whole) restores them.
    fn onDamage(ctx: ?*anyopaque) void {
        const self: *Shell = @ptrCast(@alignCast(ctx.?));
        self.loop.invalidate();
    }

    /// Linux: a missing `libxcb.so.1`, Vulkan loader or driver is not a crash; it is `GraphicsUnavailable`, said once in the log.
    fn graphicsFailed(what: []const u8, e: anyerror) error{GraphicsUnavailable} {
        if (comptime is_linux) {
            std.log.warn("desktop shell: no GPU surface ({s}: {s}); needs libxcb.so.1, the Vulkan loader and a Vulkan driver (lavapipe works headless)", .{ what, @errorName(e) });
        } else {
            std.log.warn("desktop shell: no GPU surface ({s}: {s})", .{ what, @errorName(e) });
        }
        return error.GraphicsUnavailable;
    }

    // ── the session thread ────────────────────────────────────────────────────────────────────────

    fn sessionMain(self: *Shell) !void {
        if (!self.handoff.awaitWindow()) return self.window_err orelse error.WindowFailed;
        const child = self.child;

        const instance = self.instance;
        defer instance.deinit();
        const surf = self.surf;
        defer surf.deinit();
        const adapter = instance.requestAdapter(.{ .backend_type = gpu.default_backend }) catch |e| return graphicsFailed("adapter", e);
        defer adapter.deinit();
        const device = adapter.requestDevice(instance, .{ .on_error = fl.FrameLoop.gpuErrorCallback, .on_error_ctx = &self.loop }) catch |e| return graphicsFailed("device", e);
        defer device.deinit();
        // No format at all is a surface the adapter cannot present to: with no Vulkan driver that is what wgpu reports.
        self.format = surf.preferredFormat(adapter) orelse return if (comptime is_linux) graphicsFailed("surface formats", error.NoSurfaceFormat) else error.UnsupportedSurfaceFormat;
        self.layout = layoutOf(self.format) orelse return error.UnsupportedSurfaceFormat;
        self.device = device;
        self.queue = device.queue();
        defer self.queue.deinit();
        defer if (self.tex) |t| t.deinit();
        defer if (self.scratch.len > 0) self.alloc.free(self.scratch);

        self.app = try core.DesktopApp.init(self.alloc, self.root, .{ .ctx = self, .presentFn = present, .setTextInputFn = setTextInput }, self.cfg);
        defer self.app.deinit();
        self.metrics = child.metrics();
        try self.sizeApp(self.metrics);

        self.loop.init(.{
            .surface = surf,
            .device = device,
            .format = self.format,
            .metrics = self.metrics,
            .usage = .{ .copy_dst = true },
            .on_frame = onFrame,
            .on_tick = onTick,
            .poll_ns = 16_666_667,
            .userdata = self,
            .input = &child.input,
        });
        if (self.opts.on_open) |f| f(self.opts.on_open_ctx, .{ .host_window = self.hostId(), .child_window = self.childId(), .child = self.child, .app = self.app, .stats = &self.stats });

        self.loop.run() catch |e| return e;
        self.loop.deinit();
        if (drainLoopEvents(&self.loop, logLoopError)) self.frame_failed = true;
        if (self.err) |e| return e;
        if (self.frame_failed) return error.FrameFailed;
    }

    fn logLoopError(what: []const u8, msg: []const u8) void {
        std.log.err("desktop shell: {s} {s}", .{ what, msg });
    }

    /// A resize to the session. A window with no area (minimized) is not a size: the session keeps its own, and is told it
    /// cannot be seen (its tick and close still run; nothing is painted or uploaded) until a size comes back.
    fn sizeApp(self: *Shell, m: input.Metrics) !void {
        if (m.width == 0 or m.height == 0) {
            try self.app.event(.{ .visible = false });
            return;
        }
        try self.app.event(adapt.metrics(m));
        try self.app.event(.{ .visible = true });
    }

    fn fail(self: *Shell, e: anyerror) void {
        if (self.err == null) self.err = e;
        self.loop.requestStop();
    }

    /// The loop's tick: the queue into the session, the session's frame, and what the loop does next.
    fn onTick(ud: ?*anyopaque, t: *fl.Tick) anyerror!fl.TickResult {
        const self: *Shell = @ptrCast(@alignCast(ud.?));
        const child = self.child;
        while (child.input.pop()) |ev| switch (ev) {
            .metrics => |m| {
                self.metrics = m;
                self.sizeApp(m) catch |e| self.fail(e);
            },
            .key => |k| if (adapt.keyEvent(k)) |e| self.app.event(e) catch |e2| self.fail(e2),
            .text => |cp| {
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch continue;
                self.app.event(.{ .text = buf[0..n] }) catch |e| self.fail(e);
            },
            .pointer => |p| if (adapt.pointer(&self.primary, p, self.metrics)) |e| self.app.event(e) catch |e2| self.fail(e2),
            .focus => |f| self.app.event(.{ .focus = f }) catch |e| self.fail(e),
            .close_request => self.app.event(.close) catch |e| self.fail(e),
            .preedit => |p| self.app.event(adapt.preedit(&p)) catch |e| self.fail(e),
        };
        if (self.window_gone.load(.acquire)) self.app.event(.close) catch |e| self.fail(e);
        if (drainLoopEvents(&self.loop, logLoopError)) self.frame_failed = true;
        if (self.skewed) {
            self.skewed = false;
            self.loop.invalidate();
        }
        if (self.metrics.refresh_ns != 0) t.poll_ns = self.metrics.refresh_ns;
        const now = prism.Instant.fromMicros(@intCast(@divTrunc(sync.nowNs(), 1000)));
        const framed = self.app.frame(now);
        // A focus move committed the composition into its old field: the IME discards what it still holds.
        if (self.app.session.takeCompositionCancel()) self.child.cancelComposition();
        return switch (framed) {
            .quit => {
                self.loop.requestStop();
                return .idle;
            },
            .painted => .render,
            .idle => if (t.forced) .render else switch (self.app.pacing()) {
                .poll => .poll,
                .idle => .idle,
            },
        };
    }

    /// The loop's frame: the whole texture into the acquired surface texture.
    fn onFrame(ud: ?*anyopaque, f: *fl.Frame) anyerror!void {
        const self: *Shell = @ptrCast(@alignCast(ud.?));
        const tex = self.tex orelse return; // nothing painted yet: the first painted frame comes first
        const w = @min(self.tex_w, f.width);
        const h = @min(self.tex_h, f.height);
        if (w != f.width or h != f.height or w != self.tex_w or h != self.tex_h) self.skewed = true;
        const enc = try f.device.createCommandEncoder(null);
        defer enc.deinit();
        enc.copyTextureToTexture(.{ .texture = tex }, .{ .texture = f.texture }, .{ .width = w, .height = h });
        const cb = try enc.finish();
        defer cb.deinit();
        f.queue.submit(&.{cb});
        self.stats.copies += 1;
    }

    // ── the Shell the core calls ──────────────────────────────────────────────────────────────────

    /// Write `rect` of `pixels` into the texture, making the texture first when the surface's size changed (then the whole).
    fn present(ctx: ?*anyopaque, pixels: []const u32, w: u16, h: u16, rect: PixelRect) void {
        const self: *Shell = @ptrCast(@alignCast(ctx.?));
        self.upload(pixels, w, h, rect) catch |e| self.fail(e);
    }

    fn upload(self: *Shell, pixels: []const u32, w: u16, h: u16, rect_in: PixelRect) !void {
        var rect = rect_in;
        if (self.tex == null or self.tex_w != w or self.tex_h != h) {
            const fresh = try self.device.createTexture(.{
                .usage = .{ .copy_src = true, .copy_dst = true },
                .size = .{ .width = w, .height = h },
                .format = self.format,
            });
            if (self.tex) |old| old.deinit();
            self.tex = fresh;
            self.tex_w = w;
            self.tex_h = h;
            self.stats.textures += 1;
            rect = .{ .w = w, .h = h };
        }
        const c = clipUpload(rect, w, h) orelse return;
        const words = pixels[c.start..][0..c.len];
        if (self.layout == .rgba and self.scratch.len < words.len) {
            if (self.scratch.len > 0) self.alloc.free(self.scratch);
            self.scratch = try self.alloc.alloc(u32, words.len);
        }
        const data = stage(self.layout, words, self.scratch);
        const x = c.x;
        const y = c.y;
        const rw = c.w;
        const rh = c.h;
        self.queue.writeTexture(
            .{ .texture = self.tex.?, .origin = .{ .x = x, .y = y } },
            std.mem.sliceAsBytes(data),
            .{ .bytes_per_row = @as(u32, w) * 4, .rows_per_image = rh },
            .{ .width = rw, .height = rh },
        );
        self.stats.uploads += 1;
        self.stats.uploaded_px += @as(u64, rw) * rh;
        self.stats.last_upload = .{ .x = x, .y = y, .w = rw, .h = rh };
    }

    fn setTextInput(ctx: ?*anyopaque, caret: ?PixelRect) void {
        const self: *Shell = @ptrCast(@alignCast(ctx.?));
        const r: input.Rect = if (caret) |c|
            .{ .x = @floatFromInt(c.x), .y = @floatFromInt(c.y), .width = @floatFromInt(c.w), .height = @floatFromInt(c.h) }
        else
            .{};
        self.child.setTextInput(caret != null, r);
    }
};

test "toRgba swaps red and blue, keeps green, makes the word opaque" {
    const src = [_]u32{ 0x00112233, 0x00FF0000, 0x000000FF, 0 };
    var dst: [4]u32 = undefined;
    toRgba(&dst, &src);
    try std.testing.expectEqualSlices(u32, &.{ 0xFF332211, 0xFF0000FF, 0xFFFF0000, 0xFF000000 }, &dst);
    // As bytes: R, G, B, A.
    try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x22, 0x33, 0xFF }, std.mem.sliceAsBytes(dst[0..1]));
}

test "clipUpload: the rect is clipped to the surface and spans whole rows between its first and last pixel" {
    const c = clipUpload(.{ .x = 2, .y = 1, .w = 3, .h = 2 }, 10, 4).?;
    try std.testing.expectEqual(@as(u16, 2), c.x);
    try std.testing.expectEqual(@as(u16, 1), c.y);
    try std.testing.expectEqual(@as(u16, 3), c.w);
    try std.testing.expectEqual(@as(u16, 2), c.h);
    try std.testing.expectEqual(@as(usize, 12), c.start);
    try std.testing.expectEqual(@as(usize, 13), c.len); // one full row of 10, then 3
    // Overhanging the right and bottom edges: clipped to what is there.
    const o = clipUpload(.{ .x = 8, .y = 3, .w = 5, .h = 5 }, 10, 4).?;
    try std.testing.expectEqual(@as(u16, 2), o.w);
    try std.testing.expectEqual(@as(u16, 1), o.h);
    try std.testing.expectEqual(@as(usize, 38), o.start);
    try std.testing.expectEqual(@as(usize, 2), o.len); // ends exactly at the last pixel
    // Nothing left: past the edge, or empty.
    try std.testing.expect(clipUpload(.{ .x = 10, .y = 0, .w = 3, .h = 3 }, 10, 4) == null);
    try std.testing.expect(clipUpload(.{ .x = 0, .y = 4, .w = 3, .h = 3 }, 10, 4) == null);
    try std.testing.expect(clipUpload(.{ .x = 0, .y = 0, .w = 0, .h = 3 }, 10, 4) == null);
    // The whole surface.
    const all = clipUpload(.{ .w = 10, .h = 4 }, 10, 4).?;
    try std.testing.expectEqual(@as(usize, 40), all.len);
}

test "stage: bgra words pass through, rgba words are converted into the scratch" {
    const words = [_]u32{ 0x00112233, 0x00FF0000 };
    var scratch: [4]u32 = undefined;
    try std.testing.expectEqualSlices(u32, &words, stage(.bgra, &words, &scratch));
    try std.testing.expectEqualSlices(u32, &.{ 0xFF332211, 0xFF0000FF }, stage(.rgba, &words, &scratch));
}

test "layoutOf: the byte order of the formats the present copies" {
    try std.testing.expectEqual(@as(?Layout, .bgra), layoutOf(.bgra8_unorm));
    try std.testing.expectEqual(@as(?Layout, .bgra), layoutOf(.bgra8_unorm_srgb));
    try std.testing.expectEqual(@as(?Layout, .rgba), layoutOf(.rgba8_unorm));
    try std.testing.expectEqual(@as(?Layout, null), layoutOf(.rgb10_a2_unorm));
}

test "run: a target with no wgz window says so" {
    if (supported) return; // a target with a window has nothing to refuse here: desktop_verify.zig covers no DISPLAY on Linux
    var root = prism.Button.init("x", &.{});
    try std.testing.expectError(error.NoWindowSystem, run(std.testing.allocator, &root.control, .{}, .{}));
}

const HandoffProbe = struct {
    h: Handoff = .{},
    wakes: u32 = 0,
    destroyed: std.atomic.Value(bool) = .init(false),
    /// Wakes that found the window's objects already destroyed.
    late: u32 = 0,

    fn wake(p: *HandoffProbe) void {
        sync.sleepMs(20); // a slow wake: a window thread not held back destroys meanwhile
        if (p.destroyed.load(.acquire)) p.late += 1;
        p.wakes += 1;
    }

    fn window(p: *HandoffProbe) void {
        p.h.up();
        while (!p.h.leaveAsked()) std.atomic.spinLoopHint();
        p.h.awaitRelease();
        p.destroyed.store(true, .release);
    }
};

test "Handoff: a window thread that failed is never woken (its host was never published, or is destroyed)" {
    var p: HandoffProbe = .{};
    p.h.fail();
    try std.testing.expect(!p.h.awaitWindow());
    p.h.release(&p, HandoffProbe.wake);
    try std.testing.expectEqual(@as(u32, 0), p.wakes);
}

test "Handoff: the window's objects outlive the session's wake" {
    var p: HandoffProbe = .{};
    const t = try std.Thread.spawn(.{}, HandoffProbe.window, .{&p});
    try std.testing.expect(p.h.awaitWindow());
    p.h.release(&p, HandoffProbe.wake);
    t.join();
    try std.testing.expectEqual(@as(u32, 1), p.wakes);
    try std.testing.expectEqual(@as(u32, 0), p.late);
    try std.testing.expect(p.destroyed.load(.acquire));
}

fn ignoreLoopError(_: []const u8, _: []const u8) void {}

/// Hundreds of reconfigures (a drag-resize), then a frame error, the queue drained every `drain_every` events (as the
/// shell's ticks do) or, when null, only at the end.
fn resizeStormThenError(loop: *fl.FrameLoop, drain_every: ?u32) bool {
    var failed = false;
    var i: u32 = 0;
    while (i < 600) : (i += 1) {
        _ = loop.mailbox.emit(.{ .reconfigured = .{ .width = i + 1, .height = 1, .reason = .resize } });
        if (drain_every) |n| {
            if (i % n == 0 and drainLoopEvents(loop, ignoreLoopError)) failed = true;
        }
    }
    _ = loop.mailbox.emit(.{ .frame_error = "CreateFailed" });
    return drainLoopEvents(loop, ignoreLoopError) or failed;
}

test "drainLoopEvents: drained each tick, an error after a resize storm is still seen" {
    var loop: fl.FrameLoop = .{};
    try std.testing.expect(resizeStormThenError(&loop, 16));
}

test "drainLoopEvents: drained only when run ends, the full queue drops the error (why the shell drains each tick)" {
    var loop: fl.FrameLoop = .{};
    try std.testing.expect(!resizeStormThenError(&loop, null));
}
