//! Shared Measure/Arrange geometry for a single-child "framed" decorator — a border of `inset_w`×
//! `inset_h` cells surrounding one child (`Border`, `GroupBox`). Extracted 2026-08-11 (reuse-sweep
//! followups, Enix's prism-controls.md finding 8b) from `arrangeFn`, which was byte-identical between the two
//! controls, and the shared portion of `measureFn` (everything except `GroupBox`'s extra title-width
//! `@max`, which the caller composes on top of the `FrameMeasure` this returns — see `group_box.zig`).
//!
//! `self` is duck-typed (`anytype`) rather than a shared base type: both controls already resolve
//! `inset_w`/`inset_h` from their own `LayoutContext` glyph metrics before calling in (a `Border`-owned
//! or `GroupBox`-owned decision, not this module's concern), and both carry a `child: *Control`. Zig
//! has no interfaces, so duck-typing here is the same shape `Control.VTable`'s callers already accept.

const core = @import("../core/core.zig");
const Size = core.Size;
const Rect = core.Rect;
const LayoutContext = core.LayoutContext;

/// The inset amounts (2× the resolved glyph metric on each axis; `dh` also counts `top_extra`) plus the child's own measured size
/// within the shrunk `avail`. `w = child.w +| dw, h = child.h +| dh` is `Border`'s whole answer;
/// `GroupBox` additionally maxes `child.w` against its title's rendered width before adding `dw`.
pub const FrameMeasure = struct { dw: u16, dh: u16, child: Size };

/// MeasureOverride half: shrink `avail` by the frame's inset on each axis, measure `self.child` into
/// what's left, and hand back the pieces (`dw`/`dh` + the child's own `Size`) for the caller to compose
/// into its final `Size`.
pub fn measureFramedChild(self: anytype, avail: Size, ctx: LayoutContext, top_extra: u16) FrameMeasure {
    const dw = 2 *| self.inset_w;
    const dh = 2 *| self.inset_h +| top_extra;
    const inner = Size{ .w = if (avail.w > dw) avail.w - dw else 0, .h = if (avail.h > dh) avail.h - dh else 0 };
    const d = self.child.measure(inner, ctx);
    return .{ .dw = dw, .dh = dh, .child = d };
}

/// `top_extra` is rows the frame reserves between its top edge and the child (a `Card`'s title row), in
/// layout units; 0 for a plain frame.
///
/// ArrangeOverride half: shrink `final` by the frame's inset on each axis and arrange `self.child`
/// into what's left. Byte-identical between `Border` and `GroupBox` (no title-width wrinkle here —
/// arrange positions the already-measured child, it doesn't re-derive width).
pub fn arrangeFramedChild(self: anytype, final: Rect, top_extra: u16) void {
    const dw = 2 *| self.inset_w;
    const dh = 2 *| self.inset_h +| top_extra;
    const inner = Rect{
        .x = final.x +| self.inset_w,
        .y = final.y +| self.inset_h +| top_extra,
        .w = if (final.w > dw) final.w - dw else 0,
        .h = if (final.h > dh) final.h - dh else 0,
    };
    self.child.arrange(inner);
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
const testing = std.testing;
const Control = core.Control;
const cell_ctx = @import("../core/layout.zig").cell;

const Probe = struct {
    control: Control,
    measured_avail: Size = undefined,
    arranged_rect: Rect = undefined,
    const vtable = Control.VTable{ .measure = m, .arrange = a, .render = r, .children = core.noopChildren };
    fn init() Probe {
        return .{ .control = .{ .vtable = &vtable } };
    }
    fn m(c: *Control, avail: Size, _: LayoutContext) Size {
        const self: *Probe = @fieldParentPtr("control", c);
        self.measured_avail = avail;
        return .{ .w = avail.w, .h = avail.h };
    }
    fn a(c: *Control, final: Rect) void {
        const self: *Probe = @fieldParentPtr("control", c);
        self.arranged_rect = final;
    }
    fn r(_: *const Control, _: *core.Surface) void {}
};

const Framed = struct {
    control: Control,
    child: *Control,
    inset_w: u16,
    inset_h: u16,
};

test "measureFramedChild: shrinks avail by 2x the inset on each axis before measuring the child" {
    var probe = Probe.init();
    var f = Framed{ .control = undefined, .child = &probe.control, .inset_w = 1, .inset_h = 1 };
    const m = measureFramedChild(&f, .{ .w = 10, .h = 6 }, cell_ctx, 0);
    try testing.expectEqual(@as(u16, 2), m.dw);
    try testing.expectEqual(@as(u16, 2), m.dh);
    try testing.expectEqual(Size{ .w = 8, .h = 4 }, probe.measured_avail); // child saw the SHRUNK avail
    try testing.expectEqual(Size{ .w = 8, .h = 4 }, m.child); // Probe's measureFn echoes its avail
}

test "measureFramedChild: an avail too small to fit the inset clamps to 0, not underflow" {
    var probe = Probe.init();
    var f = Framed{ .control = undefined, .child = &probe.control, .inset_w = 5, .inset_h = 5 };
    _ = measureFramedChild(&f, .{ .w = 3, .h = 3 }, cell_ctx, 0);
    try testing.expectEqual(Size{ .w = 0, .h = 0 }, probe.measured_avail);
}

test "arrangeFramedChild: insets the child's rect by inset_w/inset_h on each side" {
    var probe = Probe.init();
    var f = Framed{ .control = undefined, .child = &probe.control, .inset_w = 1, .inset_h = 1 };
    arrangeFramedChild(&f, .{ .x = 2, .y = 3, .w = 10, .h = 6 }, 0);
    try testing.expectEqual(Rect{ .x = 3, .y = 4, .w = 8, .h = 4 }, probe.arranged_rect);
}

test "framed child: top_extra reserves rows under the top edge in measure and arrange" {
    var probe = Probe.init();
    var f = Framed{ .control = undefined, .child = &probe.control, .inset_w = 1, .inset_h = 1 };
    const m = measureFramedChild(&f, .{ .w = 10, .h = 6 }, cell_ctx, 1);
    try testing.expectEqual(@as(u16, 3), m.dh);
    try testing.expectEqual(Size{ .w = 8, .h = 3 }, probe.measured_avail);
    arrangeFramedChild(&f, .{ .x = 2, .y = 3, .w = 10, .h = 6 }, 1);
    try testing.expectEqual(Rect{ .x = 3, .y = 5, .w = 8, .h = 3 }, probe.arranged_rect);
}
