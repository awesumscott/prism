//! `nop_vtable` — a `Control.VTable` whose four functions do nothing beyond returning a default.
//! `Computed` and `TwoWay` each embed a synthetic `Control` purely as an `on_invalidate` hook target
//! (it is never measured/arranged/rendered/walked for real), so both need a vtable but neither needs
//! it to DO anything. Extracted 2026-08-03 (reuse sweep) — the two copies were byte-identical.

const core = @import("../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const LayoutContext = core.LayoutContext;
const Surface = core.Surface;

pub const nop_vtable = Control.VTable{
    .measure = nopMeasure,
    .arrange = nopArrange,
    .render = nopRender,
    .children = nopChildren,
};

fn nopMeasure(_: *Control, _: Size, _: LayoutContext) Size {
    return .{};
}
fn nopArrange(_: *Control, _: Rect) void {}
fn nopRender(_: *const Control, _: *Surface) void {}
fn nopChildren(_: *const Control) []const *Control {
    return &.{};
}
