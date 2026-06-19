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

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

    /// A status bar over the given pane texts. The `panes` slice is caller-owned (typically a static or
    /// arena-backed array) and must outlive the control — the native descriptor exposes it directly.
    pub fn init(panes: []const []const u8) StatusBar {
        return .{ .control = .{ .vtable = &vtable, .role = .region, .name = "status" }, .panes = panes };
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
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const StatusBar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0 or self.panes.len == 0) return;
        const fg = s.theme.color(.fg);
        const div = s.theme.color(.border);
        // Equal-share panes across the row; a thin divider before each pane after the first.
        const share: u16 = @intCast(@as(usize, r.w) / self.panes.len);
        var x = r.x;
        for (self.panes, 0..) |pane, i| {
            if (i > 0) {
                // a vertical divider between panes (ASCII '|' is universal; box-drawing is a richer tier's)
                s.putCluster(x, r.y, "|", 1, div, s.theme.color(.bg));
                x +|= 1;
            }
            const pane_end = if (i + 1 == self.panes.len) r.x +| r.w else x +| share;
            _ = render.drawText(s, x, r.y, @min(pane_end, r.x +| r.w), pane, fg);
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

test "StatusBar: empty pane set is a zero-content strip (no crash, no children)" {
    var sb = StatusBar.init(&.{});
    _ = sb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sb.control.render(&s); // no panes ⇒ early return, nothing drawn
    try testing.expectEqual(@as(usize, 0), sb.control.vtable.children(&sb.control).len);
}
