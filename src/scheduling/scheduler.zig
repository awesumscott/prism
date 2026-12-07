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

/// The region one frame's passes found changed, in the units the tree is arranged in: one union rect
/// (a rect list only if measured worth it) or the whole surface. `Scheduler.frameLayout` rebuilds it
/// every call, so a consumer reads it right after the frame that returned true and never resets it.
pub const Damage = struct {
    /// Everything: a layout pass ran, or the scheduler cannot say which rect changed.
    full: bool = false,
    /// The union of the damaged rects; meaningful only when `!full` and non-empty.
    rect: Rect = .{},

    pub fn isEmpty(self: Damage) bool {
        return !self.full and (self.rect.w == 0 or self.rect.h == 0);
    }

    /// Union `r` in; an empty rect adds nothing.
    pub fn add(self: *Damage, r: Rect) void {
        if (r.w == 0 or r.h == 0) return;
        if (self.rect.w == 0 or self.rect.h == 0) {
            self.rect = r;
            return;
        }
        const x0 = @min(self.rect.x, r.x);
        const y0 = @min(self.rect.y, r.y);
        const x1 = @max(self.rect.x +| self.rect.w, r.x +| r.w);
        const y1 = @max(self.rect.y +| self.rect.h, r.y +| r.h);
        self.rect = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }

    /// The damaged region clipped to `bounds` (the whole of it when `full`): empty when nothing shows.
    pub fn within(self: Damage, bounds: Rect) Rect {
        if (self.full) return bounds;
        const x0 = @max(self.rect.x, bounds.x);
        const y0 = @max(self.rect.y, bounds.y);
        const x1 = @min(self.rect.x +| self.rect.w, bounds.x +| bounds.w);
        const y1 = @min(self.rect.y +| self.rect.h, bounds.y +| bounds.h);
        if (x0 >= x1 or y0 >= y1) return .{};
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }
};

/// Read and clear the self-damage marks under `c`, adding the rects that changed. A control that draws
/// its own subtree (`paintsSubtree`) is damaged as a whole when anything under it is, because its
/// descendants' arranged rects are not where it puts their pixels (a scroll viewer offsets them). A
/// control that is dirty with no marked descendant and no mark of its own was dirtied through a child
/// `children()` hides (an embedded composite), so its own rect is the damage.
fn collectDamage(c: *Control, d: *Damage) void {
    // A control that shows its children somewhere other than where it arranged them (`content_view`: List rows,
    // ScrollViewer) must paint them itself: the walk below adds the children's ARRANGED rects, which are not
    // where they show. It says so with `paints_subtree`, which stops the walk at this node.
    std.debug.assert(c.vtable.content_view == null or c.vtable.paints_subtree);
    const own = c.damaged;
    c.damaged = false;
    if (c.paintsSubtree()) {
        if (own or anyDirty(c, .visual)) d.add(c.rect);
        clearDamaged(c);
        return;
    }
    if (own) d.add(c.rect);
    var child_dirty = false;
    for (c.vtable.children(c)) |child| {
        if (child.needs_render) child_dirty = true;
        collectDamage(child, d);
    }
    if (c.needs_render and !own and !child_dirty) d.add(c.rect);
}
fn clearDamaged(c: *Control) void {
    c.damaged = false;
    for (c.vtable.children(c)) |child| clearDamaged(child);
}

pub const Scheduler = struct {
    root: *Control,
    /// What the last `frameLayout` that returned true found changed. Only a pixel painter that clips to
    /// it reads this; every other consumer repaints whole and ignores it.
    damage: Damage = .{ .full = true },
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
        if (!self.frameLayout(area)) return false; // fully idle ⇒ no work, no present
        @memset(dst.cells, .{});
        self.root.render(dst);
        return true;
    }

    /// The dirty passes WITHOUT the cell render — `frame`'s own first half, and the entry point for a
    /// projection whose rasterizer is not `Control.render`: the pixel/native path paints through
    /// `pixel_surface.paintSurface`, and the C ABI's host-embed seam drives exactly this (`c-abi.md`
    /// §9c). Returns true iff the tree was visual-dirty, i.e. iff the caller should now paint.
    ///
    /// Splitting this out is not a convenience: a pixel projection that reached incrementality through
    /// `frame` would have to hand it a cell `Surface` while the tree is arranged in PIXEL units, so every
    /// control's `render` would write at pixel-indexed cell coordinates — clipped away by `Surface.set`'s
    /// bounds check, but only after a background fill walks the rect cell by cell at PIXEL scale. Wrong
    /// output guarded by a clip, at O(w·h) cost per panel per frame.
    pub fn frameLayout(self: *Scheduler, area: Rect) bool {
        if (!anyDirty(self.root, .visual)) return false;
        // Damage is read before the passes clear the flags. A measure or arrange pass may move or resize
        // any control, and a rect that moved leaves stale pixels at its old place, so a layout change is
        // the whole surface: only a frame that is visual-dirty and nothing else gets a partial region.
        self.damage = .{};
        if (anyDirty(self.root, .measure) or anyDirty(self.root, .arrange)) {
            self.damage.full = true;
            clearDamaged(self.root);
        } else {
            collectDamage(self.root, &self.damage);
        }
        if (anyDirty(self.root, .measure)) {
            _ = self.root.measure(.{ .w = area.w, .h = area.h }, self.ctx);
            clearDirty(self.root, .measure);
        }
        if (anyDirty(self.root, .arrange)) {
            self.root.arrange(area);
            clearDirty(self.root, .arrange);
        }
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
    try line.bindText(&status);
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

// ── damage accumulator ──────────────────────────────────────────────────────────────────────────

/// Three labels in a panel, laid out and with every dirty flag cleared by a first frame.
const DamageRig = struct {
    a: TextBlock = TextBlock.init("aaaa"),
    b: TextBlock = TextBlock.init("bbbb"),
    c: TextBlock = TextBlock.init("cccc"),
    kids: [3]*Control = undefined,
    panel: StackPanel = undefined,
    sched: Scheduler = undefined,
    const area = Rect{ .x = 0, .y = 0, .w = 20, .h = 6 };

    fn init(self: *DamageRig) void {
        self.a = TextBlock.init("aaaa");
        self.b = TextBlock.init("bbbb");
        self.c = TextBlock.init("cccc");
        self.kids = .{ &self.a.control, &self.b.control, &self.c.control };
        self.panel = StackPanel.init(&self.kids);
        self.sched = Scheduler.init(&self.panel.control);
        _ = self.sched.frameLayout(area);
    }
};

test "Damage: the rects of the controls invalidated since the last frame are unioned, and the next frame starts clean" {
    var r: DamageRig = undefined;
    r.init();
    try testing.expect(r.sched.damage.full); // the first frame laid everything out
    try testing.expect(!r.sched.frameLayout(DamageRig.area)); // idle: nothing to read

    r.a.control.invalidate(.visual);
    r.c.control.invalidate(.visual);
    try testing.expect(r.sched.frameLayout(DamageRig.area));
    const d = r.sched.damage;
    try testing.expect(!d.full);
    const ra = r.a.control.rect;
    const rc = r.c.control.rect;
    try testing.expect(rc.y > ra.y + ra.h - 1); // two distinct rects with the middle one between them
    try testing.expectEqual(ra.y, d.rect.y);
    try testing.expectEqual(rc.y + rc.h, d.rect.y + d.rect.h);
    try testing.expectEqual(@min(ra.x, rc.x), d.rect.x);
    try testing.expectEqual(@max(ra.x + ra.w, rc.x + rc.w), d.rect.x + d.rect.w);

    // The next frame is not the union of both: it holds only what was invalidated since.
    r.b.control.invalidate(.visual);
    try testing.expect(r.sched.frameLayout(DamageRig.area));
    try testing.expect(!r.sched.damage.full);
    try testing.expectEqual(r.b.control.rect, r.sched.damage.rect);
}

test "Damage: a measure or arrange invalidation, however small, damages everything" {
    var r: DamageRig = undefined;
    r.init();
    _ = r.sched.frameLayout(DamageRig.area);
    r.b.control.invalidate(.measure);
    try testing.expect(r.sched.frameLayout(DamageRig.area));
    try testing.expect(r.sched.damage.full);
    r.b.control.invalidate(.arrange);
    try testing.expect(r.sched.frameLayout(DamageRig.area));
    try testing.expect(r.sched.damage.full);
    // And a visual-only frame after them is partial again.
    r.b.control.invalidate(.visual);
    try testing.expect(r.sched.frameLayout(DamageRig.area));
    try testing.expect(!r.sched.damage.full);
}

test "Damage: a dirty control no marked child explains is damaged as a whole (a child its parent hides)" {
    var r: DamageRig = undefined;
    r.init();
    _ = r.sched.frameLayout(DamageRig.area);
    // What an embedded composite's hidden child leaves: the parent dirty by bubbling, no mark anywhere
    // `children()` reaches.
    r.panel.control.needs_render = true;
    try testing.expect(r.sched.frameLayout(DamageRig.area));
    try testing.expect(!r.sched.damage.full);
    try testing.expectEqual(r.panel.control.rect, r.sched.damage.rect);
}

test "Damage: a control that draws its own subtree is damaged whole when a descendant is" {
    const sv_mod = controls.ScrollViewer;
    var inner = TextBlock.init("inside");
    var kids = [_]*Control{&inner.control};
    var content = StackPanel.init(&kids);
    var sv = sv_mod.init(testing.allocator, &content.control);
    defer sv.deinit();
    var sched = Scheduler.init(&sv.control);
    const area = Rect{ .x = 0, .y = 0, .w = 20, .h = 6 };
    _ = sched.frameLayout(area);
    inner.control.invalidate(.visual);
    try testing.expect(sched.frameLayout(area));
    try testing.expect(!sched.damage.full);
    // The descendant's own rect is not where the viewer shows it: the viewer's rect is the damage.
    try testing.expectEqual(sv.control.rect, sched.damage.rect);
}

test "Damage: add unions, an empty rect adds nothing, within clips to the bounds" {
    var d = Damage{};
    try testing.expect(d.isEmpty());
    d.add(.{ .x = 10, .y = 10, .w = 0, .h = 5 });
    try testing.expect(d.isEmpty());
    d.add(.{ .x = 10, .y = 10, .w = 5, .h = 5 });
    d.add(.{ .x = 30, .y = 2, .w = 4, .h = 4 });
    try testing.expectEqual(Rect{ .x = 10, .y = 2, .w = 24, .h = 13 }, d.rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 2, .w = 10, .h = 13 }, d.within(.{ .w = 20, .h = 20 }));
    try testing.expectEqual(Rect{}, d.within(.{ .x = 100, .y = 100, .w = 5, .h = 5 }));
    d.full = true;
    try testing.expectEqual(Rect{ .w = 20, .h = 20 }, d.within(.{ .w = 20, .h = 20 }));
}

test "Scheduler: a child re-measured at a new avail whose size changed is re-arranged, not left at last frame's rect" {
    // The dock gives G (a Grid with fixed 10x4 cells) the width A leaves. A grows, so G is re-measured at a
    // narrower avail (a cache miss, off A's dirty spine): the wrapped text inside needs a second line, G's own
    // size and slot are unchanged, and the arrange memo would skip G and leave the text one row tall.
    var status = Signal([]const u8).init("x");
    var a = TextBlock.init("");
    try a.bindText(&status);
    var tb = TextBlock.init("aaaa bbbb cccc dddd");
    tb.wrap = true;
    var inner = StackPanel.init(&.{&tb.control});
    const cols = [_]controls.Track{.{ .fixed = 10 }};
    const rows = [_]controls.Track{.{ .fixed = 4 }};
    const kids = [_]*Control{&inner.control};
    const place = [_]controls.GridPos{.{}};
    var g = try controls.Grid.init(&cols, &rows, &kids, &place);
    var dock = controls.DockPanel.init(&.{ &a.control, &g.control });
    dock.docks = &.{ .right, .left };
    dock.last_child_fill = false;
    var sched = Scheduler.init(&dock.control);
    const area = Rect{ .x = 0, .y = 0, .w = 60, .h = 10 };

    try testing.expect(sched.frameLayout(area));
    try testing.expectEqual(@as(u16, 1), tb.control.rect.h); // 19 columns fit the 59 left of A
    status.set("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"); // 50 wide: G is offered 10
    try testing.expect(sched.frameLayout(area));
    try testing.expect(tb.control.desired.h > 1);
    try testing.expectEqual(tb.control.desired.h, tb.control.rect.h);
}
