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
//! **Reactivity**: the value is a fixed `[0, 1]` `RangeValue`: a bound `Signal(f32)` (`bindValue`) or
//! the local value (`setValue`). Every read clamps to [0, 1] (NaN reads as 0), so a signal written
//! out of range from outside never reaches the fill math. Both paths fire `.visual` invalidation.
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
const RangeValue = @import("range_value.zig").RangeValue;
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
    /// The value in [0, 1] (the range is fixed): the local value or a bound signal.
    range: RangeValue,
    /// Orientation: `.horizontal` (default, left-to-right fill) or `.vertical` (bottom-up fill).
    orientation: Orientation = .horizontal,
    /// Indeterminate / marquee mode. When `true`, ignores the value and draws a ~1/4-width moving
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
            .range = RangeValue.init(0, 1, 0.01, 0) catch unreachable, // a constant, valid range
        };
    }

    /// Current effective value in [0, 1]: read through the bound signal if one is set.
    pub fn currentValue(self: *const ProgressBar) f32 {
        return self.range.get();
    }

    /// Set the value directly. Clamps to [0, 1] (NaN becomes 0), writes the bound signal, and
    /// invalidates visually on a change.
    pub fn setValue(self: *ProgressBar, v: f32) void {
        if (self.range.set(v) != null) self.control.invalidate(.visual);
    }

    /// Bind to a `Signal(f32)`. Reads through the signal from now on; a `sig.set(v)` triggers a repaint.
    pub fn bindValue(self: *ProgressBar, sig: *Signal(f32)) error{TooManySubscribers}!void {
        try self.range.bind(&self.control, sig);
    }

    /// Drop the signal binding (e.g. on View teardown). Falls back to the signal's last value (clamped).
    pub fn unbind(self: *ProgressBar) void {
        self.range.unbind(&self.control);
    }

    /// The marquee band's length on a track `span` long: about a quarter of it, at least one.
    fn bandLen(span: u32) u32 {
        return @max(1, span / 4);
    }

    /// Where the marquee band lies on a track `span` long with its leading edge at `pos`: the band
    /// TRAILS the leading edge, covering `[pos - band, pos)` clipped to the track, and the position
    /// wraps at `span + band` so the band fully enters and leaves. Cell render, pixel paint and `tick`
    /// all take their geometry from here.
    const Span = struct { start: u32, end: u32 };
    fn bandSpan(pos: u32, span: u32) Span {
        if (span == 0) return .{ .start = 0, .end = 0 };
        const band = bandLen(span);
        const p = pos % (span + band);
        return .{ .start = p -| band, .end = @min(p, span) };
    }

    /// The part of a track `len` long that is inked accent, measured from the bar's origin (left, or
    /// the bottom when vertical): the marquee band, or the determinate fill `[0, round(len * value))`.
    fn inkSpan(self: *const ProgressBar, len: u32) Span {
        if (self.indeterminate) return bandSpan(self.marquee_pos, len);
        const filled: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(len)) * self.currentValue()));
        return .{ .start = 0, .end = @min(filled, len) };
    }

    /// Advance the indeterminate marquee band by one cell and invalidate visually. Safe to call
    /// every frame from the render loop; has no effect (no invalidation) when `indeterminate = false`.
    /// The wrap length is `rect.w + band_width` (horizontal) or `rect.h + band_height` (vertical),
    /// so the band smoothly enters and exits. The rect must be arranged before calling `tick` for the
    /// wrap to be correct; in practice, measure + arrange happen before the first frame.
    pub fn tick(self: *ProgressBar) void {
        if (!self.indeterminate) return;
        const track: u32 = switch (self.orientation) {
            .horizontal => self.control.rect.w,
            .vertical => self.control.rect.h,
        };
        const wrap = track + bandLen(track);
        self.marquee_pos = if (track == 0) 0 else @intCast((@as(u32, self.marquee_pos) + 1) % wrap);
        self.control.invalidate(.visual);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ProgressBar = @fieldParentPtr("control", c);
        // Horizontal: take all available width, one line high. Min width = 2.
        // Vertical: take all available height, `scrollbarThick` wide. Min height = 2.
        // Native: add bevel + control_pad to the horizontal bar's height so the sunken frame
        // doesn't eat into the fill area. Vertical bar uses avail.h so the bevel is absorbed.
        return switch (self.orientation) {
            .horizontal => .{
                .w = @max(avail.w, 2),
                .h = ctx.nativeControlH(avail.h),
            },
            .vertical => .{
                // One column in cells; a scrollbar-thick track under pixel (the bevel insets both sides, so 1 px has no fill).
                .w = if (avail.w == 0) 0 else ctx.scrollbarThick(),
                .h = @max(avail.h, 2),
            },
        };
    }

    /// One cell per step along the axis (a row's `w` cells, or a column's `h`), accent where
    /// `inkSpan` covers it and a track glyph elsewhere. Vertical bars fill bottom-up, so a row's
    /// distance from the origin is counted from the bottom.
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ProgressBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);
        const vertical = self.orientation == .vertical;
        const len: u32 = if (vertical) r.h else r.w;
        const ink = self.inkSpan(len);
        var i: u32 = 0;
        while (i < len) : (i += 1) {
            const k: u32 = if (vertical) len - 1 - i else i; // distance from the origin
            const on = k >= ink.start and k < ink.end;
            const glyph: []const u8 = if (on) "\xe2\x96\x88" else "\xe2\x96\x91"; // "█" / "░"
            const col = if (on) accent else border;
            const x: u16 = if (vertical) r.x else r.x +| @as(u16, @intCast(i));
            const y: u16 = if (vertical) r.y +| @as(u16, @intCast(i)) else r.y;
            _ = render.drawText(s, x, y, x +| 1, glyph, col);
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
            // The same span the cell render inks: the marquee band or the fill, along the axis from its
            // origin (left, or the bottom when vertical).
            const vertical = self.orientation == .vertical;
            const ink = self.inkSpan(if (vertical) inner.h else inner.w);
            if (ink.end > ink.start) {
                const n = ink.end - ink.start;
                if (vertical) {
                    painter.fillRect(.{ .x = inner.x, .y = inner.y +| inner.h -| ink.end, .w = inner.w, .h = n }, accent_rgba);
                } else {
                    painter.fillRect(.{ .x = inner.x +| ink.start, .y = inner.y, .w = n, .h = inner.h }, accent_rgba);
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
    try testing.expect(bars[MAX].range.b.sig == null); // the refused bind left no half-bound state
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
    pb.marquee_pos = 2; // leading edge at 2: the band (max(1,10/4) = 2 wide) trails it, covering cells 0 and 1
    _ = pb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    // band width = max(1, 10/4) = 2; leading edge 2 → band covers cells [0, 1]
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

test "ProgressBar: a bound signal at NaN / -0.2 / 1e20 reads clamped; cell and native paint put the fill at the clamped end" {
    const cases = [_]struct { v: f32, want: f32 }{
        .{ .v = std.math.nan(f32), .want = 0 },
        .{ .v = -0.2, .want = 0 },
        .{ .v = 1e20, .want = 1 },
        .{ .v = std.math.inf(f32), .want = 1 },
    };
    for ([_]Orientation{ .horizontal, .vertical }) |o| {
        for (cases) |cs| {
            var sig = Signal(f32).init(cs.v);
            var pb = ProgressBar.init("x");
            pb.orientation = o;
            try pb.bindValue(&sig);
            try testing.expectEqual(cs.want, pb.currentValue());
            try testing.expectEqual(cs.want, pb.control.vtable.widget.?(&pb.control).value);
            pb.control.rect = .{ .x = 0, .y = 0, .w = if (o == .horizontal) 8 else 1, .h = if (o == .horizontal) 1 else 8 };
            var s = try Surface.init(testing.allocator, 8, 8);
            defer s.deinit(testing.allocator);
            pb.control.render(&s);
            const first = if (o == .horizontal) s.at(0, 0).glyph() else s.at(0, 7).glyph(); // the bar's origin cell
            try testing.expectEqualStrings(if (cs.want == 1) "\xe2\x96\x88" else "\xe2\x96\x91", first);
            var ps = try PixelSurface.init(testing.allocator, 60, 60);
            defer ps.deinit(testing.allocator);
            pb.control.native_paint = true;
            pb.control.rect = .{ .x = 0, .y = 0, .w = if (o == .horizontal) 60 else 16, .h = if (o == .horizontal) 16 else 60 };
            var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 60, .h = 60 });
            pb.control.paint(&painter, pb.control.rect, &native_test_theme);
        }
    }
}

test "ProgressBar: the cell band and the pixel band cover the same span at one marquee position" {
    // A 20-long track: band 5; leading edge 5 → the band trails it, covering [0, 5).
    var pb = ProgressBar.init("x");
    pb.indeterminate = true;
    pb.marquee_pos = 5;
    pb.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 1 };
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    pb.control.render(&s);
    var cell_on: [20]bool = undefined;
    for (&cell_on, 0..) |*b, i| b.* = std.mem.eql(u8, s.at(@intCast(i), 0).glyph(), "\xe2\x96\x88");
    // The pixel look over a 20-pixel-wide inner span (rect 20 + 2*bevel 2 = 24): the same cells.
    var ps = try PixelSurface.init(testing.allocator, 24, 12);
    defer ps.deinit(testing.allocator);
    pb.control.native_paint = true;
    pb.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 12 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 24, .h = 12 });
    pb.control.paint(&painter, pb.control.rect, &native_test_theme);
    const accent = rgbaOf(.yellow, true);
    const bw: u32 = native_test_theme.pixel.?.bevel_width;
    for (cell_on, 0..) |on, i| {
        const px = ps.get(@intCast(bw + i), 6);
        try testing.expectEqual(on, px == accent);
    }
    try testing.expect(cell_on[0] and cell_on[4] and !cell_on[5]);
}

test "ProgressBar: bandSpan trails its leading edge and wraps at span + band" {
    const b = ProgressBar.bandSpan;
    try testing.expectEqual(ProgressBar.Span{ .start = 0, .end = 0 }, b(0, 20));
    try testing.expectEqual(ProgressBar.Span{ .start = 0, .end = 5 }, b(5, 20));
    try testing.expectEqual(ProgressBar.Span{ .start = 5, .end = 10 }, b(10, 20));
    try testing.expectEqual(ProgressBar.Span{ .start = 19, .end = 20 }, b(24, 20)); // the last wrap step: one cell left
    try testing.expectEqual(ProgressBar.Span{ .start = 0, .end = 0 }, b(25, 20)); // wrapped
    try testing.expectEqual(ProgressBar.Span{ .start = 0, .end = 0 }, b(7, 0));
}

test "ProgressBar native (vertical): measures scrollbar-thick wide and its accent fill is non-empty (01M970B8R)" {
    var pb = ProgressBar.init("x");
    pb.orientation = .vertical;
    pb.setValue(1.0);
    pb.control.native_paint = true;
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &native_pm);
    const d = pb.control.measure(.{ .w = 50, .h = 40 }, ctx);
    try testing.expectEqual(ctx.scrollbarThick(), d.w);
    pb.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, 50, 40);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 50, .h = 40 });
    pb.control.paint(&painter, pb.control.rect, &native_test_theme);
    const accent = rgbaOf(native_test_theme.accent, true);
    var fill: usize = 0;
    for (ps.pixels) |p| {
        if (p == accent) fill += 1;
    }
    try testing.expect(fill > 0);
}
