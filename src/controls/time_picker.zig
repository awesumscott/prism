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
//! **Semantic face**: `role = .field`, focusable. No native widget (`widget = null`).
//! **Composite**: single row, measures to `HH:MM ^v` = 8 columns in cells; native, one control high, text plus a spin box.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const bindOptional = @import("../reactivity/reactivity.zig").bindOptional;
const unbindOptional = @import("../reactivity/reactivity.zig").unbindOptional;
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
    /// 0–23 / 0–59; written only through `setHour`/`setMinute` (and `init`), which clamp.
    hour: u5 = 0,
    minute: u6 = 0,
    /// Which field is currently active for key input. Reset to `.hour` whenever focus arrives.
    active: Field = .hour,
    /// Optional bound signals.
    hour_sig: ?*Signal(u8) = null,
    minute_sig: ?*Signal(u8) = null,
    /// Per-instance foreground override.
    fg: Color = .default,
    /// Optional on_change: fires when either field changes.
    on_change: ?*const fn (*Control, hour: u8, minute: u8, ctx: ?*anyopaque) void = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell control
        .owner_draw = true,
    };

    pub fn init(hour: u8, minute: u8) TimePicker {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .on_keystroke = onKeystroke,
                .on_focus = onFocus,
                .wants_tab = true,
            },
            .hour = @intCast(@min(hour, 23)),
            .minute = @intCast(@min(minute, 59)),
        };
    }

    // ── Signal binding ────────────────────────────────────────────────────────────────────────────

    pub fn bindHour(self: *TimePicker, sig: *Signal(u8)) error{TooManySubscribers}!void {
        try bindOptional(u8, &self.hour_sig, &self.control, sig, .visual);
        self.hour = @intCast(@min(sig.get(), 23));
    }

    pub fn bindMinute(self: *TimePicker, sig: *Signal(u8)) error{TooManySubscribers}!void {
        try bindOptional(u8, &self.minute_sig, &self.control, sig, .visual);
        self.minute = @intCast(@min(sig.get(), 59));
    }

    /// BUG-4 (01M1TAHM6C): `unbindOptional` unsubscribes `&self.control` unconditionally — sound for a
    /// control with ONE bind field, but TimePicker has two (`hour_sig`/`minute_sig`) that can point at
    /// the SAME `Signal(u8)` (bound explicitly, or coincidentally). `subscribe` keys its subscriber list
    /// by `*Control`, not by field, so binding one signal to both fields leaves exactly ONE subscriber-
    /// list entry for `&self.control` — calling the shared `unbindOptional` on either field then drops
    /// that ONE entry outright, silently killing the OTHER still-bound field's invalidation even though
    /// its `_sig` pointer is still set. Fix: only unsubscribe when the SIBLING field isn't ALSO pointing
    /// at this exact signal; otherwise just null this field's own pointer and leave the shared
    /// subscription alone for the sibling.
    pub fn unbindHour(self: *TimePicker) void {
        if (self.hour_sig) |s| {
            if (self.minute_sig == null or self.minute_sig.? != s) s.unsubscribe(&self.control);
            self.hour_sig = null;
        }
    }

    pub fn unbindMinute(self: *TimePicker) void {
        if (self.minute_sig) |s| {
            if (self.hour_sig == null or self.hour_sig.? != s) s.unsubscribe(&self.control);
            self.minute_sig = null;
        }
    }

    pub fn currentHour(self: *const TimePicker) u8 {
        return if (self.hour_sig) |s| @min(s.get(), 23) else self.hour;
    }

    pub fn currentMinute(self: *const TimePicker) u8 {
        return if (self.minute_sig) |s| @min(s.get(), 59) else self.minute;
    }

    // ── mutations ─────────────────────────────────────────────────────────────────────────────────

    /// Set hour (clamps to 0–23, as `init` does). Fires signal + callback.
    pub fn setHour(self: *TimePicker, h: u8) void {
        const clamped: u8 = @min(h, 23);
        const old = self.currentHour();
        self.hour = @intCast(clamped);
        if (self.hour_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |f| f(&self.control, clamped, self.currentMinute(), self.control.ctx);
        }
    }

    /// Set minute (clamps to 0–59, as `init` does). Fires signal + callback.
    pub fn setMinute(self: *TimePicker, m: u8) void {
        const clamped: u8 = @min(m, 59);
        const old = self.currentMinute();
        self.minute = @intCast(clamped);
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
        _ = c;
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        return .{
            .w = @min(naturalW(ctx), avail.w),
            .h = @min(ctx.nativeControlH(avail.h), avail.h),
        };
    }

    /// The `HH:MM` text plus the up/down affordance, in the context's unit: native, the field's inset twice,
    /// the text, and a square spin box one line high; cells, `"HH:MM "` and the two arrow glyphs
    /// (`TIME_PICKER_W`).
    pub fn naturalW(ctx: core.LayoutContext) u16 {
        if (ctx.pixel == null) return ctx.textWidth("00:00 ") +| ctx.indicatorW("^v");
        return 2 *| ctx.fieldInset() +| ctx.textWidth("00:00") +| ctx.line_height;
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
        const focused = c.focused and s.host_focused;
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

        const tier = glyphs.current();
        const up_g: []const u8 = switch (tier) {
            .ascii7 => "^",
            .cp437, .unicode => "\xe2\x96\xb2",
        };
        const dn_g: []const u8 = switch (tier) {
            .ascii7 => "v",
            .cp437, .unicode => "\xe2\x96\xbc",
        };
        x = render.drawText(s, x, r.y, end_x, up_g, border);
        _ = render.drawText(s, x, r.y, end_x, dn_g, border);
    }

    /// Pixel-paint vtable body (Projection 2) — the native spin-field look: a SUNKEN edit field showing the
    /// formatted `HH:MM` (the active sub-field inked accent when focused), with a RAISED up/down spin
    /// affordance (▲/▼ triangles drawn via `fillTriangle`) at the right. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TimePicker = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) Sunken recessed field.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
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
        const focused = c.focused and painter.ps.host_focused;
        const h_col: Color = if (focused and self.active == .hour) accent else base;
        const m_col: Color = if (focused and self.active == .minute) accent else base;
        const border_rgba = painter.resolveColor(theme.color(.border), false);
        var buf: [5]u8 = undefined;
        const time_str = std.mem.print(&buf, "{d:0>2}:{d:0>2}", .{ self.currentHour(), self.currentMinute() }) catch "??:??";
        const tx = r.x +| pad;
        const ty = r.y +| pad;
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

/// Draw a ▲ (up=true) or ▼ (up=false) triangle centered in `box` via `fillTriangle`.
fn drawChevron(painter: *PixelPainter, box: PixelRect, color: pixel_surface.Rgba, up: bool) void {
    const half = @min(box.w, box.h) / 4;
    if (half == 0) return;
    const cx = box.x +| box.w / 2;
    const y0 = box.y +| box.h / 2 -| half / 2;
    const y1 = y0 +| half;
    if (up) {
        // ▲ — apex at top-center, base at bottom: (cx,y0), (cx-half,y1), (cx+half,y1)
        painter.fillTriangle(cx, y0, cx -| half, y1, cx +| half, y1, color);
    } else {
        // ▼ — apex at bottom-center, base at top: (cx-half,y0), (cx+half,y0), (cx,y1)
        painter.fillTriangle(cx -| half, y0, cx +| half, y0, cx, y1, color);
    }
}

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
    try testing.expect(tp.hour_sig == null);
    try testing.expect(tp.minute_sig != null);
    tp.control.needs_render = false;
    sig.set(30); // change the shared signal
    try testing.expect(tp.control.needs_render); // minute is STILL subscribed
    try testing.expectEqual(@as(u8, 30), tp.currentMinute());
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
    try testing.expect(tp.control.on_keystroke != null);
    try testing.expect(tp.control.vtable.widget == null);
}

// ── native pixel paint — the sunken time field + spin affordance (rendering Projection 2) ───────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "TimePicker native paint: a sunken field + the formatted time inked (the defining feature)" {
    var tp = TimePicker.init(14, 5);
    tp.control.native_paint = true;
    tp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    tp.control.paint(&painter, tp.control.rect, &native_test_theme);
    // Sunken field: top-left band reads the calculated shadow (a darken of bevel_light).
    const lit = rgbaOf(.cyan, false); // bevel_light token
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(shadow, ps.get(0, 0));
    // The time text inks fg (green) somewhere on the field.
    const fg = rgbaOf(.green, false);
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
    tp.control.native_paint = true;
    tp.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!tp.control.paintEngages(&cell_only));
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
    tp.control.native_paint = true;
    var ps = try PixelSurface.init(testing.allocator, d.w, d.h);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    tp.control.paint(&painter, tp.control.rect, &native_test_theme);
    // The sunken frame spans the whole rect: its lit bottom-right corner is the last pixel.
    try testing.expectEqual(rgbaOf(.cyan, false), ps.get(d.w - 1, d.h - 1));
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
