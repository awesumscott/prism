//! prism — a capability-shaped UI tree (one tree, three projections: cell/pixel render + a semantic
//! face). See `docs/design/semantic-ui.md` for the design. THIS is slice 1: the layout keystone —
//! the Measure/Arrange protocol + a cell `Surface` + `StackPanel`/`TextBlock` + render-to-cells. The
//! reactivity (`Signal` + explicit-deps binding + invalidation), grapheme/East-Asian-width text
//! measurement, the live ANSI-diff compositor, and the semantic projection are slice 2+.

const std = @import("std");

pub const Size = struct { w: u16 = 0, h: u16 = 0 };
pub const Rect = struct { x: u16 = 0, y: u16 = 0, w: u16 = 0, h: u16 = 0 };

/// A 4-bit palette for slice 1 (truecolor + the theme system are later). `default` = the terminal's.
pub const Color = enum(u8) { default, black, red, green, yellow, blue, magenta, cyan, white };

pub const Cell = struct { rune: u21 = ' ', fg: Color = .default, bg: Color = .default };

/// A cell buffer — the render target. Slice 1 renders into it; slice 2 diffs two of these into the
/// minimal ANSI delta. (For a pixel backend, the same controls render into a pixel Surface instead —
/// the layout protocol is render-target-agnostic.)
pub const Surface = struct {
    cells: []Cell,
    w: u16,
    h: u16,

    pub fn init(alloc: std.mem.Allocator, w: u16, h: u16) !Surface {
        const cells = try alloc.alloc(Cell, @as(usize, w) * @as(usize, h));
        @memset(cells, .{});
        return .{ .cells = cells, .w = w, .h = h };
    }
    pub fn deinit(self: *Surface, alloc: std.mem.Allocator) void {
        alloc.free(self.cells);
    }
    pub fn set(self: *Surface, x: u16, y: u16, c: Cell) void {
        if (x >= self.w or y >= self.h) return; // clip to bounds (the universal clip floor)
        self.cells[@as(usize, y) * self.w + x] = c;
    }
    pub fn at(self: *const Surface, x: u16, y: u16) Cell {
        if (x >= self.w or y >= self.h) return .{};
        return self.cells[@as(usize, y) * self.w + x];
    }
    /// Deterministic ASCII dump (the verifiable slice-1 output; the live ANSI emit is slice 2). Each
    /// row is bracketed so the laid-out width is visible.
    pub fn dumpPlain(self: *const Surface) void {
        var y: u16 = 0;
        while (y < self.h) : (y += 1) {
            var buf: [512]u8 = undefined;
            var n: usize = 0;
            var x: u16 = 0;
            while (x < self.w and n < buf.len) : (x += 1) {
                const r = self.at(x, y).rune;
                buf[n] = if (r >= 0x20 and r < 0x7f) @intCast(r) else ' ';
                n += 1;
            }
            std.debug.print("|{s}|\n", .{buf[0..n]});
        }
    }
};

// =================================================================================================
// The layout/render protocol. `Control` is a vtable + the fields the base owns (desired/arranged
// geometry); concrete controls EMBED a `Control` and recover themselves via `@fieldParentPtr`. This
// is the doc's fn-pointer model (Zig has no capturing closures) — extensible (a DataTemplate can
// produce any Control subtree), unlike a closed tagged union.
// =================================================================================================
pub const Control = struct {
    vtable: *const VTable,
    desired: Size = .{},
    rect: Rect = .{},

    pub const VTable = struct {
        /// Return the size the control wants within `avail` (WPF's MeasureOverride). Pure-ish; the
        /// base caches the result in `desired` for Arrange.
        measure: *const fn (*Control, avail: Size) Size,
        /// Place the control (and lay out any children) within `final` (WPF's ArrangeOverride).
        arrange: *const fn (*Control, final: Rect) void,
        /// Paint the control's cells into `s`, clipped to its arranged `rect`.
        render: *const fn (*const Control, s: *Surface) void,
    };

    pub fn measure(self: *Control, avail: Size) Size {
        self.desired = self.vtable.measure(self, avail);
        return self.desired;
    }
    pub fn arrange(self: *Control, final: Rect) void {
        self.rect = final;
        self.vtable.arrange(self, final);
    }
    pub fn render(self: *const Control, s: *Surface) void {
        self.vtable.render(self, s);
    }
};

/// A single line of text. Slice 1 measures width as the byte length clipped to the available width
/// (ASCII); the grapheme-cluster + East-Asian-width measure (the real correctness floor) is slice 2.
pub const TextBlock = struct {
    control: Control,
    text: []const u8,
    fg: Color = .default,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn };

    pub fn init(text: []const u8) TextBlock {
        return .{ .control = .{ .vtable = &vtable }, .text = text };
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *TextBlock = @fieldParentPtr("control", c);
        const w: u16 = @intCast(@min(self.text.len, avail.w));
        return .{ .w = w, .h = if (avail.h == 0) 0 else 1 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // a leaf has nothing to place inside it
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const r = c.rect;
        var i: u16 = 0;
        while (i < r.w and i < self.text.len) : (i += 1) {
            s.set(r.x + i, r.y, .{ .rune = self.text[i], .fg = self.fg });
        }
    }
};

/// Stacks its children top-to-bottom, each at its desired height across the panel's width — the
/// canonical vertical `StackPanel`. (Orientation, spacing, and the other panels — Grid star-sizing,
/// Dock, Wrap — follow the same MeasureOverride/ArrangeOverride shape.)
pub const StackPanel = struct {
    control: Control,
    children: []const *Control,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn };

    pub fn init(children: []const *Control) StackPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.children) |child| {
            const remaining = Size{ .w = avail.w, .h = if (avail.h > h) avail.h - h else 0 };
            const d = child.measure(remaining);
            w = @max(w, d.w);
            h +|= d.h; // saturating: a child wanting more than fits is clamped by Arrange, not here
        }
        return .{ .w = w, .h = h };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.children) |child| {
            if (y >= bottom) break; // out of vertical room — remaining children get a zero-height slot
            const ch = @min(child.desired.h, bottom - y);
            child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
            y +|= ch;
        }
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const StackPanel = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }
};

// =================================================================================================
// HOST UNIT TESTS — the layout protocol (the slice-1 keystone), `zig build test`.
// =================================================================================================
const testing = std.testing;

test "TextBlock: measures its text width, clipped to available; one row" {
    var t = TextBlock.init("hello");
    const d = t.control.measure(.{ .w = 80, .h = 24 });
    try testing.expectEqual(@as(u16, 5), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
    // clipped to available width
    var t2 = TextBlock.init("a very long line");
    try testing.expectEqual(@as(u16, 6), t2.control.measure(.{ .w = 6, .h = 1 }).w);
    // zero available height ⇒ wants no rows
    try testing.expectEqual(@as(u16, 0), t.control.measure(.{ .w = 80, .h = 0 }).h);
}

test "StackPanel: measure sums child heights + takes the max width" {
    var a = TextBlock.init("hello"); // 5 wide
    var b = TextBlock.init("worldwide"); // 9 wide
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    const d = panel.control.measure(.{ .w = 80, .h = 24 });
    try testing.expectEqual(@as(u16, 9), d.w);
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "StackPanel: arrange stacks children top-to-bottom at their origins" {
    var a = TextBlock.init("one");
    var b = TextBlock.init("two");
    var c = TextBlock.init("three");
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = panel.control.measure(.{ .w = 40, .h = 10 });
    panel.control.arrange(.{ .x = 2, .y = 1, .w = 40, .h = 10 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.y);
    try testing.expectEqual(@as(u16, 2), b.control.rect.y);
    try testing.expectEqual(@as(u16, 3), c.control.rect.y);
    try testing.expectEqual(@as(u16, 2), a.control.rect.x); // panel x flows to children
}

test "render: a laid-out tree paints text into the surface at its arranged rects" {
    var a = TextBlock.init("hi");
    var b = TextBlock.init("yo");
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    _ = panel.control.measure(.{ .w = 10, .h = 4 });
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    var s = try Surface.init(testing.allocator, 10, 4);
    defer s.deinit(testing.allocator);
    panel.control.render(&s);
    try testing.expectEqual(@as(u21, 'h'), s.at(0, 0).rune);
    try testing.expectEqual(@as(u21, 'i'), s.at(1, 0).rune);
    try testing.expectEqual(@as(u21, 'y'), s.at(0, 1).rune);
    try testing.expectEqual(@as(u21, 'o'), s.at(1, 1).rune);
    try testing.expectEqual(@as(u21, ' '), s.at(2, 0).rune); // past the text ⇒ blank
}

test "StackPanel: arrange clamps children that overflow the vertical room" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = panel.control.measure(.{ .w = 8, .h = 2 });
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 2 }); // only 2 rows for 3 lines
    try testing.expectEqual(@as(u16, 1), a.control.rect.h);
    try testing.expectEqual(@as(u16, 1), b.control.rect.h);
    try testing.expectEqual(@as(u16, 0), c.control.rect.h); // no room left
}
