//! `StatusBar` — a bottom-docked strip of N text panes (a window's status line). A real `Control` (unlike
//! MessageBox/Menu, a status bar IS a persistent node in the retained tree), so it carries a `widget()`
//! mapping to `WidgetKind.statusbar` (win32 → `msctls_statusbar32`, GTK → a GtkStatusbar/box). Its pane
//! texts ride the `NativeWidget.items` slice (the same channel List uses for its rows), so the native
//! backend reads them straight off the descriptor to set the bar's parts.
//!
//! Cell render: the panes are laid left→right across the bar's row, separated by a thin divider, each pane
//! getting an equal share of the width (the simplest honest split; per-pane fixed widths are a noted
//! follow-on). Measure: one row tall, as wide as offered (a status bar spans its container's width). The
//! native backend bottom-docks it itself (`CreateStatusWindowW` auto-docks to the parent's bottom); the
//! cell layout's docking is the container's job (e.g. a DockPanel with `.bottom`).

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

pub const StatusBar = struct {
    control: Control,
    panes: []const []const u8, // one text per pane, left→right; caller-owned (outlives the control)
    /// Optional per-pane widths (the layout context's unit — cells in the cell projection, pixels in the
    /// native one), parallel to `panes`. Empty ⇒ equal-share (the simple default). When present, each pane
    /// takes its stated width except the LAST, which always fills the remainder so the bar spans full width.
    /// A widths slice shorter than `panes` falls back to equal-share for the unspecified tail. Caller-owned;
    /// must outlive the control. The native backend reads it (via `paneEdges`) to drive `SB_SETPARTS`, and
    /// the cell render honours it too — so both projections divide the bar identically.
    widths: []const u16 = &.{},

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn, .paint = paintFn };

    /// A status bar over the given pane texts. The `panes` slice is caller-owned (typically a static or
    /// arena-backed array) and must outlive the control — the native descriptor exposes it directly.
    pub fn init(panes: []const []const u8) StatusBar {
        return .{ .control = .{ .vtable = &vtable, .role = .region, .name = "status" }, .panes = panes };
    }

    /// A status bar with explicit per-pane `widths` (see the field). Both slices are caller-owned and must
    /// outlive the control.
    pub fn initWidths(panes: []const []const u8, pane_widths: []const u16) StatusBar {
        return .{ .control = .{ .vtable = &vtable, .role = .region, .name = "status" }, .panes = panes, .widths = pane_widths };
    }

    /// Right-edge x-coordinate of each pane within a bar `total` units wide, written into `out` (one per
    /// pane, up to `out.len`), returning the count. Honours `widths` cumulatively where given, else
    /// equal-share; the last pane's edge is always `total` (it fills the remainder). The shared divider math
    /// for the cell render AND the native `SB_SETPARTS`.
    pub fn paneEdges(self: *const StatusBar, total: u16, out: []u16) usize {
        const n = @min(self.panes.len, out.len);
        if (n == 0) return 0;
        const equal: u16 = @intCast(@as(usize, total) / n);
        var x: u16 = 0;
        for (0..n) |i| {
            if (i + 1 == n) {
                out[i] = total; // the last pane always fills to the bar's right edge
            } else {
                const w: u16 = if (i < self.widths.len) self.widths[i] else equal;
                x +|= w;
                out[i] = @min(x, total);
            }
        }
        return n;
    }

    /// Native projection: a `statusbar` whose parts are the pane texts (carried in `items`). The native
    /// backend (win32 `msctls_statusbar32`) reads `items` to set the bar's parts + per-part text.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const StatusBar = @fieldParentPtr("control", c);
        return .{ .kind = .statusbar, .items = self.panes };
    }

    // A status bar is one row tall and spans the offered width (it docks across the bottom of its host).
    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        if (avail.h == 0) return .{ .w = 0, .h = 0 }; // the zero-height contract, before any branch
        // OS-chrome projection (win32): the real bar auto-docks OUTSIDE the laid-out area and the
        // backend shrinks the layout rect by its height — an in-tree slot here would be a dead band
        // of padding above the real bar (LayoutContext.statusbar_is_chrome doc). Collapse it.
        if (ctx.statusbar_is_chrome) return .{ .w = avail.w, .h = 0 };
        // Bevel-inclusive height in native (the sunken top edge + pad must not eat the pane text — the
        // metal "status text cut in half" bug); cell projection still resolves to one row (line_height).
        return .{ .w = avail.w, .h = ctx.nativeControlH(avail.h) };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // a leaf strip: nothing to place inside
    }
    /// Cell-render pane edge cap (panes beyond this fall back into the last pane's span — rare for a status
    /// bar). The native backend has its own STATUS_MAX_PARTS cap.
    const CELL_MAX_PARTS = 16;

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const StatusBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0 or self.panes.len == 0) return;
        const fg = s.theme.color(.fg);
        const div = s.theme.color(.border);
        // Per-pane edges (honouring `widths`, last pane fills the remainder); a thin divider precedes each
        // pane after the first. Edges are bar-relative; offset by r.x for the cell columns.
        var edges: [CELL_MAX_PARTS]u16 = undefined;
        const n = self.paneEdges(r.w, &edges);
        var x = r.x;
        for (self.panes[0..n], 0..) |pane, i| {
            if (i > 0) {
                // a vertical divider between panes (ASCII '|' is universal; box-drawing is a richer tier's)
                s.putCluster(x, r.y, "|", 1, div, s.theme.color(.bg));
                x +|= 1;
            }
            const pane_end = @min(r.x +| edges[i], r.x +| r.w);
            _ = render.drawText(s, x, r.y, pane_end, pane, fg);
            x = pane_end;
        }
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // a leaf strip (the panes are text, not child controls)
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the USER32 `msctls_statusbar32`). DEFINING feature:
    /// a SUNKEN band (`sunkenFrame`: shadow top/left, lit bottom/right) over a bg fill, with a thin ETCHED
    /// divider drawn between adjacent panes and each pane's text inked fg. Pane edges come from the shared
    /// `paneEdges` math (the same split the cell render + native `SB_SETPARTS` use). No-op when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const StatusBar = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;
        if (self.panes.len == 0) return;

        // 1) Recessed field fill + the sunken band frame; `inner` is the content rect (its origin is the
        //    first pane's text column). The lit/dark pair is recomputed for the etched pane dividers below.
        const inner = painter.sunkenField(r, theme, m);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit = bevel.light;
        const dark = bevel.dark; // calculated shadow

        // 2) Panes: text inked fg, a thin etched (dark+lit) divider before each pane after the first. The
        //    pane edges are bar-relative (in pixel units here); offset by r.x for the divider/text columns.
        const bg = painter.fill(theme, .bg);
        const fg = painter.ink(theme, .fg);
        const ty = inner.y;
        var edges: [CELL_MAX_PARTS]u16 = undefined;
        const n = self.paneEdges(@intCast(@min(r.w, 0xFFFF)), &edges);
        var px = inner.x;
        for (self.panes[0..n], 0..) |pane, i| {
            if (i > 0) {
                // a thin 2px etched divider: a dark wall traced by a lit wall, spanning the band height.
                const dx = r.x +| @as(u32, edges[i - 1]);
                painter.fillRect(.{ .x = dx, .y = r.y +| m.bevel_width, .w = 1, .h = r.h -| (2 *| @as(u32, m.bevel_width)) }, dark);
                painter.fillRect(.{ .x = dx +| 1, .y = r.y +| m.bevel_width, .w = 1, .h = r.h -| (2 *| @as(u32, m.bevel_width)) }, lit);
                px = dx +| 2 +| @as(u32, m.control_pad);
            }
            painter.drawText(px, ty, pane, fg, bg);
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "StatusBar: one row tall, spans the offered width" {
    const panes = [_][]const u8{ "Ready", "Ln 1", "UTF-8" };
    var sb = StatusBar.init(&panes);
    const d = sb.control.measure(.{ .w = 60, .h = 24 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 60), d.w); // spans the width
    try testing.expectEqual(@as(u16, 1), d.h); // one cell row in the cell projection
    try testing.expectEqual(@as(u16, 0), sb.control.measure(.{ .w = 60, .h = 0 }, core.layout.cell).h);
}

test "StatusBar: statusbar_is_chrome collapses the in-tree slot; every other projection keeps its row (both directions)" {
    const panes = [_][]const u8{ "a", "b" };
    var sb = StatusBar.init(&panes);
    // OS-chrome projection (win32): the real bar auto-docks OUTSIDE the laid-out area, so the
    // in-tree slot must be 0 — a nonzero slot here is the dead band between the bottom-most
    // control and the real bar (the 2026-08-14 commlink eyeball).
    var chrome_ctx = core.layout.cell;
    chrome_ctx.statusbar_is_chrome = true;
    const d = sb.control.measure(.{ .w = 60, .h = 24 }, chrome_ctx);
    try testing.expectEqual(@as(u16, 0), d.h);
    try testing.expectEqual(@as(u16, 60), d.w); // still spans (the dock's cross-extent math sees a real width)
    // The zero-height contract precedes the branch.
    try testing.expectEqual(@as(u16, 0), sb.control.measure(.{ .w = 60, .h = 0 }, chrome_ctx).h);
    // The POSITIVE direction: a non-chrome projection is untouched by the flag's existence — the
    // cell row survives (the software-pixel projections likewise keep their in-tree chrome-
    // inclusive row; they carry PixelMetrics but leave the flag false).
    try testing.expectEqual(@as(u16, 1), sb.control.measure(.{ .w = 60, .h = 24 }, core.layout.cell).h);
}

test "StatusBar: maps to WidgetKind.statusbar, descriptor carries the pane texts in items" {
    const panes = [_][]const u8{ "Ready", "Modified" };
    var sb = StatusBar.init(&panes);
    const wgt = sb.control.vtable.widget.?(&sb.control);
    try testing.expectEqual(core.WidgetKind.statusbar, wgt.kind);
    try testing.expectEqual(@as(usize, 2), wgt.items.len);
    try testing.expectEqualStrings("Ready", wgt.items[0]);
    try testing.expectEqualStrings("Modified", wgt.items[1]);
    try testing.expectEqual(core.Role.region, sb.control.role); // semantic role set in init
}

test "StatusBar: cell render lays panes left→right with dividers" {
    const panes = [_][]const u8{ "AAA", "BBB" };
    var sb = StatusBar.init(&panes);
    _ = sb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    sb.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph()); // first pane at the left
    // a divider '|' precedes the second pane (at x = share = 10)
    try testing.expectEqualStrings("|", s.at(10, 0).glyph());
    try testing.expectEqualStrings("B", s.at(11, 0).glyph()); // second pane after the divider
}

test "StatusBar: paneEdges — equal-share when no widths given, last pane fills the remainder" {
    const panes = [_][]const u8{ "A", "B", "C" };
    var sb = StatusBar.init(&panes);
    var edges: [4]u16 = undefined;
    const n = sb.paneEdges(30, &edges);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqual(@as(u16, 10), edges[0]); // 30/3 = 10
    try testing.expectEqual(@as(u16, 20), edges[1]);
    try testing.expectEqual(@as(u16, 30), edges[2]); // last fills to the edge
}

test "StatusBar: paneEdges — explicit widths honoured, last still fills the remainder" {
    const panes = [_][]const u8{ "A", "B", "C" };
    const widths = [_]u16{ 5, 8, 100 }; // pane C's stated 100 is ignored — it fills the rest
    var sb = StatusBar.initWidths(&panes, &widths);
    var edges: [4]u16 = undefined;
    const n = sb.paneEdges(40, &edges);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqual(@as(u16, 5), edges[0]); // first pane = 5 wide
    try testing.expectEqual(@as(u16, 13), edges[1]); // +8 = 13
    try testing.expectEqual(@as(u16, 40), edges[2]); // last fills to 40
}

test "StatusBar: cell render honours per-pane widths" {
    const panes = [_][]const u8{ "AA", "BB" };
    const widths = [_]u16{ 5, 0 }; // first pane 5 wide; second fills the rest
    var sb = StatusBar.initWidths(&panes, &widths);
    _ = sb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    sb.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph()); // first pane at the left
    try testing.expectEqualStrings("|", s.at(5, 0).glyph()); // divider at the first pane's edge (width 5)
    try testing.expectEqualStrings("B", s.at(6, 0).glyph()); // second pane after the divider
}

test "StatusBar: empty pane set is a zero-content strip (no crash, no children)" {
    var sb = StatusBar.init(&.{});
    _ = sb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sb.control.render(&s); // no panes ⇒ early return, nothing drawn
    try testing.expectEqual(@as(usize, 0), sb.control.vtable.children(&sb.control).len);
}

// ── native pixel paint — the sunken status band + etched pane dividers (rendering Projection 2) ─────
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
fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "StatusBar native paint: a SUNKEN band — shadow top/left, lit bottom/right edge; pane text inked" {
    const panes = [_][]const u8{ "Ready", "Ln 1" };
    var sb = StatusBar.init(&panes);
    sb.control.native_paint = true;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    sb.control.paint(&painter, sb.control.rect, &native_test_theme);

    const lit = rgbaOf(.cyan, false); // bevel_light
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    // SUNKEN: top/left reads the shadow, bottom/right the lit edge.
    try testing.expectEqual(shadow, ps.get(0, 0)); // top-left → shadow
    try testing.expectEqual(shadow, ps.get(0, 10)); // left edge → shadow
    try testing.expectEqual(lit, ps.get(119, 23)); // bottom-right → lit
    try testing.expectEqual(lit, ps.get(60, 23)); // bottom edge → lit
    // The pane text is inked somewhere in the band (fg = green). Scan the first pane's text band.
    const fg = rgbaOf(.green, false);
    var found = false;
    var y: u32 = 0;
    while (y < 24 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 60) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "StatusBar native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    const panes = [_][]const u8{ "A", "B" };
    var sb = StatusBar.init(&panes);
    sb.control.native_paint = true;
    sb.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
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
    try testing.expect(!sb.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    sb.control.paint(&painter, sb.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "StatusBar native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const panes = [_][]const u8{ "AAA", "BBB" }; // native_paint = false (default)
    var sb = StatusBar.init(&panes);
    _ = sb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    sb.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph()); // first pane at the left — unperturbed
    try testing.expectEqualStrings("|", s.at(10, 0).glyph()); // divider preserved
    try testing.expectEqualStrings("B", s.at(11, 0).glyph()); // second pane after the divider
}
