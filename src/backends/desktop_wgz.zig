//! The adapters from wgz's input vocabulary to `desktop_core.ShellEvent` ("desktop-host.md" items 6, 8, 10):
//! pure functions, no window, no thread, no present. prism's `Key`, `Mods` and pointer types stay prism's and
//! wgz's stay wgz's; the keys are matched by tag name at comptime (both enums use the DOM `code` names), so
//! neither table can drift from the other unnoticed and no third list exists. Built only under
//! `-Ddesktop=wgz`, and tested by `zig build test -Ddesktop=wgz`.

const std = @import("std");
const prism = @import("prism");
const core = @import("prism_desktop");
const wgz = @import("wgz");

const input = wgz.input;
pub const ShellEvent = core.ShellEvent;

// ── keys ──────────────────────────────────────────────────────────────────────────────────────────

/// Every wgz key's prism key by tag name, or null when prism has none (`unidentified`, the lock and print keys).
const key_table = blk: {
    const names = @typeInfo(input.Key).@"enum".field_names;
    var t: [names.len]?prism.Key = undefined;
    for (names, 0..) |n, i| t[i] = if (@hasField(prism.Key, n)) @field(prism.Key, n) else null;
    break :blk t;
};

/// The prism keys wgz has no key for: nothing wgz sends maps to them. Empty since wgz gained `intl_ro`; kept so
/// that a prism key wgz lacks that is not named here does not compile, and so the test notices when wgz gains one.
const no_wgz_source = [_]prism.Key{};

fn hasWgzSource(comptime k: prism.Key) bool {
    return @hasField(input.Key, @tagName(k));
}

comptime {
    for (@typeInfo(prism.Key).@"enum".field_names) |n| {
        const k = @field(prism.Key, n);
        if (!hasWgzSource(k) and std.mem.indexOfScalar(prism.Key, &no_wgz_source, k) == null)
            @compileError("prism.Key." ++ n ++ " has no wgz.input.Key of that name; name it in no_wgz_source or add it to wgz");
    }
}

/// The prism key for a wgz key, or null (the event is dropped) when prism has no key of that name.
pub fn key(k: input.Key) ?prism.Key {
    return key_table[@backingInt(k)];
}

/// wgz's modifiers as prism's: `super` is `meta`; the Caps Lock toggle is not a modifier here.
pub fn mods(m: input.Mods) prism.Mods {
    return .{ .shift = m.shift, .ctrl = m.ctrl, .alt = m.alt, .meta = m.super };
}

/// A key transition as a shell event, or null for a key prism has none for. `char` is the character the press
/// types under the layout (wgz's `KeyEvent.char`, the DOM's `key`), 0 for a key that types none, and then the core
/// falls back to the key's US legend.
pub fn keyEvent(ev: input.KeyEvent) ?ShellEvent {
    const k = key(ev.key) orelse return null;
    const action: prism.KeyAction = if (ev.phase == .up) .up else if (ev.repeat) .repeat else .down;
    return .{ .key = .{ .key = k, .action = action, .mods = mods(ev.mods), .char = ev.char } };
}

/// The IME composition as a shell event: the text borrows from `p`, so it is valid while `p` is. A null cursor stays null.
pub fn preedit(p: *const input.Preedit) ShellEvent {
    return .{ .preedit = .{ .text = p.text(), .cursor = if (p.cursor) |c| .{ .start = c.start, .end = c.end } else null } };
}

// ── pointer ───────────────────────────────────────────────────────────────────────────────────────

/// The first-contact filter ("desktop-host.md" item 8): only the primary pointer reaches the session, as in the
/// browser. The first contact seen is the primary until it leaves or is cancelled; events from any other
/// contact (a second finger, a pen beside the mouse) are dropped.
pub const PrimaryPointer = struct {
    id: ?u32 = null,

    pub fn admit(self: *PrimaryPointer, ev: input.PointerEvent) bool {
        const id = self.id orelse blk: {
            // A contact that is already over is not a first contact.
            if (ev.phase == .leave or ev.phase == .cancel) return false;
            self.id = ev.id;
            break :blk ev.id;
        };
        if (id != ev.id) return false;
        if (ev.phase == .leave or ev.phase == .cancel) self.id = null;
        return true;
    }
};

fn button(b: input.Button) ?prism.MouseButton {
    return switch (b) {
        .primary => .primary,
        .secondary => .secondary,
        .middle => .middle,
        .none, .x1, .x2 => null, // prism has no extra buttons
    };
}

fn buttons(b: input.Buttons) prism.MouseButtons {
    return .{ .primary = b.primary, .secondary = b.secondary, .middle = b.middle };
}

const WheelStep = struct { dx: f32, dy: f32, unit: prism.WheelUnit };

fn perNotch(n: u32) f32 {
    return if (n == input.wheel_page) 120 else @as(f32, @floatFromInt(@min(n, 1000))) * 120;
}

/// 120ths per notch on each axis, and the unit: lines, or a page when the axis that moved is set to page scrolling.
fn wheelStep(ev: input.PointerEvent, m: input.Metrics) WheelStep {
    const page = if (ev.wheel_y != 0) m.lines_per_notch == input.wheel_page else m.chars_per_notch == input.wheel_page;
    return .{ .dx = perNotch(m.chars_per_notch), .dy = perNotch(m.lines_per_notch), .unit = if (page) .page else .line };
}

fn coord(v: f32) i32 {
    if (std.math.isNan(v)) return 0;
    return std.math.lossyCast(i32, @round(v));
}

/// A pointer event as a shell event, or null when `filter` drops it (not the primary contact), when it is a
/// `down` or `up` for a button prism lacks, or for a wheel with no travel. wgz reports the first button down
/// and the last up as `down` and `up`, and any other button change as a `move` naming the button: that move
/// becomes the button's own edge, down when the mask after the event holds it, up when it does not. `enter`
/// is a move to the position. A `wheel` is a travel in notches (`wheel_unit` says how the source measured them; a
/// fractional travel scales the same way): the system's lines per notch from `m` (`Metrics.lines_per_notch`, vertical;
/// `chars_per_notch`, horizontal), a page a notch when that is `wheel_page`, nothing when the user turned wheel
/// scrolling off (0). `dy` is positive toward later content (wgz's positive `wheel_y` is away from the user), in 120ths
/// of a line.
pub fn pointer(filter: *PrimaryPointer, ev: input.PointerEvent, m: input.Metrics) ?ShellEvent {
    if (!filter.admit(ev)) return null;
    const x = coord(ev.x);
    const y = coord(ev.y);
    const held = buttons(ev.buttons);
    switch (ev.phase) {
        .wheel => {
            const w = wheelStep(ev, m);
            const dx = coord(ev.wheel_x * w.dx);
            const dy = coord(-ev.wheel_y * w.dy);
            if (dx == 0 and dy == 0) return null;
            return .{ .wheel = .{ .x = x, .y = y, .dx = dx, .dy = dy, .unit = w.unit } };
        },
        .leave => return .{ .pointer = .{ .kind = .leave, .x = x, .y = y, .buttons = held } },
        .cancel => return .{ .pointer = .{ .kind = .cancel, .x = x, .y = y, .buttons = held } },
        .down, .up => {
            const b = button(ev.button) orelse if (ev.button == .none) prism.MouseButton.primary else return null;
            return .{ .pointer = .{ .kind = if (ev.phase == .down) .down else .up, .x = x, .y = y, .button = b, .buttons = held } };
        },
        .move, .enter => {
            if (ev.phase == .move) if (button(ev.button)) |b| {
                return .{ .pointer = .{ .kind = if (held.has(b)) .down else .up, .x = x, .y = y, .button = b, .buttons = held } };
            };
            return .{ .pointer = .{ .kind = .move, .x = x, .y = y, .buttons = held } };
        },
    }
}

// ── metrics ───────────────────────────────────────────────────────────────────────────────────────

/// The client size in physical pixels and the display scale in thousandths (0 when wgz reports none).
pub fn metrics(m: input.Metrics) ShellEvent {
    const max_dim: u32 = std.math.maxInt(u16);
    const scale_milli: u32 = if (std.math.isNan(m.scale) or m.scale <= 0)
        0
    else
        @intFromFloat(@round(@min(m.scale, 1000.0) * 1000.0));
    return .{ .resize = .{ .w = @intCast(@min(m.width, max_dim)), .h = @intCast(@min(m.height, max_dim)), .scale_milli = scale_milli } };
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "key: every prism key has a wgz key of its name, and every wgz key maps to its name or to nothing" {
    inline for (@typeInfo(prism.Key).@"enum".field_names) |n| {
        const k = @field(prism.Key, n);
        if (comptime hasWgzSource(k)) {
            try testing.expectEqual(@as(?prism.Key, k), key(@field(input.Key, n)));
        } else {
            // Only the named exceptions lack a source, and each is named because wgz really has no such key.
            try testing.expect(std.mem.indexOfScalar(prism.Key, &no_wgz_source, k) != null);
        }
    }
    inline for (no_wgz_source) |k| try testing.expect(!hasWgzSource(k));
    inline for (@typeInfo(input.Key).@"enum".field_names) |n| {
        const got = key(@field(input.Key, n));
        if (@hasField(prism.Key, n)) {
            try testing.expectEqualStrings(n, @tagName(got.?));
        } else {
            try testing.expectEqual(@as(?prism.Key, null), got);
        }
    }
    // wgz keys prism lacks map to nothing; the two orders differ, so an ordinal copy would be wrong.
    try testing.expectEqual(@as(?prism.Key, null), key(.unidentified));
    try testing.expectEqual(@as(?prism.Key, null), key(.pause));
    try testing.expectEqual(@as(?prism.Key, .context_menu), key(.context_menu));
    try testing.expect(@backingInt(input.Key.digit0) != @backingInt(prism.Key.digit0));
}

test "preedit maps text and cursor; a null cursor stays null" {
    const p = input.Preedit.fromUtf8("\xE3\x81\xAB\xE3\x81\xBB", .{ .start = 3, .end = 6 });
    const ev = preedit(&p).preedit;
    try std.testing.expectEqualStrings("\xE3\x81\xAB\xE3\x81\xBB", ev.text);
    try std.testing.expectEqual(prism.PreeditCursor{ .start = 3, .end = 6 }, ev.cursor.?);
    const q = input.Preedit.fromUtf8("a", null);
    try std.testing.expectEqual(@as(?prism.PreeditCursor, null), preedit(&q).preedit.cursor);
    try std.testing.expectEqual(@as(usize, 0), preedit(&input.Preedit{}).preedit.text.len);
}

test "mods: super is meta, caps is dropped" {
    try testing.expectEqual(prism.Mods{}, mods(.{}));
    try testing.expectEqual(prism.Mods{ .shift = true, .ctrl = true, .alt = true, .meta = true }, mods(.{ .shift = true, .ctrl = true, .alt = true, .super = true }));
    try testing.expectEqual(prism.Mods{}, mods(.{ .caps = true }));
    try testing.expectEqual(prism.Mods{ .meta = true }, mods(.{ .super = true }));
}

test "keyEvent: down, repeat and up carry the mapped key and mods; an unmapped key is dropped" {
    const d = keyEvent(.{ .key = .a, .phase = .down, .mods = .{ .super = true } }).?.key;
    try testing.expectEqual(prism.Key.a, d.key);
    try testing.expectEqual(prism.KeyAction.down, d.action);
    try testing.expect(d.mods.meta and !d.mods.ctrl);
    try testing.expectEqual(@as(u21, 0), d.char);
    try testing.expectEqual(@as(u21, 'A'), keyEvent(.{ .key = .a, .phase = .down, .char = 'A' }).?.key.char);
    try testing.expectEqual(@as(u21, 0x20AC), keyEvent(.{ .key = .digit4, .phase = .up, .char = 0x20AC }).?.key.char);
    try testing.expectEqual(prism.KeyAction.repeat, keyEvent(.{ .key = .a, .phase = .down, .repeat = true }).?.key.action);
    try testing.expectEqual(prism.KeyAction.up, keyEvent(.{ .key = .a, .phase = .up }).?.key.action);
    try testing.expect(keyEvent(.{ .key = .print_screen, .phase = .down }) == null);
}

fn pev(id: u32, phase: input.PointerPhase) input.PointerEvent {
    return .{ .id = id, .kind = .mouse, .phase = phase, .x = 10.4, .y = 20.6 };
}

/// `pointer` under wgz's default wheel settings (three lines, three characters).
fn ptr(f: *PrimaryPointer, ev: input.PointerEvent) ?ShellEvent {
    return pointer(f, ev, .{ .width = 0, .height = 0 });
}

test "pointer: the first contact is the primary; others are dropped until it leaves" {
    var f = PrimaryPointer{};
    try testing.expect(ptr(&f, pev(1, .move)) != null);
    try testing.expect(ptr(&f, pev(2, .down)) == null);
    try testing.expect(ptr(&f, pev(2, .move)) == null);
    try testing.expect(ptr(&f, pev(1, .down)) != null);
    try testing.expect(ptr(&f, pev(1, .leave)) != null);
    try testing.expect(ptr(&f, pev(2, .leave)) == null); // not over: not a first contact
    try testing.expect(ptr(&f, pev(2, .enter)) != null); // 2 is now the primary
    try testing.expect(ptr(&f, pev(1, .move)) == null);
    try testing.expect(ptr(&f, pev(2, .cancel)) != null);
    try testing.expect(ptr(&f, pev(1, .move)) != null);
}

test "pointer: phases, rounded position and the held mask" {
    var f = PrimaryPointer{};
    var e = pev(1, .down);
    e.buttons = .{ .primary = true };
    e.button = .primary;
    const d = ptr(&f, e).?.pointer;
    try testing.expectEqual(prism.PointerKind.down, d.kind);
    try testing.expectEqual(@as(i32, 10), d.x);
    try testing.expectEqual(@as(i32, 21), d.y);
    try testing.expectEqual(@as(?prism.MouseButton, .primary), d.button);
    try testing.expect(d.buttons.primary);
    try testing.expectEqual(prism.PointerKind.move, ptr(&f, pev(1, .enter)).?.pointer.kind);
    try testing.expectEqual(prism.PointerKind.move, ptr(&f, pev(1, .move)).?.pointer.kind);
    try testing.expectEqual(prism.PointerKind.up, ptr(&f, pev(1, .up)).?.pointer.kind);
    try testing.expectEqual(prism.PointerKind.cancel, ptr(&f, pev(1, .cancel)).?.pointer.kind);
    // A coordinate that is not a number or is far outside does not trap.
    var w = pev(1, .move);
    w.x = std.math.nan(f32);
    w.y = 1e30;
    const c = ptr(&f, w).?.pointer;
    try testing.expectEqual(@as(i32, 0), c.x);
    try testing.expectEqual(@as(i32, std.math.maxInt(i32)), c.y);
    try testing.expectEqual(prism.PointerKind.leave, ptr(&f, pev(1, .leave)).?.pointer.kind);
}

test "pointer: a button change reported with a move is that button's edge" {
    var f = PrimaryPointer{};
    var e = pev(1, .move);
    e.button = .secondary;
    e.buttons = .{ .primary = true, .secondary = true }; // second button pressed while the first is held
    const dn = ptr(&f, e).?.pointer;
    try testing.expectEqual(prism.PointerKind.down, dn.kind);
    try testing.expectEqual(@as(?prism.MouseButton, .secondary), dn.button);
    e.buttons = .{ .primary = true }; // and released while the first stays
    const up = ptr(&f, e).?.pointer;
    try testing.expectEqual(prism.PointerKind.up, up.kind);
    try testing.expectEqual(@as(?prism.MouseButton, .secondary), up.button);
    // A button prism lacks is not an edge: its move is a plain move, its down and up are dropped.
    e.button = .x1;
    try testing.expectEqual(prism.PointerKind.move, ptr(&f, e).?.pointer.kind);
    var x = pev(1, .down);
    x.button = .x2;
    try testing.expect(ptr(&f, x) == null);
}

test "wheel: three lines a notch in 120ths, away from the user is up" {
    var f = PrimaryPointer{};
    var e = pev(1, .wheel);
    e.wheel_y = 1; // one notch away from the user: content moves up, dy negative
    const w = ptr(&f, e).?.wheel;
    try testing.expectEqual(@as(i32, -360), w.dy);
    try testing.expectEqual(@as(i32, 0), w.dx);
    try testing.expectEqual(prism.WheelUnit.line, w.unit);
    try testing.expectEqual(@as(i32, 10), w.x);
    e.wheel_y = -0.5;
    e.wheel_x = 2;
    const h = ptr(&f, e).?.wheel;
    try testing.expectEqual(@as(i32, 180), h.dy);
    try testing.expectEqual(@as(i32, 720), h.dx);
    e.wheel_x = 0;
    e.wheel_y = 0;
    try testing.expect(ptr(&f, e) == null);
}

test "wheel: the system's lines and characters per notch, a page, and off" {
    var f = PrimaryPointer{};
    var e = pev(1, .wheel);
    e.wheel_y = -1;
    const five = pointer(&f, e, .{ .width = 0, .height = 0, .lines_per_notch = 5 }).?.wheel;
    try testing.expectEqual(@as(i32, 600), five.dy);
    try testing.expectEqual(prism.WheelUnit.line, five.unit);
    const page = pointer(&f, e, .{ .width = 0, .height = 0, .lines_per_notch = input.wheel_page }).?.wheel;
    try testing.expectEqual(@as(i32, 120), page.dy);
    try testing.expectEqual(prism.WheelUnit.page, page.unit);
    try testing.expect(pointer(&f, e, .{ .width = 0, .height = 0, .lines_per_notch = 0 }) == null);
    // The horizontal axis reads its own setting.
    e.wheel_y = 0;
    e.wheel_x = 1;
    const h = pointer(&f, e, .{ .width = 0, .height = 0, .lines_per_notch = 5, .chars_per_notch = 2 }).?.wheel;
    try testing.expectEqual(@as(i32, 240), h.dx);
    try testing.expectEqual(prism.WheelUnit.line, h.unit);
    // A fractional travel is proportional.
    e.wheel_x = 0;
    e.wheel_y = 0.25;
    try testing.expectEqual(@as(i32, -90), ptr(&f, e).?.wheel.dy);
}

test "metrics: size in physical pixels, scale in thousandths" {
    const r = metrics(.{ .width = 1920, .height = 1080, .scale = 1.5 }).resize;
    try testing.expectEqual(@as(u16, 1920), r.w);
    try testing.expectEqual(@as(u16, 1080), r.h);
    try testing.expectEqual(@as(u32, 1500), r.scale_milli);
    try testing.expectEqual(@as(u32, 1100), metrics(.{ .width = 1, .height = 1, .scale = 1.1 }).resize.scale_milli);
    try testing.expectEqual(@as(u32, 1000), metrics(.{ .width = 1, .height = 1 }).resize.scale_milli);
    try testing.expectEqual(@as(u32, 0), metrics(.{ .width = 1, .height = 1, .scale = 0 }).resize.scale_milli);
    try testing.expectEqual(@as(u16, 65535), metrics(.{ .width = 100_000, .height = 0 }).resize.w);
}

test "the build resolves -Dgpu-impl to the port on Linux and Windows unless it was named" {
    const o = @import("prism_build_options");
    try std.testing.expect(o.desktop_wgz);
    if (!o.gpu_impl_explicit) try std.testing.expectEqualStrings("port", o.gpu_impl);
}
