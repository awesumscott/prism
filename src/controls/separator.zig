//! `Separator` — a 1-cell horizontal (or vertical) divider line drawn with box-drawing glyphs
//! (WPF Separator / GtkSeparator / NSBox divider). Uses the theme `border` color. Not focusable.
//! role = `.region`.
//!
//! **Cell render**: horizontal draws `─` (U+2500, or `-` on ascii7) across its full width;
//! vertical draws `│` (U+2502, or `|`) down its full height, one column wide.
//!
//! **Native mapping**: no native widget — a separator is purely visual chrome; `widget` is null.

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
const Theme = core.Theme;
const glyphs = core.glyphs;

pub const Orientation = @import("panels/stack_panel.zig").Orientation;

pub const Separator = struct {
    control: Control,
    orientation: Orientation = .horizontal,
    /// Backend-selection opt-in (the dual-mode seam, mirroring `Button.native_paint`). When `true` AND the
    /// active theme is pixel-capable (`Theme.pixel != null`), `paintFn` draws the separator's DEFINING native
    /// look — an etched engraved RULE (a dark line with a lit line beside it, the USER32 `EDGE_ETCHED`
    /// groove). `false` (default) keeps the cell glyph render; the CELL path is UNTOUCHED. S7 generalizes
    /// the per-control bool into a per-surface policy.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — no native widget (purely visual)
        .owner_draw = true,
    };

    pub fn init() Separator {
        return .{ .control = .{ .vtable = &vtable, .role = .region } };
    }

    pub fn initOriented(o: Orientation) Separator {
        return .{ .control = .{ .vtable = &vtable, .role = .region }, .orientation = o };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Separator = @fieldParentPtr("control", c);
        return switch (self.orientation) {
            .horizontal => .{
                .w = avail.w,
                .h = if (avail.h == 0) 0 else ctx.line_height,
            },
            .vertical => .{
                .w = 1,
                .h = avail.h,
            },
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Separator = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const col = s.theme.color(.border);
        const tier = glyphs.current();
        switch (self.orientation) {
            .horizontal => {
                const glyph: []const u8 = switch (tier) {
                    .ascii7 => "-",
                    .cp437, .unicode => "\xe2\x94\x80", // U+2500 ─
                };
                var x = r.x;
                const x_end = r.x +| r.w;
                while (x < x_end) : (x += 1) {
                    _ = render.drawText(s, x, r.y, x + 1, glyph, col);
                }
            },
            .vertical => {
                const glyph: []const u8 = switch (tier) {
                    .ascii7 => "|",
                    .cp437, .unicode => "\xe2\x94\x82", // U+2502 │
                };
                var y = r.y;
                const y_end = r.y +| r.h;
                while (y < y_end) : (y += 1) {
                    _ = render.drawText(s, r.x, y, r.x + 1, glyph, col);
                }
            },
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case before any pixel primitive).
    pub fn paintEngages(self: *const Separator, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2). DEFINING feature: an ETCHED engraved RULE — the
    /// USER32 `EDGE_ETCHED` groove reduced to a single line. A separator is only 1 unit thick, so an
    /// `etchedFrame` would degenerate; instead the two 1px groove walls are drawn directly with `fillRect`:
    /// horizontal = a dark line with a lit line just below it (the engraved trough running across the width);
    /// vertical = the transpose (dark column + a lit column to its right). No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Separator = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        if (!self.paintEngages(theme)) return; // cell-only / opt-out ⇒ CellAdapter fallback owns it

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // The etched groove walls: a shadow (dark) line traced by a lit (light) line — the engraved look.
        const dark = painter.resolveColor(theme.color(.bevel_dark), false);
        const lit = painter.resolveColor(theme.color(.bevel_light), false);
        switch (self.orientation) {
            .horizontal => {
                // Center the 2px groove in the band; dark line on top, lit line just below it.
                const cy = r.y +| (r.h -| 2) / 2;
                painter.fillRect(.{ .x = r.x, .y = cy, .w = r.w, .h = 1 }, dark);
                painter.fillRect(.{ .x = r.x, .y = cy +| 1, .w = r.w, .h = 1 }, lit);
            },
            .vertical => {
                // Center the 2px groove in the column; dark line on the left, lit line to its right.
                const cx = r.x +| (r.w -| 2) / 2;
                painter.fillRect(.{ .x = cx, .y = r.y, .w = 1, .h = r.h }, dark);
                painter.fillRect(.{ .x = cx +| 1, .y = r.y, .w = 1, .h = r.h }, lit);
            },
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Separator(horizontal): measures full width × 1 row" {
    var sep = Separator.init();
    const d = sep.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 20), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Separator(vertical): measures 1 col × full height" {
    var sep = Separator.initOriented(.vertical);
    const d = sep.control.measure(.{ .w = 10, .h = 8 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.w);
    try testing.expectEqual(@as(u16, 8), d.h);
}

test "Separator: avail h=0 → zero height (horizontal)" {
    var sep = Separator.init();
    const d = sep.control.measure(.{ .w = 20, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Separator: not focusable (on_key is null), no native widget" {
    const sep = Separator.init();
    try testing.expect(sep.control.on_key == null);
    try testing.expect(sep.control.vtable.widget == null);
}

test "Separator(horizontal): renders a line glyph in border color across its width" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var sep = Separator.init();
    _ = sep.control.measure(.{ .w = 5, .h = 1 }, core.layout.cell);
    sep.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 1 });
    var s = try Surface.init(testing.allocator, 5, 1);
    defer s.deinit(testing.allocator);
    sep.control.render(&s);
    const border_col = s.theme.color(.border);
    var x: u16 = 0;
    while (x < 5) : (x += 1) {
        try testing.expectEqual(border_col, s.at(x, 0).fg);
    }
    // Not blank — carries a drawing glyph.
    try testing.expect(!std.mem.eql(u8, s.at(0, 0).glyph(), " "));
}

test "Separator(vertical): renders a vertical glyph down its column" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var sep = Separator.initOriented(.vertical);
    _ = sep.control.measure(.{ .w = 1, .h = 4 }, core.layout.cell);
    sep.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 4 });
    var s = try Surface.init(testing.allocator, 1, 4);
    defer s.deinit(testing.allocator);
    sep.control.render(&s);
    const border_col = s.theme.color(.border);
    var y: u16 = 0;
    while (y < 4) : (y += 1) {
        try testing.expectEqual(border_col, s.at(0, y).fg);
        try testing.expect(!std.mem.eql(u8, s.at(0, y).glyph(), " "));
    }
}

test "Separator(ascii7 tier): uses '-' and '|' rather than box-drawing glyphs" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sep_h = Separator.init();
    _ = sep_h.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    sep_h.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var sh = try Surface.init(testing.allocator, 3, 1);
    defer sh.deinit(testing.allocator);
    sep_h.control.render(&sh);
    try testing.expectEqualStrings("-", sh.at(0, 0).glyph());

    var sep_v = Separator.initOriented(.vertical);
    _ = sep_v.control.measure(.{ .w = 1, .h = 2 }, core.layout.cell);
    sep_v.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 2 });
    var sv = try Surface.init(testing.allocator, 1, 2);
    defer sv.deinit(testing.allocator);
    sep_v.control.render(&sv);
    try testing.expectEqualStrings("|", sv.at(0, 0).glyph());
}

// ── native pixel paint — the etched engraved rule (rendering Projection 2) ──────────────────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;
const Color = core.Color;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "Separator native paint: a horizontal etched rule — a dark groove wall traced by a lit one" {
    var sep = Separator.init(); // horizontal
    sep.native_paint = true;
    sep.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 8 };
    var ps = try PixelSurface.init(testing.allocator, 32, 8);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 32, .h = 8 });
    sep.control.paint(&painter, sep.control.rect, &native_test_theme);

    const dark = rgbaOf(.red, false); // bevel_dark (the shadow groove wall)
    const lit = rgbaOf(.cyan, false); // bevel_light (the lit groove wall)
    // The 2px groove is centered: dark line, lit line directly below it.
    const cy: u32 = (8 - 2) / 2; // = 3
    try testing.expectEqual(dark, ps.get(0, cy)); // dark wall spans the width
    try testing.expectEqual(dark, ps.get(20, cy));
    try testing.expectEqual(lit, ps.get(0, cy + 1)); // lit wall just below
    try testing.expectEqual(lit, ps.get(20, cy + 1));
}

test "Separator native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var sep = Separator.init();
    sep.native_paint = true;
    sep.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 8 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .blue, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!sep.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 32, 8);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 32, .h = 8 });
    sep.control.paint(&painter, sep.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Separator native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;
    var sep = Separator.init(); // native_paint = false (default)
    _ = sep.control.measure(.{ .w = 5, .h = 1 }, core.layout.cell);
    sep.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 1 });
    var s = try Surface.init(testing.allocator, 5, 1);
    defer s.deinit(testing.allocator);
    sep.control.render(&s);
    try testing.expectEqual(s.theme.color(.border), s.at(0, 0).fg); // cell line still inks border token
    try testing.expect(!std.mem.eql(u8, s.at(0, 0).glyph(), " ")); // and carries a drawing glyph
}
