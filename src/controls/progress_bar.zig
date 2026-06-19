//! `ProgressBar` — a fill indicator with determinate and indeterminate (marquee) modes.
//!
//! **Determinate**: displays a filled track proportional to `value` (0.0–1.0). Works horizontally
//! (left-to-right fill) or vertically (bottom-up fill, set `orientation = .vertical`).
//!
//! **Indeterminate / marquee**: `indeterminate = true` ignores `value` and shows a moving band
//! (~1/4 of the track) that sweeps across on each `tick()` call. Mirrors the Spinner pattern: the
//! caller drives the animation from a frame loop; the control carries no scheduler.
//!
//! **Display-only**: not focusable, no keyboard input, no actions.
//!
//! **Reactivity**: holds a `Signal(f32)` pointer (`value_sig`). When set, `value` is derived from
//! the signal; when not set, the local `value` field is used. Call `bindValue(sig)` to subscribe;
//! call `setValue(v)` for a direct imperative update. Both paths fire `.visual` invalidation.
//!
//! **Role**: `.region` (reuse over adding `.progress` to the Role enum — the task spec's preferred
//! call, which avoids Role churn). The semantic value is surfaced via `NativeWidget.value`
//! (agent-readable) and the `name` field (caller-settable for context, e.g. "Loading…").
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

/// Stacking axis for the progress bar. `.horizontal` (default) fills left-to-right; `.vertical`
/// fills bottom-up (natural for level meters, download thermometers, etc.).
pub const Orientation = enum { horizontal, vertical };

pub const ProgressBar = struct {
    control: Control,
    /// Local value (0.0–1.0). Used when no signal is bound and `indeterminate = false`.
    /// Clamped to [0, 1] on set.
    value: f32 = 0.0,
    /// Optional bound signal. When set, `currentValue()` reads through it.
    value_sig: ?*Signal(f32) = null,
    /// Orientation: `.horizontal` (default, left-to-right fill) or `.vertical` (bottom-up fill).
    orientation: Orientation = .horizontal,
    /// Indeterminate / marquee mode. When `true`, ignores `value` and draws a ~1/4-width moving
    /// band driven by `tick()`. The Spinner pattern applied to a progress track.
    indeterminate: bool = false,
    /// Band leading-edge position in abstract units (0 … track_len + band_len), advanced by `tick()`.
    /// Wraps around. Only meaningful when `indeterminate = true`.
    marquee_pos: u16 = 0,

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

    /// Advance the indeterminate marquee band by one cell and invalidate visually. Safe to call
    /// every frame from the render loop; has no effect (no invalidation) when `indeterminate = false`.
    /// The wrap length is `rect.w + band_width` (horizontal) or `rect.h + band_height` (vertical),
    /// so the band smoothly enters and exits. The rect must be arranged before calling `tick` for the
    /// wrap to be correct; in practice, measure + arrange happen before the first frame.
    pub fn tick(self: *ProgressBar) void {
        if (!self.indeterminate) return;
        const track = switch (self.orientation) {
            .horizontal => self.control.rect.w,
            .vertical => self.control.rect.h,
        };
        // Band width = max(1, track/4). Wrap = track + band so the band fully exits before wrapping.
        const band: u16 = @max(1, track / 4);
        const wrap = track +| band;
        self.marquee_pos = if (wrap == 0) 0 else (self.marquee_pos + 1) % wrap;
        self.control.invalidate(.visual);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ProgressBar = @fieldParentPtr("control", c);
        // Horizontal: take all available width, one line high. Min width = 2.
        // Vertical: take all available height, one column wide. Min height = 2.
        return switch (self.orientation) {
            .horizontal => .{
                .w = @max(avail.w, 2),
                .h = if (avail.h == 0) 0 else ctx.line_height,
            },
            .vertical => .{
                .w = if (avail.w == 0) 0 else 1, // one column wide
                .h = @max(avail.h, 2),
            },
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ProgressBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        switch (self.orientation) {
            .horizontal => {
                if (self.indeterminate) {
                    renderMarqueeH(self, s, r, accent, border);
                } else {
                    renderDeterminateH(self, s, r, accent, border);
                }
            },
            .vertical => {
                if (self.indeterminate) {
                    renderMarqueeV(self, s, r, accent, border);
                } else {
                    renderDeterminateV(self, s, r, accent, border);
                }
            },
        }
    }

    /// Horizontal determinate: fill left-to-right by value, remainder is track.
    fn renderDeterminateH(self: *const ProgressBar, s: *Surface, r: Rect, accent: Color, border: Color) void {
        const filled_cols: u16 = @intFromFloat(@round(@as(f32, @floatFromInt(r.w)) * self.currentValue()));
        const filled = @min(filled_cols, r.w);
        const track = r.w - filled;
        var x: u16 = r.x;
        var i: u16 = 0;
        while (i < filled) : (i += 1) {
            _ = render.drawText(s, x, r.y, x +| 1, "\xe2\x96\x88", accent); // "█"
            x +|= 1;
        }
        i = 0;
        while (i < track) : (i += 1) {
            _ = render.drawText(s, x, r.y, x +| 1, "\xe2\x96\x91", border); // "░"
            x +|= 1;
        }
    }

    /// Vertical determinate: fill bottom-up by value, top is track. One column wide.
    fn renderDeterminateV(self: *const ProgressBar, s: *Surface, r: Rect, accent: Color, border: Color) void {
        const filled_rows: u16 = @intFromFloat(@round(@as(f32, @floatFromInt(r.h)) * self.currentValue()));
        const filled = @min(filled_rows, r.h);
        const track = r.h - filled;
        // Top rows = track (unfilled), bottom rows = filled.
        var y: u16 = r.y;
        var i: u16 = 0;
        while (i < track) : (i += 1) {
            _ = render.drawText(s, r.x, y, r.x +| 1, "\xe2\x96\x91", border); // "░"
            y +|= 1;
        }
        i = 0;
        while (i < filled) : (i += 1) {
            _ = render.drawText(s, r.x, y, r.x +| 1, "\xe2\x96\x88", accent); // "█"
            y +|= 1;
        }
    }

    /// Horizontal indeterminate: a ~1/4-width band sweeps left-to-right, wrapping.
    fn renderMarqueeH(self: *const ProgressBar, s: *Surface, r: Rect, accent: Color, border: Color) void {
        const band: u16 = @max(1, r.w / 4);
        // marquee_pos is the leading edge (0 … r.w + band - 1). Band occupies [pos - band, pos).
        const pos = self.marquee_pos;
        var x: u16 = r.x;
        var i: u16 = 0;
        while (i < r.w) : (i += 1) {
            // Is position `i` inside the band? The band covers [pos, pos+band) modulo (r.w+band).
            // Simplest: a cell is filled if (i - pos) mod wrap < band.
            const wrap = r.w +| band;
            const rel: u16 = if (wrap == 0) 0 else (i +| wrap -| pos) % wrap;
            const in_band = rel < band;
            const glyph = if (in_band) "\xe2\x96\x88" else "\xe2\x96\x91";
            const col = if (in_band) accent else border;
            _ = render.drawText(s, x, r.y, x +| 1, glyph, col);
            x +|= 1;
        }
    }

    /// Vertical indeterminate: a ~1/4-height band sweeps bottom-up.
    fn renderMarqueeV(self: *const ProgressBar, s: *Surface, r: Rect, accent: Color, border: Color) void {
        const band: u16 = @max(1, r.h / 4);
        const pos = self.marquee_pos;
        var y: u16 = r.y;
        var i: u16 = 0;
        while (i < r.h) : (i += 1) {
            // Sweep from the bottom: invert i so 0 = bottom row.
            const row_from_bottom: u16 = r.h - 1 - i;
            const wrap = r.h +| band;
            const rel: u16 = if (wrap == 0) 0 else (row_from_bottom +| wrap -| pos) % wrap;
            const in_band = rel < band;
            const glyph = if (in_band) "\xe2\x96\x88" else "\xe2\x96\x91";
            const col = if (in_band) accent else border;
            _ = render.drawText(s, r.x, y, r.x +| 1, glyph, col);
            y +|= 1;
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

// ── vertical orientation tests ────────────────────────────────────────────────────────────────────

test "ProgressBar(vertical): measures one column wide, all available height" {
    var pb = ProgressBar.init("x");
    pb.orientation = .vertical;
    const d = pb.control.measure(.{ .w = 10, .h = 8 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.w); // one column wide
    try testing.expectEqual(@as(u16, 8), d.h); // all available height
}

test "ProgressBar(vertical): renders filled cells bottom-up at 50%" {
    var pb = ProgressBar.init("x");
    pb.orientation = .vertical;
    pb.setValue(0.5);
    // 4 rows high, value=0.5 → 2 filled rows at the bottom (rows 2,3), 2 track rows at top (rows 0,1)
    _ = pb.control.measure(.{ .w = 1, .h = 4 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 4 });
    var s = try Surface.init(testing.allocator, 1, 4);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(0, 0).glyph()); // row 0: track (top)
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(0, 1).glyph()); // row 1: track
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 2).glyph()); // row 2: filled (bottom half)
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 3).glyph()); // row 3: filled
}

test "ProgressBar(vertical): renders full bar at 1.0" {
    var pb = ProgressBar.init("x");
    pb.orientation = .vertical;
    pb.setValue(1.0);
    _ = pb.control.measure(.{ .w = 1, .h = 4 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 4 });
    var s = try Surface.init(testing.allocator, 1, 4);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 0).glyph()); // all rows filled
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 3).glyph());
}

test "ProgressBar(vertical): renders empty bar at 0.0" {
    var pb = ProgressBar.init("x");
    pb.orientation = .vertical;
    pb.setValue(0.0);
    _ = pb.control.measure(.{ .w = 1, .h = 4 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 4 });
    var s = try Surface.init(testing.allocator, 1, 4);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(0, 0).glyph()); // all rows track
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(0, 3).glyph());
}

// ── indeterminate / marquee tests ─────────────────────────────────────────────────────────────────

test "ProgressBar: indeterminate tick advances marquee_pos and invalidates" {
    var pb = ProgressBar.init("x");
    pb.indeterminate = true;
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    pb.control.needs_render = false;
    pb.tick();
    try testing.expect(pb.control.needs_render); // tick invalidated
    try testing.expectEqual(@as(u16, 1), pb.marquee_pos); // advanced by 1
}

test "ProgressBar: tick is no-op when not indeterminate" {
    var pb = ProgressBar.init("x");
    pb.indeterminate = false;
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    pb.control.needs_render = false;
    pb.tick();
    try testing.expect(!pb.control.needs_render); // no-op
    try testing.expectEqual(@as(u16, 0), pb.marquee_pos); // unchanged
}

test "ProgressBar: indeterminate marquee wraps around (horizontal)" {
    var pb = ProgressBar.init("x");
    pb.indeterminate = true;
    _ = pb.control.measure(.{ .w = 8, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    // band = max(1, 8/4) = 2; wrap = 8 + 2 = 10
    const wrap: u16 = 10;
    for (0..wrap) |_| pb.tick();
    try testing.expectEqual(@as(u16, 0), pb.marquee_pos); // back to start after full cycle
}

test "ProgressBar: indeterminate renders a band in accent, rest in border" {
    var pb = ProgressBar.init("x");
    pb.indeterminate = true;
    pb.marquee_pos = 0; // band starts at position 0 (band = max(1,10/4)=2, covers pos 0 and 1)
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    // band width = max(1, 10/4) = 2; pos = 0 → band covers cells [0, 1]
    const accent = core.default_theme.color(.accent); // yellow
    const border_col = core.default_theme.color(.border); // green
    try testing.expectEqual(accent, s.at(0, 0).fg); // cell 0: in band → accent
    try testing.expectEqual(accent, s.at(1, 0).fg); // cell 1: in band → accent
    try testing.expectEqual(border_col, s.at(2, 0).fg); // cell 2: track → border
    try testing.expectEqual(border_col, s.at(9, 0).fg); // cell 9: track → border
}

test "ProgressBar(vertical): indeterminate tick wraps (vertical)" {
    var pb = ProgressBar.init("x");
    pb.indeterminate = true;
    pb.orientation = .vertical;
    _ = pb.control.measure(.{ .w = 1, .h = 8 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 8 });
    // band = max(1, 8/4) = 2; wrap = 8 + 2 = 10
    for (0..10) |_| pb.tick();
    try testing.expectEqual(@as(u16, 0), pb.marquee_pos);
}
