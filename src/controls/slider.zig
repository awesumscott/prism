//! `Slider` — a bound numeric value in [min, max] (win32 msctls_trackbar32 / GtkScale / NSSlider).
//!
//! **Value model**: a `RangeValue` (`range_value.zig`) over `[min, max]`. `init(.{ .min, .max, .step, .value,
//! .name })` is `error.InvalidRange` unless `min <= max` with finite `min`/`max`/`step`; `min()`/`max()`/
//! `step()`/`currentValue()` read it and `setRange` replaces the range (validated). Two reactivity modes —
//! either a bound `Signal(f32)` (call `bindValue`) or direct `setValue`. Every read clamps to `[min, max]`
//! (NaN reads as `min`), so a signal written out of range never reaches the thumb math; `setValue` and a
//! key fire the optional `on_change` callback and invalidate visually (an external `sig.set` does not run
//! `on_change`).
//!
//! **Keys** (`RangeValue.stepKey`): Left / Down decrease by `step`; Right / Up increase by `step`; Home → min;
//! End → max; PgUp / PgDn move ten steps. Tab/Escape NOT consumed. Like a pointer press they need the
//! `set_value` cap held in `invoke_caps` when the control's action is gated.
//!
//! **Semantic face**: `role = .field`, focusable, `Verb.set_value` (public action for agent control
//! — registered in `init`; its handler steps up once, an agent with typed access calls `setValue`). `NativeWidget.payload.slider.value` = normalized `(value - min) / (max - min)` in
//! `[0, 1]`, agent-readable without casting to the concrete type.
//!
//! **Render**: `[====|----]` — filled cells left of the thumb, `|` thumb, unfilled right.
//! Theme: filled region in `accent`, track in `border`, focused bracket in `accent`. Width is
//! flexible (takes the full available width, never more); under three columns only the thumb is drawn.
//! Maps to `WidgetKind.slider`.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const pointer = @import("../input/pointer.zig");
const RangeValue = @import("range_value.zig").RangeValue;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const Slider = struct {
    control: Control,
    /// The bounded value (min, max, step, current value or bound signal). Reached through the accessors
    /// below; `min`/`max`/`value` are no longer public fields.
    range: RangeValue,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired on value change. Receives `(*Control, new_value, ctx)`.
    on_change: ?*const fn (*Control, value: f32, ctx: ?*anyopaque) void = null,
    /// A pointer drag of the thumb is in progress.
    dragging: bool = false,
    /// Caps the slider presents when the keyboard sets its value (`set_value`; PUBLIC by default). A
    /// pointer press presents the viewer's own.
    invoke_caps: core.CapSet = .{},

    pub const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .native = .{ .widget = widgetFn },
        .paint = paintFn,
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Slider = @fieldParentPtr("control", c);
        // payload.slider.value = normalized [0,1] so an agent can read it without knowing min/max.
        return .{ .payload = .{ .slider = .{
            .value = self.normalizedValue(),
            .range_min = self.range.min,
            .range_max = self.range.max,
            .range_step = self.range.step,
            .range_value = self.currentValue(),
        } } };
    }

    pub const Options = struct {
        min: f32 = 0.0,
        max: f32 = 1.0,
        step: f32 = 0.1,
        value: f32 = 0.0,
        /// The semantic projection's name for the control ("" = unnamed).
        name: []const u8 = "",
    };

    /// A slider over `[min, max]`; `value` is clamped into it. `error.InvalidRange` when the range is
    /// not `min <= max` with finite `min`/`max`/`step`.
    pub fn init(opts: Options) error{InvalidRange}!Slider {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .name = opts.name,
                .actions = &actions,
                .on_keystroke = onKeystroke,
                .on_pointer_event = onPointer,
            },
            .range = try RangeValue.init(opts.min, opts.max, opts.step, opts.value),
        };
    }

    /// `init` with positional numbers (the C ABI's constructor shape, no name).
    pub fn initRange(lo: f32, hi: f32, st: f32, value: f32) error{InvalidRange}!Slider {
        return init(.{ .min = lo, .max = hi, .step = st, .value = value });
    }

    pub fn min(self: *const Slider) f32 {
        return self.range.min;
    }

    pub fn max(self: *const Slider) f32 {
        return self.range.max;
    }

    pub fn step(self: *const Slider) f32 {
        return self.range.step;
    }

    /// Replace the range (validated like `init`); the value is clamped into it.
    pub fn setRange(self: *Slider, new_min: f32, new_max: f32) error{InvalidRange}!void {
        try self.range.setRange(new_min, new_max);
        self.control.invalidate(.visual);
    }

    /// Current effective value in `[min, max]`: reads through the bound signal if one is set.
    pub fn currentValue(self: *const Slider) f32 {
        return self.range.get();
    }

    /// Normalized value in [0, 1]: `(value - min) / (max - min)`; 0 on a degenerate range.
    pub fn normalizedValue(self: *const Slider) f32 {
        return self.range.normalized();
    }

    /// Thumb column position for a given track width (integer column, 0 ≤ pos < track_w).
    pub fn thumbCol(self: *const Slider, track_w: u16) u16 {
        if (track_w == 0) return 0;
        const norm = self.normalizedValue();
        const col: u16 = @intFromFloat(@round(norm * @as(f32, @floatFromInt(track_w - 1))));
        return @min(col, track_w - 1);
    }

    /// Set value directly. Clamps to [min, max] (NaN becomes min), writes the bound signal, and fires
    /// the callback if changed.
    pub fn setValue(self: *Slider, v: f32) void {
        self.range.setNotify(&self.control, self.on_change, v);
    }

    /// Recover the `*Slider` from its embedded control ONLY if `c` is genuinely a Slider (its vtable
    /// matches). A DIFFERENT control mapped to the same native widget — e.g. `ScrollBar`, which also
    /// projects `WidgetKind.slider` and so realizes as a trackbar — returns null, so a shared WM_HSCROLL
    /// handler can't `@fieldParentPtr`-mis-cast it and read garbage `min`/`max` (a real crash on Windows).
    pub fn fromControl(c: *Control) ?*Slider {
        return core.downcast(Slider, c);
    }

    /// Adjust value by one step in the given direction (+1 or -1). Clamps at bounds.
    pub fn adjust(self: *Slider, direction: i32) void {
        self.range.adjust(&self.control, self.on_change, self.range.step * @as(f32, @floatFromInt(direction)));
    }

    /// Bind to a `Signal(f32)`. Reads through the signal from now on; `sig.set(v)` drives the slider.
    pub fn bindValue(self: *Slider, sig: *Signal(f32)) error{TooManySubscribers}!void {
        try self.range.bind(&self.control, sig);
    }

    /// Drop the signal binding. Falls back to the signal's last value (clamped).
    pub fn unbind(self: *Slider) void {
        self.range.unbind(&self.control);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Slider = @fieldParentPtr("control", c);
        return self.range.stepKey(c, self.on_change, self.invoke_caps, ks);
    }

    /// The `set_value` action: a coarse agent-facing step up (an agent with typed access calls `setValue`).
    const actions = [_]core.Action{.{ .verb = .set_value, .handler = setValueHandler }};

    fn setValueHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Slider = @fieldParentPtr("control", c);
        self.adjust(1);
    }

    /// The one place the track's proportions are worked out, for a control `w` wide (cell columns, or
    /// pixels when `m` is the pixel look): the track the thumb's position runs along, the offset of the
    /// thumb's centre at the track's start, and the thumb's own width. `valueAt`, `renderFn` and
    /// `paintFn` all read it, so a click lands on the thumb the paint drew.
    const TrackGeometry = struct { track_w: u32, lead: u32, thumb_w: u32 };

    fn trackGeometry(w: u32, m: ?*const core.PixelMetrics) TrackGeometry {
        if (m) |pm| {
            const bw: u32 = pm.bevel_width;
            const thumb_w: u32 = @min(@max(4 *| bw, 6), w);
            return .{ .track_w = if (w > thumb_w) w - thumb_w else 1, .lead = thumb_w / 2, .thumb_w = thumb_w };
        }
        // Cell look: "[" track "]"; a bar under three columns is just the thumb.
        return .{ .track_w = if (w >= 3) w - 2 else 1, .lead = if (w >= 3) 1 else 0, .thumb_w = 1 };
    }

    /// The value a pointer at local column `x` (relative to the slider's shown origin) names: the thumb's
    /// centre follows the pointer along the same track `renderFn`/`paintFn` place it on, and a pointer past
    /// either end names that end.
    fn valueAt(self: *const Slider, x: i32) f32 {
        const m: ?*const core.PixelMetrics = if (self.control.last_ctx) |lc| lc.pixel else null;
        const g = trackGeometry(self.control.rect.w, m);
        if (g.track_w <= 1) return self.range.min;
        const col: i32 = std.math.clamp(x - @as(i32, @intCast(g.lead)), 0, @as(i32, @intCast(g.track_w - 1)));
        const norm: f32 = @as(f32, @floatFromInt(col)) / @as(f32, @floatFromInt(g.track_w - 1));
        return self.range.clamp(self.range.min + norm * (self.range.max - self.range.min));
    }

    /// A primary press takes the thumb to the pointer and holds capture; moves drag it, wherever the pointer
    /// goes. Setting the value is what `set_value` does, so a slider that offers that verb needs its cap
    /// held (a press without it takes nothing and the click gesture runs as before).
    fn onPointer(c: *Control, ev: pointer.PointerEvent, caps: core.CapSet) bool {
        const self: *Slider = @fieldParentPtr("control", c);
        switch (ev.phase) {
            .down => {
                if (ev.button != .primary or !c.verbHeld(.set_value, caps)) return false;
                self.dragging = true;
                self.setValue(self.valueAt(ev.x));
                return true;
            },
            .move => {
                if (!self.dragging or !c.verbHeld(.set_value, caps)) return false;
                self.setValue(self.valueAt(ev.x));
                return true;
            },
            .up => {
                self.dragging = false;
                return false;
            },
            .enter, .leave => return false,
        }
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        // Slider is purely visual / track-based: take all available width (never more: under three columns
        // it draws just the thumb).
        return .{ .w = avail.w, .h = ctx.nativeControlH(avail.h) };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Slider = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        // Layout: "[" + track_w cells + "]", total = r.w (under three columns: the thumb alone).
        const g = trackGeometry(r.w, null);
        const track_w: u16 = @intCast(g.track_w);
        const thumb = self.thumbCol(track_w);

        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        const bracket_col: Color = if (c.focused and s.host_focused) accent else border;

        if (r.w < 3) {
            _ = render.drawText(s, r.x, r.y, r.x +| r.w, "|", accent);
            return;
        }
        var x = r.x;
        // Opening bracket
        _ = render.drawText(s, x, r.y, x +| 1, "[", bracket_col);
        x +|= 1;
        // Track cells
        var i: u16 = 0;
        while (i < track_w) : (i += 1) {
            const cell_col: []const u8 = if (i == thumb) "|" else if (i < thumb) "=" else "-";
            const color: Color = if (i <= thumb) accent else border;
            _ = render.drawText(s, x, r.y, x +| 1, cell_col, color);
            x +|= 1;
        }
        // Closing bracket
        _ = render.drawText(s, x, r.y, x +| 1, "]", bracket_col);
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native msctls_trackbar32). DEFINING feature: a
    /// recessed (sunken) groove running the full width, the portion LEFT of the thumb inked in accent, and a
    /// RAISED thumb box at the value column. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Slider = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const bw = @as(u32, m.bevel_width);
        const bevel = painter.bevelPairPx(theme, .raised);
        const light = bevel.light;
        const dark = bevel.dark; // calculated shadow
        const track_rgba = painter.resolveColor(theme.color(.border), true);
        const accent_rgba = painter.resolveColor(theme.color(.accent), true);
        const face_rgba = painter.resolveColor(theme.color(.bg), true);

        // 1) The groove: a recessed horizontal track centered vertically, spanning the full width.
        //    Height = a band thick enough to leave an interior past the bevel walls (so the accent fill
        //    inside the groove stays visible between the sunken top/bottom edges). Sunken so it reads as a
        //    channel the thumb rides in.
        const groove_h: u32 = @min(@max(4 *| bw, 4), r.h);
        const groove_y: u32 = r.y +| (r.h -| groove_h) / 2;
        const groove = PixelRect{ .x = r.x, .y = groove_y, .w = r.w, .h = groove_h };
        painter.fillRect(groove, track_rgba);

        // 2) The thumb: a RAISED box at the value column. thumbCol over a track width that leaves room for
        //    the thumb on both ends. Thumb width = scrollbar_thick-ish small square; here a fixed fraction.
        const g = trackGeometry(r.w, &m);
        const thumb_w: u32 = g.thumb_w;
        const track_w: u16 = @intCast(@min(g.track_w, std.math.maxInt(u16)));
        const thumb_x: u32 = r.x +| @as(u32, self.thumbCol(track_w));

        // 3) The accent-filled portion of the groove LEFT of the thumb center (the "value so far").
        const fill_w: u32 = (thumb_x +| thumb_w / 2) -| r.x;
        if (fill_w > 0) {
            const fill = PixelRect{ .x = r.x, .y = groove_y, .w = @min(fill_w, r.w), .h = groove_h };
            painter.fillRect(fill, accent_rgba);
        }
        // The groove gets its sunken frame after the accent fill so the channel edges read on top.
        painter.sunkenFrame(groove, light, dark, bw);

        // 4) The RAISED thumb box, full height, face-filled with a bevel frame.
        const thumb = PixelRect{ .x = thumb_x, .y = r.y, .w = thumb_w, .h = r.h };
        painter.fillRect(thumb, face_rgba);
        painter.bevelFrame(thumb, light, dark, bw);

        // 5) Focus ring around the whole control when focused.
        if (c.focused and painter.ps.host_focused) {
            const ring = painter.resolveColor(theme.color(.accent), false);
            painter.focusRing(r, ring, m.focus_ring_inset);
        }
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Slider: maps to WidgetKind.slider, payload value is normalized" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    const wgt = sl.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.slider, wgt.kind());
    try testing.expectApproxEqAbs(@as(f32, 0.5), wgt.payload.slider.value, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0), wgt.payload.slider.range_min, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 10), wgt.payload.slider.range_max, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1), wgt.payload.slider.range_step, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 5), wgt.payload.slider.range_value, 1e-5);
}

test "Slider: fromControl is vtable-guarded — a non-Slider control returns null (no mis-cast)" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expectEqual(&sl, Slider.fromControl(&sl.control).?);
    // A different control type that shares WidgetKind.slider (ScrollBar) must NOT recover as a Slider —
    // without the vtable guard `fromControl` would @fieldParentPtr it and read garbage min/max (the
    // win32 WM_HSCROLL crash). Any non-Slider control proves the guard; use a TextBlock.
    var tb = @import("text_block.zig").TextBlock.init("x");
    try testing.expect(Slider.fromControl(&tb.control) == null);
    var sb = @import("scroll_bar.zig").ScrollBar.init(.vertical);
    try testing.expect(core.downcast(Slider, &sb.control) == null);
    try testing.expectEqual(&sl, core.downcast(Slider, &sl.control).?);
    const csl: *const Slider = &sl;
    try testing.expectEqual(csl, core.downcast(Slider, &csl.control).?);
}

test "Slider: setValue clamps to [min, max]" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    sl.setValue(15);
    try testing.expectApproxEqAbs(@as(f32, 10), sl.currentValue(), 1e-5);
    sl.setValue(-3);
    try testing.expectApproxEqAbs(@as(f32, 0), sl.currentValue(), 1e-5);
}

test "Slider: adjust increases/decreases by step, clamps at bounds" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    sl.adjust(1);
    try testing.expectApproxEqAbs(@as(f32, 6), sl.currentValue(), 1e-5);
    sl.adjust(-1);
    sl.adjust(-1);
    try testing.expectApproxEqAbs(@as(f32, 4), sl.currentValue(), 1e-5);
    // Adjust past min
    sl.setValue(0.5);
    sl.adjust(-1);
    try testing.expectApproxEqAbs(@as(f32, 0), sl.currentValue(), 1e-5);
}

test "Slider: Right/Up key increases, Left/Down decreases" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expect(sl.control.keystroke(Keystroke.key(.arrow_right))); // Right
    try testing.expectApproxEqAbs(@as(f32, 6), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.keystroke(Keystroke.key(.arrow_left))); // Left
    try testing.expectApproxEqAbs(@as(f32, 5), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.keystroke(Keystroke.key(.arrow_up))); // Up
    try testing.expectApproxEqAbs(@as(f32, 6), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.keystroke(Keystroke.key(.arrow_down))); // Down
    try testing.expectApproxEqAbs(@as(f32, 5), sl.currentValue(), 1e-5);
}

test "Slider: Home/End jump to min/max" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expect(sl.control.keystroke(Keystroke.key(.end))); // End
    try testing.expectApproxEqAbs(@as(f32, 10), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.keystroke(Keystroke.key(.home))); // Home
    try testing.expectApproxEqAbs(@as(f32, 0), sl.currentValue(), 1e-5);
}

test "Slider: Tab and Escape not consumed" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expect(!sl.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!sl.control.keystroke(Keystroke.key(.escape)));
}

test "Slider: normalizedValue proportional to position" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 });
    try testing.expectApproxEqAbs(@as(f32, 0.0), sl.normalizedValue(), 1e-5);
    sl.setValue(5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), sl.normalizedValue(), 1e-5);
    sl.setValue(10);
    try testing.expectApproxEqAbs(@as(f32, 1.0), sl.normalizedValue(), 1e-5);
}

test "Slider: thumbCol proportional to track width" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 });
    // track_w = 10; value=0 → thumb col 0
    try testing.expectEqual(@as(u16, 0), sl.thumbCol(10));
    sl.setValue(10);
    // value=max → thumb col 9
    try testing.expectEqual(@as(u16, 9), sl.thumbCol(10));
    sl.setValue(5);
    // value=5/10=0.5 → round(0.5 * 9) = round(4.5) = 5 (Zig round rounds to nearest even → 4 or 5)
    // We accept 4 or 5 here; just check it's in range
    const col = sl.thumbCol(10);
    try testing.expect(col >= 4 and col <= 5);
}

test "Slider: signal binding — sig.set drives value, invalidates control" {
    var sig = Signal(f32).init(0);
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 });
    try sl.bindValue(&sig);
    sl.control.needs_render = false;
    sig.set(7);
    try testing.expect(sl.control.needs_render);
    try testing.expectApproxEqAbs(@as(f32, 7), sl.currentValue(), 1e-5);
}

test "Slider: unbind stops signal invalidation" {
    var sig = Signal(f32).init(0);
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 });
    try sl.bindValue(&sig);
    sl.unbind();
    sl.control.needs_render = false;
    sig.set(5);
    try testing.expect(!sl.control.needs_render);
}

test "Slider: on_change fires on value change, not on clamp-to-same" {
    var last_value: f32 = -1;
    var change_count: u32 = 0;
    const Context = struct { last: *f32, count: *u32 };
    var ctx_data = Context{ .last = &last_value, .count = &change_count };
    const onChange = struct {
        fn f(_: *Control, v: f32, ctx: ?*anyopaque) void {
            const c: *Context = @ptrCast(@alignCast(ctx.?));
            c.last.* = v;
            c.count.* += 1;
        }
    }.f;
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    sl.on_change = onChange;
    sl.control.ctx = &ctx_data;

    sl.setValue(7);
    try testing.expectApproxEqAbs(@as(f32, 7), last_value, 1e-5);
    try testing.expectEqual(@as(u32, 1), change_count);

    sl.setValue(7); // same value ⇒ no callback
    try testing.expectEqual(@as(u32, 1), change_count);
}

test "Slider: renders track with thumb, brackets, correct lengths" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 }); // value=0 → thumb at left
    _ = sl.control.measure(.{ .w = 12, .h = 1 }, core.layout.cell);
    sl.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 1 });
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    sl.control.render(&s);
    // Width 12: "[" + 10 track cells + "]"
    try testing.expectEqualStrings("[", s.at(0, 0).glyph()); // opening bracket
    try testing.expectEqualStrings("|", s.at(1, 0).glyph()); // thumb at position 0
    try testing.expectEqualStrings("-", s.at(2, 0).glyph()); // unfilled track
    try testing.expectEqualStrings("]", s.at(11, 0).glyph()); // closing bracket

    // value=max → thumb at far right
    sl.setValue(10);
    sl.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqualStrings("=", s.at(1, 0).glyph()); // filled
    try testing.expectEqualStrings("|", s.at(10, 0).glyph()); // thumb at end
    try testing.expectEqualStrings("]", s.at(11, 0).glyph());
}

test "Slider: role is .field, focusable (on_keystroke set)" {
    const sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expectEqual(core.Role.field, sl.control.role);
    try testing.expect(sl.control.on_keystroke != null);
}

test "Slider: measureFn height == nativeControlH (native ctx adds bevel+pad; cell unchanged)" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    // Cell: nativeControlH(1) = line_height = 1 (unchanged).
    const cell_sz = sl.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), cell_sz.h);
    // Zero-height contract: avail_h=0 → h=0 regardless of projection.
    const cell_zero = sl.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), cell_zero.h);
    // Native: line_height=8, bevel_width=2, control_pad=4 → 8 + 2×(2+4) = 20.
    const pm = core.PixelMetrics{};
    const native_ctx = core.LayoutContext{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &pm };
    const nat_sz = sl.control.measure(.{ .w = 40, .h = 100 }, native_ctx);
    try testing.expectEqual(@as(u16, 20), nat_sz.h);
    // Zero-height contract still holds in native ctx.
    const nat_zero = sl.control.measure(.{ .w = 40, .h = 0 }, native_ctx);
    try testing.expectEqual(@as(u16, 0), nat_zero.h);
}

// ── S9: native pixel paint — Slider (trackbar: groove + accent fill + raised thumb) ─────────────────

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

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "Slider native paint: a raised thumb box + an accent-filled groove portion" {
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 }); // mid value → thumb near center, ~half the groove accent-filled
    sl.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    sl.control.paint(&painter, sl.control.rect, &native_test_theme);

    // The groove is centered vertically. At the left end (x=2, inside the sunken frame) the accent fill
    // (yellow) inks the "value so far" portion — value=5/10 means the left half is accent.
    const accent = rgbaOf(.yellow, true);
    const groove_y: u32 = 24 / 2; // groove centered; sample its center band
    var found_accent = false;
    var x: u32 = 3;
    while (x < 40) : (x += 1) {
        if (ps.get(x, groove_y) == accent) {
            found_accent = true;
            break;
        }
    }
    try testing.expect(found_accent); // the accent fill is present left of the thumb

    // The thumb is a RAISED box: somewhere around mid-width its top-left edge inks bevel_light (cyan).
    const lit = rgbaOf(.cyan, false);
    var found_thumb = false;
    var tx: u32 = 0;
    while (tx < 120) : (tx += 1) {
        if (ps.get(tx, 0) == lit) {
            found_thumb = true;
            break;
        } // top edge of the raised thumb
    }
    try testing.expect(found_thumb); // the raised thumb's lit top edge is present
}

test "Slider native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    sl.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!sl.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    sl.control.paint(&painter, sl.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Slider native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 });
    _ = sl.control.measure(.{ .w = 12, .h = 1 }, core.layout.cell);
    sl.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 1 });
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    sl.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph()); // chrome unchanged
    try testing.expectEqualStrings("|", s.at(1, 0).glyph()); // thumb at position 0
    try testing.expectEqualStrings("]", s.at(11, 0).glyph()); // closing bracket
}

// ── the pointer (pointer-model.md item 7) ───────────────────────────────────────────────────────

const PointerRouter = pointer.PointerRouter;

test "Slider pointer: a press at 75% of the track sets about 0.75, a drag follows outside the surface too, and no click runs" {
    var sl = try Slider.init(.{ .min = 0, .max = 1, .step = 0.1, .value = 0 });
    _ = sl.control.measure(.{ .w = 22, .h = 1 }, core.layout.cell);
    sl.control.arrange(.{ .x = 0, .y = 0, .w = 22, .h = 1 }); // "[" + 20 track cells + "]"
    var router = PointerRouter{};
    const scene = pointer.Scene{ .root = &sl.control };
    const down = router.input(scene, .{ .down = .{ .x = 15, .y = 0 } }); // track column 14 of 0..19
    try testing.expect(down.consumed and down.captured);
    try testing.expectApproxEqAbs(@as(f32, 0.75), sl.currentValue(), 0.04);
    _ = router.input(scene, .{ .move = .{ .x = 8, .y = 0 } });
    try testing.expectApproxEqAbs(@as(f32, 7.0 / 19.0), sl.currentValue(), 1e-4);
    _ = router.input(scene, .{ .move = .{ .x = -6, .y = 40 } }); // left of the surface
    try testing.expectEqual(@as(f32, 0), sl.currentValue());
    _ = router.input(scene, .{ .move = .{ .x = 90, .y = 0 } }); // right of it
    try testing.expectEqual(@as(f32, 1), sl.currentValue());
    const up = router.input(scene, .{ .up = .{ .x = 90, .y = 0 } });
    try testing.expect(up.consumed and !up.captured);
    _ = router.input(scene, .{ .move = .{ .x = 3, .y = 0 } });
    try testing.expectEqual(@as(f32, 1), sl.currentValue()); // released: a move drags nothing
}

test "Slider pointer: with its set_value cap unheld a press changes nothing; held, it does" {
    const ADMIN: core.Cap = @fromBackingInt(@intCast(7));
    var sl = try Slider.init(.{ .min = 0, .max = 1, .step = 0.1, .value = 0.5 });
    sl.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    _ = sl.control.measure(.{ .w = 22, .h = 1 }, core.layout.cell);
    sl.control.arrange(.{ .x = 0, .y = 0, .w = 22, .h = 1 });
    var router = PointerRouter{};
    const denied = router.input(.{ .root = &sl.control }, .{ .down = .{ .x = 20, .y = 0 } });
    try testing.expect(!denied.consumed and !denied.captured);
    _ = router.input(.{ .root = &sl.control }, .{ .move = .{ .x = 20, .y = 0 } });
    _ = router.input(.{ .root = &sl.control }, .{ .up = .{ .x = 20, .y = 0 } });
    try testing.expectEqual(@as(f32, 0.5), sl.currentValue());
    const held = [_]core.Cap{ADMIN};
    const scene = pointer.Scene{ .root = &sl.control, .caps = .{ .held = &held } };
    const taken = router.input(scene, .{ .down = .{ .x = 20, .y = 0 } });
    try testing.expect(taken.consumed and taken.captured);
    try testing.expect(sl.currentValue() > 0.9);
    _ = router.input(scene, .{ .up = .{ .x = 20, .y = 0 } });
    // A cap lost mid-drag stops the drag from setting the value.
    _ = router.input(scene, .{ .down = .{ .x = 1, .y = 0 } });
    try testing.expectEqual(@as(f32, 0), sl.currentValue());
    const lost = pointer.Scene{ .root = &sl.control };
    _ = router.input(lost, .{ .move = .{ .x = 20, .y = 0 } });
    try testing.expectEqual(@as(f32, 0), sl.currentValue());
}

test "Slider pointer, native look: the thumb's centre follows the pointer along the painted track" {
    var sl = try Slider.init(.{ .min = 0, .max = 1, .step = 0.1, .value = 0 });
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    _ = sl.control.measure(.{ .w = 106, .h = 40 }, ctx);
    sl.control.arrange(.{ .x = 0, .y = 0, .w = 106, .h = 20 });
    // thumb_w = max(4 * bevel 2, 6) = 8; the thumb's left edge travels 0..97 (track 98), centre 4 in.
    var router = PointerRouter{};
    const scene = pointer.Scene{ .root = &sl.control };
    _ = router.input(scene, .{ .down = .{ .x = 4 + 49, .y = 10 } });
    try testing.expectApproxEqAbs(@as(f32, 49.0 / 97.0), sl.currentValue(), 1e-4);
    _ = router.input(scene, .{ .move = .{ .x = 200, .y = 10 } });
    try testing.expectEqual(@as(f32, 1), sl.currentValue());
}

test "Slider: private-use text is not a key; a modified arrow steps as the plain arrow" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expect(!sl.control.keystroke(Keystroke.char(0xF005)));
    try testing.expectApproxEqAbs(@as(f32, 5), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.keystroke(Keystroke.with(.arrow_right, .{ .ctrl = true })));
    try testing.expectApproxEqAbs(@as(f32, 6), sl.currentValue(), 1e-5);
}

test "Slider: init refuses an inverted or non-finite range; NaN value clamps to min" {
    try testing.expectError(error.InvalidRange, Slider.init(.{ .min = 10, .max = 0 }));
    try testing.expectError(error.InvalidRange, Slider.init(.{ .min = std.math.nan(f32) }));
    try testing.expectError(error.InvalidRange, Slider.init(.{ .step = std.math.inf(f32) }));
    var sl = try Slider.init(.{ .min = 2, .max = 8, .value = std.math.nan(f32) });
    try testing.expectEqual(@as(f32, 2), sl.currentValue());
    sl.setValue(std.math.nan(f32));
    try testing.expectEqual(@as(f32, 2), sl.currentValue());
    try testing.expectError(error.InvalidRange, sl.setRange(3, 1));
    try sl.setRange(0, 1);
    try testing.expectEqual(@as(f32, 1), sl.max());
}

test "Slider: a bound signal at NaN / -1 / 1e20 renders and names clamped positions, no panic" {
    for ([_]f32{ std.math.nan(f32), -1, 1e20 }) |v| {
        var sig = Signal(f32).init(v);
        var sl = try Slider.init(.{ .min = 0, .max = 10 });
        try sl.bindValue(&sig);
        try testing.expect(sl.normalizedValue() == 0 or sl.normalizedValue() == 1);
        sl.control.rect = .{ .x = 0, .y = 0, .w = 12, .h = 1 };
        var s = try Surface.init(testing.allocator, 12, 1);
        defer s.deinit(testing.allocator);
        sl.control.render(&s);
        try testing.expect(sl.valueAt(5) >= 0 and sl.valueAt(5) <= 10);
    }
}

test "Slider: a bar under three columns draws only inside its rect and measures no wider than offered" {
    var sl = try Slider.init(.{ .min = 0, .max = 1, .value = 1 });
    try testing.expectEqual(@as(u16, 2), sl.control.measure(.{ .w = 2, .h = 1 }, core.layout.cell).w);
    try testing.expectEqual(@as(u16, 1), sl.control.measure(.{ .w = 1, .h = 1 }, core.layout.cell).w);
    for ([_]u16{ 1, 2 }) |w| {
        sl.control.rect = .{ .x = 1, .y = 0, .w = w, .h = 1 };
        var s = try Surface.init(testing.allocator, 6, 1);
        defer s.deinit(testing.allocator);
        sl.control.render(&s);
        try testing.expectEqualStrings(" ", s.at(0, 0).glyph()); // left of the rect: untouched
        try testing.expectEqualStrings("|", s.at(1, 0).glyph()); // the thumb
        try testing.expectEqualStrings(" ", s.at(1 + w, 0).glyph()); // right of the rect: untouched
    }
}

test "Slider keys: with the set_value cap unheld Right/Home/End are consumed but change nothing; held in invoke_caps they move it" {
    const ADMIN: core.Cap = @fromBackingInt(@intCast(7));
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    sl.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    try testing.expect(sl.control.keystroke(Keystroke.key(.arrow_right))); // consumed (focus stays), value unchanged
    try testing.expect(sl.control.keystroke(Keystroke.key(.home))); // consumed (focus stays), value unchanged
    try testing.expect(sl.control.keystroke(Keystroke.key(.end))); // consumed (focus stays), value unchanged
    try testing.expectEqual(@as(f32, 5), sl.currentValue());
    const held = [_]core.Cap{ADMIN};
    sl.invoke_caps = .{ .held = &held };
    try testing.expect(sl.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(f32, 6), sl.currentValue());
    try testing.expect(sl.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(@as(f32, 0), sl.currentValue());
    try testing.expect(sl.control.keystroke(Keystroke.key(.end)));
    try testing.expectEqual(@as(f32, 10), sl.currentValue());
    try testing.expect(sl.control.keystroke(Keystroke.key(.home)));
    try testing.expectEqual(@as(f32, 0), sl.currentValue());
}

test "Slider projects a set_value verb and invokeAction(.set_value) changes the value" {
    var sl = try Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expectEqual(@as(usize, 1), sl.control.actions.len);
    try testing.expectEqual(core.Verb.set_value, sl.control.actions[0].verb);
    try @import("../semantic/semantic.zig").invokeAction(&sl.control, .set_value, .{});
    try testing.expectEqual(@as(f32, 6), sl.currentValue());
}
