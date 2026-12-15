//! `DesktopApp` — the desktop window host's core ("desktop-host.md" item 1): `ShellEvent`s in, a `Shell`'s
//! `present` and `setTextInput` out, over a `PixelSession`, stepped by `frame(now)` as `WebApp` is. Platform-free,
//! no dependency but `prism`: the shell (wgz's window, input queue and frame loop) holds no policy and no prism
//! state. Every decision (what a key becomes, when text input is on, what a frame presents, when the host is
//! done) is here, so it is host-tested against a recording `Shell` on every platform.

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

const PixelSession = prism.PixelSession;
const Key = prism.Key;
const KeyAction = prism.KeyAction;
const Mods = prism.Mods;
const Keystroke = prism.Keystroke;
pub const PixelRect = prism.pixel_surface.PixelRect;

/// What the shell reports. Positions are surface pixels (signed: a captured drag leaves the window).
pub const ShellEvent = union(enum) {
    /// The client area in physical pixels and the display scale in thousandths (0 = unknown).
    resize: struct { w: u16, h: u16, scale_milli: u32 = 0 },
    /// One physical key edge. `char` is the character the platform says this press types (the DOM's `key`),
    /// 0 when the shell has none: the core then falls back to the US legend of the key.
    key: struct { key: Key, action: KeyAction, mods: Mods = .{}, char: u21 = 0 },
    /// Committed text (UTF-8, valid for the call): the platform's IME or layout result.
    text: []const u8,
    /// The IME composition in progress (UTF-8, valid for the call); empty text clears it.
    preedit: struct { text: []const u8, cursor: ?prism.PreeditCursor = null },
    /// `button` names the button a `down` or `up` is for (primary when null). A shell that can only report a
    /// button change as a `move` names the button there, and the core makes that button's edge of it from
    /// whether `buttons` (the mask held after the event) holds it.
    pointer: struct { kind: prism.PointerKind, x: i32, y: i32, button: ?prism.MouseButton = null, buttons: prism.MouseButtons = .{} },
    /// A wheel at a position: `line` and `page` deltas in 120ths, `pixel` in surface pixels.
    wheel: struct { x: i32, y: i32, dx: i32 = 0, dy: i32 = 0, unit: prism.WheelUnit = .line },
    /// The window gained or lost the keyboard.
    focus: bool,
    /// The window can be seen. False (minimized, hidden) means the app's tick still runs, but nothing is painted or
    /// presented until it can.
    visible: bool,
    /// The user asked to close the window: the next frame answers `quit`.
    close,
};

/// What the core asks of the platform.
pub const Shell = struct {
    ctx: ?*anyopaque = null,
    /// Show `rect` of `pixels` (`w * h` words `0x00RRGGBB`, row pitch `w`). The rest of the buffer is as the
    /// last present left it.
    presentFn: *const fn (ctx: ?*anyopaque, pixels: []const u32, w: u16, h: u16, rect: PixelRect) void,
    /// Turn the platform's text input (and its IME) on with the candidate window at `caret`, or off (null).
    /// Called only when the answer changes. A null between two rects ends any composition the platform holds.
    setTextInputFn: *const fn (ctx: ?*anyopaque, caret: ?PixelRect) void,
};

pub const Config = struct {
    session: PixelSession.Config = .{},
    /// The bitmap face takes the display's rounded integer scale (an atlas session ignores it).
    scale_bitmap: bool = true,
};

/// What a frame came to: `painted` presented something (the shell's loop answers render), `idle` did not,
/// `quit` ends the loop.
pub const Frame = enum { idle, painted, quit };

/// How the shell's loop is paced between events: `poll` at the display's refresh interval (the program has an
/// `on_tick` to run), `idle` sleeps until an event.
pub const Pacing = enum { poll, idle };

// ── keys ──────────────────────────────────────────────────────────────────────────────────────────

/// What a key is to the translated stream: a key with a legend is a character key (the character it types
/// on a US layout); a key with none (`plain == 0`) is a named key, the same on every layout.
const KeyMap = struct {
    plain: u21 = 0,
    shifted: u21 = 0,
};

/// Every `Key` named: a `Key` added without an entry does not compile.
const key_map = std.enums.EnumArray(Key, KeyMap).init(.{
    .a = .{ .plain = 'a', .shifted = 'A' },
    .b = .{ .plain = 'b', .shifted = 'B' },
    .c = .{ .plain = 'c', .shifted = 'C' },
    .d = .{ .plain = 'd', .shifted = 'D' },
    .e = .{ .plain = 'e', .shifted = 'E' },
    .f = .{ .plain = 'f', .shifted = 'F' },
    .g = .{ .plain = 'g', .shifted = 'G' },
    .h = .{ .plain = 'h', .shifted = 'H' },
    .i = .{ .plain = 'i', .shifted = 'I' },
    .j = .{ .plain = 'j', .shifted = 'J' },
    .k = .{ .plain = 'k', .shifted = 'K' },
    .l = .{ .plain = 'l', .shifted = 'L' },
    .m = .{ .plain = 'm', .shifted = 'M' },
    .n = .{ .plain = 'n', .shifted = 'N' },
    .o = .{ .plain = 'o', .shifted = 'O' },
    .p = .{ .plain = 'p', .shifted = 'P' },
    .q = .{ .plain = 'q', .shifted = 'Q' },
    .r = .{ .plain = 'r', .shifted = 'R' },
    .s = .{ .plain = 's', .shifted = 'S' },
    .t = .{ .plain = 't', .shifted = 'T' },
    .u = .{ .plain = 'u', .shifted = 'U' },
    .v = .{ .plain = 'v', .shifted = 'V' },
    .w = .{ .plain = 'w', .shifted = 'W' },
    .x = .{ .plain = 'x', .shifted = 'X' },
    .y = .{ .plain = 'y', .shifted = 'Y' },
    .z = .{ .plain = 'z', .shifted = 'Z' },
    .digit0 = .{ .plain = '0', .shifted = ')' },
    .digit1 = .{ .plain = '1', .shifted = '!' },
    .digit2 = .{ .plain = '2', .shifted = '@' },
    .digit3 = .{ .plain = '3', .shifted = '#' },
    .digit4 = .{ .plain = '4', .shifted = '$' },
    .digit5 = .{ .plain = '5', .shifted = '%' },
    .digit6 = .{ .plain = '6', .shifted = '^' },
    .digit7 = .{ .plain = '7', .shifted = '&' },
    .digit8 = .{ .plain = '8', .shifted = '*' },
    .digit9 = .{ .plain = '9', .shifted = '(' },
    .backquote = .{ .plain = '`', .shifted = '~' },
    .minus = .{ .plain = '-', .shifted = '_' },
    .equal = .{ .plain = '=', .shifted = '+' },
    .bracket_left = .{ .plain = '[', .shifted = '{' },
    .bracket_right = .{ .plain = ']', .shifted = '}' },
    .backslash = .{ .plain = '\\', .shifted = '|' },
    .semicolon = .{ .plain = ';', .shifted = ':' },
    .quote = .{ .plain = '\'', .shifted = '"' },
    .comma = .{ .plain = ',', .shifted = '<' },
    .period = .{ .plain = '.', .shifted = '>' },
    .slash = .{ .plain = '/', .shifted = '?' },
    .space = .{ .plain = ' ', .shifted = ' ' },
    .enter = .{},
    .tab = .{},
    .backspace = .{},
    .escape = .{},
    .f1 = .{},
    .f2 = .{},
    .f3 = .{},
    .f4 = .{},
    .f5 = .{},
    .f6 = .{},
    .f7 = .{},
    .f8 = .{},
    .f9 = .{},
    .f10 = .{},
    .f11 = .{},
    .f12 = .{},
    .arrow_up = .{},
    .arrow_down = .{},
    .arrow_left = .{},
    .arrow_right = .{},
    .insert = .{},
    .delete = .{},
    .home = .{},
    .end = .{},
    .page_up = .{},
    .page_down = .{},
    .shift_left = .{},
    .shift_right = .{},
    .control_left = .{},
    .control_right = .{},
    .alt_left = .{},
    .alt_right = .{},
    .meta_left = .{},
    .meta_right = .{},
    .caps_lock = .{},
    .numpad0 = .{ .plain = '0', .shifted = '0' },
    .numpad1 = .{ .plain = '1', .shifted = '1' },
    .numpad2 = .{ .plain = '2', .shifted = '2' },
    .numpad3 = .{ .plain = '3', .shifted = '3' },
    .numpad4 = .{ .plain = '4', .shifted = '4' },
    .numpad5 = .{ .plain = '5', .shifted = '5' },
    .numpad6 = .{ .plain = '6', .shifted = '6' },
    .numpad7 = .{ .plain = '7', .shifted = '7' },
    .numpad8 = .{ .plain = '8', .shifted = '8' },
    .numpad9 = .{ .plain = '9', .shifted = '9' },
    .numpad_add = .{ .plain = '+', .shifted = '+' },
    .numpad_subtract = .{ .plain = '-', .shifted = '-' },
    .numpad_multiply = .{ .plain = '*', .shifted = '*' },
    .numpad_divide = .{ .plain = '/', .shifted = '/' },
    .numpad_decimal = .{ .plain = '.', .shifted = '.' },
    .numpad_enter = .{},
    .numpad_equal = .{ .plain = '=', .shifted = '=' },
    .intl_backslash = .{ .plain = '\\', .shifted = '|' },
    .intl_ro = .{},
    .context_menu = .{},
});

/// The letter key a Ctrl chord names, or null when the press names none. The layout's character decides whenever it
/// is an ASCII letter, on whatever physical key (Dvorak Ctrl+S is on the `;` key, AZERTY Ctrl+M on a punctuation key);
/// a printable ASCII character that is not a letter names no letter chord (Dvorak Ctrl+' sits on the physical Q key);
/// with no usable character (none, a control code, a non-Latin layout) the physical key counts when it is a letter.
fn ctrlLetter(key: Key, char: u21) ?Key {
    comptime std.debug.assert(@backingInt(Key.z) - @backingInt(Key.a) == 25);
    const lower = char | 0x20;
    if (char <= 0x7F and lower >= 'a' and lower <= 'z') return @fromBackingInt(@intCast(@backingInt(Key.a) + @as(u8, @intCast(lower - 'a'))));
    if (char >= 0x20 and char <= 0x7E) return null;
    return if (@backingInt(key) <= @backingInt(Key.z)) key else null;
}

/// The letter or digit key an Alt chord names, keyed by the layout's character as `ctrlLetter` is: AZERTY's A key is
/// `q`'s physical key and chords as `a`. A printable ASCII character that is neither letter nor digit names none, and
/// a non-ASCII one is text on Apple (Option's composed character) and the physical key elsewhere (a non-Latin layout); with no character (none, a control
/// code) the physical letter or digit key counts. A non-ASCII character counts the same way unless `apple`.
fn altKey(key: Key, char: u21, apple: bool) ?Key {
    comptime std.debug.assert(@backingInt(Key.digit9) - @backingInt(Key.digit0) == 9);
    // Option's composed character is text on Apple; elsewhere Alt composes nothing, so a non-ASCII character is a non-Latin
    // layout's (Cyrillic, Greek) and the physical letter or digit key names the Latin mnemonic.
    if (char > 0x7E and apple) return null;
    if (char >= 0x20 and char <= 0x7E) {
        if (ctrlLetter(key, char)) |letter| return letter;
        // Only the digit row: Alt+numpad digits are Windows' Alt-codes (Alt+0233), no access key.
        const dk = @backingInt(key);
        if (char >= '0' and char <= '9' and dk >= @backingInt(Key.digit0) and dk <= @backingInt(Key.digit9)) return @fromBackingInt(@intCast(@backingInt(Key.digit0) + @as(u8, @intCast(char - '0'))));
        return null;
    }
    const k = @backingInt(key);
    return if (k <= @backingInt(Key.z) or (k >= @backingInt(Key.digit0) and k <= @backingInt(Key.digit9))) key else null;
}

/// The `Keystroke` for one unconsumed key `down` or `repeat`, or null when it has none. A key without a legend
/// is a named key and translates as a chord with its modifiers, in a text field too (Enter, Tab, Escape,
/// Backspace, the arrows, Home/End, PgUp/PgDn, Insert, Delete, F1..F12, the Menu key; `numpad_enter` is
/// `enter`; a modifier or lock key is null). Ctrl alone with a letter is that chord, never a control code.
/// Anything else is text: the platform's `char` when it reported a text scalar, else the key's US legend; but
/// not while a text control is focused (`text_focused`), where text enters once, as committed text, and not
/// under Ctrl or Meta, which make a chord rather than text (AltGr reads as Ctrl+Alt and keeps the
/// character the platform reported). Alt (with or without Shift) and no Ctrl or Meta, with an ASCII letter or digit
/// (`altKey`), is a chord, in a text field too: the mnemonic router's access key. A non-ASCII Alt character is the physical
/// key's chord on a non-Apple host (a Cyrillic or Greek layout reaches the Latin mnemonic) and text on macOS (Option's
/// composed one); any other Alt character is text.
pub fn translate(key: Key, mods: Mods, char: u21, text_focused: bool) ?Keystroke {
    return translateFor(builtin.os.tag == .macos, key, mods, char, text_focused);
}

/// `translate` for a platform: `apple` is where Option composes text (macOS), known to the host from its build target.
pub fn translateFor(apple: bool, key: Key, mods: Mods, char: u21, text_focused: bool) ?Keystroke {
    const m = key_map.get(key);
    if (m.plain == 0) return Keystroke.fromKey(key, mods);
    if (mods.eql(.{ .ctrl = true })) {
        if (ctrlLetter(key, char)) |letter| return Keystroke.with(letter, mods);
    }
    if (mods.alt and !mods.ctrl and !mods.meta) {
        if (altKey(key, char, apple)) |k| return Keystroke.with(k, mods);
        // An Alt+numpad digit is a Windows Alt-code's digit: neither an access key nor text.
        const nk = @backingInt(key);
        if (nk >= @backingInt(Key.numpad0) and nk <= @backingInt(Key.numpad9)) return null;
    }
    if (text_focused) return null;
    if (mods.meta or (mods.ctrl and !mods.alt)) return null;
    if (prism.isTextScalar(char)) return .{ .text = char };
    if (mods.ctrl or mods.alt) return null;
    const legend = if (mods.shift) m.shifted else m.plain;
    return if (legend == 0) null else .{ .text = legend };
}

// ── the app ───────────────────────────────────────────────────────────────────────────────────────

pub const DesktopApp = struct {
    alloc: std.mem.Allocator,
    session: *PixelSession,
    shell: Shell,
    scale_bitmap: bool,
    w: u16 = 0,
    h: u16 = 0,
    /// A close request arrived. It is also the default `quit_requested` target.
    closing: bool = false,
    visible: bool = true,
    /// The surface must be shown whole at the next frame whatever the session paints.
    owed: bool = false,
    /// The modifiers of the last key event: a pointer event carries none, and a wheel or a click's chord needs them.
    mods: Mods = .{},
    /// What the shell was last told about text input.
    caret: ?PixelRect = null,
    /// The control that was focused at the last text-input sync, compared by address only.
    text_target: ?*prism.Control = null,
    /// The host's IME has a composition in progress that a control is drawing.
    composing: bool = false,

    pub fn init(alloc: std.mem.Allocator, root: *prism.Control, shell: Shell, cfg: Config) !*DesktopApp {
        const self = try alloc.create(DesktopApp);
        errdefer alloc.destroy(self);
        self.* = .{
            .alloc = alloc,
            .session = undefined,
            .shell = shell,
            .scale_bitmap = cfg.scale_bitmap,
        };
        var sc = cfg.session;
        if (sc.quit_requested == null) sc.quit_requested = &self.closing;
        self.session = try PixelSession.init(alloc, root, sc);
        return self;
    }

    pub fn deinit(self: *DesktopApp) void {
        self.session.deinit();
        self.alloc.destroy(self);
    }

    /// How the shell's loop waits between frames.
    pub fn pacing(self: *const DesktopApp) Pacing {
        return if (self.session.cfg.on_tick != null or self.session.repeating()) .poll else .idle; // a held press is repeated by the frame
    }

    /// One event from the shell. Only a resize can fail (the new buffer); the old one then stays.
    pub fn event(self: *DesktopApp, ev: ShellEvent) !void {
        switch (ev) {
            .resize => |r| {
                try self.session.resizeScaled(r.w, r.h, r.scale_milli, self.scale_bitmap);
                self.w = r.w;
                self.h = r.h;
            },
            .key => |k| self.keyEvent(k.key, k.action, k.mods, k.char),
            .text => |s| _ = self.session.text(s),
            .preedit => |p| self.composing = self.session.preedit(p.text, p.cursor) and p.text.len > 0,
            .pointer => |p| self.pointerEvent(p.kind, p.x, p.y, p.button, p.buttons),
            .wheel => |w| _ = self.session.wheelReported(w.x, w.y, w.dx, w.dy, w.unit, self.mods),
            .focus => |f| self.session.hostFocus(f),
            .visible => |v| {
                if (v and !self.visible) { // the surface is unknown after a hide, and nothing was painted into the buffer meanwhile
                    self.owed = true;
                    self.session.repaintAll();
                }
                self.visible = v;
            },
            .close => self.closing = true,
        }
    }

    fn keyEvent(self: *DesktopApp, key: Key, action: KeyAction, mods: Mods, char: u21) void {
        self.mods = mods;
        const consumed = self.session.keyEdge(.{ .key = key, .action = action, .mods = mods });
        if (consumed or action == .up) return;
        // An Escape nothing claims does nothing here: a window is closed by its close request.
        const ks = translate(key, mods, char, self.session.textFocused()) orelse return;
        _ = self.session.key(ks);
    }

    fn pointerEvent(self: *DesktopApp, kind: prism.PointerKind, x: i32, y: i32, button: ?prism.MouseButton, buttons: prism.MouseButtons) void {
        const b = button orelse .primary;
        // A button change reported as a move is that button's edge, down when the mask holds it after.
        const k: prism.PointerKind = if (kind == .move and button != null) (if (buttons.has(b)) .down else .up) else kind;
        _ = self.session.pointerReported(k, x, y, b, buttons, self.mods);
    }

    /// `frame`, then what the host owes after it: a focus move committed a composition into its old field, so the host's IME
    /// is told to discard what it still holds (`host.cancelComposition()`). The core's null-then-rect text-input toggle
    /// cancels it on a host whose IME drops its composition when text input goes off; this call is for one that does not.
    pub fn frameFor(self: *DesktopApp, now: prism.Instant, host: anytype) Frame {
        const out = self.frame(now);
        if (self.session.takeCompositionCancel()) host.cancelComposition();
        return out;
    }

    /// One frame at the shell's monotonic `now`: the session's frame (tick, quit check, gate, paint), then the
    /// present: the damage rect of a painted frame, the whole surface when one is owed (the window
    /// shown again), nothing for an idle one, and while hidden only the app's tick and quit check.
    pub fn frame(self: *DesktopApp, now: prism.Instant) Frame {
        if (self.closing) return .quit;
        if (!self.visible) return switch (self.session.tickOnly(now)) { // the app's tick and quit still run: no paint, no present
            .quit => .quit,
            else => .idle,
        };
        var out: Frame = .idle;
        switch (self.session.frame(now)) {
            .quit => return .quit,
            .idle => {},
            .painted => out = .painted,
        }
        const whole = PixelRect{ .w = self.w, .h = self.h };
        if (self.owed) {
            self.present(whole);
            self.owed = false;
            out = .painted;
        } else if (out == .painted) {
            self.present(self.session.damage());
        }
        self.syncTextInput();
        return out;
    }

    fn present(self: *DesktopApp, rect: PixelRect) void {
        if (rect.w == 0 or rect.h == 0 or self.w == 0 or self.h == 0) return;
        self.shell.presentFn(self.shell.ctx, self.session.pixels(), self.w, self.h, rect);
    }

    /// Tell the shell where the caret is while a text control is focused, and that there is none otherwise. A focus
    /// move during a composition turns text input off first, so the platform ends the composition it holds, then on
    /// at the new caret.
    fn syncTextInput(self: *DesktopApp) void {
        const now = self.session.textAnchor();
        const target = if (self.session.cfg.ring) |r| r.focused() else null;
        const moved = self.composing and target != self.text_target;
        self.text_target = target;
        if (moved) {
            self.composing = false;
            self.caret = null;
            self.shell.setTextInputFn(self.shell.ctx, null);
        }
        if (std.meta.eql(now, self.caret)) return;
        self.caret = now;
        self.shell.setTextInputFn(self.shell.ctx, now);
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

const Rec = struct {
    presents: [32]PixelRect = undefined,
    n_present: usize = 0,
    inputs: [32]?PixelRect = undefined,
    n_input: usize = 0,

    fn shell(self: *Rec) Shell {
        return .{ .ctx = self, .presentFn = onPresent, .setTextInputFn = onInput };
    }
    fn onPresent(ctx: ?*anyopaque, _: []const u32, _: u16, _: u16, rect: PixelRect) void {
        const self: *Rec = @ptrCast(@alignCast(ctx.?));
        self.presents[self.n_present] = rect;
        self.n_present += 1;
    }
    fn onInput(ctx: ?*anyopaque, caret: ?PixelRect) void {
        const self: *Rec = @ptrCast(@alignCast(ctx.?));
        self.inputs[self.n_input] = caret;
        self.n_input += 1;
    }
    fn last(self: *const Rec) PixelRect {
        return self.presents[self.n_present - 1];
    }
};

var edge_downs: u32 = 0;
var edge_ups: u32 = 0;
var invokes: u32 = 0;
var ticks: u32 = 0;

fn onEdge(_: *prism.Control, edge: prism.KeyEdge) bool {
    if (edge.key != .arrow_left) return false;
    switch (edge.action) {
        .down => edge_downs += 1,
        .up => edge_ups += 1,
        .repeat => {},
    }
    return true;
}

fn onInvoke(_: *prism.Control, _: ?*anyopaque) void {
    invokes += 1;
}

fn onTick(_: ?*anyopaque, _: prism.Tick) void {
    ticks += 1;
}

const invoke_actions = [_]prism.Action{.{ .verb = .invoke, .handler = onInvoke }};

const Fixture = struct {
    rec: Rec = .{},
    ti: prism.TextInput,
    btn: prism.Button,
    img: prism.Image,
    items: [3]*prism.Control,
    ring: prism.FocusRing,
    stack_kids: [3]*prism.Control,
    stack: prism.StackPanel,
    app: *DesktopApp = undefined,

    fn setup(self: *Fixture, extra: PixelSession.Config) !void {
        edge_downs = 0;
        edge_ups = 0;
        invokes = 0;
        ticks = 0;
        self.* = .{
            .ti = prism.TextInput.init(),
            .btn = prism.Button.init("go", &invoke_actions),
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
        self.app = try DesktopApp.init(testing.allocator, &self.stack.control, self.rec.shell(), .{ .session = sc });
        try self.app.event(.{ .resize = .{ .w = 160, .h = 120, .scale_milli = 1000 } });
    }

    fn deinit(self: *Fixture) void {
        self.app.deinit();
    }

    fn at(n: u64) prism.Instant {
        return prism.Instant.fromMicros(n * 1000);
    }

    /// The middle of a control in surface pixels.
    fn centerOf(self: *Fixture, c: *const prism.Control) struct { x: i32, y: i32 } {
        const r = c.rect;
        const scale = self.app.session.surfaceScale();
        return .{ .x = (@as(i32, r.x) + r.w / 2) * @as(i32, @intCast(scale.w)), .y = (@as(i32, r.y) + r.h / 2) * @as(i32, @intCast(scale.h)) };
    }
};

fn press(app: *DesktopApp, key: Key, mods: Mods, char: u21) !void {
    try app.event(.{ .key = .{ .key = key, .action = .down, .mods = mods, .char = char } });
    try app.event(.{ .key = .{ .key = key, .action = .up, .mods = mods } });
}

test "present: the first frame shows the whole surface, an idle one nothing, an Image-only one its damage rect" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    try testing.expectEqual(Frame.painted, fx.app.frame(Fixture.at(0)));
    try testing.expectEqual(@as(usize, 1), fx.rec.n_present);
    try testing.expectEqual(PixelRect{ .w = 160, .h = 120 }, fx.rec.last());
    // Idle: nothing to paint, nothing presented.
    try testing.expectEqual(Frame.idle, fx.app.frame(Fixture.at(1)));
    try testing.expectEqual(@as(usize, 1), fx.rec.n_present);
    // The Image alone repaints: its damage rect, which covers the Image and is not the surface.
    fx.img.control.invalidate(.visual);
    try testing.expectEqual(Frame.painted, fx.app.frame(Fixture.at(2)));
    try testing.expectEqual(@as(usize, 2), fx.rec.n_present);
    const d = fx.rec.last();
    try testing.expect(d.w > 0 and d.h > 0 and d.h < 120);
    try testing.expectEqual(fx.app.session.damage(), d);
}

test "present: hidden has no frames and showing owes the whole surface, with no repaint" {
    var fx: Fixture = undefined;
    try fx.setup(.{ .on_tick = onTick });
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    const before = fx.app.session.damage();
    const n = fx.rec.n_present;
    // Hidden: the tick runs, nothing is painted or presented, even with a repaint due; a close still quits.
    try fx.app.event(.{ .visible = false });
    const t = ticks;
    fx.img.control.invalidate(.visual);
    try testing.expectEqual(Frame.idle, fx.app.frame(Fixture.at(3)));
    try testing.expectEqual(t + 1, ticks);
    try testing.expectEqual(before, fx.app.session.damage()); // nothing painted
    try testing.expectEqual(n, fx.rec.n_present);
    try fx.app.event(.{ .visible = true });
    try testing.expectEqual(Frame.painted, fx.app.frame(Fixture.at(4)));
    try testing.expectEqual(PixelRect{ .w = 160, .h = 120 }, fx.rec.last());
}

test "hidden: a close request still quits, and the app's tick keeps running" {
    var fx: Fixture = undefined;
    try fx.setup(.{ .on_tick = onTick });
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    try fx.app.event(.{ .visible = false });
    const t = ticks;
    _ = fx.app.frame(Fixture.at(1));
    _ = fx.app.frame(Fixture.at(2));
    try testing.expectEqual(t + 2, ticks);
    try fx.app.event(.close);
    try testing.expectEqual(Frame.quit, fx.app.frame(Fixture.at(3)));
}

test "key: a down reaches the focused control's on_key_edge and is not translated" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    _ = fx.ring.focus(&fx.img.control);
    try fx.app.event(.{ .key = .{ .key = .arrow_left, .action = .down } });
    try testing.expectEqual(@as(u32, 1), edge_downs);
    try fx.app.event(.{ .key = .{ .key = .arrow_left, .action = .up } });
    try testing.expectEqual(@as(u32, 1), edge_ups);
}

test "text: with a TextInput focused a commit inserts once and the same key's down is not translated; command keys still are" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.ti.control);
    _ = fx.app.frame(Fixture.at(0));
    try press(fx.app, .a, .{}, 'a');
    try testing.expectEqualStrings("", fx.ti.slice());
    try fx.app.event(.{ .text = "a" });
    try testing.expectEqualStrings("a", fx.ti.slice());
    try fx.app.event(.{ .text = "\xE3\x81\x82" });
    try testing.expectEqualStrings("a\xE3\x81\x82", fx.ti.slice());
    try press(fx.app, .backspace, .{}, 0); // a command: Backspace deletes the scalar
    try testing.expectEqualStrings("a", fx.ti.slice());
    try press(fx.app, .a, .{ .ctrl = true }, 0); // a chord is never text
    try testing.expectEqualStrings("a", fx.ti.slice());
}

test "text: with a Button focused a key is translated, from the reported character, else from the US legend" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.btn.control);
    _ = fx.app.frame(Fixture.at(0));
    try press(fx.app, .space, .{}, 0); // no character: the legend of Space activates
    try testing.expectEqual(@as(u32, 1), invokes);
    try press(fx.app, .a, .{}, ' '); // this layout's A types a space: the reported character wins
    try testing.expectEqual(@as(u32, 2), invokes);
    try press(fx.app, .space, .{}, 'x'); // and this layout's Space types an x: it does not activate
    try testing.expectEqual(@as(u32, 2), invokes);
    try press(fx.app, .enter, .{}, 0);
    try testing.expectEqual(@as(u32, 3), invokes);
}

test "Ctrl+M does not activate a focused Button; Ctrl+I/J do not either" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.btn.control);
    _ = fx.app.frame(Fixture.at(0));
    try press(fx.app, .m, .{ .ctrl = true }, 0);
    try press(fx.app, .i, .{ .ctrl = true }, 0);
    try press(fx.app, .j, .{ .ctrl = true }, 0);
    try testing.expectEqual(@as(u32, 0), invokes);
    try testing.expect(fx.ring.focused().? == &fx.btn.control); // Ctrl+I is not Tab either
    try press(fx.app, .enter, .{}, 0);
    try testing.expectEqual(@as(u32, 1), invokes);
}

test "Ctrl+H does not delete in a focused TextInput" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.ti.control);
    _ = fx.app.frame(Fixture.at(0));
    try fx.app.event(.{ .text = "ab" });
    try press(fx.app, .h, .{ .ctrl = true }, 0);
    try testing.expectEqualStrings("ab", fx.ti.slice());
    try press(fx.app, .backspace, .{}, 0);
    try testing.expectEqualStrings("a", fx.ti.slice());
}

test "setTextInput: the caret rect while a text control is focused, null after, and only on a change" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.btn.control);
    _ = fx.app.frame(Fixture.at(0));
    try testing.expectEqual(@as(usize, 0), fx.rec.n_input); // never on, never told
    _ = fx.ring.focus(&fx.ti.control);
    fx.ti.control.invalidate(.visual);
    _ = fx.app.frame(Fixture.at(1));
    try testing.expectEqual(@as(usize, 1), fx.rec.n_input);
    const c = fx.rec.inputs[0].?;
    try testing.expect(c.w > 0 and c.h > 0);
    try testing.expectEqual(fx.app.session.textAnchor().?, c);
    _ = fx.app.frame(Fixture.at(2));
    try testing.expectEqual(@as(usize, 1), fx.rec.n_input);
    _ = fx.ring.focus(&fx.img.control);
    _ = fx.app.frame(Fixture.at(3));
    try testing.expectEqual(@as(usize, 2), fx.rec.n_input);
    try testing.expectEqual(@as(?PixelRect, null), fx.rec.inputs[1]);
}

test "preedit event reaches the focused TextInput and a commit replaces it" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.ti.control);
    _ = fx.app.frame(Fixture.at(0));
    try fx.app.event(.{ .preedit = .{ .text = "\xE3\x81\xAB" } });
    try testing.expectEqualStrings("\xE3\x81\xAB", fx.ti.preedit.slice());
    try testing.expectEqualStrings("", fx.ti.slice());
    try testing.expect(fx.app.composing);
    try fx.app.event(.{ .preedit = .{ .text = "" } });
    try fx.app.event(.{ .text = "\xE6\x97\xA5" });
    try testing.expect(!fx.ti.preedit.active());
    try testing.expectEqualStrings("\xE6\x97\xA5", fx.ti.slice());
    try testing.expect(!fx.app.composing);
}

test "a focus move during a composition turns text input off, then on at the new caret" {
    var a = prism.TextInput.init();
    var b = prism.TextInput.init();
    var items = [_]*prism.Control{ &a.control, &b.control };
    var ring = prism.FocusRing.init(&items);
    var kids = items;
    var stack = prism.StackPanel.init(&kids);
    var rec: Rec = .{};
    const app = try DesktopApp.init(testing.allocator, &stack.control, rec.shell(), .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.event(.{ .resize = .{ .w = 160, .h = 120, .scale_milli = 1000 } });
    _ = ring.focus(&a.control);
    _ = app.frame(Fixture.at(0));
    try testing.expectEqual(@as(usize, 1), rec.n_input);
    try app.event(.{ .preedit = .{ .text = "\xE3\x81\xAB" } });
    _ = ring.focus(&b.control);
    _ = app.frame(Fixture.at(1));
    try testing.expectEqual(@as(usize, 3), rec.n_input);
    try testing.expectEqual(@as(?PixelRect, null), rec.inputs[1]);
    try testing.expectEqual(app.session.textAnchor().?, rec.inputs[2].?);
    try testing.expect(!app.composing);
    // Without a composition a focus move is one call, as before.
    _ = ring.focus(&a.control);
    _ = app.frame(Fixture.at(2));
    try testing.expectEqual(@as(usize, 4), rec.n_input);
    try testing.expect(rec.inputs[3] != null);
}

/// A host whose IME keeps its composition when text input goes off (setTextInput is a record, nothing more): only
/// `cancelComposition` clears it.
const StubbornIme = struct {
    held: bool = false,
    cancels: u32 = 0,
    fn cancelComposition(self: *StubbornIme) void {
        self.held = false;
        self.cancels += 1;
    }
};

test "frameFor: a focus move during a composition tells a host whose IME does not toggle to discard it" {
    var a = prism.TextInput.init();
    var b = prism.TextInput.init();
    var items = [_]*prism.Control{ &a.control, &b.control };
    var ring = prism.FocusRing.init(&items);
    var kids = items;
    var stack = prism.StackPanel.init(&kids);
    var rec: Rec = .{};
    var ime: StubbornIme = .{};
    const app = try DesktopApp.init(testing.allocator, &stack.control, rec.shell(), .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.event(.{ .resize = .{ .w = 160, .h = 120, .scale_milli = 1000 } });
    _ = ring.focus(&a.control);
    _ = app.frameFor(Fixture.at(0), &ime);
    try app.event(.{ .preedit = .{ .text = "\xE3\x81\xAB" } });
    ime.held = true; // the IME's side of the same composition
    _ = ring.focus(&b.control);
    _ = app.frameFor(Fixture.at(1), &ime);
    try testing.expect(!ime.held);
    try testing.expectEqual(@as(u32, 1), ime.cancels);
    try testing.expectEqualStrings("\xE3\x81\xAB", a.slice()); // committed into the field it was composed in
    try testing.expectEqualStrings("", b.slice());
    // No composition, no cancel.
    _ = ring.focus(&a.control);
    _ = app.frameFor(Fixture.at(2), &ime);
    try testing.expectEqual(@as(u32, 1), ime.cancels);
}

test "preedit with no text control focused changes nothing and does not set composing" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.ring.focus(&fx.btn.control);
    _ = fx.app.frame(Fixture.at(0));
    try fx.app.event(.{ .preedit = .{ .text = "\xE3\x81\xAB" } });
    try testing.expect(!fx.app.composing);
    _ = fx.ring.focus(&fx.ti.control);
    _ = fx.app.frame(Fixture.at(1));
    try testing.expect(!fx.ti.preedit.active());
    try testing.expectEqual(@as(usize, 1), fx.rec.n_input); // the rect only: no off-then-on
    try testing.expect(fx.rec.inputs[0] != null);
}

test "resize: a scale of 2000 doubles the cell size" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    const h1 = fx.app.session.metrics.line_height;
    try fx.app.event(.{ .resize = .{ .w = 160, .h = 120, .scale_milli = 2000 } });
    try testing.expectEqual(h1 * 2, fx.app.session.metrics.line_height);
    try testing.expectEqual(@as(u16, 160), fx.app.w);
}

test "close: a request makes the next frame quit, and it paints nothing" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    const n = fx.rec.n_present;
    fx.img.control.invalidate(.visual);
    try fx.app.event(.close);
    try testing.expectEqual(Frame.quit, fx.app.frame(Fixture.at(1)));
    try testing.expectEqual(n, fx.rec.n_present);
}

test "pacing: poll with an on_tick, idle without" {
    var a: Fixture = undefined;
    try a.setup(.{});
    defer a.deinit();
    try testing.expectEqual(Pacing.idle, a.app.pacing());
    var b: Fixture = undefined;
    try b.setup(.{ .on_tick = onTick });
    defer b.deinit();
    try testing.expectEqual(Pacing.poll, b.app.pacing());
    _ = b.app.frame(Fixture.at(0));
    try testing.expectEqual(@as(u32, 1), ticks);
}

test "focus: losing it after a down delivers exactly one up" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    _ = fx.ring.focus(&fx.img.control);
    try fx.app.event(.{ .key = .{ .key = .arrow_left, .action = .down } });
    try testing.expectEqual(@as(u32, 0), edge_ups);
    try fx.app.event(.{ .focus = false });
    try testing.expectEqual(@as(u32, 1), edge_ups);
    try fx.app.event(.{ .focus = false });
    try testing.expectEqual(@as(u32, 1), edge_ups);
}

test "pointer: a button change reported as a move is that button's edge" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    const p = fx.centerOf(&fx.btn.control);
    try fx.app.event(.{ .pointer = .{ .kind = .move, .x = p.x, .y = p.y } });
    try testing.expectEqual(@as(u32, 0), invokes);
    // The shell names the primary button on a move with the mask now holding it: a press.
    try fx.app.event(.{ .pointer = .{ .kind = .move, .x = p.x, .y = p.y, .button = .primary, .buttons = .{ .primary = true } } });
    try testing.expectEqual(@as(u32, 0), invokes); // a click completes on the release
    try testing.expect(fx.app.session.router.buttons.has(.primary));
    // Naming it again with the mask clear: the release, which clicks.
    try fx.app.event(.{ .pointer = .{ .kind = .move, .x = p.x, .y = p.y, .button = .primary } });
    try testing.expect(!fx.app.session.router.buttons.has(.primary));
    try testing.expectEqual(@as(u32, 1), invokes);
    // A real down and up pair does the same.
    try fx.app.event(.{ .pointer = .{ .kind = .down, .x = p.x, .y = p.y, .buttons = .{ .primary = true } } });
    try fx.app.event(.{ .pointer = .{ .kind = .up, .x = p.x, .y = p.y } });
    try testing.expectEqual(@as(u32, 2), invokes);
}

test "translate: named keys are chords, characters follow the reported one then the US legend" {
    const none = Mods{};
    const shift = Mods{ .shift = true };
    const ctrl = Mods{ .ctrl = true };
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.enter)), translate(.enter, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.enter)), translate(.numpad_enter, none, 0, true)); // named keys translate in a text field too
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.tab)), translate(.tab, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.tab, shift)), translate(.tab, shift, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.escape)), translate(.escape, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.backspace)), translate(.backspace, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.arrow_left)), translate(.arrow_left, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.arrow_left, shift)), translate(.arrow_left, shift, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.end, shift)), translate(.end, shift, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.page_down)), translate(.page_down, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.arrow_up, shift)), translate(.arrow_up, shift, 0, false));
    // The Menu key and Shift+F10 are chords; routing reads them as the context request.
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.context_menu)), translate(.context_menu, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.f10, shift)), translate(.f10, shift, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.f10)), translate(.f10, none, 0, false));
    // Ctrl with a letter is that chord, whatever the layout says the key types.
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.q, ctrl)), translate(.a, ctrl, 'q', false)); // AZERTY
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.c, ctrl)), translate(.i, ctrl, 'c', false)); // Dvorak
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.c, ctrl)), translate(.i, ctrl, 'C', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, ctrl)), translate(.a, ctrl, 0x444, false)); // Cyrillic: physical key
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.c, ctrl)), translate(.c, ctrl, 0, true));
    try testing.expectEqual(@as(?Keystroke, null), translate(.c, .{ .ctrl = true, .shift = true }, 0, false));
    try testing.expectEqual(@as(?Keystroke, null), translate(.digit1, ctrl, '1', false));
    // Characters: reported, else legend, never in a text field, never for a chord.
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('z')), translate(.y, none, 'z', false)); // a QWERTZ layout's Y key
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('y')), translate(.y, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('Y')), translate(.y, shift, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('!')), translate(.digit1, shift, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('7')), translate(.numpad7, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char(0xE9)), translate(.semicolon, none, 0xE9, false));
    try testing.expectEqual(@as(?Keystroke, null), translate(.a, none, 'a', true));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, .{ .alt = true })), translate(.a, .{ .alt = true }, 0, false));
    try testing.expectEqual(@as(?Keystroke, null), translate(.a, .{ .meta = true }, 'a', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('@')), translate(.q, .{ .ctrl = true, .alt = true }, '@', false)); // AltGr
    try testing.expectEqual(@as(?Keystroke, null), translate(.shift_left, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.f1)), translate(.f1, none, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.key(.delete)), translate(.delete, none, 0, false));
    // A reported control character is not text; a Private Use character is.
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('a')), translate(.a, none, 0x0D, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char(0xF004)), translate(.a, none, 0xF004, false));
}

fn modsOf(letters: []const u8) Mods {
    var m = Mods{};
    for (letters) |ch| switch (ch) {
        's' => m.shift = true,
        'c' => m.ctrl = true,
        'a' => m.alt = true,
        'm' => m.meta = true,
        else => unreachable,
    };
    return m;
}

// The table the page's `translateKey` runs too (tools/web-harness.mjs): the two translators cannot drift apart.
test "translate: every case of the shared key table (key_cases.json, also run through the page's translateKey)" {
    const web_core = @import("web_core.zig"); // only for the page's key codes
    const Case = struct {
        name: []const u8,
        host: struct { key: []const u8, mods: []const u8, char: u21, text_focused: bool, apple: bool = false },
        /// A reason the host deliberately produces nothing where the page produces `expect`.
        host_declines: ?[]const u8 = null,
        expect: ?struct { text: ?u21 = null, chord: ?[]const u8 = null, dom: ?[]const u8 = null, mods: []const u8 = "", context: ?bool = null },
    };
    const parsed = try std.json.parseFromSlice(struct { cases: []const Case }, testing.allocator, @embedFile("key_cases.json"), .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try testing.expect(parsed.value.cases.len > 20);
    for (parsed.value.cases) |c| {
        errdefer std.debug.print("key_cases.json: case \"{s}\"\n", .{c.name});
        const key = std.meta.stringToEnum(Key, c.host.key) orelse return error.UnknownKeyName;
        const got = translateFor(c.host.apple, key, modsOf(c.host.mods), c.host.char, c.host.text_focused);
        const e = c.expect orelse {
            try testing.expectEqual(@as(?Keystroke, null), got);
            continue;
        };
        // A non-null expectation names text, a chord or a context answer: an empty one would assert nothing.
        if (e.text == null and e.chord == null and e.context == null) return error.EmptyExpectation;
        if (e.chord) |name| { // the page's code for the chord is the one its module's table names for that key
            const ck = std.meta.stringToEnum(Key, name) orelse return error.UnknownKeyName;
            try testing.expectEqualStrings(web_core.keyCode(@backingInt(ck)), e.dom orelse return error.ChordWithoutDom);
        }
        if (c.host_declines != null) {
            try testing.expectEqual(@as(?Keystroke, null), got);
            continue;
        }
        if (e.text) |cp| try testing.expectEqual(@as(?Keystroke, Keystroke.char(cp)), got);
        if (e.chord) |name| {
            const ck = std.meta.stringToEnum(Key, name) orelse return error.UnknownKeyName;
            try testing.expectEqual(@as(?Keystroke, Keystroke.with(ck, modsOf(e.mods))), got);
        }
        if (e.context) |want| try testing.expectEqual(want, got != null and got.?.isContextRequest());
    }
}

test "translate: a Ctrl chord's letter is the layout's character, whatever the physical key" {
    const ctrl = Mods{ .ctrl = true };
    // Dvorak: S, Z, W and V sit on the physical ; / , and . keys; AZERTY's M on ;.
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.s, ctrl)), translate(.semicolon, ctrl, 's', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.z, ctrl)), translate(.slash, ctrl, 'z', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.w, ctrl)), translate(.comma, ctrl, 'w', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.v, ctrl)), translate(.period, ctrl, 'v', true));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.m, ctrl)), translate(.semicolon, ctrl, 'M', false));
    // Dvorak's physical Q key types ': a punctuation chord is no letter chord, not Ctrl+Q.
    try testing.expectEqual(@as(?Keystroke, null), translate(.q, ctrl, '\'', false));
    // No usable character (a control code) or a non-Latin one: the physical letter key.
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.q, ctrl)), translate(.q, ctrl, 0x11, false));
    try testing.expectEqual(@as(?Keystroke, null), translate(.semicolon, ctrl, 0, false));
}

test "translate: a Private Use character the platform reports is text" {
    try testing.expectEqual(@as(u21, 0xF004), translate(.a, .{}, 0xF004, false).?.text);
    try testing.expectEqual(@as(u21, 0xE0A0), translate(.a, .{}, 0xE0A0, false).?.text);
}

test "translate: Ctrl with a letter is that chord, never a control code" {
    inline for (.{ .y, .m, .i, .h, .j }) |k| {
        const ks = translate(k, .{ .ctrl = true }, 0, false).?;
        try testing.expectEqual(Keystroke.with(k, .{ .ctrl = true }), ks);
        try testing.expect(!ks.isArrow());
        try testing.expect(!std.meta.eql(ks, Keystroke.key(.tab)));
        try testing.expect(!std.meta.eql(ks, Keystroke.key(.enter)));
        try testing.expect(!std.meta.eql(ks, Keystroke.key(.backspace)));
    }
}

test "translate: named keys carry their modifiers" {
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.arrow_right, .{ .ctrl = true })), translate(.arrow_right, .{ .ctrl = true }, 0, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.enter, .{ .alt = true })), translate(.enter, .{ .alt = true }, 0, true));
}

test "Ctrl+Y does not move focus" {
    var rec: Rec = .{};
    var b1 = prism.Button.init("one", &invoke_actions);
    var b2 = prism.Button.init("two", &invoke_actions);
    var items = [_]*prism.Control{ &b1.control, &b2.control };
    var ring = prism.FocusRing.init(&items);
    var kids = items;
    var stack = prism.StackPanel.init(&kids);
    const app = try DesktopApp.init(testing.allocator, &stack.control, rec.shell(), .{ .session = .{ .ring = &ring } });
    defer app.deinit();
    try app.event(.{ .resize = .{ .w = 160, .h = 120, .scale_milli = 1000 } });
    _ = ring.focus(&b1.control);
    _ = app.frame(Fixture.at(0));
    try press(app, .y, .{ .ctrl = true }, 0);
    try testing.expect(ring.focused().? == &b1.control);
}

test "key_map: a key is named or a character, never both, and every letter and digit has a legend" {
    for (0..Key.count) |i| {
        const k: Key = @fromBackingInt(@intCast(i));
        const m = key_map.get(k);
        if (m.plain == 0) try testing.expect(m.shifted == 0);
        if (m.plain != 0) try testing.expect(m.shifted != 0);
    }
    inline for (.{ .a, .m, .z, .digit0, .digit9, .space, .numpad0, .slash }) |k| try testing.expect(key_map.get(k).plain != 0);
}

test "translate: Alt (+Shift) with an ASCII letter or digit is the chord, keyed by the layout's character; AltGr and Option stay text" {
    const alt = Mods{ .alt = true };
    const alt_shift = Mods{ .alt = true, .shift = true };
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt)), translate(.a, alt, 'a', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt_shift)), translate(.a, alt_shift, 'A', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt)), translate(.a, alt, 'a', true)); // in a text field too
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt)), translate(.q, alt, 'a', false)); // AZERTY: the A character sits on the physical Q key
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.s, alt)), translate(.semicolon, alt, 's', false)); // Dvorak
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.digit7, alt)), translate(.digit7, alt, '7', false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.digit1, alt)), translate(.digit1, alt, 0, false)); // no character: the physical key
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt)), translate(.a, alt, 0, false)); // no character: the physical key
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('&')), translate(.digit1, alt, '&', false)); // AZERTY's unshifted 1 key types '&': no chord
    try testing.expectEqual(@as(?Keystroke, Keystroke.char('@')), translate(.q, .{ .ctrl = true, .alt = true }, '@', false)); // AltGr is text
    try testing.expectEqual(@as(?Keystroke, Keystroke.char(0xE5)), translateFor(true, .a, alt, 0xE5, false)); // macOS Option+a
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt)), translateFor(false, .a, alt, 0x444, false)); // Cyrillic ф on the A key
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.a, alt_shift)), translateFor(false, .a, alt_shift, 0x424, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.with(.digit3, alt)), translateFor(false, .digit3, alt, 0x3B3, false));
    try testing.expectEqual(@as(?Keystroke, Keystroke.char(0x444)), translateFor(true, .a, alt, 0x444, false)); // Apple: text
    try testing.expectEqual(@as(?Keystroke, null), translate(.a, .{ .alt = true, .meta = true }, 'a', false));
}

test "pacing: poll while a press is held in a capture, so the frame can repeat it, and idle again after the release" {
    var fx: Fixture = undefined;
    try fx.setup(.{});
    defer fx.deinit();
    _ = fx.app.frame(Fixture.at(0));
    try testing.expectEqual(Pacing.idle, fx.app.pacing());
    const p = fx.centerOf(&fx.ti.control);
    try fx.app.event(.{ .pointer = .{ .kind = .down, .x = p.x, .y = p.y, .buttons = .{ .primary = true } } });
    try testing.expect(fx.app.session.repeating()); // the TextInput took the press
    try testing.expectEqual(Pacing.poll, fx.app.pacing());
    try fx.app.event(.{ .pointer = .{ .kind = .up, .x = p.x, .y = p.y } });
    try testing.expectEqual(Pacing.idle, fx.app.pacing());
}
