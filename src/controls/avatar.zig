//! `Avatar` — initials in a small bordered/inverted cell. Cell projection: 1–2 chars in an
//! inverted cell (bg/fg swapped — the "filled circle" affordance on a cell grid). In unicode/cp437
//! mode we wrap in `[` `]` brackets for a slight elevation cue; in ascii7 the same brackets serve.
//!
//! **Layout**: cell: `[AB]` = 4 cells wide (bracket + 1–2 initials + bracket); h = 1 cell. Pixel: the
//!   initials' text width + `2·fieldInset`, one `nativeControlH` row tall.
//! **Colors**: the chip (the cell brackets and fill, the pixel disc) is `style.bg`, else the theme `accent`; the initials
//!   are `style.fg`, else the theme `bg` (inverted) — so it reads as a colored avatar chip. Same in both projections.
//! **Semantic face**: `role = .label`. No native widget — composite cell only.
//! **Design call**: we limit to 2 initials max (truncated silently); longer strings render clipped.

const std = @import("std");
const core = @import("../core/core.zig");
const text = @import("../text/text.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell only
        .native = .owner_draw,
        .paints_own_bg = true, // the disc takes `style.bg`; the corners keep the parent's background
    };

    pub fn init(initials: []const u8) Avatar {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = initials },
            .initials = initials,
        };
    }

    /// The visible initials: the first two grapheme clusters (a cluster is never cut mid-scalar).
    fn visibleInitials(self: *const Avatar) []const u8 {
        var it = text.GraphemeIterator.init(self.initials);
        var end: usize = 0;
        var n: u8 = 0;
        while (n < 2) : (n += 1) {
            const cl = it.next() orelse break;
            end += cl.bytes.len;
        }
        return self.initials[0..end];
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Avatar = @fieldParentPtr("control", c);
        // Cell: "[" + initials (1–2 chars) + "]". Pixel: the initials' pixel width plus the field inset
        // each side (the brackets have no glyph there), one native control row tall.
        const tw: u16 = ctx.textWidth(self.visibleInitials());
        const w: u16 = @min(if (ctx.pixel != null) tw +| 2 *| ctx.fieldInset() else tw +| 2, avail.w);
        return .{ .w = w, .h = ctx.nativeControlH(avail.h) };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Avatar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;

        // Fill color: `style.bg` or the theme's accent (the "colored chip" identity).
        const fill: Color = c.style.bg orelse s.theme.color(.accent);
        // Inverted: text inks the surface background color so it reads as "light text on dark chip"; a style names the ink
        // (`style.fg`, or the theme's `fg` when only `bg` is set: a styled `bg` is the chip, not the ink).
        const text_col: Color = if (c.style.hasColors()) s.theme.ink(.{}) else s.theme.color(.bg);

        var x = render.drawText(s, r.x, r.y, end, "[", fill);
        // The initials sit on the fill (bg ink over the chip colour); an unfilled cell would hide them.
        var it = text.GraphemeIterator.init(self.visibleInitials());
        while (it.next()) |cl| {
            if (x + cl.width > end) break;
            s.putCluster(x, r.y, cl.bytes, cl.width, text_col, fill);
            x +|= cl.width;
        }
        _ = render.drawText(s, x, r.y, end, "]", fill);
    }

    /// Pixel-paint vtable body (rendering Projection 2 — a native avatar chip). DEFINING feature: a filled
    /// disc face (accent or the per-instance override) with the initials centered in the bg color, drawn
    /// via `fillCircle`. Falls back (no-op) when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Avatar = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // The face fill: `style.bg`, else the theme accent (the "colored chip" identity).
        const fill_color: Color = c.style.bg orelse theme.color(.accent);
        const fill_rgba = painter.resolveColor(fill_color, true);
        const text_rgba = if (c.style.hasColors()) painter.contentInk(theme, .{}) else painter.ink(theme, .bg); // inverted: initials in bg color unless the style names an ink
        _ = m; // bevel metrics unused — disc has no bevel frame

        // 1) The filled disc face — a true circle inscribed in the control rect, via fillCircle.
        const cx = r.x +| r.w / 2;
        const cy = r.y +| r.h / 2;
        // fillCircle spans cx-radius..cx+radius inclusive (2r+1 px), so (side-1)/2 keeps the disc in the rect.
        const radius = (@min(r.w, r.h) -| 1) / 2;
        // First flood the bounding square with bg so corners outside the disc are cleared.
        // (With a `style.bg` the disc is that colour and the corners keep what the parent painted: `paints_own_bg`.)
        if (c.style.bg == null) painter.fillRect(r, painter.fill(theme, .bg));
        painter.fillCircle(cx, cy, radius, fill_rgba);

        // 2) The initials, centered within the disc, in the bg color.
        const initials = self.visibleInitials();
        const ch = @as(u32, painter.ps.metrics.line_height);
        const text_w = @as(u32, painter.ps.metrics.textWidth(initials));
        const off_x = pixel_surface.centerOffset(r.w, text_w);
        const off_y = pixel_surface.centerOffset(r.h, ch);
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

test "Avatar native: measure is textWidth + 2*fieldInset wide and nativeControlH tall; the initials paint inside the rect (01M970B8R)" {
    var a = Avatar.init("JD");
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = a.control.measure(.{ .w = 200, .h = 200 }, ctx);
    try testing.expectEqual(ctx.textWidth("JD") + 2 * ctx.fieldInset(), d.w);
    try testing.expectEqual(ctx.nativeControlH(200), d.h);
    try testing.expect(d.w > 4);
    a.control.arrange(.{ .x = 5, .y = 5, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, 80, 60);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 60 });
    var th = pxt.native_theme;
    th.bg = .white; // a non-zero ink, so an unpainted (0) pixel is distinguishable
    a.control.paint(&painter, a.control.rect, &th);
    const ink = pxt.rgbaOf(.white, false);
    var inside: usize = 0;
    var outside: usize = 0;
    var y: u16 = 0;
    while (y < 60) : (y += 1) {
        var x: u16 = 0;
        while (x < 80) : (x += 1) {
            if (ps.get(x, y) == 0) continue;
            const in = x >= 5 and x < 5 + d.w and y >= 5 and y < 5 + d.h;
            if (!in) outside += 1 else if (ps.get(x, y) == ink) inside += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), outside);
    try testing.expect(inside > 0);
}

test "Avatar: measure — zero height returns zero size" {
    var a = Avatar.init("AB");
    const d = a.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Avatar: render — brackets in accent, initials in bg (inverted chip)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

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
    try testing.expectEqual(core.Color.yellow, s.at(1, 0).bg); // ...on the accent fill, so they are visible
    try testing.expectEqualStrings("D", s.at(2, 0).glyph());
    try testing.expectEqualStrings("]", s.at(3, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(3, 0).fg); // bracket = accent
}

test "Avatar: style.bg is the chip in the cell render, style.fg the initials" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var a = Avatar.init("SC");
    a.control.style = .{ .bg = .cyan, .fg = .magenta };
    _ = a.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    a.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    a.control.render(&s);
    try testing.expectEqual(core.Color.cyan, s.at(0, 0).fg); // bracket takes style.bg
    try testing.expectEqual(core.Color.cyan, s.at(1, 0).bg); // the initials sit on it
    try testing.expectEqual(core.Color.magenta, s.at(1, 0).fg); // ...inked style.fg

    // bg alone: the initials do not vanish into the chip (the theme's fg, not the styled bg)
    a.control.style = .{ .bg = .cyan };
    var s2 = try Surface.init(testing.allocator, 20, 1);
    defer s2.deinit(testing.allocator);
    a.control.render(&s2);
    try testing.expectEqual(core.Color.cyan, s2.at(1, 0).bg);
    try testing.expect(s2.at(1, 0).fg != core.Color.cyan);
}

test "Avatar: role = .label, widget = null, name = initials" {
    const a = Avatar.init("JS");
    try testing.expectEqual(core.Role.label, a.control.role);
    try testing.expect(a.control.nativeWidget() == null);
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

test "Avatar native paint: a filled accent disc face + the initials inked (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 48);
    defer ps.deinit(testing.allocator);
    var a = Avatar.init("JD");
    a.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 48 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 48 });
    a.control.paint(&painter, a.control.rect, &pxt.native_theme);

    // The disc face is filled with the accent (yellow). Sample inside the disc, below the initials band
    // (y=35 is past the [16,32) glyph band): (10,35) is ~18px from the centre (24,24), inside radius 24.
    const accent_bg = pxt.rgbaOf(.yellow, true);
    try testing.expectEqual(accent_bg, ps.get(10, 35)); // interior disc fill
    // The disc is round: a far corner pixel is OUTSIDE the disc → bg, not accent.
    try testing.expectEqual(pxt.rgbaOf(.black, true), ps.get(1, 1)); // corner outside the disc → bg
    // The initials ink the bg color (inverted). Scan the central band for a bg-colored ink pixel.
    const initials_ink = pxt.rgbaOf(.black, false);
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

test "Avatar native paint: style.bg is the disc and style.fg the initials (the cell render's rule)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 48);
    defer ps.deinit(testing.allocator);
    var a = Avatar.init("JD");
    a.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 48 };
    a.control.style = .{ .bg = .cyan, .fg = .magenta };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 48 });
    a.control.paint(&painter, a.control.rect, &pxt.native_theme);
    try testing.expectEqual(pxt.rgbaOf(.cyan, true), ps.get(10, 35)); // the disc is style.bg, not the accent
    var ink = false;
    for (ps.pixels) |p| {
        if (p == pxt.rgbaOf(.magenta, false)) ink = true;
    }
    try testing.expect(ink); // the initials are style.fg
}

test "Avatar through paintNode: a styled Avatar stays a round disc, corner = the parent's bg, centre = style.bg" {
    var ps = try PixelSurface.init(testing.allocator, 48, 48);
    defer ps.deinit(testing.allocator);
    var adapter = try pixel_surface.CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    const parent_bg: Rgba = 0xFF445566; // what the parent painted behind the avatar
    for (ps.pixels[0 .. 48 * 48]) |*p| p.* = parent_bg;
    var a = Avatar.init("JD");
    a.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 48 };
    a.control.style = .{ .bg = .cyan };
    pixel_surface.paintControl(&a.control, &ps, &pxt.native_theme, &adapter);
    try testing.expectEqual(parent_bg, ps.get(1, 1)); // outside the disc: the surrounding background, not style.bg
    try testing.expectEqual(pxt.rgbaOf(.cyan, true), ps.get(10, 35)); // inside it: style.bg
}

test "Avatar native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 48);
    defer ps.deinit(testing.allocator);
    var a = Avatar.init("JD");
    a.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 48 };
    try testing.expect(!a.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 48 });
    a.control.paint(&painter, a.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Avatar native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var a = Avatar.init("JD");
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

test "Avatar: initials are the first two grapheme clusters, never half a scalar (01M970B92)" {
    const a = Avatar.init("A\u{c9}Z");
    const v = a.visibleInitials();
    try testing.expectEqualStrings("A\u{c9}", v);
    try testing.expect(std.unicode.utf8ValidateSlice(v));
    const one = Avatar.init("\u{c9}");
    try testing.expectEqualStrings("\u{c9}", one.visibleInitials());
}
