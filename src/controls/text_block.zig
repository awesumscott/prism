//! `TextBlock` — a line of text. Measures + renders by grapheme CLUSTER and display COLUMN (via
//! the `text` seam): width is `displayWidth(text)` clipped to the available width, and render lays each
//! cluster into its column (a wide glyph taking two), never splitting a multi-byte code point.
//! With `wrap` set it word-wraps to its width instead (`text.wrap`): measure reports the wrapped height,
//! explicit newlines break, and every projection breaks the same way through its own text measure.

const std = @import("std");
const core = @import("../core/core.zig");
const wrap = @import("../text/text.zig").wrap;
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

pub const TextBlock = struct {
    control: Control,
    text: []const u8,
    text_sig: ?*Signal([]const u8) = null, // bound source (explicit-deps); read through when set
    fg: Color = .default,
    /// Word-wrap to the arranged width (off: one row, clipped). Set before layout, or via `setWrap`.
    wrap: bool = false,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn, .paint = paintFn, .semanticName = semanticNameFn };

    /// The semantic name: the author's own `name` when one is set, else the text shown (the bound signal's
    /// current value, read fresh) — a TextBlock is a label named by its text, never a nameless node.
    fn semanticNameFn(c: *const Control) []const u8 {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        return if (c.name.len > 0) c.name else self.currentText();
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        return .{ .kind = .label, .text = self.currentText(), .wrap = self.wrap }; // STATIC label; reflects the bound signal
    }

    pub fn init(str: []const u8) TextBlock {
        return .{ .control = .{ .vtable = &vtable, .role = .label }, .text = str };
    }
    /// Bind the text to a signal: register the dependency (text width affects layout ⇒ `.measure`)
    /// and read through it from then on. A `sig.set("...")` invalidates this control's measure.
    pub fn bindText(self: *TextBlock, sig: *Signal([]const u8)) error{TooManySubscribers}!void {
        // `bindOptional` unsubscribes any PRIOR binding first (this used to skip that step — a
        // second `bindText` call on an already-bound TextBlock would leave the old signal's
        // subscriber list holding a stale entry; fixed as part of the 2026-08-11 convergence).
        try bindOptional([]const u8, &self.text_sig, &self.control, sig, .measure);
    }
    /// Drop the binding (unsubscribe from the bound signal) — call on View teardown before the control's
    /// memory goes away, so the signal never invalidates a dangling control.
    pub fn unbind(self: *TextBlock) void {
        // null: no copy-back. `text` is a borrowed slice; the signal's slice lives in storage its owner may free
        // right after this unbind (the C ABI's `str_buf`), so adopting it would leave `text` dangling.
        unbindOptional([]const u8, &self.text_sig, null, &self.control);
    }
    /// Turn word wrap on or off; the height changes, so this invalidates measure.
    pub fn setWrap(self: *TextBlock, on: bool) void {
        if (self.wrap == on) return;
        self.wrap = on;
        self.control.invalidate(.measure);
    }
    fn currentText(self: anytype) []const u8 {
        return if (self.text_sig) |s| s.get() else self.text;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TextBlock = @fieldParentPtr("control", c);
        if (avail.h == 0) return .{ .w = @min(ctx.textWidth(currentText(self)), avail.w), .h = 0 };
        if (!self.wrap) return .{ .w = @min(ctx.textWidth(currentText(self)), avail.w), .h = ctx.line_height };
        const e = wrap.extent(&[_][]const u8{currentText(self)}, avail.w, ctx);
        return .{ .w = @min(e.width, avail.w), .h = e.lines *| ctx.line_height };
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
        if (!self.wrap) {
            _ = render.drawText(s, r.x, r.y, r.x +| r.w, currentText(self), col);
            return;
        }
        const str = currentText(self);
        var sink = struct {
            s: *Surface,
            r: Rect,
            str: []const u8,
            col: Color,
            y: u16,
            pub fn line(k: *@This(), l: wrap.Line) bool {
                if (k.y >= k.r.y +| k.r.h) return false;
                _ = render.drawText(k.s, k.r.x, k.y, k.r.x +| k.r.w, k.str[l.start..l.end], k.col);
                k.y += 1;
                return true;
            }
        }{ .s = s, .r = r, .str = str, .col = col, .y = r.y };
        wrap.forEachLine(&[_][]const u8{str}, r.w, wrap.Columns{}, &sink);
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // a leaf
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
        const str = currentText(self);
        if (!self.wrap) {
            const ty = if (r.h > lh) r.y +| (r.h - lh) / 2 else r.y;
            painter.drawText(r.x, ty, str, text_rgba, bg_rgba);
            return;
        }
        // Wrapped: the same breaks measure computed (this face's own widths, the arranged width), the
        // block centred like the single line when arranged taller than its rows.
        const metrics = painter.ps.metrics;
        const max_w: u16 = @intCast(@min(r.w, std.math.maxInt(u16)));
        const block = @as(u32, wrap.extent(&[_][]const u8{str}, max_w, metrics).lines) * lh;
        var sink = struct {
            painter: *PixelPainter,
            x: u32,
            y: u32,
            bottom: u32,
            lh: u32,
            str: []const u8,
            fg: pixel_surface.Rgba,
            bg: pixel_surface.Rgba,
            pub fn line(k: *@This(), l: wrap.Line) bool {
                if (k.y >= k.bottom) return false;
                k.painter.drawText(k.x, k.y, k.str[l.start..l.end], k.fg, k.bg);
                k.y += k.lh;
                return true;
            }
        }{ .painter = painter, .x = r.x, .y = if (r.h > block) r.y +| (r.h - block) / 2 else r.y, .bottom = r.y +| r.h, .lh = lh, .str = str, .fg = text_rgba, .bg = bg_rgba };
        wrap.forEachLine(&[_][]const u8{str}, max_w, metrics, &sink);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const semantic = @import("../semantic/semantic.zig");

test "TextBlock: projects as a label named by its text, with no hand-set role or name" {
    var tb = TextBlock.init("Disk full");
    var v = semantic.SemanticText{};
    semantic.semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expectEqualStrings("label \"Disk full\"\n", v.slice());

    // Bound to a signal, the name follows it with no render pass in between; an author's own name wins.
    var sig = Signal([]const u8).init("one");
    try tb.bindText(&sig);
    sig.set("two");
    var v2 = semantic.SemanticText{};
    semantic.semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v2);
    try testing.expectEqualStrings("label \"two\"\n", v2.slice());
    tb.control.name = "status";
    var v3 = semantic.SemanticText{};
    semantic.semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v3);
    try testing.expectEqualStrings("label \"status\"\n", v3.slice());
}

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
    try t.bindText(&sig);
    try testing.expectEqual(@as(u16, 2), t.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell).w);
    sig.set("abcd"); // a data change widens the measured size
    try testing.expectEqual(@as(u16, 4), t.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell).w);
}

test "Signal binding: a changing set invalidates the bound control (cascading); a no-op does not" {
    var t = TextBlock.init("x");
    var sig = Signal([]const u8).init("hello");
    try t.bindText(&sig); // subscribes at .measure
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
    try t.bindText(&sig);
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
    try testing.expect(!t.control.paintEngages(&cell_only));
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

// ── wrap (opt-in) ─────────────────────────────────────────────────────────────────────────────────

test "TextBlock wrap: measures the wrapped height and widest line; renders each line on its row" {
    var t = TextBlock.init("a warning that is long");
    t.wrap = true;
    const d = t.control.measure(.{ .w = 10, .h = 24 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d.h); // "a warning" / "that is" / "long"
    try testing.expectEqual(@as(u16, 9), d.w);
    t.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqualStrings("g", s.at(8, 0).glyph());
    try testing.expectEqualStrings("t", s.at(0, 1).glyph());
    try testing.expectEqualStrings("l", s.at(0, 2).glyph());
    // off (default): one row, clipped — unchanged
    var one = TextBlock.init("a warning that is long");
    try testing.expectEqual(@as(u16, 1), one.control.measure(.{ .w = 10, .h = 24 }, core.layout.cell).h);
}

test "TextBlock wrap: explicit newlines break; rows past the rect are not drawn" {
    var t = TextBlock.init("one\ntwo\nthree");
    t.wrap = true;
    try testing.expectEqual(@as(u16, 3), t.control.measure(.{ .w = 40, .h = 24 }, core.layout.cell).h);
    t.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 2 });
    var s = try Surface.init(testing.allocator, 40, 3);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    try testing.expectEqualStrings("t", s.at(0, 1).glyph());
    try testing.expectEqualStrings(" ", s.at(0, 2).glyph()); // "three" is past the 2-row rect
}

test "TextBlock wrap: a StackPanel sizes the wrapped block, placing the next child below it" {
    const StackPanel = @import("panels/stack_panel.zig").StackPanel;
    var t = TextBlock.init("aaa bbb ccc");
    t.wrap = true;
    var after = TextBlock.init("next");
    const kids = [_]*Control{ &t.control, &after.control };
    var sp = StackPanel.init(&kids);
    _ = sp.control.measure(.{ .w = 4, .h = 10 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 10 });
    try testing.expectEqual(@as(u16, 3), t.control.rect.h);
    try testing.expectEqual(@as(u16, 3), after.control.rect.y);
}

test "TextBlock wrap: setWrap invalidates measure; the native label carries the flag" {
    var t = TextBlock.init("x");
    t.control.needs_measure = false;
    t.setWrap(false); // no change ⇒ no invalidation
    try testing.expect(!t.control.needs_measure);
    t.setWrap(true);
    try testing.expect(t.control.needs_measure);
    try testing.expect(t.control.vtable.widget.?(&t.control).wrap);
}

test "TextBlock wrap native paint: each wrapped line inks its own text row" {
    var ps = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps.deinit(testing.allocator);
    const lh = ps.metrics.line_height;
    const cw = ps.metrics.textWidth("W");
    var t = TextBlock.init("WW WW WW");
    t.wrap = true;
    t.control.native_paint = true;
    // room for "WW WW" but not all three words, and exactly two rows ⇒ no centring offset
    const w: u16 = cw * 5;
    t.control.rect = .{ .x = 0, .y = 0, .w = w, .h = lh * 2 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    t.control.paint(&painter, t.control.rect, &native_test_theme);
    const fg = rgbaOf(.green);
    const rowInked = struct {
        fn f(p: *const PixelSurface, y0: u32, y1: u32, x0: u32, x1: u32, ink: Rgba) bool {
            var y = y0;
            while (y < y1) : (y += 1) {
                var x = x0;
                while (x < x1) : (x += 1) if (p.get(x, y) == ink) return true;
            }
            return false;
        }
    }.f;
    try testing.expect(rowInked(&ps, 0, lh, cw * 3, cw * 5, fg)); // line 1 "WW WW": ink in its second word
    try testing.expect(rowInked(&ps, lh, lh * 2, 0, cw * 2, fg)); // line 2 "WW"
    try testing.expect(!rowInked(&ps, lh, lh * 2, cw * 2, 64, fg)); // nothing after it on line 2
    // measure through a pixel-width context agrees: two rows
    const ctx: core.LayoutContext = .{ .textWidthFn = ps.metrics.textWidthFn, .text_ctx = ps.metrics.text_ctx, .line_height = lh };
    try testing.expectEqual(lh * 2, t.control.measure(.{ .w = w, .h = 100 }, ctx).h);
}
