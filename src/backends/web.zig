//! `prism_web` — the wasm32 browser host ("rendering-projections.md" "Pixel hosts" item 8): `web_core.zig`'s
//! `WebApp` behind the scalar `export fn`s below, plus the three imports (`log`, `quit`, `clipboard`) and the `logFn` and
//! `panic` handlers a freestanding program assigns in its `std_options` / root.
//!
//! The ABI is scalars. A result bigger than a scalar is a small descriptor in this module's linear memory:
//! the export returns its address, and the descriptor is valid until the next export. The page reads it
//! as `u32`s: `pixels` -> `{ ptr, w, h }`, `text_anchor`, `focus_rect` and `damage` -> `{ x, y, w, h }`, `key_code`, `semantic`
//! and `mirror` -> `{ ptr, len }`. Text in: `text_buf` + `text` (a commit), `text_buf` + `preedit` (the composition in
//! progress), and `take_composition_cancel` (an internal focus move committed it). The page re-derives every view whenever `memory.buffer` changes identity.
//!
//! Entry: the program's ordinary `main` calls `runApp`, which builds the tree and registers the session
//! here (`register`) and returns; `main` returning is not exit. The page calls std's start export
//! (`_initialize` on WASI, `_start` on freestanding) once, then drives.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("web_core.zig");
const prism = @import("prism");

comptime {
    if (builtin.target.cpu.arch != .wasm32)
        @compileError("prism_web is the wasm32 browser host; this target is " ++ @tagName(builtin.target.cpu.arch) ++ "-" ++ @tagName(builtin.target.os.tag));
    if (builtin.target.os.tag == .wasi and builtin.wasi_exec_model != .reactor)
        @compileError("prism_web on wasm32-wasi needs the reactor exec model (exe.wasi_exec_model = .reactor): a command's _start exits the instance when main returns");
}

pub const WebApp = core.WebApp;
pub const Config = core.Config;
pub const Level = core.Level;
pub const FrameFlags = core.FrameFlags;
pub const KeyFlags = core.KeyFlags;
pub const key_codes = core.key_codes;

// The page's three imports, module "prism_web".
extern "prism_web" fn log(ptr: [*]const u8, len: u32, level: u32) void;
extern "prism_web" fn quit() void;
/// `navigator.clipboard.writeText` for `prism.clipboard.setText`: 0 unsupported (no async clipboard API in this
/// page), 1 the write was issued, 2 failed. A browser accepts the write only inside a user gesture, so it works
/// from a key or pointer handler; a later refusal (permission, focus) is the promise's and cannot come back.
extern "prism_web" fn clipboard(ptr: [*]const u8, len: u32) u32;

/// Make `app` the instance's session and route its log through the page. `error.AlreadyRunning` when the
/// instance already has one.
pub fn register(app: *WebApp) error{AlreadyRunning}!void {
    try core.register(app);
    app.log_sink = .{ .f = sinkLog };
    prism.clipboard.install(.{ .set = sinkClipboard });
}

fn sinkClipboard(_: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
    return core.clipboardResult(clipboard(utf8.ptr, @intCast(utf8.len)));
}

pub fn isRunning() bool {
    return core.current() != null;
}

/// Hand `msg` to the page's log.
pub fn logSlice(level: Level, msg: []const u8) void {
    log(msg.ptr, @intCast(msg.len), @backingInt(level));
}

fn sinkLog(_: ?*anyopaque, level: Level, msg: []const u8) void {
    logSlice(level, msg);
}

/// For `pub const std_options: std.Options = .{ .logFn = prism_web.logFn };`.
pub fn logFn(
    comptime level: std.log.Level,
    comptime scope: @TypeOf(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    var buf: [512]u8 = undefined;
    const prefix = if (scope == .default) "" else @tagName(scope) ++ ": ";
    const msg = std.mem.print(&buf, prefix ++ format, args) catch buf[0..];
    logSlice(switch (level) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    }, msg);
}

fn panicFn(msg: []const u8, _: ?usize) noreturn {
    logSlice(.err, msg);
    @trap();
}

/// For `pub const panic = prism_web.panic;` in the program's root.
pub const panic = std.debug.FullPanic(panicFn);

// ── exports ─────────────────────────────────────────────────────────────────────────────────────

/// Descriptor scratch for results wider than a scalar; one at a time, as exports never nest.
var scratch: [4]u32 = @splat(0);

fn instance() ?*WebApp {
    return core.current();
}

export fn prism_web_abi() u32 {
    return core.abi_version;
}

/// 1 on success, 0 on failure (no session, an extent over 65535, or out of memory).
export fn prism_web_resize(w: u32, h: u32, dpr_milli: u32) u32 {
    const a = instance() orelse return 0;
    if (w > std.math.maxInt(u16) or h > std.math.maxInt(u16)) return 0;
    a.resize(@intCast(w), @intCast(h), dpr_milli) catch return 0;
    return 1;
}

export fn prism_web_frame(now_ms: f64) u32 {
    const a = instance() orelse return 0;
    const flags = a.frame(now_ms);
    if (flags.quit) quit();
    return @bitCast(flags);
}

/// -> `{ ptr, w, h }` of the RGBA8888 present buffer.
export fn prism_web_pixels() u32 {
    const a = instance() orelse return 0;
    const v = a.pixels();
    scratch = .{ @intFromPtr(v.ptr), v.w, v.h, 0 };
    return @intFromPtr(&scratch);
}

/// -> `{ x, y, w, h }` in surface pixels: the rect the last painted frame rewrote in the RGBA buffer
/// (the whole surface after a resize, a layout or overlay change; zero-sized when nothing shows changed).
/// A page presents just this rect, or the whole buffer, which is always complete.
export fn prism_web_damage() u32 {
    const a = instance() orelse return 0;
    const r = a.damage();
    scratch = .{ r.x, r.y, r.w, r.h };
    return @intFromPtr(&scratch);
}

/// kind: 0 move, 1 down, 2 up, 3 leave, 4 cancel, 5 context (the page's `contextmenu`, at its point; button and
/// buttons are ignored). x, y: signed surface pixels. button: 0 primary,
/// 1 secondary, 2 middle (the `down` or `up`'s). buttons: the held mask after the event, bit 0 primary,
/// 1 secondary, 2 middle (the DOM's `buttons`). mods: as `prism_web_key`. An out-of-range kind or button
/// reaches nothing and answers 0. -> PointerFlags: bit 0 hit, 1 hover_changed, 2 consumed, 3 captured.
export fn prism_web_pointer(kind: u32, x: i32, y: i32, button: u32, buttons: u32, mods: u32) u32 {
    const a = instance() orelse return 0;
    const k = std.enums.fromInt(core.PointerKind, kind) orelse return 0;
    const b = std.enums.fromInt(prism.MouseButton, button) orelse return 0;
    const held: prism.MouseButtons = @bitCast(@as(u8, @truncate(buttons & prism.MouseButtons.known_mask)));
    return @bitCast(a.pointer(k, x, y, b, held, core.modsOf(mods)));
}

/// unit: 0 line, 1 pixel, 2 page. dx, dy: 120ths of a line or page, or surface pixels (positive = toward
/// later content / right). -> PointerFlags; `consumed` only when a control moved. An out-of-range unit
/// reaches nothing.
export fn prism_web_wheel(x: i32, y: i32, dx: i32, dy: i32, unit: u32, mods: u32) u32 {
    const a = instance() orelse return 0;
    const u = std.enums.fromInt(prism.WheelUnit, unit) orelse return 0;
    return @bitCast(a.wheel(x, y, dx, dy, u, core.modsOf(mods)));
}

/// action: 0 down, 1 repeat, 2 up; mods: bit 0 shift, 1 ctrl, 2 alt, 3 meta.
export fn prism_web_key(key_ordinal: u32, action: u32, mods: u32) u32 {
    const a = instance() orelse return 0;
    return @bitCast(a.key(key_ordinal, action, core.modsOf(mods)));
}

/// `wire` is `Keystroke.toWire`: a text scalar (bit 31 clear), or `0x80000000 | mods << 8 | key ordinal`.
export fn prism_web_translated(wire: u32) u32 {
    const a = instance() orelse return 0;
    return @backingInt(a.translated(wire));
}

/// Access-key cues on (1, the default) or off (0): the underline under a mnemonic character and the mirror's `aria-keyshortcuts`.
export fn prism_web_mnemonic_cues(on: u32) void {
    const a = instance() orelse return;
    a.mnemonicCues(on != 0);
}

/// The host's colours for the system theme, each `0x00RRGGBB`; `flags`: bit 0 the dark scheme, bit 1 forced colours (high contrast).
/// Colours only: the surface repaints, nothing is measured again.
export fn prism_web_system_colors(bg: u32, fg: u32, accent: u32, danger: u32, hover: u32, border: u32, bevel_light: u32, bevel_dark: u32, flags: u32) void {
    const a = instance() orelse return;
    a.systemColors(.{
        .bg = bg & 0xFFFFFF,
        .fg = fg & 0xFFFFFF,
        .accent = accent & 0xFFFFFF,
        .danger = danger & 0xFFFFFF,
        .hover = hover & 0xFFFFFF,
        .border = border & 0xFFFFFF,
        .bevel_light = bevel_light & 0xFFFFFF,
        .bevel_dark = bevel_dark & 0xFFFFFF,
        .scheme = if (flags & 1 != 0) .dark else .light,
        .high_contrast = flags & 2 != 0,
    });
}

/// The address of the 4 KiB staging buffer `prism_web_text` reads.
export fn prism_web_text_buf() u32 {
    const a = instance() orelse return 0;
    return @intFromPtr(a.textBuf().ptr);
}

export fn prism_web_text(len: u32) u32 {
    const a = instance() orelse return 0;
    return a.text(len);
}

/// The IME composition in progress: `len` bytes staged in the `prism_web_text_buf` buffer, drawn at the focused
/// text control's caret. `cursor_start` 0xFFFFFFFF is no cursor. Returns 1 when a control took it.
export fn prism_web_preedit(len: u32, cursor_start: u32, cursor_end: u32) u32 {
    const a = instance() orelse return 0;
    return a.preedit(len, cursor_start, cursor_end);
}

/// 1 once after an internal focus move committed a composition: the page ends the browser's composition.
export fn prism_web_take_composition_cancel() u32 {
    const a = instance() orelse return 0;
    return a.takeCompositionCancel();
}

/// -> `{ x, y, w, h }` in surface pixels: the focused text control's caret rect, zero-sized when the
/// focused control takes no text.
export fn prism_web_text_anchor() u32 {
    const a = instance() orelse return 0;
    const r = a.textAnchor();
    scratch = .{ r.x, r.y, r.w, r.h };
    return @intFromPtr(&scratch);
}

/// -> `{ x, y, w, h }` in surface pixels: the focused control's whole rect.
export fn prism_web_focus_rect() u32 {
    const a = instance() orelse return 0;
    const r = a.focusRect();
    scratch = .{ r.x, r.y, r.w, r.h };
    return @intFromPtr(&scratch);
}

export fn prism_web_focus(focused: u32) void {
    const a = instance() orelse return;
    a.focus(focused != 0);
}

/// -> `{ ptr, len }` of the DOM `code` string for a `Key` ordinal; `len` 0 when out of range.
export fn prism_web_key_code(ordinal: u32) u32 {
    const s = core.keyCode(ordinal);
    scratch = .{ @intFromPtr(s.ptr), @intCast(s.len), 0, 0 };
    return @intFromPtr(&scratch);
}

/// -> `{ ptr, len }` of the `SemanticWire` bytes.
export fn prism_web_semantic() u32 {
    const a = instance() orelse return 0;
    const s = a.semantic();
    scratch = .{ @intFromPtr(s.ptr), @intCast(s.len), 0, 0 };
    return @intFromPtr(&scratch);
}

/// -> `{ ptr, len }` of the accessibility mirror stream (`semantic/mirror_sink.zig`): a header carrying
/// its generation, then one record per node of the tree under the session's caps. `len` 0 when the mirror
/// is off or nothing has been painted. Read it when `frame` answers the `semantic` bit.
export fn prism_web_mirror() u32 {
    const a = instance() orelse return 0;
    const s = a.mirror();
    scratch = .{ @intFromPtr(s.ptr), @intCast(s.len), 0, 0 };
    return @intFromPtr(&scratch);
}

/// An assistive technology's activation or focus move. `key` and `generation` are the node's and the
/// stream's, as `prism_web_mirror` gave them; `verb` is a `Verb` ordinal (0 invoke, 1 toggle, 2 set_value,
/// 3 focus, 4 scroll, 5 text). -> 0 done, 1 stale generation, 2 unknown key, 3 refused, 4 mirror off.
export fn prism_web_act(key: u32, verb: u32, generation: u32) u32 {
    const a = instance() orelse return 4;
    return @backingInt(a.act(key, verb, generation));
}

/// Switch the mirror: nonzero on, 0 off. -> 1 when it is on afterwards.
export fn prism_web_a11y(on: u32) u32 {
    const a = instance() orelse return 0;
    a.a11y(on != 0);
    return @intFromBool(a.mirror_on);
}
