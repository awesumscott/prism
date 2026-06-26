//! `Card` — a bordered container with an optional header/title row + a single content child + padding.
//! Like a themed GroupBox but with a visual "card" affordance: a box-drawing frame, an optional
//! title row at the top of the interior, and one cell of padding on each side of the content.
//! Uses the `.raised` bevel by default so the card reads as elevated (like a material-design card).
//!
//! **Semantic face**: `role = .group`, `name = title` (if set). No native widget — composite cell only.
//! **Layout**:
//!   - Outer: 1-cell box-drawing border on all four sides.
//!   - Inner: if `title` is non-empty, one title row; then the content child below it.
//!   - The inner padding shrinks the content region by 1 on each side (same as GroupBox).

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

pub const Card = struct {
    const Glyphs = struct { tl: []const u8, tr: []const u8, bl: []const u8, br: []const u8, h: []const u8, v: []const u8 };
    const unicode_g: Glyphs = .{ .tl = "┌", .tr = "┐", .bl = "└", .br = "┘", .h = "─", .v = "│" };
    const ascii_g: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "-", .v = "|" };

    control: Control,
    /// The single content child inside the card.
    child: *Control,
    /// Optional title shown in the first interior row (empty string = no title row).
    title: []const u8 = "",
    /// Per-instance border/title color. `.default` ⇒ use the theme's border/fg tokens.
    fg: Color = .default,
    /// Bevel affordance. Default `.raised` — cards are designed to "pop" from the background.
    elevation: core.Elevation = .raised,
    // Frame inset in layout units, resolved in measure, reused in arrange.
    inset_w: u16 = 1,
    inset_h: u16 = 1,
    /// Backend-selection opt-in (the S6 dual-mode, mirroring `Button.native_paint`). When `true` AND the
    /// active theme is pixel-capable (`Theme.pixel != null`), this Card draws its raised PANEL SURFACE
    /// natively via `paintFn` (a filled, beveled container — the "plain filled/raised container surface" of
    /// the S6 scope) instead of CellAdapter rasterization. The CELL `render` path is UNTOUCHED. The content
    /// child is NOT painted here (dispatcher descent — see `paintFn`).
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite cell only; no native mapping. `owner_draw` ⇒ the native (USER32)
        // backend paints it via the cell→DIB fallback (its frame + title + child rasterized to pixels)
        // instead of leaving it blank.
        .owner_draw = true,
    };

    pub fn init(title: []const u8, child: *Control) Card {
        return .{
            .control = .{ .vtable = &vtable, .role = .group, .name = title },
            .child = child,
            .title = title,
        };
    }

    fn currentGlyphs() Glyphs {
        return switch (glyphs.current()) {
            .unicode, .cp437 => unicode_g,
            .ascii7 => ascii_g,
        };
    }

    /// Extra interior rows consumed by the title (0 or 1).
    fn titleRows(self: *const Card) u16 {
        return if (self.title.len == 0) 0 else 1;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Card = @fieldParentPtr("control", c);
        self.inset_w = ctx.textWidth("│");
        self.inset_h = ctx.line_height;
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const title_h: u16 = self.titleRows() *| self.inset_h;
        // Inner available: subtract border (dw×dh) + title row
        const inner_avail = Size{
            .w = if (avail.w > dw) avail.w - dw else 0,
            .h = if (avail.h > dh +| title_h) avail.h - dh -| title_h else 0,
        };
        const cd = self.child.measure(inner_avail, ctx);
        // Width must accommodate the title text too (2-cell lead-in + title + 2-cell trail)
        const title_w: u16 = if (self.title.len == 0) 0 else ctx.textWidth(self.title) +| dw;
        const content_w = @max(cd.w, title_w);
        return .{
            .w = @min(content_w +| dw, avail.w),
            .h = @min(cd.h +| dh +| title_h, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Card = @fieldParentPtr("control", c);
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const title_h: u16 = self.titleRows() *| self.inset_h;
        const inner = Rect{
            .x = final.x +| self.inset_w,
            .y = final.y +| self.inset_h +| title_h,
            .w = if (final.w > dw) final.w - dw else 0,
            .h = if (final.h > dh +| title_h) final.h - dh -| title_h else 0,
        };
        self.child.arrange(inner);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Card = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w < 2 or r.h < 2) {
            self.child.render(s);
            return;
        }
        const right = r.x + r.w - 1;
        const bottom = r.y + r.h - 1;
        const g = currentGlyphs();

        // Resolve border/title colors (same as Border/GroupBox). Cell/ASCII projection: the whole frame
        // inks in ONE uniform color — the `border` token (the `.flat` identity). A top/left-lit vs
        // bottom/right-shadowed box reads as a bug in ASCII and the shadow edge vanished on a black bg.
        // Elevation light/dark is reserved for a future pixel-native renderer.
        const explicit = self.fg != .default;
        const edge: Color = if (explicit) self.fg else s.theme.color(.border);
        const lit = edge;
        const shadow = edge;
        const title_col: Color = if (explicit) self.fg else s.theme.color(.fg);
        const border_col: Color = if (explicit) self.fg else s.theme.color(.border);

        // Top edge: corners + horizontal line
        _ = render.drawText(s, r.x, r.y, r.x + 1, g.tl, lit);
        var x: u16 = r.x + 1;
        while (x < right) : (x += 1) {
            _ = render.drawText(s, x, r.y, x + 1, g.h, lit);
        }
        _ = render.drawText(s, right, r.y, right + 1, g.tr, lit);

        // Bottom edge
        _ = render.drawText(s, r.x, bottom, r.x + 1, g.bl, shadow);
        x = r.x + 1;
        while (x < right) : (x += 1) {
            _ = render.drawText(s, x, bottom, x + 1, g.h, shadow);
        }
        _ = render.drawText(s, right, bottom, right + 1, g.br, shadow);

        // Left and right edges
        var row: u16 = r.y + 1;
        while (row < bottom) : (row += 1) {
            _ = render.drawText(s, r.x, row, r.x + 1, g.v, border_col);
            _ = render.drawText(s, right, row, right + 1, g.v, border_col);
        }

        // Optional title row (one row below the top border)
        if (self.title.len > 0 and r.h >= 3) {
            const title_y = r.y + 1;
            const title_x = r.x + 1;
            const title_end = right;
            _ = render.drawText(s, title_x, title_y, title_end, self.title, title_col);
        }

        // Content child
        self.child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Card = @fieldParentPtr("control", c);
        // Return a pointer to the single-child slot (we cast to mutable via @constCast for the slice)
        const self_mut: *Card = @constCast(self);
        return @as(*[1]*Control, @ptrCast(&self_mut.child))[0..1];
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel theme;
    /// a cell-only theme NEVER engages (the self-red-team crash case closes here before any pixel primitive).
    pub fn paintEngages(self: *const Card, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (Projection 2) — the raised PANEL surface: a filled face inside a raised (or
    /// `.recessed`/`.flat`) beveled frame, with the optional title inked at the top of the interior. The
    /// "plain filled/raised container surface" of the S6 scope (USER32 `Static`-frame / a material card).
    /// The content child is descended by the dispatcher, not painted here.
    ///
    /// CHILD DESCENT: this paints ONLY the surface + frame + title, NOT `self.child` (the pixel dispatcher
    /// owns child descent). The cell `render` descends the child itself; the pixel dispatcher (`paintNode`)
    /// now recurses for a mixed native/cell subtree — after this paints, the child paints native or
    /// cell-rasterizes at its arranged rect, clipped inside this card.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Card = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        if (!self.paintEngages(theme)) return; // cell-only / opt-out ⇒ CellAdapter fallback owns it

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;
        const m = theme.pixel.?;

        // 1) Fill the panel face with the theme bg (the raised surface the children sit on).
        const face = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, face);

        // 2) The frame. An explicit fg override forces a single-color frame; otherwise the theme resolves
        //    lit/shadow for the card's elevation (default `.raised` ⇒ convex; `.flat` ⇒ the plain border).
        if (self.fg != .default) {
            const edge = painter.resolveColor(self.fg, false);
            painter.bevelFrame(r, edge, edge, m.bevel_width);
        } else {
            const bv = theme.bevel(self.elevation);
            const edge_tl = painter.resolveColor(bv.light, false);
            const edge_br = painter.resolveColor(bv.dark, false);
            painter.bevelFrame(r, edge_tl, edge_br, m.bevel_width);
        }

        // 3) The optional title, inked just inside the top-left of the face (in fg, or the override).
        if (self.title.len != 0) {
            const title_col = if (self.fg != .default) self.fg else theme.color(.fg);
            const title_rgba = painter.resolveColor(title_col, false);
            const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
            painter.drawText(r.x +| pad, r.y +| pad, self.title, title_rgba, face);
        }
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

test "Card: measure — border + title + content height" {
    var tb = TextBlock.init("body");
    var card = Card.init("Header", &tb.control);
    // Expected: 2 (top+bottom border) + 1 (title row) + 1 (content h=1) = 4
    const d = card.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.h);
}

test "Card: measure — no title: border + content height" {
    var tb = TextBlock.init("body");
    var card = Card.init("", &tb.control);
    // Expected: 2 (border) + 1 (content) = 3
    const d = card.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d.h);
}

test "Card: children returns the content child" {
    var tb = TextBlock.init("body");
    var card = Card.init("T", &tb.control);
    const ch = card.control.vtable.children(&card.control);
    try testing.expectEqual(@as(usize, 1), ch.len);
    try testing.expectEqual(&tb.control, ch[0]);
}

test "Card: arrange places child below border + title row" {
    var tb = TextBlock.init("body");
    var card = Card.init("Title", &tb.control);
    _ = card.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    card.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // child should be arranged at y=2 (border row 0 + title row 1, content starts at 2)
    try testing.expectEqual(@as(u16, 2), tb.control.rect.y);
    try testing.expectEqual(@as(u16, 1), tb.control.rect.x);
}

test "Card: arrange places child at y=1 when no title" {
    var tb = TextBlock.init("body");
    var card = Card.init("", &tb.control);
    _ = card.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    card.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 1), tb.control.rect.y);
}

test "Card: render draws corners and title in ascii7" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var tb = TextBlock.init("body");
    var card = Card.init("Hi", &tb.control);
    // Flat elevation for predictable corner color
    card.elevation = .flat;
    _ = card.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    card.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    card.control.render(&s);
    try testing.expectEqualStrings("+", s.at(0, 0).glyph()); // top-left corner
    try testing.expectEqualStrings("-", s.at(1, 0).glyph()); // top edge
    try testing.expectEqualStrings("H", s.at(1, 1).glyph()); // title at (x=1, y=1)
    try testing.expectEqualStrings("i", s.at(2, 1).glyph());
    try testing.expectEqualStrings("|", s.at(0, 1).glyph()); // left edge
}

test "Card: role = .group, widget = null" {
    var tb = TextBlock.init("x");
    const card = Card.init("T", &tb.control);
    try testing.expectEqual(core.Role.group, card.control.role);
    try testing.expect(card.control.vtable.widget == null);
}

test "Card: name is set to the title" {
    var tb = TextBlock.init("x");
    const card = Card.init("MyCard", &tb.control);
    try testing.expectEqualStrings("MyCard", card.control.name);
}

// ── S6: native pixel paint — the raised filled panel surface (rendering Projection 2) ──────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .blue,     .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan,  .border = .green, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color) Rgba {
    return palette[paletteIndex(col, false)];
}
fn rgbaBgOf(col: Color) Rgba {
    return palette[paletteIndex(col, true)];
}
fn paintCardNative(card: *Card, ps: *PixelSurface, w: u16, h: u16) void {
    card.native_paint = true;
    card.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    card.control.paint(&painter, card.control.rect, &native_test_theme);
}

test "Card native paint: a filled raised PANEL surface — bg face + raised bevel frame (the defining feature)" {
    var tb = TextBlock.init("x");
    var card = Card.init("", &tb.control); // elevation = .raised (default)
    var ps = try PixelSurface.init(testing.allocator, 48, 32);
    defer ps.deinit(testing.allocator);
    paintCardNative(&card, &ps, 48, 32);
    // Raised bevel: top/left lit (cyan), bottom/right shadow (red).
    try testing.expectEqual(rgbaOf(.cyan), ps.get(0, 0));
    try testing.expectEqual(rgbaOf(.red), ps.get(47, 31));
    // The interior face is filled with the theme bg (blue) — a plain filled surface.
    try testing.expectEqual(rgbaBgOf(.blue), ps.get(24, 16));
}

test "Card native paint: the optional title is inked over the face" {
    var tb = TextBlock.init("x");
    var card = Card.init("Hdr", &tb.control);
    var ps = try PixelSurface.init(testing.allocator, 64, 32);
    defer ps.deinit(testing.allocator);
    paintCardNative(&card, &ps, 64, 32);
    const title = rgbaOf(.green); // fg
    var found = false;
    var y: u32 = 0;
    while (y < 20 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 40) : (x += 1) {
            if (ps.get(x, y) == title) { found = true; break; }
        }
    }
    try testing.expect(found);
}

test "Card native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var tb = TextBlock.init("x");
    var card = Card.init("T", &tb.control);
    var ps = try PixelSurface.init(testing.allocator, 48, 32);
    defer ps.deinit(testing.allocator);
    card.native_paint = true;
    card.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 32 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!card.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 32 });
    card.control.paint(&painter, card.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Card native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    glyphs.force(.unicode);
    defer glyphs.mode = .auto;
    var tb = TextBlock.init("body");
    var card = Card.init("Hdr", &tb.control);
    const d = card.control.measure(.{ .w = 30, .h = 8 }, core.layout.cell);
    card.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(testing.allocator, d.w, d.h);
    defer s.deinit(testing.allocator);
    card.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌")); // frame corner unchanged
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "H")); // title row in the interior unchanged
}
