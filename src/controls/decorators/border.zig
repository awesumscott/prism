//! `Border` — a single-child decorator: a one-cell box-drawing frame (+ a one-cell interior inset). Its
//! desired size is the child's plus 2 on each axis; it arranges the child inset by one and paints the
//! frame around the child's rect. (Unicode box-drawing glyphs — width 1 — exercise the cluster cells.)

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

pub const Border = struct {
    control: Control,
    child: *Control,
    fg: Color = .default,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(child: *Control) Border {
        return .{ .control = .{ .vtable = &vtable }, .child = child };
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *Border = @fieldParentPtr("control", c);
        const inner = Size{ .w = if (avail.w > 2) avail.w - 2 else 0, .h = if (avail.h > 2) avail.h - 2 else 0 };
        const d = self.child.measure(inner);
        return .{ .w = d.w +| 2, .h = d.h +| 2 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Border = @fieldParentPtr("control", c);
        const inner = Rect{
            .x = final.x +| 1,
            .y = final.y +| 1,
            .w = if (final.w > 2) final.w - 2 else 0,
            .h = if (final.h > 2) final.h - 2 else 0,
        };
        self.child.arrange(inner);
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Border = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w < 2 or r.h < 2) {
            self.child.render(s);
            return;
        }
        const right = r.x + r.w - 1;
        const bottom = r.y + r.h - 1;
        s.putCluster(r.x, r.y, "┌", 1, self.fg, .default);
        s.putCluster(right, r.y, "┐", 1, self.fg, .default);
        s.putCluster(r.x, bottom, "└", 1, self.fg, .default);
        s.putCluster(right, bottom, "┘", 1, self.fg, .default);
        var x = r.x + 1;
        while (x < right) : (x += 1) {
            s.putCluster(x, r.y, "─", 1, self.fg, .default);
            s.putCluster(x, bottom, "─", 1, self.fg, .default);
        }
        var y = r.y + 1;
        while (y < bottom) : (y += 1) {
            s.putCluster(r.x, y, "│", 1, self.fg, .default);
            s.putCluster(right, y, "│", 1, self.fg, .default);
        }
        self.child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Border = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "Border: adds a one-cell frame; child is inset; corners + content drawn" {
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    const d = bd.control.measure(.{ .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 4), d.w); // "hi" (2) + 2
    try testing.expectEqual(@as(u16, 3), d.h); // 1 + 2
    bd.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 3 });
    try testing.expectEqual(@as(u16, 1), t.control.rect.x); // child inset by one cell
    try testing.expectEqual(@as(u16, 1), t.control.rect.y);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    bd.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌"));
    try testing.expect(std.mem.eql(u8, s.at(3, 0).glyph(), "┐"));
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "└"));
    try testing.expect(std.mem.eql(u8, s.at(3, 2).glyph(), "┘"));
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "h")); // child content inside the frame
}
