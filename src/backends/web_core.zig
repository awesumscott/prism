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
/// 4: the accessibility mirror (accessibility-web.md): `mirror`, `act` and `a11y` are new, and `frame`
/// answers `semantic`. A page that mounts the mirror needs the three exports, the rule `damage` set for 2.
/// 5: the page supplies a third import, `clipboard` (`prism.clipboard.setText`); a page without it cannot instantiate the module.
/// 6: `pointer` takes kind 5, `context` (the page's `contextmenu` at its point; the session's router no longer
/// makes a request from the secondary button, so the page's event is the one request), and `translated` takes
/// the context-request key (the Menu key and Shift+F10).
/// 7: `translated` takes a keystroke in wire form (text scalar, or `0x80000000 | mods << 8 | key ordinal`); the `0xF0xx` and C0 command codes are gone.
/// 8: the composition: `prism_web_preedit` (the page's `compositionupdate`) and `prism_web_take_composition_cancel`.
/// 9: access keys: an Alt (+Shift) chord with an ASCII letter or digit is a keystroke the page sends to `translated` BEFORE it
/// prevents the default, and prevents it only on `handled` (a `declined` chord is the browser's); `prism_web_mnemonic_cues` is new
/// and the mirror stream is version 7.
/// 10: `prism_web_system_colors`: the page reports the host's colours (the CSS system colours and `prefers-color-scheme`) for the
/// system theme, at mount and again on every `prefers-color-scheme` / `forced-colors` change.
pub const abi_version: u32 = 10;

/// The page's `clipboard` import answer as the service's result: 0 unsupported, 1 sent (the write was issued; the page
/// cannot report a later refusal, so it is not `.ok`), anything else failed.
pub fn clipboardResult(answer: u32) prism.clipboard.Result {
    return switch (answer) {
        0 => .unsupported,
        1 => .sent,
        else => .failed,
    };
}

/// Bytes the page may stage for `text` (committed UTF-8).
pub const text_cap = 4096;
/// `preedit`'s `cursor_start` for no cursor.
pub const no_cursor: u32 = 0xFFFF_FFFF;

pub const FrameFlags = packed struct(u32) {
    /// The RGBA buffer holds a new frame: present it, or just the `damage` rect of it.
    painted: bool = false,
    /// The program asked to end: frames stop and the page is told.
    quit: bool = false,
    /// The focused control takes platform text: the page keeps DOM focus on its input element.
    text_focus: bool = false,
    /// The mirror's stream changed (its generation moved): the page reads `mirror` and applies it.
    semantic: bool = false,
    _: u28 = 0,
};

/// What `act` did.
pub const ActResult = enum(u32) {
    /// The verb ran, or the focus moved.
    done = 0,
    /// The generation is not the current one: the page re-reads the mirror and does not retry.
    stale = 1,
    /// No node the session's caps may observe sits at the key.
    unknown = 2,
    /// The node offers no such verb, the caps do not hold it, or the node is not a ring member (`focus`).
    refused = 3,
    /// The mirror is off.
    off = 4,
};

pub const KeyFlags = packed struct(u32) {
    /// A recipient took the edge: the page prevents the default and sends no translated key.
    consumed: bool = false,
    /// A `down` or `repeat` nobody took: the page owes `translated` the keystroke.
    translated: bool = false,
    _: u30 = 0,
};

pub const PointerFlags = prism.PointerFlags;

/// A page's modifier bits (bit 0 shift, 1 ctrl, 2 alt, 3 meta) as `prism.Mods`; the reserved bits are dropped, not refused.
pub fn modsOf(bits: u32) prism.Mods {
    return @bitCast(@as(u8, @truncate(bits & prism.Mods.known_mask)));
}

/// `cancel` is a gesture taken away (`pointercancel`, `lostpointercapture`): held buttons are released.
pub const PointerKind = prism.PointerKind;

/// The magnitude page coordinates and wheel deltas are clamped to, so no sum a control forms can overflow.
pub const coord_limit: i32 = prism.pointer_coord_limit;
/// What `translated` did with one keystroke.
pub const Translated = enum(u32) {
    /// Not a keystroke wire form (see `translated`).
    rejected = 0,
    /// Routed (a control took it, or nothing wanted it).
    handled = 1,
    /// An Escape nothing claimed: the page releases DOM focus from the canvas.
    unclaimed = 2,
    /// An arrow no control took (arrows never move focus between controls): the page leaves its default alone.
    declined = 3,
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
    /// Build the accessibility mirror from the first painted frame. The page can switch it at run time
    /// (`a11y`).
    mirror: bool = default_mirror,
};

/// Whether the mirror is on unless a program or the page says otherwise (accessibility-web.md item 9).
pub const default_mirror = true;

pub const WebApp = struct {
    alloc: std.mem.Allocator,
    session: *PixelSession,
    /// The present buffer: RGBA8888, opaque alpha, `w * 4` bytes per row.
    rgba: []align(4) u8 = &.{},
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
    /// The accessibility mirror: rebuilt on every painted frame while `mirror_on`, hashed, and re-stamped
    /// with a new generation only when the hash moved.
    mirror_sink: prism.SemanticMirror,
    mirror_on: bool,
    mirror_gen: u32 = 0,
    mirror_hash: ?u64 = null,
    /// Input ran that may have run a handler since the last stream was built: the generation the page holds
    /// names a tree the user may not have been shown, so `act` answers stale until `syncMirror` has run.
    mirror_retired: bool = false,
    /// The host colours the system theme resolves from (`PixelSession.Config.system` points here): the page rewrites them through
    /// `systemColors`. Starts as the config's set (the built-in classic light one by default).
    system: prism.theme.SystemColors = prism.theme.classic_system_colors,

    pub fn init(alloc: std.mem.Allocator, root: *prism.Control, cfg: Config) !*WebApp {
        const self = try alloc.create(WebApp);
        errdefer alloc.destroy(self);
        self.* = .{
            .alloc = alloc,
            .session = undefined,
            .scale_bitmap = cfg.scale_bitmap and cfg.session.atlas == null,
            .mirror_sink = prism.SemanticMirror.init(alloc),
            .mirror_on = cfg.mirror,
        };
        var sc = cfg.session;
        self.system = sc.system.*;
        sc.system = &self.system;
        if (sc.quit_requested == null) sc.quit_requested = &self.quit;
        self.session = try PixelSession.init(alloc, root, sc);
        // The page reports the platform's own request (`contextmenu`): the secondary button makes none, so a
        // gesture is one request (rendering-projections.md "Context requests", item 6).
        self.session.router.synth_context = false;
        return self;
    }

    pub fn deinit(self: *WebApp) void {
        self.session.deinit();
        if (self.rgba.len > 0) self.alloc.free(self.rgba);
        if (self.sem_buf.len > 0) self.alloc.free(self.sem_buf);
        self.mirror_sink.deinit();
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
            self.log(.warn, std.mem.print(&b, "prism_web: {s} entered while another export is running; ignored", .{what}) catch "prism_web: re-entrant export ignored");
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
        const fresh = try self.alloc.alignedAlloc(u8, .@"4", bytes);
        errdefer self.alloc.free(fresh);
        @memset(fresh, 0);
        try self.session.resizeScaled(w, h, dpr_milli, self.scale_bitmap);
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
                if (self.mirror_on and self.syncMirror()) flags.semantic = true;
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
            const at = y * stride + d.x;
            // `rgba` is word aligned and `at * 4` a whole number of words; wasm is little endian, so the
            // words' bytes are R, G, B, A.
            const dst: []u32 = @ptrCast(@alignCast(self.rgba[at * 4 ..][0 .. @as(usize, d.w) * 4]));
            ps.toRgbaWords(dst, src[at..][0..d.w]);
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
        const r = self.session.pointerReported(kind, x, y, button, buttons, mods);
        // A move that only hovered, or a leave, runs no handler; a press, a release or a drag that a
        // control took may.
        if (r.consumed or (r.hit != null and (kind == .down or kind == .up or kind == .context))) self.retire();
        return flagsOf(r);
    }

    /// One wheel event at a surface pixel. `line` and `page` deltas are in 120ths of a unit (a DOM line
    /// delta of 3 is 360); `pixel` deltas are surface pixels, already scaled by the page's backing ratio.
    /// `consumed` is true only when a control moved: the page then prevents the default scroll.
    pub fn wheel(self: *WebApp, x: i32, y: i32, dx: i32, dy: i32, unit: prism.WheelUnit, mods: prism.Mods) PointerFlags {
        if (!self.enter("wheel")) return .{};
        defer self.leave();
        const r = self.session.wheelReported(x, y, dx, dy, unit, mods);
        if (r.consumed) self.retire();
        return flagsOf(r);
    }

    fn flagsOf(r: PixelSession.PointerResult) PointerFlags {
        return prism.PointerFlags.of(r);
    }

    /// One physical key edge. `key_ordinal`, `action` and `mods` are page input: an out-of-range ordinal
    /// or action is rejected (unconsumed, reaches nothing), never cast.
    pub fn key(self: *WebApp, key_ordinal: u32, action: u32, mods: prism.Mods) KeyFlags {
        if (!self.enter("key")) return .{};
        defer self.leave();
        const k = std.enums.fromInt(Key, key_ordinal) orelse return .{};
        const a = std.enums.fromInt(KeyAction, action) orelse return .{};
        const consumed = self.session.keyEdge(.{ .key = k, .action = a, .mods = mods });
        if (consumed) self.retire();
        return .{ .consumed = consumed, .translated = !consumed and a != .up };
    }

    /// One keystroke in wire form through the loop rule; `.rejected` for a value `fromWire` refuses (a control or
    /// surrogate scalar, an unknown key ordinal, a modifier key, a reserved bit).
    pub fn translated(self: *WebApp, wire: u32) Translated {
        if (!self.enter("translated")) return .rejected;
        defer self.leave();
        const ks = prism.Keystroke.fromWire(wire) orelse return .rejected;
        return switch (self.session.key(ks)) {
            .handled => blk: {
                self.retire();
                break :blk .handled;
            },
            .quit => .unclaimed,
            .declined => .declined,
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
        const n = self.session.text(self.text_buf[0..len]);
        if (n > 0) self.retire();
        return n;
    }

    /// The IME composition in progress: `len` staged bytes (`textBuf`) drawn by the focused text control at its
    /// caret, never in its text; `len` 0 clears it. `cursor_start` `0xFFFF_FFFF` is no cursor, else the byte range
    /// `cursor_start..cursor_end` (clamped to `u16`). Returns 1 when a control took it, else 0.
    pub fn preedit(self: *WebApp, len: u32, cursor_start: u32, cursor_end: u32) u32 {
        if (!self.enter("preedit")) return 0;
        defer self.leave();
        if (len > text_cap) return 0;
        const took = if (cursor_start == no_cursor)
            self.session.preedit(self.text_buf[0..len], null)
        else
            self.session.preedit(self.text_buf[0..len], .{ .start = clamp16(cursor_start), .end = clamp16(cursor_end) });
        return @intFromBool(took);
    }

    /// Whether an internal focus move committed a composition since the last call (clears the flag): the page then
    /// ends the browser's composition and swallows its `compositionend`.
    pub fn takeCompositionCancel(self: *WebApp) u32 {
        if (!self.enter("takeCompositionCancel")) return 0;
        defer self.leave();
        return @intFromBool(self.session.takeCompositionCancel());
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
        const p = self.session.surfaceRect(r);
        return .{ .x = clamp16(p.x), .y = clamp16(p.y), .w = clamp16(p.w), .h = clamp16(p.h) };
    }

    pub fn focus(self: *WebApp, focused: bool) void {
        if (!self.enter("focus")) return;
        defer self.leave();
        self.session.hostFocus(focused);
        // Losing focus runs the synthetic ups and the leave, which may run handlers: the generation the page holds
        // names a tree it may not have been shown, exactly as for any other input.
        if (!focused) self.retire();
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

    /// Rebuild the mirror stream under the session's caps and compare it with the last. True when the
    /// generation moved. One projection walk; nothing marks a control semantically dirty, so none can forget.
    fn syncMirror(self: *WebApp) bool {
        const m = &self.mirror_sink;
        m.ring = if (self.session.cfg.ring) |r| r.items else &.{};
        const scale = self.session.surfaceScale();
        m.cell_w = scale.w;
        m.cell_h = scale.h;
        const building = m.begin();
        prism.semanticView(self.session.root, .{
            .caps = self.session.cfg.caps,
            .host_focused = self.session.host_focused,
            .overlay = self.session.cfg.overlay,
        }, m);
        const sealed = m.finish(building, self.mirror_gen) orelse {
            // Out of memory: serve nothing rather than half a tree, and rebuild at the next painted frame.
            m.bytes.clearRetainingCapacity();
            self.mirror_hash = null;
            // The generation the page holds still names a tree it saw, but it is no longer the tree a handler
            // would run on: refuse its acts until a build succeeds and moves the generation.
            self.mirror_retired = true;
            self.log(.warn, "prism_web: the accessibility mirror ran out of memory");
            return false;
        };
        const h = m.hash();
        // Retired by input: announce even a byte-identical stream under a new generation, the one the
        // page may now act on.
        const retired = self.mirror_retired;
        self.mirror_retired = false;
        if (!retired) if (self.mirror_hash) |old| if (old == h) return false;
        self.mirror_hash = h;
        self.mirror_gen +%= 1;
        m.setGeneration(sealed, self.mirror_gen);
        return true;
    }

    /// Input that may have run an app handler: the generation the page holds no longer names a tree it was
    /// shown (a handler can rebuild a control in place under the same key), so `act` answers stale until
    /// the next painted frame has rebuilt the stream and moved the generation. The repaint makes that frame
    /// certain.
    fn retire(self: *WebApp) void {
        if (!self.mirror_on) return;
        self.mirror_retired = true;
        self.session.repaintAll();
    }

    /// Switch the mirror. Turning it on repaints the surface, so the next painted frame builds and
    /// announces it; turning it off frees the stream and no projection walk runs again.
    pub fn a11y(self: *WebApp, on: bool) void {
        if (!self.enter("a11y")) return;
        defer self.leave();
        if (on == self.mirror_on) return;
        self.mirror_on = on;
        self.mirror_hash = null;
        self.mirror_retired = false;
        if (on) {
            self.session.repaintAll();
        } else {
            self.mirror_sink.bytes.clearAndFree(self.alloc);
        }
    }

    /// Show or hide the access-key cues: the underline the canvas draws under a label's mnemonic character and the mirror's
    /// `aria-keyshortcuts` (default on). The page turns them off where Alt+letter cannot arrive (macOS). Labels still draw stripped.
    pub fn mnemonicCues(self: *WebApp, on: bool) void {
        if (!self.enter("mnemonic_cues")) return;
        defer self.leave();
        self.session.setMnemonicCues(on);
        if (self.mirror_sink.mnemonic_cues == on) return;
        self.mirror_sink.mnemonic_cues = on;
        self.retire();
    }

    /// The page's colours changed (or were read for the first time): take them as the host's `SystemColors` and repaint the surface.
    /// Colours only, no measure pass; a tree on a theme the author set holds no `sys_*` colour and repaints the same pixels.
    pub fn systemColors(self: *WebApp, colors: prism.theme.SystemColors) void {
        if (!self.enter("system_colors")) return;
        defer self.leave();
        if (std.meta.eql(self.system, colors)) return;
        self.system = colors;
        self.session.systemColorsChanged();
    }

    /// The mirror stream (`mirror_sink.zig`), valid until the next frame; empty when the mirror is off or
    /// no painted frame has built it yet.
    pub fn mirror(self: *WebApp) []const u8 {
        if (!self.enter("mirror")) return &.{};
        defer self.leave();
        if (!self.mirror_on or self.mirror_hash == null) return &.{};
        return self.mirror_sink.slice();
    }

    /// The generation the last `mirror` stream carries.
    pub fn generation(self: *const WebApp) u32 {
        return self.mirror_gen;
    }

    /// An activation or a focus move from an assistive technology, by the key and generation the page read
    /// in the mirror. The key is compared with the address of every node the session's caps may observe
    /// (`resolveByKey`) and never dereferenced; a generation that is not the current one is refused. `verb`
    /// is a `Verb` ordinal: `focus` moves the ring to the node when it is a member, any other runs
    /// `invokeAction` under the caps a click at this surface runs under.
    pub fn act(self: *WebApp, node_key: u64, verb: u32, gen: u32) ActResult {
        if (!self.enter("act")) return .refused;
        defer self.leave();
        if (!self.mirror_on) return .off;
        if (gen != self.mirror_gen or self.mirror_retired) return .stale;
        const v = std.enums.fromInt(prism.Verb, verb) orelse return .refused;
        if (node_key > std.math.maxInt(usize)) return .unknown;
        const node = prism.resolveByKey(self.session.root, self.session.cfg.overlay, self.session.cfg.caps, @fromBackingInt(@intCast(@as(usize, @intCast(node_key))))) orelse return .unknown;
        if (v == .focus) {
            const ring = self.session.cfg.ring orelse return .refused;
            return if (ring.focus(node)) .done else .refused;
        }
        prism.invokeAction(node, v, self.session.cfg.caps) catch return .refused;
        self.retire(); // the handler ran: a second act within this generation could run what it installed
        return .done;
    }

    fn textFocused(self: *const WebApp) bool {
        return self.session.textFocused();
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
    .a = "KeyA",
    .b = "KeyB",
    .c = "KeyC",
    .d = "KeyD",
    .e = "KeyE",
    .f = "KeyF",
    .g = "KeyG",
    .h = "KeyH",
    .i = "KeyI",
    .j = "KeyJ",
    .k = "KeyK",
    .l = "KeyL",
    .m = "KeyM",
    .n = "KeyN",
    .o = "KeyO",
    .p = "KeyP",
    .q = "KeyQ",
    .r = "KeyR",
    .s = "KeyS",
    .t = "KeyT",
    .u = "KeyU",
    .v = "KeyV",
    .w = "KeyW",
    .x = "KeyX",
    .y = "KeyY",
    .z = "KeyZ",
    .digit0 = "Digit0",
    .digit1 = "Digit1",
    .digit2 = "Digit2",
    .digit3 = "Digit3",
    .digit4 = "Digit4",
    .digit5 = "Digit5",
    .digit6 = "Digit6",
    .digit7 = "Digit7",
    .digit8 = "Digit8",
    .digit9 = "Digit9",
    .backquote = "Backquote",
    .minus = "Minus",
    .equal = "Equal",
    .bracket_left = "BracketLeft",
    .bracket_right = "BracketRight",
    .backslash = "Backslash",
    .semicolon = "Semicolon",
    .quote = "Quote",
    .comma = "Comma",
    .period = "Period",
    .slash = "Slash",
    .space = "Space",
    .enter = "Enter",
    .tab = "Tab",
    .backspace = "Backspace",
    .escape = "Escape",
    .f1 = "F1",
    .f2 = "F2",
    .f3 = "F3",
    .f4 = "F4",
    .f5 = "F5",
    .f6 = "F6",
    .f7 = "F7",
    .f8 = "F8",
    .f9 = "F9",
    .f10 = "F10",
    .f11 = "F11",
    .f12 = "F12",
    .arrow_up = "ArrowUp",
    .arrow_down = "ArrowDown",
    .arrow_left = "ArrowLeft",
    .arrow_right = "ArrowRight",
    .insert = "Insert",
    .delete = "Delete",
    .home = "Home",
    .end = "End",
    .page_up = "PageUp",
    .page_down = "PageDown",
    .shift_left = "ShiftLeft",
    .shift_right = "ShiftRight",
    .control_left = "ControlLeft",
    .control_right = "ControlRight",
    .alt_left = "AltLeft",
    .alt_right = "AltRight",
    .meta_left = "MetaLeft",
    .meta_right = "MetaRight",
    .caps_lock = "CapsLock",
    .numpad0 = "Numpad0",
    .numpad1 = "Numpad1",
    .numpad2 = "Numpad2",
    .numpad3 = "Numpad3",
    .numpad4 = "Numpad4",
    .numpad5 = "Numpad5",
    .numpad6 = "Numpad6",
    .numpad7 = "Numpad7",
    .numpad8 = "Numpad8",
    .numpad9 = "Numpad9",
    .numpad_add = "NumpadAdd",
    .numpad_subtract = "NumpadSubtract",
    .numpad_multiply = "NumpadMultiply",
    .numpad_divide = "NumpadDivide",
    .numpad_decimal = "NumpadDecimal",
    .numpad_enter = "NumpadEnter",
    .numpad_equal = "NumpadEqual",
    .intl_backslash = "IntlBackslash",
    .intl_ro = "IntlRo",
    .context_menu = "ContextMenu",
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

test "preedit: staged bytes reach the focused TextInput; 0xFFFFFFFF is no cursor; an unfocused page answers 0" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    @memcpy(fx.app.textBuf()[0..6], "\xE3\x81\xAB\xE3\x81\xBB"); // にほ
    _ = fx.ring.focus(&fx.img.control);
    try testing.expectEqual(@as(u32, 0), fx.app.preedit(6, 3, 6)); // the focused control draws no composition
    try testing.expect(!fx.ti.preedit.active());
    _ = fx.ring.focus(&fx.ti.control);
    try testing.expectEqual(@as(u32, 1), fx.app.preedit(6, 3, 6));
    try testing.expect(fx.ti.preedit.active());
    try testing.expectEqual(@as(u16, 3), fx.ti.preedit.cur.start);
    try testing.expectEqual(@as(u32, 1), fx.app.preedit(6, no_cursor, no_cursor));
    try testing.expectEqual(@as(u16, 6), fx.ti.preedit.cur.start);
    try testing.expectEqualStrings("", fx.ti.slice()); // never in the text
}

test "preedit then text: the commit replaces the preedit" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    _ = fx.ring.focus(&fx.ti.control);
    const buf = fx.app.textBuf();
    @memcpy(buf[0..6], "\xE3\x81\xAB\xE3\x81\xBB");
    _ = fx.app.preedit(6, no_cursor, no_cursor);
    try testing.expect(fx.ti.preedit.active());
    _ = fx.app.preedit(0, no_cursor, no_cursor);
    @memcpy(buf[0..3], "\xE6\x97\xA5"); // 日
    try testing.expectEqual(@as(u32, 1), fx.app.text(3));
    try testing.expect(!fx.ti.preedit.active());
    try testing.expectEqualStrings("\xE6\x97\xA5", fx.ti.slice());
}

test "takeCompositionCancel: an internal focus move commits the composition and raises the flag once" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    _ = fx.ring.focus(&fx.ti.control);
    @memcpy(fx.app.textBuf()[0..3], "\xE3\x81\xAB");
    _ = fx.app.preedit(3, no_cursor, no_cursor);
    try testing.expectEqual(@as(u32, 0), fx.app.takeCompositionCancel());
    _ = fx.ring.focus(&fx.img.control);
    _ = fx.app.frame(1);
    try testing.expectEqual(@as(u32, 1), fx.app.takeCompositionCancel());
    try testing.expectEqual(@as(u32, 0), fx.app.takeCompositionCancel());
    try testing.expectEqualStrings("\xE3\x81\xAB", fx.ti.slice());
}

test "key: arrow_left down reaches the control's on_key_edge; ordinal 255 and a bad action reach nothing" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(0);
    _ = fx.ring.focus(&fx.img.control);
    const k = fx.app.key(@backingInt(Key.arrow_left), 0, .{});
    try testing.expect(k.consumed and !k.translated);
    try testing.expectEqual(@as(u32, 1), edge_downs);
    const bad = fx.app.key(255, 0, .{});
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(bad)));
    const bad_action = fx.app.key(@backingInt(Key.arrow_left), 9, .{});
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(bad_action)));
    try testing.expectEqual(@as(u32, 1), edge_downs);
    // An unconsumed down owes a translated key; an unconsumed up does not.
    _ = fx.ring.focus(&fx.btn.control);
    try testing.expect(fx.app.key(@backingInt(Key.a), 0, .{}).translated);
    try testing.expect(!fx.app.key(@backingInt(Key.a), 2, .{}).translated);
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
    try testing.expectEqualStrings("ArrowLeft", keyCode(@backingInt(Key.arrow_left)));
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

// ── the accessibility mirror ─────────────────────────────────────────────────────────────────────

const mirror_sink = prism.mirror_sink;

/// The node of `key` in a mirror stream, or null.
fn mirrorNode(bytes: []const u8, key: u64) ?mirror_sink.Open {
    var rd = mirror_sink.Reader.init(bytes) orelse return null;
    while (rd.next()) |r| switch (r) {
        .open => |o| if (o.key == key) return o,
        else => {},
    };
    return null;
}

test "mirror: a tree of 150 nodes arrives whole through the host (the wire stops at 64 events)" {
    var rows: [150]prism.TextBlock = undefined;
    var kids: [150]*prism.Control = undefined;
    for (&rows, 0..) |*r, i| {
        r.* = prism.TextBlock.init("row");
        r.control.role = .label;
        kids[i] = &r.control;
    }
    var root = prism.StackPanel.init(&kids);
    const app = try WebApp.init(testing.allocator, &root.control, .{});
    defer app.deinit();
    try app.resize(160, 120, 1000);
    try testing.expect(app.frame(0).semantic);
    var rd = mirror_sink.Reader.init(app.mirror()).?;
    try testing.expectEqual(@as(u32, 151), rd.node_count);
    var opens: u32 = 0;
    while (rd.next()) |r| {
        if (r == .open) opens += 1;
    }
    try testing.expect(rd.ok);
    try testing.expectEqual(@as(u32, 151), opens);
}

/// A header line, then a ScrollViewer over 20 rows of which row 10 is a Button, on a 20 x 8 cell surface.
const ScrolledButton = struct {
    rows: [20]prism.TextBlock = undefined,
    btn: prism.Button = undefined,
    kids: [20]*prism.Control = undefined,
    inner: prism.StackPanel = undefined,
    sv: prism.ScrollViewer = undefined,
    head: prism.TextBlock = undefined,
    top: [2]*prism.Control = undefined,
    root: prism.StackPanel = undefined,
    items: [1]*prism.Control = undefined,
    ring: prism.FocusRing = undefined,
    app: *WebApp = undefined,

    fn init(self: *ScrolledButton) !void {
        for (&self.rows, 0..) |*r, i| {
            r.* = prism.TextBlock.init(" ");
            self.kids[i] = &r.control;
        }
        self.btn = prism.Button.init("deep", &.{});
        self.kids[10] = &self.btn.control;
        self.inner = prism.StackPanel.init(&self.kids);
        self.sv = prism.ScrollViewer.init(testing.allocator, &self.inner.control);
        self.head = prism.TextBlock.init(" ");
        self.top = .{ &self.head.control, &self.sv.control };
        self.root = prism.StackPanel.init(&self.top);
        self.items = .{&self.btn.control};
        self.ring = prism.FocusRing.init(&self.items);
        self.app = try WebApp.init(testing.allocator, &self.root.control, .{ .session = .{ .ring = &self.ring, .policy = .{ .override = .cell } } });
        const cs = self.app.session.cellSize();
        try self.app.resize(@intCast(20 * cs.w), @intCast(8 * cs.h), 0);
        _ = self.app.frame(0);
    }

    fn deinit(self: *ScrolledButton) void {
        self.app.deinit();
        self.sv.deinit();
    }
};

test "mirror: a Button in a scrolled viewer carries its shown rect in surface pixels; scrolled out, an empty one" {
    var f: ScrolledButton = undefined;
    try f.init();
    defer f.deinit();
    const key: u64 = @intFromPtr(&f.btn.control);
    const cs = f.app.session.cellSize();
    f.sv.setScroll(0, 8);
    try testing.expect(f.app.frame(1).semantic);
    const shown = prism.shownRect(&f.btn.control).?;
    const n = mirrorNode(f.app.mirror(), key).?;
    try testing.expectEqual(@as(u32, shown.y) * cs.h, n.rect.y);
    try testing.expectEqual(@as(u32, shown.x) * cs.w, n.rect.x);
    try testing.expectEqual(@as(u32, shown.w) * cs.w, n.rect.w);
    try testing.expect(n.rect.y != @as(u32, f.btn.control.rect.y) * cs.h); // not the arranged place
    f.sv.setScroll(0, 0);
    try testing.expect(f.app.frame(2).semantic);
    const gone = mirrorNode(f.app.mirror(), key).?; // still in the tree, in reading order
    try testing.expectEqual(@as(u32, 0), gone.rect.w * gone.rect.h);
}

const Gen = struct {
    var layer: prism.OverlayLayer = .{};
    var pop: prism.Button = undefined;
};

test "mirror: the generation holds over an Image frame and a hover, and each of a label, a focus move and an overlay moves it once" {
    var fx: Fixture = undefined;
    Gen.layer = .{};
    Gen.pop = prism.Button.init("POP", &.{});
    try fx.setup(.{ .overlay = &Gen.layer });
    defer fx.deinit();
    const app = fx.app;
    try testing.expect(app.frame(0).semantic);
    const g0 = app.generation();
    try testing.expect(g0 != 0);

    // Only the Image repainted: a painted frame, the same stream.
    fx.img.control.invalidate(.visual);
    var f = app.frame(1);
    try testing.expect(f.painted and !f.semantic);
    try testing.expectEqual(g0, app.generation());
    // Only a hover moved (over two controls in turn).
    const b = fx.btn.control.rect;
    _ = app.pointer(.move, b.x + 2, b.y + 2, .primary, .{}, .{});
    f = app.frame(2);
    try testing.expect(f.painted and !f.semantic);
    const i = fx.img.control.rect;
    _ = app.pointer(.move, i.x + 2, i.y + 2, .primary, .{}, .{});
    f = app.frame(3);
    try testing.expect(f.painted and !f.semantic);
    try testing.expectEqual(g0, app.generation());

    // A changed label.
    fx.btn.control.name = "renamed";
    fx.btn.control.invalidate(.visual);
    try testing.expect(app.frame(4).semantic);
    try testing.expectEqual(g0 + 1, app.generation());
    // A moved focus.
    _ = fx.ring.focus(&fx.btn.control);
    try testing.expect(app.frame(5).semantic);
    try testing.expectEqual(g0 + 2, app.generation());
    // An opened overlay.
    _ = try Gen.layer.push(&Gen.pop.control, .{ .x = 4, .y = 4, .w = 64, .h = 32 }, null);
    try testing.expect(app.frame(6).semantic);
    try testing.expectEqual(g0 + 3, app.generation());
    // Nothing else moved.
    fx.img.control.invalidate(.visual);
    _ = app.frame(7);
    try testing.expectEqual(g0 + 3, app.generation());
}

var act_runs: u32 = 0;
fn actHandler(_: *prism.Control, _: ?*anyopaque) void {
    act_runs += 1;
}

const act_cap: prism.Cap = @fromBackingInt(@intCast(7));

test "act: a held cap runs the handler once; an unheld one, a stale generation and an unknown key run nothing" {
    var btn = prism.Button.init("go", &.{.{ .verb = .invoke, .cap = act_cap, .handler = actHandler }});
    var kids = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    const key: u64 = @intFromPtr(&btn.control);

    // Holds the cap.
    const held = [_]prism.Cap{act_cap};
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring, .caps = .{ .held = &held } } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    const g = a.generation();
    act_runs = 0;
    try testing.expectEqual(ActResult.done, a.act(key, @backingInt(prism.Verb.invoke), g));
    try testing.expectEqual(@as(u32, 1), act_runs);
    // The handler ran, so the generation is retired; the next frame moves it.
    _ = a.frame(1);
    const g2 = a.generation();
    // A stale generation, an unknown key (never dereferenced: wild addresses), a bad verb.
    try testing.expectEqual(ActResult.stale, a.act(key, @backingInt(prism.Verb.invoke), g2 -% 1));
    try testing.expectEqual(ActResult.unknown, a.act(0xDEAD_BEEF, @backingInt(prism.Verb.invoke), g2));
    try testing.expectEqual(ActResult.unknown, a.act(std.math.maxInt(u64), @backingInt(prism.Verb.invoke), g2));
    try testing.expectEqual(ActResult.refused, a.act(key, 99, g2));
    try testing.expectEqual(@as(u32, 1), act_runs);
    // A verb the node does not offer.
    try testing.expectEqual(ActResult.refused, a.act(key, @backingInt(prism.Verb.toggle), g2));

    // Does not hold it: the verb is not in the mirror and `act` is refused however the page got the key.
    var ring2 = prism.FocusRing.init(&kids);
    const b = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring2 } });
    defer b.deinit();
    try b.resize(160, 120, 1000);
    _ = b.frame(0);
    try testing.expect(!mirrorNode(b.mirror(), key).?.has(.invoke));
    try testing.expectEqual(ActResult.refused, b.act(key, @backingInt(prism.Verb.invoke), b.generation()));
    try testing.expectEqual(@as(u32, 1), act_runs);
}

test "act: after a mirror rebuild ran out of memory the old generation answers stale (the page was never shown the tree an act would run on)" {
    var btn = prism.Button.init("go", &.{.{ .verb = .invoke, .handler = actHandler }});
    var kids = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    const key: u64 = @intFromPtr(&btn.control);
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    const inv: u32 = @backingInt(prism.Verb.invoke);
    const g = a.generation();
    try testing.expect(a.mirror().len > 0);

    // The next painted frame rebuilds the stream, and the allocator refuses.
    a.mirror_sink.bytes.clearAndFree(testing.allocator);
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    a.mirror_sink.alloc = failing.allocator();
    defer a.mirror_sink.alloc = testing.allocator;
    btn.control.invalidate(.visual);
    _ = a.frame(1);
    try testing.expectEqual(@as(usize, 0), a.mirror().len); // nothing served rather than half a tree
    try testing.expectEqual(g, a.generation()); // the generation did not move…
    act_runs = 0;
    try testing.expectEqual(ActResult.stale, a.act(key, inv, g)); // …but acting on it is refused
    try testing.expectEqual(@as(u32, 0), act_runs);
}

test "act: a handler that ran retires the generation, so a second act answers stale until a frame re-syncs (the user was never shown the rebuilt tree)" {
    var btn = prism.Button.init("go", &.{.{ .verb = .invoke, .handler = actHandler }});
    var kids = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    const key: u64 = @intFromPtr(&btn.control);
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    const inv: u32 = @backingInt(prism.Verb.invoke);
    const g = a.generation();
    act_runs = 0;
    try testing.expectEqual(ActResult.done, a.act(key, inv, g));
    // The handler may have replaced this control's handler under the same key: until a frame has been
    // built and sent, the page's generation names a tree the user has not seen.
    try testing.expectEqual(ActResult.stale, a.act(key, inv, g));
    try testing.expectEqual(ActResult.stale, a.act(key, inv, a.generation()));
    try testing.expectEqual(@as(u32, 1), act_runs);
    // The next frame announces the new stream under a new generation, and an act on it runs.
    try testing.expect(a.frame(1).semantic);
    try testing.expect(a.generation() != g);
    try testing.expectEqual(ActResult.done, a.act(key, inv, a.generation()));
    try testing.expectEqual(@as(u32, 2), act_runs);
}

test "act: a click or a key the module consumed retires the generation too; a hover does not" {
    var btn = prism.Button.init("go", &.{.{ .verb = .invoke, .handler = actHandler }});
    var kids = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    const key: u64 = @intFromPtr(&btn.control);
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    const inv: u32 = @backingInt(prism.Verb.invoke);
    var g = a.generation();
    const r = btn.control.rect;
    // A hover runs no handler: the generation stays good.
    _ = a.pointer(.move, r.x + 2, r.y + 2, .primary, .{}, .{});
    try testing.expect(a.act(key, @backingInt(prism.Verb.focus), g) == .done);
    _ = a.frame(1);
    g = a.generation();
    // A click runs one.
    act_runs = 0;
    _ = a.pointer(.down, r.x + 2, r.y + 2, .primary, .{ .primary = true }, .{});
    _ = a.pointer(.up, r.x + 2, r.y + 2, .primary, .{}, .{});
    try testing.expectEqual(@as(u32, 1), act_runs);
    try testing.expectEqual(ActResult.stale, a.act(key, inv, g));
    _ = a.frame(2);
    g = a.generation();
    // A translated key a control handled.
    _ = ring.focus(&btn.control);
    _ = a.frame(3);
    g = a.generation();
    try testing.expectEqual(Translated.handled, a.translated(prism.Keystroke.key(.enter).toWire()));
    try testing.expectEqual(ActResult.stale, a.act(key, inv, g));
}

test "translated: a vertical ScrollBar takes Down and Up (what the mirror's range input sends) and declines Right, which the page then keeps for itself" {
    var bar = prism.ScrollBar.initNamed("pos", .vertical);
    var btn = prism.Button.init("go", &.{});
    var items = [_]*prism.Control{ &bar.control, &btn.control };
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    _ = ring.focus(&bar.control);
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.key(.arrow_down).toWire()));
    try testing.expect(bar.value > 0);
    try testing.expect(ring.focused().? == &bar.control);
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.key(.arrow_up).toWire()));
    try testing.expectEqual(@as(f32, 0), bar.value);
    // The page therefore never sends Right for a vertical bar: the bar declines it, nothing moves and the page may use it.
    try testing.expectEqual(Translated.declined, app.translated(prism.Keystroke.key(.arrow_right).toWire()));
    try testing.expect(ring.focused().? == &bar.control);
}

test "pointer: a missed up the page recovers ends the gesture and clicks nothing; a real up still clicks" {
    var btn = prism.Button.init("go", &.{.{ .verb = .invoke, .handler = actHandler }});
    var kids = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    const r = btn.control.rect;
    const x = r.x + 2;
    const y = r.y + 2;
    act_runs = 0;
    // Press on the Button, release outside the window (no up reaches the page), then the pointer comes
    // back over the Button with the mask empty: the router is owed the up, and no click completes.
    _ = a.pointer(.down, x, y, .primary, .{ .primary = true }, .{});
    _ = a.pointer(.move, x, y, .primary, .{}, .{});
    try testing.expectEqual(@as(u32, 0), act_runs);
    try testing.expect(!a.session.router.buttons.any());
    // The press is gone: a later up with no down in between clicks nothing either.
    _ = a.pointer(.up, x, y, .primary, .{}, .{});
    try testing.expectEqual(@as(u32, 0), act_runs);
    // The ordinary gesture is unchanged.
    _ = a.pointer(.down, x, y, .primary, .{ .primary = true }, .{});
    _ = a.pointer(.up, x, y, .primary, .{}, .{});
    try testing.expectEqual(@as(u32, 1), act_runs);
}

test "translated: Left and Right at a text field's edge stay in the field (the arrow is not a focus move there); Up is declined by a single-line field" {
    var ti = prism.TextInput.init();
    var btn = prism.Button.init("go", &.{});
    var items = [_]*prism.Control{ &ti.control, &btn.control };
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    _ = ring.focus(&ti.control);
    // Empty: the caret is at both edges. The field declines, and the host must not move focus for it.
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.key(.arrow_left).toWire()));
    try testing.expect(ring.focused().? == &ti.control);
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.key(.arrow_right).toWire()));
    try testing.expect(ring.focused().? == &ti.control);
    // A single-line field has no Up or Down of its own: declined, and focus stays.
    try testing.expectEqual(Translated.declined, app.translated(prism.Keystroke.key(.arrow_down).toWire()));
    try testing.expect(ring.focused().? == &ti.control);
}

test "act: focus moves the ring to a member and refuses a non-member; with the mirror off nothing is acted" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    const app = fx.app;
    _ = app.frame(0);
    const g = app.generation();
    const focus: u32 = @backingInt(prism.Verb.focus);
    try testing.expectEqual(ActResult.done, app.act(@intFromPtr(&fx.btn.control), focus, g));
    try testing.expect(fx.ring.focused().? == &fx.btn.control);
    try testing.expectEqual(ActResult.refused, app.act(@intFromPtr(&fx.stack.control), focus, g)); // not a member
    try testing.expect(fx.ring.focused().? == &fx.btn.control);
    app.a11y(false);
    try testing.expectEqual(ActResult.off, app.act(@intFromPtr(&fx.ti.control), focus, g));
    try testing.expectEqual(@as(usize, 0), app.mirror().len);
    try testing.expect(fx.ring.focused().? == &fx.btn.control);
}

test "mirror: a node behind an unheld observe_cap contributes no byte of its name; the holder reads it" {
    const secret: prism.Cap = @fromBackingInt(@intCast(9));
    var open_label = prism.TextBlock.init("visible-name");
    var hidden = prism.TextBlock.init("x");
    hidden.control.name = "classified-name";
    hidden.control.observe_cap = secret;
    var kids = [_]*prism.Control{ &open_label.control, &hidden.control };
    var root = prism.StackPanel.init(&kids);

    const a = try WebApp.init(testing.allocator, &root.control, .{});
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    try testing.expect(std.mem.find(u8, a.mirror(), "visible-name") != null);
    try testing.expect(std.mem.find(u8, a.mirror(), "classified") == null);
    try testing.expect(mirrorNode(a.mirror(), @intFromPtr(&hidden.control)) == null);

    const held = [_]prism.Cap{secret};
    const b = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .caps = .{ .held = &held } } });
    defer b.deinit();
    try b.resize(160, 120, 1000);
    _ = b.frame(0);
    try testing.expect(std.mem.find(u8, b.mirror(), "classified-name") != null);
}

test "mirror: off runs no projection walk and answers nothing; turning it on announces the stream at the next frame" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    const app = fx.app;
    app.a11y(false);
    var f = app.frame(0);
    try testing.expect(f.painted and !f.semantic);
    try testing.expectEqual(@as(u32, 0), app.generation());
    try testing.expectEqual(@as(usize, 0), app.mirror().len);
    app.a11y(true);
    f = app.frame(1);
    try testing.expect(f.painted and f.semantic);
    try testing.expect(app.mirror().len > 0);
}

test "translated: an arrow steps the focused Slider; one a Button declines is declined and moves nothing" {
    var sl = try prism.Slider.init(.{ .min = 0, .max = 100, .step = 5, .value = 0, .name = "level" });
    var btn = prism.Button.init("go", &.{});
    var items = [_]*prism.Control{ &sl.control, &btn.control };
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.key(.arrow_right).toWire())); // Right
    try testing.expectEqual(@as(f32, 5), sl.currentValue());
    try testing.expect(ring.focused().? == &sl.control);
    _ = ring.focus(&btn.control);
    try testing.expectEqual(Translated.declined, app.translated(prism.Keystroke.key(.arrow_right).toWire()));
    try testing.expect(ring.focused().? == &btn.control); // the Button declined: focus stays
    try testing.expectEqual(@as(f32, 5), sl.currentValue());
}

test "clipboardResult: the page's 0 is unsupported, 1 sent, and anything else (2, a stray value) failed" {
    try std.testing.expectEqual(prism.clipboard.Result.unsupported, clipboardResult(0));
    try std.testing.expectEqual(prism.clipboard.Result.sent, clipboardResult(1));
    try std.testing.expectEqual(prism.clipboard.Result.failed, clipboardResult(2));
    try std.testing.expectEqual(prism.clipboard.Result.failed, clipboardResult(0xFFFF_FFFF));
}

var ctx_requests: u32 = 0;
var ctx_last: prism.ContextRequest = undefined;

fn ctxHook(_: *prism.Control, req: prism.ContextRequest) bool {
    ctx_requests += 1;
    ctx_last = req;
    return true;
}

test "pointer: the browser's session makes no request from the secondary button; a context kind makes one at its point" {
    var btn = prism.Button.init("go", &.{.{ .verb = .invoke, .handler = actHandler }});
    btn.control.on_context_request = ctxHook;
    var kids = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    try testing.expect(!a.session.router.synth_context);
    const x = btn.control.rect.x + 2;
    const y = btn.control.rect.y + 2;
    ctx_requests = 0;
    _ = a.pointer(.down, x, y, .secondary, .{ .secondary = true }, .{});
    _ = a.pointer(.up, x, y, .secondary, .{}, .{});
    try testing.expectEqual(@as(u32, 0), ctx_requests);
    const r = a.pointer(.context, x, y, .primary, .{}, .{});
    try testing.expect(r.consumed);
    try testing.expectEqual(@as(u32, 1), ctx_requests);
    try testing.expectEqual(prism.ContextRequest.Source.pointer, ctx_last.source);
    try testing.expectEqual(@as(u16, @intCast(x)), ctx_last.x);
    try testing.expectEqual(@as(u16, @intCast(y)), ctx_last.y);
    // The Menu-key chord is a keyboard request on what has focus.
    try testing.expectEqual(Translated.handled, a.translated(prism.Keystroke.key(.context_menu).toWire()));
    try testing.expectEqual(@as(u32, 2), ctx_requests);
    try testing.expectEqual(prism.ContextRequest.Source.keyboard, ctx_last.source);
}

test "translated: a Private Use scalar is text, not a command" {
    var ti = prism.TextInput.init();
    var btn = prism.Button.init("go", &.{});
    var items = [_]*prism.Control{ &ti.control, &btn.control };
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    _ = ring.focus(&ti.control);
    // 0xF003 was Down: focus moved to the Button. As text it stays in the field.
    try testing.expectEqual(Translated.handled, app.translated(0xF003));
    try testing.expect(ring.focused().? == &ti.control);

    var b1 = prism.Button.init("a", &.{});
    var b2 = prism.Button.init("b", &.{});
    var pair = [_]*prism.Control{ &b1.control, &b2.control };
    var root2 = prism.StackPanel.init(&pair);
    var ring2 = prism.FocusRing.init(&pair);
    const app2 = try WebApp.init(testing.allocator, &root2.control, .{ .session = .{ .ring = &ring2 } });
    defer app2.deinit();
    try app2.resize(160, 120, 1000);
    _ = app2.frame(0);
    _ = ring2.focus(&b1.control);
    _ = app2.translated(0xF003);
    try testing.expect(ring2.focused().? == &b1.control);
}

var seen_keystrokes: u32 = 0;

fn countKeystroke(_: *prism.Control, _: prism.Keystroke) bool {
    seen_keystrokes += 1;
    return true;
}

test "translated: what fromWire refuses is rejected" {
    var btn = prism.Button.init("go", &.{});
    btn.control.on_keystroke = countKeystroke;
    var items = [_]*prism.Control{&btn.control};
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    _ = ring.focus(&btn.control);
    seen_keystrokes = 0;
    const refused = [_]u32{ 0x0D, 0x19, 0x7F, 0xD800, 0x110000, 0x8000_1000, 0x8000_00FF, prism.Keystroke.key(.shift_left).toWire() };
    for (refused) |w| try testing.expectEqual(Translated.rejected, app.translated(w));
    try testing.expectEqual(@as(u32, 0), seen_keystrokes);
}

test "translated: Shift+Tab and Shift+F10 arrive as chords" {
    var b1 = prism.Button.init("a", &.{});
    var b2 = prism.Button.init("b", &.{});
    b1.control.on_context_request = ctxHook;
    b2.control.on_context_request = ctxHook;
    var items = [_]*prism.Control{ &b1.control, &b2.control };
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const a = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer a.deinit();
    try a.resize(160, 120, 1000);
    _ = a.frame(0);
    _ = ring.focus(&b2.control);
    try testing.expectEqual(Translated.handled, a.translated(prism.Keystroke.with(.tab, .{ .shift = true }).toWire()));
    try testing.expect(ring.focused().? == &b1.control);
    ctx_requests = 0;
    try testing.expectEqual(Translated.handled, a.translated(prism.Keystroke.with(.f10, .{ .shift = true }).toWire()));
    try testing.expectEqual(@as(u32, 1), ctx_requests);
}

test "translated: an Alt chord a visible control's access key claims is handled; one nothing claims is declined, so the page leaves it to the browser" {
    var save = prism.Button.init("&Save", &.{});
    var other = prism.Button.init("Other", &.{});
    var items = [_]*prism.Control{ &other.control, &save.control };
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    _ = ring.focus(&other.control);
    const alt = prism.Mods{ .alt = true };
    try testing.expectEqual(Translated.declined, app.translated(prism.Keystroke.with(.x, alt).toWire()));
    try testing.expectEqual(Translated.declined, app.translated(prism.Keystroke.with(.digit1, alt).toWire()));
    try testing.expect(ring.focused().? == &other.control); // a declined chord moves nothing
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.with(.s, alt).toWire()));
    try testing.expect(ring.focused().? == &save.control);
    try testing.expectEqual(Translated.handled, app.translated(prism.Keystroke.with(.s, .{ .alt = true, .shift = true }).toWire()));
}

test "mnemonicCues: off removes the mirror's access key and the stream says so on the next frame" {
    var save = prism.Button.init("&Save", &.{});
    var items = [_]*prism.Control{&save.control};
    var root = prism.StackPanel.init(&items);
    var ring = prism.FocusRing.init(&items);
    const app = try WebApp.init(testing.allocator, &root.control, .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.resize(160, 120, 1000);
    _ = app.frame(0);
    const mnemonicOf = struct {
        fn f(a: *WebApp) !u8 {
            var r = prism.mirror_sink.Reader.init(a.mirror()) orelse return error.NoStream;
            while (r.next()) |rec| switch (rec) {
                .open => |o| if (o.ring) return o.mnemonic,
                else => {},
            };
            return error.NoButton;
        }
    }.f;
    try testing.expectEqual(@as(u8, 's'), try mnemonicOf(app));
    app.mnemonicCues(false);
    const fl = app.frame(1);
    try testing.expect(fl.semantic);
    try testing.expectEqual(@as(u8, 0), try mnemonicOf(app));
    app.mnemonicCues(true);
    _ = app.frame(2);
    try testing.expectEqual(@as(u8, 's'), try mnemonicOf(app));
}

fn dark_set() prism.theme.SystemColors {
    return .{ .bg = 0x121212, .fg = 0xEEEEEE, .accent = 0x3584E4, .danger = 0xFF6B6B, .hover = 0x9EB1FF, .border = 0x8E8E8E, .bevel_light = 0x3A3A3A, .bevel_dark = 0x000000, .scheme = .dark };
}

test "systemColors: a page's colours reach the canvas pixels of the system theme; a second push repaints with no layout" {
    var tb = prism.TextBlock.init("hi");
    const app = try WebApp.init(testing.allocator, &tb.control, .{ .session = .{ .theme = prism.theme.system_native } });
    defer app.deinit();
    try app.resize(64, 32, 1000);
    try testing.expect(app.frame(0).painted);
    const corner = (31 * 64 + 63) * 4;
    try testing.expectEqualSlices(u8, &.{ 0xF0, 0xF0, 0xF0, 0xFF }, app.rgba[corner..][0..4]); // the built-in classic set until the page reports
    app.systemColors(dark_set());
    try testing.expect(!tb.control.needs_measure and !tb.control.needs_arrange); // colours only
    try testing.expect(app.frame(1).painted);
    try testing.expectEqualSlices(u8, &.{ 0x12, 0x12, 0x12, 0xFF }, app.rgba[corner..][0..4]);
    var second = dark_set();
    second.bg = 0x201030; // a second push (forced colours, a different scheme) repaints again
    app.systemColors(second);
    try testing.expect(!tb.control.needs_measure and !tb.control.needs_arrange);
    try testing.expect(app.frame(2).painted);
    try testing.expectEqualSlices(u8, &.{ 0x20, 0x10, 0x30, 0xFF }, app.rgba[corner..][0..4]);
    app.systemColors(second); // the same colours again: nothing to repaint
    try testing.expect(!app.frame(3).painted);
}

test "systemColors: a page whose author set a theme does not react" {
    var tb = prism.TextBlock.init("hi");
    const app = try WebApp.init(testing.allocator, &tb.control, .{ .session = .{ .theme = prism.theme.native } });
    defer app.deinit();
    try app.resize(64, 32, 1000);
    _ = app.frame(0);
    const before = try testing.allocator.dupe(u8, app.rgba);
    defer testing.allocator.free(before);
    app.systemColors(dark_set());
    _ = app.frame(1);
    try testing.expectEqualSlices(u8, before, app.rgba);
}
