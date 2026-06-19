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
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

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

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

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
        return .{ .w = avail.w, .h = if (avail.h == 0) 0 else ctx.line_height };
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
