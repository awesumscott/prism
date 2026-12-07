//! `ScrollBar` — a standalone scrollbar gutter with a proportional thumb (WPF ScrollBar /
//! GtkScrollbar / NSScroller).
//!
//! **Value model**: `value` is in [0, 1] (the scroll position in normalised space). `thumb_ratio`
//! is the proportion of content visible in the viewport — also [0, 1] — which determines the thumb
//! length as a fraction of the track. A `thumb_ratio` of 1.0 means the viewport shows all content
//! (the thumb fills the whole track). Typical wiring: `value = scroll_offset / max_offset`,
//! `thumb_ratio = viewport_size / content_size`.
//!
//! **Reactivity**: bind a `Signal(f32)` via `bindValue`; the signal drives the thumb position and
//! a signal `set` invalidates the control visually. `setValue` is the direct-write path and fires
//! `on_change`; an external `sig.set` does NOT fire it. Everything reads the position through
//! `clampedValue()` ([0, 1], NaN reads as 0 — the `0/0` of a `offset / max_offset` wiring with nothing
//! to scroll), and renders, paints and hit-tests through `trackGeomFor`/`thumbStart` alone.
//!
//! **Keys** (vertical): Up / PageUp → toward 0; Down / PageDown
//! → toward 1. PageUp/PageDown step by `thumb_ratio` (one viewport). Home → 0;
//! End → 1. (Horizontal: Left/Right instead of Up/Down.) Tab/Escape not consumed.
//!
//! **Render** (cell mode, vertical):
//!   `▲` top arrow, track cells (`█` thumb in accent / ` ` in border), `▼` bottom arrow.
//! Horizontal: `◀`/`▶` arrows, `█` thumb, `─` track. Falls back to `^`/`v` / `<`/`>` / `#` / `-`
//! on ascii7 tier. Arrows are colored `fg`, track with `border`, thumb with `accent`.
//!
//! **role = .field** (value is agent-readable). `NativeWidget.kind = .scrollbar`, `value = self.value`
//! (position-in-[0,1]), `thumb_ratio` (the page/content fraction → native `nPage`), `horizontal`
//! (axis → `SBS_HORZ`/`SBS_VERT`). Win32 maps it to the built-in `"SCROLLBAR"` window class.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const pointer = @import("../input/pointer.zig");
const bindOptional = @import("../reactivity/reactivity.zig").bindOptional;
const unbindOptional = @import("../reactivity/reactivity.zig").unbindOptional;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// The axis the scrollbar tracks.
pub const Orientation = enum { vertical, horizontal };

pub const ScrollBar = struct {
    control: Control,
    /// Axis: vertical or horizontal. Affects render and which keys fire.
    orientation: Orientation = .vertical,
    /// Scroll position in [0, 1]. 0 = top/left of content, 1 = bottom/right.
    value: f32 = 0.0,
    /// Optional bound signal. When set, `clampedValue()` reads through it.
    value_sig: ?*Signal(f32) = null,
    /// Viewport/content ratio in [0, 1]. Controls thumb length. 1.0 = thumb fills the whole track.
    thumb_ratio: f32 = 0.25,
    /// Keyboard step per keypress (as a fraction of the [0,1] range).
    step: f32 = 0.05,
    /// Optional callback fired on value change. Receives `(*Control, new_value, ctx)`.
    on_change: ?*const fn (*Control, value: f32, ctx: ?*anyopaque) void = null,
    /// A thumb drag is in progress, and how far past the thumb's start the pointer took hold of it.
    dragging: bool = false,
    drag_grab: u32 = 0,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .widget = widgetFn,
        .paint = paintFn,
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const ScrollBar = @fieldParentPtr("control", c);
        return .{
            .kind = .scrollbar,
            .value = self.clampedValue(),
            .thumb_ratio = self.thumb_ratio,
            .horizontal = (self.orientation == .horizontal),
        };
    }

    /// Initialise a scrollbar on the given axis.
    pub fn init(orientation: Orientation) ScrollBar {
        return .{
            .control = .{ .vtable = &vtable, .role = .field, .on_keystroke = onKeystroke, .on_pointer_event = onPointer },
            .orientation = orientation,
        };
    }

    /// Initialise with a semantic name (for the semantic projection to identify it).
    pub fn initNamed(name: []const u8, orientation: Orientation) ScrollBar {
        return .{
            .control = .{ .vtable = &vtable, .role = .field, .name = name, .on_keystroke = onKeystroke, .on_pointer_event = onPointer },
            .orientation = orientation,
        };
    }

    /// The scroll position, the one way anything reads it: through the bound signal when one is set,
    /// clamped to [0, 1] (NaN reads as 0 — the 0/0 of a `value = offset / max_offset` wiring when there
    /// is nothing to scroll). Painting, hit-testing, keys and the semantic face all use this.
    pub fn clampedValue(self: *const ScrollBar) f32 {
        const raw = if (self.value_sig) |s| s.get() else self.value;
        return if (std.math.isNan(raw)) 0 else std.math.clamp(raw, 0.0, 1.0);
    }

    /// Clamped thumb ratio in [0, 1].
    fn thumbRatio(self: *const ScrollBar) f32 {
        return std.math.clamp(self.thumb_ratio, 0.0, 1.0);
    }

    /// Set the scroll position directly (no signal). Clamps to [0, 1]. Fires `on_change` on change.
    pub fn setValue(self: *ScrollBar, v: f32) void {
        const clamped = if (std.math.isNan(v)) 0 else std.math.clamp(v, 0.0, 1.0); // NaN reads as the low end, like clampedValue
        const old = self.clampedValue();
        self.value = clamped;
        if (self.value_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Adjust by a fraction of the [0,1] range (clamped at bounds).
    pub fn adjust(self: *ScrollBar, fraction: f32) void {
        self.setValue(self.clampedValue() + fraction);
    }

    /// Bind a `Signal(f32)`. Reads through the signal; external `sig.set(v)` drives the bar.
    pub fn bindValue(self: *ScrollBar, sig: *Signal(f32)) error{TooManySubscribers}!void {
        try bindOptional(f32, &self.value_sig, &self.control, sig, .visual);
    }

    /// Drop the signal binding. Falls back to `self.value`.
    pub fn unbind(self: *ScrollBar) void {
        unbindOptional(f32, &self.value_sig, &self.value, &self.control);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *ScrollBar = @fieldParentPtr("control", c);
        const is_vert = self.orientation == .vertical;
        const step = self.step;
        const page = self.thumbRatio();
        const ch = switch (ks) {
            .text => return false,
            .chord => |ch| ch,
        };
        switch (ch.key) {
            .arrow_up => {
                if (is_vert) {
                    self.adjust(-step);
                    return true;
                }
            },
            .arrow_down => {
                if (is_vert) {
                    self.adjust(step);
                    return true;
                }
            },
            .arrow_left => {
                if (!is_vert) {
                    self.adjust(-step);
                    return true;
                }
            },
            .arrow_right => {
                if (!is_vert) {
                    self.adjust(step);
                    return true;
                }
            },
            .home => {
                self.setValue(0.0);
                return true;
            },
            .end => {
                self.setValue(1.0);
                return true;
            },
            .page_up => {
                self.adjust(-page);
                return true;
            },
            .page_down => {
                self.adjust(page);
                return true;
            },
            .tab, .escape => return false, // pass through
            else => {},
        }
        return false;
    }

    /// The bar's proportions along its axis, in the unit it was arranged in: an arrow zone `arrow` long at
    /// each end (one cell, or the pixel look's `scrollbar_thick`, halved on a short bar), the track
    /// between them, the thumb on it and the room it travels. The one split `renderFn`, `paintFn` and
    /// the pointer handler all use.
    const Track = struct { along: u32, arrow: u32, track: u32, thumb: u32, travel: u32 };

    /// The geometry for a bar whose arrow zones are `arrow` long: every length is clamped to the bar,
    /// so the thumb never leaves the track whatever the ratio.
    fn trackGeomFor(self: *const ScrollBar, arrow: u32) Track {
        const r = self.control.rect;
        const along: u32 = if (self.orientation == .vertical) r.h else r.w;
        const a = @min(arrow, along / 2);
        const track: u32 = along -| 2 *| a;
        var thumb: u32 = 0;
        if (track > 0) {
            thumb = @intFromFloat(@max(1.0, @round(self.thumbRatio() * @as(f32, @floatFromInt(track)))));
            thumb = @min(thumb, track);
        }
        return .{ .along = along, .arrow = a, .track = track, .thumb = thumb, .travel = track - thumb };
    }

    /// The geometry in the look the bar was last laid out in (cell: one-cell arrows; pixel: `scrollbar_thick`).
    fn trackGeom(self: *const ScrollBar) Track {
        if (self.control.last_ctx) |lc| if (lc.pixel) |m| return self.trackGeomFor(m.scrollbar_thick);
        return self.trackGeomFor(1);
    }

    /// Where the thumb starts within the track, for the clamped value.
    fn thumbStart(self: *const ScrollBar, g: Track) u32 {
        return @intFromFloat(@round(self.clampedValue() * @as(f32, @floatFromInt(g.travel))));
    }

    /// Put the thumb's start at `start` within the track (clamped to its travel).
    fn setThumbStart(self: *ScrollBar, g: Track, start: i64) void {
        if (g.travel == 0) return self.setValue(0);
        const t: f32 = @floatFromInt(std.math.clamp(start, 0, @as(i64, g.travel)));
        self.setValue(t / @as(f32, @floatFromInt(g.travel)));
    }

    /// The pointer on the bar: an end arrow steps by `step`, a press on the thumb grabs it where it was
    /// pressed, one on the track takes hold of the thumb by its middle and moves it there; moves then
    /// drag it, wherever the pointer goes. Moving the value is what `set_value` does, so a bar that
    /// offers that verb needs its cap held.
    fn onPointer(c: *Control, ev: pointer.PointerEvent, caps: core.CapSet) bool {
        const self: *ScrollBar = @fieldParentPtr("control", c);
        const pos: i32 = if (self.orientation == .vertical) ev.y else ev.x;
        switch (ev.phase) {
            .down => {
                if (ev.button != .primary or !c.verbHeld(.set_value, caps)) return false;
                const g = self.trackGeom();
                if (pos < 0 or pos >= g.along) return false;
                const p: u32 = @intCast(pos);
                if (g.track == 0) {
                    self.adjust(if (p < g.along / 2) -self.step else self.step);
                    return true;
                }
                if (p < g.arrow) {
                    self.adjust(-self.step);
                    return true;
                }
                if (p >= g.along - g.arrow) {
                    self.adjust(self.step);
                    return true;
                }
                const start = g.arrow + self.thumbStart(g);
                self.dragging = true;
                if (p >= start and p < start + g.thumb) {
                    self.drag_grab = p - start;
                } else {
                    self.drag_grab = g.thumb / 2;
                    self.setThumbStart(g, @as(i64, p) - g.arrow - self.drag_grab);
                }
                return true;
            },
            .move => {
                if (!self.dragging or !c.verbHeld(.set_value, caps)) return false;
                self.setThumbStart(self.trackGeom(), @as(i64, pos) - self.trackGeom().arrow - self.drag_grab);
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
        const self: *ScrollBar = @fieldParentPtr("control", c);
        // Across the axis one track thickness, along it everything offered; never more than offered on either.
        const thick = ctx.scrollbarThick();
        return switch (self.orientation) {
            .vertical => .{ .w = @min(thick, avail.w), .h = avail.h },
            .horizontal => .{ .w = avail.w, .h = @min(thick, avail.h) },
        };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ScrollBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const accent = s.theme.color(.accent);
        const track_col = s.theme.color(.border);
        const fg_col = s.theme.color(.fg);
        switch (self.orientation) {
            .vertical => renderVertical(self, s, r, accent, track_col, fg_col),
            .horizontal => renderHorizontal(self, s, r, accent, track_col, fg_col),
        }
    }

    fn renderVertical(self: *const ScrollBar, s: *Surface, r: Rect, accent: Color, track_col: Color, fg_col: Color) void {
        const uni = core.glyphs.current() == .unicode;
        const up_g: []const u8 = if (uni) "▲" else "^";
        const dn_g: []const u8 = if (uni) "▼" else "v";
        const thumb_g: []const u8 = if (uni) "█" else "#";

        _ = render.drawText(s, r.x, r.y, r.x + 1, up_g, fg_col);
        if (r.h >= 2)
            _ = render.drawText(s, r.x, r.y + r.h - 1, r.x + 1, dn_g, fg_col);

        const g = self.trackGeomFor(1); // cell look: one-cell arrows
        const start = self.thumbStart(g);
        var row: u32 = 0;
        while (row < g.track) : (row += 1) {
            const y: u16 = r.y + 1 + @as(u16, @intCast(row));
            const is_t = row >= start and row < start + g.thumb;
            _ = render.drawText(s, r.x, y, r.x + 1, if (is_t) thumb_g else " ", if (is_t) accent else track_col);
        }
    }

    fn renderHorizontal(self: *const ScrollBar, s: *Surface, r: Rect, accent: Color, track_col: Color, fg_col: Color) void {
        const uni = core.glyphs.current() == .unicode;
        const lt_g: []const u8 = if (uni) "◀" else "<";
        const rt_g: []const u8 = if (uni) "▶" else ">";
        const thumb_g: []const u8 = if (uni) "█" else "=";
        const track_g: []const u8 = "-";

        _ = render.drawText(s, r.x, r.y, r.x + 1, lt_g, fg_col);
        if (r.w >= 2)
            _ = render.drawText(s, r.x + r.w - 1, r.y, r.x + r.w, rt_g, fg_col);

        const g = self.trackGeomFor(1);
        const start = self.thumbStart(g);
        var col: u32 = 0;
        while (col < g.track) : (col += 1) {
            const x: u16 = r.x + 1 + @as(u16, @intCast(col));
            const is_t = col >= start and col < start + g.thumb;
            _ = render.drawText(s, x, r.y, x + 1, if (is_t) thumb_g else track_g, if (is_t) accent else track_col);
        }
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native USER32 SCROLLBAR). DEFINING feature: a
    /// RAISED proportional thumb riding a recessed track between two raised arrow buttons. The arrow-button
    /// span at each end is `scrollbar_thick` (a square button on the scroll axis). No-op fallback when not
    /// engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ScrollBar = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const track_rgba = painter.resolveColor(theme.color(.border), true);
        const bevel = painter.bevelPairPx(theme, .raised);
        const light = bevel.light;
        const dark = bevel.dark; // calculated shadow
        const bw = @as(u32, m.bevel_width);
        const thick = @as(u32, m.scrollbar_thick);

        // 1) Recessed track over the whole gutter (sunken), then the raised thumb + arrow buttons on top.
        painter.fillRect(r, track_rgba);
        painter.sunkenFrame(r, light, dark, bw);

        const is_vert = self.orientation == .vertical;
        const along: u32 = if (is_vert) r.h else r.w; // length along the scroll axis
        const btn: u32 = @min(thick, along / 2); // the arrow-button span at each end

        // 2) The two arrow buttons — RAISED squares at the ends (the bevelFrame convex affordance).
        if (is_vert) {
            const top_btn = PixelRect{ .x = r.x, .y = r.y, .w = r.w, .h = btn };
            const bot_btn = PixelRect{ .x = r.x, .y = r.y +| r.h -| btn, .w = r.w, .h = btn };
            painter.bevelFrame(top_btn, light, dark, bw);
            painter.bevelFrame(bot_btn, light, dark, bw);
        } else {
            const left_btn = PixelRect{ .x = r.x, .y = r.y, .w = btn, .h = r.h };
            const right_btn = PixelRect{ .x = r.x +| r.w -| btn, .y = r.y, .w = btn, .h = r.h };
            painter.bevelFrame(left_btn, light, dark, bw);
            painter.bevelFrame(right_btn, light, dark, bw);
        }

        // 3) The RAISED proportional thumb in the track between the arrow buttons.
        const g = self.trackGeomFor(btn);
        if (g.track > 0) {
            const off = self.thumbStart(g);
            const face = painter.resolveColor(theme.color(.bg), true);
            const thumb_rect = if (is_vert) PixelRect{
                .x = r.x,
                .y = r.y +| btn +| off,
                .w = r.w,
                .h = g.thumb,
            } else PixelRect{
                .x = r.x +| btn +| off,
                .y = r.y,
                .w = g.thumb,
                .h = r.h,
            };
            painter.fillRect(thumb_rect, face);
            painter.bevelFrame(thumb_rect, light, dark, bw);
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "ScrollBar: role is .field, focusable (takes keystrokes)" {
    const sb = ScrollBar.init(.vertical);
    try testing.expectEqual(core.Role.field, sb.control.role);
    try testing.expect(sb.control.takesKeys());
}

test "ScrollBar: maps to WidgetKind.scrollbar; NativeWidget carries value, thumb_ratio, horizontal" {
    var sb = ScrollBar.init(.vertical);
    sb.value = 0.5;
    sb.thumb_ratio = 0.25;
    const wgt = sb.control.vtable.widget.?(&sb.control);
    try testing.expectEqual(core.WidgetKind.scrollbar, wgt.kind);
    try testing.expectApproxEqAbs(@as(f32, 0.5), wgt.value, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.25), wgt.thumb_ratio, 1e-5);
    try testing.expect(!wgt.horizontal); // vertical → horizontal = false

    var sbh = ScrollBar.init(.horizontal);
    const wgth = sbh.control.vtable.widget.?(&sbh.control);
    try testing.expect(wgth.horizontal); // horizontal → horizontal = true
}

test "ScrollBar: setValue(NaN) goes to the low end, not 1.0" {
    var sb = ScrollBar.init(.vertical);
    sb.setValue(0.5);
    sb.setValue(std.math.nan(f32));
    try testing.expectEqual(@as(f32, 0.0), sb.clampedValue());
}

test "ScrollBar: setValue clamps to [0, 1]" {
    var sb = ScrollBar.init(.vertical);
    sb.setValue(2.0);
    try testing.expectApproxEqAbs(@as(f32, 1.0), sb.clampedValue(), 1e-5);
    sb.setValue(-0.5);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sb.clampedValue(), 1e-5);
}

test "ScrollBar: adjust moves value and clamps at bounds" {
    var sb = ScrollBar.init(.vertical);
    sb.adjust(0.3);
    try testing.expectApproxEqAbs(@as(f32, 0.3), sb.clampedValue(), 1e-5);
    sb.adjust(-1.0);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sb.clampedValue(), 1e-5);
    sb.adjust(5.0);
    try testing.expectApproxEqAbs(@as(f32, 1.0), sb.clampedValue(), 1e-5);
}

test "ScrollBar: thumb size proportional to thumb_ratio (vertical)" {
    // 10 rows: arrow + 8 track cells + arrow, ratio=0.25 → thumb 2
    var sb = ScrollBar.init(.vertical);
    sb.thumb_ratio = 0.25;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 1, .h = 10 };
    const g = sb.trackGeom();
    try testing.expectEqual(@as(u32, 8), g.track);
    try testing.expectEqual(@as(u32, 2), g.thumb);
}

test "ScrollBar: thumb position at value=0 is start; value=1 is end (vertical)" {
    // track=8, ratio=0.5 → thumb 4, travel 4
    var sb = ScrollBar.init(.vertical);
    sb.thumb_ratio = 0.5;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 1, .h = 10 };
    const g = sb.trackGeom();
    try testing.expectEqual(@as(u32, 4), g.travel);
    sb.value = 0;
    try testing.expectEqual(@as(u32, 0), sb.thumbStart(g));
    sb.value = 1;
    try testing.expectEqual(g.travel, sb.thumbStart(g));
    // thumb cannot extend past end of track
    try testing.expect(sb.thumbStart(g) + g.thumb <= g.track);
}

test "ScrollBar: a bound signal at NaN, -0.2 or 1e20 reads clamped and every look draws the thumb at the clamped end" {
    const inf = std.math.inf(f32);
    const cases = [_]struct { v: f32, want: f32 }{
        .{ .v = std.math.nan(f32), .want = 0 },
        .{ .v = -0.2, .want = 0 },
        .{ .v = 1e20, .want = 1 },
        .{ .v = inf, .want = 1 },
        .{ .v = -inf, .want = 0 },
    };
    for ([_]Orientation{ .vertical, .horizontal }) |o| {
        for (cases) |cs| {
            var sig = Signal(f32).init(cs.v);
            var sb = ScrollBar.init(o);
            sb.thumb_ratio = 0.25;
            try sb.bindValue(&sig);
            try testing.expectEqual(cs.want, sb.clampedValue());
            const dims: Rect = if (o == .vertical) .{ .x = 0, .y = 0, .w = 1, .h = 10 } else .{ .x = 0, .y = 0, .w = 10, .h = 1 };
            sb.control.rect = dims;
            var surf = try Surface.init(testing.allocator, 10, 10);
            defer surf.deinit(testing.allocator);
            sb.control.render(&surf); // no panic
            const g = sb.trackGeom();
            try testing.expectEqual(if (cs.want == 0) @as(u32, 0) else g.travel, sb.thumbStart(g));
            // the pixel paint reads the same geometry
            var ps = try pixel_surface.PixelSurface.init(testing.allocator, 40, 40);
            defer ps.deinit(testing.allocator);
            var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 40, .h = 40 });
            sb.control.native_paint = true;
            sb.control.rect = .{ .x = 0, .y = 0, .w = if (o == .vertical) 16 else 40, .h = if (o == .vertical) 40 else 16 };
            sb.control.paint(&painter, sb.control.rect, &pixel_test_theme);
        }
    }
}

test "ScrollBar: a track too short for arrows, or a degenerate rect, never panics" {
    var sb = ScrollBar.init(.vertical);
    sb.value = std.math.nan(f32);
    for ([_]u16{ 0, 1, 2, 3 }) |h| {
        sb.control.rect = .{ .x = 0, .y = 0, .w = 1, .h = h };
        var surf = try Surface.init(testing.allocator, 1, 4);
        defer surf.deinit(testing.allocator);
        sb.control.render(&surf);
        const g = sb.trackGeom();
        try testing.expect(g.arrow * 2 + g.track <= g.along);
    }
}

const pixel_test_theme = core.Theme{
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

test "ScrollBar: signal binding drives value and invalidates" {
    var sig = Signal(f32).init(0);
    var sb = ScrollBar.init(.vertical);
    try sb.bindValue(&sig);
    sb.control.needs_render = false;
    sig.set(0.7);
    try testing.expect(sb.control.needs_render);
    try testing.expectApproxEqAbs(@as(f32, 0.7), sb.clampedValue(), 1e-5);
}

test "ScrollBar: unbind stops signal invalidation" {
    var sig = Signal(f32).init(0);
    var sb = ScrollBar.init(.vertical);
    try sb.bindValue(&sig);
    sb.unbind();
    sb.control.needs_render = false;
    sig.set(0.5);
    try testing.expect(!sb.control.needs_render);
}

test "ScrollBar: on_change fires on value change only (not on clamp-to-same)" {
    var fired: u32 = 0;
    var last: f32 = -1;
    const Ctx = struct { count: *u32, last: *f32 };
    var ctx_data = Ctx{ .count = &fired, .last = &last };
    const handler = struct {
        fn f(_: *Control, v: f32, ctx: ?*anyopaque) void {
            const c: *Ctx = @ptrCast(@alignCast(ctx.?));
            c.last.* = v;
            c.count.* += 1;
        }
    }.f;
    var sb = ScrollBar.init(.vertical);
    sb.on_change = handler;
    sb.control.ctx = &ctx_data;
    sb.setValue(0.5);
    try testing.expectEqual(@as(u32, 1), fired);
    try testing.expectApproxEqAbs(@as(f32, 0.5), last, 1e-5);
    sb.setValue(0.5); // same value → no fire
    try testing.expectEqual(@as(u32, 1), fired);
}

test "ScrollBar: horizontal — Right/Left keys adjust" {
    var sb = ScrollBar.init(.horizontal);
    sb.step = 0.1;
    _ = sb.control.keystroke(Keystroke.key(.arrow_right)); // Right → forward
    try testing.expectApproxEqAbs(@as(f32, 0.1), sb.clampedValue(), 1e-5);
    _ = sb.control.keystroke(Keystroke.key(.arrow_left)); // Left → backward
    try testing.expectApproxEqAbs(@as(f32, 0.0), sb.clampedValue(), 1e-5);
}

test "ScrollBar: vertical — Down/Up keys adjust" {
    var sb = ScrollBar.init(.vertical);
    sb.step = 0.1;
    try testing.expect(sb.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectApproxEqAbs(@as(f32, 0.1), sb.clampedValue(), 1e-5);
    try testing.expect(sb.control.keystroke(Keystroke.key(.arrow_up)));
    try testing.expectApproxEqAbs(@as(f32, 0.0), sb.clampedValue(), 1e-5);
}

test "ScrollBar: Home/End jump to 0/1" {
    var sb = ScrollBar.init(.vertical);
    sb.setValue(0.5);
    _ = sb.control.keystroke(Keystroke.key(.home)); // Home
    try testing.expectApproxEqAbs(@as(f32, 0.0), sb.clampedValue(), 1e-5);
    _ = sb.control.keystroke(Keystroke.key(.end)); // End
    try testing.expectApproxEqAbs(@as(f32, 1.0), sb.clampedValue(), 1e-5);
}

test "ScrollBar: PageUp/PageDown adjust by thumb_ratio" {
    var sb = ScrollBar.init(.vertical);
    sb.thumb_ratio = 0.25;
    sb.setValue(0.5);
    try testing.expect(sb.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectApproxEqAbs(@as(f32, 0.75), sb.clampedValue(), 1e-5);
    try testing.expect(sb.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectApproxEqAbs(@as(f32, 0.5), sb.clampedValue(), 1e-5);
    // The old codes were '!' and '"': printable keys must not move the bar.
    try testing.expect(!sb.control.keystroke(Keystroke.char('"')));
    try testing.expect(!sb.control.keystroke(Keystroke.char('!')));
    try testing.expectApproxEqAbs(@as(f32, 0.5), sb.clampedValue(), 1e-5);
}

test "ScrollBar: Tab and Escape not consumed" {
    var sb = ScrollBar.init(.vertical);
    try testing.expect(!sb.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!sb.control.keystroke(Keystroke.key(.escape)));
}

test "ScrollBar: vertical render — correct measure and no crash" {
    var sb = ScrollBar.init(.vertical);
    const sz = sb.control.measure(.{ .w = 1, .h = 12 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), sz.w);
    try testing.expectEqual(@as(u16, 12), sz.h);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 12 });
    var s = try Surface.init(testing.allocator, 1, 12);
    defer s.deinit(testing.allocator);
    sb.control.render(&s);
}

test "ScrollBar: horizontal render — correct measure and no crash" {
    var sb = ScrollBar.init(.horizontal);
    const sz = sb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 20), sz.w);
    try testing.expectEqual(@as(u16, 1), sz.h);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    sb.control.render(&s);
}

test "ScrollBar: horizontal measureFn height == scrollbar_thick (native ctx; cell is one row)" {
    var sb = ScrollBar.init(.horizontal);
    // Cell: nativeControlH(1) = line_height = 1 (unchanged).
    const cell_sz = sb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), cell_sz.h);
    // Zero-height contract: avail_h=0 → h=0 regardless of projection.
    const cell_zero = sb.control.measure(.{ .w = 20, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), cell_zero.h);
    // Native: the track is `scrollbar_thick` (16) across, not a bevel-framed control's height (20).
    const pm = core.PixelMetrics{};
    const native_ctx = core.LayoutContext{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &pm };
    const nat_sz = sb.control.measure(.{ .w = 20, .h = 100 }, native_ctx);
    try testing.expectEqual(pm.scrollbar_thick, nat_sz.h);
    // Zero-height contract still holds in native ctx.
    const nat_zero = sb.control.measure(.{ .w = 20, .h = 0 }, native_ctx);
    try testing.expectEqual(@as(u16, 0), nat_zero.h);
    // Vertical: the full available height along the axis, `scrollbar_thick` wide (1 cell in the cell look).
    var sbv = ScrollBar.init(.vertical);
    const vert_sz = sbv.control.measure(.{ .w = 100, .h = 80 }, native_ctx);
    try testing.expectEqual(@as(u16, 80), vert_sz.h);
    try testing.expectEqual(pm.scrollbar_thick, vert_sz.w);
    sbv.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 1), sbv.control.measure(.{ .w = 100, .h = 80 }, core.layout.cell).w);
    // Nothing offered along the axis, nothing taken (a track never claims 3 of 0..2).
    sbv.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 0), sbv.control.measure(.{ .w = 100, .h = 0 }, native_ctx).h);
    sbv.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 2), sbv.control.measure(.{ .w = 100, .h = 2 }, native_ctx).h);
    sb.control.invalidate(.measure);
    try testing.expectEqual(@as(u16, 1), sb.control.measure(.{ .w = 1, .h = 100 }, native_ctx).w);
}

test "ScrollBar: thumb never exceeds track bounds (value=1, large ratio)" {
    // thumb_ratio=0.9, track 10 → thumb 9, travel 1; at value=1 start=1, end=10 ≤ track
    var sb = ScrollBar.init(.vertical);
    sb.thumb_ratio = 0.9;
    sb.value = 1;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 1, .h = 12 };
    const g = sb.trackGeom();
    try testing.expectEqual(@as(u32, 10), g.track);
    try testing.expectEqual(@as(u32, 9), g.thumb);
    try testing.expect(sb.thumbStart(g) + g.thumb <= g.track);
}

// ── S5: native pixel paint — ScrollBar (USER32 SCROLLBAR: arrows + track + raised thumb) ────────────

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

test "ScrollBar native paint: a raised thumb sits in the track between raised arrow buttons" {
    var ps = try PixelSurface.init(testing.allocator, 16, 120);
    defer ps.deinit(testing.allocator);
    var sb = ScrollBar.init(.vertical);
    sb.value = 0.0;
    sb.thumb_ratio = 0.3;
    sb.control.native_paint = true;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 16, .h = 120 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 120 });
    sb.control.paint(&painter, sb.control.rect, &native_test_theme);

    // The thumb has a RAISED bevel: its top-left edge inks bevel_light (cyan). The thumb starts just
    // below the top arrow button (btn = scrollbar_thick = 16) at value 0. Scan its top-left edge pixel.
    const lit = rgbaOf(.cyan, false);
    const btn: u32 = 16; // scrollbar_thick
    try testing.expectEqual(lit, ps.get(0, btn)); // thumb top edge (raised) just below the top arrow
    // The track color (border = blue) shows somewhere below the thumb (the recessed gutter).
    const track = rgbaOf(.blue, true);
    var found_track = false;
    var y: u32 = btn;
    while (y < 120 - btn) : (y += 1) {
        if (ps.get(8, y) == track) {
            found_track = true;
            break;
        }
    }
    try testing.expect(found_track);
}

test "ScrollBar native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 16, 120);
    defer ps.deinit(testing.allocator);
    var sb = ScrollBar.init(.vertical);
    sb.control.native_paint = true;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 16, .h = 120 };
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
    try testing.expect(!sb.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 120 });
    sb.control.paint(&painter, sb.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ScrollBar native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var sb = ScrollBar.init(.vertical); // native_paint = false (default)
    const sz = sb.control.measure(.{ .w = 1, .h = 12 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), sz.w);
    try testing.expectEqual(@as(u16, 12), sz.h);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 12 });
    var s = try Surface.init(testing.allocator, 1, 12);
    defer s.deinit(testing.allocator);
    sb.control.render(&s); // unchanged cell render path, no crash
}

// ── the pointer (pointer-model.md item 7) ───────────────────────────────────────────────────────

fn sbPtr(sb: *ScrollBar, phase: pointer.Phase, x: i32, y: i32, caps: core.CapSet) bool {
    return sb.control.on_pointer_event.?(&sb.control, .{ .phase = phase, .x = x, .y = y }, caps);
}

test "ScrollBar pointer: the arrows step, a press on the track takes the thumb by its middle, a drag follows past the ends" {
    var sb = ScrollBar.init(.vertical);
    sb.thumb_ratio = 0.25;
    _ = sb.control.measure(.{ .w = 1, .h = 12 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 12 }); // arrows at 0 and 11, track 10, thumb 3, travel 7
    try testing.expect(sbPtr(&sb, .down, 0, 11, .{}));
    try testing.expectApproxEqAbs(@as(f32, 0.05), sb.clampedValue(), 1e-5);
    _ = sbPtr(&sb, .up, 0, 11, .{});
    try testing.expect(sbPtr(&sb, .down, 0, 0, .{}));
    try testing.expectEqual(@as(f32, 0), sb.clampedValue());
    _ = sbPtr(&sb, .up, 0, 0, .{});
    // Press the track below the thumb (y = 9): grab its middle, start = 9 - 1 - 1 = 7 of travel 7.
    try testing.expect(sbPtr(&sb, .down, 0, 9, .{}));
    try testing.expectEqual(@as(f32, 1), sb.clampedValue());
    try testing.expect(sbPtr(&sb, .move, 3, 4, .{})); // start = 4 - 1 - 1 = 2 of 7
    try testing.expectApproxEqAbs(@as(f32, 2.0 / 7.0), sb.clampedValue(), 1e-5);
    try testing.expect(sbPtr(&sb, .move, 0, -30, .{}));
    try testing.expectEqual(@as(f32, 0), sb.clampedValue());
    _ = sbPtr(&sb, .up, 0, -30, .{});
    try testing.expect(!sbPtr(&sb, .move, 0, 8, .{}));
    // A press on the thumb grabs it where it was pressed: thumb at the top (y 1..3), press y = 3 (offset 2).
    try testing.expect(sbPtr(&sb, .down, 0, 3, .{}));
    try testing.expectEqual(@as(f32, 0), sb.clampedValue());
    _ = sbPtr(&sb, .move, 0, 6, .{}); // start = 6 - 1 - 2 = 3 of 7
    try testing.expectApproxEqAbs(@as(f32, 3.0 / 7.0), sb.clampedValue(), 1e-5);
    _ = sbPtr(&sb, .up, 0, 6, .{});
}

test "ScrollBar pointer: horizontal follows x; with its set_value cap unheld nothing moves" {
    const ADMIN: core.Cap = 3;
    var sb = ScrollBar.init(.horizontal);
    sb.thumb_ratio = 0.5;
    sb.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    _ = sb.control.measure(.{ .w = 12, .h = 1 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 1 }); // track 10, thumb 5, travel 5
    try testing.expect(!sbPtr(&sb, .down, 8, 0, .{}));
    try testing.expectEqual(@as(f32, 0), sb.clampedValue());
    const held = [_]core.Cap{ADMIN};
    const caps = core.CapSet{ .held = &held };
    try testing.expect(sbPtr(&sb, .down, 8, 0, caps)); // middle of a 5-wide thumb: start = 8 - 1 - 2 = 5
    try testing.expectEqual(@as(f32, 1), sb.clampedValue());
    _ = sbPtr(&sb, .move, 4, 0, caps); // start = 4 - 1 - 2 = 1 of 5
    try testing.expectApproxEqAbs(@as(f32, 0.2), sb.clampedValue(), 1e-5);
    _ = sbPtr(&sb, .move, 9, 0, .{}); // the cap lost mid-drag: no change
    try testing.expectApproxEqAbs(@as(f32, 0.2), sb.clampedValue(), 1e-5);
}

test "ScrollBar: takes Keystrokes; a text scalar in the old sentinel block moves nothing" {
    var sb = ScrollBar.init(.vertical);
    try testing.expect(sb.control.on_keystroke != null);
    try testing.expect(!sb.control.keystroke(Keystroke.char(0xF004)));
    try testing.expect(!sb.control.keystroke(Keystroke.char(0xF003)));
    try testing.expectApproxEqAbs(@as(f32, 0.0), sb.clampedValue(), 1e-5);
}
