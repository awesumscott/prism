//! `TimePicker` — 24-hour hour:minute selection via two spinner fields.
//!
//! Renders as `HH:MM ^v` (ascii7) / `HH:MM ▲▼` (unicode): the formatted time followed by up/down
//! glyphs from the active (focused) field. Tab moves between the two internal fields (hour, minute).
//! Up/Down (or Right/Left for a spinner) increment/decrement the active field with wraparound:
//! hour wraps 23→0 / 0→23, minute wraps 59→0 / 0→59.
//!
//! Optional `Signal(u8)` bindings for hour and minute follow the NumericUpDown pattern.
//!
//! **Semantic face**: `role = .field`, focusable. No native widget (`widget = null`).
//! **Composite**: single row, measures to `HH:MM ^v` = 8 columns minimum.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

/// Minimum width: "HH:MM ^v" = 8 columns.
pub const TIME_PICKER_W: u16 = 8;

/// Which inner field is active.
const Field = enum { hour, minute };

pub const TimePicker = struct {
    control: Control,
    hour: u8 = 0,   // 0–23
    minute: u8 = 0, // 0–59
    /// Which field is currently active for key input.
    active: Field = .hour,
    /// Optional bound signals.
    hour_sig: ?*Signal(u8) = null,
    minute_sig: ?*Signal(u8) = null,
    /// Per-instance foreground override.
    fg: Color = .default,
    /// Optional on_change: fires when either field changes.
    on_change: ?*const fn (*Control, hour: u8, minute: u8, ctx: ?*anyopaque) void = null,
    /// Backend-selection opt-in (mirrors `Button.native_paint`). When `true` AND the theme is pixel-capable
    /// (`Theme.pixel != null`), the native `paint` body draws a SUNKEN time field (formatted `HH:MM`) + a
    /// raised up/down spin affordance via `paintFn` instead of CellAdapter rasterization. The CELL `render`
    /// path is UNTOUCHED. S7 generalizes the per-control bool into a per-surface policy.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite cell control
    };

    pub fn init(hour: u8, minute: u8) TimePicker {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .on_key = onKey,
            },
            .hour = @min(hour, 23),
            .minute = @min(minute, 59),
        };
    }

    // ── Signal binding ────────────────────────────────────────────────────────────────────────────

    pub fn bindHour(self: *TimePicker, sig: *Signal(u8)) void {
        if (self.hour_sig) |old| old.unsubscribe(&self.control);
        self.hour_sig = sig;
        sig.subscribe(&self.control, .visual);
        self.hour = @min(sig.get(), 23);
    }

    pub fn bindMinute(self: *TimePicker, sig: *Signal(u8)) void {
        if (self.minute_sig) |old| old.unsubscribe(&self.control);
        self.minute_sig = sig;
        sig.subscribe(&self.control, .visual);
        self.minute = @min(sig.get(), 59);
    }

    pub fn unbindHour(self: *TimePicker) void {
        if (self.hour_sig) |s| { s.unsubscribe(&self.control); self.hour_sig = null; }
    }

    pub fn unbindMinute(self: *TimePicker) void {
        if (self.minute_sig) |s| { s.unsubscribe(&self.control); self.minute_sig = null; }
    }

    pub fn currentHour(self: *const TimePicker) u8 {
        return if (self.hour_sig) |s| @min(s.get(), 23) else self.hour;
    }

    pub fn currentMinute(self: *const TimePicker) u8 {
        return if (self.minute_sig) |s| @min(s.get(), 59) else self.minute;
    }

    // ── mutations ─────────────────────────────────────────────────────────────────────────────────

    /// Set hour (clamps to 0–23, wraps if `wrap` is true). Fires signal + callback.
    pub fn setHour(self: *TimePicker, h: u8) void {
        const clamped: u8 = h % 24;
        const old = self.currentHour();
        self.hour = clamped;
        if (self.hour_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |f| f(&self.control, clamped, self.currentMinute(), self.control.ctx);
        }
    }

    /// Set minute (clamps to 0–59). Fires signal + callback.
    pub fn setMinute(self: *TimePicker, m: u8) void {
        const clamped: u8 = m % 60;
        const old = self.currentMinute();
        self.minute = clamped;
        if (self.minute_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |f| f(&self.control, self.currentHour(), clamped, self.control.ctx);
        }
    }

    /// Increment/decrement the active field by `delta` (±1), wrapping.
    pub fn adjustActive(self: *TimePicker, delta: i8) void {
        switch (self.active) {
            .hour => {
                const cur: i16 = self.currentHour();
                const next: u8 = @intCast(@mod(cur + delta + 24, 24));
                self.setHour(next);
            },
            .minute => {
                const cur: i16 = self.currentMinute();
                const next: u8 = @intCast(@mod(cur + delta + 60, 60));
                self.setMinute(next);
            },
        }
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c; _ = ctx;
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        return .{
            .w = @min(TIME_PICKER_W, avail.w),
            .h = @min(1, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c; _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TimePicker = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end_x = r.x +| r.w;

        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);

        // "HH" — accent if hour is active+focused
        const h_col: Color = if (c.sem_state.focused and self.active == .hour) accent else base;
        const m_col: Color = if (c.sem_state.focused and self.active == .minute) accent else base;

        var buf: [5]u8 = undefined;
        const time_str = std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}", .{
            self.currentHour(),
            self.currentMinute(),
        }) catch "??:??";
        // Render HH in h_col, ":" in border, MM in m_col
        const hh = time_str[0..2];
        const colon = time_str[2..3];
        const mm = time_str[3..5];
        var x = render.drawText(s, r.x, r.y, end_x, hh, h_col);
        x = render.drawText(s, x, r.y, end_x, colon, border);
        x = render.drawText(s, x, r.y, end_x, mm, m_col);
        if (x >= end_x) return;
        x = render.drawText(s, x, r.y, end_x, " ", base);

        const tier = glyphs.current();
        const up_g: []const u8 = switch (tier) { .ascii7 => "^", .cp437, .unicode => "\xe2\x96\xb2" };
        const dn_g: []const u8 = switch (tier) { .ascii7 => "v", .cp437, .unicode => "\xe2\x96\xbc" };
        x = render.drawText(s, x, r.y, end_x, up_g, border);
        _ = render.drawText(s, x, r.y, end_x, dn_g, border);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel theme;
    /// a cell-only theme NEVER engages (closes the no-crash red-team case before any pixel primitive runs).
    pub fn paintEngages(self: *const TimePicker, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (Projection 2) — the native spin-field look: a SUNKEN edit field showing the
    /// formatted `HH:MM` (the active sub-field inked accent when focused), with a RAISED up/down spin
    /// affordance (two chevrons composed from `fillRect` rows — no triangle primitive) at the right. No-op
    /// fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TimePicker = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // 1) Sunken recessed field.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);
        painter.sunkenFrame(r, lit_c, dark_c, m.bevel_width);

        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);

        // 2) Raised up/down spin affordance at the right: two stacked half-height boxes with chevrons.
        const aff_w = @min(lh, r.w / 4);
        if (aff_w >= 4 and r.h > 2 *| @as(u32, m.bevel_width)) {
            const aff_x = r.x +| r.w -| aff_w -| @as(u32, m.bevel_width);
            const aff_y = r.y +| @as(u32, m.bevel_width);
            const aff_h = r.h -| 2 *| @as(u32, m.bevel_width);
            const up = PixelRect{ .x = aff_x, .y = aff_y, .w = aff_w, .h = aff_h / 2 };
            const dn = PixelRect{ .x = aff_x, .y = aff_y +| aff_h / 2, .w = aff_w, .h = aff_h -| aff_h / 2 };
            const fg_rgba = painter.resolveColor(theme.color(.fg), false);
            painter.fillRect(up, bg_rgba);
            painter.bevelFrame(up, lit_c, dark_c, m.bevel_width);
            drawChevron(painter, up, fg_rgba, true);
            painter.fillRect(dn, bg_rgba);
            painter.bevelFrame(dn, lit_c, dark_c, m.bevel_width);
            drawChevron(painter, dn, fg_rgba, false);
        }

        // 3) The formatted time text, active sub-field accent-inked when focused.
        const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
        const accent = theme.color(.accent);
        const h_col: Color = if (c.sem_state.focused and self.active == .hour) accent else base;
        const m_col: Color = if (c.sem_state.focused and self.active == .minute) accent else base;
        const border_rgba = painter.resolveColor(theme.color(.border), false);
        var buf: [5]u8 = undefined;
        const time_str = std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}", .{ self.currentHour(), self.currentMinute() }) catch "??:??";
        const tx = r.x +| pad;
        const ty = r.y +| pad;
        const adv = @as(u32, painter.ps.metrics.textWidth(null, "0"));
        painter.drawText(tx, ty, time_str[0..2], painter.resolveColor(h_col, false), bg_rgba);
        painter.drawText(tx +| 2 *| adv, ty, time_str[2..3], border_rgba, bg_rgba);
        painter.drawText(tx +| 3 *| adv, ty, time_str[3..5], painter.resolveColor(m_col, false), bg_rgba);
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *TimePicker = @fieldParentPtr("control", c);
        switch (key) {
            '\t' => { // Tab: cycle hour → minute → (let FocusRing handle it on second Tab)
                if (self.active == .hour) {
                    self.active = .minute;
                    self.control.invalidate(.visual);
                    return true; // consumed: moved to minute
                }
                return false; // pass to FocusRing
            },
            0xF003, 0xF005 => { // Up / Right → increment
                self.adjustActive(1); return true;
            },
            0xF002, 0xF004 => { // Down / Left → decrement
                self.adjustActive(-1); return true;
            },
            0xF006 => { // Home → zero the active field
                if (self.active == .hour) self.setHour(0) else self.setMinute(0);
                return true;
            },
            0xF007 => { // End → max the active field
                if (self.active == .hour) self.setHour(23) else self.setMinute(59);
                return true;
            },
            else => return false,
        }
    }
};

/// Draw a chevron centered in `box`, composed from narrowing/widening `fillRect` rows (no triangle
/// primitive exists). `up = true` points up (widens downward); `up = false` points down (narrows
/// downward) — the spin-button affordance.
fn drawChevron(painter: *PixelPainter, box: PixelRect, color: pixel_surface.Rgba, up: bool) void {
    const half = @min(box.w, box.h) / 4;
    if (half == 0) return;
    const cx = box.x +| box.w / 2;
    const y0 = box.y +| box.h / 2 -| half / 2;
    var i: u32 = 0;
    while (i < half) : (i += 1) {
        const rows_from_point = if (up) (half -| i) else (i +| 1);
        const w = rows_from_point *| 2;
        if (w == 0) continue;
        painter.fillRect(.{ .x = cx -| (w / 2), .y = y0 +| i, .w = w, .h = 1 }, color);
    }
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TimePicker: init clamps hour/minute to valid range" {
    const tp = TimePicker.init(25, 61); // both out of range
    try testing.expectEqual(@as(u8, 23), tp.currentHour()); // clamped to 23
    try testing.expectEqual(@as(u8, 59), tp.currentMinute()); // clamped to 59
}

test "TimePicker: setHour/setMinute wrap via modulo" {
    var tp = TimePicker.init(0, 0);
    // setHour wraps: %24
    tp.setHour(24); // 24 % 24 = 0
    try testing.expectEqual(@as(u8, 0), tp.currentHour());
    tp.setHour(25); // 25 % 24 = 1
    try testing.expectEqual(@as(u8, 1), tp.currentHour());
    // setMinute wraps: %60
    tp.setMinute(60); // 60 % 60 = 0
    try testing.expectEqual(@as(u8, 0), tp.currentMinute());
    tp.setMinute(61);
    try testing.expectEqual(@as(u8, 1), tp.currentMinute());
}

test "TimePicker: adjustActive wraps at both ends (hour field)" {
    var tp = TimePicker.init(0, 0);
    tp.active = .hour;
    tp.adjustActive(-1); // 0 - 1 wraps to 23
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    tp.adjustActive(1);  // 23 + 1 wraps to 0
    try testing.expectEqual(@as(u8, 0), tp.currentHour());
}

test "TimePicker: adjustActive wraps at both ends (minute field)" {
    var tp = TimePicker.init(12, 0);
    tp.active = .minute;
    tp.adjustActive(-1); // 0 - 1 wraps to 59
    try testing.expectEqual(@as(u8, 59), tp.currentMinute());
    tp.adjustActive(1);  // 59 + 1 wraps to 0
    try testing.expectEqual(@as(u8, 0), tp.currentMinute());
}

test "TimePicker: Up/Down/Left/Right keys adjust active field; Home=0, End=max" {
    var tp = TimePicker.init(12, 30);
    tp.active = .hour;
    try testing.expect(tp.control.on_key.?(&tp.control, 0xF003)); // Up → 13
    try testing.expectEqual(@as(u8, 13), tp.currentHour());
    try testing.expect(tp.control.on_key.?(&tp.control, 0xF002)); // Down → 12
    try testing.expectEqual(@as(u8, 12), tp.currentHour());
    try testing.expect(tp.control.on_key.?(&tp.control, 0xF006)); // Home → 0
    try testing.expectEqual(@as(u8, 0), tp.currentHour());
    try testing.expect(tp.control.on_key.?(&tp.control, 0xF007)); // End → 23
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    // switch to minute
    tp.active = .minute;
    try testing.expect(tp.control.on_key.?(&tp.control, 0xF007)); // End → 59
    try testing.expectEqual(@as(u8, 59), tp.currentMinute());
}

test "TimePicker: Tab cycles hour→minute; second Tab passes through" {
    var tp = TimePicker.init(0, 0);
    tp.active = .hour;
    try testing.expect(tp.control.on_key.?(&tp.control, '\t')); // consumed: hour→minute
    try testing.expectEqual(Field.minute, tp.active);
    try testing.expect(!tp.control.on_key.?(&tp.control, '\t')); // not consumed: pass to FocusRing
}

test "TimePicker: on_change fires on hour + minute change, not on same value" {
    const Ctx = struct { last_h: u8, last_m: u8, count: u32 };
    var ctx_data = Ctx{ .last_h = 0, .last_m = 0, .count = 0 };
    var tp = TimePicker.init(12, 30);
    tp.on_change = struct {
        fn f(c: *Control, h: u8, m: u8, ctx: ?*anyopaque) void {
            _ = c;
            const cx: *Ctx = @ptrCast(@alignCast(ctx.?));
            cx.last_h = h; cx.last_m = m; cx.count += 1;
        }
    }.f;
    tp.control.ctx = &ctx_data;
    tp.setHour(15);
    try testing.expectEqual(@as(u8, 15), ctx_data.last_h);
    try testing.expectEqual(@as(u32, 1), ctx_data.count);
    tp.setHour(15); // same — no callback
    try testing.expectEqual(@as(u32, 1), ctx_data.count);
    tp.setMinute(45);
    try testing.expectEqual(@as(u8, 45), ctx_data.last_m);
    try testing.expectEqual(@as(u32, 2), ctx_data.count);
}

test "TimePicker: signal binding — hour sig drives control + invalidates; unbind stops it" {
    var sig = Signal(u8).init(10);
    var tp = TimePicker.init(0, 0);
    tp.bindHour(&sig);
    tp.control.needs_render = false;
    sig.set(18);
    try testing.expect(tp.control.needs_render);
    try testing.expectEqual(@as(u8, 18), tp.currentHour());
    tp.unbindHour();
    tp.control.needs_render = false;
    sig.set(22);
    try testing.expect(!tp.control.needs_render);
}

test "TimePicker: renders HH:MM ^v in ascii7" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var tp = TimePicker.init(14, 5);
    _ = tp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    tp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    tp.control.render(&s);
    // "14:05 ^v" at x=0..7
    try testing.expectEqualStrings("1", s.at(0, 0).glyph());
    try testing.expectEqualStrings("4", s.at(1, 0).glyph());
    try testing.expectEqualStrings(":", s.at(2, 0).glyph());
    try testing.expectEqualStrings("0", s.at(3, 0).glyph());
    try testing.expectEqualStrings("5", s.at(4, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(5, 0).glyph());
    try testing.expectEqualStrings("^", s.at(6, 0).glyph());
    try testing.expectEqualStrings("v", s.at(7, 0).glyph());
}

test "TimePicker: role = .field, focusable, no native widget" {
    const tp = TimePicker.init(0, 0);
    try testing.expectEqual(core.Role.field, tp.control.role);
    try testing.expect(tp.control.on_key != null);
    try testing.expect(tp.control.vtable.widget == null);
}

// ── native pixel paint — the sunken time field + spin affordance (rendering Projection 2) ───────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "TimePicker native paint: a sunken field + the formatted time inked (the defining feature)" {
    var tp = TimePicker.init(14, 5);
    tp.native_paint = true;
    tp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    tp.control.paint(&painter, tp.control.rect, &native_test_theme);
    // Sunken field: top-left band reads bevel_dark (shadow).
    try testing.expectEqual(rgbaOf(.red, false), ps.get(0, 0));
    // The time text inks fg (green) somewhere on the field.
    const fg = rgbaOf(.green, false);
    var found = false;
    var y: u32 = 0;
    while (y < 16 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 80) : (x += 1) {
            if (ps.get(x, y) == fg) { found = true; break; }
        }
    }
    try testing.expect(found);
}

test "TimePicker native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var tp = TimePicker.init(14, 5);
    tp.native_paint = true;
    tp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!tp.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    tp.control.paint(&painter, tp.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TimePicker native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var tp = TimePicker.init(14, 5); // native_paint = false (default)
    _ = tp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    tp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    tp.control.render(&s);
    try testing.expectEqualStrings("1", s.at(0, 0).glyph()); // "14:05 ^v" header unchanged
    try testing.expectEqualStrings(":", s.at(2, 0).glyph());
}
