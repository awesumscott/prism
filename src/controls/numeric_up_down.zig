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
//! (normalized [0,1]). No native widget mapping yet (`widget = null` — follow-on).
//!
//! **Render**: `42 ^v` (ascii7) / `42 ▲▼` (unicode) — formatted value then a space and the
//! spinner pair. Theme: accent color when focused, border color for the spinner glyphs.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
        // owner_draw = false (default): a native backend maps this to msctls_updown32+EDIT; a non-native
        // backend (cell/terminal) uses renderFn (the value + spinner glyphs). Both paths are covered.
    };

    pub fn init(min: f32, max: f32, step: f32, value: f32) NumericUpDown {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .field,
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
        // Spinner glyph widths: measure through ctx so the pixel projection gets real px widths,
        // not the raw cell-unit constant 2 that was here before (the owner-draw cross-projection bug:
        // a raw count == device-pixels only in the cell unit; in px mode each glyph may be 8+ px wide).
        const tier = glyphs.current();
        const up_g: []const u8 = if (tier == .ascii7) "^" else "\xe2\x96\xb2"; // ▲
        const dn_g: []const u8 = if (tier == .ascii7) "v" else "\xe2\x96\xbc"; // ▼
        const spin_w: u16 = ctx.textWidth(up_g) +| ctx.textWidth(dn_g);
        const total: u16 = val_w +| ctx.textWidth(" ") +| spin_w;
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

    /// Native widget descriptor: maps to `.numericupdown` so a native backend (win32) creates a
    /// msctls_updown32+EDIT buddy pair. `value` = current raw value; `nud_min`/`nud_max`/`nud_step`
    /// carry the range + step so the backend can configure UDM_SETRANGE32 and step the value correctly.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const NumericUpDown = @fieldParentPtr("control", c);
        return .{
            .kind = .numericupdown,
            .value = self.currentValue(),
            .nud_min = self.min,
            .nud_max = self.max,
            .nud_step = self.step,
        };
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

test "NumericUpDown: role = .field, focusable; widget fn maps to .numericupdown with range" {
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

// ── REVERT-PROOF: owner-draw ctx routing ─────────────────────────────────────────────────────────
// This test proves that `measureFn` routes the spinner glyph widths through `ctx.textWidth` rather
// than using a raw cell-unit constant (the `+| 1 +| 2` that was here before the fix). A pixel-native
// projection supplies a scaled `LayoutContext` where each character is 4 units wide; the measured
// width MUST reflect the actual glyph widths, not the raw cell count of 2.
//
// REVERT-PROOF: revert the measureFn to use `+| 1 +| 2` instead of `ctx.textWidth(...)` and this
// test fails: with the scaled ctx, the spinner contribution should be 4+4=8 but the old code gives 2.
test "NumericUpDown REVERT-PROOF: measureFn routes spinner glyphs through ctx.textWidth (not raw constants)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7); // ascii7 glyphs: "^" and "v" are each 1 cell column (but N px in pixel ctx)
    defer glyphs.mode = saved;

    // A scaled layout context: every character is 4 units wide (simulates a pixel backend with 4px/char).
    // textWidth is a METHOD dispatching through the textWidthFn(ctx, str) pair — the cell ctx leaves
    // text_ctx null, so the measure fn ignores it.
    const scaled_textWidth = struct {
        fn f(_: ?*const anyopaque, s: []const u8) u16 {
            return @as(u16, @intCast(s.len)) *| 4;
        }
    }.f;
    const px_ctx = core.LayoutContext{ .textWidthFn = scaled_textWidth, .line_height = 8 };

    var nud = NumericUpDown.init(0, 9, 1, 5); // value "5" → 1 char × 4 = 4 units wide
    const d = nud.control.measure(.{ .w = 200, .h = 8 }, px_ctx);
    // Expected: textWidth("5")=4 + textWidth(" ")=4 + textWidth("^")=4 + textWidth("v")=4 = 16.
    // With the OLD raw `+| 1 +| 2` the result would be 4 + 1 + 2 = 7. The ctx-routed fix gives 16.
    try testing.expectEqual(@as(u16, 16), d.w);
    // Height must also follow ctx.line_height = 8, not the raw cell height 1.
    try testing.expectEqual(@as(u16, 8), d.h);
}
