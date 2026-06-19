//! `ScrollViewer` — wraps a single child that may be larger than the viewport, holding a scroll offset
//! (x, y); it measures the child with a large/unbounded avail (so the child takes its natural extent),
//! arranges it at the child's full size, and CLIPS rendering to its own rect (WPF ScrollViewer /
//! GtkScrolledWindow / NSScrollView). Arrow keys / PageUp/PageDown move the offset, clamped to
//! `child_extent − viewport`.
//!
//! CLIPPING — the correctness piece. `Surface.set` clips to the *surface's* bounds, but a child laid
//! out larger than the viewport would still paint cells inside the surface yet *outside* the viewer's
//! rect (e.g. a sibling's area). So the child is rendered into a private scratch `Surface` sized to its
//! full extent, and only the scrolled viewport window is blitted into the real surface at the viewer's
//! rect — nothing the child draws can land outside the viewer. The scratch buffer is allocated from a
//! caller-supplied allocator (like `List`) and reused/grown across frames. This composites the scroll
//! in software, so there is NO native widget mapping (a native ScrollViewer would instead clip via the
//! toolkit's own scrolled-window — noted as a follow-on; `widget` is left null meanwhile).

const std = @import("std");
const core = @import("../core/core.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Cell = core.Cell;

pub const ScrollViewer = struct {
    control: Control,
    child: *Control,
    alloc: std.mem.Allocator,
    /// Current scroll offset, in cells (the top-left of the child that aligns with the viewport's
    /// top-left). Clamped in `clampScroll` to [0, child_extent − viewport].
    scroll_x: u16 = 0,
    scroll_y: u16 = 0,
    /// The child's measured full extent (cached from measure; the clamp uses it).
    child_w: u16 = 0,
    child_h: u16 = 0,
    /// Per-keypress step (lines/cols for arrows). PageUp/Down move by the viewport height.
    step: u16 = 1,
    // Reusable scratch surface for the off-screen child render (grown to the child's extent).
    scratch: ?Surface = null,
    scratch_w: u16 = 0,
    scratch_h: u16 = 0,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(alloc: std.mem.Allocator, child: *Control) ScrollViewer {
        return .{ .control = .{ .vtable = &vtable, .role = .region, .on_key = onKey }, .child = child, .alloc = alloc };
    }

    pub fn deinit(self: *ScrollViewer) void {
        if (self.scratch) |*s| s.deinit(self.alloc);
        self.scratch = null;
    }

    fn viewport(self: *const ScrollViewer) Size {
        return .{ .w = self.control.rect.w, .h = self.control.rect.h };
    }

    /// Clamp the scroll offset so the viewport never scrolls past the child's content.
    fn clampScroll(self: *ScrollViewer) void {
        const vp = self.viewport();
        const max_x: u16 = if (self.child_w > vp.w) self.child_w - vp.w else 0;
        const max_y: u16 = if (self.child_h > vp.h) self.child_h - vp.h else 0;
        self.scroll_x = @min(self.scroll_x, max_x);
        self.scroll_y = @min(self.scroll_y, max_y);
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        const vp = self.viewport();
        const page: u16 = if (vp.h > 1) vp.h - 1 else 1; // PageUp/Down leave one row of overlap
        switch (key) {
            0x26, 'k' => self.scrollBy(0, -@as(i32, self.step)), // Up
            0x28, 'j' => self.scrollBy(0, @as(i32, self.step)), // Down
            0x25 => self.scrollBy(-@as(i32, self.step), 0), // Left
            0x27 => self.scrollBy(@as(i32, self.step), 0), // Right
            0x21 => self.scrollBy(0, -@as(i32, page)), // PageUp
            0x22 => self.scrollBy(0, @as(i32, page)), // PageDown
            else => return false,
        }
        return true;
    }

    fn scrollBy(self: *ScrollViewer, dx: i32, dy: i32) void {
        self.scroll_x = applyDelta(self.scroll_x, dx);
        self.scroll_y = applyDelta(self.scroll_y, dy);
        self.clampScroll();
        self.control.invalidate(.visual); // scrolling re-paints (layout of the child is unchanged)
    }

    fn applyDelta(v: u16, d: i32) u16 {
        const nv = @as(i32, v) + d;
        if (nv < 0) return 0;
        return @intCast(nv);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        // Measure the child with a LARGE avail so it takes its natural (possibly oversized) extent —
        // the whole point of a scroll viewer is that the child isn't constrained to the viewport.
        const big = Size{ .w = std.math.maxInt(u16), .h = std.math.maxInt(u16) };
        const d = self.child.measure(big, ctx);
        self.child_w = d.w;
        self.child_h = d.h;
        // The viewer itself wants at most the avail (it doesn't grow to the child — it scrolls).
        return .{ .w = @min(d.w, avail.w), .h = @min(d.h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = final; // the viewport is `c.rect` (set by the base before this); the child gets its full extent
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        // Arrange the child at its FULL extent (origin 0,0 in the scratch surface's space). The scroll
        // offset is applied at blit-time, not by moving the child's rect.
        self.child.arrange(.{ .x = 0, .y = 0, .w = self.child_w, .h = self.child_h });
        self.clampScroll(); // the viewport may have shrunk ⇒ re-clamp
    }

    fn ensureScratch(self: *ScrollViewer) ?*Surface {
        const w = @max(self.child_w, 1);
        const h = @max(self.child_h, 1);
        if (self.scratch == null or w > self.scratch_w or h > self.scratch_h) {
            if (self.scratch) |*s| s.deinit(self.alloc);
            self.scratch = Surface.init(self.alloc, w, h) catch {
                self.scratch = null;
                return null;
            };
            self.scratch_w = w;
            self.scratch_h = h;
        }
        return &(self.scratch.?);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *ScrollViewer = @constCast(@fieldParentPtr("control", c));
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const scratch = self.ensureScratch() orelse return;
        // Clear the scratch each frame and render the (full-extent) child into it, propagating the theme.
        @memset(scratch.cells, .{});
        scratch.theme = s.theme;
        self.child.render(scratch);
        // Blit only the scrolled viewport window into the real surface at the viewer's rect.
        var dy: u16 = 0;
        while (dy < r.h) : (dy += 1) {
            const sy = self.scroll_y +| dy;
            if (sy >= scratch.h) break;
            var dx: u16 = 0;
            while (dx < r.w) : (dx += 1) {
                const sx = self.scroll_x +| dx;
                if (sx >= scratch.w) break;
                const cell = scratch.at(sx, sy);
                if (cell.cont) continue; // the right half of a wide glyph — owned by the cell to its left
                // A wide glyph whose continuation would fall outside the viewport must not be drawn
                // half: clip it to a blank rather than overrunning the viewer's right edge.
                if (cell.width == 2 and dx + 1 >= r.w) {
                    s.set(r.x + dx, r.y + dy, .{});
                } else {
                    s.set(r.x + dx, r.y + dy, cell);
                }
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const ScrollViewer = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;
const StackPanel = @import("panels/panels.zig").StackPanel;

// A tall stack of single-char rows, so we can scroll vertically over content larger than the viewport.
fn tallStack(alloc: std.mem.Allocator, labels: []const []const u8) !struct { rows: []TextBlock, kids: []*Control, sp: StackPanel } {
    const rows = try alloc.alloc(TextBlock, labels.len);
    const kids = try alloc.alloc(*Control, labels.len);
    for (labels, 0..) |l, i| {
        rows[i] = TextBlock.init(l);
        kids[i] = &rows[i].control;
    }
    return .{ .rows = rows, .kids = kids, .sp = StackPanel.init(kids) };
}

test "ScrollViewer: clips an oversized child — a child cell outside the viewport is NOT painted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 5 rows ("A".."E"), viewport only 2 tall: rows C/D/E are outside the viewport.
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), sv.child_h); // child measured at full 5-row extent
    sv.control.arrange(.{ .x = 1, .y = 1, .w = 4, .h = 2 }); // viewport 2 tall at (1,1)
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // viewport rows: A at (1,1), B at (1,2). Row C (would be the 3rd) must NOT appear anywhere.
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "A"));
    try testing.expect(std.mem.eql(u8, s.at(1, 2).glyph(), "B"));
    // the cell just below the viewport (y=3) is untouched (blank) — C was clipped, not painted
    try testing.expect(std.mem.eql(u8, s.at(1, 3).glyph(), " "));
    // and nothing painted left of / above the viewer rect either
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), " "));
}

test "ScrollViewer: scrolling the offset moves the visible content" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 });
    // scroll down two rows: now C/D are visible at the top of the viewport
    _ = sv.control.on_key.?(&sv.control, 0x28); // Down
    _ = sv.control.on_key.?(&sv.control, 0x28); // Down
    try testing.expectEqual(@as(u16, 2), sv.scroll_y);
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "C")); // row C now at the viewport top
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "D"));
}

test "ScrollViewer: the offset clamps to child_extent − viewport (no over-scroll)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" }); // 5 rows
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 }); // viewport 2 tall
    // hammer Down far past the end: max scroll = 5 - 2 = 3
    for (0..20) |_| _ = sv.control.on_key.?(&sv.control, 0x28);
    try testing.expectEqual(@as(u16, 3), sv.scroll_y); // clamped at 3, not 17
    // Up past the top clamps at 0
    for (0..20) |_| _ = sv.control.on_key.?(&sv.control, 0x26);
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "ScrollViewer: it composites in software — no native widget mapping" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    try testing.expect(sv.control.vtable.widget == null);
}

test "ScrollViewer: the single child is the only tree child" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    const kids = sv.control.vtable.children(&sv.control);
    try testing.expectEqual(@as(usize, 1), kids.len);
    try testing.expectEqual(&t.control, kids[0]);
}
