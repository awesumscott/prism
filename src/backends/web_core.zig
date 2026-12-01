//! `WebApp` — the browser host's exports as plain functions over a `PixelSession` ("rendering-projections.md"
//! "Pixel hosts" item 8). Platform-free and host-tested: `web.zig` is the thin wasm shell that forwards each
//! `export fn` to the one registered `WebApp`. Nothing here names a wasm import, a pointer width or a
//! clock; every value that crosses the page boundary is a scalar or a plain struct a shell can flatten.
//!
//! The page drives, once per display frame (`frame`) and once per input event (`pointer`, `key`, `text`,
//! ...). Every verb is entered through `enter`: an export reached while another is on the stack returns
//! without acting and logs, because a tick that calls back into the host would otherwise mutate the
//! session under the frame that is running it.

const std = @import("std");
const prism = @import("prism");

const PixelSession = prism.PixelSession;
const Key = prism.Key;
const KeyAction = prism.KeyAction;
const ps = prism.pixel_surface;

/// Bumped when an export's signature or meaning changes; the page checks it before driving.
/// 2: `damage` (the rect a painted frame rewrote); a page that presents it may skip the rest of the frame.
/// 3: `pointer` carries `button`, `buttons` and `mods` in signed pixels and a `cancel` kind and answers
/// `consumed` and `captured`; `wheel` is new.
pub const abi_version: u32 = 3;

/// Bytes the page may stage for `text` (committed UTF-8).
pub const text_cap = 4096;

pub const FrameFlags = packed struct(u32) {
    /// The RGBA buffer holds a new frame: present it, or just the `damage` rect of it.
    painted: bool = false,
    /// The program asked to end: frames stop and the page is told.
    quit: bool = false,
    /// The focused control takes platform text: the page keeps DOM focus on its input element.
    text_focus: bool = false,
    _: u29 = 0,
};

pub const KeyFlags = packed struct(u32) {
    /// A recipient took the edge: the page prevents the default and sends no translated key.
    consumed: bool = false,
    /// A `down` or `repeat` nobody took: the page owes `translated` the key's character.
    translated: bool = false,
    _: u30 = 0,
};

pub const PointerFlags = packed struct(u32) {
    /// A control is under the pointer (move, down) or a click landed on one (up).
    hit: bool = false,
    hover_changed: bool = false,
    /// A control took the event: the page prevents its default (a wheel's page scroll, a drag's selection).
    consumed: bool = false,
    /// A control holds capture: the page keeps `setPointerCapture` on the pointer.
    captured: bool = false,
    _: u28 = 0,
};

/// `cancel` is a gesture taken away (`pointercancel`, `lostpointercapture`): held buttons are released.
pub const PointerKind = enum(u8) { move, down, up, leave, cancel };

/// The magnitude page coordinates and wheel deltas are clamped to, so no sum a control forms can overflow.
pub const coord_limit: i32 = 1 << 24;
/// What `translated` did with one scalar.
pub const Translated = enum(u32) {
    /// Not a Unicode scalar value.
    rejected = 0,
    /// Routed (a control took it, or nothing wanted it).
    handled = 1,
    /// An Escape nothing claimed: the page releases DOM focus from the canvas.
    unclaimed = 2,
};

pub const Level = enum(u32) { err, warn, info, debug };

pub const LogSink = struct {
    ctx: ?*anyopaque = null,
    f: *const fn (ctx: ?*anyopaque, level: Level, msg: []const u8) void,
};

pub const PixelView = struct { ptr: [*]const u8, w: u16, h: u16 };
pub const Anchor = struct { x: u16 = 0, y: u16 = 0, w: u16 = 0, h: u16 = 0 };

pub const Config = struct {
    session: PixelSession.Config = .{},
    /// Pick the bitmap face's integer scale from the device pixel ratio at each `resize`. A program that
    /// names its own metrics or atlas turns this off.
    scale_bitmap: bool = true,
};

pub const WebApp = struct {
    alloc: std.mem.Allocator,
    session: *PixelSession,
    /// The present buffer: RGBA8888, opaque alpha, `w * 4` bytes per row.
    rgba: []u8 = &.{},
    w: u16 = 0,
    h: u16 = 0,
    scale_bitmap: bool,
    /// The default `quit_requested` target: set it and the next frame answers `quit`.
    quit: bool = false,
    busy: bool = false,
    logging: bool = false,
    log_sink: ?LogSink = null,
    text_buf: [text_cap]u8 = undefined,
    sem_buf: []u8 = &.{},

    pub fn init(alloc: std.mem.Allocator, root: *prism.Control, cfg: Config) !*WebApp {
        const self = try alloc.create(WebApp);
        errdefer alloc.destroy(self);
        self.* = .{ .alloc = alloc, .session = undefined, .scale_bitmap = cfg.scale_bitmap and cfg.session.atlas == null };
        var sc = cfg.session;
        if (sc.quit_requested == null) sc.quit_requested = &self.quit;
        self.session = try PixelSession.init(alloc, root, sc);
        return self;
    }

    pub fn deinit(self: *WebApp) void {
        self.session.deinit();
        if (self.rgba.len > 0) self.alloc.free(self.rgba);
        if (self.sem_buf.len > 0) self.alloc.free(self.sem_buf);
        self.alloc.destroy(self);
    }

    /// Report through the host's log. A log call made while logging is dropped, so a sink that calls back
    /// into the host cannot recurse.
    pub fn log(self: *WebApp, level: Level, msg: []const u8) void {
        const sink = self.log_sink orelse return;
        if (self.logging) return;
        self.logging = true;
        defer self.logging = false;
        sink.f(sink.ctx, level, msg);
    }

    /// Take the one-export-at-a-time latch. False = refused (and logged); the caller returns its zero.
    fn enter(self: *WebApp, what: []const u8) bool {
        if (self.busy) {
            var b: [96]u8 = undefined;
            self.log(.warn, std.fmt.bufPrint(&b, "prism_web: {s} entered while another export is running; ignored", .{what}) catch "prism_web: re-entrant export ignored");
            return false;
        }
        self.busy = true;
        return true;
    }

    fn leave(self: *WebApp) void {
        self.busy = false;
    }

    /// Set the surface size in device pixels and the device pixel ratio in thousandths. The ratio scales
    /// the box model (the session's dpi) and picks the bitmap face's integer scale. The page re-reads
    /// `pixels` afterwards: the buffer is new.
    pub fn resize(self: *WebApp, w: u16, h: u16, dpr_milli: u32) !void {
        if (!self.enter("resize")) return error.Reentered;
        defer self.leave();
        const bytes = @as(usize, w) * @as(usize, h) * 4;
        const fresh = try self.alloc.alloc(u8, bytes);
        errdefer self.alloc.free(fresh);
        @memset(fresh, 0);
        // dpr 0 is "unknown": the reference 96 dpi and scale 1.
        const dpi: u16 = if (dpr_milli == 0) 0 else @intCast(@min(@as(u64, dpr_milli) * 96 / 1000, std.math.maxInt(u16)));
        if (self.scale_bitmap) {
            const k: u8 = @intCast(std.math.clamp((@as(u64, dpr_milli) + 500) / 1000, 1, ps.max_font_scale));
            self.session.setMetrics(ps.scaledBitmapMetrics(ps.font8x16_metrics, k));
        }
        try self.session.resize(w, h, dpi);
        if (self.rgba.len > 0) self.alloc.free(self.rgba);
        self.rgba = fresh;
        self.w = w;
        self.h = h;
    }

    /// One display frame. `now_ms` is the page's frame timestamp (`requestAnimationFrame`), the tick's
    /// `Instant`. Converts the damaged part of the painted surface (`0x00RRGGBB`) to RGBA bytes, only on a
    /// painted frame; the rest of the buffer already holds the previous frame's.
    pub fn frame(self: *WebApp, now_ms: f64) FrameFlags {
        if (!self.enter("frame")) return .{};
        defer self.leave();
        const now = prism.Instant.fromMicros(msToMicros(now_ms));
        var flags = FrameFlags{};
        switch (self.session.frame(now)) {
            .idle => {},
            .quit => flags.quit = true,
            .painted => {
                self.toRgba();
                flags.painted = true;
            },
        }
        flags.text_focus = self.textFocused();
        return flags;
    }

    fn toRgba(self: *WebApp) void {
        // `tools/web-bench.mjs` times a build without the conversion: its root declares this to skip it.
        if (comptime @hasDecl(@import("root"), "prism_web_bench_stub_rgba") and @import("root").prism_web_bench_stub_rgba) return;
        const src = self.session.pixels();
        const d = self.session.damage();
        // The session's surface and this buffer are resized together; a mismatch converts nothing.
        if (d.w == 0 or d.h == 0 or src.len != self.rgba.len / 4 or self.session.w != self.w) return;
        const stride: usize = self.w;
        var y: usize = d.y;
        while (y < d.y + d.h) : (y += 1) {
            const row = y * stride;
            for (src[row + d.x ..][0..d.w], row + d.x..) |px, i| {
                const o = self.rgba[i * 4 ..][0..4];
                o[0] = @truncate(px >> 16);
                o[1] = @truncate(px >> 8);
                o[2] = @truncate(px);
                o[3] = 0xFF;
            }
        }
    }

    /// The rect the last painted frame rewrote in the present buffer, in surface pixels; the whole surface
    /// after a resize, a layout change, an overlay change or a look switch. Zero-sized when that frame
    /// changed nothing that shows. Valid until the next `frame`.
    pub fn damage(self: *const WebApp) Anchor {
        const d = self.session.damage();
        return .{ .x = clamp16(d.x), .y = clamp16(d.y), .w = clamp16(d.w), .h = clamp16(d.h) };
    }

    pub fn pixels(self: *const WebApp) PixelView {
        return .{ .ptr = self.rgba.ptr, .w = self.w, .h = self.h };
    }

    /// One pointer event in signed surface pixels (a captured drag leaves the canvas, so negative and
    /// past-the-edge are legitimate). `button` is the one a `down` or `up` is for; `buttons` is the mask the
    /// page says is held after the event (the DOM's order). A `move` or a `down` whose mask lacks a button
    /// the router still holds means the page missed that `up` (released outside the window, a capture lost
    /// without a report): the router is owed it first, at this position.
    pub fn pointer(self: *WebApp, kind: PointerKind, x: i32, y: i32, button: prism.MouseButton, buttons: prism.MouseButtons, mods: prism.Mods) PointerFlags {
        if (!self.enter("pointer")) return .{};
        defer self.leave();
        const s = prism.PointerSample{
            .x = std.math.clamp(x, -coord_limit, coord_limit),
            .y = std.math.clamp(y, -coord_limit, coord_limit),
            .button = button,
            .mods = mods,
        };
        var owed: PixelSession.PointerResult = .{};
        if (kind == .move or kind == .down) {
            inline for (.{ prism.MouseButton.primary, prism.MouseButton.secondary, prism.MouseButton.middle }) |b| {
                if (self.session.router.buttons.has(b) and !buttons.has(b) and !(kind == .down and b == button)) {
                    var u = s;
                    u.button = b;
                    const r = self.session.pointer(.{ .up = u });
                    owed.consumed = owed.consumed or r.consumed;
                    owed.hover_changed = owed.hover_changed or r.hover_changed;
                }
            }
        }
        var r = self.session.pointer(switch (kind) {
            .move => .{ .move = s },
            .down => .{ .down = s },
            .up => .{ .up = s },
            .leave => .leave,
            .cancel => .cancel,
        });
        r.consumed = r.consumed or owed.consumed;
        r.hover_changed = r.hover_changed or owed.hover_changed;
        return flagsOf(r);
    }

    /// One wheel event at a surface pixel. `line` and `page` deltas are in 120ths of a unit (a DOM line
    /// delta of 3 is 360); `pixel` deltas are surface pixels, already scaled by the page's backing ratio.
    /// `consumed` is true only when a control moved: the page then prevents the default scroll.
    pub fn wheel(self: *WebApp, x: i32, y: i32, dx: i32, dy: i32, unit: prism.WheelUnit, mods: prism.Mods) PointerFlags {
        if (!self.enter("wheel")) return .{};
        defer self.leave();
        const r = self.session.pointer(.{ .wheel = .{
            .x = std.math.clamp(x, -coord_limit, coord_limit),
            .y = std.math.clamp(y, -coord_limit, coord_limit),
            .dx = std.math.clamp(dx, -coord_limit, coord_limit),
            .dy = std.math.clamp(dy, -coord_limit, coord_limit),
            .unit = unit,
            .mods = mods,
        } });
        return flagsOf(r);
    }

    fn flagsOf(r: PixelSession.PointerResult) PointerFlags {
        return .{ .hit = r.hit != null, .hover_changed = r.hover_changed, .consumed = r.consumed, .captured = r.captured };
    }

    /// One physical key edge. `key_ordinal`, `action` and `mods` are page input: an out-of-range ordinal
    /// or action is rejected (unconsumed, reaches nothing), never cast.
    pub fn key(self: *WebApp, key_ordinal: u32, action: u32, mods: u32) KeyFlags {
        if (!self.enter("key")) return .{};
        defer self.leave();
        const k = std.enums.fromInt(Key, key_ordinal) orelse return .{};
        const a = std.enums.fromInt(KeyAction, action) orelse return .{};
        const m: prism.Mods = @bitCast(@as(u8, @truncate(mods & 0x0F)));
        const consumed = self.session.keyEdge(.{ .key = k, .action = a, .mods = m });
        return .{ .consumed = consumed, .translated = !consumed and a != .up };
    }

    /// One translated key (a scalar, a C0 control or an `0xF0xx` editing sentinel) through the loop rule.
    pub fn translated(self: *WebApp, scalar: u32) Translated {
        if (!self.enter("translated")) return .rejected;
        defer self.leave();
        if (scalar > 0x10FFFF or (scalar >= 0xD800 and scalar <= 0xDFFF)) return .rejected;
        return switch (self.session.key(@intCast(scalar))) {
            .handled => .handled,
            .quit => .unclaimed,
        };
    }

    /// The staging buffer the page writes committed UTF-8 into before `text`.
    pub fn textBuf(self: *WebApp) []u8 {
        return &self.text_buf;
    }

    /// Commit `len` staged bytes to the focused text control, one scalar at a time. An invalid buffer is
    /// dropped whole. Control characters are not text and are skipped, as is everything when the focused
    /// control takes none. Returns the scalars delivered.
    pub fn text(self: *WebApp, len: u32) u32 {
        if (!self.enter("text")) return 0;
        defer self.leave();
        if (len > text_cap) return 0;
        const s = self.text_buf[0..len];
        if (!std.unicode.utf8ValidateSlice(s)) return 0;
        if (!self.textFocused()) return 0;
        var n: u32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp < 0x20 or (cp >= 0x7F and cp < 0xA0)) continue;
            _ = self.session.key(cp);
            n += 1;
        }
        return n;
    }

    /// The focused text control's caret rect in surface pixels, where the page places its input element;
    /// zero-sized when the focused control takes no text.
    pub fn textAnchor(self: *WebApp) Anchor {
        if (!self.enter("textAnchor")) return .{};
        defer self.leave();
        const r = self.session.textAnchor() orelse return .{};
        return .{ .x = clamp16(r.x), .y = clamp16(r.y), .w = clamp16(r.w), .h = clamp16(r.h) };
    }

    /// The focused control's whole rect in surface pixels, whatever it is; zero-sized when nothing is
    /// focused. What a test or an accessibility mirror aims a pointer or a highlight at.
    pub fn focusRect(self: *WebApp) Anchor {
        if (!self.enter("focusRect")) return .{};
        defer self.leave();
        const ring = self.session.cfg.ring orelse return .{};
        const f = ring.focused() orelse return .{};
        const r = prism.shownRect(f) orelse return .{}; // scrolled out of view: nothing to aim at
        return switch (self.session.look) {
            .native => .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h },
            .cell => blk: {
                const c = self.session.cellSize();
                break :blk .{
                    .x = clamp16(@as(u32, r.x) * c.w),
                    .y = clamp16(@as(u32, r.y) * c.h),
                    .w = clamp16(@as(u32, r.w) * c.w),
                    .h = clamp16(@as(u32, r.h) * c.h),
                };
            },
        };
    }

    pub fn focus(self: *WebApp, focused: bool) void {
        if (!self.enter("focus")) return;
        defer self.leave();
        self.session.hostFocus(focused);
    }

    /// The `SemanticWire` bytes of the tree under the session's caps. Valid until the next call.
    pub fn semantic(self: *WebApp) []const u8 {
        if (!self.enter("semantic")) return &.{};
        defer self.leave();
        const wire = self.alloc.create(prism.SemanticWire) catch return &.{};
        defer self.alloc.destroy(wire);
        wire.* = .{};
        prism.semanticView(self.session.root, .{
            .caps = self.session.cfg.caps,
            .host_focused = self.session.host_focused,
            .overlay = self.session.cfg.overlay,
        }, wire);
        const need = wire.serializedLen();
        if (self.sem_buf.len < need) {
            if (self.sem_buf.len > 0) self.alloc.free(self.sem_buf);
            self.sem_buf = &.{};
            self.sem_buf = self.alloc.alloc(u8, need) catch return &.{};
        }
        const n = wire.serialize(self.sem_buf);
        return self.sem_buf[0..n];
    }

    fn textFocused(self: *const WebApp) bool {
        const ring = self.session.cfg.ring orelse return false;
        const f = ring.focused() orelse return false;
        return f.accepts_text;
    }
};

fn clamp16(v: u32) u16 {
    return @intCast(@min(v, std.math.maxInt(u16)));
}

/// A page timestamp in milliseconds as microseconds; NaN and negatives are zero, huge values saturate.
fn msToMicros(ms: f64) u64 {
    if (!(ms > 0)) return 0;
    const us = ms * 1000.0;
    if (us >= 1.8e19) return std.math.maxInt(u64);
    return @intFromFloat(us);
}

/// The DOM `KeyboardEvent.code` string of each `Key`. Every field is named: a `Key` added without a
/// string does not compile.
pub const key_codes = std.enums.EnumArray(Key, []const u8).init(.{
    .a = "KeyA", .b = "KeyB", .c = "KeyC", .d = "KeyD", .e = "KeyE", .f = "KeyF", .g = "KeyG",
    .h = "KeyH", .i = "KeyI", .j = "KeyJ", .k = "KeyK", .l = "KeyL", .m = "KeyM", .n = "KeyN",
    .o = "KeyO", .p = "KeyP", .q = "KeyQ", .r = "KeyR", .s = "KeyS", .t = "KeyT", .u = "KeyU",
    .v = "KeyV", .w = "KeyW", .x = "KeyX", .y = "KeyY", .z = "KeyZ",
    .digit0 = "Digit0", .digit1 = "Digit1", .digit2 = "Digit2", .digit3 = "Digit3", .digit4 = "Digit4",
    .digit5 = "Digit5", .digit6 = "Digit6", .digit7 = "Digit7", .digit8 = "Digit8", .digit9 = "Digit9",
    .backquote = "Backquote", .minus = "Minus", .equal = "Equal", .bracket_left = "BracketLeft",
    .bracket_right = "BracketRight", .backslash = "Backslash", .semicolon = "Semicolon", .quote = "Quote",
    .comma = "Comma", .period = "Period", .slash = "Slash",
    .space = "Space", .enter = "Enter", .tab = "Tab", .backspace = "Backspace", .escape = "Escape",
    .f1 = "F1", .f2 = "F2", .f3 = "F3", .f4 = "F4", .f5 = "F5", .f6 = "F6",
    .f7 = "F7", .f8 = "F8", .f9 = "F9", .f10 = "F10", .f11 = "F11", .f12 = "F12",
    .arrow_up = "ArrowUp", .arrow_down = "ArrowDown", .arrow_left = "ArrowLeft", .arrow_right = "ArrowRight",
    .insert = "Insert", .delete = "Delete", .home = "Home", .end = "End", .page_up = "PageUp", .page_down = "PageDown",
    .shift_left = "ShiftLeft", .shift_right = "ShiftRight", .control_left = "ControlLeft",
    .control_right = "ControlRight", .alt_left = "AltLeft", .alt_right = "AltRight",
    .meta_left = "MetaLeft", .meta_right = "MetaRight", .caps_lock = "CapsLock",
    .numpad0 = "Numpad0", .numpad1 = "Numpad1", .numpad2 = "Numpad2", .numpad3 = "Numpad3", .numpad4 = "Numpad4",
    .numpad5 = "Numpad5", .numpad6 = "Numpad6", .numpad7 = "Numpad7", .numpad8 = "Numpad8", .numpad9 = "Numpad9",
    .numpad_add = "NumpadAdd", .numpad_subtract = "NumpadSubtract", .numpad_multiply = "NumpadMultiply",
    .numpad_divide = "NumpadDivide", .numpad_decimal = "NumpadDecimal", .numpad_enter = "NumpadEnter",
    .numpad_equal = "NumpadEqual",
    .intl_backslash = "IntlBackslash", .intl_ro = "IntlRo",
});

/// The `code` string for a page-supplied ordinal; empty when out of range.
pub fn keyCode(ordinal: u32) []const u8 {
    const k = std.enums.fromInt(Key, ordinal) orelse return "";
    return key_codes.get(k);
}

// ── the instance's one session ──────────────────────────────────────────────────────────────────

var registered: ?*WebApp = null;

/// Make `app` the instance's session. One wasm instance is one window: a second registration is
/// `error.AlreadyRunning` and the first stays.
pub fn register(app: *WebApp) error{AlreadyRunning}!void {
    if (registered != null) return error.AlreadyRunning;
    registered = app;
}

pub fn current() ?*WebApp {
    return registered;
}

/// Forget the registration (host tests only; a wasm instance never unregisters).
pub fn unregister() void {
    registered = null;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

var edge_downs: u32 = 0;

const Fixture = struct {
    ti: prism.TextInput,
    btn: prism.Button,
    img: prism.Image,
    items: [3]*prism.Control,
    ring: prism.FocusRing,
    stack_kids: [3]*prism.Control,
    stack: prism.StackPanel,
    app: *WebApp = undefined,

    fn onEdge(_: *prism.Control, edge: prism.KeyEdge) bool {
        if (edge.action == .down and edge.key == .arrow_left) edge_downs += 1;
        return true;
    }

    fn setup(self: *Fixture, extra: PixelSession.Config) !void {
        edge_downs = 0;
        self.* = .{
            .ti = prism.TextInput.init(),
            .btn = prism.Button.init("go", &.{}),
            .img = prism.Image.init("pic"),
            .items = undefined,
            .ring = undefined,
            .stack_kids = undefined,
            .stack = undefined,
        };
        self.img.control.on_key_edge = onEdge;
        self.items = .{ &self.ti.control, &self.btn.control, &self.img.control };
        self.ring = prism.FocusRing.init(&self.items);
        self.stack_kids = self.items;
        self.stack = prism.StackPanel.init(&self.stack_kids);
        var sc = extra;
        sc.ring = &self.ring;
        self.app = try WebApp.init(testing.allocator, &self.stack.control, .{ .session = sc });
        try self.app.resize(160, 120, 1000);
    }

    fn deinit(self: *Fixture) void {
        self.app.deinit();
    }
};

test "frame: surface words become R,G,B,255 bytes in order" {
    var root = prism.TextBlock.init("x");
    const app = try WebApp.init(testing.allocator, &root.control, .{});
    defer app.deinit();
    try app.resize(8, 8, 1000);
    try testing.expect(app.frame(0).painted);
    // Overwrite the session's words with two distinct values, then run the converter.
    const words = @constCast(app.session.pixels());
    words[0] = 0x00123456;
    words[1] = 0x00ABCDEF;
    app.toRgba();
    try testing.expectEqualSlices(u8, &.{ 0x12, 0x34, 0x56, 0xFF, 0xAB, 0xCD, 0xEF, 0xFF }, app.rgba[0..8]);
}

test "frame flags: dirty paints, idle is zero and leaves the buffer, quit never paints" {
    var root = prism.TextBlock.init("x");
    const app = try WebApp.init(testing.allocator, &root.control, .{});
    defer app.deinit();
    try app.resize(64, 32, 1000);
    const first = app.frame(1.0);
    try testing.expect(first.painted and !first.quit);
    app.rgba[0] = 0x5A; // a sentinel an idle frame must not overwrite
    const idle = app.frame(2.0);
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(idle)));
    try testing.expectEqual(@as(u8, 0x5A), app.rgba[0]);
    app.quit = true;
    root.control.invalidate(.visual);
    const q = app.frame(3.0);
    try testing.expect(q.quit and !q.painted);
    try testing.expectEqual(@as(u8, 0x5A), app.rgba[0]);
}

test "text: U+3042 reaches a focused TextInput; a truncated sequence inserts nothing" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    const buf = fx.app.textBuf();
    @memcpy(buf[0..3], "\xE3\x81\x82");
    try testing.expectEqual(@as(u32, 1), fx.app.text(3));
    try testing.expectEqualStrings("\xE3\x81\x82", fx.ti.slice());
    @memcpy(buf[0..3], "a\xE3\x81"); // truncated: dropped whole, the 'a' included
    try testing.expectEqual(@as(u32, 0), fx.app.text(3));
    try testing.expectEqualStrings("\xE3\x81\x82", fx.ti.slice());
}

test "key: arrow_left down reaches the control's on_key_edge; ordinal 255 and a bad action reach nothing" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    _ = fx.ring.focus(&fx.img.control);
    const k = fx.app.key(@intFromEnum(Key.arrow_left), 0, 0);
    try testing.expect(k.consumed and !k.translated);
    try testing.expectEqual(@as(u32, 1), edge_downs);
    const bad = fx.app.key(255, 0, 0);
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(bad)));
    const bad_action = fx.app.key(@intFromEnum(Key.arrow_left), 9, 0);
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(bad_action)));
    try testing.expectEqual(@as(u32, 1), edge_downs);
    // An unconsumed down owes a translated key; an unconsumed up does not.
    _ = fx.ring.focus(&fx.btn.control);
    try testing.expect(fx.app.key(@intFromEnum(Key.a), 0, 0).translated);
    try testing.expect(!fx.app.key(@intFromEnum(Key.a), 2, 0).translated);
}

test "text_focus: set with the TextInput focused, clear with the Image focused" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.ti.control);
    try testing.expect(fx.app.frame(0).text_focus);
    _ = fx.ring.focus(&fx.img.control);
    try testing.expect(!fx.app.frame(1).text_focus);
}

test "textAnchor: the caret rect for a TextInput, zero-sized for the Image, whose whole rect focusRect still gives" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    _ = fx.ring.focus(&fx.ti.control);
    const a = fx.app.textAnchor();
    try testing.expect(a.w > 0 and a.h > 0);
    _ = fx.ring.focus(&fx.img.control);
    const z = fx.app.textAnchor();
    try testing.expectEqual(@as(u32, 0), @as(u32, z.w) + z.h);
    const f = fx.app.focusRect();
    try testing.expect(f.w > 0 and f.h > 0);
}

test "registration: a second is AlreadyRunning and the first stays" {
    var root = prism.TextBlock.init("x");
    const a = try WebApp.init(testing.allocator, &root.control, .{});
    defer a.deinit();
    const b = try WebApp.init(testing.allocator, &root.control, .{});
    defer b.deinit();
    unregister();
    defer unregister();
    try register(a);
    try testing.expectError(error.AlreadyRunning, register(b));
    try testing.expectEqual(a, current().?);
}

var reentry_app: *WebApp = undefined;
var reentry_inner: ?FrameFlags = null;
var reentry_frames: u32 = 0;

fn reentrySink(_: ?*anyopaque, _: Level, _: []const u8) void {
    reentry_inner = reentry_app.frame(9.0); // a sink that calls back into the host
}

fn reentryTick(_: ?*anyopaque, _: prism.Tick) void {
    reentry_frames += 1;
    reentry_app.log(.info, "from the tick");
}

test "re-entrancy: a log stub that calls frame inside frame gets zero flags; the outer completes" {
    var root = prism.TextBlock.init("x");
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .on_tick = reentryTick } });
    defer app.deinit();
    try app.resize(32, 32, 1000);
    reentry_app = app;
    reentry_inner = null;
    reentry_frames = 0;
    app.log_sink = .{ .f = reentrySink };
    const outer = app.frame(1.0);
    try testing.expect(outer.painted);
    try testing.expectEqual(@as(u32, 1), reentry_frames); // the inner call never ticked
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(reentry_inner.?)));
}

test "resize: the bitmap face's scale follows the device pixel ratio" {
    var root = prism.TextBlock.init("x");
    const app = try WebApp.init(testing.allocator, &root.control, .{});
    defer app.deinit();
    try app.resize(64, 64, 1000);
    const h1 = app.session.metrics.line_height;
    try app.resize(64, 64, 2000);
    try testing.expectEqual(h1 * 2, app.session.metrics.line_height);
}

test "keyCode: every Key has a distinct non-empty string; out of range is empty" {
    var seen = std.StringHashMap(void).init(testing.allocator);
    defer seen.deinit();
    for (0..Key.count) |i| {
        const s = keyCode(@intCast(i));
        try testing.expect(s.len > 0);
        _ = try seen.fetchPut(s, {});
    }
    try testing.expectEqual(@as(u32, Key.count), seen.count());
    try testing.expectEqualStrings("ArrowLeft", keyCode(@intFromEnum(Key.arrow_left)));
    try testing.expectEqualStrings("", keyCode(255));
}

test "semantic: the wire bytes decode and name the tree" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    const bytes = fx.app.semantic();
    try testing.expect(bytes.len > 2);
    try testing.expect(prism.streamWellFormed(bytes));
}

test "damage: only the damaged rect is converted, and after hover, focus and Image frames the buffer is the whole surface's conversion" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    const app = fx.app;
    try testing.expect(app.frame(0).painted);
    try testing.expectEqual(Anchor{ .w = 160, .h = 120 }, app.damage()); // a first frame is the whole surface
    const Check = struct {
        fn full(a: *WebApp) !void {
            const src = a.session.pixels();
            for (src, 0..) |px, i| {
                const o = a.rgba[i * 4 ..][0..4];
                try testing.expectEqualSlices(u8, &.{ @truncate(px >> 16), @truncate(px >> 8), @truncate(px), 0xFF }, o);
            }
        }
    };
    try Check.full(app);

    // A repaint of the Image alone: poison a byte outside the damage and one inside, then frame.
    fx.img.control.invalidate(.visual);
    app.rgba[0] = 0x5A; // pixel (0,0): the text input's, outside any Image damage
    try testing.expect(app.frame(1).painted);
    const d = app.damage();
    try testing.expect(d.w > 0 and d.h > 0 and d.h < 120);
    const img = fx.img.control.rect;
    try testing.expect(d.x <= img.x and d.y <= img.y and d.x + d.w >= img.x + img.w and d.y + d.h >= img.y + img.h);
    try testing.expectEqual(@as(u8, 0x5A), app.rgba[0]); // not converted: outside the damage
    app.rgba[0] = 0xFF & @as(u8, @truncate(app.session.pixels()[0] >> 16)); // restore what the full conversion holds

    // Hover and focus transitions, then compare the whole buffer with a full conversion.
    _ = app.pointer(.move, 10, 10, .primary, .{}, .{});
    _ = app.frame(2);
    try Check.full(app);
    _ = app.pointer(.move, 10, 100, .primary, .{}, .{});
    _ = app.frame(3);
    try Check.full(app);
    fx.img.control.invalidate(.visual);
    _ = app.frame(4);
    try Check.full(app);
    _ = app.pointer(.leave, 0, 0, .primary, .{}, .{});
    _ = app.frame(5);
    try Check.full(app);
    // An idle frame reports nothing painted and leaves the damage as it was.
    try testing.expect(!app.frame(6).painted);
}

test "resize: a huge page-supplied dpr is clamped, never a trap" {
    var root = prism.TextBlock.init("x");
    const app = try WebApp.init(testing.allocator, &root.control, .{});
    defer app.deinit();
    try app.resize(16, 16, std.math.maxInt(u32));
    try testing.expectEqual(ps.max_font_scale * ps.font8x16_metrics.line_height, app.session.metrics.line_height);
}
