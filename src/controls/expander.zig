//! `Expander` — a collapsible header + single content child (WPF Expander / GtkExpander /
//! NSDisclosure). A clickable header row toggles between collapsed (▸ + title) and expanded
//! (▾ + title); when COLLAPSED the content child is NOT measured, arranged, rendered, or included
//! in `children()` — mirroring TabControl/ScrollViewer's visibility discipline.
//!
//! **Keys**: Enter/Space on the header toggle expanded/collapsed.
//! **Semantic face**: `role = .group`, focusable (header is the interactive element).
//! **Composite layout**: total height = the header (`nativeControlH`: 1 cell, or a native control's height in pixels, the same value measure arranges and paints) + content height (only when expanded).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Keystroke = core.Keystroke;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const disclosure = @import("disclosure.zig");
const glyphs = core.glyphs;

pub const Expander = struct {
    control: Control,
    /// The title shown in the header row.
    title: []const u8,
    /// The single collapsible content child.
    content: *Control,
    /// Whether the content is currently visible (expanded).
    expanded: bool = false,
    /// Cached child list: `&.{content}` when expanded, `&.{}` when collapsed.
    _expanded_children: [1]*Control = undefined,
    /// The header height measure resolved (`nativeControlH`); arrange and paint read it, so the header is the
    /// measured one in every projection.
    _header_h: u16 = 1,

    pub const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        .label = labelFn,
        .on_mnemonic = .{ .activate = mnemonicFn },
        // widget = null — no direct native mapping in this wave
        .native = .owner_draw,
    };

    pub fn init(title: []const u8, content: *Control) Expander {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .name = title,
                .on_keystroke = onKeystroke,
                .mnemonics = true,
                .sem_state = .{ .expanded = false },
            },
            .title = title,
            .content = content,
        };
    }

    /// `c` as the `Expander` embedding it, only if it really is one (vtable identity, not a descriptor kind).
    pub fn fromControl(c: *Control) ?*Expander {
        return core.downcast(Expander, c);
    }

    /// Toggle between expanded and collapsed states. Invalidates at the measure level
    /// because the visible content height changes.
    pub fn toggle(self: *Expander) void {
        self.expanded = !self.expanded;
        self.control.sem_state.expanded = self.expanded;
        self.control.invalidate(.measure);
    }

    /// The raw `&`-marked title (Control.mnemonics says whether it is read as marked).
    fn labelFn(c: *const Control) []const u8 {
        const self: *const Expander = @fieldParentPtr("control", c);
        return self.title;
    }

    /// Alt+letter: toggle, as Enter does.
    fn mnemonicFn(c: *Control) void {
        const self: *Expander = @fieldParentPtr("control", c);
        self.toggle();
    }

    // ── header row height is ctx.nativeControlH, kept in `_header_h` ───────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Expander = @fieldParentPtr("control", c);
        self.control.sem_state.expanded = self.expanded; // an app may write `expanded` directly; every projection follows a measure
        if (avail.h == 0) return .{ .w = 0, .h = 0 };
        const header_h = ctx.nativeControlH(avail.h);
        self._header_h = header_h;
        // Header width: arrow glyph + space + title, through ctx so a pixel projection scales it.
        const arrow_w: u16 = ctx.indicatorW("> ");
        const header_w: u16 = arrow_w +| ctx.labelWidth(self.title, c.mnemonics);

        if (!self.expanded) {
            return .{
                .w = @min(header_w, avail.w),
                .h = @min(header_h, avail.h),
            };
        }

        // Expanded: measure content with the remaining height.
        const content_avail_h: u16 = avail.h -| header_h;
        const content_size = self.content.measure(
            .{ .w = avail.w, .h = content_avail_h },
            ctx,
        );
        return .{
            .w = @min(@max(header_w, content_size.w), avail.w),
            .h = @min(header_h +| content_size.h, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Expander = @fieldParentPtr("control", c);
        // The header occupies the top row; content (if expanded) fills the rest.
        const header_h = self._header_h;
        if (self.expanded) {
            const content_y = final.y +| header_h;
            const content_h: u16 = final.h -| header_h;
            self.content.arrange(.{
                .x = final.x,
                .y = content_y,
                .w = final.w,
                .h = content_h,
            });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Expander = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;

        // Header row: the tier's disclosure arrow (▸/▾ unicode, ►/▼ cp437, > / v ascii7), a space, the title.
        const hdr_col: Color = s.theme.ink(.{ .lit = c.focusLit(s.host_focused) });
        disclosure.drawHeader(s, r, self.expanded, self.title, c.mnemonics, hdr_col);

        // Content (only when expanded and there's room below the header)
        if (self.expanded and r.h >= 2) {
            self.content.render(s);
        }
    }

    fn childrenFn(c: *Control) []const *Control {
        const self: *Expander = @fieldParentPtr("control", c);
        if (!self.expanded) return &.{}; // content is NOT in the tree when collapsed
        // Return a slice pointing to our cached single-element array.
        self._expanded_children[0] = self.content;
        return self._expanded_children[0..1];
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Expander = @fieldParentPtr("control", c);
        if (ks.isActivate()) {
            self.toggle();
            return true;
        }
        return false;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — a native disclosure header). DEFINING feature: a
    /// disclosure marker box at the header's left — a small filled square outline with a horizontal `-`
    /// bar (always) plus a vertical `|` bar when COLLAPSED, so it reads `+` collapsed / `-` expanded — all
    /// composed from `fillRect` (no line primitive). The header label sits to its right; when expanded a
    /// thin content frame is etched below the header. The CONTENT child is NOT painted here (the pixel
    /// backend recurses into it when expanded). Falls back (no-op) when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Expander = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        const bg_rgba = painter.fill(theme, .bg);
        const hdr_rgba = painter.contentInk(theme, .{ .lit = c.focusLit(painter.ps.host_focused) });
        const marker_rgba = painter.ink(theme, .border);

        const lh = @as(u32, painter.ps.metrics.line_height);
        const pad = @as(u32, m.fieldInset());

        // 1) The disclosure marker box — a small etched square at the header's left, with a `-` (always)
        //    and a `|` when collapsed (→ `+` collapsed, `-` expanded), composed from `fillRect` strokes.
        const box_side = @min(lh -| 2, r.h -| 2);
        if (box_side >= 3) {
            const bx = r.x +| pad;
            const by = r.y +| (lh -| box_side) / 2;
            const box = PixelRect{ .x = bx, .y = by, .w = box_side, .h = box_side };
            painter.etchedFrame(box, lit_c, dark_c);
            // The `-` / `+` inside the etched frame (its two 1px walls leave a `box_side - 4` square).
            const inset = 2;
            disclosure.paintMarker(painter, bx +| inset, by +| inset, box_side -| 2 *| inset, self.expanded, marker_rgba);
        }

        // 2) The header label, to the right of the marker box.
        const label_x = r.x +| pad +| box_side +| @as(u32, m.control_pad);
        painter.drawLabel(label_x, r.y +| pad, self.title, c.mnemonics, hdr_rgba, bg_rgba);

        // 3) When expanded, a thin content frame below the header (the content child paints inside it).
        const header_h: u32 = self._header_h;
        if (self.expanded and r.h > header_h) {
            const frame = PixelRect{ .x = r.x, .y = r.y +| header_h, .w = r.w, .h = r.h -| header_h };
            if (frame.w != 0 and frame.h != 0) painter.etchedFrame(frame, lit_c, dark_c);
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

test "Expander: collapsed → header only (children returns empty)" {
    var content = TextBlock.init("hello");
    var exp = Expander.init("Section", &content.control);
    try testing.expect(!exp.expanded);
    try testing.expectEqual(@as(usize, 0), exp.control.vtable.children(&exp.control).len);
}

test "Expander: expanded → content included in children()" {
    var content = TextBlock.init("hello");
    var exp = Expander.init("Section", &content.control);
    exp.toggle();
    try testing.expect(exp.expanded);
    const ch = exp.control.vtable.children(&exp.control);
    try testing.expectEqual(@as(usize, 1), ch.len);
    try testing.expectEqual(&content.control, ch[0]);
}

test "Expander: collapsed measures only the header row" {
    var content = TextBlock.init("some long content here");
    var exp = Expander.init("Title", &content.control);
    // collapsed: h = 1 (just the header), w = len("▸ Title") = 2 + 5 = 7
    const d = exp.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
    // Width ≥ 7 (arrow + space + "Title")
    try testing.expect(d.w >= 7);
}

test "Expander: expanded measures header + content height" {
    var content = TextBlock.init("world");
    var exp = Expander.init("Hi", &content.control);
    exp.toggle(); // expand
    const d = exp.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    // Header (1) + content (1) = 2
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "Expander: Enter/Space toggle; other keys not consumed" {
    var content = TextBlock.init("x");
    var exp = Expander.init("T", &content.control);
    try testing.expect(!exp.expanded);
    try testing.expect(exp.control.keystroke(Keystroke.key(.enter))); // Enter → expand
    try testing.expect(exp.expanded);
    try testing.expect(exp.control.keystroke(Keystroke.char(' '))); // Space → collapse
    try testing.expect(!exp.expanded);
    try testing.expect(!exp.control.keystroke(Keystroke.char('x'))); // 'x' not consumed
}

test "Expander: collapsed content is NOT arranged or rendered" {
    var content = TextBlock.init("hidden");
    var exp = Expander.init("T", &content.control);
    _ = exp.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // content should NOT have been arranged (rect stays zero from init).
    try testing.expectEqual(@as(u16, 0), content.control.rect.h);
}

test "Expander: header renders arrow + title into surface" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var content = TextBlock.init("body");
    var exp = Expander.init("Hi", &content.control);
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    exp.control.render(&s);
    try testing.expectEqualStrings(">", s.at(0, 0).glyph()); // collapsed arrow
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph()); // space
    try testing.expectEqualStrings("H", s.at(2, 0).glyph()); // title
    try testing.expectEqualStrings("i", s.at(3, 0).glyph());
}

test "Expander: expanded — content renders in the rows below the header" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var content = TextBlock.init("body");
    var exp = Expander.init("Hi", &content.control);
    exp.toggle(); // expand
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    exp.control.render(&s);
    try testing.expectEqualStrings("v", s.at(0, 0).glyph()); // expanded arrow
    // Content "body" should appear at row 1 (below the header).
    try testing.expectEqualStrings("b", s.at(0, 1).glyph());
    try testing.expectEqualStrings("o", s.at(1, 1).glyph());
}

test "Expander: role = .group, focusable, no native widget" {
    var content = TextBlock.init("x");
    const exp = Expander.init("T", &content.control);
    try testing.expectEqual(core.Role.group, exp.control.role);
    try testing.expect(exp.control.takesKeys());
    try testing.expect(exp.control.nativeWidget() == null);
}

// ── S9: native pixel paint — Expander (disclosure marker box + header label + content frame) ────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

// Count border-token (marker) pixels across the header's left region (where the marker box lives). The `+`
// (collapsed) has both a horizontal and a vertical bar; the `-` (expanded) has only the horizontal — so
// collapsed inks strictly more marker pixels. Scan the whole header-height left strip to be position-robust.
fn countMarkerPixels(ps: *const PixelSurface) u32 {
    const marker = pxt.rgbaOf(.blue, false); // border token
    var n: u32 = 0;
    var y: u32 = 0;
    while (y < 12) : (y += 1) {
        var x: u32 = 0;
        while (x < 16) : (x += 1) {
            if (ps.get(x, y) == marker) n += 1;
        }
    }
    return n;
}

test "Expander native paint: the disclosure marker reads `+` collapsed and `-` expanded (vertical bar drops)" {
    // Collapsed: marker is a `+` (horizontal + vertical bar).
    var ps_c = try PixelSurface.init(testing.allocator, 80, 12);
    defer ps_c.deinit(testing.allocator);
    var content_c = TextBlock.init("body");
    var exp_c = Expander.init("Section", &content_c.control);
    exp_c.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 12 };
    var p_c = PixelPainter.init(&ps_c, .{ .x = 0, .y = 0, .w = 80, .h = 12 });
    exp_c.control.paint(&p_c, exp_c.control.rect, &pxt.nativeWithBorder(.blue));
    const collapsed_marker = countMarkerPixels(&ps_c);

    // Expanded: marker is a `-` (horizontal bar only) → strictly fewer marker pixels.
    var ps_e = try PixelSurface.init(testing.allocator, 80, 12);
    defer ps_e.deinit(testing.allocator);
    var content_e = TextBlock.init("body");
    var exp_e = Expander.init("Section", &content_e.control);
    exp_e.toggle(); // expand
    exp_e.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 12 };
    var p_e = PixelPainter.init(&ps_e, .{ .x = 0, .y = 0, .w = 80, .h = 12 });
    exp_e.control.paint(&p_e, exp_e.control.rect, &pxt.nativeWithBorder(.blue));
    const expanded_marker = countMarkerPixels(&ps_e);

    try testing.expect(collapsed_marker > 0); // a marker is drawn
    try testing.expect(collapsed_marker > expanded_marker); // collapsed `+` has the extra vertical bar
}

test "Expander native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 80, 12);
    defer ps.deinit(testing.allocator);
    var content = TextBlock.init("body");
    var exp = Expander.init("Section", &content.control);
    exp.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 12 };
    try testing.expect(!exp.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 12 });
    exp.control.paint(&painter, exp.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Expander native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var content = TextBlock.init("body");
    var exp = Expander.init("Hi", &content.control);
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    exp.control.render(&s);
    try testing.expectEqualStrings(">", s.at(0, 0).glyph()); // collapsed arrow unperturbed
    try testing.expectEqualStrings("H", s.at(2, 0).glyph()); // title unperturbed
}

test "Expander: wires on_keystroke; Enter and Space activate, other keys do not" {
    var content = TextBlock.init("x");
    var exp = Expander.init("T", &content.control);
    try testing.expect(exp.control.on_keystroke != null);
    try testing.expect(exp.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(exp.expanded);
    try testing.expect(exp.control.keystroke(Keystroke.char(' ')));
    try testing.expect(!exp.expanded);
    try testing.expect(exp.control.keystroke(Keystroke.with(.enter, .{ .alt = true })));
    try testing.expect(exp.expanded);
    try testing.expect(!exp.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expect(!exp.control.keystroke(Keystroke.char(0xF003)));
    try testing.expect(!exp.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expect(exp.expanded);
}

test "Expander native: the header is nativeControlH for measure, arrange and the arrow width (01M970B8H)" {
    var content = TextBlock.init("body");
    var exp = Expander.init("Title", &content.control);
    exp.toggle();
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = exp.control.measure(.{ .w = 200, .h = 200 }, ctx);
    const hdr = ctx.nativeControlH(200);
    try testing.expectEqual(hdr + content.control.desired.h, d.h);
    exp.control.arrange(.{ .x = 0, .y = 4, .w = d.w, .h = d.h });
    try testing.expectEqual(@as(u16, 4) + hdr, content.control.rect.y);
    // Arrow width goes through the context: a context twice as wide per glyph measures a wider header.
    const wide = struct {
        fn f(_: ?*const anyopaque, str: []const u8) u16 {
            return @as(u16, @intCast(str.len)) *| 6;
        }
    }.f;
    exp.control.invalidate(.measure);
    var collapsed = Expander.init("Title", &content.control);
    const dw = collapsed.control.measure(.{ .w = 200, .h = 200 }, .{ .textWidthFn = wide, .line_height = 8 });
    try testing.expectEqual(@as(u16, 6 * ("> Title".len)), dw.w);
}

test "Expander: sem_state.expanded follows a direct write to `expanded` after a measure" {
    var content = TextBlock.init("hello");
    var exp = Expander.init("Section", &content.control);
    try testing.expectEqual(@as(?bool, false), exp.control.sem_state.expanded);
    exp.expanded = true;
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(?bool, true), exp.control.sem_state.expanded);
    exp.expanded = false;
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(?bool, false), exp.control.sem_state.expanded);
}
