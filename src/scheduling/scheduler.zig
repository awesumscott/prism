//! The dirty-flag frame scheduler. The frame loop should not re-measure / re-arrange / repaint when
//! nothing changed — `Signal.set` already marks the dirty level (and a no-op set marks nothing). The
//! scheduler reads those flags and runs ONLY the passes that are dirty, skipping a fully idle frame.
//! The measure AND arrange passes enter from the root, but both `Control.measure` and `Control.arrange`
//! memoize per subtree: a clean node (measured against the same avail+ctx / arranged into the same rect)
//! returns its cache, so only the dirtied spine + any avail-shifted (measure) or slot-shifted (arrange)
//! nodes are actually re-run (`invalidate(.measure)`/`invalidate(.arrange)` mark the spine up to root;
//! measure-dirty implies arrange-dirty). Render still runs whole-tree from the root. Grows here:
//! animation ticks, layout passes.
//! Invariant (from `Control.invalidate`'s cascade): render⊇arrange⊇measure dirty.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Surface = core.Surface;
const Rect = core.Rect;
const Invalidation = core.Invalidation;

fn anyDirty(c: *const Control, level: Invalidation) bool {
    const here = switch (level) {
        .measure => c.needs_measure,
        .arrange => c.needs_arrange,
        .visual => c.needs_render,
    };
    if (here) return true;
    for (c.vtable.children(c)) |child| if (anyDirty(child, level)) return true;
    return false;
}
fn clearDirty(c: *Control, level: Invalidation) void {
    switch (level) {
        .measure => c.needs_measure = false,
        .arrange => c.needs_arrange = false,
        .visual => c.needs_render = false,
    }
    for (c.vtable.children(c)) |child| clearDirty(child, level);
}
/// Mark a whole subtree measure-dirty (forces a full re-measure, defeating the per-node measure
/// cache). Mirrors `clearDirty(.measure)`; used by `invalidateAll`.
fn markMeasureDirty(c: *Control) void {
    c.needs_measure = true;
    c.needs_arrange = true;
    c.needs_render = true;
    for (c.vtable.children(c)) |child| markMeasureDirty(child);
}

pub const Scheduler = struct {
    root: *Control,
    /// The projection's layout metrics, passed into every measure pass. Default = character cells; a
    /// pixel/native driver sets this to a font/native context.
    ctx: core.LayoutContext = core.layout.cell,

    pub fn init(root: *Control) Scheduler {
        return .{ .root = root };
    }

    /// Run the dirty passes and, if anything visual changed, render the tree into `dst`. Returns true
    /// if `dst` was painted (the caller should diff + present it), false if the frame was idle (skip —
    /// no layout, no paint, no present). `area` is the root's arranged rectangle.
    pub fn frame(self: *Scheduler, dst: *Surface, area: Rect) bool {
        if (!anyDirty(self.root, .visual)) return false; // fully idle ⇒ no work, no present
        if (anyDirty(self.root, .measure)) {
            _ = self.root.measure(.{ .w = area.w, .h = area.h }, self.ctx);
            clearDirty(self.root, .measure);
        }
        if (anyDirty(self.root, .arrange)) {
            self.root.arrange(area);
            clearDirty(self.root, .arrange);
        }
        @memset(dst.cells, .{});
        self.root.render(dst);
        clearDirty(self.root, .visual);
        return true;
    }

    /// Force a full relayout + repaint next frame (e.g. after a terminal resize). Marks EVERY node
    /// measure-dirty: with the per-subtree incremental memo, flagging the root alone would leave
    /// clean descendants to cache-hit (the root re-runs but each child short-circuits on an unchanged
    /// avail/ctx), so a forced relayout must defeat the cache across the whole tree.
    pub fn invalidateAll(self: *Scheduler) void {
        markMeasureDirty(self.root);
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const StackPanel = controls.StackPanel;
const Signal = @import("../reactivity/reactivity.zig").Signal;

test "Scheduler: paints when dirty, skips an idle frame, repaints on a real change" {
    var status = Signal([]const u8).init("idle");
    var line = TextBlock.init("");
    line.bindText(&status);
    var panel = StackPanel.init(&.{&line.control});
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    var sched = Scheduler.init(&panel.control);
    const area = Rect{ .x = 0, .y = 0, .w = 20, .h = 1 };

    try testing.expect(sched.frame(&s, area)); // first frame: starts dirty ⇒ paints
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "i")); // "idle"
    try testing.expect(!sched.frame(&s, area)); // nothing changed ⇒ idle ⇒ skipped
    status.set("idle"); // a no-op set ⇒ still idle
    try testing.expect(!sched.frame(&s, area));
    status.set("busy"); // a real change ⇒ dirty ⇒ repaints
    try testing.expect(sched.frame(&s, area));
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "b"));
    try testing.expect(!sched.frame(&s, area)); // and idle again afterwards
}
