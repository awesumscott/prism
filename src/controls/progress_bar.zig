//! `ProgressBar` — a horizontal fill indicator (win32 `msctls_progress32` / GtkProgressBar equivalent).
//!
//! Displays a filled track proportional to `value` (0.0–1.0). Display-only: not focusable, no keyboard
//! input, no actions. An agent can READ the current value via the semantic face's `NativeWidget.value`
//! field (exposed through `widgetFn`).
//!
//! **Reactivity**: holds a `Signal(f32)` pointer (`value_sig`). When set, `value` is derived from the
//! signal; when not set, the local `value` field is used. Call `bindValue(sig)` to subscribe; call
//! `setValue(v)` for a direct imperative update. Both paths fire `.visual` invalidation.
//!
//! **Role**: `.region` (reuse over adding `.progress` to the Role enum — the task spec's preferred call,
//! which avoids Role churn). The semantic value is surfaced via `NativeWidget.value` (agent-readable) and
//! the `name` field (caller-settable for context, e.g. "Loading…").
//!
//! **Render**: filled cells in `accent`, track cells in `border` color, consuming `s.theme`.
//! Maps to `WidgetKind.progress`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

pub const ProgressBar = struct {
    control: Control,
    /// Local value (0.0–1.0). Used when no signal is bound. Clamped to [0, 1] on set.
    value: f32 = 0.0,
    /// Optional bound signal. When set, `currentValue()` reads through it.
    value_sig: ?*Signal(f32) = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const ProgressBar = @fieldParentPtr("control", c);
        // `value` is in NativeWidget so an agent can read it without visiting the concrete type.
        return .{ .kind = .progress, .value = self.currentValue() };
    }

    pub fn init(name: []const u8) ProgressBar {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .region,
                .name = name,
                // Not focusable (display-only): on_key stays null, observe_cap stays PUBLIC.
            },
        };
    }

    /// Current effective value: read through the bound signal if one is set.
    pub fn currentValue(self: anytype) f32 {
        return if (self.value_sig) |s| s.get() else self.value;
    }

    /// Set the value directly (no signal). Clamps to [0, 1]. Invalidates visually.
    pub fn setValue(self: *ProgressBar, v: f32) void {
        const clamped = std.math.clamp(v, 0.0, 1.0);
        self.value = clamped;
        self.control.invalidate(.visual);
    }

    /// Bind to a `Signal(f32)`. Reads through the signal from now on; a `sig.set(v)` triggers a repaint.
    pub fn bindValue(self: *ProgressBar, sig: *Signal(f32)) void {
        // Unsubscribe any prior binding before subscribing the new one.
        if (self.value_sig) |old| old.unsubscribe(&self.control);
        self.value_sig = sig;
        sig.subscribe(&self.control, .visual);
    }

    /// Drop the signal binding (e.g. on View teardown). Falls back to `self.value`.
    pub fn unbind(self: *ProgressBar) void {
        if (self.value_sig) |s| {
            s.unsubscribe(&self.control);
            self.value_sig = null;
        }
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        // A progress bar is purely visual: take all available width, one line high.
        // Minimum width = 2 (one filled cell + one track cell) to be meaningful.
        const w: u16 = @max(avail.w, 2);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ProgressBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const filled_cols: u16 = @intFromFloat(@round(@as(f32, @floatFromInt(r.w)) * self.currentValue()));
        const filled = @min(filled_cols, r.w);
        const track = r.w - filled;
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        var x: u16 = r.x;
        // Fill the filled region with "█" (FULL BLOCK, U+2588), or "=" in ASCII fallback.
        // Use a space with the accent as background — the cell grid carries fg; use space + fg for fill.
        // Simpler and correct: draw "█" glyphs in accent color for the fill, " " in border for track.
        var i: u16 = 0;
        while (i < filled) : (i += 1) {
            _ = render.drawText(s, x, r.y, x +| 1, "\xe2\x96\x88", accent); // "█" UTF-8: E2 96 88
            x +|= 1;
        }
        i = 0;
        while (i < track) : (i += 1) {
            _ = render.drawText(s, x, r.y, x +| 1, "\xe2\x96\x91", border); // "░" UTF-8: E2 96 91
            x +|= 1;
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "ProgressBar: maps to WidgetKind.progress" {
    var pb = ProgressBar.init("Load");
    const wgt = pb.control.vtable.widget.?(&pb.control);
    try testing.expectEqual(core.WidgetKind.progress, wgt.kind);
}

test "ProgressBar: NativeWidget carries the current value (agent-readable)" {
    var pb = ProgressBar.init("Load");
    pb.setValue(0.5);
    const wgt = pb.control.vtable.widget.?(&pb.control);
    try testing.expectApproxEqAbs(@as(f32, 0.5), wgt.value, 1e-6);
}

test "ProgressBar: setValue clamps to [0, 1]" {
    var pb = ProgressBar.init("x");
    pb.setValue(1.5);
    try testing.expectApproxEqAbs(@as(f32, 1.0), pb.currentValue(), 1e-6);
    pb.setValue(-0.5);
    try testing.expectApproxEqAbs(@as(f32, 0.0), pb.currentValue(), 1e-6);
}

test "ProgressBar: signal binding — sig.set invalidates, currentValue reads through" {
    var sig = Signal(f32).init(0.0);
    var pb = ProgressBar.init("x");
    pb.bindValue(&sig);
    pb.control.needs_render = false;
    sig.set(0.75);
    try testing.expect(pb.control.needs_render); // signal invalidated the control
    try testing.expectApproxEqAbs(@as(f32, 0.75), pb.currentValue(), 1e-6);
}

test "ProgressBar: unbind stops signal invalidation" {
    var sig = Signal(f32).init(0.0);
    var pb = ProgressBar.init("x");
    pb.bindValue(&sig);
    pb.unbind();
    pb.control.needs_render = false;
    sig.set(0.5);
    try testing.expect(!pb.control.needs_render);
}

test "ProgressBar: renders correct fill at 50%" {
    var pb = ProgressBar.init("x");
    pb.setValue(0.5);
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    // First 5 cells should be "█" (accent), next 5 should be "░" (border)
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 0).glyph()); // "█" — filled
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(4, 0).glyph()); // "█" — filled
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(5, 0).glyph()); // "░" — track
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(9, 0).glyph()); // "░" — track
}

test "ProgressBar: renders full bar at 1.0" {
    var pb = ProgressBar.init("x");
    pb.setValue(1.0);
    _ = pb.control.measure(.{ .w = 4, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 1 });
    var s = try Surface.init(testing.allocator, 4, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 0).glyph());
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(3, 0).glyph());
}

test "ProgressBar: renders empty bar at 0.0" {
    var pb = ProgressBar.init("x");
    pb.setValue(0.0);
    _ = pb.control.measure(.{ .w = 4, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 1 });
    var s = try Surface.init(testing.allocator, 4, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(0, 0).glyph());
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(3, 0).glyph());
}

test "ProgressBar: fill width rounds correctly for non-round values" {
    var pb = ProgressBar.init("x");
    pb.setValue(0.33);
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    // 0.33 * 10 = 3.3 → round = 3 filled cells
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(2, 0).glyph()); // cell 2: filled
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(3, 0).glyph()); // cell 3: track
}

test "ProgressBar: not focusable (on_key is null)" {
    const pb = ProgressBar.init("x");
    try testing.expect(pb.control.on_key == null);
}

test "ProgressBar: role is .region" {
    const pb = ProgressBar.init("Load");
    try testing.expectEqual(core.Role.region, pb.control.role);
}
