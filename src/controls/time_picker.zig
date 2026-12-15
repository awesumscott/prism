//! `TimePicker` — 24-hour hour:minute selection via two spinner fields.
//!
//! Renders as `HH:MM ^v` (ascii7) / `HH:MM ▲▼` (unicode): the formatted time followed by up/down
//! glyphs from the active (focused) field. The picker is one focus stop with `wants_tab`: Tab moves hour to
//! minute, and on minute it is declined so the ring moves on; Shift+Tab is always the ring's. Focus arriving
//! (`on_focus`) resets the active field to hour, so every visit starts there. `hour`/`minute` change only
//! through `setHour`/`setMinute`, which clamp to 0..23 / 0..59 as `init` does.
//! Up/Down (or Right/Left for a spinner) increment/decrement the active field with wraparound
//! (`adjustActive`): hour wraps 23→0 / 0→23, minute wraps 59→0 / 0→59.
//!
//! Optional `Signal(u8)` bindings for hour and minute follow the NumericUpDown pattern.
//!
//! **Semantic face**: `role = .field`, focusable. `WidgetKind.timepicker`; a target that does not realize it draws this control's own render / paint.
//! **Composite**: single row, measures to `HH:MM ^v` = 8 columns in cells; native, one control high, text plus a spin box.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Bound = @import("../reactivity/reactivity.zig").Bound;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

/// The clock text measured as digits (`HH:MM`: every hour and minute is two digits), and the two spin glyphs (one
/// column each, `^v` in ASCII).
const CLOCK = "00:00";
const SPIN = "^v";
/// The drawn cell-grid text: the clock, a space and the spin glyphs. `naturalW` measures exactly these parts.
const DRAWN = CLOCK ++ " " ++ SPIN;
/// Minimum width: the drawn text's columns.
pub const TIME_PICKER_W: u16 = DRAWN.len;

/// Which inner field is active.
const Field = enum { hour, minute };

pub const TimePicker = struct {
    control: Control,
    /// 0–23 / 0–59, the control's own (`.local`) or read through a bound `Signal(u8)` (`.sig`); written
    /// only through `setHour`/`setMinute` (and `init`), which clamp; read through `currentHour`/`currentMinute`.
    hour: Bound(u8) = Bound(u8).init(0),
    minute: Bound(u8) = Bound(u8).init(0),
    /// Which field is currently active for key input. Reset to `.hour` whenever focus arrives.
    active: Field = .hour,
    /// Optional on_change: fires when either field changes.
    on_change: ?*const fn (*Control, hour: u8, minute: u8, ctx: ?*anyopaque) void = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // `.timepicker`: realized by a target that maps it, else an island drawn by this control's own `render` / `paint`.
        .native = .{ .widget = widgetFn },
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TimePicker = @fieldParentPtr("control", c);
        return .{ .payload = .{ .timepicker = .{ .hour = self.currentHour(), .minute = self.currentMinute() } } };
    }

    pub fn init(hour: u8, minute: u8) TimePicker {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .on_keystroke = onKeystroke,
                .on_focus = onFocus,
                .wants_tab = true,
            },
            .hour = Bound(u8).init(@min(hour, 23)),
            .minute = Bound(u8).init(@min(minute, 59)),
        };
    }

    // ── Signal binding ────────────────────────────────────────────────────────────────────────────

    fn clampHour(h: u8) u8 {
        return @min(h, 23);
    }
    fn clampMinute(m: u8) u8 {
        return @min(m, 59);
    }

    pub fn bindHour(self: *TimePicker, sig: *Signal(u8)) error{TooManySubscribers}!void {
        try self.hour.bind(&self.control, sig, .visual);
        self.hour.local = clampHour(sig.get());
    }

    pub fn bindMinute(self: *TimePicker, sig: *Signal(u8)) error{TooManySubscribers}!void {
        try self.minute.bind(&self.control, sig, .visual);
        self.minute.local = clampMinute(sig.get());
    }

    /// BUG-4 (01M1TAHM6C): hour and minute may be bound to the SAME `Signal(u8)`, and `subscribe` keys its
    /// list by `*Control`, so the two share ONE subscriber entry. `Bound.unbindShared` drops that entry only
    /// when the sibling field is not still bound to the signal; otherwise unbinding one field would silently
    /// kill the other's invalidation.
    pub fn unbindHour(self: *TimePicker) void {
        self.hour.unbindShared(&self.control, &.{&self.minute});
        self.hour.local = clampHour(self.hour.local);
    }

    pub fn unbindMinute(self: *TimePicker) void {
        self.minute.unbindShared(&self.control, &.{&self.hour});
        self.minute.local = clampMinute(self.minute.local);
    }

    pub fn currentHour(self: *const TimePicker) u8 {
        return self.hour.get(clampHour);
    }

    pub fn currentMinute(self: *const TimePicker) u8 {
        return self.minute.get(clampMinute);
    }

    // ── mutations ─────────────────────────────────────────────────────────────────────────────────

    /// Set hour (clamps to 0–23, as `init` does). Fires signal + callback.
    pub fn setHour(self: *TimePicker, h: u8) void {
        const clamped: u8 = @min(h, 23);
        const old = self.currentHour();
        self.hour.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |f| f(&self.control, clamped, self.currentMinute(), self.control.ctx);
        }
    }

    /// Set minute (clamps to 0–59, as `init` does). Fires signal + callback.
    pub fn setMinute(self: *TimePicker, m: u8) void {
        const clamped: u8 = @min(m, 59);
        const old = self.currentMinute();
        self.minute.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |f| f(&self.control, self.currentHour(), clamped, self.control.ctx);
        }
    }

    /// Set hour and minute together (each clamps as in `setHour`/`setMinute`): one `on_change`, with the final pair, when either changed,
    /// so a host that sets a whole time (a native picker's single change) never shows a callback a time that was never the value.
    pub fn setTime(self: *TimePicker, h: u8, m: u8) void {
        const ch: u8 = @min(h, 23);
        const cm: u8 = @min(m, 59);
        const changed = ch != self.currentHour() or cm != self.currentMinute();
        self.hour.set(ch);
        self.minute.set(cm);
        if (!changed) return;
        self.control.invalidate(.visual);
        if (self.on_change) |f| f(&self.control, self.currentHour(), self.currentMinute(), self.control.ctx);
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
        _ = c;
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        // A native time picker has its own size (`PixelMetrics.time_picker_min`, win32's `DTM_GETIDEALSIZE`).
        if (ctx.pixel) |m| if (m.time_picker_min) |mn| return .{ .w = @min(mn.w, avail.w), .h = @min(mn.h, avail.h) };
        return .{
            .w = @min(naturalW(ctx), avail.w),
            .h = @min(ctx.nativeControlH(avail.h), avail.h),
        };
    }

    /// The `HH:MM` text plus the up/down affordance, in the context's unit: native, the field's inset twice,
    /// the text, and a square spin box one line high; cells, `"HH:MM "` and the two arrow glyphs
    /// (`TIME_PICKER_W`).
    pub fn naturalW(ctx: core.LayoutContext) u16 {
        if (ctx.pixel == null) return ctx.textWidth(CLOCK ++ " ") +| ctx.indicatorW(SPIN);
        return 2 *| ctx.fieldInset() +| ctx.textWidth(CLOCK) +| ctx.line_height;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TimePicker = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end_x = r.x +| r.w;

        const base: Color = s.theme.ink(.{});
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);

        // "HH" — accent if hour is active+focused
        const focused = c.focusLit(s.host_focused);
        const h_col: Color = if (focused and self.active == .hour) accent else base;
        const m_col: Color = if (focused and self.active == .minute) accent else base;

        var buf: [5]u8 = undefined;
        const time_str = std.mem.print(&buf, "{d:0>2}:{d:0>2}", .{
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

        x = render.drawText(s, x, r.y, end_x, glyphs.set(.spin_up), border);
        _ = render.drawText(s, x, r.y, end_x, glyphs.set(.spin_down), border);
    }

    /// Pixel-paint vtable body (Projection 2) — the native spin-field look: a SUNKEN edit field showing the
    /// formatted `HH:MM` (the active sub-field inked accent when focused), with a RAISED up/down spin
    /// affordance (NumericUpDown's `spinAffordance`) at the right. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TimePicker = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // Sunken value field (left) + the stacked spin buttons (right), NumericUpDown's own affordance.
        const split = painter.spinSplit(r);
        const inner = painter.sunkenField(split.field, theme, m, c.style.elevationOr(.recessed));
        const bg_rgba = painter.fill(theme, .bg);
        painter.spinAffordance(split.button, theme, m, painter.ink(theme, .fg));

        // 3) The formatted time text, active sub-field accent-inked when focused.
        const base: Color = theme.ink(.{});
        const accent = theme.color(.accent);
        const focused = c.focusLit(painter.ps.host_focused);
        const h_col: Color = if (focused and self.active == .hour) accent else base;
        const m_col: Color = if (focused and self.active == .minute) accent else base;
        const border_rgba = painter.ink(theme, .border);
        var buf: [5]u8 = undefined;
        const time_str = std.mem.print(&buf, "{d:0>2}:{d:0>2}", .{ self.currentHour(), self.currentMinute() }) catch "??:??";
        const tx = inner.x;
        const ty = inner.y;
        const adv = @as(u32, painter.ps.metrics.textWidth("0"));
        painter.drawText(tx, ty, time_str[0..2], painter.resolveColor(h_col, false), bg_rgba);
        painter.drawText(tx +| 2 *| adv, ty, time_str[2..3], border_rgba, bg_rgba);
        painter.drawText(tx +| 3 *| adv, ty, time_str[3..5], painter.resolveColor(m_col, false), bg_rgba);
    }

    /// Focus arrives on the hour field, so a refocus never resumes on a stale minute.
    fn onFocus(c: *Control, gained: bool) void {
        const self: *TimePicker = @fieldParentPtr("control", c);
        if (gained and self.active != .hour) {
            self.active = .hour;
            c.invalidate(.visual);
        }
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *TimePicker = @fieldParentPtr("control", c);
        switch (ks) {
            .text => return false,
            .chord => |ch| switch (ch.key) {
                .tab => { // Tab: hour → minute; on minute declined, so the ring moves on
                    if (ch.mods.shift) return false; // Shift+Tab is always the ring's (design rule 4)
                    if (self.active == .hour) {
                        self.active = .minute;
                        self.control.invalidate(.visual);
                        return true; // consumed: moved to minute
                    }
                    return false; // pass to FocusRing
                },
                .arrow_up, .arrow_right => { // Up / Right → increment
                    self.adjustActive(1);
                    return true;
                },
                .arrow_down, .arrow_left => { // Down / Left → decrement
                    self.adjustActive(-1);
                    return true;
                },
                .home => { // Home → zero the active field
                    if (self.active == .hour) self.setHour(0) else self.setMinute(0);
                    return true;
                },
                .end => { // End → max the active field
                    if (self.active == .hour) self.setHour(23) else self.setMinute(59);
                    return true;
                },
                else => return false,
            },
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TimePicker: init clamps hour/minute to valid range" {
    const tp = TimePicker.init(25, 61); // both out of range
    try testing.expectEqual(@as(u8, 23), tp.currentHour()); // clamped to 23
    try testing.expectEqual(@as(u8, 59), tp.currentMinute()); // clamped to 59
}

test "TimePicker: setHour/setMinute clamp, agreeing with init" {
    var tp = TimePicker.init(0, 0);
    tp.setHour(24);
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    tp.setHour(255);
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    tp.setMinute(60);
    try testing.expectEqual(@as(u8, 59), tp.currentMinute());
    const t2 = TimePicker.init(24, 60);
    try testing.expectEqual(tp.currentHour(), t2.currentHour());
    try testing.expectEqual(tp.currentMinute(), t2.currentMinute());
}

test "TimePicker: adjustActive wraps at both ends (hour field)" {
    var tp = TimePicker.init(0, 0);
    tp.active = .hour;
    tp.adjustActive(-1); // 0 - 1 wraps to 23
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    tp.adjustActive(1); // 23 + 1 wraps to 0
    try testing.expectEqual(@as(u8, 0), tp.currentHour());
}

test "TimePicker: adjustActive wraps at both ends (minute field)" {
    var tp = TimePicker.init(12, 0);
    tp.active = .minute;
    tp.adjustActive(-1); // 0 - 1 wraps to 59
    try testing.expectEqual(@as(u8, 59), tp.currentMinute());
    tp.adjustActive(1); // 59 + 1 wraps to 0
    try testing.expectEqual(@as(u8, 0), tp.currentMinute());
}

test "TimePicker: Up/Down/Left/Right keys adjust active field; Home=0, End=max" {
    var tp = TimePicker.init(12, 30);
    tp.active = .hour;
    try testing.expect(tp.control.keystroke(Keystroke.key(.arrow_up))); // Up → 13
    try testing.expectEqual(@as(u8, 13), tp.currentHour());
    try testing.expect(tp.control.keystroke(Keystroke.key(.arrow_down))); // Down → 12
    try testing.expectEqual(@as(u8, 12), tp.currentHour());
    try testing.expect(tp.control.keystroke(Keystroke.key(.home))); // Home → 0
    try testing.expectEqual(@as(u8, 0), tp.currentHour());
    try testing.expect(tp.control.keystroke(Keystroke.key(.end))); // End → 23
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    // switch to minute
    tp.active = .minute;
    try testing.expect(tp.control.keystroke(Keystroke.key(.end))); // End → 59
    try testing.expectEqual(@as(u8, 59), tp.currentMinute());
}

test "TimePicker: Tab cycles hour→minute; second Tab passes through" {
    var tp = TimePicker.init(0, 0);
    tp.active = .hour;
    try testing.expect(tp.control.keystroke(Keystroke.key(.tab))); // consumed: hour→minute
    try testing.expectEqual(Field.minute, tp.active);
    try testing.expect(!tp.control.keystroke(Keystroke.key(.tab))); // not consumed: pass to FocusRing
}

test "TimePicker: setTime is one change: one on_change with the final time, none for the same time, clamped like init" {
    const Ctx = struct { last_h: u8, last_m: u8, count: u32 };
    var ctx_data = Ctx{ .last_h = 0, .last_m = 0, .count = 0 };
    var tp = TimePicker.init(9, 30);
    tp.on_change = struct {
        fn f(c: *Control, h: u8, m: u8, ctx: ?*anyopaque) void {
            _ = c;
            const cx: *Ctx = @ptrCast(@alignCast(ctx.?));
            cx.last_h = h;
            cx.last_m = m;
            cx.count += 1;
        }
    }.f;
    tp.control.ctx = &ctx_data;
    tp.setTime(17, 45);
    try testing.expectEqual(@as(u32, 1), ctx_data.count); // never the mixed 17:30
    try testing.expectEqual(@as(u8, 17), ctx_data.last_h);
    try testing.expectEqual(@as(u8, 45), ctx_data.last_m);
    tp.setTime(17, 45);
    try testing.expectEqual(@as(u32, 1), ctx_data.count);
    tp.setTime(99, 99);
    try testing.expectEqual(@as(u8, 23), tp.currentHour());
    try testing.expectEqual(@as(u8, 59), tp.currentMinute());
    try testing.expectEqual(@as(u32, 2), ctx_data.count);
}

test "TimePicker: on_change fires on hour + minute change, not on same value" {
    const Ctx = struct { last_h: u8, last_m: u8, count: u32 };
    var ctx_data = Ctx{ .last_h = 0, .last_m = 0, .count = 0 };
    var tp = TimePicker.init(12, 30);
    tp.on_change = struct {
        fn f(c: *Control, h: u8, m: u8, ctx: ?*anyopaque) void {
            _ = c;
            const cx: *Ctx = @ptrCast(@alignCast(ctx.?));
            cx.last_h = h;
            cx.last_m = m;
            cx.count += 1;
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
    try tp.bindHour(&sig);
    tp.control.needs_render = false;
    sig.set(18);
    try testing.expect(tp.control.needs_render);
    try testing.expectEqual(@as(u8, 18), tp.currentHour());
    tp.unbindHour();
    tp.control.needs_render = false;
    sig.set(22);
    try testing.expect(!tp.control.needs_render);
}

test "TimePicker: BUG-4 — unbinding one field of a shared signal leaves the OTHER field live" {
    // hour and minute both bound to the SAME signal; unbinding hour must not silently kill minute's
    // invalidation too (unbindOptional's shared unsubscribe used to drop the ONE subscriber-list entry
    // both fields relied on). Revert-check: without the sibling guard in unbindHour/unbindMinute, the
    // second `sig.set` below leaves `needs_render` false.
    var sig = Signal(u8).init(10);
    var tp = TimePicker.init(0, 0);
    try tp.bindHour(&sig);
    try tp.bindMinute(&sig);
    tp.unbindHour();
    try testing.expect(tp.hour.sig == null);
    try testing.expect(tp.minute.sig != null);
    tp.control.needs_render = false;
    sig.set(30); // change the shared signal
    try testing.expect(tp.control.needs_render); // minute is STILL subscribed
    try testing.expectEqual(@as(u8, 30), tp.currentMinute());
}

test "TimePicker: renders HH:MM ^v in ascii7" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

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

test "TimePicker: role = .field, focusable, maps to WidgetKind.timepicker" {
    const tp = TimePicker.init(0, 0);
    try testing.expectEqual(core.Role.field, tp.control.role);
    try testing.expect(tp.control.on_keystroke != null);
    const wgt = tp.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.timepicker, wgt.kind());
    try testing.expectEqual(@as(u8, 0), wgt.payload.timepicker.hour);
    const t2 = TimePicker.init(13, 45);
    try testing.expectEqual(@as(u8, 45), t2.control.nativeWidget().?.payload.timepicker.minute);
}

// ── native pixel paint — the sunken time field + spin affordance (rendering Projection 2) ───────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

test "TimePicker native paint: a sunken field + the formatted time inked (the defining feature)" {
    var tp = TimePicker.init(14, 5);
    tp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    tp.control.paint(&painter, tp.control.rect, &pxt.native_theme);
    // Sunken field: top-left band reads the calculated shadow (a darken of bevel_light).
    const lit = pxt.rgbaOf(.cyan, false); // bevel_light token
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(shadow, ps.get(0, 0));
    // The time text inks fg (green) somewhere on the field.
    const fg = pxt.rgbaOf(.green, false);
    var found = false;
    var y: u32 = 0;
    while (y < 16 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 80) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "TimePicker native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var tp = TimePicker.init(14, 5);
    tp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    try testing.expect(!tp.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    tp.control.paint(&painter, tp.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TimePicker native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var tp = TimePicker.init(14, 5);
    _ = tp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    tp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    tp.control.render(&s);
    try testing.expectEqualStrings("1", s.at(0, 0).glyph()); // "14:05 ^v" header unchanged
    try testing.expectEqualStrings(":", s.at(2, 0).glyph());
}

test "TimePicker: Shift+Tab is the ring's" {
    var tp = TimePicker.init(0, 0);
    tp.active = .hour;
    try testing.expect(!tp.control.keystroke(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expectEqual(Field.hour, tp.active);
    try testing.expect(tp.control.keystroke(Keystroke.key(.tab)));
    try testing.expectEqual(Field.minute, tp.active);
}

test "TimePicker native: measure under the native context sizes the field it paints (01M970B8H)" {
    var tp = TimePicker.init(14, 5);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = tp.control.measure(.{ .w = 200, .h = 100 }, ctx);
    try testing.expectEqual(ctx.nativeControlH(100), d.h); // not one pixel
    try testing.expect(d.w >= ctx.textWidth("00:00") + 2 * ctx.fieldInset() + ctx.line_height);
    tp.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, d.w, d.h);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    tp.control.paint(&painter, tp.control.rect, &pxt.native_theme);
    // The sunken field ends where NumericUpDown's spin column begins: its lit bottom-right corner is there.
    const field = painter.spinSplit(.{ .x = 0, .y = 0, .w = d.w, .h = d.h }).field;
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(field.w - 1, d.h - 1));
    // The text sits inside the field: the glyph rows fit between the insets.
    try testing.expect(d.h >= pixel_surface.font8x8_metrics.line_height + 2 * ctx.fieldInset());
    // The cell look is unchanged: 8 x 1.
    tp.control.invalidate(.measure);
    const cd = tp.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(TIME_PICKER_W, cd.w);
    try testing.expectEqual(@as(u16, 1), cd.h);
}

const FocusRing = @import("../input/focus.zig").FocusRing;
const TextBlock = @import("controls.zig").TextBlock;

test "TimePicker via FocusRing: Tab reaches minute, Tab on minute leaves, Shift+Tab leaves from either, refocus starts on hour" {
    var tp = TimePicker.init(1, 2);
    var other = TextBlock.init("o");
    const items = [_]*Control{ &tp.control, &other.control };
    var ring = FocusRing.init(&items);
    try testing.expectEqual(Field.hour, tp.active);
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expectEqual(Field.minute, tp.active); // Tab reached the minute field
    try testing.expect(tp.control.focused);
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expect(!tp.control.focused and other.control.focused); // Tab on minute left
    try testing.expect(ring.handleKey(Keystroke.key(.tab))); // wraps back
    try testing.expect(tp.control.focused);
    try testing.expectEqual(Field.hour, tp.active); // refocus starts on hour
    // Shift+Tab leaves from hour ...
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expect(!tp.control.focused);
    ring.move(1);
    // ... and from minute, after which the next arrival is on hour again.
    try testing.expect(ring.handleKey(Keystroke.key(.tab)));
    try testing.expectEqual(Field.minute, tp.active);
    try testing.expect(ring.handleKey(Keystroke.with(.tab, .{ .shift = true })));
    try testing.expect(!tp.control.focused);
    try testing.expect(ring.focus(&tp.control));
    try testing.expectEqual(Field.hour, tp.active);
}

test "TimePicker: a host that measured a native picker (PixelMetrics.time_picker_min) gets that size" {
    var pm = core.PixelMetrics{};
    pm.time_picker_min = .{ .w = 70, .h = 24 };
    const ctx = core.LayoutContext{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &pm };
    var tp = TimePicker.init(9, 30);
    const d = tp.control.measure(.{ .w = 400, .h = 400 }, ctx);
    try testing.expectEqual(@as(u16, 70), d.w);
    try testing.expectEqual(@as(u16, 24), d.h);
}
