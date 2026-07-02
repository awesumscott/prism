//! `Mount` — a stable one-child mount point: a SWAP SEAM, not a layout. A parent captures
//! `&mount.control` ONCE and never re-wires; `set()` swaps the subtree behind it. This is the
//! primitive views.md's View-swap recipe was missing (its manual version was "rewrite the parent's
//! child slice"), and what a View whose `root()` can flip (an OOM-degrade placeholder, an A/B
//! subtree) needs so captured pointers never go stale. Layout / render / hit-test / semantics all
//! pass through to the child unchanged — a Mount adds no geometry, no chrome, no semantic node of
//! its own beyond a transparent `.group`. An EMPTY mount measures zero and renders nothing.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

pub const Mount = struct {
    control: Control,
    /// The mounted subtree (null = empty). Swapped by `set`; read-only otherwise.
    child: ?*Control = null,
    /// Stable backing for the `children()` slice (written by `init`/`set`, returned by childrenFn).
    kid: [1]*Control = undefined,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(child: ?*Control) Mount {
        var m = Mount{ .control = .{ .vtable = &vtable } };
        m.child = child;
        if (child) |ch| m.kid[0] = ch;
        return m;
    }

    /// Swap the mounted subtree (null unmounts). The parent's captured `&mount.control` stays valid —
    /// that is the whole point. Invalidates measure (the new subtree lays out on the next pass).
    pub fn set(self: *Mount, child: ?*Control) void {
        self.child = child;
        if (child) |ch| self.kid[0] = ch;
        self.control.invalidate(.measure);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Mount = @fieldParentPtr("control", c);
        if (self.child) |ch| return ch.measure(avail, ctx);
        return .{};
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Mount = @fieldParentPtr("control", c);
        if (self.child) |ch| ch.arrange(final);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Mount = @fieldParentPtr("control", c);
        if (self.child) |ch| ch.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Mount = @fieldParentPtr("control", c);
        return if (self.child != null) self.kid[0..1] else &.{};
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

test "Mount: layout/render/children pass through to the child unchanged" {
    var a = TextBlock.init("hello");
    var m = Mount.init(&a.control);
    const d = m.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(a.control.desired, d); // measure = the child's measure
    m.control.arrange(.{ .x = 2, .y = 1, .w = 10, .h = 1 });
    try testing.expectEqual(@as(u16, 2), a.control.rect.x); // arrange passed the SAME rect through
    try testing.expectEqual(@as(u16, 1), a.control.rect.y);
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    m.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(2, 1).glyph(), "h")); // render = the child's render
    try testing.expectEqual(&a.control, m.control.vtable.children(&m.control)[0]);
}

test "Mount: set() swaps the subtree behind a STABLE captured pointer" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var m = Mount.init(&a.control);
    const captured = &m.control; // a parent's child-slice entry — captured once, never re-wired
    try testing.expectEqual(&a.control, captured.vtable.children(captured)[0]);
    m.set(&b.control);
    try testing.expectEqual(&b.control, captured.vtable.children(captured)[0]); // same pointer, new subtree
    _ = captured.measure(.{ .w = 10, .h = 2 }, core.layout.cell);
    captured.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    try testing.expectEqual(@as(u16, 10), b.control.rect.w); // the NEW child is the one laid out
}

test "Mount: empty mount measures zero, renders nothing, has no children" {
    var m = Mount.init(null);
    const d = m.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
    try testing.expectEqual(@as(usize, 0), m.control.vtable.children(&m.control).len);
    var a = TextBlock.init("late");
    m.set(&a.control); // mounting into a previously-empty mount works
    try testing.expectEqual(@as(usize, 1), m.control.vtable.children(&m.control).len);
    m.set(null); // and unmounting empties it again
    try testing.expectEqual(@as(usize, 0), m.control.vtable.children(&m.control).len);
}
