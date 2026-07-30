//! `TextBlock` — a single line of text. Measures + renders by grapheme CLUSTER and display COLUMN (via
//! the `text` seam): width is `displayWidth(text)` clipped to the available width, and render lays each
//! cluster into its column (a wide glyph taking two), never splitting a multi-byte code point.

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

pub const TextBlock = struct {
    control: Control,
    text: []const u8,
    text_sig: ?*Signal([]const u8) = null, // bound source (explicit-deps); read through when set
    fg: Color = .default,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn, .paint = paintFn };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        return .{ .kind = .label, .text = self.currentText() }; // STATIC label; reflects the bound signal
    }

    pub fn init(str: []const u8) TextBlock {
        return .{ .control = .{ .vtable = &vtable }, .text = str };
    }
    /// Bind the text to a signal: register the dependency (text width affects layout ⇒ `.measure`)
    /// and read through it from then on. A `sig.set("...")` invalidates this control's measure.
    pub fn bindText(self: *TextBlock, sig: *Signal([]const u8)) void {
        self.text_sig = sig;
        sig.subscribe(&self.control, .measure);
    }
    /// Drop the binding (unsubscribe from the bound signal) — call on View teardown before the control's
    /// memory goes away, so the signal never invalidates a dangling control.
    pub fn unbind(self: *TextBlock) void {
        if (self.text_sig) |s| {
            s.unsubscribe(&self.control);
            self.text_sig = null;
        }
    }
    fn currentText(self: anytype) []const u8 {
        return if (self.text_sig) |s| s.get() else self.text;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TextBlock = @fieldParentPtr("control", c);
        const w: u16 = @min(ctx.textWidth(currentText(self)), avail.w);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // a leaf has nothing to place inside it
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const r = c.rect;
        // Body text inks in the theme's fg unless this block sets an explicit per-instance `fg`.
        const col: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        _ = render.drawText(s, r.x, r.y, r.x +| r.w, currentText(self), col);
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // a leaf
    }

    /// The backend-select decision (mirrors `Button.paintEngages`): native pixel paint engages only when
    /// this label opted in AND the theme is pixel-capable. A cell-only theme NEVER engages — closing the
    /// self-red-team case (no crash on `Theme.pixel == null`) before any pixel primitive runs.
    pub fn paintEngages(self: *const TextBlock, theme: *const Theme) bool {
        return self.control.paintEngages(theme);
    }

    /// Pixel-paint vtable body (rendering Projection 2). A Label is the simplest native control: its
    /// DEFINING feature is proportional/cell pixel text with NO frame (the USER32 STATIC look). Inset by the
    /// theme's `control_pad` so the text doesn't hug the rect edge. Falls back (no-op) when native paint is
    /// not selected — leaving the rasterized cells the backend already drew.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // No frame, no fill chrome — a label is content only, and its PAINT must agree with its
        // MEASURE (bare textWidth × line_height, no pad). The old `+control_pad` offset on both axes
        // disagreed: in a rect exactly line_height tall it pushed the glyph's bottom `pad` rows past
        // the clip — '_' (ink only on its bottom row) vanished entirely and descenders were amputated
        // (metal-found on the wifiui panel: a typed SSID's underscores read back as spaces) — and
        // x+pad clipped the label's last columns. Ink at the rect origin; center vertically when the
        // parent arranged us taller than one line (a chrome-tall row) so the baseline sits naturally.
        const text_color: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
        const text_rgba = painter.resolveColor(text_color, false);
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        _ = m;
        const lh = @as(u32, painter.ps.metrics.line_height);
        const ty = if (r.h > lh) r.y +| (r.h - lh) / 2 else r.y;
        painter.drawText(r.x, ty, currentText(self), text_rgba, bg_rgba);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TextBlock: measures its text width, clipped to available; one row" {
    var t = TextBlock.init("hello");
    const d = t.control.measure(.{ .w = 80, .h = 24 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
    var t2 = TextBlock.init("a very long line");
    try testing.expectEqual(@as(u16, 6), t2.control.measure(.{ .w = 6, .h = 1 }, core.layout.cell).w); // clipped
    try testing.expectEqual(@as(u16, 0), t.control.measure(.{ .w = 80, .h = 0 }, core.layout.cell).h); // no height ⇒ no rows
}

test "TextBlock: a wide glyph occupies two columns (cluster cell + continuation)" {
    var t = TextBlock.init("日本"); // two width-2 CJK glyphs
    _ = t.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), t.control.desired.w); // 2 glyphs × 2 columns
    t.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "日"));
    try testing.expect(s.at(1, 0).cont); // 日's right half
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "本"));
    try testing.expect(s.at(3, 0).cont);
    // a 3-column box can't fit the second glyph's two columns ⇒ only the first renders
    var narrow = TextBlock.init("日本");
    _ = narrow.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    narrow.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var s2 = try Surface.init(testing.allocator, 3, 1);
    defer s2.deinit(testing.allocator);
    narrow.control.render(&s2);
    try testing.expect(std.mem.eql(u8, s2.at(0, 0).glyph(), "日"));
    try testing.expect(std.mem.eql(u8, s2.at(2, 0).glyph(), " ")); // 本 didn't fit, left blank
}

test "TextBlock: bound text is read through the signal in measure + render" {
    var sig = Signal([]const u8).init("ab");
    var t = TextBlock.init("UNUSED-FALLBACK");
    t.bindText(&sig);
    try testing.expectEqual(@as(u16, 2), t.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell).w);
    sig.set("abcd"); // a data change widens the measured size
    try testing.expectEqual(@as(u16, 4), t.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell).w);
}

test "Signal binding: a changing set invalidates the bound control (cascading); a no-op does not" {
    var t = TextBlock.init("x");
    var sig = Signal([]const u8).init("hello");
    t.bindText(&sig); // subscribes at .measure
    t.control.needs_measure = false;
    t.control.needs_arrange = false;
    t.control.needs_render = false;
    sig.set("hello"); // same content ⇒ no invalidation
    try testing.expect(!t.control.needs_measure);
    try testing.expect(!t.control.needs_render);
    sig.set("hi there"); // changed ⇒ .measure invalidation cascades to arrange + render
    try testing.expect(t.control.needs_measure);
    try testing.expect(t.control.needs_arrange);
    try testing.expect(t.control.needs_render);
}

test "TextBlock: maps to a native label widget carrying its (live) text" {
    var t = TextBlock.init("hi");
    const wgt = t.control.vtable.widget.?(&t.control);
    try testing.expectEqual(core.WidgetKind.label, wgt.kind);
    try testing.expect(std.mem.eql(u8, "hi", wgt.text));
}

test "TextBlock: unbind stops the signal from invalidating the control (View teardown)" {
    var sig = Signal([]const u8).init("a");
    var t = TextBlock.init("");
    t.bindText(&sig);
    t.unbind();
    t.control.needs_measure = false;
    sig.set("b"); // no longer subscribed ⇒ no invalidation
    try testing.expect(!t.control.needs_measure);
}

test "Invalidation: visual is paint-only; arrange cascades to render but not measure" {
    var t = TextBlock.init("x");
    t.control.needs_measure = false;
    t.control.needs_arrange = false;
    t.control.needs_render = false;
    t.control.invalidate(.visual);
    try testing.expect(t.control.needs_render and !t.control.needs_arrange and !t.control.needs_measure);
    t.control.needs_render = false;
    t.control.invalidate(.arrange);
    try testing.expect(t.control.needs_arrange and t.control.needs_render and !t.control.needs_measure);
}

// ── S5: native pixel paint — Label (the USER32 STATIC: proportional text, no frame) ────────────────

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

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

test "TextBlock native paint: draws the label text, no frame chrome" {
    var ps = try PixelSurface.init(testing.allocator, 64, 16);
    defer ps.deinit(testing.allocator);
    var t = TextBlock.init("Hi");
    t.control.native_paint = true;
    t.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 16 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 16 });
    t.control.paint(&painter, t.control.rect, &native_test_theme);

    // The label inks the theme fg (green) somewhere in the interior (a STATIC has no frame edges).
    const fg = rgbaOf(.green);
    var found = false;
    var y: u32 = 0;
    outer: while (y < 16) : (y += 1) {
        var x: u32 = 0;
        while (x < 64) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break :outer;
            }
        }
    }
    try testing.expect(found);
    // No bevel: the corner pixels are NOT inked with a bevel edge color (cyan/red) — a label is frameless.
    try testing.expect(ps.get(0, 0) != rgbaOf(.cyan));
    try testing.expect(ps.get(63, 15) != rgbaOf(.red));
}

test "TextBlock native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 16);
    defer ps.deinit(testing.allocator);
    var t = TextBlock.init("Hi");
    t.control.native_paint = true;
    t.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 16 };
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
    try testing.expect(!t.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 16 });
    t.control.paint(&painter, t.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p); // nothing drawn natively
}

test "TextBlock native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var t = TextBlock.init("hi"); // native_paint = false (default)
    var s = try Surface.init(testing.allocator, 5, 1);
    defer s.deinit(testing.allocator);
    t.control.rect = .{ .x = 0, .y = 0, .w = 5, .h = 1 };
    t.control.render(&s);
    try testing.expectEqualStrings("h", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // theme fg, unperturbed by the paint slot
}
