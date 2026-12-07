//! Pointer events to a control ("pointer-model.md" items 2-6): the vocabulary (`PointerEvent`,
//! `WheelEvent`, `PointerInput`), the unit-keeping wheel remainder (`WheelAccum`), and `PointerRouter`,
//! the one piece of pointer state every host composes the way it composes `KeyEdges`.
//!
//! The router is platform-free and allocator-free. It takes points already in the tree's layout unit
//! (cells in the cell look, pixels in the native look; signed, so a drag may leave the surface) and the
//! scene per call. It holds the hover target and recipient, the click gesture's press target, the
//! capture (the recipient and the buttons it took), the held-button mask and the last position.
//!
//! Pairing follows `KeyEdges`: every `enter` gets one `leave` and every consumed `down` one `up`, to the
//! same control, and an edge the router makes because the gesture was taken away is `synthetic`. The
//! router compares targets by address; a program that rebuilds controls in place calls `release` first.

const std = @import("std");
const core = @import("../core/core.zig");
const key_mod = @import("key.zig");
const hit_test = @import("hit_test.zig");
const overlay_mod = @import("../render/overlay.zig");
const FocusRing = @import("focus.zig").FocusRing;

const Control = core.Control;
const CapSet = core.CapSet;
pub const Mods = key_mod.Mods;

pub const Button = enum { primary, secondary, middle };

/// The held buttons.
pub const Buttons = packed struct(u8) {
    primary: bool = false,
    secondary: bool = false,
    middle: bool = false,
    _pad: u5 = 0,

    /// The named bits (primary 0x01, secondary 0x02, middle 0x04); every other bit is reserved zero.
    pub const known_mask: u8 = key_mod.knownMask(Buttons);

    pub fn has(self: Buttons, b: Button) bool {
        return switch (b) {
            .primary => self.primary,
            .secondary => self.secondary,
            .middle => self.middle,
        };
    }
    pub fn with(self: Buttons, b: Button, on: bool) Buttons {
        var r = self;
        switch (b) {
            .primary => r.primary = on,
            .secondary => r.secondary = on,
            .middle => r.middle = on,
        }
        return r;
    }
    pub fn any(self: Buttons) bool {
        return self.primary or self.secondary or self.middle;
    }
};

pub const Phase = enum { enter, move, down, up, leave };

/// The kinds of pointer event a host that reports a device (the browser page, the C ABI) sends. `cancel`
/// is a gesture taken away (`pointercancel`, a lost capture): held buttons are released. Ordinals are
/// append-only: the C header's `enum prism_pointer_kind` is generated from this.
pub const Kind = enum(u8) { move, down, up, leave, cancel, context };

/// The magnitude a reported coordinate or wheel delta is clamped to, so no sum a control forms can overflow.
pub const coord_limit: i32 = 1 << 24;

/// What a reported event answers, as the bits both the page and the C ABI return (`Result`, flattened).
/// Bit order is append-only: the C header's `PRISM_POINTER_*` are generated from it.
pub const Flags = packed struct(u32) {
    /// A control is under the pointer (move, down) or a click landed on one (up).
    hit: bool = false,
    hover_changed: bool = false,
    /// A control took the event: the host suppresses its platform default (a wheel's page scroll, a drag's selection).
    consumed: bool = false,
    /// A control holds capture: the host keeps platform capture on the pointer.
    captured: bool = false,
    _: u28 = 0,

    pub fn of(r: Result) Flags {
        return .{ .hit = r.hit != null, .hover_changed = r.hover_changed, .consumed = r.consumed, .captured = r.captured };
    }
};

/// One pointer transition for one control. `x`, `y` are relative to the recipient's SHOWN origin, in the
/// active layout unit, and may be negative or past its extent while it holds capture. `buttons` is the
/// held mask after this event. `synthetic` marks an `enter`/`leave`/`up` the router made (focus loss,
/// resize, `release`, a re-down) rather than one the device produced; a synthetic `up` means the gesture
/// was taken away, so a control that commits on release does not commit.
pub const PointerEvent = struct {
    phase: Phase,
    x: i32,
    y: i32,
    button: Button = .primary,
    buttons: Buttons = .{},
    mods: Mods = .{},
    synthetic: bool = false,
};

pub const WheelUnit = enum { line, pixel, page };

/// A wheel delta. Positive `dy` moves toward later content, positive `dx` right. `line` and `page` are in
/// 120ths (one detent of a three-line wheel is `dy = 360, unit = .line`); `pixel` is surface pixels. The
/// host passes its platform's unit through; `WheelAccum` converts it for a consumer.
pub const WheelEvent = struct {
    dx: i32 = 0,
    dy: i32 = 0,
    unit: WheelUnit = .line,
    mods: Mods = .{},
};

/// A consumer's size of each wheel unit, in its own whole units (rows, cells, pixels).
pub const WheelScale = struct {
    /// Consumer units per line.
    per_line: i32 = 1,
    /// Consumer units per page (a viewport less a line).
    per_page: i32 = 1,
    /// Surface pixels per consumer unit.
    px_per_unit: i32 = 1,
};

/// One axis of wheel delta turned into whole consumer units, keeping the remainder: three 40-unit line
/// deltas scroll one row, on the third. A change of direction drops the remainder.
pub const WheelAccum = struct {
    /// The remainder in 120ths of a consumer unit.
    rem: i32 = 0,

    pub fn take(self: *WheelAccum, delta: i32, unit: WheelUnit, scale: WheelScale) i32 {
        const d: i64 = delta;
        const part: i64 = switch (unit) {
            .line => d * scale.per_line,
            .page => d * scale.per_page,
            .pixel => @divTrunc(d * 120, @max(scale.px_per_unit, 1)),
        };
        if (part != 0 and self.rem != 0 and (part < 0) != (self.rem < 0)) self.rem = 0;
        const total = @as(i64, self.rem) + part;
        const whole = @divTrunc(total, 120);
        self.rem = @intCast(total - whole * 120);
        return @intCast(std.math.clamp(whole, std.math.minInt(i32), std.math.maxInt(i32)));
    }

    pub fn reset(self: *WheelAccum) void {
        self.rem = 0;
    }
};

/// A pointer sample in the tree's unit.
pub const Sample = struct {
    x: i32,
    y: i32,
    /// The button a `down` or `up` is for; ignored on a `move`.
    button: Button = .primary,
    mods: Mods = .{},
    /// An `up` the host recovered rather than saw (the page missed the release: it happened outside the
    /// window or a capture was lost). It ends the gesture and releases a capture, but completes no click:
    /// the user never released over the control. The capture's `up` is delivered `synthetic`.
    missed: bool = false,
};

pub const WheelSample = struct {
    x: i32,
    y: i32,
    dx: i32 = 0,
    dy: i32 = 0,
    unit: WheelUnit = .line,
    mods: Mods = .{},

    /// The wheel as a control sees it: the sample's delta and unit, with Shift turning a vertical wheel horizontal. The router and a
    /// native host that scrolls through `Control.on_wheel` directly both build their event here.
    pub fn event(self: WheelSample) WheelEvent {
        var ev = WheelEvent{ .dx = self.dx, .dy = self.dy, .unit = self.unit, .mods = self.mods };
        if (self.mods.shift and ev.dx == 0) {
            ev.dx = ev.dy;
            ev.dy = 0;
        }
        return ev;
    }
};

pub const PointerInput = union(enum) {
    move: Sample,
    down: Sample,
    up: Sample,
    wheel: WheelSample,
    /// The pointer left the surface.
    leave,
    /// The gesture was taken away (a lost capture, a cancelled touch): held buttons are released.
    cancel,
    /// The platform's own context-menu request at a point (`WM_CONTEXTMENU`, the DOM's `contextmenu`): routed
    /// like a wheel, outward from the hit to the first `on_context_request` that answers true. Only `x`, `y`
    /// and `mods` are read.
    context: Sample,
};

/// What a host gets back. `consumed` tells it to suppress its platform default (page scroll, text
/// selection); `captured` to hold platform capture (`setPointerCapture`, `SetCapture`).
pub const Result = struct {
    /// The control under the pointer; for an `up` that completed a click, the control the click landed on.
    hit: ?*Control = null,
    hover_changed: bool = false,
    consumed: bool = false,
    captured: bool = false,
};

/// The tree the router routes into, per call.
pub const Scene = struct {
    root: *Control,
    overlay: ?*overlay_mod.OverlayLayer = null,
    ring: ?*FocusRing = null,
    caps: CapSet = .{},
};

/// The unclipped shown origin of `c`: its arranged origin plus every ancestor's `content_view` offset.
/// Local pointer coordinates are relative to it (a control scrolled partly out still has its origin where
/// its pixels would start).
fn shownOrigin(c: *const Control) struct { x: i32, y: i32 } {
    var x: i32 = c.rect.x;
    var y: i32 = c.rect.y;
    var p = c.parent;
    while (p) |par| : (p = par.parent) {
        const f = par.vtable.content_view orelse continue;
        const cv = f(par);
        x += cv.dx;
        y += cv.dy;
    }
    return .{ .x = x, .y = y };
}

/// `hit` or its nearest ancestor that takes pointer events.
fn recipientOf(hit: ?*Control) ?*Control {
    var c = hit;
    while (c) |x| : (c = x.parent) if (x.on_pointer_event != null) return x;
    return null;
}

fn clickAt(scene: Scene, x: i32, y: i32) ?*Control {
    if (x < 0 or y < 0 or x > std.math.maxInt(u16) or y > std.math.maxInt(u16)) return null;
    const px: u16 = @intCast(x);
    const py: u16 = @intCast(y);
    if (scene.overlay) |layer| if (layer.pointerDown(px, py, scene.caps)) |h| return h;
    return hit_test.pointerDown(scene.root, px, py, scene.caps);
}

pub const PointerRouter = struct {
    /// The control the `hovered` flag is on.
    hover: ?*Control = null,
    /// The hover recipient: `hover` or its nearest ancestor with `on_pointer_event`. It has had an `enter`.
    hover_rcpt: ?*Control = null,
    /// The click gesture's press target (an unconsumed primary `down`).
    press: ?*Control = null,
    /// The control holding capture, and the buttons it took.
    capture: ?*Control = null,
    capture_buttons: Buttons = .{},
    buttons: Buttons = .{},
    mods: Mods = .{},
    x: i32 = 0,
    y: i32 = 0,
    /// The pointer is over the surface: a position the hover may be re-resolved at.
    inside: bool = false,
    /// The mask `sample` saw last.
    sampled: Buttons = .{},
    /// Whether the device reports motion without a button. A terminal does not (no hover motion, no
    /// leave), so with this false the router treats the pointer as present only while it acts: once a
    /// wheel turn or the last button's release is routed it sends the `leave` the device never will, so
    /// a control does not keep its hover look after the click. Default true (a mouse, a browser).
    buttonless_motion: bool = true,
    /// Make the `context` request from the buttons where the platform reports none: an unconsumed secondary
    /// `down` released (not `missed`) over the control it hit is one request at the release point. A host
    /// whose platform reports the request (the browser, Win32) turns this off, so each gesture is one request.
    synth_context: bool = true,
    /// The secondary press's target (an unconsumed secondary `down`), as `press` is the primary's.
    secondary_press: ?*Control = null,

    fn hitAt(scene: Scene, x: i32, y: i32) ?*Control {
        if (scene.overlay) |layer| return layer.hitTestAtCombined(scene.root, x, y);
        return hit_test.hitTestAt(scene.root, x, y);
    }

    fn deliver(self: *const PointerRouter, scene: Scene, c: *Control, phase: Phase, button: Button, synthetic: bool) bool {
        const f = c.on_pointer_event orelse return false;
        const o = shownOrigin(c);
        return f(c, .{
            .phase = phase,
            .x = self.x - o.x,
            .y = self.y - o.y,
            .button = button,
            .buttons = self.buttons,
            .mods = self.mods,
            .synthetic = synthetic,
        }, scene.caps);
    }

    /// Re-resolve the hover at the last position: `leave` to the old recipient, `enter` to the new, or
    /// (with `send_move`) a `move` to an unchanged one, whose answer lands in `moved`. True when the
    /// hovered control changed.
    fn resolveHover(self: *PointerRouter, scene: Scene, send_move: bool, moved: *bool) Hovered {
        const hit = hitAt(scene, self.x, self.y);
        const prev = self.hover;
        self.hover = hit_test.applyHover(hit, prev);
        const rc = recipientOf(hit);
        if (rc != self.hover_rcpt) {
            if (self.hover_rcpt) |old| _ = self.deliver(scene, old, .leave, .primary, false);
            self.hover_rcpt = rc;
            if (rc) |n| _ = self.deliver(scene, n, .enter, .primary, false);
        } else if (send_move) {
            if (rc) |n| moved.* = self.deliver(scene, n, .move, .primary, false);
        }
        return .{ .hit = hit, .changed = hit != prev };
    }

    const Hovered = struct { hit: ?*Control, changed: bool };

    /// Focus the nearest ring member at or above `hit` (what a `down` and a context request do).
    fn focusUp(ring: *FocusRing, hit: *Control) void {
        var c: ?*Control = hit;
        while (c) |x| : (c = x.parent) if (ring.focus(x)) break;
    }

    fn clampCoord(v: i32) i32 {
        return std.math.clamp(v, -coord_limit, coord_limit);
    }

    /// Re-resolve the hover at the last position, for a frame whose gate ran an arrange pass or after
    /// content moved under a still pointer. No effect while capture freezes the hover or the pointer is
    /// off the surface. True when the hovered control changed.
    pub fn reresolve(self: *PointerRouter, scene: Scene) bool {
        if (!self.inside or self.capture != null) return false;
        var m = false;
        return self.resolveHover(scene, false, &m).changed;
    }

    pub fn input(self: *PointerRouter, scene: Scene, in: PointerInput) Result {
        switch (in) {
            .move => |s| return self.onMove(scene, s),
            .down => |s| return self.onDown(scene, s),
            .up => |s| return self.onUp(scene, s),
            .wheel => |w| return self.onWheel(scene, w),
            .context => |s| return self.settleHover(scene, self.onContext(scene, s.x, s.y, s.mods)),
            .leave => return self.onLeave(scene),
            .cancel => {
                self.releaseCapture(scene);
                return .{ .hover_changed = self.reresolve(scene) };
            },
        }
    }

    /// Turn a button-mask sample into the inputs it implies, for a host that delivers samples rather than
    /// edges: a move when the position changed, an `up` for each button released, a `down` for each
    /// pressed. The results are merged.
    pub fn sample(self: *PointerRouter, scene: Scene, x: i32, y: i32, buttons: Buttons, mods: Mods) Result {
        const prev = self.sampled;
        self.sampled = buttons;
        const cx = clampCoord(x);
        const cy = clampCoord(y);
        var r = Result{};
        if (!self.inside or cx != self.x or cy != self.y) merge(&r, self.input(scene, .{ .move = .{ .x = cx, .y = cy, .mods = mods } }));
        inline for (.{ Button.primary, Button.secondary, Button.middle }) |b| {
            if (prev.has(b) and !buttons.has(b)) merge(&r, self.input(scene, .{ .up = .{ .x = cx, .y = cy, .button = b, .mods = mods } }));
        }
        inline for (.{ Button.primary, Button.secondary, Button.middle }) |b| {
            if (!prev.has(b) and buttons.has(b)) merge(&r, self.input(scene, .{ .down = .{ .x = cx, .y = cy, .button = b, .mods = mods } }));
        }
        r.captured = self.capture != null;
        return r;
    }

    fn merge(into: *Result, r: Result) void {
        if (r.hit != null) into.hit = r.hit;
        into.hover_changed = into.hover_changed or r.hover_changed;
        into.consumed = into.consumed or r.consumed;
        into.captured = r.captured;
    }

    /// Everything the router owes the controls it has told: a synthetic `up` for each button the capture
    /// took, then a `leave` to the hover recipient, then nothing held. For a host losing focus, a
    /// resize, a look switch, a tree replacement, and a program about to rebuild controls in place.
    pub fn release(self: *PointerRouter, scene: Scene) void {
        self.releaseCapture(scene);
        if (self.hover_rcpt) |old| _ = self.deliver(scene, old, .leave, .primary, true);
        self.hover_rcpt = null;
        self.hover = hit_test.applyHover(null, self.hover);
        self.inside = false;
    }

    fn releaseCapture(self: *PointerRouter, scene: Scene) void {
        const c = self.capture;
        const held = self.capture_buttons;
        self.capture = null;
        self.capture_buttons = .{};
        self.press = null;
        self.secondary_press = null;
        self.buttons = .{};
        // `sampled` stays at the device's last mask: a button still held after this is not a new press.
        const ctl = c orelse return;
        inline for (.{ Button.primary, Button.secondary, Button.middle }) |b| {
            if (held.has(b)) _ = self.deliver(scene, ctl, .up, b, true);
        }
    }

    fn at(self: *PointerRouter, x: i32, y: i32, mods: Mods) void {
        self.x = clampCoord(x);
        self.y = clampCoord(y);
        self.mods = mods;
        self.inside = true;
    }

    fn onMove(self: *PointerRouter, scene: Scene, s: Sample) Result {
        self.at(s.x, s.y, s.mods);
        if (self.capture) |c| {
            // The capturing control owns every move, whatever its hook answers.
            _ = self.deliver(scene, c, .move, .primary, false);
            return .{ .hit = c, .consumed = true, .captured = true };
        }
        var moved = false;
        const changed = self.resolveHover(scene, true, &moved).changed;
        return .{ .hit = self.hover, .hover_changed = changed, .consumed = moved };
    }

    fn onDown(self: *PointerRouter, scene: Scene, s: Sample) Result {
        self.at(s.x, s.y, s.mods);
        const b = s.button;
        // A down for a button still held: its recipient is owed the up first.
        if (self.capture) |c| if (self.capture_buttons.has(b)) {
            self.capture_buttons = self.capture_buttons.with(b, false);
            self.buttons = self.buttons.with(b, false);
            _ = self.deliver(scene, c, .up, b, true);
            if (!self.capture_buttons.any()) self.capture = null;
        };
        self.buttons = self.buttons.with(b, true);
        if (self.capture) |c| {
            // A further button during capture goes to the capturing control alone.
            const took = self.deliver(scene, c, .down, b, false);
            if (took) self.capture_buttons = self.capture_buttons.with(b, true);
            return .{ .hit = c, .consumed = took, .captured = true };
        }
        var m = false;
        // A press that misses every overlay entry closes the ones flagged `dismiss_on_outside` and is
        // consumed (01M93RT8J); with none flagged this changes nothing and the press routes on.
        if (scene.overlay) |layer| {
            if (layer.count != 0 and layer.hitTestAt(self.x, self.y) == null and layer.dismissOutside() != 0) {
                self.buttons = self.buttons.with(b, false);
                const gone = self.resolveHover(scene, false, &m).changed;
                return .{ .hover_changed = gone, .consumed = true };
            }
        }
        const hv = self.resolveHover(scene, false, &m);
        const changed = hv.changed;
        const hit = hv.hit;
        if (hit) |h| {
            if (scene.ring) |ring| focusUp(ring, h);
            var c: ?*Control = h;
            while (c) |x| : (c = x.parent) {
                if (x.on_pointer_event == null) continue;
                if (self.deliver(scene, x, .down, b, false)) {
                    self.capture = x;
                    self.capture_buttons = (Buttons{}).with(b, true);
                    self.press = null;
                    return .{ .hit = h, .hover_changed = changed, .consumed = true, .captured = true };
                }
            }
        }
        // Nothing took it: the click gesture, unchanged (primary only).
        if (b == .primary) self.press = hit;
        if (b == .secondary) self.secondary_press = hit;
        return .{ .hit = hit, .hover_changed = changed };
    }

    /// The `leave` a device without buttonless motion never sends: after an `up` or a wheel with no button
    /// held and no capture, the pointer is gone as far as hover goes (see `buttonless_motion`).
    fn settleHover(self: *PointerRouter, scene: Scene, r: Result) Result {
        if (self.buttonless_motion or self.capture != null or self.buttons.any()) return r;
        var out = r;
        if (self.onLeave(scene).hover_changed) out.hover_changed = true;
        return out;
    }

    fn onUp(self: *PointerRouter, scene: Scene, s: Sample) Result {
        return self.settleHover(scene, self.onUpRoute(scene, s));
    }

    fn onUpRoute(self: *PointerRouter, scene: Scene, s: Sample) Result {
        self.at(s.x, s.y, s.mods);
        const b = s.button;
        self.buttons = self.buttons.with(b, false);
        if (self.capture) |c| {
            if (b == .secondary) self.secondary_press = null;
            if (!self.capture_buttons.has(b)) return .{ .hit = c, .captured = true };
            self.capture_buttons = self.capture_buttons.with(b, false);
            _ = self.deliver(scene, c, .up, b, s.missed);
            var r = Result{ .hit = c, .consumed = true, .captured = true };
            if (!self.capture_buttons.any()) {
                self.capture = null;
                r.captured = false;
                r.hover_changed = self.reresolve(scene);
            }
            return r;
        }
        const target = hitAt(scene, self.x, self.y);
        if (b == .secondary) {
            const pressed = self.secondary_press;
            self.secondary_press = null;
            if (self.synth_context and !s.missed and pressed != null and pressed == target) {
                var r = self.onContext(scene, self.x, self.y, s.mods);
                r.hit = target;
                return r;
            }
        }
        if (b != .primary) return .{ .hit = target };
        const pressed = self.press;
        self.press = null;
        if (!s.missed and pressed != null and pressed == target) return .{ .hit = clickAt(scene, self.x, self.y) };
        return .{ .hit = target };
    }

    fn onWheel(self: *PointerRouter, scene: Scene, w: WheelSample) Result {
        return self.settleHover(scene, self.onWheelRoute(scene, w));
    }

    fn onWheelRoute(self: *PointerRouter, scene: Scene, w: WheelSample) Result {
        self.at(w.x, w.y, w.mods);
        const hit = hitAt(scene, self.x, self.y);
        var ev = w.event();
        ev.dx = clampCoord(ev.dx);
        ev.dy = clampCoord(ev.dy);
        var consumed = false;
        var c = hit;
        while (c) |x| : (c = x.parent) {
            const f = x.on_wheel orelse continue;
            if (f(x, ev)) {
                consumed = true;
                break;
            }
        }
        var r = Result{ .hit = hit, .consumed = consumed, .captured = self.capture != null };
        // Content moved under a still pointer: the hover follows it.
        if (consumed) r.hover_changed = self.reresolve(scene);
        return r;
    }

    /// One context request at (x, y): the hit, focus to the nearest ring member at or above it (what a
    /// `down` does), then outward through `parent` to the first `on_context_request` that answers true.
    /// Dropped while a capture is held, and for a point outside the `u16` layout space.
    fn onContext(self: *PointerRouter, scene: Scene, x: i32, y: i32, mods: Mods) Result {
        if (self.capture != null) return .{ .captured = true };
        self.at(x, y, mods);
        const hit = hitAt(scene, self.x, self.y);
        if (self.x < 0 or self.y < 0 or self.x > std.math.maxInt(u16) or self.y > std.math.maxInt(u16)) return .{ .hit = hit };
        if (hit) |h| if (scene.ring) |ring| focusUp(ring, h);
        const req = core.ContextRequest{ .x = @intCast(self.x), .y = @intCast(self.y), .source = .pointer, .hit = hit };
        var consumed = false;
        var c = hit;
        while (c) |n| : (c = n.parent) {
            const f = n.on_context_request orelse continue;
            if (f(n, req)) {
                consumed = true;
                break;
            }
        }
        return .{ .hit = hit, .consumed = consumed };
    }

    fn onLeave(self: *PointerRouter, scene: Scene) Result {
        // Capture freezes the hover; the up that ends it re-resolves it.
        if (self.capture != null) return .{ .captured = true };
        self.inside = false;
        const changed = self.hover != null;
        if (self.hover_rcpt) |old| _ = self.deliver(scene, old, .leave, .primary, false);
        self.hover_rcpt = null;
        self.hover = hit_test.applyHover(null, self.hover);
        return .{ .hover_changed = changed };
    }
};

const testing = std.testing;

test "WheelAccum: three 40-unit line deltas yield one unit on the third; a reversal drops the remainder" {
    var a = WheelAccum{};
    try testing.expectEqual(@as(i32, 0), a.take(40, .line, .{}));
    try testing.expectEqual(@as(i32, 0), a.take(40, .line, .{}));
    try testing.expectEqual(@as(i32, 1), a.take(40, .line, .{}));
    try testing.expectEqual(@as(i32, 0), a.take(40, .line, .{}));
    try testing.expectEqual(@as(i32, 0), a.take(-40, .line, .{}));
    try testing.expectEqual(@as(i32, -1), a.take(-120, .line, .{}));
}

test "WheelAccum: pixels divide by the consumer's pixel size and keep the remainder; a page scales" {
    var a = WheelAccum{};
    const s = WheelScale{ .px_per_unit = 16, .per_page = 10 };
    try testing.expectEqual(@as(i32, 0), a.take(10, .pixel, s));
    try testing.expectEqual(@as(i32, 1), a.take(10, .pixel, s));
    var p = WheelAccum{};
    try testing.expectEqual(@as(i32, 10), p.take(120, .page, s));
}

test "pointer vocabulary: every Kind, Button and WheelUnit ordinal and every Buttons and Flags bit is pinned (they cross the C and web ABIs)" {
    const t = std.testing;
    const kinds = [_][]const u8{ "move", "down", "up", "leave", "cancel", "context" };
    try t.expectEqual(kinds.len, @typeInfo(Kind).@"enum".field_names.len);
    inline for (kinds, 0..) |name, i| try t.expectEqualStrings(name, @tagName(@as(Kind, @fromBackingInt(i))));
    const buttons = [_][]const u8{ "primary", "secondary", "middle" };
    try t.expectEqual(buttons.len, @typeInfo(Button).@"enum".field_names.len);
    inline for (buttons, 0..) |name, i| try t.expectEqualStrings(name, @tagName(@as(Button, @fromBackingInt(i))));
    const units = [_][]const u8{ "line", "pixel", "page" };
    try t.expectEqual(units.len, @typeInfo(WheelUnit).@"enum".field_names.len);
    inline for (units, 0..) |name, i| try t.expectEqualStrings(name, @tagName(@as(WheelUnit, @fromBackingInt(i))));
    try t.expectEqual(@as(u8, 0x01), @as(u8, @bitCast(Buttons{ .primary = true })));
    try t.expectEqual(@as(u8, 0x02), @as(u8, @bitCast(Buttons{ .secondary = true })));
    try t.expectEqual(@as(u8, 0x04), @as(u8, @bitCast(Buttons{ .middle = true })));
    try t.expectEqual(@as(u8, 0x07), Buttons.known_mask);
    try t.expectEqual(@as(u32, 0x01), @as(u32, @bitCast(Flags{ .hit = true })));
    try t.expectEqual(@as(u32, 0x02), @as(u32, @bitCast(Flags{ .hover_changed = true })));
    try t.expectEqual(@as(u32, 0x04), @as(u32, @bitCast(Flags{ .consumed = true })));
    try t.expectEqual(@as(u32, 0x08), @as(u32, @bitCast(Flags{ .captured = true })));
    try t.expectEqual(@as(u32, 0x0F), key_mod.knownMask(Flags));
}

test "Buttons: with and has round-trip" {
    var b = Buttons{};
    b = b.with(.middle, true);
    try testing.expect(b.has(.middle) and !b.has(.primary) and b.any());
    try testing.expect(!b.with(.middle, false).any());
}

/// A control that records the pointer events it is handed, for the tests of this router and of the hosts
/// that compose it. It stacks its children vertically (each at its own wanted height, inset on both
/// sides) and shows them displaced by `scroll` (a `content_view`), so one type is a leaf, a container and
/// a scroller. `want` sizes it (0 = fill), `take_down` is whether a `down` takes capture, `room` how many
/// wheel notches it can still move.
pub const Recorder = struct {
    control: Control,
    kids: []const *Control = &.{},
    want: core.Size = .{},
    inset: u16 = 0,
    scroll: i32 = 0,
    take_down: bool = true,
    room: u32 = 0,
    step: i32 = 0,
    wheel_calls: u32 = 0,
    log: [48]PointerEvent = undefined,
    n: usize = 0,

    const vt = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .content_view = viewFn };

    pub fn init() Recorder {
        return .{ .control = .{ .vtable = &vt, .on_pointer_event = onPointer, .on_wheel = onWheel } };
    }

    fn of(c: *const Control) *const Recorder {
        return @fieldParentPtr("control", @constCast(c));
    }

    fn measureFn(c: *Control, avail: core.Size, ctx: core.LayoutContext) core.Size {
        const self: *Recorder = @fieldParentPtr("control", c);
        for (self.kids) |k| _ = k.measure(avail, ctx);
        return .{ .w = if (self.want.w == 0) avail.w else @min(self.want.w, avail.w), .h = if (self.want.h == 0) avail.h else @min(self.want.h, avail.h) };
    }

    fn arrangeFn(c: *Control, r: core.Rect) void {
        const self: *Recorder = @fieldParentPtr("control", c);
        var y = r.y;
        for (self.kids) |k| {
            const h = k.desired.h;
            k.arrange(.{ .x = r.x +| self.inset, .y = y, .w = r.w -| 2 *| self.inset, .h = h });
            y +|= h;
        }
    }

    fn renderFn(_: *const Control, _: *core.Surface) void {}

    fn childrenFn(c: *const Control) []const *Control {
        return of(c).kids;
    }

    fn viewFn(c: *const Control) core.ContentView {
        return .{ .dx = 0, .dy = -of(c).scroll, .clip = c.rect };
    }

    fn onPointer(c: *Control, ev: PointerEvent, _: CapSet) bool {
        const self: *Recorder = @fieldParentPtr("control", c);
        if (self.n < self.log.len) {
            self.log[self.n] = ev;
            self.n += 1;
        }
        return ev.phase == .down and self.take_down;
    }

    fn onWheel(c: *Control, _: WheelEvent) bool {
        const self: *Recorder = @fieldParentPtr("control", c);
        self.wheel_calls += 1;
        if (self.room == 0) return false;
        self.room -= 1;
        self.scroll += self.step;
        c.invalidate(.visual);
        return true;
    }

    pub fn count(self: *const Recorder, phase: Phase) usize {
        var k: usize = 0;
        for (self.log[0..self.n]) |e| {
            if (e.phase == phase) k += 1;
        }
        return k;
    }

    /// The first event of `phase` at or after index `from`.
    pub fn find(self: *const Recorder, phase: Phase, from: usize) ?usize {
        var i = from;
        while (i < self.n) : (i += 1) if (self.log[i].phase == phase) return i;
        return null;
    }
};

fn Fixture(comptime n: usize) type {
    return struct {
        recs: [n]Recorder = undefined,
        kids: [n]*Control = undefined,
        fn init(self: *@This()) void {
            for (&self.recs, 0..) |*r, i| {
                r.* = Recorder.init();
                self.kids[i] = &r.control;
            }
        }
    };
}

fn layout(root: *Control, w: u16, h: u16) void {
    _ = root.measure(.{ .w = w, .h = h }, core.layout.cell);
    root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
}

test "router: a consumed down, a move at negative coordinates and an up reach one control, local to its shown origin" {
    var f = Fixture(2){};
    f.init();
    f.recs[0].want = .{ .w = 10, .h = 4 };
    f.recs[1].want = .{ .w = 10, .h = 4 };
    var root = Recorder.init();
    root.kids = &f.kids;
    root.control.on_pointer_event = null;
    root.control.on_wheel = null;
    layout(&root.control, 20, 10);
    var r = PointerRouter{};
    const sc = Scene{ .root = &root.control };
    const b = &f.recs[1];
    try testing.expectEqual(@as(u16, 4), b.control.rect.y);

    const d = r.input(sc, .{ .down = .{ .x = 3, .y = 5 } });
    try testing.expect(d.consumed and d.captured);
    const m = r.input(sc, .{ .move = .{ .x = -7, .y = -2 } });
    try testing.expect(m.consumed and m.captured);
    const u = r.input(sc, .{ .up = .{ .x = 40, .y = 40 } });
    try testing.expect(u.consumed and !u.captured);

    const di = b.find(.down, 0).?;
    try testing.expectEqual(@as(i32, 3), b.log[di].x);
    try testing.expectEqual(@as(i32, 1), b.log[di].y);
    try testing.expect(b.log[di].buttons.primary);
    const mi = b.find(.move, di).?;
    try testing.expectEqual(@as(i32, -7), b.log[mi].x);
    try testing.expectEqual(@as(i32, -6), b.log[mi].y);
    const ui = b.find(.up, mi).?;
    try testing.expectEqual(@as(i32, 40), b.log[ui].x);
    try testing.expect(!b.log[ui].synthetic and !b.log[ui].buttons.any());
    try testing.expectEqual(@as(usize, 0), f.recs[0].count(.down));
    // The capture ended with the up: every enter has its leave (the pointer is off both controls).
    try testing.expectEqual(b.count(.enter), b.count(.leave));
}

test "router: local coordinates are relative to the shown origin inside scrolled content" {
    var f = Fixture(2){};
    f.init();
    f.recs[0].want = .{ .w = 10, .h = 6 };
    f.recs[1].want = .{ .w = 10, .h = 6 };
    var sv = Recorder.init();
    sv.kids = &f.kids;
    sv.scroll = 4;
    layout(&sv.control, 10, 8);
    var r = PointerRouter{};
    const sc = Scene{ .root = &sv.control };
    // Arranged at y = 6, shown at y = 2: a point at y = 3 is row 1 of the second control.
    _ = r.input(sc, .{ .down = .{ .x = 2, .y = 3 } });
    const di = f.recs[1].find(.down, 0).?;
    try testing.expectEqual(@as(i32, 2), f.recs[1].log[di].x);
    try testing.expectEqual(@as(i32, 1), f.recs[1].log[di].y);
    // Scrolled partly out, the origin is still where its pixels would start: negative at the viewport top.
    _ = r.input(sc, .{ .move = .{ .x = 2, .y = 0 } });
    const mi = f.recs[1].find(.move, di).?;
    try testing.expectEqual(@as(i32, -2), f.recs[1].log[mi].y);
}

test "router: a wheel goes inner until it declines, then outer; both declining is not consumed" {
    var inner = Recorder.init();
    inner.room = 2;
    inner.want = .{ .w = 8, .h = 4 };
    var kids = [_]*Control{&inner.control};
    var outer = Recorder.init();
    outer.kids = &kids;
    outer.inset = 2;
    outer.room = 1;
    layout(&outer.control, 12, 8);
    var r = PointerRouter{};
    const sc = Scene{ .root = &outer.control };
    const w = PointerInput{ .wheel = .{ .x = 5, .y = 1, .dy = 120 } };
    try testing.expect(r.input(sc, w).consumed);
    try testing.expect(r.input(sc, w).consumed);
    try testing.expect(r.input(sc, w).consumed); // inner out of room: the outer takes it
    try testing.expect(!r.input(sc, w).consumed); // both decline: the host's
    try testing.expectEqual(@as(u32, 4), inner.wheel_calls);
    try testing.expectEqual(@as(u32, 2), outer.wheel_calls);
}

test "router: shift swaps the wheel's axes when there is no dx" {
    const S = struct {
        var seen: WheelEvent = .{};
        fn hook(_: *Control, ev: WheelEvent) bool {
            seen = ev;
            return true;
        }
    };
    var rec = Recorder.init();
    rec.control.on_wheel = S.hook;
    layout(&rec.control, 6, 3);
    var r = PointerRouter{};
    _ = r.input(.{ .root = &rec.control }, .{ .wheel = .{ .x = 1, .y = 1, .dy = 120, .mods = .{ .shift = true } } });
    try testing.expectEqual(@as(i32, 120), S.seen.dx);
    try testing.expectEqual(@as(i32, 0), S.seen.dy);
}

test "router: a consumed wheel moves the hover to the control now under the still pointer" {
    var f = Fixture(2){};
    f.init();
    f.recs[0].want = .{ .w = 10, .h = 3 };
    f.recs[1].want = .{ .w = 10, .h = 3 };
    var sv = Recorder.init();
    sv.kids = &f.kids;
    sv.room = 1;
    sv.step = 3;
    sv.control.on_pointer_event = null;
    layout(&sv.control, 10, 3);
    var r = PointerRouter{};
    const sc = Scene{ .root = &sv.control };
    _ = r.input(sc, .{ .move = .{ .x = 4, .y = 1 } });
    try testing.expect(r.hover == &f.recs[0].control);
    const w = r.input(sc, .{ .wheel = .{ .x = 4, .y = 1, .dy = 120 } });
    try testing.expect(w.consumed and w.hover_changed);
    try testing.expect(r.hover == &f.recs[1].control);
    try testing.expect(f.recs[1].control.sem_state.hovered and !f.recs[0].control.sem_state.hovered);
    try testing.expectEqual(@as(usize, 1), f.recs[0].count(.leave));
    try testing.expectEqual(@as(usize, 1), f.recs[1].count(.enter));
}

test "router: sample with a held mask and motion yields one down, moves and one up" {
    var rec = Recorder.init();
    layout(&rec.control, 30, 20);
    var r = PointerRouter{};
    const sc = Scene{ .root = &rec.control };
    const none = Buttons{};
    const held = (Buttons{}).with(.primary, true);
    _ = r.sample(sc, 2, 2, none, .{});
    _ = r.sample(sc, 2, 2, held, .{});
    const m1 = r.sample(sc, 9, 4, held, .{});
    try testing.expect(m1.captured);
    _ = r.sample(sc, 12, 4, held, .{});
    const end = r.sample(sc, 12, 4, none, .{});
    try testing.expect(!end.captured);
    try testing.expectEqual(@as(usize, 1), rec.count(.down));
    try testing.expectEqual(@as(usize, 2), rec.count(.move));
    try testing.expectEqual(@as(usize, 1), rec.count(.up));
    try testing.expect(rec.find(.down, 0).? < rec.find(.move, 0).? and rec.find(.move, 0).? < rec.find(.up, 0).?);
}

test "router: release owes every capture its up and every enter its leave, synthetic" {
    var rec = Recorder.init();
    layout(&rec.control, 30, 20);
    var r = PointerRouter{};
    const sc = Scene{ .root = &rec.control };
    _ = r.input(sc, .{ .down = .{ .x = 2, .y = 2 } });
    r.release(sc);
    const ui = rec.find(.up, 0).?;
    try testing.expect(rec.log[ui].synthetic);
    try testing.expectEqual(@as(usize, 1), rec.count(.up));
    try testing.expectEqual(rec.count(.enter), rec.count(.leave));
    try testing.expect(rec.log[rec.find(.leave, 0).?].synthetic);
    // A later real up reaches nothing.
    const n = rec.n;
    _ = r.input(sc, .{ .up = .{ .x = 2, .y = 2 } });
    try testing.expectEqual(n, rec.n);
}

test "router: a down for a button still held releases the first into its recipient" {
    var rec = Recorder.init();
    layout(&rec.control, 30, 20);
    var r = PointerRouter{};
    const sc = Scene{ .root = &rec.control };
    _ = r.input(sc, .{ .down = .{ .x = 2, .y = 2 } });
    _ = r.input(sc, .{ .down = .{ .x = 3, .y = 3 } });
    try testing.expectEqual(@as(usize, 2), rec.count(.down));
    try testing.expectEqual(@as(usize, 1), rec.count(.up));
    try testing.expect(rec.log[rec.find(.up, 0).?].synthetic);
}

test "router: without buttonless motion the hover is dropped after the last up and after a wheel; with it, kept" {
    var rec = Recorder.init();
    rec.room = 1;
    layout(&rec.control, 6, 3);
    var r = PointerRouter{ .buttonless_motion = false };
    const sc = Scene{ .root = &rec.control };
    _ = r.input(sc, .{ .down = .{ .x = 1, .y = 1 } });
    try testing.expect(rec.control.sem_state.hovered); // held: still hovered
    const up = r.input(sc, .{ .up = .{ .x = 1, .y = 1 } });
    try testing.expect(!rec.control.sem_state.hovered and up.hover_changed and r.hover == null);
    try testing.expectEqual(@as(usize, 1), rec.count(.leave));
    _ = r.input(sc, .{ .move = .{ .x = 1, .y = 1 } }); // a drag-less move re-hovers (terminal never sends one)
    _ = r.input(sc, .{ .wheel = .{ .x = 1, .y = 1, .dy = 120 } });
    try testing.expect(!rec.control.sem_state.hovered);
    var keep = PointerRouter{};
    _ = keep.input(sc, .{ .down = .{ .x = 1, .y = 1 } });
    _ = keep.input(sc, .{ .up = .{ .x = 1, .y = 1 } });
    try testing.expect(rec.control.sem_state.hovered); // a mouse keeps it
}

/// Records the context requests it is offered; answers `answer`.
const CtxProbe = struct {
    rec: Recorder = Recorder.init(),
    answer: bool = true,
    calls: u32 = 0,
    last: core.ContextRequest = .{ .x = 0, .y = 0 },

    fn hook(c: *Control, req: core.ContextRequest) bool {
        const self: *CtxProbe = @fieldParentPtr("rec", @as(*Recorder, @fieldParentPtr("control", c)));
        self.calls += 1;
        self.last = req;
        return self.answer;
    }
    fn init(want: core.Size) CtxProbe {
        var p = CtxProbe{};
        p.rec.want = want;
        p.rec.take_down = false;
        p.rec.control.on_context_request = hook;
        return p;
    }
};

fn secondary(x: i32, y: i32) Sample {
    return .{ .x = x, .y = y, .button = .secondary };
}

test "router: a secondary down and up over a control with the hook is one request at the release point, carrying the hit" {
    var a = CtxProbe.init(.{ .w = 10, .h = 4 });
    var kids = [_]*Control{&a.rec.control};
    var root = Recorder.init();
    root.kids = &kids;
    root.control.on_pointer_event = null;
    layout(&root.control, 20, 10);
    var r = PointerRouter{};
    const sc = Scene{ .root = &root.control };
    const d = r.input(sc, .{ .down = secondary(3, 1) });
    try testing.expect(!d.consumed);
    try testing.expectEqual(@as(u32, 0), a.calls); // not on the down
    const u = r.input(sc, .{ .up = secondary(5, 2) });
    try testing.expectEqual(@as(u32, 1), a.calls);
    try testing.expect(u.consumed and u.hit == &a.rec.control);
    try testing.expectEqual(@as(u16, 5), a.last.x);
    try testing.expectEqual(@as(u16, 2), a.last.y);
    try testing.expect(a.last.source == .pointer and a.last.hit == &a.rec.control);
    // The press is spent: a second up makes none.
    _ = r.input(sc, .{ .up = secondary(5, 2) });
    try testing.expectEqual(@as(u32, 1), a.calls);
}

test "router: a release elsewhere, a missed up, a consumed down and a held capture make no request" {
    var a = CtxProbe.init(.{ .w = 10, .h = 4 });
    var b = CtxProbe.init(.{ .w = 10, .h = 4 });
    var kids = [_]*Control{ &a.rec.control, &b.rec.control };
    var root = Recorder.init();
    root.kids = &kids;
    root.control.on_pointer_event = null;
    layout(&root.control, 20, 10);
    var r = PointerRouter{};
    const sc = Scene{ .root = &root.control };
    // Pressed on a, released on b.
    _ = r.input(sc, .{ .down = secondary(2, 1) });
    _ = r.input(sc, .{ .up = secondary(2, 5) });
    // A missed up.
    _ = r.input(sc, .{ .down = secondary(2, 1) });
    var m = secondary(2, 1);
    m.missed = true;
    _ = r.input(sc, .{ .up = m });
    // A down an on_pointer_event took is that control's gesture.
    a.rec.take_down = true;
    a.rec.control.on_pointer_event = Recorder.onPointer;
    _ = r.input(sc, .{ .down = secondary(2, 1) });
    _ = r.input(sc, .{ .up = secondary(2, 1) });
    a.rec.take_down = false;
    a.rec.control.on_pointer_event = null;
    // A capture held by the primary button: the secondary press and release go to it and request nothing.
    var cap = CtxProbe.init(.{ .w = 10, .h = 4 });
    cap.rec.take_down = true;
    var ckids = [_]*Control{&cap.rec.control};
    var croot = Recorder.init();
    croot.kids = &ckids;
    croot.control.on_pointer_event = null;
    layout(&croot.control, 20, 10);
    var r2 = PointerRouter{};
    const sc2 = Scene{ .root = &croot.control };
    _ = r2.input(sc2, .{ .down = .{ .x = 1, .y = 1 } });
    try testing.expect(r2.capture != null);
    _ = r2.input(sc2, .{ .down = secondary(1, 1) });
    _ = r2.input(sc2, .{ .up = secondary(1, 1) });
    _ = r2.input(sc2, .{ .context = .{ .x = 1, .y = 1 } });
    try testing.expectEqual(@as(u32, 0), a.calls + b.calls);
    try testing.expectEqual(@as(u32, 0), cap.calls);
}

test "router: with synthesis off the buttons make no request and a context input makes one" {
    var a = CtxProbe.init(.{ .w = 10, .h = 4 });
    var kids = [_]*Control{&a.rec.control};
    var root = Recorder.init();
    root.kids = &kids;
    root.control.on_pointer_event = null;
    layout(&root.control, 20, 10);
    var r = PointerRouter{ .synth_context = false };
    const sc = Scene{ .root = &root.control };
    _ = r.input(sc, .{ .down = secondary(2, 1) });
    _ = r.input(sc, .{ .up = secondary(2, 1) });
    try testing.expectEqual(@as(u32, 0), a.calls);
    const c = r.input(sc, .{ .context = .{ .x = 4, .y = 3 } });
    try testing.expect(c.consumed and c.hit == &a.rec.control);
    try testing.expectEqual(@as(u32, 1), a.calls);
    try testing.expectEqual(@as(u16, 4), a.last.x);
    try testing.expectEqual(@as(u16, 3), a.last.y);
    // A point outside the layout space reaches no hook.
    try testing.expect(!r.input(sc, .{ .context = .{ .x = -3, .y = 3 } }).consumed);
    try testing.expectEqual(@as(u32, 1), a.calls);
}

test "router: the first hook to answer true stops the walk, and focus lands on the nearest ring member" {
    var inner = CtxProbe.init(.{ .w = 8, .h = 4 });
    inner.answer = false;
    var kids = [_]*Control{&inner.rec.control};
    var outer = CtxProbe.init(.{});
    outer.rec.kids = &kids;
    outer.rec.inset = 2;
    var top = CtxProbe.init(.{});
    top.rec.kids = &.{&outer.rec.control};
    layout(&top.rec.control, 14, 8);
    var members = [_]*Control{ &top.rec.control, &outer.rec.control };
    var ring = FocusRing.init(&members);
    var r = PointerRouter{};
    const sc = Scene{ .root = &top.rec.control, .ring = &ring };
    // `inner` declines, `outer` takes it, `top` is never asked; focus lands on the ring member at or above the hit.
    const res = r.input(sc, .{ .context = .{ .x = 5, .y = 1 } });
    try testing.expect(res.consumed and res.hit == &inner.rec.control);
    try testing.expectEqual(@as(u32, 1), inner.calls);
    try testing.expectEqual(@as(u32, 1), outer.calls);
    try testing.expectEqual(@as(u32, 0), top.calls);
    try testing.expect(ring.focused() == &outer.rec.control);
    // Nobody answering is not consumed.
    outer.answer = false;
    top.answer = false;
    try testing.expect(!r.input(sc, .{ .context = .{ .x = 5, .y = 1 } }).consumed);
    try testing.expectEqual(@as(u32, 1), top.calls);
}

test "router: a coordinate at minInt/maxInt is clamped by the router, not trusted to the host" {
    var f = Fixture(1){};
    f.init();
    f.recs[0].want = .{ .w = 10, .h = 4 };
    var root = Recorder.init();
    root.kids = &f.kids;
    root.inset = 3;
    root.control.on_pointer_event = null;
    root.control.on_wheel = null;
    layout(&root.control, 20, 10);
    const k = &f.recs[0];
    try testing.expect(k.control.rect.x > 0);
    const ox: i32 = k.control.rect.x;
    var r = PointerRouter{};
    const sc = Scene{ .root = &root.control };
    // A move at minInt reaches the hover (and a capturing down's local coordinate) without overflowing.
    _ = r.input(sc, .{ .move = .{ .x = std.math.minInt(i32), .y = std.math.maxInt(i32) } });
    try testing.expectEqual(-coord_limit, r.x);
    try testing.expectEqual(coord_limit, r.y);
    k.take_down = true;
    _ = r.input(sc, .{ .move = .{ .x = ox + 1, .y = 1 } });
    const d = r.input(sc, .{ .down = .{ .x = ox + 1, .y = 1 } });
    try testing.expect(d.captured);
    _ = r.input(sc, .{ .move = .{ .x = std.math.minInt(i32), .y = std.math.minInt(i32) } });
    const mi = k.find(.move, k.find(.down, 0).?).?;
    try testing.expectEqual(-coord_limit - ox, k.log[mi].x);
    _ = r.input(sc, .{ .up = .{ .x = std.math.minInt(i32), .y = 0 } });
    // A wheel's position and deltas clamp too.
    _ = r.input(sc, .{ .wheel = .{ .x = std.math.maxInt(i32), .y = 0, .dx = std.math.minInt(i32), .dy = std.math.maxInt(i32) } });
    try testing.expectEqual(coord_limit, r.x);
    // The sampled path: a position that clamps to the same point is not a new move.
    var r2 = PointerRouter{};
    _ = r2.sample(sc, std.math.minInt(i32), 0, .{}, .{});
    const n = k.n;
    _ = r2.sample(sc, std.math.minInt(i32) + 5, 0, .{}, .{});
    try testing.expectEqual(n, k.n);
}

test "router: a button still held across a cancel or release is not a new press" {
    var rec = Recorder.init();
    layout(&rec.control, 30, 20);
    var r = PointerRouter{};
    const sc = Scene{ .root = &rec.control };
    const none = Buttons{};
    const held = (Buttons{}).with(.primary, true);
    _ = r.sample(sc, 2, 2, none, .{});
    _ = r.sample(sc, 2, 2, held, .{});
    try testing.expectEqual(@as(usize, 1), rec.count(.down));
    _ = r.input(sc, .cancel);
    _ = r.sample(sc, 5, 3, held, .{});
    try testing.expectEqual(@as(usize, 1), rec.count(.down));
    r.release(sc);
    _ = r.sample(sc, 6, 3, held, .{});
    try testing.expectEqual(@as(usize, 1), rec.count(.down));
    // Only a real press edge (mask up, then down) makes a down.
    _ = r.sample(sc, 6, 3, none, .{});
    _ = r.sample(sc, 6, 3, held, .{});
    try testing.expectEqual(@as(usize, 2), rec.count(.down));
}
