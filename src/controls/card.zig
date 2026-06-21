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
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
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
