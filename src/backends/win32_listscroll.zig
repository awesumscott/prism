//! A native LISTBOX under a `.scrollviewer` scroll host — the platform-free half (01M8SX6ET).
//!
//! `List.measureFn` reports ALL rows' height, so `ScrollViewer` arranges the list at full extent and the native host would wrap a
//! LISTBOX as tall as its item count: the LISTBOX's own scrollbar never engages and keyboard selection (arrows, PgDn, End) moves
//! inside a window the host never scrolls — the selection leaves view, and PgDn jumps by the whole list. (A full-height child
//! also hits the 16-bit window-extent ceiling on a long list.)
//!
//! Two shapes, decided by what the ScrollViewer holds:
//!   * `.self_scrolling` — the List is the ScrollViewer's ONLY content. The LISTBOX takes the viewport and scrolls itself (native
//!     keyboard, wheel, type-ahead, paging); the host contributes no scroll range, so there is nothing for it to scroll.
//!   * `.host_scrolls` — other content shares the ScrollViewer (a header, a form, a second list). The List cannot shrink without
//!     leaving a gap in the layout the model already arranged, so the host stays the scroller and the selected row is revealed
//!     through `ScrollViewer.ensureVisible` on each selection change.
//!
//! The cell and pixel projections never consult this: they paint the model's own geometry (the cell render paints every row and
//! relies on the enclosing ScrollViewer; the pixel paint virtualizes with `scroll_top`). Only the win32 realize/sync glue does.
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_realize.zig.

const std = @import("std");
const prism = @import("prism");

const Control = prism.Control;
const Rect = prism.Rect;

pub const Shape = enum { self_scrolling, host_scrolls };

/// Which shape the native mapping of ScrollViewer control `sv` takes: `.self_scrolling` exactly when its single child is a
/// listbox-mapped control (a `List`).
pub fn shapeOf(sv: *Control) Shape {
    const kids = sv.vtable.children(sv);
    if (kids.len != 1) return .host_scrolls;
    const wfn = kids[0].vtable.widget orelse return .host_scrolls;
    return if (wfn(kids[0]).kind == .listbox) .self_scrolling else .host_scrolls;
}

/// The content extent (one axis) the host's native scrollbar range is built from: the model's measured extent, except a
/// self-scrolling host has none of its own — its range is its viewport, so no bar appears.
pub fn hostContent(shape: Shape, content: u16, viewport: u16) u16 {
    return switch (shape) {
        .self_scrolling => viewport,
        .host_scrolls => content,
    };
}

/// The scroll offset a host pushes natively (one axis): zero for a self-scrolling host, whose child never moves.
pub fn hostOffset(shape: Shape, offset: u16) u16 {
    return switch (shape) {
        .self_scrolling => 0,
        .host_scrolls => offset,
    };
}

/// Where a realized child of the host goes, in the host's client coordinates.
pub const Placement = struct { x: i32, y: i32, w: u16, h: u16 };

/// `rect` is the child's model rect (host-local); `viewport_w`/`viewport_h` the host's own size.
pub fn placement(shape: Shape, rect: Rect, scroll_x: u16, scroll_y: u16, viewport_w: u16, viewport_h: u16) Placement {
    return switch (shape) {
        .self_scrolling => .{ .x = 0, .y = 0, .w = viewport_w, .h = viewport_h },
        .host_scrolls => .{ .x = @as(i32, rect.x) - @as(i32, scroll_x), .y = @as(i32, rect.y) - @as(i32, scroll_y), .w = rect.w, .h = rect.h },
    };
}

/// Whether the host (rather than a native child) owns the mouse wheel: a self-scrolling host defers to its LISTBOX entirely.
pub fn hostTakesWheel(shape: Shape) bool {
    return shape == .host_scrolls;
}

/// Scroll the host just enough to show a row of a list inside it. `list_top` is the list's model y (host-content space),
/// `item_top`/`item_h` the row's rectangle inside the LISTBOX (`LB_GETITEMRECT`: client-relative, so it may be negative when
/// the row is scrolled out of the LISTBOX itself). A no-op for a self-scrolling host. Returns whether it applied.
pub fn revealRow(shape: Shape, sv: *prism.ScrollViewer, list_top: u16, item_top: i32, item_h: i32) bool {
    if (shape != .host_scrolls) return false;
    const top: i32 = @max(0, @as(i32, list_top) + item_top);
    const h: i32 = @max(1, item_h);
    sv.ensureVisible(@intCast(@min(top, std.math.maxInt(u16))), @intCast(@min(h, std.math.maxInt(u16))));
    return true;
}

/// Whether a selection `sync` is pushing into a LISTBOX should also scroll the host to its row: only when the host is the scroller,
/// the pushed selection (-1 = none) is a row, and it differs from the one last pushed — an unchanged one must not fight the
/// user's manual scroll of the host.
pub fn revealOnPush(shape: Shape, last_pushed: isize, pushed: isize) bool {
    return shape == .host_scrolls and pushed >= 0 and pushed != last_pushed;
}

pub const PageDir = enum { up, down };

/// Whether the LISTBOX's own PgUp/PgDn is replaced by a host-viewport page. Only the `.host_scrolls` shape: its LISTBOX is as tall
/// as every row, so the native page (client height / row height) is the whole list and PgDn lands on the last row. A
/// `.self_scrolling` LISTBOX is viewport-sized and its native paging is already right.
pub fn pagesByHost(shape: Shape) bool {
    return shape == .host_scrolls;
}

/// The height of the list's model rect (`list_top`, `list_h`, host-content space) that lies inside the host's viewport
/// (`scroll_y`, `viewport_h`): the part of the list the user actually sees, which a page must not exceed.
pub fn visibleSliceH(list_top: u16, list_h: u16, scroll_y: u16, viewport_h: u16) u16 {
    const top: u32 = @max(list_top, scroll_y);
    const bottom: u32 = @min(@as(u32, list_top) + list_h, @as(u32, scroll_y) + viewport_h);
    return if (bottom > top) @intCast(bottom - top) else 0;
}

/// Rows in one page: whole rows that fit in the visible slice, never fewer than one (a sliver still moves a row).
pub fn pageRows(slice_h: u16, item_h: u16) usize {
    if (item_h == 0) return 1;
    return @max(1, @as(usize, slice_h) / item_h);
}

/// The row a PgUp/PgDn selects, from the current selection `cur` (-1 = none) in a list of `count` rows, clamped to the list.
/// Null when there is nothing to select. From no selection the page starts at the first row.
pub fn pageTarget(dir: PageDir, cur: isize, count: usize, rows: usize) ?usize {
    if (count == 0) return null;
    const from: usize = if (cur < 0) 0 else @min(@as(usize, @intCast(cur)), count - 1);
    return switch (dir) {
        .down => @min(from +| rows, count - 1),
        .up => from -| rows,
    };
}

const testing = std.testing;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    list: prism.List,
    label: prism.TextBlock,
    kids: [2]*Control,
    sp: prism.StackPanel,
    sv: prism.ScrollViewer,

    /// `with_sibling` puts a label above the list in a StackPanel; otherwise the List is the ScrollViewer's direct child.
    fn init(self: *Fixture, items: []const []const u8, with_sibling: bool) !void {
        self.arena = std.heap.ArenaAllocator.init(testing.allocator);
        self.list = try prism.List.init(self.arena.allocator(), items);
        self.label = prism.TextBlock.init("header");
        if (with_sibling) {
            self.kids = .{ &self.label.control, &self.list.control };
            self.sp = prism.StackPanel.init(&self.kids);
            self.sv = prism.ScrollViewer.init(testing.allocator, &self.sp.control);
        } else {
            self.sv = prism.ScrollViewer.init(testing.allocator, &self.list.control);
        }
    }
    fn deinit(self: *Fixture) void {
        self.sv.deinit();
        self.arena.deinit();
    }
};

test "shapeOf: a List that is the ScrollViewer's only content scrolls itself" {
    var f: Fixture = undefined;
    try f.init(&.{ "a", "b", "c" }, false);
    defer f.deinit();
    try testing.expectEqual(Shape.self_scrolling, shapeOf(&f.sv.control));
}

test "shapeOf: a List sharing the ScrollViewer with other content leaves the host scrolling" {
    var f: Fixture = undefined;
    try f.init(&.{ "a", "b", "c" }, true);
    defer f.deinit();
    try testing.expectEqual(Shape.host_scrolls, shapeOf(&f.sv.control));
}

test "shapeOf: a ScrollViewer over a non-list child is a plain host" {
    var t = prism.TextBlock.init("x");
    var sv = prism.ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    try testing.expectEqual(Shape.host_scrolls, shapeOf(&sv.control));
}

test "hostContent/hostOffset: a self-scrolling host has no range and no offset" {
    try testing.expectEqual(@as(u16, 120), hostContent(.self_scrolling, 4000, 120));
    try testing.expectEqual(@as(u16, 4000), hostContent(.host_scrolls, 4000, 120));
    try testing.expectEqual(@as(u16, 0), hostOffset(.self_scrolling, 300));
    try testing.expectEqual(@as(u16, 300), hostOffset(.host_scrolls, 300));
}

test "placement: a self-scrolling child fills the viewport; a host-scrolled child sits at its rect minus the offset" {
    const rect = Rect{ .x = 4, .y = 50, .w = 200, .h = 4000 };
    const s = placement(.self_scrolling, rect, 0, 0, 200, 120);
    try testing.expectEqual(@as(i32, 0), s.x);
    try testing.expectEqual(@as(i32, 0), s.y);
    try testing.expectEqual(@as(u16, 200), s.w);
    try testing.expectEqual(@as(u16, 120), s.h);
    const h = placement(.host_scrolls, rect, 0, 80, 200, 120);
    try testing.expectEqual(@as(i32, 4), h.x);
    try testing.expectEqual(@as(i32, -30), h.y); // scrolled above the viewport: negative, the host clips it
    try testing.expectEqual(@as(u16, 4000), h.h);
}

test "hostTakesWheel: only a host that scrolls itself takes the wheel" {
    try testing.expect(hostTakesWheel(.host_scrolls));
    try testing.expect(!hostTakesWheel(.self_scrolling));
}

test "revealRow: a selected row below the viewport scrolls the host to it; one above scrolls back; a visible one does not move it" {
    var f: Fixture = undefined;
    try f.init(&.{ "a", "b", "c" }, true);
    defer f.deinit();
    f.sv.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 };
    f.sv.child_h = 1000;
    f.sv.scroll_y = 0;
    // header 20px, list at y=20, rows 16px tall: row 30 sits at 20 + 480 = 500, past the 100px viewport.
    try testing.expect(revealRow(.host_scrolls, &f.sv, 20, 30 * 16, 16));
    try testing.expectEqual(@as(u16, 416), f.sv.scroll_y); // bottom 516 aligned to the viewport bottom
    try testing.expect(revealRow(.host_scrolls, &f.sv, 20, 0, 16)); // row 0 at 20: above the viewport top
    try testing.expectEqual(@as(u16, 20), f.sv.scroll_y);
    try testing.expect(revealRow(.host_scrolls, &f.sv, 20, 2 * 16, 16)); // row 2 at 52: inside [20, 120)
    try testing.expectEqual(@as(u16, 20), f.sv.scroll_y);
}

test "revealRow: a self-scrolling host is never scrolled" {
    var f: Fixture = undefined;
    try f.init(&.{ "a", "b" }, false);
    defer f.deinit();
    f.sv.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 };
    f.sv.child_h = 1000;
    try testing.expect(!revealRow(.self_scrolling, &f.sv, 0, 900, 16));
    try testing.expectEqual(@as(u16, 0), f.sv.scroll_y);
}

test "revealOnPush: reveals exactly when the host scrolls, the selection is a row, and it changed" {
    try testing.expect(revealOnPush(.host_scrolls, 2, 5));
    try testing.expect(revealOnPush(.host_scrolls, -1, 0));
    try testing.expect(!revealOnPush(.host_scrolls, 5, 5)); // unchanged: leave the user's manual scroll alone
    try testing.expect(!revealOnPush(.host_scrolls, 5, -1)); // cleared: nothing to reveal
    try testing.expect(!revealOnPush(.self_scrolling, 2, 5)); // the LISTBOX scrolls itself
}

test "visibleSliceH: the part of the list inside the host viewport" {
    try testing.expectEqual(@as(u16, 80), visibleSliceH(20, 4000, 0, 100)); // header takes the top 20 of a 100px viewport
    try testing.expectEqual(@as(u16, 100), visibleSliceH(20, 4000, 500, 100)); // scrolled well into the list: the whole viewport
    try testing.expectEqual(@as(u16, 60), visibleSliceH(20, 4000, 3960, 100)); // the list's own bottom ends inside the viewport
    try testing.expectEqual(@as(u16, 0), visibleSliceH(20, 40, 200, 100)); // the list is scrolled out of view
}

test "pageRows: whole rows in the slice, at least one" {
    try testing.expectEqual(@as(usize, 6), pageRows(100, 16));
    try testing.expectEqual(@as(usize, 1), pageRows(10, 16));
    try testing.expectEqual(@as(usize, 1), pageRows(0, 16));
    try testing.expectEqual(@as(usize, 1), pageRows(100, 0));
}

test "pageTarget: PgDn/PgUp move a viewport page and clamp at the ends, not the whole list" {
    try testing.expectEqual(@as(?usize, 16), pageTarget(.down, 10, 1000, 6));
    try testing.expectEqual(@as(?usize, 4), pageTarget(.up, 10, 1000, 6));
    try testing.expectEqual(@as(?usize, 999), pageTarget(.down, 997, 1000, 6));
    try testing.expectEqual(@as(?usize, 0), pageTarget(.up, 2, 1000, 6));
    try testing.expectEqual(@as(?usize, 6), pageTarget(.down, -1, 1000, 6)); // no selection: the page starts at row 0
    try testing.expectEqual(@as(?usize, null), pageTarget(.down, -1, 0, 6));
}

test "pagesByHost: only a host-scrolled list is paged by the host" {
    try testing.expect(pagesByHost(.host_scrolls));
    try testing.expect(!pagesByHost(.self_scrolling));
}
