//! `TileBox` — a MUTABLE N-ary proportional container for the WM's tiling tree (Enix's `tiling-as-prism.md`).
//! N child controls laid along one axis, each sized by a star-WEIGHT (equal by default → 33/33/33 for
//! three), with an optional `sash` gap between peers. Unlike the const-slice panels (StackPanel/Grid),
//! its children mutate at runtime — `insert` / `removeAt` / `move` / `setWeight` — the operations the WM
//! gestures (add / close / move / resize a pane) map onto directly.
//!
//! Weights are RELATIVE (star sizing, like `Grid`'s `.star`): a peer gets `weight_i / Σweight` of the
//! space left after the sashes. So equal weights auto-redistribute as peers come and go (append a peer →
//! each 1/(N+1); drop one → each 1/(N-1)), and a resize shifts weight between two ADJACENT peers with
//! their pair-total held constant, so only those two panes change (`resizeBoundary`). The rounding
//! remainder goes to the first peer so the row fills its extent exactly.
//!
//! Poolable: inline fixed-cap arrays, no allocation — it lives in the compositor's PrismTiling node pool
//! exactly as the binary `SplitView` did. `SplitView` stays binary for app use; the tiling tree owns
//! this because its children mutate.

const std = @import("std");
const core = @import("../../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const distributeWeighted = @import("panel_attrs.zig").distributeWeighted;

/// `.horizontal` = peers side-by-side (a row of columns; the main axis is x). `.vertical` = peers
/// stacked (the main axis is y). Matches `SplitView`'s convention.
pub const Orientation = enum { horizontal, vertical };

/// Max direct peers in one container — a row/column's fan-out before you'd nest. Comfortably above any
/// realistic pane count in a single container (deeper layouts nest sub-containers).
pub const MAX_PEERS = 16;

pub const TileBox = struct {
    control: Control,
    orientation: Orientation,
    children: [MAX_PEERS]*Control = undefined,
    weights: [MAX_PEERS]u16 = undefined,
    count: usize = 0,
    /// Divider extent between adjacent peers, in layout units. `0` (default) = peers are adjacent (no
    /// gap, no grabbable sash — the pixel-exact tiling default); `> 0` = a themed/grabbable sash.
    sash: u16 = 0,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(orientation: Orientation) TileBox {
        return .{ .control = .{ .vtable = &vtable }, .orientation = orientation };
    }

    // ── mutation grammar ─────────────────────────────────────────────────────────────────────────
    /// Insert `child` at `idx` (clamped to `[0, count]`) with `weight` (0 → 1). Shifts later peers
    /// right. Returns false if full. Invalidates measure (a new peer has never been measured).
    pub fn insert(self: *TileBox, idx: usize, child: *Control, weight: u16) bool {
        if (self.count >= MAX_PEERS) return false;
        const at = @min(idx, self.count);
        var i = self.count;
        while (i > at) : (i -= 1) {
            self.children[i] = self.children[i - 1];
            self.weights[i] = self.weights[i - 1];
        }
        self.children[at] = child;
        self.weights[at] = if (weight == 0) 1 else weight;
        self.count += 1;
        self.control.invalidate(.measure);
        return true;
    }
    /// Insert `child` at `idx` as an EQUAL peer — weight = the current average (1 when empty), the
    /// same redistribution rule `append` uses, at an arbitrary position (the WM drag-move drop lands
    /// a pane BESIDE a specific peer, not at the row's end).
    pub fn insertEqual(self: *TileBox, idx: usize, child: *Control) bool {
        return self.insert(idx, child, self.avgWeight());
    }
    /// Append an EQUAL peer — weight = the current average (1 when empty), so N peers stay ~1/N each.
    pub fn append(self: *TileBox, child: *Control) bool {
        return self.insertEqual(self.count, child);
    }
    fn avgWeight(self: *const TileBox) u16 {
        if (self.count == 0) return 1;
        const a = self.totalWeight() / self.count;
        return if (a == 0) 1 else @intCast(@min(a, 0xFFFF));
    }
    /// Remove the peer at `idx`; returns the removed child (null if out of range). Remaining peers keep
    /// their weights, so equal peers auto-redistribute over the freed space. Shifts later peers left.
    pub fn removeAt(self: *TileBox, idx: usize) ?*Control {
        if (idx >= self.count) return null;
        const removed = self.children[idx];
        var i = idx;
        while (i + 1 < self.count) : (i += 1) {
            self.children[i] = self.children[i + 1];
            self.weights[i] = self.weights[i + 1];
        }
        self.count -= 1;
        self.control.invalidate(.arrange);
        return removed;
    }
    pub fn indexOf(self: *const TileBox, child: *const Control) ?usize {
        var i: usize = 0;
        while (i < self.count) : (i += 1) if (self.children[i] == child) return i;
        return null;
    }
    pub fn removeChild(self: *TileBox, child: *const Control) ?*Control {
        return if (self.indexOf(child)) |i| self.removeAt(i) else null;
    }
    /// Reorder the peer at `from` to index `to` within this container (drag-move within one row),
    /// carrying its weight. `to` is the destination index in the POST-removal ordering.
    pub fn move(self: *TileBox, from: usize, to: usize) void {
        if (from >= self.count) return;
        const c = self.children[from];
        const w = self.weights[from];
        _ = self.removeAt(from);
        _ = self.insert(@min(to, self.count), c, w);
    }
    pub fn setWeight(self: *TileBox, idx: usize, w: u16) void {
        if (idx >= self.count) return;
        self.weights[idx] = if (w == 0) 1 else w;
        self.control.invalidate(.arrange);
    }
    /// Resize the boundary between peer `idx` and peer `idx+1`: move `delta` weight from the right peer
    /// to the left (negative `delta` → the other way), holding the pair's total constant so ONLY these
    /// two panes change. Each side is clamped to ≥ 1 so neither peer vanishes.
    pub fn resizeBoundary(self: *TileBox, idx: usize, delta: i32) void {
        if (idx + 1 >= self.count) return;
        const pair: i64 = @as(i64, self.weights[idx]) + @as(i64, self.weights[idx + 1]);
        // Both sides stay in [1, 65535] (a weight is u16): `left` in [max(1, pair - 65535), min(pair - 1, 65535)].
        const lo = @max(1, pair - std.math.maxInt(u16));
        const hi = @min(pair - 1, std.math.maxInt(u16));
        const left = std.math.clamp(@as(i64, self.weights[idx]) + delta, lo, hi);
        self.weights[idx] = @intCast(left);
        self.weights[idx + 1] = @intCast(pair - left);
        self.control.invalidate(.arrange);
    }
    pub fn totalWeight(self: *const TileBox) u32 {
        var sum: u32 = 0;
        for (self.weights[0..self.count]) |w| sum += w;
        return sum;
    }

    // ── layout (star sizing over the main axis; full cross extent) ─────────────────────────────────
    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        // Tiling arranges over a fixed panel, so the container doesn't derive its size from children —
        // it just propagates `avail` down (populating each child's `desired`) and takes the full extent.
        const self: *TileBox = @fieldParentPtr("control", c);
        for (self.children[0..self.count]) |child| _ = child.measure(avail, ctx);
        return avail;
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *TileBox = @fieldParentPtr("control", c);
        if (self.count == 0) return;
        const n = self.count;
        const total_sash: u32 = @as(u32, self.sash) * @as(u32, @intCast(n - 1));
        const main: u32 = switch (self.orientation) {
            .horizontal => final.w,
            .vertical => final.h,
        };
        const avail: u32 = main -| total_sash;

        // Star sizing over the main axis: the pool left after the sashes, by weight, remainder to the first peer.
        var sizes: [MAX_PEERS]u16 = undefined;
        distributeWeighted(self.weights[0..n], @intCast(@min(avail, 0xFFFF)), sizes[0..n]);

        var cursor: u16 = switch (self.orientation) {
            .horizontal => final.x,
            .vertical => final.y,
        };
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const sz = sizes[i];
            const r = switch (self.orientation) {
                .horizontal => Rect{ .x = cursor, .y = final.y, .w = sz, .h = final.h },
                .vertical => Rect{ .x = final.x, .y = cursor, .w = final.w, .h = sz },
            };
            self.children[i].arrange(r);
            cursor +|= sz +| self.sash;
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TileBox = @fieldParentPtr("control", c);
        for (self.children[0..self.count]) |child| child.render(s);
    }
    fn childrenFn(c: *Control) []const *Control {
        const self: *const TileBox = @fieldParentPtr("control", c);
        return self.children[0..self.count];
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("../text_block.zig").TextBlock;

test "TileBox: layout-only — no native widget" {
    const tb = TileBox.init(.horizontal);
    try testing.expect(tb.control.nativeWidget() == null);
}

test "TileBox(horizontal): three equal peers split the width 33/33/33 (remainder to the first)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tb = TileBox.init(.horizontal);
    try testing.expect(tb.append(&a.control));
    try testing.expect(tb.append(&b.control));
    try testing.expect(tb.append(&c.control));
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 10 });
    // 100/3 = 33 each; remainder 1 → first. So 34 | 33 | 33 at x=0,34,67.
    try testing.expectEqual(@as(u16, 34), a.control.rect.w);
    try testing.expectEqual(@as(u16, 33), b.control.rect.w);
    try testing.expectEqual(@as(u16, 33), c.control.rect.w);
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 34), b.control.rect.x);
    try testing.expectEqual(@as(u16, 67), c.control.rect.x);
    // Cross axis = full height; peers are adjacent (sash 0) so they exactly tile [0,100).
    try testing.expectEqual(@as(u16, 10), a.control.rect.h);
    try testing.expectEqual(@as(u16, 100), c.control.rect.x + c.control.rect.w);
}

test "TileBox: append then remove auto-redistributes (2 peers → 50/50)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tb = TileBox.init(.horizontal);
    _ = tb.append(&a.control);
    _ = tb.append(&b.control);
    _ = tb.append(&c.control);
    const removed = tb.removeChild(&b.control);
    try testing.expect(removed == &b.control);
    try testing.expectEqual(@as(usize, 2), tb.count);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 10 });
    try testing.expectEqual(@as(u16, 50), a.control.rect.w);
    try testing.expectEqual(@as(u16, 50), c.control.rect.w);
    try testing.expectEqual(@as(u16, 50), c.control.rect.x);
}

test "TileBox(vertical): peers stack on the y axis, full width on the cross axis" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tb = TileBox.init(.vertical);
    _ = tb.append(&a.control);
    _ = tb.append(&b.control);
    tb.control.arrange(.{ .x = 5, .y = 0, .w = 40, .h = 20 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 10), a.control.rect.h);
    try testing.expectEqual(@as(u16, 10), b.control.rect.y);
    try testing.expectEqual(@as(u16, 40), a.control.rect.w); // full cross width
    try testing.expectEqual(@as(u16, 5), a.control.rect.x); // origin flows through
}

test "TileBox: a sash reserves a gap between peers (main axis only)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tb = TileBox.init(.horizontal);
    tb.sash = 4;
    _ = tb.append(&a.control);
    _ = tb.append(&b.control);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 10 });
    // avail = 100 - 1*4 = 96; 48 each. b starts after a + sash.
    try testing.expectEqual(@as(u16, 48), a.control.rect.w);
    try testing.expectEqual(@as(u16, 48), b.control.rect.w);
    try testing.expectEqual(@as(u16, 52), b.control.rect.x); // 48 + 4 sash
}

test "TileBox: resizeBoundary shifts weight between two adjacent peers, others unchanged" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tb = TileBox.init(.horizontal);
    // Give explicit equal weights of 10 each (total 30) so a boundary shift is expressible in integers.
    _ = tb.insert(0, &a.control, 10);
    _ = tb.insert(1, &b.control, 10);
    _ = tb.insert(2, &c.control, 10);
    tb.resizeBoundary(0, 5); // move 5 weight from b → a: a=15, b=5, c=10 (total 30 unchanged)
    try testing.expectEqual(@as(u16, 15), tb.weights[0]);
    try testing.expectEqual(@as(u16, 5), tb.weights[1]);
    try testing.expectEqual(@as(u16, 10), tb.weights[2]); // untouched
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 10 });
    try testing.expectEqual(@as(u16, 15), a.control.rect.w);
    try testing.expectEqual(@as(u16, 5), b.control.rect.w);
    try testing.expectEqual(@as(u16, 10), c.control.rect.w);
}

test "TileBox: resizeBoundary clamps so neither peer vanishes" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tb = TileBox.init(.horizontal);
    _ = tb.insert(0, &a.control, 10);
    _ = tb.insert(1, &b.control, 10);
    tb.resizeBoundary(0, 1000); // would take everything from b → clamp b to 1
    try testing.expectEqual(@as(u16, 19), tb.weights[0]);
    try testing.expectEqual(@as(u16, 1), tb.weights[1]);
}

test "TileBox: move reorders a peer within the row, carrying its weight" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tb = TileBox.init(.horizontal);
    _ = tb.insert(0, &a.control, 10);
    _ = tb.insert(1, &b.control, 20);
    _ = tb.insert(2, &c.control, 30);
    tb.move(0, 2); // a → the end: order becomes b, c, a
    try testing.expect(tb.children[0] == &b.control);
    try testing.expect(tb.children[1] == &c.control);
    try testing.expect(tb.children[2] == &a.control);
    try testing.expectEqual(@as(u16, 10), tb.weights[2]); // a's weight rode along
}

test "TileBox: insertEqual joins a weighted row at the row's average, in position" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tb = TileBox.init(.horizontal);
    _ = tb.insert(0, &a.control, 10);
    _ = tb.insert(1, &b.control, 30);
    try testing.expect(tb.insertEqual(1, &c.control)); // between a and b, at avg((10+30)/2) = 20
    try testing.expect(tb.children[1] == &c.control);
    try testing.expectEqual(@as(u16, 20), tb.weights[1]);
    try testing.expectEqual(@as(u16, 10), tb.weights[0]); // neighbors keep their weights
    try testing.expectEqual(@as(u16, 30), tb.weights[2]);
}

test "TileBox: insert respects MAX_PEERS (returns false when full)" {
    var blocks: [MAX_PEERS]TextBlock = undefined;
    var tb = TileBox.init(.horizontal);
    var i: usize = 0;
    while (i < MAX_PEERS) : (i += 1) {
        blocks[i] = TextBlock.init("x");
        try testing.expect(tb.append(&blocks[i].control));
    }
    var extra = TextBlock.init("y");
    try testing.expect(!tb.append(&extra.control)); // full
    try testing.expectEqual(@as(usize, MAX_PEERS), tb.count);
}

test "TileBox: childrenFn exposes exactly the live peers" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tb = TileBox.init(.horizontal);
    _ = tb.append(&a.control);
    _ = tb.append(&b.control);
    try testing.expectEqual(@as(usize, 2), tb.control.vtable.children(&tb.control).len);
    _ = tb.removeAt(0);
    try testing.expectEqual(@as(usize, 1), tb.control.vtable.children(&tb.control).len);
}

// ── 01M970B8F: inserted peers are measured; resizeBoundary does not overflow ────────────────────
test "TileBox: a peer inserted after a frame is measured by the next frame (desired > 0)" {
    const StackPanel = @import("stack_panel.zig").StackPanel;
    const Scheduler = @import("../../scheduling/scheduler.zig").Scheduler;
    var first = TextBlock.init("one");
    var tb = TileBox.init(.horizontal);
    _ = tb.append(&first.control);
    var sched = Scheduler.init(&tb.control);
    const area = Rect{ .x = 0, .y = 0, .w = 40, .h = 4 };
    try testing.expect(sched.frameLayout(area));
    var label = TextBlock.init("two");
    var pane = StackPanel.init(&.{&label.control});
    try testing.expect(tb.insert(1, &pane.control, 1));
    try testing.expect(sched.frameLayout(area));
    try testing.expect(label.control.rect.h > 0);
    try testing.expect(pane.control.desired.h > 0);
    // a moved peer is re-measured too: `move` (remove + insert) marks the box for a measure pass
    try testing.expect(!tb.control.needs_measure);
    tb.move(1, 0);
    try testing.expect(tb.control.needs_measure);
    try testing.expect(sched.frameLayout(area));
    try testing.expect(!tb.control.needs_measure);
    try testing.expect(label.control.rect.h > 0);
}

test "TileBox.resizeBoundary: weights that sum past u16 neither panic nor change the pair total" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tb = TileBox.init(.horizontal);
    _ = tb.insert(0, &a.control, 40000);
    _ = tb.insert(1, &b.control, 40000);
    tb.resizeBoundary(0, 30000);
    try testing.expectEqual(@as(u32, 80000), tb.totalWeight());
    try testing.expectEqual(@as(u16, 65535), tb.weights[0]); // clamped to the u16 ceiling
    try testing.expectEqual(@as(u16, 14465), tb.weights[1]);
    tb.resizeBoundary(0, -100000);
    try testing.expectEqual(@as(u32, 80000), tb.totalWeight());
    try testing.expectEqual(@as(u16, 14465), tb.weights[0]); // the right side cannot exceed 65535 either
    try testing.expectEqual(@as(u16, 65535), tb.weights[1]);
}
