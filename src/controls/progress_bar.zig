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
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .widget = widgetFn,
        .paint = paintFn,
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
                // Not focusable (display-only): on_keystroke stays null, observe_cap stays PUBLIC.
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
    pub fn bindValue(self: *ProgressBar, sig: *Signal(f32)) error{TooManySubscribers}!void {
        try bindOptional(f32, &self.value_sig, &self.control, sig, .visual);
    }

    /// Drop the signal binding (e.g. on View teardown). Falls back to `self.value`.
    pub fn unbind(self: *ProgressBar) void {
        unbindOptional(f32, &self.value_sig, &self.value, &self.control);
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
        // Native: add bevel + control_pad to the horizontal bar's height so the sunken frame
        // doesn't eat into the fill area. Vertical bar uses avail.h so the bevel is absorbed.
        return switch (self.orientation) {
            .horizontal => .{
                .w = @max(avail.w, 2),
                .h = ctx.nativeControlH(avail.h),
            },
            .vertical => .{
                .w = if (avail.w == 0) 0 else 1, // one column wide
                .h = @max(avail.h, 2),
            },
        };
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

    /// Pixel-paint vtable body (rendering Projection 2 — the native PROGRESS_CLASS). DEFINING feature: a
    /// SUNKEN trough with an accent fill proportional to the value — horizontal fills left-to-right,
    /// vertical bottom-up, indeterminate shows a ~1/4 accent band at `marquee_pos`. No-op when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ProgressBar = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // NOTE: ProgressBar does NOT use `painter.sunkenField` — it strokes the sunken frame LAST (over
        // the fill, step 3) and insets the trough by `bevel_width` alone (no control_pad), a different
        // sequence than the List/StatusBar/TableView field.
        const bw = @as(u32, m.bevel_width);
        const bevel = painter.bevelPairPx(theme, .raised);
        const light = bevel.light;
        const dark = bevel.dark; // calculated shadow
        const trough_rgba = painter.fill(theme, .bg);
        const accent_rgba = painter.fill(theme, .accent);

        // 1) The sunken trough over the whole rect (the recessed channel the fill rides in).
        painter.fillRect(r, trough_rgba);

        // 2) The accent fill. Inset by the bevel so the fill sits inside the trough wall.
        const pad = bw;
        const inner = PixelRect{
            .x = r.x +| pad,
            .y = r.y +| pad,
            .w = r.w -| (2 *| pad),
            .h = r.h -| (2 *| pad),
        };
        if (inner.w > 0 and inner.h > 0) {
            if (self.indeterminate) {
                // A moving band ~1/4 of the inner span at marquee_pos along the orientation axis.
                if (self.orientation == .horizontal) {
                    const span = inner.w;
                    const band = @max(1, span / 4);
                    const wrap = span +| band;
                    const pos: u32 = if (wrap == 0) 0 else @as(u32, self.marquee_pos) % wrap;
                    // Band leading edge at pos; clamp the band rect to the inner region.
                    const bx0 = inner.x +| (pos -| band);
                    const bx_start = @max(bx0, inner.x);
                    const bx_end = @min(inner.x +| pos, inner.x +| span);
                    if (bx_end > bx_start)
                        painter.fillRect(.{ .x = bx_start, .y = inner.y, .w = bx_end - bx_start, .h = inner.h }, accent_rgba);
                } else {
                    const span = inner.h;
                    const band = @max(1, span / 4);
                    const wrap = span +| band;
                    const pos: u32 = if (wrap == 0) 0 else @as(u32, self.marquee_pos) % wrap;
                    // Vertical sweeps bottom-up: the band's leading edge measured from the bottom.
                    const by_lead = inner.y +| inner.h -| @min(pos, inner.h);
                    const by_start = @max(by_lead, inner.y);
                    const by_end = @min(by_lead +| band, inner.y +| inner.h);
                    if (by_end > by_start)
                        painter.fillRect(.{ .x = inner.x, .y = by_start, .w = inner.w, .h = by_end - by_start }, accent_rgba);
                }
            } else {
                const v = std.math.clamp(self.currentValue(), 0.0, 1.0);
                if (self.orientation == .horizontal) {
                    const fw: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(inner.w)) * v));
                    if (fw > 0)
                        painter.fillRect(.{ .x = inner.x, .y = inner.y, .w = @min(fw, inner.w), .h = inner.h }, accent_rgba);
                } else {
                    const fh: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(inner.h)) * v));
                    const fhc = @min(fh, inner.h);
                    if (fhc > 0)
                        painter.fillRect(.{ .x = inner.x, .y = inner.y +| inner.h -| fhc, .w = inner.w, .h = fhc }, accent_rgba);
                }
            }
        }

        // 3) The sunken frame last so the trough walls read on top of the fill edges.
        painter.sunkenFrame(r, light, dark, bw);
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
    try pb.bindValue(&sig);
    pb.control.needs_render = false;
    sig.set(0.75);
    try testing.expect(pb.control.needs_render); // signal invalidated the control
    try testing.expectApproxEqAbs(@as(f32, 0.75), pb.currentValue(), 1e-6);
}

test "ProgressBar: the bind past MAX_SUBS is error.TooManySubscribers; the first MAX still notify" {
    const MAX = @import("../reactivity/subscriber_list.zig").MAX_SUBS;
    var sig = Signal(f32).init(0.0);
    var bars: [MAX + 1]ProgressBar = undefined;
    for (&bars) |*b| b.* = ProgressBar.init("x");
    for (bars[0..MAX]) |*b| try b.bindValue(&sig);
    try testing.expectError(error.TooManySubscribers, bars[MAX].bindValue(&sig));
    try testing.expect(bars[MAX].value_sig == null); // the refused bind left no half-bound state
    for (&bars) |*b| b.control.needs_render = false;
    sig.set(0.5);
    for (bars[0..MAX]) |b| try testing.expect(b.control.needs_render);
    try testing.expect(!bars[MAX].control.needs_render);
}

test "ProgressBar: unbind stops signal invalidation" {
    var sig = Signal(f32).init(0.0);
    var pb = ProgressBar.init("x");
    try pb.bindValue(&sig);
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

test "ProgressBar: not focusable (on_keystroke is null)" {
    const pb = ProgressBar.init("x");
    try testing.expect(!pb.control.takesKeys());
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

// ── S9: native pixel paint — ProgressBar (sunken trough + accent fill) ──────────────────────────────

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

test "ProgressBar native paint: a sunken trough with an accent fill at 50% (horizontal)" {
    var ps = try PixelSurface.init(testing.allocator, 100, 24);
    defer ps.deinit(testing.allocator);
    var pb = ProgressBar.init("x");
    pb.setValue(0.5);
    pb.control.native_paint = true;
    pb.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 100, .h = 24 });
    pb.control.paint(&painter, pb.control.rect, &native_test_theme);

    const accent = rgbaOf(.yellow, true);
    const cy: u32 = 12; // vertical center, inside the inner trough
    // The left ~half (inside the bevel inset) inks accent; the right half stays the trough bg.
    try testing.expectEqual(accent, ps.get(10, cy)); // left region → accent fill
    var right_has_accent = false;
    var x: u32 = 60; // well past the 50% mark
    while (x < 98) : (x += 1) {
        if (ps.get(x, cy) == accent) {
            right_has_accent = true;
            break;
        }
    }
    try testing.expect(!right_has_accent); // right region is NOT accent-filled (it's the trough)
    // Sunken frame: top-left band reads the calculated shadow (a darken of the lit edge) on a sunken control.
    const lit = rgbaOf(.cyan, false); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0));
}

test "ProgressBar native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 100, 24);
    defer ps.deinit(testing.allocator);
    var pb = ProgressBar.init("x");
    pb.setValue(0.5);
    pb.control.native_paint = true;
    pb.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 24 };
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
    try testing.expect(!pb.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 100, .h = 24 });
    pb.control.paint(&painter, pb.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ProgressBar native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var pb = ProgressBar.init("x"); // native_paint = false (default)
    pb.setValue(0.5);
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    try testing.expectEqualStrings("\xe2\x96\x88", s.at(0, 0).glyph()); // "█" — filled (unchanged)
    try testing.expectEqualStrings("\xe2\x96\x91", s.at(9, 0).glyph()); // "░" — track (unchanged)
}

// ── 01KW96 BUG #3: a horizontal native ProgressBar measures WIDE-SHORT, so its sunken frame has both a
//    left AND a right edge of equal height (the metal bug was a narrow/tall rect → left edge missing,
//    right edge ~2× tall — a wrong RECT, not a bevel bug; the PixelMetrics-aware measure fixes the rect).

const native_pm = core.PixelMetrics{};

test "ProgressBar native measure (horizontal): a WIDE-SHORT rect (w ≫ h), bevel-inclusive height" {
    var pb = ProgressBar.init("x");
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &native_pm);
    const d = pb.control.measure(.{ .w = 200, .h = 300 }, ctx);
    try testing.expectEqual(@as(u16, 200), d.w); // takes the available width (wide)
    try testing.expectEqual(@as(u16, 8 + 2 * (2 + 4)), d.h); // line_height + 2×(bevel+pad) = 20 (short)
    try testing.expect(d.w > d.h); // WIDE-SHORT — not the narrow/tall rect that collapsed the edges
}

test "ProgressBar native paint: a wide bar draws BOTH the left and the right sunken edge, equal height (BUG #3)" {
    var pb = ProgressBar.init("x");
    pb.setValue(0.5);
    pb.control.native_paint = true;
    // The wide-short rect a correct native measure produces.
    pb.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };

    var ps = try PixelSurface.init(testing.allocator, 220, 40); // taller than the bar to catch a leaking edge
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 220, .h = 40 });
    pb.control.paint(&painter, pb.control.rect, &native_test_theme);

    // sunkenFrame inks the top+left edge in the calculated shadow (a darken of the lit edge) and the bottom+right in bevel_light (cyan).
    const lit = rgbaOf(.cyan, false); // bevel_light (the LIT edge)
    const left_edge = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    const right_edge = lit;
    try testing.expectEqual(left_edge, ps.get(0, 10)); // LEFT edge present at mid-height (was "missing")
    try testing.expectEqual(right_edge, ps.get(199, 10)); // RIGHT edge present at mid-height
    // The right edge does NOT extend BELOW the bar (the "2× tall" symptom of a wrong/tall rect).
    try testing.expectEqual(@as(Rgba, 0), ps.get(199, 25)); // below the 20px bar → untouched background
    try testing.expectEqual(@as(Rgba, 0), ps.get(0, 25)); // left column likewise bounded to the bar height
}
