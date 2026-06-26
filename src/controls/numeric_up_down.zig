//! `NumericUpDown` — a bound integer or f32 value with min/max/step (WinForms NumericUpDown /
//! msctls_updown32 / GtkSpinButton / NSStepperCell+NSTextField).
//!
//! **Value model**: holds `value: f32` in `[min, max]`. Optionally bind a `Signal(f32)` via
//! `bindValue` (reads through the signal; `sig.set()` drives the control). An `on_change`
//! callback fires on every value change. Both may coexist (same model as Slider).
//!
//! **Keys**: Up (0xF003) / Right (0xF005) increase by `step`; Down (0xF002) / Left (0xF004)
//! decrease. Home → min, End → max. Tab/Escape NOT consumed (FocusRing acts on them).
//!
//! **Semantic face**: `role = .field`, focusable, value agent-readable via `NativeWidget.value`
//! (raw current value). Native mapping: `.numericupdown` → win32 msctls_updown32 + buddy EDIT.
//!
//! **Render**: `42 ^v` (ascii7) / `42 ▲▼` (unicode) — formatted value then a space and the
//! spinner pair. Theme: accent color when focused, border color for the spinner glyphs.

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

pub const NumericUpDown = struct {
    control: Control,
    min: f32 = 0.0,
    max: f32 = 100.0,
    step: f32 = 1.0,
    /// Current value; always clamped to [min, max]. Reads through `value_sig` when bound.
    value: f32 = 0.0,
    /// Optional bound signal. When set, `currentValue()` reads through it; `setValue` also writes it.
    value_sig: ?*Signal(f32) = null,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired on value change. Receives `(*Control, new_value, ctx)`.
    on_change: ?*const fn (*Control, value: f32, ctx: ?*anyopaque) void = null,
    /// Number of decimal places shown (0 = integer display; 2 = two decimal places).
    decimals: u8 = 0,
    /// Backend-selection opt-in (mirrors `Button.native_paint`, S4). When `true` AND the theme is
    /// pixel-capable, the native `paint` body draws a msctls_updown32 + buddy EDIT: a SUNKEN value
    /// field + a stacked pair of small RAISED spin buttons (▲/▼) at the right end. `false` (default) ⇒
    /// the cell `render` / CellAdapter blit. The CELL path is UNTOUCHED; S7 generalizes the per-control bool.
    native_paint: bool = false,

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
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // Native widget mapping: msctls_updown32 + buddy EDIT. The win32 backend creates two HWNDs per
        // control (buddy EDIT at the arranged rect + the updown spinner auto-positioned by UDM_SETBUDDY),
        // reading nud_min/nud_max + the raw value from the descriptor. Cell + non-win32 backends use the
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
        // @intFromFloat(@round(spec.value)). `nud_min`/`nud_max` are the integer range bounds fed to
        // UDM_SETRANGE32. `nud_step` is informational (onNudDelta drives via NumericUpDown.adjust(iDelta)).
        return .{
            .kind = .numericupdown,
            .value = self.currentValue(),
            .nud_min = self.min,
            .nud_max = self.max,
            .nud_step = self.step,
        };
    }

    pub fn init(min: f32, max: f32, step: f32, value: f32) NumericUpDown {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .actions = &actions,
                .on_key = onKey,
            },
            .min = min,
            .max = max,
            .step = step,
            .value = std.math.clamp(value, min, max),
        };
    }

    pub fn initNamed(name: []const u8, min: f32, max: f32, step: f32, value: f32) NumericUpDown {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .name = name,
                .actions = &actions,
                .on_key = onKey,
            },
            .min = min,
            .max = max,
            .step = step,
            .value = std.math.clamp(value, min, max),
        };
    }

    /// Current effective value: reads through the bound signal if one is set.
    pub fn currentValue(self: *const NumericUpDown) f32 {
        return if (self.value_sig) |s| s.get() else self.value;
    }

    /// Normalized value in [0, 1] for the semantic face.
    pub fn normalizedValue(self: *const NumericUpDown) f32 {
        const range = self.max - self.min;
        if (range <= 0) return 0;
        return std.math.clamp((self.currentValue() - self.min) / range, 0.0, 1.0);
    }

    /// Set value directly. Clamps to [min, max]. Fires callback + writes signal if changed.
    pub fn setValue(self: *NumericUpDown, v: f32) void {
        const clamped = std.math.clamp(v, self.min, self.max);
        const old = self.currentValue();
        self.value = clamped;
        if (self.value_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Adjust by one step in the given direction (+1 = up, -1 = down). Clamps at bounds.
    pub fn adjust(self: *NumericUpDown, direction: i32) void {
        const delta: f32 = self.step * @as(f32, @floatFromInt(direction));
        self.setValue(self.currentValue() + delta);
    }

    /// Bind to a `Signal(f32)`. Reads through it; `sig.set(v)` drives the control.
    pub fn bindValue(self: *NumericUpDown, sig: *Signal(f32)) void {
        if (self.value_sig) |old| old.unsubscribe(&self.control);
        self.value_sig = sig;
        sig.subscribe(&self.control, .visual);
        self.value = std.math.clamp(sig.get(), self.min, self.max);
    }

    /// Drop the signal binding. Falls back to `self.value`.
    pub fn unbind(self: *NumericUpDown) void {
        if (self.value_sig) |s| {
            s.unsubscribe(&self.control);
            self.value_sig = null;
        }
    }

    /// Format the current value into `buf`. Returns the written slice.
    fn formatValue(self: *const NumericUpDown, buf: []u8) []const u8 {
        const v = self.currentValue();
        if (self.decimals == 0) {
            const iv: i64 = @intFromFloat(@round(v));
            return std.fmt.bufPrint(buf, "{d}", .{iv}) catch buf[0..0];
        } else {
            return std.fmt.bufPrint(buf, "{d:.2}", .{v}) catch buf[0..0];
        }
    }

    // ── vtable implementations ─────────────────────────────────────────────────────────────────────

    fn onKey(c: *Control, key: u21) bool {
        const self: *NumericUpDown = @fieldParentPtr("control", c);
        return switch (key) {
            0xF003, 0xF005 => blk: { // Up / Right: increase
                self.adjust(1);
                break :blk true;
            },
            0xF002, 0xF004 => blk: { // Down / Left: decrease
                self.adjust(-1);
                break :blk true;
            },
            0xF006 => blk: { // Home: jump to min
                self.setValue(self.min);
                break :blk true;
            },
            0xF007 => blk: { // End: jump to max
                self.setValue(self.max);
                break :blk true;
            },
            '\t', 0x1B => false, // Tab / Escape: pass through
            else => false,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *NumericUpDown = @fieldParentPtr("control", c);
        // Estimate digit width by formatting max and min, take the wider.
        var buf: [32]u8 = undefined;
        const fmt_max = blk: {
            var tmp = self.*;
            tmp.value = self.max;
            break :blk ctx.textWidth(tmp.formatValue(&buf));
        };
        const fmt_min = blk: {
            var tmp = self.*;
            tmp.value = self.min;
            break :blk ctx.textWidth(tmp.formatValue(&buf));
        };
        const val_w: u16 = @max(fmt_max, fmt_min);
        // + space + up-glyph + down-glyph: measure through ctx so pixel projections scale correctly.
        // Use the ascii7 forms ("^" and "v") — single-column in cell, but ctx.textWidth scales to pixels.
        const suffix_w: u16 = ctx.textWidth(" ") +| ctx.textWidth("^") +| ctx.textWidth("v");
        const total: u16 = val_w +| suffix_w;
        return .{
            .w = @min(total, avail.w),
            .h = if (avail.h == 0) 0 else ctx.line_height,
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const NumericUpDown = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const val_col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;
        const spin_col = s.theme.color(.border);

        var buf: [32]u8 = undefined;
        const val_str = self.formatValue(&buf);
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

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const NumericUpDown, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native msctls_updown32 + buddy EDIT). DEFINING
    /// feature: a SUNKEN value field across the left + a stacked pair of RAISED spin buttons (up ▲ / down ▼)
    /// at the right end, each arrow approximated by stacked `fillRect` rows (no triangle primitive). Falls
    /// back (no-op) when not engaged so the cell path is never regressed.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const NumericUpDown = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);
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
            const val_color: Color = if (c.sem_state.focused) theme.color(.accent) else base;
            const val_rgba = painter.resolveColor(val_color, false);
            const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
            var buf: [32]u8 = undefined;
            const val_str = self.formatValue(&buf);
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

    /// Compose a small triangular arrow (▲ when `up`, ▼ when down) inside `box` from stacked `fillRect`
    /// rows — there is no triangle primitive. The widest row sits at the base; rows narrow toward the apex.
    fn drawArrow(painter: *PixelPainter, box: PixelRect, up: bool, color: pixel_surface.Rgba) void {
        // A compact arrow centered in the button face: `n` rows, each a horizontal bar that grows (up) or
        // shrinks (down) toward the apex. Keep it small so a thin button still shows it.
        const n: u32 = @min(@max(box.h / 3, 2), box.h -| 2);
        if (n == 0 or box.w < 3) return;
        const cx = box.x +| box.w / 2;
        const top = box.y +| (box.h -| n) / 2;
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            // Row half-width: for an up-arrow the apex (half=0) is at the top; for down at the bottom.
            const step = if (up) i else (n - 1 - i);
            const half = @min(step, box.w / 2 -| 1);
            const w = 1 + 2 *| half;
            painter.fillRect(.{ .x = cx -| half, .y = top +| i, .w = w, .h = 1 }, color);
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "NumericUpDown: init clamps value to [min, max]" {
    var nud_hi = NumericUpDown.init(0, 10, 1, 15); // 15 > max 10
    try testing.expectApproxEqAbs(@as(f32, 10), nud_hi.currentValue(), 1e-5);
    var nud_lo = NumericUpDown.init(5, 20, 1, 0); // 0 < min 5
    try testing.expectApproxEqAbs(@as(f32, 5), nud_lo.currentValue(), 1e-5);
}

test "NumericUpDown: setValue clamps + fires on_change; same value is a no-op" {
    const Ctx = struct { last: f32, count: u32 };
    var ctx_data = Ctx{ .last = -1, .count = 0 };
    var nud = NumericUpDown.init(0, 10, 1, 5);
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
    var nud = NumericUpDown.init(0, 10, 2, 5);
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
    var nud = NumericUpDown.init(0, 10, 1, 5);
    try testing.expect(nud.control.on_key.?(&nud.control, 0xF003)); // Up
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.on_key.?(&nud.control, 0xF002)); // Down
    try testing.expectApproxEqAbs(@as(f32, 5), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.on_key.?(&nud.control, 0xF005)); // Right
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.on_key.?(&nud.control, 0xF004)); // Left
    try testing.expectApproxEqAbs(@as(f32, 5), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.on_key.?(&nud.control, 0xF006)); // Home → min
    try testing.expectApproxEqAbs(@as(f32, 0), nud.currentValue(), 1e-5);
    try testing.expect(nud.control.on_key.?(&nud.control, 0xF007)); // End → max
    try testing.expectApproxEqAbs(@as(f32, 10), nud.currentValue(), 1e-5);
    try testing.expect(!nud.control.on_key.?(&nud.control, '\t'));
    try testing.expect(!nud.control.on_key.?(&nud.control, 0x1B));
}

test "NumericUpDown: signal binding — sig.set drives value + invalidates; unbind stops it" {
    var sig = Signal(f32).init(3);
    var nud = NumericUpDown.init(0, 10, 1, 0);
    nud.bindValue(&sig);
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
    const nud = NumericUpDown.init(0, 10, 1, 5);
    try testing.expectEqual(core.Role.field, nud.control.role);
    try testing.expect(nud.control.on_key != null);
    try testing.expect(nud.control.vtable.widget != null);
    const wgt = nud.control.vtable.widget.?(&nud.control);
    try testing.expectEqual(core.WidgetKind.numericupdown, wgt.kind);
    try testing.expectApproxEqAbs(@as(f32, 5), wgt.value, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0), wgt.nud_min, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 10), wgt.nud_max, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1), wgt.nud_step, 1e-5);
    // owner_draw must NOT be set (win32 takes the native path, not the PrismOwnerDraw fallback)
    try testing.expect(!nud.control.vtable.owner_draw);
}

test "NumericUpDown: renders value text + spinner glyphs (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var nud = NumericUpDown.init(0, 100, 1, 42);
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
    const nud = NumericUpDown.init(0, 10, 1, 5);
    try testing.expectEqual(core.Role.field, nud.control.role);
    try testing.expectEqual(@as(usize, 1), nud.control.actions.len);
    try testing.expectEqual(core.Verb.set_value, nud.control.actions[0].verb);
}

test "NumericUpDown: set_value action handler steps value up by one step" {
    var nud = NumericUpDown.init(0, 10, 1, 5);
    nud.control.actions[0].handler.?(&nud.control, null);
    try testing.expectApproxEqAbs(@as(f32, 6), nud.currentValue(), 1e-5);
}

test "NumericUpDown: measureFn suffix width uses ctx.textWidth (revert-proof: scaled ctx gives wider measure)" {
    var nud = NumericUpDown.init(0, 9, 1, 5);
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
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "NumericUpDown native paint: a SUNKEN value field + RAISED spin buttons (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var nud = NumericUpDown.init(0, 100, 1, 42);
    nud.native_paint = true;
    nud.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    nud.control.paint(&painter, nud.control.rect, &native_test_theme);

    // The value field is SUNKEN: top-left reads the bevel_dark (shadow), bottom-left the bevel_light.
    // (Sample EDGE pixels, not interior — a frame leaves a face only well inside; the corners are unambiguous.)
    const lit = rgbaOf(.cyan, false); // bevel_light
    const shadow = rgbaOf(.red, false); // bevel_dark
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
    var nud = NumericUpDown.init(0, 100, 1, 42);
    nud.native_paint = true; // opted in...
    nud.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .blue, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!nud.paintEngages(&cell_only)); // ...but the theme vetoes native paint
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    nud.control.paint(&painter, nud.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "NumericUpDown native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var nud = NumericUpDown.init(0, 100, 1, 42); // native_paint = false (default)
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
