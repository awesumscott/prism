//! `Spinner` — a busy/activity indicator (the rotating progress glyph, not a numeric up-down).
//!
//! Cycles a small glyph sequence driven by caller-owned ticks: the caller calls `tick()` from its
//! frame loop to advance the animation; the spinner itself is purely stateful — no timers, no
//! threads. This mirrors the prism design principle of keeping controls free of scheduling side-effects.
//!
//! **Glyph tiers**:
//! - `unicode`/`cp437`: braille spinner `⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏` (10-frame)
//! - `ascii7`: `| / - \` (4-frame)
//!
//! **Optional label**: when `label` is non-empty it is rendered to the right of the glyph with a
//! separating space.
//!
//! **Semantic face**: `role = .region`. Not interactive (`on_keystroke` null). `widget = null`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

// Braille spinner frames (10-frame cycle, each is a 3-byte UTF-8 sequence in the U+28xx block).
const braille_frames: []const []const u8 = &.{
    "\xe2\xa0\x8b", // U+280B ⠋
    "\xe2\xa0\x99", // U+2819 ⠙
    "\xe2\xa0\xb9", // U+2839 ⠹
    "\xe2\xa0\xb8", // U+2838 ⠸
    "\xe2\xa0\xbc", // U+283C ⠼
    "\xe2\xa0\xb4", // U+2834 ⠴
    "\xe2\xa0\xa6", // U+2826 ⠦
    "\xe2\xa0\xa7", // U+2827 ⠧
    "\xe2\xa0\x87", // U+2807 ⠇
    "\xe2\xa0\x8f", // U+280F ⠏
};

// ASCII-7 fallback frames (4-frame cycle).
const ascii_frames: []const []const u8 = &.{ "|", "/", "-", "\\" };

pub const Spinner = struct {
    control: Control,
    /// Animation frame index. Advanced by `tick()`.
    frame: usize = 0,
    /// Optional label shown to the right of the glyph.
    label: []const u8 = "",
    /// Per-instance foreground; `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell only
        .owner_draw = true,
    };

    pub fn init() Spinner {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .region,
                // on_keystroke null: purely a display indicator
            },
        };
    }

    /// Advance the animation by one frame. Safe to call every frame from the render loop.
    pub fn tick(self: *Spinner) void {
        const n = frameCount();
        self.frame = (self.frame + 1) % n;
        self.control.invalidate(.visual);
    }

    fn frameCount() usize {
        return switch (glyphs.current()) {
            .ascii7 => ascii_frames.len,
            .cp437, .unicode => braille_frames.len,
        };
    }

    /// The pixel mark's slot among `slots` clock positions: the frame's fraction of the cycle (so the mark
    /// advances monotonically through the whole `frameCount()` cycle and wraps once, with no jump).
    fn clockPosition(frame: usize, slots: usize) usize {
        const n = frameCount();
        return (frame % n) * slots / n;
    }

    fn currentGlyph(frame: usize) []const u8 {
        return switch (glyphs.current()) {
            .ascii7 => ascii_frames[frame % ascii_frames.len],
            .cp437, .unicode => braille_frames[frame % braille_frames.len],
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *const Spinner = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        // Cell: 1 glyph column + " " + label. Pixel: the glyph cell (a square one line tall, or the glyph's
        // text width when wider) + control_pad + label, the exact span `paintFn` lays out.
        const gap: u16 = if (ctx.pixel) |m| m.control_pad else 1;
        const glyph_w: u16 = if (ctx.pixel != null) glyphCellW(ctx.indicatorW(currentGlyph(self.frame)), ctx.line_height) else 1;
        const label_w: u16 = if (self.label.len > 0) gap +| ctx.textWidth(self.label) else 0;
        const w: u16 = @min(glyph_w +| label_w, avail.w);
        return .{ .w = w, .h = ctx.line_height };
    }

    /// Width of the pixel glyph cell: a one-line-tall square, widened to the glyph when that is wider.
    fn glyphCellW(glyph_text_w: u16, line_height: u16) u16 {
        return @max(glyph_text_w, line_height);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Spinner = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const col: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const glyph_str = currentGlyph(self.frame);
        var x = render.drawText(s, r.x, r.y, end, glyph_str, col);
        if (self.label.len > 0 and x < end) {
            x = render.drawText(s, x, r.y, end, " ", col);
            _ = render.drawText(s, x, r.y, end, self.label, col);
        }
    }

    /// Pixel-paint vtable body (Projection 2) — the throbber's CURRENT static frame: an accent "lit segment"
    /// mark placed at one of 8 clock positions around the glyph cell's center (the frame index selects the
    /// angle), the native analogue of the braille/ASCII spinner glyph. The optional label inks fg to the
    /// right. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Spinner = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const lh = @as(u32, painter.ps.metrics.line_height);
        // The glyph cell is a square the height of one text line at the left of the rect.
        const cell: u32 = @min(lh, @min(r.w, r.h));
        const cx = r.x +| cell / 2;
        const cy = r.y +| cell / 2;
        // 8 clock positions (unit offsets ×, ÷ by the cell radius) — the frame index picks one.
        const radius: u32 = if (cell > 4) cell / 2 - 1 else 1;
        const offs = [8][2]i32{
            .{ 0, -1 }, .{ 1, -1 }, .{ 1, 0 },  .{ 1, 1 },
            .{ 0, 1 },  .{ -1, 1 }, .{ -1, 0 }, .{ -1, -1 },
        };
        const idx = clockPosition(self.frame, offs.len);
        const dx = offs[idx][0] * @as(i32, @intCast(radius));
        const dy = offs[idx][1] * @as(i32, @intCast(radius));
        // Mark size: a small square (~quarter cell), at least 2px.
        const mark: u32 = @max(cell / 4, 2);
        const mx: u32 = @intCast(@max(0, @as(i32, @intCast(cx)) + dx - @as(i32, @intCast(mark / 2))));
        const my: u32 = @intCast(@max(0, @as(i32, @intCast(cy)) + dy - @as(i32, @intCast(mark / 2))));
        const accent = painter.resolveColor(theme.color(.accent), false);
        painter.fillRect(.{ .x = mx, .y = my, .w = mark, .h = mark }, accent);

        // Optional label, to the right of the glyph cell, inked fg over bg.
        if (self.label.len > 0) {
            const col: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
            const fg_rgba = painter.resolveColor(col, false);
            const bg_rgba = painter.resolveColor(theme.color(.bg), true);
            const gcw = glyphCellW(painter.ps.metrics.textWidth(currentGlyph(self.frame)), painter.ps.metrics.line_height);
            const lx = r.x +| @as(u32, gcw) +| @as(u32, m.control_pad);
            painter.drawText(lx, r.y, self.label, fg_rgba, bg_rgba);
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Spinner: init — frame 0, role = .region, no widget, not focusable" {
    const sp = Spinner.init();
    try testing.expectEqual(@as(usize, 0), sp.frame);
    try testing.expectEqual(core.Role.region, sp.control.role);
    try testing.expect(sp.control.vtable.widget == null);
    try testing.expect(!sp.control.takesKeys());
}

test "Spinner: tick cycles through ascii7 frames (4-frame wrap)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    try testing.expectEqual(@as(usize, 0), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 1), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 2), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 3), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 0), sp.frame); // wraps at 4
}

test "Spinner: tick cycles through braille frames (10-frame wrap)" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    for (0..10) |_| sp.tick();
    try testing.expectEqual(@as(usize, 0), sp.frame); // full cycle back to 0
}

test "Spinner: renders ascii7 glyph '|' at frame 0" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    _ = sp.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("|", s.at(0, 0).glyph()); // frame 0 = '|'
}

test "Spinner: renders ascii7 glyph '/' at frame 1" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    sp.tick(); // frame → 1
    _ = sp.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("/", s.at(0, 0).glyph()); // frame 1 = '/'
}

test "Spinner: label rendered after glyph with separator space" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    sp.label = "Loading";
    _ = sp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("|", s.at(0, 0).glyph()); // glyph
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph()); // separator
    try testing.expectEqualStrings("L", s.at(2, 0).glyph()); // label starts
    try testing.expectEqualStrings("o", s.at(3, 0).glyph());
}

test "Spinner: measures width = 1 (no label), 1 + 1 + label_len (with label)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    const d1 = sp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d1.w);
    sp.label = "Hi";
    const d2 = sp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d2.w); // 1 (glyph) + 1 (space) + 2 (Hi)
}

test "Spinner: w=0/h=0 guard — render and measure do not panic" {
    var sp = Spinner.init();
    const d = sp.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    var s = try Surface.init(testing.allocator, 1, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s); // must not panic
}

test "Spinner: no children" {
    const sp = Spinner.init();
    try testing.expectEqual(@as(usize, 0), sp.control.vtable.children(&sp.control).len);
}

// ── native pixel paint — the throbber's current frame as an accent mark (rendering Projection 2) ────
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
    .border = .green,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "Spinner native paint: the current frame draws an accent throbber mark (the defining feature)" {
    var ps = try PixelSurface.init(testing.allocator, 32, 16);
    defer ps.deinit(testing.allocator);
    var sp = Spinner.init();
    sp.control.native_paint = true;
    sp.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 16 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 32, .h = 16 });
    sp.control.paint(&painter, sp.control.rect, &native_test_theme);
    // The accent mark (yellow) is inked somewhere inside the glyph cell.
    const accent = rgbaOf(.yellow, false);
    var found = false;
    var y: u32 = 0;
    while (y < 16 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 16) : (x += 1) {
            if (ps.get(x, y) == accent) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "Spinner native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var ps = try PixelSurface.init(testing.allocator, 32, 16);
    defer ps.deinit(testing.allocator);
    var sp = Spinner.init();
    sp.control.native_paint = true;
    sp.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 16 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!sp.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 32, .h = 16 });
    sp.control.paint(&painter, sp.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Spinner native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init(); // native_paint = false (default)
    _ = sp.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("|", s.at(0, 0).glyph()); // frame-0 glyph unchanged
}

test "Spinner native: the measured width covers the glyph cell, pad and label, so every painted pixel lies inside the rect (01M970B8R)" {
    var sp = Spinner.init();
    sp.label = "Hi";
    sp.control.native_paint = true;
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = sp.control.measure(.{ .w = 200, .h = 200 }, ctx);
    try testing.expect(d.w >= ctx.indicatorW(Spinner.currentGlyph(0)) + pm.control_pad + ctx.textWidth("Hi"));
    sp.control.arrange(.{ .x = 3, .y = 2, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, 100, 30);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 100, .h = 30 });
    sp.control.paint(&painter, sp.control.rect, &native_test_theme);
    var painted: usize = 0;
    var y: u16 = 0;
    while (y < 30) : (y += 1) {
        var x: u16 = 0;
        while (x < 100) : (x += 1) {
            if (ps.get(x, y) == 0) continue;
            painted += 1;
            try testing.expect(x >= 3 and x < 3 + d.w and y >= 2 and y < 2 + d.h);
        }
    }
    try testing.expect(painted > 0);
}

test "Spinner: pixel clock position is monotonic over the whole cycle (01M970B92)" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;
    var prev: usize = 0;
    var f: usize = 0;
    while (f < Spinner.frameCount()) : (f += 1) {
        const p = Spinner.clockPosition(f, 8);
        try testing.expect(p >= prev);
        try testing.expect(p < 8);
        prev = p;
    }
    try testing.expectEqual(@as(usize, 7), Spinner.clockPosition(9, 8));
    try testing.expectEqual(@as(usize, 0), Spinner.clockPosition(10, 8)); // wraps once, at the cycle boundary
}
