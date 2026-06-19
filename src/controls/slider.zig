//! `Slider` — a bound numeric value in [min, max] (win32 msctls_trackbar32 / GtkScale / NSSlider).
//!
//! **Value model**: holds a `value: f32` in `[min, max]`. Two reactivity modes — either a bound
//! `Signal(f32)` (call `bindValue`) or direct `setValue`. Both paths clamp to `[min, max]`, fire
//! the optional `on_change` callback, and invalidate visually.
//!
//! **Keys**: Left (0xF004) / Down (0xF002) decrease by `step`; Right (0xF005) / Up (0xF003)
//! increase by `step`; Home (0xF006) → min; End (0xF007) → max. Tab/Escape NOT consumed.
//!
//! **Semantic face**: `role = .field`, focusable, `Verb.set_value` (public action for agent control
//! — currently wired to the keyboard path; an agent calls `setValue` directly via the semantic text
//! sink or the typed API). `NativeWidget.value` = normalized `(value - min) / (max - min)` in
//! `[0, 1]`, agent-readable without casting to the concrete type.
//!
//! **Render**: `[====|----]` — filled cells left of the thumb, `|` thumb, unfilled right.
//! Theme: filled region in `accent`, track in `border`, focused bracket in `accent`. Width is
//! flexible (takes the full available width, minimum 4). Maps to `WidgetKind.slider`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

pub const Slider = struct {
    control: Control,
    /// Minimum value of the range (inclusive).
    min: f32 = 0.0,
    /// Maximum value of the range (inclusive). Must be > min.
    max: f32 = 1.0,
    /// Step size for keyboard adjustments.
    step: f32 = 0.1,
    /// Current value. Clamped to [min, max] on every write.
    value: f32 = 0.0,
    /// Optional bound signal. When set, `currentValue()` reads through it.
    value_sig: ?*Signal(f32) = null,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired on value change. Receives `(*Control, new_value, ctx)`.
    on_change: ?*const fn (*Control, value: f32, ctx: ?*anyopaque) void = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Slider = @fieldParentPtr("control", c);
        // NativeWidget.value = normalized [0,1] so an agent can read it without knowing min/max.
        return .{ .kind = .slider, .value = self.normalizedValue() };
    }

    /// Initialise with min, max, step, and initial value. `value` is clamped immediately.
    pub fn init(min: f32, max: f32, step: f32, value: f32) Slider {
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

    /// Initialise with a name label (for the semantic projection to identify it).
    pub fn initNamed(name: []const u8, min: f32, max: f32, step: f32, value: f32) Slider {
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
    pub fn currentValue(self: *const Slider) f32 {
        return if (self.value_sig) |s| s.get() else self.value;
    }

    /// Normalized value in [0, 1]: `(value - min) / (max - min)`. Clamps to [0,1] on degenerate range.
    pub fn normalizedValue(self: *const Slider) f32 {
        const range = self.max - self.min;
        if (range <= 0) return 0;
        return std.math.clamp((self.currentValue() - self.min) / range, 0.0, 1.0);
    }

    /// Thumb column position for a given track width (integer column, 0 ≤ pos < track_w).
    pub fn thumbCol(self: *const Slider, track_w: u16) u16 {
        if (track_w == 0) return 0;
        const norm = self.normalizedValue();
        const col: u16 = @intFromFloat(@round(norm * @as(f32, @floatFromInt(track_w - 1))));
        return @min(col, track_w - 1);
    }

    /// Set value directly (no signal). Clamps to [min, max]. Fires callback if changed.
    pub fn setValue(self: *Slider, v: f32) void {
        const clamped = std.math.clamp(v, self.min, self.max);
        const old = self.currentValue();
        self.value = clamped;
        if (self.value_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Recover the `*Slider` from its embedded control ONLY if `c` is genuinely a Slider (its vtable
    /// matches). A DIFFERENT control mapped to the same native widget — e.g. `ScrollBar`, which also
    /// projects `WidgetKind.slider` and so realizes as a trackbar — returns null, so a shared WM_HSCROLL
    /// handler can't `@fieldParentPtr`-mis-cast it and read garbage `min`/`max` (a real crash on Windows).
    pub fn fromControl(c: *Control) ?*Slider {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    /// Adjust value by one step in the given direction (+1 or -1). Clamps at bounds.
    pub fn adjust(self: *Slider, direction: i32) void {
        const delta: f32 = self.step * @as(f32, @floatFromInt(direction));
        self.setValue(self.currentValue() + delta);
    }

    /// Bind to a `Signal(f32)`. Reads through the signal from now on; `sig.set(v)` drives the slider.
    pub fn bindValue(self: *Slider, sig: *Signal(f32)) void {
        if (self.value_sig) |old| old.unsubscribe(&self.control);
        self.value_sig = sig;
        sig.subscribe(&self.control, .visual);
    }

    /// Drop the signal binding. Falls back to `self.value`.
    pub fn unbind(self: *Slider) void {
        if (self.value_sig) |s| {
            s.unsubscribe(&self.control);
            self.value_sig = null;
        }
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *Slider = @fieldParentPtr("control", c);
        return switch (key) {
            0xF004, 0xF002 => blk: { // Left / Down: decrease
                self.adjust(-1);
                break :blk true;
            },
            0xF005, 0xF003 => blk: { // Right / Up: increase
                self.adjust(1);
                break :blk true;
            },
            0xF006 => blk: { // Home: min
                self.setValue(self.min);
                break :blk true;
            },
            0xF007 => blk: { // End: max
                self.setValue(self.max);
                break :blk true;
            },
            '\t', 0x1B => false, // Tab / Escape: pass through
            else => false,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        // Slider is purely visual / track-based: take all available width, minimum 4 (brackets + thumb).
        const w: u16 = @max(avail.w, 4);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Slider = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        // Layout: "[" + track_w cells + "]", total = r.w
        // track_w = r.w - 2 (for the two bracket chars); minimum 1.
        const track_w: u16 = if (r.w >= 3) r.w - 2 else 1;
        const thumb = self.thumbCol(track_w);

        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        const bracket_col: Color = if (c.sem_state.focused) accent else border;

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
        if (r.w >= 2) {
            _ = render.drawText(s, x, r.y, x +| 1, "]", bracket_col);
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Slider: maps to WidgetKind.slider, NativeWidget.value is normalized" {
    var sl = Slider.init(0, 10, 1, 5);
    const wgt = sl.control.vtable.widget.?(&sl.control);
    try testing.expectEqual(core.WidgetKind.slider, wgt.kind);
    try testing.expectApproxEqAbs(@as(f32, 0.5), wgt.value, 1e-5);
}

test "Slider: fromControl is vtable-guarded — a non-Slider control returns null (no mis-cast)" {
    var sl = Slider.init(0, 10, 1, 5);
    try testing.expectEqual(&sl, Slider.fromControl(&sl.control).?);
    // A different control type that shares WidgetKind.slider (ScrollBar) must NOT recover as a Slider —
    // without the vtable guard `fromControl` would @fieldParentPtr it and read garbage min/max (the
    // win32 WM_HSCROLL crash). Any non-Slider control proves the guard; use a TextBlock.
    var tb = @import("text_block.zig").TextBlock.init("x");
    try testing.expect(Slider.fromControl(&tb.control) == null);
}

test "Slider: setValue clamps to [min, max]" {
    var sl = Slider.init(0, 10, 1, 5);
    sl.setValue(15);
    try testing.expectApproxEqAbs(@as(f32, 10), sl.currentValue(), 1e-5);
    sl.setValue(-3);
    try testing.expectApproxEqAbs(@as(f32, 0), sl.currentValue(), 1e-5);
}

test "Slider: adjust increases/decreases by step, clamps at bounds" {
    var sl = Slider.init(0, 10, 1, 5);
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
    var sl = Slider.init(0, 10, 1, 5);
    try testing.expect(sl.control.on_key.?(&sl.control, 0xF005)); // Right
    try testing.expectApproxEqAbs(@as(f32, 6), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.on_key.?(&sl.control, 0xF004)); // Left
    try testing.expectApproxEqAbs(@as(f32, 5), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.on_key.?(&sl.control, 0xF003)); // Up
    try testing.expectApproxEqAbs(@as(f32, 6), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.on_key.?(&sl.control, 0xF002)); // Down
    try testing.expectApproxEqAbs(@as(f32, 5), sl.currentValue(), 1e-5);
}

test "Slider: Home/End jump to min/max" {
    var sl = Slider.init(0, 10, 1, 5);
    try testing.expect(sl.control.on_key.?(&sl.control, 0xF007)); // End
    try testing.expectApproxEqAbs(@as(f32, 10), sl.currentValue(), 1e-5);
    try testing.expect(sl.control.on_key.?(&sl.control, 0xF006)); // Home
    try testing.expectApproxEqAbs(@as(f32, 0), sl.currentValue(), 1e-5);
}

test "Slider: Tab and Escape not consumed" {
    var sl = Slider.init(0, 10, 1, 5);
    try testing.expect(!sl.control.on_key.?(&sl.control, '\t'));
    try testing.expect(!sl.control.on_key.?(&sl.control, 0x1B));
}

test "Slider: normalizedValue proportional to position" {
    var sl = Slider.init(0, 10, 1, 0);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sl.normalizedValue(), 1e-5);
    sl.setValue(5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), sl.normalizedValue(), 1e-5);
    sl.setValue(10);
    try testing.expectApproxEqAbs(@as(f32, 1.0), sl.normalizedValue(), 1e-5);
}

test "Slider: thumbCol proportional to track width" {
    var sl = Slider.init(0, 10, 1, 0);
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
    var sl = Slider.init(0, 10, 1, 0);
    sl.bindValue(&sig);
    sl.control.needs_render = false;
    sig.set(7);
    try testing.expect(sl.control.needs_render);
    try testing.expectApproxEqAbs(@as(f32, 7), sl.currentValue(), 1e-5);
}

test "Slider: unbind stops signal invalidation" {
    var sig = Signal(f32).init(0);
    var sl = Slider.init(0, 10, 1, 0);
    sl.bindValue(&sig);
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
    var sl = Slider.init(0, 10, 1, 5);
    sl.on_change = onChange;
    sl.control.ctx = &ctx_data;

    sl.setValue(7);
    try testing.expectApproxEqAbs(@as(f32, 7), last_value, 1e-5);
    try testing.expectEqual(@as(u32, 1), change_count);

    sl.setValue(7); // same value ⇒ no callback
    try testing.expectEqual(@as(u32, 1), change_count);
}

test "Slider: renders track with thumb, brackets, correct lengths" {
    var sl = Slider.init(0, 10, 1, 0); // value=0 → thumb at left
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

test "Slider: role is .field, focusable (on_key set)" {
    const sl = Slider.init(0, 10, 1, 5);
    try testing.expectEqual(core.Role.field, sl.control.role);
    try testing.expect(sl.control.on_key != null);
}
