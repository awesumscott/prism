//! `overlay` — the z-layer primitive: paint a control subtree ABOVE the main tree at an absolute rect,
//! hit-tested first. The FIRST prism concept that composites above the retained layout root. A popup menu,
//! a flyout, a tooltip — anything that floats over the page rather than reflowing it — is an entry in an
//! `OverlayLayer`. The live loop renders the main tree, then renders each overlay entry over it (a
//! `Surface` supports overwrite — later writes win), and routes a pointer by checking overlays top-down
//! BEFORE the main tree (an overlay that paints over a region also claims clicks there).
//!
//! ── design rulings (self-red-teamed) ──────────────────────────────────────────────────────────────
//!  * COORDINATE SPACE. An overlay's rect is ABSOLUTE screen geometry — the SAME space the main tree's
//!    arranged `rect`s live in (post-`arrange`). A control that opens an overlay anchored to itself reads
//!    its own `control.rect` (already absolute after the frame's arrange pass) and offsets from it. The
//!    layer does NOT translate coordinates; it `measure`s the entry against its rect's size then
//!    `arrange`s it AT that rect, so the entry's own children land in absolute space and `hitTest` (which
//!    requires absolute rects) works unchanged on them.
//!  * Z-ORDER = STACK ORDER. Entries paint in push order (entry 0 first, the last pushed on top) — the
//!    last-painted-wins rule the main tree already uses, lifted one level. Hit-testing walks the stack
//!    TOP-DOWN (last pushed first) so the visually-topmost overlay claims the point; the first overlay
//!    that contains the point wins and we do NOT fall through to a lower overlay (it painted over it).
//!    A stacked submenu/flyout is simply a second push; popping it (closing the child) un-shadows the
//!    parent. This makes nested popups fall out of the same primitive with no special case.
//!  * HIT FALL-THROUGH IS THE HOST'S CALL, NOT THE LAYER'S. `hitTest` returns null when the point misses
//!    every overlay — the caller (host loop) then hit-tests the main tree. We do NOT auto-chain to the
//!    main root inside the layer: an open *modal* popup may want to swallow all outside clicks (and
//!    dismiss), while a *non-modal* flyout lets them through to the tree. The dismiss/outside-click POLICY
//!    is owned by the host loop driving the layer (see `Popup`'s documented contract), not baked into the
//!    primitive — keeping the layer a pure mechanism. `hitTestCombined` is a convenience for the common
//!    non-modal "overlays first, else the tree" case.
//!  * OPEN/CLOSE = PUSH/POP, the layer owns NO lifetime. Entries are caller-owned `*Control`s (like every
//!    panel's children) — the layer holds borrowed pointers, never frees. A control "opens" an overlay by
//!    `push`ing itself (or a child) at a rect; "closes" by `pop`/`remove`. Pure, no allocation: a fixed
//!    `MAX_OVERLAYS`-deep stack (popups don't nest dozens deep; overflow is a loud `error.Full`).
//!  * EMPTY/DEGENERATE. A zero-w/zero-h entry rect renders nothing and contains nothing (the universal
//!    clip floor + half-open `contains`). An empty layer renders nothing and hit-tests to null.

const std = @import("std");
const core = @import("../core/core.zig");
const hit_test = @import("../input/hit_test.zig");
const Control = core.Control;
const Surface = core.Surface;
const Rect = core.Rect;
const CapSet = core.CapSet;

/// Max simultaneously-stacked overlays. A popup + its submenu + a tooltip is the realistic ceiling; a
/// loud cap beats an unbounded heap alloc in a pure host-tested library. Bump if a real consumer needs it.
pub const MAX_OVERLAYS = 8;

/// One floating entry: a control subtree and the ABSOLUTE screen rect it occupies (its anchor + size,
/// already resolved by whoever pushed it). The layer measures+arranges the control at this rect each
/// render, so the entry's children land in absolute space (hit-testable without translation).
pub const Entry = struct {
    control: *Control,
    rect: Rect,
};

/// The overlay/z-layer host: a fixed-depth stack of floating entries painted above — and hit-tested
/// before — the main tree. Pure mechanism; the host loop owns dismiss/modality policy. Default-construct
/// with `.{}` (an empty layer).
pub const OverlayLayer = struct {
    entries: [MAX_OVERLAYS]Entry = undefined,
    count: usize = 0,
    /// Set by every stack mutation (`push`/`pop`/`remove`/`clear`) — the ONE dirty signal for "the stack
    /// itself changed"; a run loop compositing this layer over its base render (`terminal.zig`'s
    /// `RunOptions.overlay`, or the C ABI headless seam — `cabi.zig`'s `prism_tree_frame` reads-and-clears
    /// `tree.overlay.dirty` DIRECTLY, no separate `Tree`-level field, 01M28PCSY finding 5) reads-and-clears
    /// it each frame to force a full base repaint whenever the stack itself changed — an open/close must
    /// never leave stale (open: never painted; close: never erased) pixels behind just because the MAIN
    /// tree wasn't independently dirty (01M28K3PP). Defaults `true` so a layer that already holds entries
    /// before a loop's very first frame still composites on that first frame. Because every mutation
    /// funnels through these four methods, a NEW consumer of this layer (a future overlay-pushing control,
    /// a future C export) gets a correctly-derived dirty signal FOR FREE — there is no separate
    /// enumerated list of call sites to keep in sync (the bug 01M28PCSY finding 5 fixed: the C ABI used to
    /// hand-maintain its OWN copy at every export that could touch the overlay). NOT set by a push'd/
    /// pop'd entry's OWN later content changes (e.g. `ContextMenu.move` invalidating its highlight) — an
    /// entry's internal dirty state is a pre-existing, separate gap this field does not attempt to close.
    dirty: bool = true,

    /// Push `control` onto the top of the stack at absolute `rect` (it becomes the visually-topmost,
    /// first-hit-tested overlay). Returns its stack index. `error.Full` if `MAX_OVERLAYS` are already open.
    pub fn push(self: *OverlayLayer, control: *Control, rect: Rect) error{Full}!usize {
        if (self.count >= MAX_OVERLAYS) return error.Full;
        self.entries[self.count] = .{ .control = control, .rect = rect };
        self.count += 1;
        self.dirty = true;
        return self.count - 1;
    }

    /// Pop the topmost entry (close the most-recently-opened popup), if any. Returns it, or null if empty.
    pub fn pop(self: *OverlayLayer) ?Entry {
        if (self.count == 0) return null;
        self.count -= 1;
        self.dirty = true;
        return self.entries[self.count];
    }

    /// Remove a specific entry by its `control` pointer (close a particular popup regardless of stack
    /// position), preserving the relative order of the rest. Returns true if found + removed. Closing a
    /// middle entry leaves the ones above it stacked above what remains (their z-order vs each other holds).
    pub fn remove(self: *OverlayLayer, control: *const Control) bool {
        var i: usize = 0;
        while (i < self.count) : (i += 1) {
            if (self.entries[i].control == control) {
                var j = i;
                while (j + 1 < self.count) : (j += 1) self.entries[j] = self.entries[j + 1];
                self.count -= 1;
                self.dirty = true;
                return true;
            }
        }
        return false;
    }

    /// Close every overlay (dismiss the whole stack).
    pub fn clear(self: *OverlayLayer) void {
        if (self.count != 0) self.dirty = true;
        self.count = 0;
    }

    /// Is anything floating? (The host uses this to decide whether overlays get first dibs on input.)
    pub fn isEmpty(self: *const OverlayLayer) bool {
        return self.count == 0;
    }

    /// The topmost entry's control, or null — the popup that currently owns the keyboard / dismisses first
    /// on Escape (the host drives keys to it).
    pub fn top(self: *const OverlayLayer) ?*Control {
        if (self.count == 0) return null;
        return self.entries[self.count - 1].control;
    }

    /// Measure + arrange every entry at its rect, then render them bottom-up (entry 0 first, the top of the
    /// stack last → last-painted-wins). Call AFTER the main tree has rendered into `s`, so overlays composite
    /// over it (the Surface overwrites). Each entry is laid out at its rect's size so its children land in
    /// absolute space (hit-testable). A zero-size entry paints nothing.
    pub fn render(self: *const OverlayLayer, s: *Surface, ctx: core.LayoutContext) void {
        var i: usize = 0;
        while (i < self.count) : (i += 1) {
            const e = self.entries[i];
            if (e.rect.w == 0 or e.rect.h == 0) continue;
            _ = e.control.measure(.{ .w = e.rect.w, .h = e.rect.h }, ctx);
            e.control.arrange(e.rect);
            e.control.render(s);
        }
    }

    /// Hit-test the overlay stack TOP-DOWN: the topmost entry whose subtree covers `(x, y)` wins (its
    /// `hitTest` resolves the deepest node). Returns null if the point misses every overlay — the host then
    /// hit-tests the main tree (or, for a modal popup, treats null as an outside-click → dismiss). Requires
    /// a completed render pass (entries are arranged in `render`).
    pub fn hitTest(self: *const OverlayLayer, x: u16, y: u16) ?*Control {
        var i: usize = self.count;
        while (i > 0) {
            i -= 1;
            const e = self.entries[i];
            if (e.rect.contains(x, y)) return hit_test.hitTest(e.control, x, y) orelse e.control;
        }
        return null;
    }

    /// Convenience for the common NON-MODAL case: hit-test overlays first, falling through to `mainRoot`
    /// when the point misses every overlay. (A modal host should NOT use this — it wants to catch the miss
    /// as an outside-click dismiss; it calls `hitTest` and handles null itself.)
    pub fn hitTestCombined(self: *const OverlayLayer, mainRoot: *Control, x: u16, y: u16) ?*Control {
        return self.hitTest(x, y) orelse hit_test.hitTest(mainRoot, x, y);
    }

    /// Route a click: hit-test overlays-first; if the hit offers a cap-checked `.invoke`, fire it. Mirrors
    /// `input.pointerDown` but over the z-stack. Returns the hit control (whatever the invoke outcome), or
    /// null if the point missed every overlay (the host decides: fall to the main tree, or dismiss a modal).
    pub fn pointerDown(self: *const OverlayLayer, x: u16, y: u16, caps: CapSet) ?*Control {
        const hit = self.hitTest(x, y) orelse return null;
        @import("../semantic/semantic.zig").invokeAction(hit, .invoke, caps) catch {};
        return hit;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const Button = controls.Button;
const StackPanel = controls.StackPanel;
const Cap = core.Cap;

test "OverlayLayer: push/pop/remove/clear stack bookkeeping" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var layer = OverlayLayer{};
    try testing.expect(layer.isEmpty());

    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 3, .h = 1 });
    _ = try layer.push(&b.control, .{ .x = 0, .y = 1, .w = 3, .h = 1 });
    _ = try layer.push(&c.control, .{ .x = 0, .y = 2, .w = 3, .h = 1 });
    try testing.expectEqual(@as(usize, 3), layer.count);
    try testing.expectEqual(&c.control, layer.top().?); // last pushed is the top

    // remove a middle entry preserves order; top is unchanged
    try testing.expect(layer.remove(&b.control));
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expectEqual(&c.control, layer.top().?);
    try testing.expect(!layer.remove(&b.control)); // already gone

    const popped = layer.pop().?;
    try testing.expectEqual(&c.control, popped.control); // pop returns the top
    layer.clear();
    try testing.expect(layer.isEmpty());
    try testing.expectEqual(@as(?*Control, null), layer.top());
}

test "OverlayLayer: push past MAX_OVERLAYS is a loud error.Full" {
    var tb = TextBlock.init("x");
    var layer = OverlayLayer{};
    var i: usize = 0;
    while (i < MAX_OVERLAYS) : (i += 1) _ = try layer.push(&tb.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 });
    try testing.expectError(error.Full, layer.push(&tb.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }));
}

test "OverlayLayer: renders entries OVER the main tree (last-painted-wins)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    // Main tree: a label "MAIN" at the top-left.
    var main = TextBlock.init("MAIN");
    _ = main.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    main.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });

    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    main.control.render(&s);
    try testing.expectEqualStrings("M", s.at(0, 0).glyph()); // main painted

    // An overlay label "POP" pushed over the same cells.
    var pop = TextBlock.init("POP");
    var layer = OverlayLayer{};
    _ = try layer.push(&pop.control, .{ .x = 0, .y = 0, .w = 3, .h = 1 });
    layer.render(&s, core.layout.cell);
    // The overlay overwrote the main label at (0,0)..(2,0).
    try testing.expectEqualStrings("P", s.at(0, 0).glyph());
    try testing.expectEqualStrings("O", s.at(1, 0).glyph());
    try testing.expectEqualStrings("P", s.at(2, 0).glyph());
    // and the entry was arranged at its absolute rect (children land in absolute space)
    try testing.expectEqual(@as(u16, 0), pop.control.rect.x);
}

test "OverlayLayer: stacked overlays — the later push paints over + hit-tests before the earlier" {
    var lower = TextBlock.init("lo");
    var upper = TextBlock.init("up");
    var layer = OverlayLayer{};
    _ = try layer.push(&lower.control, .{ .x = 2, .y = 2, .w = 4, .h = 2 });
    _ = try layer.push(&upper.control, .{ .x = 3, .y = 2, .w = 4, .h = 2 }); // overlaps lower at x=3..5

    var s = try Surface.init(testing.allocator, 20, 6);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // A point inside ONLY lower (x=2) → lower; a point in the overlap (x=4) → upper (topmost).
    try testing.expectEqual(&lower.control, layer.hitTest(2, 2).?);
    try testing.expectEqual(&upper.control, layer.hitTest(4, 2).?);
    // A point outside both overlays → null (the layer doesn't chain to the main tree).
    try testing.expectEqual(@as(?*Control, null), layer.hitTest(15, 5));
}

test "OverlayLayer: hit-tests BEFORE the main tree (overlay over the same cell wins)" {
    // Main button under the overlay; the overlay must claim the click.
    var btn = Button.init("main-btn", &.{.{ .verb = .invoke }});
    var root = StackPanel.init(&.{&btn.control});
    _ = root.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });

    // Overlay covers a SUB-region of the button's row (the first 4 cells) so we can probe both an
    // overlapped cell and a button-only cell.
    var over = TextBlock.init("over");
    var layer = OverlayLayer{};
    _ = try layer.push(&over.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // (0,0) is covered by BOTH the main button and the overlay → combined hit returns the overlay.
    const hit = layer.hitTestCombined(&root.control, 0, 0);
    try testing.expectEqual(&over.control, hit.?);
    // A point on the button BUT outside the overlay (col 6 of the button's row) falls through to the tree.
    try testing.expect(btn.control.rect.contains(6, btn.control.rect.y)); // the button extends past the overlay
    const fall = layer.hitTestCombined(&root.control, 6, btn.control.rect.y);
    try testing.expectEqual(&btn.control, fall.?);
}

var overlay_invoke_count: u32 = 0;
fn overlayInvokeHandler(_: *Control, _: ?*anyopaque) void {
    overlay_invoke_count += 1;
}

test "OverlayLayer.pointerDown: routes a click through the cap-checked invoke" {
    const ADMIN: Cap = 7;
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = overlayInvokeHandler }});
    var layer = OverlayLayer{};
    _ = try layer.push(&btn.control, .{ .x = 1, .y = 1, .w = 8, .h = 1 });
    var s = try Surface.init(testing.allocator, 12, 4);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    overlay_invoke_count = 0;
    // Without the cap: hit is reported but the invoke is denied.
    const h1 = layer.pointerDown(1, 1, .{});
    try testing.expectEqual(&btn.control, h1.?);
    try testing.expectEqual(@as(u32, 0), overlay_invoke_count);
    // With the cap: the handler fires.
    _ = layer.pointerDown(1, 1, .{ .held = &.{ADMIN} });
    try testing.expectEqual(@as(u32, 1), overlay_invoke_count);
    // A miss routes nothing.
    try testing.expectEqual(@as(?*Control, null), layer.pointerDown(11, 3, .{ .held = &.{ADMIN} }));
}

test "OverlayLayer: zero-size entry renders nothing and contains nothing" {
    var tb = TextBlock.init("ghost");
    var layer = OverlayLayer{};
    _ = try layer.push(&tb.control, .{ .x = 0, .y = 0, .w = 0, .h = 0 });
    var s = try Surface.init(testing.allocator, 5, 2);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell); // no crash, paints nothing
    // The "ghost" text never reached the surface — (0,0) is still the fresh blank space, not 'g'.
    try testing.expectEqualStrings(" ", s.at(0, 0).glyph()); // default blank, not the entry's glyph
    try testing.expectEqual(@as(?*Control, null), layer.hitTest(0, 0)); // half-open: empty rect claims nothing
}
