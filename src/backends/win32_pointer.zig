//! The native projection's pointer decisions — the platform-free half of the mouse messages
//! ("pointer-model.md" item 8 "Win32 native"; 01M8QSBE6).
//!
//! Same split as `win32_keys.zig`: what a mouse message MEANS is pure and host-tested here; the USER32
//! calls (SetCapture, TrackMouseEvent, SystemParametersInfo, ScreenToClient) stay in `win32.zig`, whose
//! only gate is the cross-build. `decode` turns one message into the router's `PointerInput`; the router
//! (`prism.PointerRouter`) does the rest.
//!
//! Coordinates. A button or move message carries the RECEIVING window's client pixels in `lParam`, each
//! a SIGNED 16-bit word: a captured drag past the top or left edge is negative, and the router wants it
//! so (`win32_coords.pointFromLParam` clamps to 0, which is right for a click and wrong for a drag).
//! A wheel message carries SCREEN coordinates instead; the caller supplies where the client origin is.

const std = @import("std");
const prism = @import("prism");
const coords = @import("win32_coords.zig");

pub const WM_MOUSEMOVE: u32 = 0x0200;
pub const WM_LBUTTONDOWN: u32 = 0x0201;
pub const WM_LBUTTONUP: u32 = 0x0202;
pub const WM_RBUTTONDOWN: u32 = 0x0204;
pub const WM_RBUTTONUP: u32 = 0x0205;
pub const WM_MBUTTONDOWN: u32 = 0x0207;
pub const WM_MBUTTONUP: u32 = 0x0208;
pub const WM_MOUSEWHEEL: u32 = 0x020A;
pub const WM_MOUSEHWHEEL: u32 = 0x020E;
pub const WM_CAPTURECHANGED: u32 = 0x0215;
pub const WM_MOUSELEAVE: u32 = 0x02A3;

pub const MK_SHIFT: usize = 0x0004;
pub const MK_CONTROL: usize = 0x0008;

/// `SPI_GETWHEELSCROLLLINES` answers this for "a page per detent".
pub const WHEEL_PAGESCROLL: u32 = 0xFFFF_FFFF;

/// What the host knows that the message does not.
pub const Ctx = struct {
    /// `SPI_GETWHEELSCROLLLINES` (system default 3), `SPI_GETWHEELSCROLLCHARS` (default 3).
    wheel_lines: u32 = 3,
    wheel_chars: u32 = 3,
    /// Alt and the Windows key are not in a mouse message's `wParam`; the caller reads them (`GetKeyState`).
    alt: bool = false,
    meta: bool = false,
    /// Where `ScreenToClient` puts a wheel message's screen point: the wheel's client point is the screen
    /// point plus this (the negated screen position of the client origin).
    client_from_screen: struct { x: i32 = 0, y: i32 = 0 } = .{},
};

fn modsOf(wparam: usize, ctx: Ctx) prism.Mods {
    return .{ .shift = wparam & MK_SHIFT != 0, .ctrl = wparam & MK_CONTROL != 0, .alt = ctx.alt, .meta = ctx.meta };
}

/// Narrow to i32, saturating; the router owns the `coord_limit` clamp.
fn clampLimit(v: i64) i32 {
    return std.math.lossyCast(i32, v);
}

fn withButton(s: prism.PointerSample, b: prism.MouseButton) prism.PointerSample {
    var o = s;
    o.button = b;
    return o;
}

/// One mouse message as the router's input, in client pixels of `space` (the receiving window's). Null when
/// the message is not a pointer message, or carries nothing to route (a wheel under a zero lines setting).
pub fn decode(comptime space: coords.Space, msg: u32, wparam: usize, lparam: isize, ctx: Ctx) ?prism.PointerInput {
    comptime std.debug.assert(space != .island_cell);
    const mods = modsOf(wparam, ctx);
    switch (msg) {
        WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_RBUTTONDOWN, WM_RBUTTONUP, WM_MBUTTONDOWN, WM_MBUTTONUP => {
            const p = coords.signedFromLParam(space, lparam);
            const s = prism.PointerSample{ .x = p.x, .y = p.y, .mods = mods };
            return switch (msg) {
                WM_MOUSEMOVE => .{ .move = s },
                WM_LBUTTONDOWN => .{ .down = withButton(s, .primary) },
                WM_LBUTTONUP => .{ .up = withButton(s, .primary) },
                WM_RBUTTONDOWN => .{ .down = withButton(s, .secondary) },
                WM_RBUTTONUP => .{ .up = withButton(s, .secondary) },
                WM_MBUTTONDOWN => .{ .down = withButton(s, .middle) },
                else => .{ .up = withButton(s, .middle) },
            };
        },
        WM_MOUSEWHEEL, WM_MOUSEHWHEEL => {
            // HIWORD(wParam) is the signed delta, 120 per detent; a high-resolution wheel sends fractions.
            const delta: i64 = @as(i16, @truncate(@as(isize, @bitCast(wparam)) >> 16));
            if (delta == 0) return null;
            const p = coords.signedFromLParam(space, lparam);
            var w = prism.WheelSample{
                .x = clampLimit(@as(i64, p.x) + ctx.client_from_screen.x),
                .y = clampLimit(@as(i64, p.y) + ctx.client_from_screen.y),
                .mods = mods,
            };
            if (msg == WM_MOUSEWHEEL) {
                // Forward (away from the user, positive) scrolls toward earlier content: prism's dy is the
                // other way. Line units are 120ths: delta (120 per detent) times lines per detent.
                if (ctx.wheel_lines == 0) return null;
                if (ctx.wheel_lines == WHEEL_PAGESCROLL) {
                    w.unit = .page;
                    w.dy = clampLimit(-delta);
                } else {
                    w.dy = clampLimit(-delta * @as(i64, ctx.wheel_lines));
                }
            } else {
                // Positive is right (toward later content), in characters.
                if (ctx.wheel_chars == 0) return null;
                w.dx = clampLimit(delta * @as(i64, ctx.wheel_chars));
            }
            return .{ .wheel = w };
        },
        WM_MOUSELEAVE => return .leave,
        WM_CAPTURECHANGED => return .cancel,
        else => return null,
    }
}

/// `TrackMouseEvent(TME_LEAVE)` is one-shot: armed on the first move after a leave (or at the start), spent by
/// WM_MOUSELEAVE. `moved` is true when the caller must arm it now.
pub const Tracker = struct {
    armed: bool = false,

    pub fn moved(self: *Tracker) bool {
        if (self.armed) return false;
        self.armed = true;
        return true;
    }

    pub fn left(self: *Tracker) void {
        self.armed = false;
    }
};

pub const CaptureAction = enum { none, set, release };

/// Whether the window owes a `SetCapture` or `ReleaseCapture` now. `want` is the router's answer after the
/// message (a control holds capture, or a button is still down: its release must reach us even outside the
/// client area, or the press never ends); `have` is whether the window holds the OS capture.
pub fn captureAction(want: bool, have: bool) CaptureAction {
    if (want and !have) return .set;
    if (!want and have) return .release;
    return .none;
}

/// Whether an owner-draw island repaints (and the model is pushed) after a routed message: when the router consumed it or
/// moved the hover, and on every press edge (a down, an up, a cancel can change what is drawn without either flag). A plain
/// move over a control that neither takes it nor changes the hover repaints nothing: a mouse move arrives at the pointer rate.
pub fn islandRepaint(in: prism.PointerInput, consumed: bool, hover_changed: bool) bool {
    if (consumed or hover_changed) return true;
    return switch (in) {
        .down, .up, .cancel => true,
        else => false,
    };
}

/// The wheel as a control sees it, with Shift turning a vertical wheel horizontal as the router does. For a
/// native host (the `.scrollviewer` child window) that scrolls through `Control.on_wheel` directly.
pub fn wheelEvent(w: prism.WheelSample) prism.WheelEvent {
    var ev = prism.WheelEvent{ .dx = w.dx, .dy = w.dy, .unit = w.unit, .mods = w.mods };
    if (w.mods.shift and ev.dx == 0) {
        ev.dx = ev.dy;
        ev.dy = 0;
    }
    return ev;
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

fn lp(x: i16, y: i16) isize {
    const ux: u16 = @bitCast(x);
    const uy: u16 = @bitCast(y);
    return @bitCast(@as(usize, ux) | (@as(usize, uy) << 16));
}

fn wp(delta: i16, keys: usize) usize {
    const ud: u16 = @bitCast(delta);
    return (@as(usize, ud) << 16) | keys;
}

test "decode: each button message maps to its edge, button and position" {
    const cases = [_]struct { msg: u32, down: bool, b: prism.MouseButton }{
        .{ .msg = WM_LBUTTONDOWN, .down = true, .b = .primary },
        .{ .msg = WM_LBUTTONUP, .down = false, .b = .primary },
        .{ .msg = WM_RBUTTONDOWN, .down = true, .b = .secondary },
        .{ .msg = WM_RBUTTONUP, .down = false, .b = .secondary },
        .{ .msg = WM_MBUTTONDOWN, .down = true, .b = .middle },
        .{ .msg = WM_MBUTTONUP, .down = false, .b = .middle },
    };
    for (cases) |k| {
        const in = decode(.host_px, k.msg, 0, lp(12, 34), .{}).?;
        try testing.expect(if (k.down) in == .down else in == .up);
        const s = if (k.down) in.down else in.up;
        try testing.expectEqual(k.b, s.button);
        try testing.expectEqual(@as(i32, 12), s.x);
        try testing.expectEqual(@as(i32, 34), s.y);
    }
}

test "decode: a move is a move, and its coordinates are signed (a drag past the top-left edge)" {
    const in = decode(.host_px, WM_MOUSEMOVE, 0, lp(-5, -300), .{}).?;
    try testing.expect(in == .move);
    try testing.expectEqual(@as(i32, -5), in.move.x);
    try testing.expectEqual(@as(i32, -300), in.move.y);
}

test "decode: modifiers come from the MK_ flags and the caller's Alt and Windows-key state" {
    const in = decode(.host_px, WM_LBUTTONDOWN, MK_SHIFT, lp(1, 1), .{ .alt = true }).?;
    try testing.expect(in.down.mods.shift and in.down.mods.alt);
    try testing.expect(!in.down.mods.ctrl and !in.down.mods.meta);
    const c = decode(.host_px, WM_MOUSEMOVE, MK_CONTROL, lp(1, 1), .{}).?;
    try testing.expect(c.move.mods.ctrl and !c.move.mods.shift);
}

test "decode: leave and a lost capture map; an unrelated message maps to null" {
    try testing.expect(decode(.host_px, WM_MOUSELEAVE, 0, 0, .{}).? == .leave);
    try testing.expect(decode(.host_px, WM_CAPTURECHANGED, 0, 0, .{}).? == .cancel);
    try testing.expectEqual(@as(?prism.PointerInput, null), decode(.host_px, 0x0100, 0x41, 0, .{})); // WM_KEYDOWN
    try testing.expectEqual(@as(?prism.PointerInput, null), decode(.host_px, 0x0203, 0, lp(1, 1), .{})); // WM_LBUTTONDBLCLK
    try testing.expectEqual(@as(?prism.PointerInput, null), decode(.host_px, 0x0000, 0, 0, .{}));
}

test "decode: a wheel detent is 3 lines in 120ths; forward (positive) is toward earlier content" {
    const back = decode(.host_px, WM_MOUSEWHEEL, wp(-120, 0), lp(0, 0), .{}).?.wheel;
    try testing.expectEqual(@as(i32, 360), back.dy);
    try testing.expectEqual(prism.WheelUnit.line, back.unit);
    try testing.expectEqual(@as(i32, 0), back.dx);
    const fwd = decode(.host_px, WM_MOUSEWHEEL, wp(120, 0), lp(0, 0), .{ .wheel_lines = 5 }).?.wheel;
    try testing.expectEqual(@as(i32, -600), fwd.dy);
}

test "decode: WHEEL_PAGESCROLL is a page unit, one page per detent" {
    const w = decode(.host_px, WM_MOUSEWHEEL, wp(-120, 0), lp(0, 0), .{ .wheel_lines = WHEEL_PAGESCROLL }).?.wheel;
    try testing.expectEqual(prism.WheelUnit.page, w.unit);
    try testing.expectEqual(@as(i32, 120), w.dy);
}

test "decode: WM_MOUSEHWHEEL is dx, positive to the right; a zero setting or a zero delta routes nothing" {
    const w = decode(.host_px, WM_MOUSEHWHEEL, wp(120, 0), lp(0, 0), .{ .wheel_chars = 2 }).?.wheel;
    try testing.expectEqual(@as(i32, 240), w.dx);
    try testing.expectEqual(@as(i32, 0), w.dy);
    try testing.expectEqual(@as(?prism.PointerInput, null), decode(.host_px, WM_MOUSEWHEEL, wp(-120, 0), lp(0, 0), .{ .wheel_lines = 0 }));
    try testing.expectEqual(@as(?prism.PointerInput, null), decode(.host_px, WM_MOUSEHWHEEL, wp(120, 0), lp(0, 0), .{ .wheel_chars = 0 }));
    try testing.expectEqual(@as(?prism.PointerInput, null), decode(.host_px, WM_MOUSEWHEEL, wp(0, 0), lp(0, 0), .{}));
}

test "decode: a wheel's screen point is made client-relative (negative screen coordinates too)" {
    // The client origin is at screen (-1900, 40): ScreenToClient maps (0,0) to (1900, -40).
    const off = Ctx{ .client_from_screen = .{ .x = 1900, .y = -40 } };
    const w = decode(.host_px, WM_MOUSEWHEEL, wp(-120, 0), lp(-1800, 140), off).?.wheel;
    try testing.expectEqual(@as(i32, 100), w.x);
    try testing.expectEqual(@as(i32, 100), w.y);
    // A button message's point is already client: the offset is for the wheel alone.
    const m = decode(.host_px, WM_MOUSEMOVE, 0, lp(7, 8), off).?.move;
    try testing.expectEqual(@as(i32, 7), m.x);
}

test "decode: half-detent wheel messages accumulate to whole rows across messages" {
    // A high-resolution wheel sends 60 at a time. At one line per detent, two of them are one row.
    var acc = prism.WheelAccum{};
    const c = Ctx{ .wheel_lines = 1 };
    const a = decode(.host_px, WM_MOUSEWHEEL, wp(-60, 0), lp(0, 0), c).?.wheel;
    const b = decode(.host_px, WM_MOUSEWHEEL, wp(-60, 0), lp(0, 0), c).?.wheel;
    try testing.expectEqual(@as(i32, 0), acc.take(a.dy, a.unit, .{}));
    try testing.expectEqual(@as(i32, 1), acc.take(b.dy, b.unit, .{}));
    // Three 40s at the default three lines per detent are one detent: three rows once summed.
    var acc2 = prism.WheelAccum{};
    var rows: i32 = 0;
    var n: usize = 0;
    while (n < 3) : (n += 1) {
        const t = decode(.host_px, WM_MOUSEWHEEL, wp(-40, 0), lp(0, 0), .{}).?.wheel;
        rows += acc2.take(t.dy, t.unit, .{});
    }
    try testing.expectEqual(@as(i32, 3), rows);
}

test "decode: the island space decodes the same message in island pixels" {
    const in = decode(.island_px, WM_LBUTTONDOWN, 0, lp(-3, 9), .{}).?;
    try testing.expectEqual(@as(i32, -3), in.down.x);
}

test "Tracker: armed by the first move, once, until a leave spends it" {
    var t = Tracker{};
    try testing.expect(t.moved());
    try testing.expect(!t.moved());
    t.left();
    try testing.expect(t.moved());
}

test "captureAction: set while wanted and not held, release when held and no longer wanted, else nothing" {
    try testing.expectEqual(CaptureAction.set, captureAction(true, false));
    try testing.expectEqual(CaptureAction.release, captureAction(false, true));
    try testing.expectEqual(CaptureAction.none, captureAction(true, true));
    try testing.expectEqual(CaptureAction.none, captureAction(false, false));
}

test "wheelEvent: Shift turns a vertical wheel horizontal; with a dx already it leaves both" {
    const sh = wheelEvent(.{ .x = 0, .y = 0, .dy = 360, .mods = .{ .shift = true } });
    try testing.expectEqual(@as(i32, 360), sh.dx);
    try testing.expectEqual(@as(i32, 0), sh.dy);
    const both = wheelEvent(.{ .x = 0, .y = 0, .dx = 120, .dy = 360, .mods = .{ .shift = true } });
    try testing.expectEqual(@as(i32, 120), both.dx);
    try testing.expectEqual(@as(i32, 360), both.dy);
    const plain = wheelEvent(.{ .x = 0, .y = 0, .dy = 360 });
    try testing.expectEqual(@as(i32, 360), plain.dy);
}

test "islandRepaint: a move or wheel that changed nothing repaints nothing; consumption, hover and press edges do" {
    const m: prism.PointerInput = .{ .move = .{ .x = 1, .y = 1 } };
    const w: prism.PointerInput = .{ .wheel = .{ .x = 1, .y = 1, .dy = 120 } };
    const d: prism.PointerInput = .{ .down = .{ .x = 1, .y = 1 } };
    try testing.expect(!islandRepaint(m, false, false));
    try testing.expect(!islandRepaint(w, false, false));
    try testing.expect(!islandRepaint(.leave, false, false));
    try testing.expect(islandRepaint(m, true, false));
    try testing.expect(islandRepaint(m, false, true));
    try testing.expect(islandRepaint(w, true, false));
    try testing.expect(islandRepaint(d, false, false));
    try testing.expect(islandRepaint(.{ .up = .{ .x = 1, .y = 1 } }, false, false));
    try testing.expect(islandRepaint(.cancel, false, false));
}
