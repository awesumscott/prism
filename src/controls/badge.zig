//! `Badge` — a small inline count/status indicator. Renders short text in a themed accent-colored
//! pill/bracket: `(text)` in unicode/cp437, `[text]` in ascii7 (no curved brackets in 7-bit).
//! The text is typically a number ("3", "42") or a short status word ("NEW", "!").
//!
//! **Semantic face**: `role = .label`. No native widget — composite cell only.
//! **Layout**: `(` + text + `)` = text width + 2; height = 1 cell row.
//! **Colors**: bracket glyphs ink the theme's `accent`; the label text inks `accent` too (it's the
//! call-out color — the whole pill reads as a highlight). Callers may override via `fg`.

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

pub const Badge = struct {
    control: Control,
    /// The short text shown inside the badge (e.g. "3", "NEW", "!").
    text: []const u8,
    /// Per-instance color. `.default` ⇒ use the theme's `accent` token (the badge identity).
    fg: Color = .default,
    /// Backend-selection opt-in (mirrors `Button.native_paint`, S4). When `true` AND the theme is pixel-
    /// capable, the native `paint` body draws a filled accent PILL (the whole rect inked accent) with the
    /// count/text in the bg color. `false` (default) ⇒ the cell `render` / CellAdapter blit. The CELL path
    /// is UNTOUCHED; S7 generalizes the per-control bool into a per-surface policy.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite cell only
        .owner_draw = true,
    };

    pub fn init(text: []const u8) Badge {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = text },
            .text = text,
        };
    }

    /// Leading/trailing bracket glyphs depending on the glyph tier.
    /// Unicode/CP437: curved brackets `(` `)`. ASCII-7: square brackets `[` `]`.
    /// Design call: `(` `)` are available in ASCII-7 too, so we use them for consistency across
    /// all tiers — the "pill" look is achieved by the accent color, not special glyphs.
    fn brackets(_: *const Badge) struct { lead: []const u8, trail: []const u8 } {
        // Design call: use `(` `)` at all tiers — they are ASCII. The pill is the color, not glyphs.
        _ = glyphs.current(); // consult tier (reserved for future glyph variants)
        return .{ .lead = "(", .trail = ")" };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Badge = @fieldParentPtr("control", c);
        // "(" + text + ")" — 2 bracket cells + text width
        const w: u16 = @min(
            ctx.textWidth("(") +| ctx.textWidth(self.text) +| ctx.textWidth(")"),
            avail.w,
        );
        // Native: add bevel + control_pad so the bevel frame doesn't eat into the pill face.
        // Cell: line_height unchanged.
        return .{ .w = w, .h = ctx.nativeControlH(avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
        // Leaf — no children to arrange.
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Badge = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        // Badge color: per-instance override wins, else the theme accent (the call-out identity).
        const col: Color = if (self.fg != .default) self.fg else s.theme.color(.accent);
        const br = self.brackets();
        var x = render.drawText(s, r.x, r.y, end, br.lead, col);
        x = render.drawText(s, x, r.y, end, self.text, col);
        _ = render.drawText(s, x, r.y, end, br.trail, col);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const Badge, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — a native filled pill). DEFINING feature: the whole
    /// rect inked with the accent (or the per-instance override) as a solid PILL, the count/text drawn over
    /// it in the bg color. A thin raised bevel gives the pill a subtle edge. Falls back (no-op) when not
    /// engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Badge = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // The pill fill: the per-instance override wins, else the theme accent (the call-out identity).
        const fill_color: Color = if (self.fg != .default) self.fg else theme.color(.accent);
        const fill_rgba = painter.resolveColor(fill_color, true);
        const text_rgba = painter.resolveColor(theme.color(.bg), false);
        const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);

        // 1) The solid accent pill + a subtle raised edge.
        painter.fillRect(r, fill_rgba);
        painter.bevelFrame(r, lit_c, dark_c, m.bevel_width);

        // 2) The count/text over the pill in the bg color, inset by the bevel + pad.
        const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
        painter.drawText(r.x +| pad, r.y +| pad, self.text, text_rgba, fill_rgba);
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Badge: measure — brackets + text width" {
    var b = Badge.init("42");
    // "(" + "42" + ")" = 4 cells
    const d = b.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Badge: measure — zero height returns zero size" {
    var b = Badge.init("3");
    const d = b.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Badge: measure clamps to avail width" {
    var b = Badge.init("LONGTEXT");
    const d = b.control.measure(.{ .w = 4, .h = 5 }, core.layout.cell);
    try testing.expect(d.w <= 4);
}

test "Badge: render inks accent color by default" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var b = Badge.init("3");
    _ = b.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    b.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    // Default theme accent = yellow
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
    try testing.expectEqualStrings("(", s.at(0, 0).glyph());
    try testing.expectEqualStrings("3", s.at(1, 0).glyph());
    try testing.expectEqualStrings(")", s.at(2, 0).glyph());
}

test "Badge: explicit fg override wins over accent" {
    var b = Badge.init("!");
    b.fg = .red;
    _ = b.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    b.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    try testing.expectEqual(core.Color.red, s.at(0, 0).fg);
}

test "Badge: role = .label, widget = null, name = text" {
    const b = Badge.init("NEW");
    try testing.expectEqual(core.Role.label, b.control.role);
    try testing.expect(b.control.vtable.widget == null);
    try testing.expectEqualStrings("NEW", b.control.name);
}

test "Badge: children returns empty slice" {
    var b = Badge.init("0");
    const ch = b.control.vtable.children(&b.control);
    try testing.expectEqual(@as(usize, 0), ch.len);
}

// ── S9: native pixel paint — Badge (a filled accent pill, text in bg color) ─────────────────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "Badge native paint: a filled accent pill (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Badge.init("3");
    b.native_paint = true;
    b.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 24 });
    b.control.paint(&painter, b.control.rect, &native_test_theme);

    // The pill is filled with the accent (yellow). Sample the interior (past the bevel, clear of the text).
    const accent_bg = rgbaOf(.yellow, true);
    try testing.expectEqual(accent_bg, ps.get(30, 20)); // interior accent fill
    try testing.expectEqual(accent_bg, ps.get(40, 12)); // another interior sample
}

test "Badge native paint: an explicit fg override fills the pill with that color" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Badge.init("!");
    b.fg = .red; // override the accent fill
    b.native_paint = true;
    b.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 24 });
    b.control.paint(&painter, b.control.rect, &native_test_theme);
    try testing.expectEqual(rgbaOf(.red, true), ps.get(30, 20)); // pill filled with the override
}

test "Badge native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Badge.init("3");
    b.native_paint = true;
    b.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .blue, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!b.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 24 });
    b.control.paint(&painter, b.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Badge native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var b = Badge.init("3"); // native_paint = false (default)
    _ = b.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    b.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // accent ink unperturbed
    try testing.expectEqualStrings("(", s.at(0, 0).glyph()); // bracket chrome unperturbed
    try testing.expectEqualStrings("3", s.at(1, 0).glyph());
}
