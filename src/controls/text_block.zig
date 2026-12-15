//! `TextBlock` — a line of text. Measures + renders by grapheme CLUSTER and display COLUMN (via
//! the `text` seam): width is `displayWidth(text)` clipped to the available width, and render lays each
//! cluster into its column (a wide glyph taking two), never splitting a multi-byte code point.
//! With `wrap` set it word-wraps to its width instead (`text.wrap`): measure reports the wrapped height,
//! explicit newlines break, and every projection breaks the same way through its own text measure.

const std = @import("std");
const core = @import("../core/core.zig");
const wrap = @import("../text/text.zig").wrap;
const mnemonic = @import("../core/mnemonic.zig");
const rich_text = @import("rich_text.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Bound = @import("../reactivity/reactivity.zig").Bound;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const TextBlock = struct {
    control: Control,
    /// The text shown: the control's own (`text.local`, a borrowed slice) or read through a bound
    /// `Signal` (`text.sig`, explicit-deps). Read it with `currentText`.
    text: Bound([]const u8),
    fg: ?Color = null,
    /// Word-wrap to the arranged width (off: one row, clipped). Set before layout, or via `setWrap`.
    wrap: bool = false,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = core.noopArrange, .render = renderFn, .children = core.noopChildren, .native = .{ .widget = widgetFn }, .paint = paintFn, .semanticName = semanticNameFn, .label = labelFn };

    /// The raw text, as `&`-marked when the author opted in (`control.mnemonics`): a caption whose chord focuses the
    /// next field (the default `on_mnemonic`).
    fn labelFn(c: *const Control) []const u8 {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        return currentText(self);
    }

    /// The semantic name: the author's own `name` when one is set, else the text shown (the bound signal's
    /// current value, read fresh) — a TextBlock is a label named by its text, never a nameless node.
    fn semanticNameFn(c: *const Control) []const u8 {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        return if (c.name.len > 0) c.name else self.currentText();
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        return .{ .text = self.currentText(), .payload = .{ .label = .{ .wrap = self.wrap } } }; // STATIC label; reflects the bound signal
    }

    pub fn init(str: []const u8) TextBlock {
        return .{ .control = .{ .vtable = &vtable, .role = .label }, .text = Bound([]const u8).init(str) };
    }
    /// Bind the text to a signal: register the dependency (text width affects layout ⇒ `.measure`)
    /// and read through it from then on. A `sig.set("...")` invalidates this control's measure.
    pub fn bindText(self: *TextBlock, sig: *Signal([]const u8)) error{TooManySubscribers}!void {
        // `Bound.bind` unsubscribes any PRIOR binding first, so a second `bindText` leaves no stale entry.
        try self.text.bind(&self.control, sig, .measure);
    }
    /// Drop the binding (unsubscribe from the bound signal) — call on View teardown before the control's
    /// memory goes away, so the signal never invalidates a dangling control.
    pub fn unbindText(self: *TextBlock) void {
        // `detach`: no copy-back. `text` is a borrowed slice; the signal's slice lives in storage its owner may free
        // right after this unbind (the C ABI's `str_buf`), so adopting it would leave `text` dangling.
        self.text.detach(&self.control);
    }
    /// Turn word wrap on or off; the height changes, so this invalidates measure.
    pub fn setWrap(self: *TextBlock, on: bool) void {
        if (self.wrap == on) return;
        self.wrap = on;
        self.control.invalidate(.measure);
    }
    fn currentText(self: anytype) []const u8 {
        return self.text.get(null);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TextBlock = @fieldParentPtr("control", c);
        const raw = currentText(self);
        const spans = mnemonic.Spans.applies(raw, c.mnemonics); // opted in and marked: the stripped spans, any length
        if (avail.h == 0) return .{ .w = @min(ctx.labelWidth(raw, c.mnemonics), avail.w), .h = 0 };
        if (!self.wrap) return .{ .w = @min(ctx.labelWidth(raw, c.mnemonics), avail.w), .h = ctx.line_height };
        const e = if (spans) wrap.extent(mnemonic.Spans.init(raw), avail.w, ctx) else wrap.extent(&[_][]const u8{raw}, avail.w, ctx);
        return .{ .w = @min(e.width, avail.w), .h = e.lines *| ctx.line_height };
    }

    /// Calls `f.piece(span, bytes, adv)` for each span's part inside the global byte range `[a, b)` of the stripped label
    /// (`RichText.eachPiece`'s walk over `mnemonic.Spans`), `adv` the advance within the line.
    fn eachSpanPiece(raw: []const u8, a: usize, b: usize, measurer: anytype, f: anytype) void {
        var it = mnemonic.Spans.init(raw);
        var base: usize = 0;
        var adv: u32 = 0;
        while (it.next()) |sp| {
            const lo = @max(a, base);
            const hi = @min(b, base + sp.text.len);
            if (lo < hi) {
                const bytes = sp.text[lo - base .. hi - base];
                f.piece(sp.mark, bytes, adv);
                adv += measurer.textWidth(bytes);
            }
            base += sp.text.len;
            if (base >= b) break;
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const raw = currentText(self);
        const ink = s.theme.contentInk(self.fg, false); // body text inks in the theme's fg unless `fg` is set
        if (mnemonic.Spans.applies(raw, c.mnemonics)) { // the stripped spans, drawn without a copy, the mnemonic underlined
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;
            if (!self.wrap) {
                _ = render.drawLabel(s, r.x, r.y, r.x +| r.w, raw, true, ink);
                return;
            }
            var sink = struct {
                raw: []const u8,
                s: *Surface,
                r: Rect,
                y: u16,
                ink: Color,
                pub fn line(k: *@This(), l: wrap.Line) bool {
                    if (k.y >= k.r.y +| k.r.h) return false;
                    eachSpanPiece(k.raw, l.start, l.end, wrap.Columns{}, k);
                    k.y += 1;
                    return true;
                }
                pub fn piece(k: *@This(), mark: bool, bytes: []const u8, adv: u32) void {
                    if (adv >= k.r.w) return;
                    _ = render.drawPiece(k.s, k.r.x +| @as(u16, @intCast(adv)), k.y, k.r.x +| k.r.w, bytes, mark, k.ink);
                }
            }{ .raw = raw, .s = s, .r = r, .y = r.y, .ink = ink };
            wrap.forEachLine(mnemonic.Spans.init(raw), r.w, wrap.Columns{}, &sink);
            return;
        }
        const run = [1]rich_text.Run{.{ .text = raw, .fg = ink }};
        rich_text.RichText.renderRuns(&run, self.wrap, s, c.rect);
    }

    /// Pixel-paint vtable body (rendering Projection 2). A Label is the simplest native control: its
    /// DEFINING feature is proportional/cell pixel text with NO frame (the USER32 STATIC look), and its
    /// PAINT must agree with its MEASURE (bare textWidth x line_height, no pad: a `+control_pad` offset once
    /// pushed the glyph's bottom rows past the clip, so '_' vanished and descenders were amputated). So the
    /// text inks at the rect origin and centres vertically only when the parent arranged it taller than one
    /// line. Falls back (no-op) when native paint is not selected, leaving the rasterized cells the backend
    /// already drew.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const raw = currentText(self);
        if (mnemonic.Spans.applies(raw, c.mnemonics)) { // placement as RichText.paintRuns, drawn span by span with the underline
            const painter = pc.painter;
            const r = pc.r;
            const metrics = painter.ps.metrics;
            const lh = @as(u32, metrics.line_height);
            const fg = painter.resolveColor(theme.contentInk(self.fg, false), false);
            const bg = painter.resolveColor(theme.color(.bg), true);
            if (!self.wrap) {
                const ty = if (r.h > lh) r.y +| (r.h - lh) / 2 else r.y;
                painter.drawLabel(r.x, ty, raw, true, fg, bg);
                return;
            }
            const max_w: u16 = @intCast(@min(r.w, std.math.maxInt(u16)));
            const block = @as(u32, wrap.extent(mnemonic.Spans.init(raw), max_w, metrics).lines) * lh;
            var sink = struct {
                raw: []const u8,
                painter: *PixelPainter,
                metrics: pixel_surface.FontMetrics,
                x: u32,
                y: u32,
                bottom: u32,
                lh: u32,
                fg: pixel_surface.Rgba,
                bg: pixel_surface.Rgba,
                pub fn line(k: *@This(), l: wrap.Line) bool {
                    if (k.y >= k.bottom) return false;
                    eachSpanPiece(k.raw, l.start, l.end, k.metrics, k);
                    k.y += k.lh;
                    return true;
                }
                pub fn piece(k: *@This(), mark: bool, bytes: []const u8, adv: u32) void {
                    _ = k.painter.drawPiece(k.x +| adv, k.y, bytes, mark, k.fg, k.bg);
                }
            }{ .raw = raw, .painter = painter, .metrics = metrics, .x = r.x, .y = if (r.h > block) r.y +| (r.h - block) / 2 else r.y, .bottom = r.y +| r.h, .lh = lh, .fg = fg, .bg = bg };
            wrap.forEachLine(mnemonic.Spans.init(raw), max_w, metrics, &sink);
            return;
        }
        const run = [1]rich_text.Run{.{ .text = raw, .fg = self.fg }};
        rich_text.RichText.paintRuns(&run, self.wrap, pc.painter, theme, pc.r);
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
    const wgt = t.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.label, wgt.kind());
    try testing.expect(std.mem.eql(u8, "hi", wgt.text));
}

test "TextBlock: unbind stops the signal from invalidating the control (View teardown)" {
    var sig = Signal([]const u8).init("a");
    var t = TextBlock.init("");
    try t.bindText(&sig);
    t.unbindText();
    t.control.needs_measure = false;
    sig.set("b"); // no longer subscribed ⇒ no invalidation
    try testing.expect(!t.control.needs_measure);
}

test "TextBlock: unbind keeps the text it had before the bind (the signal's slice may be freed right after)" {
    var sig = Signal([]const u8).init("from the signal");
    var t = TextBlock.init("own");
    try t.bindText(&sig);
    try testing.expectEqualStrings("from the signal", t.currentText());
    t.unbindText();
    try testing.expectEqualStrings("own", t.text.local);
    try testing.expectEqualStrings("own", t.currentText());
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

test "TextBlock native paint: draws the label text, no frame chrome" {
    var ps = try PixelSurface.init(testing.allocator, 64, 16);
    defer ps.deinit(testing.allocator);
    var t = TextBlock.init("Hi");
    t.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 16 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 16 });
    t.control.paint(&painter, t.control.rect, &pxt.native_theme);

    // The label inks the theme fg (green) somewhere in the interior (a STATIC has no frame edges).
    const fg = pxt.rgbaOf(.green, false);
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
    try testing.expect(ps.get(0, 0) != pxt.rgbaOf(.cyan, false));
    try testing.expect(ps.get(63, 15) != pxt.rgbaOf(.red, false));
}

test "TextBlock native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 16);
    defer ps.deinit(testing.allocator);
    var t = TextBlock.init("Hi");
    t.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 16 };
    try testing.expect(!t.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 16 });
    t.control.paint(&painter, t.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p); // nothing drawn natively
}

test "TextBlock native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var t = TextBlock.init("hi");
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
    try testing.expect(t.control.nativeWidget().?.payload.label.wrap);
}

test "TextBlock wrap native paint: each wrapped line inks its own text row" {
    var ps = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps.deinit(testing.allocator);
    const lh = ps.metrics.line_height;
    const cw = ps.metrics.textWidth("W");
    var t = TextBlock.init("WW WW WW");
    t.wrap = true;
    // room for "WW WW" but not all three words, and exactly two rows ⇒ no centring offset
    const w: u16 = cw * 5;
    t.control.rect = .{ .x = 0, .y = 0, .w = w, .h = lh * 2 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    t.control.paint(&painter, t.control.rect, &pxt.native_theme);
    const fg = pxt.rgbaOf(.green, false);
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
