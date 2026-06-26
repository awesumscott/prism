//! `GroupBox` — a bordered, titled, single-child layout container (VB6 Frame / WPF GroupBox /
//! win32 BUTTON+BS_GROUPBOX / GtkFrame). It draws a one-cell box-drawing frame (the same approach as
//! `Border`) with its `title` inset into the top edge, and lays its single child inside the frame's
//! inner rect (honoring the one-cell border inset). It is a "layout-only-but-themed region": for the
//! cell render it only computes geometry + paints the frame/title, but it carries a `widget()` returning
//! `WidgetKind.group` so a native backend can map it to a real frame control (a later wave wires win32).
//!
//! Semantically it's a `.group` whose `name` is the title — the grouping is the affordance, not an
//! action; the child subtree projects through it unchanged.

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

pub const GroupBox = struct {
    /// The six pieces of a box frame (same glyph policy as `Border`).
    const Glyphs = struct { tl: []const u8, tr: []const u8, bl: []const u8, br: []const u8, h: []const u8, v: []const u8 };
    const light: Glyphs = .{ .tl = "┌", .tr = "┐", .bl = "└", .br = "┘", .h = "─", .v = "│" };
    const ascii: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "-", .v = "|" };

    control: Control,
    child: *Control,
    title: []const u8 = "",
    fg: Color = .default, // per-instance frame/title override; .default ⇒ read the theme's border/fg
    /// Bevel affordance (theming.md elevation), same contract as `Border`: `.flat` (default) keeps the
    /// plain `border`-token frame (today's look); `.raised`/`.recessed` ink top/left vs bottom/right in
    /// the theme's bevel tokens. The title always inks the `fg` token (it's content, not a bevel edge).
    elevation: core.Elevation = .flat,
    // Frame inset, resolved in measure (one glyph wide × one line tall), reused by arrange.
    inset_w: u16 = 1,
    inset_h: u16 = 1,
    /// Backend-selection opt-in (the S6 dual-mode, mirroring `Button.native_paint`). When `true` AND the
    /// active theme is pixel-capable (`Theme.pixel != null`), this GroupBox draws its FRAME + title natively
    /// via `paintFn` (the classic etched USER32 group box) instead of CellAdapter rasterization. The CELL
    /// `render` path is UNTOUCHED. The child is NOT painted here (dispatcher descent — see `paintFn`).
    native_paint: bool = false,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn, .paint = paintFn };

    pub fn init(title: []const u8, child: *Control) GroupBox {
        return .{
            .control = .{ .vtable = &vtable, .role = .group, .name = title },
            .child = child,
            .title = title,
        };
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const GroupBox = @fieldParentPtr("control", c);
        return .{ .kind = .group, .text = self.title };
    }

    fn currentGlyphs() Glyphs {
        return switch (core.glyphs.current()) {
            .unicode, .cp437 => light,
            .ascii7 => ascii,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *GroupBox = @fieldParentPtr("control", c);
        self.inset_w = ctx.textWidth("│"); // one vertical-edge glyph wide (cell ⇒ 1)
        self.inset_h = ctx.line_height; //    one line tall              (cell ⇒ 1)
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const inner = Size{ .w = if (avail.w > dw) avail.w - dw else 0, .h = if (avail.h > dh) avail.h - dh else 0 };
        const d = self.child.measure(inner, ctx);
        // The frame must also be wide enough to show the title in its top edge ("─ title ─"): the
        // title plus a one-glyph lead-in on each side. Take the max of child-driven and title-driven width.
        const title_w: u16 = if (self.title.len == 0) 0 else ctx.textWidth(self.title) +| (2 *| self.inset_w);
        const content_w = @max(d.w, title_w);
        return .{ .w = content_w +| dw, .h = d.h +| dh };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *GroupBox = @fieldParentPtr("control", c);
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const inner = Rect{
            .x = final.x +| self.inset_w,
            .y = final.y +| self.inset_h,
            .w = if (final.w > dw) final.w - dw else 0,
            .h = if (final.h > dh) final.h - dh else 0,
        };
        self.child.arrange(inner);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const GroupBox = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w < 2 or r.h < 2) {
            self.child.render(s);
            return;
        }
        const right = r.x + r.w - 1;
        const bottom = r.y + r.h - 1;
        const g = currentGlyphs();
        // Edge colors — same bevel contract as `Border`. An explicit `fg` (≠ .default) forces a single
        // color; otherwise `.flat` is the plain `border` token (today's look) and `.raised`/`.recessed`
        // light the top/left vs shadow the bottom/right via the theme's bevel tokens.
        const explicit = self.fg != .default;
        // Cell/ASCII projection: the whole frame inks in ONE uniform color — the `border` token (the
        // `.flat` identity). A top/left-lit vs bottom/right-shadowed box reads as a bug in ASCII and the
        // shadow edge vanished on a black bg. Elevation light/dark is reserved for a pixel-native renderer.
        const edge: Color = if (explicit) self.fg else s.theme.color(.border);
        const lit = edge; // top + left edges (incl. the title edge)
        const shadow = edge; // bottom + right edges
        // Corners + the two vertical edges + the bottom edge.
        s.putCluster(r.x, r.y, g.tl, 1, lit, .default);
        s.putCluster(right, r.y, g.tr, 1, lit, .default);
        s.putCluster(r.x, bottom, g.bl, 1, shadow, .default);
        s.putCluster(right, bottom, g.br, 1, shadow, .default);
        var y = r.y + 1;
        while (y < bottom) : (y += 1) {
            s.putCluster(r.x, y, g.v, 1, lit, .default); // left edge: lit
            s.putCluster(right, y, g.v, 1, shadow, .default); // right edge: shadowed
        }
        var x = r.x + 1;
        while (x < right) : (x += 1) {
            s.putCluster(x, bottom, g.h, 1, shadow, .default); // bottom edge: shadowed
        }
        // The TOP edge (lit): a one-glyph lead-in, the title inset (always in the theme fg — content, not
        // a bevel edge), then the rest of the edge. Clipped to the frame's interior so a long title can't
        // overrun the corners.
        const title_col: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const interior_end = right; // exclusive: cells [r.x+1, right) are the top edge's interior
        var tx = r.x + 1;
        // lead-in glyph
        if (tx < interior_end) {
            s.putCluster(tx, r.y, g.h, 1, lit, .default);
            tx += 1;
        }
        // the title text (clipped at the frame's far corner; drawText never half-draws a wide glyph)
        if (self.title.len != 0 and tx < interior_end) {
            tx = render.drawText(s, tx, r.y, interior_end, self.title, title_col);
        }
        // fill the remainder of the top edge with the horizontal glyph
        while (tx < interior_end) : (tx += 1) {
            s.putCluster(tx, r.y, g.h, 1, lit, .default);
        }
        self.child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const GroupBox = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel theme;
    /// a cell-only theme NEVER engages (the self-red-team crash case closes here before any pixel primitive).
    pub fn paintEngages(self: *const GroupBox, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (Projection 2) — the classic USER32 group box: an ETCHED groove frame with
    /// the title text notched into the top edge (the groove broken where the title sits, the text inked in
    /// fg over the bg). Draws the FRAME + title only; the child content is descended by the dispatcher.
    ///
    /// CHILD DESCENT: this paints ONLY the frame + title, NOT `self.child` (the pixel dispatcher owns child
    /// descent). The cell `render` descends itself; the pixel dispatcher (`paintNode`) now recurses for a
    /// mixed native/cell subtree — after the frame paints, the child paints native or cell-rasterizes at its
    /// arranged rect, clipped inside this group box.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const GroupBox = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        if (!self.paintEngages(theme)) return; // cell-only / opt-out ⇒ CellAdapter fallback owns it

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;
        const m = theme.pixel.?;

        // The etched groove. An explicit fg override forces a single-color frame; otherwise the etched
        // light/dark pair gives the engraved USER32 look.
        const lit_c = if (self.fg != .default) painter.resolveColor(self.fg, false) else painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = if (self.fg != .default) painter.resolveColor(self.fg, false) else painter.resolveColor(theme.color(.bevel_dark), false);
        // The groove starts half a line down so the title (which straddles the top edge) can notch into it,
        // the classic group box geometry: the frame's top runs through the vertical middle of the title row.
        const line_h = @as(u32, painter.ps.metrics.line_height);
        const notch_y = line_h / 2; // the groove rides the title's mid-line
        const frame = PixelRect{ .x = r.x, .y = r.y +| notch_y, .w = r.w, .h = r.h -| notch_y };
        painter.etchedFrame(frame, lit_c, dark_c);

        // The title, notched into the top edge: clear a gap in the groove (paint bg over it) then ink the
        // text. Offset by control_pad + a lead-in so it sits inside the left corner, USER32-style.
        if (self.title.len != 0) {
            const lead = @as(u32, m.control_pad) +| @as(u32, m.bevel_width) +| 2;
            const text_w = @as(u32, painter.ps.metrics.textWidth(null, self.title));
            const bg = painter.resolveColor(theme.color(.bg), true);
            const title_col = if (self.fg != .default) self.fg else theme.color(.fg);
            const title_rgba = painter.resolveColor(title_col, false);
            const tx = r.x +| lead;
            // Clear the groove behind the title (a small bg gap), then draw the text over it.
            painter.fillRect(.{ .x = tx -| 1, .y = r.y, .w = text_w +| 2, .h = line_h }, bg);
            painter.drawText(tx, r.y, self.title, title_rgba, bg);
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

fn layoutAndRender(gb: *GroupBox, alloc: std.mem.Allocator, avail: Size) !Surface {
    const d = gb.control.measure(avail, core.layout.cell);
    gb.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(alloc, d.w, d.h);
    gb.control.render(&s);
    return s;
}

test "GroupBox: layout-only-but-themed — maps to a native group frame carrying its title" {
    var t = TextBlock.init("x");
    var gb = GroupBox.init("Opts", &t.control);
    const wgt = gb.control.vtable.widget.?(&gb.control);
    try testing.expectEqual(core.WidgetKind.group, wgt.kind);
    try testing.expect(std.mem.eql(u8, "Opts", wgt.text));
    try testing.expectEqual(core.Role.group, gb.control.role);
    try testing.expect(std.mem.eql(u8, "Opts", gb.control.name)); // title is the semantic name
}

test "GroupBox: insets its single child inside the frame (one cell on every side)" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi"); // 2 wide, 1 tall
    var gb = GroupBox.init("G", &t.control);
    var s = try layoutAndRender(&gb, testing.allocator, .{ .w = 20, .h = 5 });
    defer s.deinit(testing.allocator);
    try testing.expectEqual(@as(u16, 1), t.control.rect.x); // child inset by one cell on the left
    try testing.expectEqual(@as(u16, 1), t.control.rect.y); // …and one cell down (under the title edge)
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "h")); // child content inside the frame
}

test "GroupBox: renders the title inset into the top edge after a lead-in glyph" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("body");
    var gb = GroupBox.init("Title", &t.control);
    var s = try layoutAndRender(&gb, testing.allocator, .{ .w = 30, .h = 5 });
    defer s.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌")); // top-left corner
    try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "─")); // lead-in horizontal glyph
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "T")); // title starts after the lead-in
    try testing.expect(std.mem.eql(u8, s.at(6, 0).glyph(), "e")); // …"Title"
    try testing.expect(std.mem.eql(u8, s.at(7, 0).glyph(), "─")); // edge resumes after the title
}

test "GroupBox: a narrow frame still fits the title (width is max of child + title-driven)" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("x"); // 1 wide — narrower than the title
    var gb = GroupBox.init("WideTitle", &t.control); // 9 wide
    const d = gb.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    // width must hold "WideTitle" (9) + a lead-in (1) + a trailing (1) inside the frame, + 2 frame cells
    try testing.expect(d.w >= 9 + 2 + 2);
}

test "GroupBox: the frame inks from the theme's border token; title from fg" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("x");
    var gb = GroupBox.init("T", &t.control);
    const custom = core.Theme{
        .bg = .black,        .fg = .cyan,    .accent = .yellow, .danger = .red,
        .hover = .white,     .border = .magenta, .bevel_light = .white, .bevel_dark = .black,
    };
    const d = gb.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    gb.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(testing.allocator, d.w, d.h);
    defer s.deinit(testing.allocator);
    s.theme = &custom;
    gb.control.render(&s);
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // ┌ inks the theme border
    try testing.expectEqual(core.Color.cyan, s.at(2, 0).fg); // the title 'T' inks the theme fg
}

test "GroupBox: cell frame is uniform `border` token even when raised; title stays fg" {
    // Elevation light/dark is a pixel-projection affordance — it must NOT recolor the ASCII frame (a
    // two-tone box reads as a bug, and the old bottom/right shadow edges vanished on a black bg). The
    // whole frame inks the `border` token regardless of elevation. Custom theme: border≠fg to prove both.
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("x");
    var gb = GroupBox.init("T", &t.control);
    gb.elevation = .raised;
    const custom = core.Theme{
        .bg = .black,        .fg = .cyan,    .accent = .yellow, .danger = .red,
        .hover = .white,     .border = .magenta, .bevel_light = .white, .bevel_dark = .black,
    };
    const d = gb.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    gb.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(testing.allocator, d.w, d.h);
    defer s.deinit(testing.allocator);
    s.theme = &custom;
    gb.control.render(&s);
    const right = s.w - 1;
    const bottom = s.h - 1;
    // every edge = border token (magenta), incl. the once-invisible bottom/right — NOT bevel_light/dark
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // ┌ tl
    try testing.expectEqual(core.Color.magenta, s.at(0, 1).fg); // left edge
    try testing.expectEqual(core.Color.magenta, s.at(right, bottom).fg); // ┘ br (was bevel_dark → invisible)
    try testing.expectEqual(core.Color.magenta, s.at(1, bottom).fg); // bottom edge
    try testing.expectEqual(core.Color.cyan, s.at(2, 0).fg); // the title 'T' still inks fg, not a frame edge
}

// ── S6: native pixel paint — the etched frame + notched title (rendering Projection 2) ─────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,    .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan,  .border = .green, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color) Rgba {
    return palette[paletteIndex(col, false)];
}
fn paintGroupNative(gb: *GroupBox, ps: *PixelSurface, w: u16, h: u16) void {
    gb.native_paint = true;
    gb.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    gb.control.paint(&painter, gb.control.rect, &native_test_theme);
}

test "GroupBox native paint: an ETCHED groove frame is drawn (the defining feature) + the title is inked" {
    var t = TextBlock.init("x");
    var gb = GroupBox.init("Opts", &t.control);
    var ps = try PixelSurface.init(testing.allocator, 64, 40);
    defer ps.deinit(testing.allocator);
    paintGroupNative(&gb, &ps, 64, 40);
    const lit = rgbaOf(.cyan); // bevel_light
    const dark = rgbaOf(.red); // bevel_dark
    // The groove rides notch_y = line_h/2 down. etchedFrame: outer line dark top/left, inner inverts to lit.
    const notch_y: u32 = @as(u32, ps.metrics.line_height) / 2;
    try testing.expectEqual(dark, ps.get(0, notch_y)); // outer groove wall (dark) on the left edge
    try testing.expectEqual(lit, ps.get(1, notch_y + 1)); // inner groove wall (lit)
    try testing.expectEqual(lit, ps.get(63, 39)); // outer bottom-right = lit
    // The title is inked somewhere along the top row (fg = green), notched over the groove.
    const title = rgbaOf(.green);
    var found = false;
    var x: u32 = 0;
    while (x < 64 and !found) : (x += 1) {
        var y: u32 = 0;
        while (y < ps.metrics.line_height) : (y += 1) {
            if (ps.get(x, y) == title) { found = true; break; }
        }
    }
    try testing.expect(found);
}

test "GroupBox native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var t = TextBlock.init("x");
    var gb = GroupBox.init("T", &t.control);
    var ps = try PixelSurface.init(testing.allocator, 64, 40);
    defer ps.deinit(testing.allocator);
    gb.native_paint = true;
    gb.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 40 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!gb.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 40 });
    gb.control.paint(&painter, gb.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "GroupBox native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("body");
    var gb = GroupBox.init("Title", &t.control);
    var s = try layoutAndRender(&gb, testing.allocator, .{ .w = 30, .h = 5 });
    defer s.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌")); // frame unchanged
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "T")); // title still notched into the top edge
}
