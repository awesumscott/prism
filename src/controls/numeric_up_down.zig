//! `NumericUpDown` — a bound integer or f32 value with min/max/step (WinForms NumericUpDown /
//! msctls_updown32 / GtkSpinButton / NSStepperCell+NSTextField).
//!
//! **Value model**: a `RangeValue` (`range_value.zig`, the model Slider shares) over `[min, max]`.
//! `init(.{ .min, .max, .step, .value, .decimals, .name })` is `error.InvalidRange` unless `min <= max`
//! with finite `min`/`max`/`step`. Optionally bind a `Signal(f32)` via `bindValue` (reads through the
//! signal, clamped; `sig.set()` drives the control). An `on_change` callback fires on every change made
//! through `setValue`/`adjust`/a key (not on an external `sig.set`). `decimals` (0..6) is the number of
//! places shown. Measuring takes the width of the range's ends, not of the current value.
//!
//! **Keys** (`RangeValue.stepKey`): Up / Right increase by `step`; Down / Left decrease; Home → min, End → max;
//! PgUp / PgDn move ten steps. They need the `set_value` cap held in `invoke_caps` when the action is gated.
//! Tab/Escape NOT consumed (FocusRing acts on them).
//!
//! **Semantic face**: `role = .field`, focusable, value agent-readable via `NativeWidget.value`
//! (raw current value). Native mapping: `.numericupdown` → win32 msctls_updown32 + buddy EDIT.
//!
//! **Render**: `42 ^v` (ascii7) / `42 ▲▼` (unicode) — formatted value then a space and the
//! spinner pair. Theme: accent color when focused, border color for the spinner glyphs.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const RangeValue = @import("range_value.zig").RangeValue;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

/// Most decimal places `decimals` shows.
pub const max_decimals: u8 = 6;

/// `v` as text with `decimals` places (clamped to `0..max_decimals`; 0 prints a whole number), written
/// into `buf`. Empty when `buf` is too small. No integer cast, so any finite or infinite `f32` formats.
pub fn formatNumber(v: f32, decimals: u8, buf: []u8) []const u8 {
    const prec: usize = @min(decimals, max_decimals);
    return std.mem.print(buf, "{d:.[1]}", .{ v, prec }) catch buf[0..0];
}

pub const NumericUpDown = struct {
    control: Control,
    /// The bounded value (min, max, step, current value or bound signal). Reached through the accessors
    /// below; `min`/`max`/`value` are no longer public fields.
    range: RangeValue,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired on value change. Receives `(*Control, new_value, ctx)`.
    on_change: ?*const fn (*Control, value: f32, ctx: ?*anyopaque) void = null,
    /// Number of decimal places shown (0 = whole numbers; clamped to 0..6 when formatted).
    decimals: u8 = 0,
    /// Caps the control presents when the keyboard sets its value (`set_value`; PUBLIC by default).
    invoke_caps: core.CapSet = .{},

    /// Public `set_value` action wired to the adjust-up path (a coarse agent-facing action — an agent
    /// that needs exact control calls `setValue` directly through the typed API; the verb is a signal
    /// that this field is value-bearing, not a full set-to-N primitive at this semantic granularity).
    const actions = [_]core.Action{.{ .verb = .set_value, .handler = setValueHandler }};

    fn setValueHandler(c: *Control, _: ?*anyopaque) void {
        const self: *NumericUpDown = @fieldParentPtr("control", c);
        self.adjust(1); // coarse: step up once (an agent with typed access uses setValue directly)
    }

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        // Native widget mapping: msctls_updown32 + buddy EDIT. The win32 backend creates two HWNDs per
        // control (buddy EDIT at the arranged rect + the updown spinner auto-positioned by UDM_SETBUDDY),
        // reading range_min/range_max + the raw value from the descriptor. Cell + non-win32 backends use the
        // cell render path (renderFn) and ignore `.widget` entirely, so this does NOT suppress the cell
        // render on terminal/Enix projections.
        // `owner_draw` is intentionally NOT set: that flag is the explicit opt-in for composites that
        // have NO native widget, telling win32 to rasterize the cell Surface into a PrismOwnerDraw child
        // as a fallback. Now that `.widget` is wired, win32 takes the native path, not owner-draw.
        .widget = widgetFn,
        .paint = paintFn,
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const NumericUpDown = @fieldParentPtr("control", c);
        // `value` is the raw (non-normalized) current value — win32 realize reads it via
        // `toI32Saturating(spec.value)`. `range_min`/`range_max` are the integer range bounds fed to
        // UDM_SETRANGE32. `range_step` is informational (onNudDelta drives via NumericUpDown.adjust(iDelta)).
        return .{
            .kind = .numericupdown,
            .value = self.currentValue(),
            .range_min = self.range.min,
            .range_max = self.range.max,
            .range_step = self.range.step,
            .range_value = self.currentValue(),
        };
    }

    pub const Options = struct {
        min: f32 = 0.0,
        max: f32 = 100.0,
        step: f32 = 1.0,
        value: f32 = 0.0,
        decimals: u8 = 0,
        /// The semantic projection's name for the control ("" = unnamed).
        name: []const u8 = "",
    };

    /// A spinner over `[min, max]`; `value` is clamped into it. `error.InvalidRange` when the range is
    /// not `min <= max` with finite `min`/`max`/`step`.
    /// Recover the `*NumericUpDown` from its embedded control ONLY if `c` is genuinely one (its vtable matches): a native-widget
    /// consumer keyed on `WidgetKind.numericupdown` must not `@fieldParentPtr` into a host control that reports the same kind.
    pub fn fromControl(c: *Control) ?*NumericUpDown {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    pub fn init(opts: Options) error{InvalidRange}!NumericUpDown {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .name = opts.name,
                .actions = &actions,
                .on_keystroke = onKeystroke,
            },
            .range = try RangeValue.init(opts.min, opts.max, opts.step, opts.value),
            .decimals = opts.decimals,
        };
    }

    /// `init` with positional numbers (the C ABI's constructor shape, no name).
    pub fn initRange(lo: f32, hi: f32, st: f32, value: f32) error{InvalidRange}!NumericUpDown {
        return init(.{ .min = lo, .max = hi, .step = st, .value = value });
    }

    pub fn min(self: *const NumericUpDown) f32 {
        return self.range.min;
    }

    pub fn max(self: *const NumericUpDown) f32 {
        return self.range.max;
    }

    pub fn step(self: *const NumericUpDown) f32 {
        return self.range.step;
    }

    /// Replace the range (validated like `init`); the value is clamped into it. The width the control
    /// asks for follows the range, so it re-measures.
    pub fn setRange(self: *NumericUpDown, new_min: f32, new_max: f32) error{InvalidRange}!void {
        try self.range.setRange(new_min, new_max);
        self.control.invalidate(.measure);
    }

    /// Current effective value in `[min, max]`: reads through the bound signal if one is set.
    pub fn currentValue(self: *const NumericUpDown) f32 {
        return self.range.get();
    }

    /// Normalized value in [0, 1] for the semantic face.
    pub fn normalizedValue(self: *const NumericUpDown) f32 {
        return self.range.normalized();
    }

    /// Set value directly. Clamps to [min, max] (NaN becomes min). Fires callback + writes signal if changed.
    pub fn setValue(self: *NumericUpDown, v: f32) void {
        self.range.setNotify(&self.control, self.on_change, v);
    }

    /// Adjust by one step in the given direction (+1 = up, -1 = down). Clamps at bounds.
    pub fn adjust(self: *NumericUpDown, direction: i32) void {
        self.range.adjust(&self.control, self.on_change, self.range.step * @as(f32, @floatFromInt(direction)));
    }

    /// Bind to a `Signal(f32)`. Reads through it; `sig.set(v)` drives the control.
    pub fn bindValue(self: *NumericUpDown, sig: *Signal(f32)) error{TooManySubscribers}!void {
        try self.range.bind(&self.control, sig);
    }

    /// Drop the signal binding. Falls back to the signal's last value (clamped).
    pub fn unbind(self: *NumericUpDown) void {
        self.range.unbind(&self.control);
    }

    // ── vtable implementations ─────────────────────────────────────────────────────────────────────

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *NumericUpDown = @fieldParentPtr("control", c);
        return self.range.stepKey(c, self.on_change, self.invoke_caps, ks);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *NumericUpDown = @fieldParentPtr("control", c);
        // The widest the value can print: the range's own ends, not whatever it is now.
        var buf: [64]u8 = undefined;
        const fmt_max = ctx.textWidth(formatNumber(self.range.max, self.decimals, &buf));
        const fmt_min = ctx.textWidth(formatNumber(self.range.min, self.decimals, &buf));
        const val_w: u16 = @max(fmt_max, fmt_min);
        // + space + up-glyph + down-glyph: measure through ctx so pixel projections scale correctly.
        // Use the ascii7 forms ("^" and "v") — single-column in cell, but ctx.textWidth scales to pixels.
        const suffix_w: u16 = ctx.textWidth(" ") +| ctx.textWidth("^") +| ctx.textWidth("v");
        const total: u16 = val_w +| suffix_w;
        return .{
            .w = @min(total, avail.w),
            .h = ctx.nativeControlH(avail.h),
        };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const NumericUpDown = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const val_col: Color = if (c.focused and s.host_focused) s.theme.color(.accent) else base;
        const spin_col = s.theme.color(.border);

        var buf: [64]u8 = undefined;
        const val_str = formatNumber(self.currentValue(), self.decimals, &buf);
        var x = render.drawText(s, r.x, r.y, end, val_str, val_col);
        if (x >= end) return;
        x = render.drawText(s, x, r.y, end, " ", val_col);
        if (x >= end) return;

        const tier = glyphs.current();
        const up_glyph: []const u8 = switch (tier) {
            .ascii7 => "^",
            .cp437, .unicode => "\xe2\x96\xb2", // U+25B2 ▲
        };
        const dn_glyph: []const u8 = switch (tier) {
            .ascii7 => "v",
            .cp437, .unicode => "\xe2\x96\xbc", // U+25BC ▼
        };
        x = render.drawText(s, x, r.y, end, up_glyph, spin_col);
        _ = render.drawText(s, x, r.y, end, dn_glyph, spin_col);
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native msctls_updown32 + buddy EDIT). DEFINING
    /// feature: a SUNKEN value field across the left + a stacked pair of RAISED spin buttons (up ▲ / down ▼)
    /// at the right end, each arrow a true filled triangle via `fillTriangle`. Falls back (no-op) when not
    /// engaged so the cell path is never regressed.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const NumericUpDown = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);

        // Spin-button column: a square-ish strip on the right, width = its (spinner) area. Cap so the
        // value field always keeps room; default to the line height so the two stacked buttons stay
        // roughly square.
        const lh = @as(u32, painter.ps.metrics.line_height);
        const spin_w = @min(@max(lh, 6), r.w / 3);
        const field_w = r.w -| spin_w;

        // 1) The value field — a SUNKEN (recessed) field over the left region.
        const field = PixelRect{ .x = r.x, .y = r.y, .w = field_w, .h = r.h };
        if (field.w != 0) {
            painter.fillRect(field, bg_rgba);
            painter.sunkenFrame(field, lit_c, dark_c, m.bevel_width);

            // The formatted value text, inset by the bevel + pad. fg unfocused, accent focused.
            const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
            const val_color: Color = if (c.focused and painter.ps.host_focused) theme.color(.accent) else base;
            const val_rgba = painter.resolveColor(val_color, false);
            const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
            var buf: [64]u8 = undefined;
            const val_str = formatNumber(self.currentValue(), self.decimals, &buf);
            painter.drawText(field.x +| pad, field.y +| pad, val_str, val_rgba, bg_rgba);
        }

        // 2) The stacked spin buttons — two RAISED buttons (up over down) at the right end.
        const spin_x = r.x +| field_w;
        const up_h = r.h / 2;
        const dn_h = r.h -| up_h;
        const up_btn = PixelRect{ .x = spin_x, .y = r.y, .w = spin_w, .h = up_h };
        const dn_btn = PixelRect{ .x = spin_x, .y = r.y +| up_h, .w = spin_w, .h = dn_h };
        const spin_face = painter.resolveColor(theme.color(.border), true);
        const arrow_rgba = painter.resolveColor(theme.color(.fg), false);
        if (up_btn.w != 0 and up_btn.h != 0) {
            painter.fillRect(up_btn, spin_face);
            painter.bevelFrame(up_btn, lit_c, dark_c, m.bevel_width);
            drawArrow(painter, up_btn, true, arrow_rgba);
        }
        if (dn_btn.w != 0 and dn_btn.h != 0) {
            painter.fillRect(dn_btn, spin_face);
            painter.bevelFrame(dn_btn, lit_c, dark_c, m.bevel_width);
            drawArrow(painter, dn_btn, false, arrow_rgba);
        }
    }

    /// Draw a triangular arrow (▲ when `up`, ▼ when down) inside `box` via `fillTriangle`.
    fn drawArrow(painter: *PixelPainter, box: PixelRect, up: bool, color: pixel_surface.Rgba) void {
        const n: u32 = @min(@max(box.h / 3, 2), box.h -| 2);
        if (n == 0 or box.w < 3) return;
        const cx = box.x +| box.w / 2;
        const half_w = @min(n, box.w / 2 -| 1);
        const top = box.y +| (box.h -| n) / 2;
        const bot = top +| n;
        if (up) {
            // ▲ — apex at top-center, base at bottom: (cx,top), (cx-half_w,bot), (cx+half_w,bot)
            painter.fillTriangle(cx, top, cx -| half_w, bot, cx +| half_w, bot, color);
        } else {
            // ▼ — apex at bottom-center, base at top: (cx-half_w,top), (cx+half_w,top), (cx,bot)
            painter.fillTriangle(cx -| half_w, top, cx +| half_w, top, cx, bot, color);
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "NumericUpDown: init clamps value to [min, max]" {
    var nud_hi = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 15 }); // 15 > max 10
    try testing.expectApproxEqAbs(@as(f32, 10), nud_hi.currentValue(), 1e-5);
    var nud_lo = try NumericUpDown.init(.{ .min = 5, .max = 20, .step = 1, .value = 0 }); // 0 < min 5
    try testing.expectApproxEqAbs(@as(f32, 5), nud_lo.currentValue(), 1e-5);
}

test "NumericUpDown: setValue clamps + fires on_change; same value is a no-op" {
    const Ctx = struct { last: f32, count: u32 };
    var ctx_data = Ctx{ .last = -1, .count = 0 };
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    nud.on_change = struct {
        fn f(_: *Control, v: f32, ctx: ?*anyopaque) void {
            const c: *Ctx = @ptrCast(@alignCast(ctx.?));
            c.last = v;
            c.count += 1;
        }
    }.f;
    nud.control.ctx = &ctx_data;

    nud.setValue(8);
    try testing.expectApproxEqAbs(@as(f32, 8), ctx_data.last, 1e-5);
    try testing.expectEqual(@as(u32, 1), ctx_data.count);

    nud.setValue(8); // same → no callback
    try testing.expectEqual(@as(u32, 1), ctx_data.count);

    nud.setValue(99); // clamped to max=10
    try testing.expectApproxEqAbs(@as(f32, 10), nud.currentValue(), 1e-5);
    try testing.expectEqual(@as(u32, 2), ctx_data.count);
}

test "NumericUpDown: adjust changes value by step, clamps at bounds" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 2, .value = 5 });
    nud.adjust(1);
    try testing.expectApproxEqAbs(@as(f32, 7), nud.currentValue(), 1e-5);
    nud.adjust(-1);
    nud.adjust(-1);
    try testing.expectApproxEqAbs(@as(f32, 3), nud.currentValue(), 1e-5);
    nud.setValue(0.5);
    nud.adjust(-1); // would go to -1.5, clamped to 0
    try testing.expectApproxEqAbs(@as(f32, 0), nud.currentValue(), 1e-5);
}

test "NumericUpDown: Up/Down/Left/Right keys adjust; Home→min, End→max; Tab/Escape pass through" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expect(nud.control.keystroke(Keystroke.key(.arrow_up))); // Up
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.keystroke(Keystroke.key(.arrow_down))); // Down
    try testing.expectApproxEqAbs(@as(f32, 5), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.keystroke(Keystroke.key(.arrow_right))); // Right
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.keystroke(Keystroke.key(.arrow_left))); // Left
    try testing.expectApproxEqAbs(@as(f32, 5), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.keystroke(Keystroke.key(.home))); // Home → min
    try testing.expectApproxEqAbs(@as(f32, 0), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.keystroke(Keystroke.key(.end))); // End → max
    try testing.expectApproxEqAbs(@as(f32, 10), nud.currentValue(), 1e-5);
    try testing.expect(!nud.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!nud.control.keystroke(Keystroke.key(.escape)));
}

test "NumericUpDown: signal binding — sig.set drives value + invalidates; unbind stops it" {
    var sig = Signal(f32).init(3);
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 0 });
    try nud.bindValue(&sig);
    nud.control.needs_render = false;
    sig.set(7);
    try testing.expect(nud.control.needs_render);
    try testing.expectApproxEqAbs(@as(f32, 7), nud.currentValue(), 1e-5);

    nud.unbind();
    nud.control.needs_render = false;
    sig.set(9);
    try testing.expect(!nud.control.needs_render);
}

test "NumericUpDown: role = .field, focusable, native widget maps to .numericupdown" {
    const nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expectEqual(core.Role.field, nud.control.role);
    try testing.expect(nud.control.on_keystroke != null);
    try testing.expect(nud.control.vtable.widget != null);
    const wgt = nud.control.vtable.widget.?(&nud.control);
    try testing.expectEqual(core.WidgetKind.numericupdown, wgt.kind);
    try testing.expectApproxEqAbs(@as(f32, 5), wgt.value, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0), wgt.range_min, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 10), wgt.range_max, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1), wgt.range_step, 1e-5);
    // owner_draw must NOT be set (win32 takes the native path, not the PrismOwnerDraw fallback)
    try testing.expect(!nud.control.vtable.owner_draw);
}

test "NumericUpDown: renders value text + spinner glyphs (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var nud = try NumericUpDown.init(.{ .min = 0, .max = 100, .step = 1, .value = 42 });
    _ = nud.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    nud.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    nud.control.render(&s);
    try testing.expectEqualStrings("4", s.at(0, 0).glyph());
    try testing.expectEqualStrings("2", s.at(1, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(2, 0).glyph());
    try testing.expectEqualStrings("^", s.at(3, 0).glyph());
    try testing.expectEqualStrings("v", s.at(4, 0).glyph());
}

test "NumericUpDown: role = .field, set_value action present" {
    const nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expectEqual(core.Role.field, nud.control.role);
    try testing.expectEqual(@as(usize, 1), nud.control.actions.len);
    try testing.expectEqual(core.Verb.set_value, nud.control.actions[0].verb);
}

test "NumericUpDown: set_value action handler steps value up by one step" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    nud.control.actions[0].handler.?(&nud.control, null);
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
}

test "NumericUpDown: measureFn height == nativeControlH (native ctx adds bevel+pad; cell unchanged)" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 9, .step = 1, .value = 5 });
    // Cell: nativeControlH(1) = line_height = 1 (unchanged).
    const cell_sz = nud.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), cell_sz.h);
    // Zero-height contract: avail_h=0 → h=0 regardless of projection.
    const cell_zero = nud.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), cell_zero.h);
    // Native: line_height=8, bevel_width=2, control_pad=4 → 8 + 2×(2+4) = 20.
    const pm = core.PixelMetrics{};
    const native_ctx = core.LayoutContext{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &pm };
    const nat_sz = nud.control.measure(.{ .w = 40, .h = 100 }, native_ctx);
    try testing.expectEqual(@as(u16, 20), nat_sz.h);
    // Zero-height contract still holds in native ctx.
    const nat_zero = nud.control.measure(.{ .w = 40, .h = 0 }, native_ctx);
    try testing.expectEqual(@as(u16, 0), nat_zero.h);
}

test "NumericUpDown: measureFn suffix width uses ctx.textWidth (revert-proof: scaled ctx gives wider measure)" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 9, .step = 1, .value = 5 });
    // cell ctx: "5" = 1, " ^v" = 3 → total = 4
    const d_cell = nud.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d_cell.w);
    // A scaled ctx: each char is 3 columns wide. "5" = 3, " " = 3, "^" = 3, "v" = 3 → total 12.
    // If the raw constant (3) were used: val_w(3) + 3(raw) = 6, NOT 12.
    const scaled_tw = struct {
        fn f(_: ?*const anyopaque, str: []const u8) u16 {
            return core.layout.cell.textWidth(str) * 3;
        }
    }.f;
    const scaled_ctx = core.LayoutContext{ .textWidthFn = scaled_tw, .line_height = 3 };
    const d_scaled = nud.control.measure(.{ .w = 120, .h = 3 }, scaled_ctx);
    try testing.expectEqual(@as(u16, 12), d_scaled.w);
}

// ── S9: native pixel paint — NumericUpDown (sunken value field + stacked raised spin buttons) ───────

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

test "NumericUpDown native paint: a SUNKEN value field + RAISED spin buttons (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 100, .step = 1, .value = 42 });
    nud.control.native_paint = true;
    nud.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    nud.control.paint(&painter, nud.control.rect, &native_test_theme);

    // The value field is SUNKEN: top-left reads the bevel_dark (shadow), bottom-left the bevel_light.
    // (Sample EDGE pixels, not interior — a frame leaves a face only well inside; the corners are unambiguous.)
    const lit = rgbaOf(.cyan, false); // bevel_light
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(shadow, ps.get(0, 0)); // sunken field top-left → shadow
    try testing.expectEqual(lit, ps.get(0, 23)); // sunken field bottom-left → lit
    // The spin-button strip (spin_w = 8, so its left edge is at x = 96 - 8 = 88) is a RAISED button: its
    // top-LEFT corner reads the lit edge, its bottom-RIGHT corner the shadow edge (unambiguous corners).
    try testing.expectEqual(lit, ps.get(88, 0)); // raised spin button top-left → lit
    try testing.expectEqual(shadow, ps.get(95, 23)); // raised spin button bottom-right → shadow
}

test "NumericUpDown native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 100, .step = 1, .value = 42 });
    nud.control.native_paint = true; // opted in...
    nud.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .blue,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!nud.control.paintEngages(&cell_only)); // ...but the theme vetoes native paint
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    nud.control.paint(&painter, nud.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "NumericUpDown native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var nud = try NumericUpDown.init(.{ .min = 0, .max = 100, .step = 1, .value = 42 }); // native_paint = false (default)
    _ = nud.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    nud.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    nud.control.render(&s);
    try testing.expectEqualStrings("4", s.at(0, 0).glyph()); // value text unperturbed
    try testing.expectEqualStrings("2", s.at(1, 0).glyph());
    try testing.expectEqualStrings("^", s.at(3, 0).glyph()); // spinner glyphs unperturbed
    try testing.expectEqualStrings("v", s.at(4, 0).glyph());
}

test "NumericUpDown: private-use text is not a key; a modified arrow steps as the plain arrow" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    try testing.expect(!nud.control.keystroke(Keystroke.char(0xF005)));
    try testing.expectApproxEqAbs(@as(f32, 5), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.keystroke(Keystroke.with(.arrow_right, .{ .ctrl = true })));
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
}

test "NumericUpDown: init refuses an inverted or non-finite range" {
    try testing.expectError(error.InvalidRange, NumericUpDown.init(.{ .min = 10, .max = 0 }));
    try testing.expectError(error.InvalidRange, NumericUpDown.init(.{ .min = std.math.nan(f32) }));
    try testing.expectError(error.InvalidRange, NumericUpDown.init(.{ .max = std.math.inf(f32) }));
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10 });
    try testing.expectError(error.InvalidRange, nud.setRange(5, 1));
    try nud.setRange(0, 4);
    try testing.expectEqual(@as(f32, 4), nud.max());
}

test "NumericUpDown: a bound signal at NaN / -0.2 / 1e20 renders clamped text, no panic (cell and native paint)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;
    const cases = [_]struct { v: f32, want: []const u8 }{
        .{ .v = std.math.nan(f32), .want = "0" },
        .{ .v = -0.2, .want = "0" },
        .{ .v = 1e20, .want = "100" },
        .{ .v = std.math.inf(f32), .want = "100" },
    };
    for (cases) |cs| {
        var sig = Signal(f32).init(cs.v);
        var nud = try NumericUpDown.init(.{ .min = 0, .max = 100 });
        try nud.bindValue(&sig);
        _ = nud.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
        nud.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
        var s = try Surface.init(testing.allocator, 20, 1);
        defer s.deinit(testing.allocator);
        nud.control.render(&s);
        try testing.expectEqualStrings(cs.want[0..1], s.at(0, 0).glyph());
        const wgt = nud.control.vtable.widget.?(&nud.control);
        try testing.expect(wgt.range_value >= 0 and wgt.range_value <= 100); // what win32 will cast
        // native paint
        var ps = try PixelSurface.init(testing.allocator, 96, 24);
        defer ps.deinit(testing.allocator);
        nud.control.native_paint = true;
        nud.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
        var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
        nud.control.paint(&painter, nud.control.rect, &native_test_theme);
    }
}

test "NumericUpDown: measure is the width of the range's widest end, not of the current value" {
    var sig = Signal(f32).init(5);
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 100 });
    try nud.bindValue(&sig);
    // "100" (3) + " ^v" (3): the room the value will need at max, though it reads 5 now.
    const d = nud.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), d.w);
    var nud_neg = try NumericUpDown.init(.{ .min = -50, .max = 9 });
    try testing.expectEqual(@as(u16, 3 + 3), nud_neg.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell).w); // "-50"
}

test "NumericUpDown: decimals shows exactly that many places" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("3.5", formatNumber(3.5, 1, &buf));
    try testing.expectEqualStrings("3.50", formatNumber(3.5, 2, &buf));
    try testing.expectEqualStrings("4", formatNumber(3.6, 0, &buf));
    try testing.expectEqualStrings("0.123457", formatNumber(0.1234567, 9, &buf)); // clamped to 6 places
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .value = 3.5, .decimals = 1 });
    try testing.expectEqualStrings("3.5", formatNumber(nud.currentValue(), nud.decimals, &buf));
    // 1e20 formats without an integer cast
    try testing.expectEqualStrings("100000000000000000000", formatNumber(1e20, 0, &buf));
}

test "NumericUpDown.fromControl: the vtable-keyed downcast finds a NumericUpDown and rejects any other control (b8 W3)" {
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 3 });
    try std.testing.expect(NumericUpDown.fromControl(&nud.control).? == &nud);
    var tb = @import("text_block.zig").TextBlock.init("x");
    try std.testing.expect(NumericUpDown.fromControl(&tb.control) == null);
}

test "NumericUpDown keys: with the set_value cap unheld Right/Home/End are consumed but change nothing; held in invoke_caps they move it" {
    const ADMIN: core.Cap = 7;
    var nud = try NumericUpDown.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    nud.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    try testing.expect(nud.control.keystroke(Keystroke.key(.arrow_right))); // consumed (focus stays), value unchanged
    try testing.expect(nud.control.keystroke(Keystroke.key(.home))); // consumed (focus stays), value unchanged
    try testing.expect(nud.control.keystroke(Keystroke.key(.end))); // consumed (focus stays), value unchanged
    try testing.expectEqual(@as(f32, 5), nud.currentValue());
    const held = [_]core.Cap{ADMIN};
    nud.invoke_caps = .{ .held = &held };
    try testing.expect(nud.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(f32, 6), nud.currentValue());
    try testing.expect(nud.control.keystroke(Keystroke.key(.end)));
    try testing.expectEqual(@as(f32, 10), nud.currentValue());
    try testing.expect(nud.control.keystroke(Keystroke.key(.home)));
    try testing.expectEqual(@as(f32, 0), nud.currentValue());
}
