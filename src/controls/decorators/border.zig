//! `Border` — a single-child decorator: a one-cell box-drawing frame (+ a one-cell interior inset). Its
//! desired size is the child's plus 2 on each axis; it arranges the child inset by one and paints the
//! frame around the child's rect. (Unicode box-drawing glyphs — width 1 — exercise the cluster cells.)

const std = @import("std");
const core = @import("../../core/core.zig");
const render = @import("../../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const Border = struct {
    /// The six pieces of a box frame.
    pub const Glyphs = struct { tl: []const u8, tr: []const u8, bl: []const u8, br: []const u8, h: []const u8, v: []const u8 };
    const light: Glyphs = .{ .tl = "┌", .tr = "┐", .bl = "└", .br = "┘", .h = "─", .v = "│" }; // U+250x
    const double: Glyphs = .{ .tl = "╔", .tr = "╗", .bl = "╚", .br = "╝", .h = "═", .v = "║" }; // U+255x
    // 7-bit fallbacks: no box-drawing, so single is `+ - |`; double hints heaviness with `=`.
    const ascii_light: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "-", .v = "|" };
    const ascii_double: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "=", .v = "|" };

    control: Control,
    child: *Control,
    fg: Color = .default,
    /// Bevel affordance (theming.md's elevation). `.flat` (the default) keeps today's look: a plain frame
    /// in the theme's `border` token. `.raised`/`.recessed` ink the frame's edges in the theme's
    /// bevel_light vs bevel_dark tokens (top/left lit, bottom/right shadowed for raised; inverted for
    /// recessed) so a cell-grid frame reads as elevated/sunken. An explicit `fg` override still wins (it
    /// forces a single-color frame — the escape hatch beats the bevel). Per-control by design (the
    /// red-team verdict): only bevel-drawers carry it.
    elevation: core.Elevation = .flat,
    /// Line weight. A GUI backend reads it as a numeric stroke width; on the terminal it selects single
    /// (`1`, the `┌─│` box) vs double (`≥2`, the `╔═║` box). The fallback is 7-bit ASCII `+ - |`, which
    /// has no box-drawing, so single/double collapse there. (Box-drawing also exists in CP437/8-bit
    /// encodings incl. the double set — but that's an encoding-translation concern for a CP437/VGA
    /// backend, which would map the Unicode `─`/`═` cells to their CP437 bytes and keep real frames.)
    thickness: u8 = 1,
    // Frame thickness in the layout unit, resolved in measure (one glyph wide × one line tall) and
    // reused by arrange. Cell ⇒ 1×1 (the current behaviour); a pixel context ⇒ the glyph/line size.
    inset_w: u16 = 1,
    inset_h: u16 = 1,
    /// Backend-selection opt-in (the S6 dual-mode, mirroring `Button.native_paint`). When `true` AND the
    /// active theme is pixel-capable (`Theme.pixel != null`), this Border draws its FRAME natively via
    /// `paintFn` (S2 PixelPainter primitives) instead of the cell→pixel CellAdapter rasterization. The CELL
    /// `render` path is UNTOUCHED in either case — this flag only selects the *pixel-backend* draw body. The
    /// frame's children are NOT painted here (the pixel dispatcher descends — see the child-descent note in
    /// `paintFn`). S7 generalizes the LEFT operand from this per-control bool to a per-surface backend policy.
    native_paint: bool = false,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .paint = paintFn };

    pub fn init(child: *Control) Border {
        return .{ .control = .{ .vtable = &vtable }, .child = child };
    }

    /// The frame glyphs to draw. `.unicode`/`.cp437` both have box-drawing (the Unicode `─`/`═` cells
    /// are mapped to CP437 bytes at present-time by a VGA backend); `.ascii7` falls back to `+ - |`,
    /// with `=` hinting a double. Single vs double is chosen by `thickness` (1 vs ≥2).
    fn currentGlyphs(self: *const Border) Glyphs {
        const dbl = self.thickness >= 2;
        return switch (core.glyphs.current()) {
            .unicode, .cp437 => if (dbl) double else light,
            .ascii7 => if (dbl) ascii_double else ascii_light,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Border = @fieldParentPtr("control", c);
        self.inset_w = ctx.textWidth("│"); // one vertical-edge glyph wide (cell ⇒ 1)
        self.inset_h = ctx.line_height; //    one line tall          (cell ⇒ 1)
        const dw = 2 *| self.inset_w;
        const dh = 2 *| self.inset_h;
        const inner = Size{ .w = if (avail.w > dw) avail.w - dw else 0, .h = if (avail.h > dh) avail.h - dh else 0 };
        const d = self.child.measure(inner, ctx);
        return .{ .w = d.w +| dw, .h = d.h +| dh };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Border = @fieldParentPtr("control", c);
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
        const self: *const Border = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w < 2 or r.h < 2) {
            self.child.render(s);
            return;
        }
        const right = r.x + r.w - 1;
        const bottom = r.y + r.h - 1;
        const g = self.currentGlyphs();
        // Edge colors. An explicit per-instance `fg` override (≠ .default) forces a single-color frame
        // (the escape hatch beats the bevel). Otherwise `.flat` inks the plain `border` token (today's
        // look — visible borders are the ruled identity), and `.raised`/`.recessed` ink the top/left edge
        // in the theme's lit token and the bottom/right edge in the shadowed one (bevel as affordance).
        const explicit = self.fg != .default;
        // Cell/ASCII projection: the whole frame inks in ONE uniform color — the `border` token (the
        // `.flat` identity, the ruled visible-border look). A top/left-lit vs bottom/right-shadowed box
        // reads as a bug in ASCII, and the old shadow (bottom/right) edges vanished on a black bg
        // (bevel_dark==bg). Elevation light/dark is reserved for a future pixel-native renderer.
        const edge: Color = if (explicit) self.fg else s.theme.color(.border);
        const lit = edge; // top + left edges
        const shadow = edge; // bottom + right edges
        // Corners follow their dominant edge: tl + tr ride the top (lit), bl + br ride the bottom (shadow).
        s.putCluster(r.x, r.y, g.tl, 1, lit, .default);
        s.putCluster(right, r.y, g.tr, 1, lit, .default);
        s.putCluster(r.x, bottom, g.bl, 1, shadow, .default);
        s.putCluster(right, bottom, g.br, 1, shadow, .default);
        var x = r.x + 1;
        while (x < right) : (x += 1) {
            s.putCluster(x, r.y, g.h, 1, lit, .default); // top edge: lit
            s.putCluster(x, bottom, g.h, 1, shadow, .default); // bottom edge: shadowed
        }
        var y = r.y + 1;
        while (y < bottom) : (y += 1) {
            s.putCluster(r.x, y, g.v, 1, lit, .default); // left edge: lit
            s.putCluster(right, y, g.v, 1, shadow, .default); // right edge: shadowed
        }
        self.child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Border = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Native pixel paint engages only when
    /// this Border opted in (`native_paint`) AND the active theme is pixel-capable (`Theme.pixel != null`).
    /// A cell-only theme NEVER engages — so the self-red-team case (cell-only theme must not crash) closes
    /// at the decision, before any pixel primitive runs.
    pub fn paintEngages(self: *const Border, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (Projection 2) — draws the FRAME only. `.flat` (the default) draws an etched
    /// groove (the engraved single-line USER32 `EDGE_ETCHED` look — the native analogue of the plain cell
    /// frame); `.raised`/`.recessed` draw a bevel whose lit/shadow edges the theme already resolves. The
    /// interior is left untouched so the child's own paint (descended by the dispatcher) shows through.
    ///
    /// CHILD DESCENT: this body paints ONLY the frame — it does NOT recurse into `self.child`. The cell
    /// `render` descends itself (calls `child.render`), but the pixel dispatcher (`paintControl` /
    /// `paintNode` in `render/pixel_surface.zig`) owns child descent. That descent IS now wired for a mixed
    /// native/cell subtree: after this frame paints, the dispatcher recurses into `childrenFn`'s child, which
    /// paints natively (if it `hasPaint()`) or rasterizes via the CellAdapter at its arranged rect — each
    /// clipped inside this frame's rect. So a native Border around a cell TextBlock paints the frame AND the
    /// text shows in the interior (the S1-gap S6/S9 flagged, closed by the mixed-subtree recursion).
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Border = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        if (!self.paintEngages(theme)) return; // cell-only theme / opt-out ⇒ CellAdapter fallback owns it

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;
        // An explicit per-instance fg override forces a single-color frame (the escape hatch) — paint it as a
        // uniform bevel (both edges the override) so the override still wins in the native projection too.
        if (self.fg != .default) {
            const edge = painter.resolveColor(self.fg, false);
            painter.bevelFrame(r, edge, edge, theme.pixel.?.bevel_width);
            return;
        }
        switch (self.elevation) {
            .flat => {
                // Etched groove: the engraved single-line frame (EDGE_ETCHED). Lit = the lit bevel token,
                // shadow = the shadow token, so the groove reads as engraved against the bg.
                const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
                const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);
                painter.etchedFrame(r, lit_c, dark_c);
            },
            .raised, .recessed => {
                // The theme resolves which token is lit vs shadow for this elevation; bevelFrame places arg1
                // on top/left, arg2 on bottom/right — so one call reads convex (raised) or concave (recessed).
                const bv = theme.bevel(self.elevation);
                const edge_tl = painter.resolveColor(bv.light, false);
                const edge_br = painter.resolveColor(bv.dark, false);
                painter.bevelFrame(r, edge_tl, edge_br, theme.pixel.?.bevel_width);
            },
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

fn renderBox(bd: *Border, alloc: std.mem.Allocator) !Surface {
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bd.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(alloc, d.w, d.h);
    bd.control.render(&s);
    return s;
}

test "Border: single (light) frame by default; child is inset; content drawn" {
    core.glyphs.force(.unicode); // pin the policy for a deterministic assertion
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w); // "hi" (2) + 2
    try testing.expectEqual(@as(u16, 3), d.h); // 1 + 2
    var s = try renderBox(&bd, testing.allocator);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(@as(u16, 1), t.control.rect.x); // child inset by one cell
    try testing.expectEqual(@as(u16, 1), t.control.rect.y);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌"));
    try testing.expect(std.mem.eql(u8, s.at(3, 0).glyph(), "┐"));
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "└"));
    try testing.expect(std.mem.eql(u8, s.at(3, 2).glyph(), "┘"));
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "h")); // child content inside the frame
}

test "Border: thickness >= 2 draws the double frame on .unicode and .cp437" {
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    bd.thickness = 2;
    // .cp437 has the double box-drawing set too (the Unicode cells are CP437-encoded at present-time)
    for ([_]core.glyphs.Tier{ .unicode, .cp437 }) |tier| {
        core.glyphs.force(tier);
        var s = try renderBox(&bd, testing.allocator);
        defer s.deinit(testing.allocator);
        try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "╔"));
        try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "═"));
        try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "║"));
    }
}

test "Border: the frame inks from the theme's border token; a swapped theme drives it" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    // default theme ⇒ green border
    {
        var s = try renderBox(&bd, testing.allocator);
        defer s.deinit(testing.allocator);
        try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // ┌ inks the theme border (green)
    }
    // a swapped theme ⇒ its border color reaches the frame cells (the seam, end-to-end)
    const custom = core.Theme{
        .bg = .black,    .fg = .white, .accent = .yellow, .danger = .red,
        .hover = .cyan,  .border = .magenta, .bevel_light = .white, .bevel_dark = .black,
    };
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bd.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var s = try Surface.init(testing.allocator, d.w, d.h);
    defer s.deinit(testing.allocator);
    s.theme = &custom;
    bd.control.render(&s);
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // ┌ now the custom border color
}

test "Border: cell frame is uniform — all edges ink the `border` token, elevation-independent" {
    // The cell/ASCII projection inks the WHOLE frame in one color (the `border` token); a top/left-lit vs
    // bottom/right-shadowed box reads as a bug and the old shadow (bottom/right) edges vanished on a black
    // bg (bevel_dark==bg). Default theme: border=green. Holds for .raised AND .recessed.
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    bd.elevation = .raised; // elevation no longer recolors the cell frame
    var s = try renderBox(&bd, testing.allocator); // default theme: border=green
    defer s.deinit(testing.allocator);
    const right = s.w - 1;
    const bottom = s.h - 1;
    const border = core.default_theme.color(.border); // green
    // every edge + corner is the SAME border token (no two-tone), incl. the once-invisible bottom/right
    try testing.expectEqual(border, s.at(0, 0).fg); // ┌ tl
    try testing.expectEqual(border, s.at(1, 0).fg); // top edge
    try testing.expectEqual(border, s.at(0, 1).fg); // left edge
    try testing.expectEqual(border, s.at(right, bottom).fg); // ┘ br (was bevel_dark=black → invisible)
    try testing.expectEqual(border, s.at(1, bottom).fg); // bottom edge
    try testing.expectEqual(border, s.at(right, 1).fg); // right edge
    // .recessed yields the IDENTICAL frame (elevation doesn't recolor the cell projection).
    bd.elevation = .recessed;
    var s2 = try renderBox(&bd, testing.allocator);
    defer s2.deinit(testing.allocator);
    try testing.expectEqual(border, s2.at(0, 0).fg); // ┌ tl unchanged
    try testing.expectEqual(border, s2.at(s2.w - 1, s2.h - 1).fg); // ┘ br unchanged (not inverted)
}

test "Border: theme swap drives the frame — each preset inks its own `border` token, uniformly" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    bd.elevation = .raised;
    const d = bd.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bd.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    // Two presets with DISTINCT `border` tokens: the cell frame carries each preset's border, proving the
    // theme drives appearance, not the control — and uniformly (tl and br are the SAME color, not two-tone).
    const dark = core.Theme{
        .bg = .black,        .fg = .green,   .accent = .yellow, .danger = .red,
        .hover = .cyan,      .border = .green, .bevel_light = .cyan, .bevel_dark = .blue,
    };
    const bright = core.Theme{
        .bg = .white,        .fg = .black,   .accent = .blue, .danger = .red,
        .hover = .cyan,      .border = .magenta, .bevel_light = .yellow, .bevel_dark = .blue,
    };
    inline for (.{ .{ &dark, core.Color.green }, .{ &bright, core.Color.magenta } }) |case| {
        var s = try Surface.init(testing.allocator, d.w, d.h);
        defer s.deinit(testing.allocator);
        s.theme = case[0];
        bd.control.render(&s);
        try testing.expectEqual(case[1], s.at(0, 0).fg); // tl = this preset's border token
        try testing.expectEqual(case[1], s.at(s.w - 1, s.h - 1).fg); // br = SAME border token (uniform)
    }
}

test "Border: .ascii7 falls back to + - | (single) and + = | (double)" {
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var single = Border.init(&t.control); // thickness 1
    var s1 = try renderBox(&single, testing.allocator);
    defer s1.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s1.at(0, 0).glyph(), "+"));
    try testing.expect(std.mem.eql(u8, s1.at(1, 0).glyph(), "-"));
    try testing.expect(std.mem.eql(u8, s1.at(0, 1).glyph(), "|"));
    var dbl = Border.init(&t.control);
    dbl.thickness = 2; // no 7-bit double box ⇒ '=' hints heaviness
    var s2 = try renderBox(&dbl, testing.allocator);
    defer s2.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s2.at(0, 0).glyph(), "+"));
    try testing.expect(std.mem.eql(u8, s2.at(1, 0).glyph(), "=")); // double horizontal hint
    try testing.expect(std.mem.eql(u8, s2.at(0, 1).glyph(), "|"));
}

// ── S6: native pixel paint — the etched/beveled frame (rendering Projection 2) ─────────────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

// A pixel-capable theme with DISTINCT bevel tokens so each pixel edge is identifiable.
const native_test_theme = core.Theme{
    .bg = .black,    .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan,  .border = .green, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{}, // pixel metrics at defaults ⇒ native paint is theme-eligible
};
fn rgbaOf(col: Color) Rgba {
    return palette[paletteIndex(col, false)];
}
fn paintBorderNative(bd: *Border, ps: *PixelSurface, w: u16, h: u16) void {
    bd.native_paint = true;
    bd.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    bd.control.paint(&painter, bd.control.rect, &native_test_theme);
}

test "Border native paint: .flat draws an ETCHED groove (dark outer top/left, lit inner) — the defining feature" {
    var t = TextBlock.init("x");
    var ps = try PixelSurface.init(testing.allocator, 32, 24);
    defer ps.deinit(testing.allocator);
    var bd = Border.init(&t.control); // elevation = .flat (default)
    paintBorderNative(&bd, &ps, 32, 24);
    const lit = rgbaOf(.cyan); // bevel_light
    const dark = rgbaOf(.red); // bevel_dark
    // etchedFrame: outer 1px line is recessed (dark top/left, lit bottom/right); inner 1px line inverts.
    try testing.expectEqual(dark, ps.get(0, 0)); // outer top-left = dark (the engraved groove's outer wall)
    try testing.expectEqual(lit, ps.get(1, 1)); // inner inset line = lit (the groove's inner wall)
    try testing.expectEqual(lit, ps.get(31, 23)); // outer bottom-right = lit
}

test "Border native paint: .raised draws a convex bevel — lit top/left, shadow bottom/right" {
    var t = TextBlock.init("x");
    var ps = try PixelSurface.init(testing.allocator, 32, 24);
    defer ps.deinit(testing.allocator);
    var bd = Border.init(&t.control);
    bd.elevation = .raised;
    paintBorderNative(&bd, &ps, 32, 24);
    try testing.expectEqual(rgbaOf(.cyan), ps.get(0, 0)); // top/left lit (bevel_light)
    try testing.expectEqual(rgbaOf(.red), ps.get(31, 23)); // bottom/right shadow (bevel_dark)
}

test "Border native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var t = TextBlock.init("x");
    var ps = try PixelSurface.init(testing.allocator, 32, 24);
    defer ps.deinit(testing.allocator);
    var bd = Border.init(&t.control);
    bd.native_paint = true;
    bd.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!bd.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 32, .h = 24 });
    bd.control.paint(&painter, bd.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Border native paint: opt-OUT (native_paint=false) does not engage even with a pixel theme" {
    var t = TextBlock.init("x");
    var ps = try PixelSurface.init(testing.allocator, 32, 24);
    defer ps.deinit(testing.allocator);
    var bd = Border.init(&t.control); // native_paint defaults false
    try testing.expect(!bd.paintEngages(&native_test_theme));
    bd.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 32, .h = 24 });
    bd.control.paint(&painter, bd.control.rect, &native_test_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Border native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    var s = try renderBox(&bd, testing.allocator); // default theme: border = green
    defer s.deinit(testing.allocator);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌")); // frame unchanged
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // inks the border token
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "h")); // child content present
}
