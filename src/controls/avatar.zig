//! `Avatar` — initials in a small bordered/inverted cell. Cell projection: 1–2 chars in an
//! inverted cell (bg/fg swapped — the "filled circle" affordance on a cell grid). In unicode/cp437
//! mode we wrap in `[` `]` brackets for a slight elevation cue; in ascii7 the same brackets serve.
//!
//! **Layout**: `[AB]` = 4 cells wide (bracket + 1–2 initials + bracket); h = 1 cell.
//! **Colors**: the initials ink the theme `bg` color (inverted); the brackets/background cell inks
//!   the theme `accent` — so it reads as a colored avatar chip. Caller can override via `fg`.
//! **Semantic face**: `role = .label`. No native widget — composite cell only.
//! **Design call**: we limit to 2 initials max (truncated silently); longer strings render clipped.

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

pub const Avatar = struct {
    control: Control,
    /// The initials to display (1–2 chars; longer strings are silently clipped to 2).
    initials: []const u8,
    /// Per-instance background/fill color. `.default` ⇒ theme `accent`.
    fg: Color = .default,
    /// Backend-selection opt-in (mirrors `Button.native_paint`, S4). When `true` AND the theme is pixel-
    /// capable, the native `paint` body draws a filled square/disc face (accent-filled) with the initials
    /// centered in the bg color. `false` (default) ⇒ the cell `render` / CellAdapter blit. The CELL path is
    /// UNTOUCHED; S7 generalizes the per-control bool into a per-surface policy.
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

    pub fn init(initials: []const u8) Avatar {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = initials },
            .initials = initials,
        };
    }

    /// The visible initials string: at most 2 bytes (ASCII path — initials are typically A–Z).
    /// Design call: we take byte-level slicing and let the render clip; this is fine for ASCII
    /// initials. Callers with multi-byte initials get clipped at the render boundary, which is
    /// safe (drawText clips at `end`).
    fn visibleInitials(self: *const Avatar) []const u8 {
        if (self.initials.len <= 2) return self.initials;
        return self.initials[0..2];
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Avatar = @fieldParentPtr("control", c);
        // "[" + initials (1–2 chars) + "]"
        const init_w: u16 = @min(@as(u16, @intCast(self.visibleInitials().len)), 2);
        const w: u16 = @min(1 +| init_w +| 1, avail.w); // "[" + initials + "]"
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Avatar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;

        // Fill color: caller override or the theme's accent (the "colored chip" identity).
        const fill: Color = if (self.fg != .default) self.fg else s.theme.color(.accent);
        // Inverted: text inks the surface background color so it reads as "light text on dark chip".
        const text_col: Color = s.theme.color(.bg);

        var x = render.drawText(s, r.x, r.y, end, "[", fill);
        x = render.drawText(s, x, r.y, end, self.visibleInitials(), text_col);
        _ = render.drawText(s, x, r.y, end, "]", fill);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const Avatar, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — a native avatar chip). DEFINING feature: a filled
    /// disc face (accent or the per-instance override) with the initials centered in the bg color, drawn
    /// via `fillCircle`. Falls back (no-op) when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Avatar = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // The face fill: the per-instance override wins, else the theme accent (the "colored chip" identity).
        const fill_color: Color = if (self.fg != .default) self.fg else theme.color(.accent);
        const fill_rgba = painter.resolveColor(fill_color, true);
        const text_rgba = painter.resolveColor(theme.color(.bg), false); // inverted: initials in bg color
        _ = m; // bevel metrics unused — disc has no bevel frame

        // 1) The filled disc face — a true circle inscribed in the control rect, via fillCircle.
        const cx = r.x +| r.w / 2;
        const cy = r.y +| r.h / 2;
        const radius = @min(r.w, r.h) / 2;
        // First flood the bounding square with bg so corners outside the disc are cleared.
        painter.fillRect(r, painter.resolveColor(theme.color(.bg), true));
        painter.fillCircle(cx, cy, radius, fill_rgba);

        // 2) The initials, centered within the disc, in the bg color.
        const initials = self.visibleInitials();
        const ch = @as(u32, painter.ps.metrics.line_height);
        const text_w = @as(u32, painter.ps.metrics.textWidth(null, initials));
        const off_x: u32 = if (r.w > text_w) (r.w - text_w) / 2 else 0;
        const off_y: u32 = if (r.h > ch) (r.h - ch) / 2 else 0;
        painter.drawText(r.x +| off_x, r.y +| off_y, initials, text_rgba, fill_rgba);
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Avatar: measure — 1 initial: width = 3" {
    var a = Avatar.init("A");
    const d = a.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d.w); // "[" + "A" + "]"
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Avatar: measure — 2 initials: width = 4" {
    var a = Avatar.init("AB");
    const d = a.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w); // "[" + "AB" + "]"
}

test "Avatar: measure — >2 initials clipped to 2, width = 4" {
    var a = Avatar.init("ABC");
    const d = a.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w); // visibleInitials = "AB"
}

test "Avatar: measure — zero height returns zero size" {
    var a = Avatar.init("AB");
    const d = a.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Avatar: render — brackets in accent, initials in bg (inverted chip)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = Avatar.init("JD");
    _ = a.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    a.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    a.control.render(&s);
    // Default theme: accent = yellow, bg = black
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // bracket = accent
    try testing.expectEqualStrings("J", s.at(1, 0).glyph());
    try testing.expectEqual(core.Color.black, s.at(1, 0).fg); // initials = bg (inverted)
    try testing.expectEqualStrings("D", s.at(2, 0).glyph());
    try testing.expectEqualStrings("]", s.at(3, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(3, 0).fg); // bracket = accent
}

test "Avatar: explicit fg override replaces accent for brackets" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = Avatar.init("SC");
    a.fg = .cyan; // explicit fill override
    _ = a.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    a.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    a.control.render(&s);
    try testing.expectEqual(core.Color.cyan, s.at(0, 0).fg); // bracket uses explicit fill
}

test "Avatar: role = .label, widget = null, name = initials" {
    const a = Avatar.init("JS");
    try testing.expectEqual(core.Role.label, a.control.role);
    try testing.expect(a.control.vtable.widget == null);
    try testing.expectEqualStrings("JS", a.control.name);
}

test "Avatar: children returns empty slice" {
    var a = Avatar.init("AB");
    const ch = a.control.vtable.children(&a.control);
    try testing.expectEqual(@as(usize, 0), ch.len);
}

// ── S9: native pixel paint — Avatar (a filled square face + centered initials) ──────────────────────
//
// PRIMITIVE GAP: a true disc would need a circle primitive (none exists in PixelPainter — only fillRect/
// frames/text/focusRing). The honest approximation is a filled SQUARE face; the rounded look is deferred.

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

test "Avatar native paint: a filled accent disc face + the initials inked (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 48);
    defer ps.deinit(testing.allocator);
    var a = Avatar.init("JD");
    a.native_paint = true;
    a.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 48 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 48 });
    a.control.paint(&painter, a.control.rect, &native_test_theme);

    // The disc face is filled with the accent (yellow). Sample inside the disc, below the initials band
    // (y=35 is past the [16,32) glyph band): (10,35) is ~18px from the centre (24,24), inside radius 24.
    const accent_bg = rgbaOf(.yellow, true);
    try testing.expectEqual(accent_bg, ps.get(10, 35)); // interior disc fill
    // The disc is round: a far corner pixel is OUTSIDE the disc → bg, not accent.
    try testing.expectEqual(rgbaOf(.black, true), ps.get(1, 1)); // corner outside the disc → bg
    // The initials ink the bg color (inverted). Scan the central band for a bg-colored ink pixel.
    const initials_ink = rgbaOf(.black, false);
    var found = false;
    var y: u32 = 16;
    while (y < 32 and !found) : (y += 1) {
        var x: u32 = 12;
        while (x < 36) : (x += 1) {
            if (ps.get(x, y) == initials_ink) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found); // the initials are inked on the face
}

test "Avatar native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 48);
    defer ps.deinit(testing.allocator);
    var a = Avatar.init("JD");
    a.native_paint = true;
    a.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 48 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .blue, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!a.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 48 });
    a.control.paint(&painter, a.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Avatar native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = Avatar.init("JD"); // native_paint = false (default)
    _ = a.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    a.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    a.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph()); // bracket chrome unperturbed
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // bracket = accent
    try testing.expectEqualStrings("J", s.at(1, 0).glyph()); // initials unperturbed
    try testing.expectEqual(core.Color.black, s.at(1, 0).fg); // initials = bg (inverted)
}
