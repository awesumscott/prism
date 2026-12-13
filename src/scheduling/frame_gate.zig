//! `FrameGate` — the frame half every run loop shares: publish the surface size as the overlay layer's
//! bounds, fold an overlay change or a forced repaint into `invalidateAll`, run the dirty passes, and say
//! whether the host must rasterize ("rendering-projections.md" "Pixel hosts" item 1). The hosted terminal
//! loop, the freestanding terminal loop, both C ABI seams and `PixelSession` compose it with their own
//! rasterizer and present; `routeLoopKey` is its input-side twin.
//!
//! The gate owns this consumer's OWN overlay generation (`OverlayLayer.changedSince`), so a second
//! consumer of the same layer never consumes a change this one still has to draw.

const std = @import("std");
const core = @import("../core/core.zig");
const Scheduler = @import("scheduler.zig").Scheduler;
const OverlayLayer = @import("../render/overlay.zig").OverlayLayer;

pub const FrameGate = struct {
    sched: Scheduler,
    overlay: ?*OverlayLayer = null,
    overlay_seen: u32 = 0,
    /// The bounds of the last `begin`: a different size is a relayout, so the gate forces itself.
    last_bounds: ?core.Rect = null,

    pub fn init(root: *core.Control, overlay: ?*OverlayLayer) FrameGate {
        return .{ .sched = Scheduler.init(root), .overlay = overlay };
    }

    /// One frame's gate. `bounds` is the surface in the units the tree is arranged in. `force` makes the
    /// caller's rasterizer run even when nothing is dirty (a first frame, a look switch, a repaint seam;
    /// a change of `bounds` since the last call forces itself, callers do not derive that): it becomes a full invalidate, so the passes below run and the answer is true.
    /// Returns true iff the caller must now rasterize and present.
    pub fn begin(self: *FrameGate, bounds: core.Rect, force: bool) bool {
        if (self.overlay) |layer| {
            layer.bounds = .{ .w = bounds.w, .h = bounds.h };
            // An overlay change does not dirty the root (an entry is a root of its own): left alone an
            // opened popup is never drawn and a closed one never erased.
            if (layer.changedSince(&self.overlay_seen)) self.sched.invalidateAll();
        }
        const resized = if (self.last_bounds) |lb| !std.meta.eql(lb, bounds) else false;
        self.last_bounds = bounds;
        if (force or resized) self.sched.invalidateAll();
        return self.sched.frameLayout(bounds);
    }
};

const testing = std.testing;
const TextBlock = @import("../controls/controls.zig").TextBlock;

test "FrameGate: an idle frame is false, force and an overlay change make the next one true" {
    var tb = TextBlock.init("x");
    var layer = OverlayLayer{};
    var gate = FrameGate.init(&tb.control, &layer);
    const area = core.Rect{ .w = 10, .h = 2 };
    try testing.expect(gate.begin(area, false)); // a fresh tree is dirty
    try testing.expect(!gate.begin(area, false));
    try testing.expectEqual(@as(u16, 10), layer.bounds.?.w); // the size was published
    try testing.expect(gate.begin(area, true)); // force
    try testing.expect(!gate.begin(area, false));
    var other = TextBlock.init("o");
    _ = try layer.push(&other.control, .{ .x = 0, .y = 0, .w = 3, .h = 1 }, null);
    try testing.expect(gate.begin(area, false)); // the push did not dirty the root
    try testing.expect(!gate.begin(area, false));
}

test "FrameGate: a change of bounds re-lays out without `force`; the same bounds stay idle" {
    var tb = TextBlock.init("x");
    var gate = FrameGate.init(&tb.control, null);
    try testing.expect(gate.begin(.{ .w = 10, .h = 2 }, false)); // a fresh tree is dirty
    try testing.expect(!gate.begin(.{ .w = 10, .h = 2 }, false));
    try testing.expect(gate.begin(.{ .w = 12, .h = 2 }, false)); // the size changed, nobody asked
    try testing.expectEqual(@as(u16, 12), gate.last_bounds.?.w);
    try testing.expect(!gate.begin(.{ .w = 12, .h = 2 }, false));
}
