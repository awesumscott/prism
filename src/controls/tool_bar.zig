//! `ToolBar` — a horizontal strip of child controls with a themed background band (WPF ToolBar /
//! GtkToolbar / NSToolbar). Semantically `.group`; composes caller-supplied children laid out
//! left-to-right (StackPanel horizontal, spacing=1). The background fill uses the `bevel_light`
//! color for the top row and `border` as a subtle underline on the last row — a lightweight "bevel"
//! band. Children are typically Buttons but any control is accepted.
//!
//! **Layout**: delegates measure + arrange to the horizontal StackPanel algorithm
//! (`StackPanel.measureLine` / `arrangeLine`, called directly rather than composing a StackPanel control,
//! to keep the struct size small). Spacing between children defaults to 1 abstract unit, scaled by the
//! layout context's `unit_w` (1 cell in the cell look).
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
const StackPanel = @import("panels/stack_panel.zig").StackPanel;

/// Cap on the button labels a native backend reads off `widget().items`. Children past this have no label, so the win32 backend
/// realizes no button for them (they are truncated, not drawn another way); they still lay out and render in the cell projection.
pub const MAX_TB_BUTTONS = 32;

pub const ToolBar = struct {
    control: Control,
    /// The child controls (typically Buttons). Caller-owned, must outlive the toolbar.
    children: []const *Control,
    /// Gap between children along the horizontal axis, in abstract layout units (scaled by
    /// `LayoutContext.unit_w`, like `StackPanel.spacing`; 1 unit = 1 cell).
    spacing: u16 = 1,
    /// The layout unit scale the last `measureFn` resolved; `arrangeFn` scales the gap by it. 1 until measured (cell).
    unit_w: u16 = 1,
    unit_h: u16 = 1,
    /// Scratch the descriptor's `items` slice points at — the button labels, packed from children that
    /// carry a `widget()` descriptor. Repacked on each `widget()` read (like `TabControl.title_cache`).
    label_cache: [MAX_TB_BUTTONS][]const u8 = undefined,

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

    // ── layout: the horizontal StackPanel algorithm (`StackPanel.measureLine` / `arrangeLine`) ──────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ToolBar = @fieldParentPtr("control", c);
        self.unit_w = ctx.unit_w;
        self.unit_h = ctx.unit_h;
        const d = StackPanel.measureLine(self.children, &.{}, .horizontal, self.spacing, avail, ctx);
        return .{
            .w = @min(d.w, avail.w),
            .h = if (avail.h == 0) 0 else @min(d.h, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *ToolBar = @fieldParentPtr("control", c);
        // Arrange has no LayoutContext: the gap is scaled by the unit measureFn resolved, as measure scaled it.
        StackPanel.arrangeLine(self.children, &.{}, .horizontal, self.spacing, self.unit_w, self.unit_h, final);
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
                s.putCluster(bx, by, " ", 1, row_col, row_col); // a blank cell whose BACKGROUND is the band
            }
        }

        // ── Render children over the background ───────────────────────────────────────────────────
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const ToolBar = @fieldParentPtr("control", c);
        return self.children;
    }

    /// Pixel-paint vtable body (rendering Projection 2). DEFINING feature: a RAISED band across the toolbar
    /// rect — a subtle top→bottom face gradient (the lit highlight fading toward bg) under a raised
    /// `bevelFrame` (lit top/left, shadow bottom/right). The child buttons paint themselves via the
    /// dispatcher's descent; the ToolBar paints ONLY its band. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) Face gradient: the lit bevel highlight at the top fading toward the bg — the raised-band sheen.
        const lit = painter.resolveColor(theme.color(.bevel_light), false);
        const bg = painter.resolveColor(theme.color(.bg), true);
        painter.gradientFill(r, lit, bg, .vertical);

        // 2) The raised bevel frame: lit on top/left, shadow on bottom/right, at the theme's bevel width.
        const dark = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow (was bevel_dark)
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
    try testing.expect(!tb.control.takesKeys());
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
    try testing.expectEqual(s.theme.color(.bevel_light), s.at(4, 0).bg);
    try testing.expectEqual(s.theme.color(.border), s.at(4, 1).bg);
}

// ── native pixel paint — the raised toolbar band (rendering Projection 2) ───────────────────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "ToolBar native paint: a RAISED band — lit top/left edge, shadow bottom/right edge" {
    var tb = ToolBar.init(&.{});
    tb.control.native_paint = true;
    tb.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    tb.control.paint(&painter, tb.control.rect, &native_test_theme);

    const lit = rgbaOf(.cyan, false); // bevel_light (raised top/left)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated darken (raised bottom/right)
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
    tb.control.native_paint = true;
    tb.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .blue,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!tb.control.paintEngages(&cell_only));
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
    try testing.expectEqual(s.theme.color(.bevel_light), s.at(4, 0).bg);
    try testing.expectEqual(s.theme.color(.border), s.at(4, 1).bg);
}

// ── 01M970B8F: the gap is in abstract units, like StackPanel.spacing ──────────────────────────────
test "ToolBar: spacing is 1 abstract unit and scales with unit_w (a pixel unit gives 8 px)" {
    var a = TextBlock.init("aa");
    var b = TextBlock.init("bb");
    var tb = ToolBar.init(&.{ &a.control, &b.control }); // spacing defaults to 1
    var ctx = core.layout.cell;
    ctx.unit_w = 8;
    const d = tb.control.measure(.{ .w = 200, .h = 4 }, ctx);
    try testing.expectEqual(@as(u16, 2 + 8 + 2), d.w);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 1 });
    try testing.expectEqual(@as(u16, 2 + 8), b.control.rect.x);
}
