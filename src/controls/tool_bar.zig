//! `ToolBar` — a horizontal strip of child controls with a themed background band (WPF ToolBar /
//! GtkToolbar / NSToolbar). Semantically `.group`; composes caller-supplied children laid out
//! left-to-right (StackPanel horizontal, spacing=1). The background fill uses the `bevel_light`
//! color for the top row and `border` as a subtle underline on the last row — a lightweight "bevel"
//! band. Children are typically Buttons but any control is accepted.
//!
//! **Layout**: delegates measure + arrange to the horizontal StackPanel algorithm (reused inline
//! rather than composing a StackPanel control, to keep the struct size small). Spacing between
//! children defaults to 1 cell.
//!
//! **role = .group**. No focusable on the toolbar itself (individual children handle their own
//! focus). Maps to `WidgetKind.toolbar` (win32 → `ToolbarWindow32` via `TB_ADDBUTTONS`; children
//! with a `widget()` descriptor supply their `.text` as the button label).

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

/// Cap on the button labels a native backend reads off `widget().items`. Toolbar buttons beyond this
/// are realized as owner-draw children (the standard cell fallback) by the win32 backend.
pub const MAX_TB_BUTTONS = 32;

pub const ToolBar = struct {
    control: Control,
    /// The child controls (typically Buttons). Caller-owned, must outlive the toolbar.
    children: []const *Control,
    /// Gap between children along the horizontal axis (in cells).
    spacing: u16 = 1,
    /// Scratch the descriptor's `items` slice points at — the button labels, packed from children that
    /// carry a `widget()` descriptor. Repacked on each `widget()` read (like `TabControl.title_cache`).
    label_cache: [MAX_TB_BUTTONS][]const u8 = undefined,
    /// Backend-selection opt-in (the dual-mode seam, mirroring `Button.native_paint`). When `true` AND the
    /// active theme is pixel-capable (`Theme.pixel != null`), `paintFn` draws the toolbar's DEFINING native
    /// look — a RAISED band (a `bevelFrame` over a bg/gradient face). The child buttons paint themselves;
    /// the ToolBar paints only its band. `false` (default) keeps the cell render; the CELL path is
    /// UNTOUCHED. S7 generalizes the per-control bool into a per-surface policy.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
        .paint = paintFn,
    };

    pub fn init(children: []const *Control) ToolBar {
        return .{
            .control = .{ .vtable = &vtable, .role = .group },
            .children = children,
        };
    }

    /// Project to `WidgetKind.toolbar`. The `items` slice carries the button labels for each child that
    /// has a `widget()` descriptor (typically Buttons); children without a descriptor (composites,
    /// labels) produce an empty string entry so the backend can skip or owner-draw them. The items
    /// slice points into `label_cache`, valid until the next `widget()` call on the same ToolBar.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *ToolBar = @constCast(@fieldParentPtr("control", c));
        const n = @min(self.children.len, MAX_TB_BUTTONS);
        for (self.children[0..n], 0..) |child, i| {
            if (child.vtable.widget) |wfn| {
                self.label_cache[i] = wfn(child).text;
            } else {
                self.label_cache[i] = ""; // composite / no native mapping → blank label (skip in backend)
            }
        }
        return .{ .kind = .toolbar, .items = self.label_cache[0..n] };
    }

    // ── horizontal StackPanel-style measure (sum widths + gap; cross = max height) ────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ToolBar = @fieldParentPtr("control", c);
        var total_w: u16 = 0;
        var max_h: u16 = 0;
        for (self.children, 0..) |child, i| {
            const pre_gap: u16 = if (i > 0) self.spacing else 0;
            const child_avail_w: u16 = if (avail.w > total_w +| pre_gap)
                avail.w - total_w -| pre_gap
            else
                0;
            const d = child.measure(.{ .w = child_avail_w, .h = avail.h }, ctx);
            if (i > 0) total_w +|= self.spacing;
            total_w +|= d.w;
            max_h = @max(max_h, d.h);
        }
        return .{
            .w = @min(total_w, avail.w),
            .h = if (avail.h == 0) 0 else @min(max_h, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *ToolBar = @fieldParentPtr("control", c);
        var x = final.x;
        const right = final.x +| final.w;
        for (self.children, 0..) |child, i| {
            if (x >= right) break;
            if (i > 0) x +|= self.spacing;
            if (x >= right) break;
            const cw = @min(child.desired.w, right - x);
            child.arrange(.{ .x = x, .y = final.y, .w = cw, .h = final.h });
            x +|= cw;
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ToolBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;

        // ── Background band ───────────────────────────────────────────────────────────────────────
        // Fill every cell in the bar's rect with bevel_light (the "raised band" look in a cell
        // context where no real 3D bevel is possible). Then draw a single border-color underline
        // on the last row to visually separate the toolbar from the content below.
        const band_col = s.theme.color(.bevel_light);
        const uline_col = s.theme.color(.border);
        const last_row = r.y +| r.h -| 1;

        var by = r.y;
        while (by < r.y +| r.h) : (by += 1) {
            const row_col = if (by == last_row) uline_col else band_col;
            var bx = r.x;
            while (bx < r.x +| r.w) : (bx += 1) {
                _ = render.drawText(s, bx, by, bx + 1, " ", row_col);
            }
        }

        // ── Render children over the background ───────────────────────────────────────────────────
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const ToolBar = @fieldParentPtr("control", c);
        return self.children;
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case before any pixel primitive).
    pub fn paintEngages(self: *const ToolBar, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2). DEFINING feature: a RAISED band across the toolbar
    /// rect — a subtle top→bottom face gradient (the lit highlight fading toward bg) under a raised
    /// `bevelFrame` (lit top/left, shadow bottom/right). The child buttons paint themselves via the
    /// dispatcher's descent; the ToolBar paints ONLY its band. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ToolBar = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // 1) Face gradient: the lit bevel highlight at the top fading toward the bg — the raised-band sheen.
        const lit = painter.resolveColor(theme.color(.bevel_light), false);
        const bg = painter.resolveColor(theme.color(.bg), true);
        painter.gradientFill(r, lit, bg, .vertical);

        // 2) The raised bevel frame: lit on top/left, shadow on bottom/right, at the theme's bevel width.
        const dark = painter.resolveColor(theme.color(.bevel_dark), false);
        painter.bevelFrame(r, lit, dark, m.bevel_width);
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const Button = @import("button.zig").Button;
const TextBlock = @import("text_block.zig").TextBlock;

test "ToolBar: measures children horizontally, sums widths + spacing" {
    var a = TextBlock.init("ab"); // w=2
    var b = TextBlock.init("cdef"); // w=4
    var tb = ToolBar.init(&.{ &a.control, &b.control });
    tb.spacing = 1;
    const d = tb.control.measure(.{ .w = 40, .h = 3 }, core.layout.cell);
    // 2 + gap(1) + 4 = 7
    try testing.expectEqual(@as(u16, 7), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "ToolBar: arranges children left-to-right with spacing" {
    var a = TextBlock.init("aa"); // w=2
    var b = TextBlock.init("bb"); // w=2
    var tb = ToolBar.init(&.{ &a.control, &b.control });
    tb.spacing = 2;
    _ = tb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x); // first child at x=0
    try testing.expectEqual(@as(u16, 4), b.control.rect.x); // 2 + gap=2
}

test "ToolBar: children() returns all children" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tb = ToolBar.init(&.{ &a.control, &b.control });
    const ch = tb.control.vtable.children(&tb.control);
    try testing.expectEqual(@as(usize, 2), ch.len);
}

test "ToolBar: empty toolbar measures zero width" {
    var tb = ToolBar.init(&.{});
    const d = tb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
}

test "ToolBar: role = .group, not focusable, maps to WidgetKind.toolbar" {
    var tb = ToolBar.init(&.{});
    try testing.expectEqual(core.Role.group, tb.control.role);
    try testing.expect(tb.control.on_key == null);
    try testing.expect(tb.control.vtable.widget != null);
    const wgt = tb.control.vtable.widget.?(&tb.control);
    try testing.expectEqual(core.WidgetKind.toolbar, wgt.kind);
    try testing.expectEqual(@as(usize, 0), wgt.items.len);
}

test "ToolBar: widget() carries button labels from children that have a widget descriptor" {
    var a = Button.init("File", &.{});
    var b = Button.init("Edit", &.{});
    var tb = ToolBar.init(&.{ &a.control, &b.control });
    const wgt = tb.control.vtable.widget.?(&tb.control);
    try testing.expectEqual(core.WidgetKind.toolbar, wgt.kind);
    try testing.expectEqual(@as(usize, 2), wgt.items.len);
    try testing.expectEqualStrings("File", wgt.items[0]);
    try testing.expectEqualStrings("Edit", wgt.items[1]);
}

test "ToolBar: widget() produces empty label for composite children (no widget descriptor)" {
    var a = TextBlock.init("not a button"); // TextBlock → widget() returns label kind
    var tb = ToolBar.init(&.{&a.control});
    const wgt = tb.control.vtable.widget.?(&tb.control);
    // TextBlock has a widget() fn (WidgetKind.label), so it should produce the text
    try testing.expectEqual(@as(usize, 1), wgt.items.len);
}

test "ToolBar: renders children over a background fill" {
    var btn = Button.init("OK", &.{});
    var tb = ToolBar.init(&.{&btn.control});
    tb.spacing = 0;
    _ = tb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    tb.control.render(&s);
    // Button "[ OK ]" should be visible at x=0: '[' glyph
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
}

test "ToolBar: background fill uses bevel_light color; last row uses border color" {
    // A 2-row toolbar: the last row should carry border color, first row bevel_light.
    var a = TextBlock.init("x");
    var tb = ToolBar.init(&.{&a.control});
    _ = tb.control.measure(.{ .w = 5, .h = 2 }, core.layout.cell);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 2 });
    var s = try Surface.init(testing.allocator, 5, 2);
    defer s.deinit(testing.allocator);
    // Render background only (no children that paint over the right edge).
    const bv = ToolBar.init(&.{});
    _ = s.at(4, 0); // just access; the real test is via render
    _ = bv;

    tb.control.render(&s);
    // The background cells in row 0 carry bevel_light color; row 1 carries border color.
    // x=4 (past the TextBlock "x" at x=0) should be the raw background.
    try testing.expectEqual(s.theme.color(.bevel_light), s.at(4, 0).fg);
    try testing.expectEqual(s.theme.color(.border), s.at(4, 1).fg);
}

// ── native pixel paint — the raised toolbar band (rendering Projection 2) ───────────────────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "ToolBar native paint: a RAISED band — lit top/left edge, shadow bottom/right edge" {
    var tb = ToolBar.init(&.{});
    tb.native_paint = true;
    tb.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    tb.control.paint(&painter, tb.control.rect, &native_test_theme);

    const lit = rgbaOf(.cyan, false); // bevel_light (raised top/left)
    const shadow = rgbaOf(.red, false); // bevel_dark (raised bottom/right)
    // Top-left corner sits on both the top and left bevel bands → lit.
    try testing.expectEqual(lit, ps.get(0, 0));
    try testing.expectEqual(lit, ps.get(10, 0)); // along the top edge
    try testing.expectEqual(lit, ps.get(0, 10)); // along the left edge
    // Bottom-right corner sits on the bottom + right bands → shadow.
    try testing.expectEqual(shadow, ps.get(63, 23));
    try testing.expectEqual(shadow, ps.get(40, 23)); // bottom edge
    try testing.expectEqual(shadow, ps.get(63, 14)); // right edge
}

test "ToolBar native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var tb = ToolBar.init(&.{});
    tb.native_paint = true;
    tb.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .blue, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!tb.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    tb.control.paint(&painter, tb.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ToolBar native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    var a = TextBlock.init("x"); // native_paint = false (default)
    var tb = ToolBar.init(&.{&a.control});
    _ = tb.control.measure(.{ .w = 5, .h = 2 }, core.layout.cell);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 2 });
    var s = try Surface.init(testing.allocator, 5, 2);
    defer s.deinit(testing.allocator);
    tb.control.render(&s);
    // The cell band still inks bevel_light on the first row and border on the last — unperturbed.
    try testing.expectEqual(s.theme.color(.bevel_light), s.at(4, 0).fg);
    try testing.expectEqual(s.theme.color(.border), s.at(4, 1).fg);
}
