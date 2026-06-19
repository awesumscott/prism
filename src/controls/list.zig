//! `List` — a dynamic control: a vertical stack of one row per item, built into a caller-supplied
//! allocator (the first "service" beyond a view-model — see `../docs/views.md`). Unlike the fixed
//! panels, its child count isn't known at compile time, so its rows live in the allocator (typically an
//! arena the owning View holds + frees on rebuild) and `init` is fallible. v1 rows are plain text; a
//! generic `List(comptime T)` with a per-item row factory is the documented generalization.

const std = @import("std");
const core = @import("../core/core.zig");
const TextBlock = @import("text_block.zig").TextBlock;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

pub const List = struct {
    control: Control,
    rows: []TextBlock, // one per item, allocated (stable addresses for the kid pointers)
    kids: []*Control, // parallel pointers into `rows`, for the tree walk / layout
    items: []const []const u8, // the source item strings (caller-owned; for the native LISTBOX descriptor)

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

    /// Build a row per item into `alloc`. The allocation is the caller's to free (e.g. reset the arena
    /// on rebuild); `List` doesn't free — its lifetime is the allocator's. The `items` slice itself is
    /// also caller-owned and must outlive the control (the native LISTBOX descriptor exposes it directly).
    pub fn init(alloc: std.mem.Allocator, items: []const []const u8) !List {
        const rows = try alloc.alloc(TextBlock, items.len);
        const kids = try alloc.alloc(*Control, items.len);
        for (items, 0..) |item, i| {
            rows[i] = TextBlock.init(item);
            kids[i] = &rows[i].control;
        }
        return .{ .control = .{ .vtable = &vtable, .role = .list }, .rows = rows, .kids = kids, .items = items };
    }

    /// Native projection: a scrollable single-select row list. The cell render stays a stack of text rows
    /// (unchanged); only the native-widget backend consults this. Items come straight from the caller's
    /// slice (which `List.init` retained) so the backend can `LB_ADDSTRING` each row.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const List = @fieldParentPtr("control", c);
        return .{ .kind = .listbox, .items = self.items };
    }

    // Vertical stack over the dynamic child set (the StackPanel algebra, unit-polymorphic via `ctx`).
    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *List = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.kids) |child| {
            const remaining = Size{ .w = avail.w, .h = if (avail.h > h) avail.h - h else 0 };
            const d = child.measure(remaining, ctx);
            w = @max(w, d.w);
            h +|= d.h;
        }
        return .{ .w = w, .h = h };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *List = @fieldParentPtr("control", c);
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.kids) |child| {
            if (y >= bottom) break;
            const ch = @min(child.desired.h, bottom - y);
            child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
            y +|= ch;
        }
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const List = @fieldParentPtr("control", c);
        for (self.kids) |child| child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const List = @fieldParentPtr("control", c);
        return self.kids;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "List: builds an arena-allocated row per item, stacked vertically" {
    var buf: [4096]u8 = undefined; // a stack arena: no per-row free, no leak-tracking
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "alpha", "beta", "gamma" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), list.control.desired.w); // widest row ("alpha"/"gamma")
    try testing.expectEqual(@as(u16, 3), list.control.desired.h); // one row per item
    list.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "a")); // alpha  (row 0)
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "b")); // beta   (row 1)
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "g")); // gamma  (row 2)
}

test "List: an empty item set is a zero-size, child-free control" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var list = try List.init(fba.allocator(), &.{});
    const d = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
    try testing.expectEqual(@as(usize, 0), list.control.vtable.children(&list.control).len);
}

test "List: maps to WidgetKind.listbox, descriptor carries the source items" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "one", "two", "three" };
    var list = try List.init(fba.allocator(), &items);
    const wgt = list.control.vtable.widget.?(&list.control);
    try testing.expectEqual(core.WidgetKind.listbox, wgt.kind);
    try testing.expectEqual(@as(usize, 3), wgt.items.len);
    try testing.expectEqualStrings("one", wgt.items[0]);
    try testing.expectEqualStrings("three", wgt.items[2]);
    try testing.expectEqual(core.Role.list, list.control.role); // semantic role set in init
}
