//! hit_test — pointer hit-testing + pointer routing over the ARRANGED control tree. Pure functions, no
//! allocation, no OS calls: given a root whose `arrange` pass has already run (every `Control.rect` is
//! the absolute screen geometry), map a pointer `(x, y)` to the control under it and route a click/hover.
//!
//! The library half of Enix "M1.5" + the prereq for `runApp` window/native pointer modes: the compositor
//! and the win32/terminal backends own the pointer device and call these to turn a coordinate into a
//! semantic action. Routing REUSES `invokeAction` — projection is discovery, invoke is enforcement — so a
//! pointer click is cap-checked exactly like an agent's verb (a guessed/hovered hit never bypasses the cap).
//!
//! ── design rulings (self-red-teamed) ──────────────────────────────────────────────────────────────
//!  * Last-painted-wins: paint order is children()-order (later siblings paint over earlier) and a child
//!    paints over its parent. So the hit is the DEEPEST node under the point, and among overlapping
//!    siblings the LAST in children()-order that covers the point. We pick the last covering child and
//!    recurse into it; we do NOT fall back to an earlier sibling if that recursion bottoms out — the later
//!    sibling painted opaquely over it (Canvas/DockPanel overlap). This matches what the eye sees.
//!  * Structural groups DO absorb hits: `hitTest` returns the topmost CONTAINING node whatever its role —
//!    a `.group` panel with no actions is a valid hit (returned as itself when no child claims the point).
//!    Rationale: containment info (which window/region/panel) is what the compositor needs; throwing it
//!    away to return null would lose it. Actionability is the ROUTER's call, not the hit-tester's:
//!    `pointerDown` simply finds no `.invoke` action on a bare group and no-ops.
//!  * Visibility falls out for free: panels/Expander/TabControl exclude hidden/collapsed children from
//!    `children()`, so a hit walk over `children()` never lands in an invisible subtree.
//!  * A point outside the root → null. A zero-size rect contains nothing (half-open `contains`).

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const CapSet = core.CapSet;
const invokeAction = @import("../semantic/semantic.zig").invokeAction;

/// The TOPMOST (deepest-in-tree, last-painted-wins) control whose arranged `rect` covers `(x, y)`, or
/// `null` if the point is outside `root` entirely. Walks depth-first over `vtable.children()`. Returns a
/// containing node REGARDLESS of role (a structural group absorbs a hit the way it paints over the area);
/// the caller/router decides whether that node is actionable. Requires a completed `arrange` pass (every
/// `rect` absolute). Pure: no allocation, no recursion past tree depth.
pub fn hitTest(root: *Control, x: u16, y: u16) ?*Control {
    if (!root.rect.contains(x, y)) return null;
    // The point is inside root. Find the LAST child (paint order) that covers it and recurse; that child's
    // subtree wins over earlier siblings (it painted over them) and over root itself (it painted over it).
    const kids = root.vtable.children(root);
    var i: usize = kids.len;
    while (i > 0) {
        i -= 1;
        const child = kids[i];
        if (child.rect.contains(x, y)) {
            // The last covering child claims the point. Its own walk is authoritative — even if it bottoms
            // out at itself (point in its rect, none of its children) we do NOT retreat to an earlier
            // sibling, because this child painted opaquely over that region.
            return hitTest(child, x, y) orelse child;
        }
    }
    return root; // inside root, no child covers it ⇒ root is the hit (structural groups absorb)
}

/// Hover routing: hit-test `(x, y)`, move the `hovered` semantic flag to the hit control, and report
/// whether the hovered control CHANGED (so the caller can `invalidate(.visual)` only on a transition,
/// not every mouse-move). `prev` is the control currently flagged hovered (the caller threads it across
/// calls), or `null` if none. On a move off every control (point outside root) the hit is `null` and the
/// previous hover is cleared. Marks `.visual` dirty on both the control losing and the control gaining
/// hover so a cell/pixel backend repaints them. Returns the new hovered control (feed back as `prev`).
///
/// Usage: `state.hovered = pointerMove(root, x, y, state.hovered);`
pub fn pointerMove(root: *Control, x: u16, y: u16, prev: ?*Control) ?*Control {
    const hit = hitTest(root, x, y);
    if (hit == prev) return prev; // no transition: nothing to invalidate
    if (prev) |p| {
        p.sem_state.hovered = false;
        p.invalidate(.visual);
    }
    if (hit) |h| {
        h.sem_state.hovered = true;
        h.invalidate(.visual);
    }
    return hit;
}

/// Click routing: hit-test `(x, y)` and, if the hit control offers an `.invoke` action, fire it through
/// `invokeAction` under `caps` (the SAME cap-check the semantic projection uses to hide it — a pointer
/// click is enforced identically to an agent's verb; a click on a control whose invoke the viewer can't
/// observe is `Denied` and no-ops). Returns the hit control (whatever the invoke outcome) so the caller
/// can update focus/selection, or `null` if the point missed the tree. A hit with no `.invoke` action
/// (a bare group/label) returns the control and fires nothing.
pub fn pointerDown(root: *Control, x: u16, y: u16, caps: CapSet) ?*Control {
    const hit = hitTest(root, x, y) orelse return null;
    invokeAction(hit, .invoke, caps) catch {}; // ActionNotFound / Denied ⇒ no effect (cap-gated)
    return hit;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const StackPanel = controls.StackPanel;
const Button = controls.Button;
const Canvas = controls.Canvas;
const CanvasPos = controls.CanvasPos;
const Cap = core.Cap;
const Action = core.Action;

test "Rect.contains: half-open edges, zero-size empty" {
    const r = core.Rect{ .x = 2, .y = 3, .w = 4, .h = 5 };
    try testing.expect(r.contains(2, 3)); // top-left corner included
    try testing.expect(r.contains(5, 7)); // bottom-right INTERIOR (x+w-1, y+h-1)
    try testing.expect(!r.contains(6, 3)); // x+w excluded (half-open)
    try testing.expect(!r.contains(2, 8)); // y+h excluded
    try testing.expect(!r.contains(1, 3)); // left of
    const z = core.Rect{ .x = 1, .y = 1, .w = 0, .h = 0 };
    try testing.expect(!z.contains(1, 1)); // zero-extent contains nothing
}

test "hitTest: point outside root → null" {
    var a = TextBlock.init("a");
    var root = StackPanel.init(&.{&a.control});
    _ = root.control.measure(.{ .w = 10, .h = 4 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    try testing.expect(hitTest(&root.control, 99, 99) == null);
    try testing.expect(hitTest(&root.control, 0, 4) == null); // half-open bottom edge
}

test "hitTest: deepest containing leaf wins over its parent" {
    var a = TextBlock.init("aaa");
    var b = TextBlock.init("bbb");
    var root = StackPanel.init(&.{ &a.control, &b.control });
    // StackPanel stacks vertically; arrange gives each child a row (after measure sizes them).
    _ = root.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    // Whatever the exact row split, a point inside child a's rect resolves to a (a leaf), not root.
    const hit = hitTest(&root.control, a.control.rect.x, a.control.rect.y);
    try testing.expect(hit == &a.control);
    try testing.expect(hit != &root.control);
}

test "hitTest: structural group absorbs a hit no child claims (returns the panel itself)" {
    // A canvas with one small child; a point inside the panel but outside the child returns the panel.
    var child = TextBlock.init("x");
    const positions = [_]CanvasPos{.{ .x = 0, .y = 0 }};
    var cv = Canvas.init(&.{&child.control});
    cv.positions = &positions;
    _ = cv.control.measure(.{ .w = 20, .h = 20 }, core.layout.cell);
    cv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 20 });
    // Far corner of the panel, well past the 1-cell child at (0,0).
    const hit = hitTest(&cv.control, 18, 18);
    try testing.expect(hit == &cv.control); // the group absorbs it, not null
}

test "hitTest: overlapping siblings — the LAST in paint order wins" {
    // Two canvas children placed at the SAME spot; the later one paints over the earlier → it wins.
    var under = Button.init("under", &.{.{ .verb = .invoke }});
    var over = Button.init("over", &.{.{ .verb = .invoke }});
    const positions = [_]CanvasPos{ .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 1 } };
    var cv = Canvas.init(&.{ &under.control, &over.control });
    cv.positions = &positions;
    _ = cv.control.measure(.{ .w = 30, .h = 10 }, core.layout.cell);
    cv.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 10 });
    // Both occupy the overlap; the later sibling (over) is the topmost.
    const hit = hitTest(&cv.control, over.control.rect.x, over.control.rect.y);
    try testing.expect(hit == &over.control);
}

var hit_invoke_count: u32 = 0;
fn hitInvokeHandler(_: *Control, _: ?*anyopaque) void {
    hit_invoke_count += 1;
}

test "pointerDown: routes the click through invokeAction (held cap fires, unheld is denied)" {
    const ADMIN: Cap = 1;
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = hitInvokeHandler }});
    var root = StackPanel.init(&.{&btn.control});
    _ = root.control.measure(.{ .w = 12, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 3 });
    const px = btn.control.rect.x;
    const py = btn.control.rect.y;

    // No caps held: the click hits the button but the invoke is Denied (cap enforcement, not just hiding).
    hit_invoke_count = 0;
    const h1 = pointerDown(&root.control, px, py, .{});
    try testing.expect(h1 == &btn.control); // still reports the hit
    try testing.expectEqual(@as(u32, 0), hit_invoke_count); // but the handler did NOT run

    // Holding ADMIN: the same click fires the handler.
    const h2 = pointerDown(&root.control, px, py, .{ .held = &.{ADMIN} });
    try testing.expect(h2 == &btn.control);
    try testing.expectEqual(@as(u32, 1), hit_invoke_count);

    // A miss routes nothing and returns null.
    try testing.expect(pointerDown(&root.control, 99, 99, .{ .held = &.{ADMIN} }) == null);
    try testing.expectEqual(@as(u32, 1), hit_invoke_count);
}

test "pointerDown: a hit with no .invoke action returns the control and fires nothing" {
    var lbl = TextBlock.init("plain"); // a label: no actions
    var root = StackPanel.init(&.{&lbl.control});
    _ = root.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    const hit = pointerDown(&root.control, lbl.control.rect.x, lbl.control.rect.y, .{});
    try testing.expect(hit == &lbl.control); // returned, just nothing to invoke
}

test "pointerMove: sets hover on the hit, clears prev, reports the transition" {
    var a = Button.init("a", &.{.{ .verb = .invoke }});
    var b = Button.init("b", &.{.{ .verb = .invoke }});
    const positions = [_]CanvasPos{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 } };
    var cv = Canvas.init(&.{ &a.control, &b.control });
    cv.positions = &positions;
    _ = cv.control.measure(.{ .w = 30, .h = 4 }, core.layout.cell);
    cv.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 4 });

    // Move onto a: hovered set on a, returned as the new hovered.
    a.control.invalidate(.visual);
    a.control.needs_render = false; // clear to observe the invalidation on the gain
    var hov = pointerMove(&cv.control, a.control.rect.x, a.control.rect.y, null);
    try testing.expect(hov == &a.control);
    try testing.expect(a.control.sem_state.hovered);
    try testing.expect(a.control.needs_render); // gaining hover invalidates .visual

    // Move onto b: a's hover clears, b's sets — a transition.
    a.control.needs_render = false;
    b.control.needs_render = false;
    hov = pointerMove(&cv.control, b.control.rect.x, b.control.rect.y, hov);
    try testing.expect(hov == &b.control);
    try testing.expect(!a.control.sem_state.hovered); // cleared
    try testing.expect(b.control.sem_state.hovered); // set
    try testing.expect(a.control.needs_render and b.control.needs_render); // both repainted

    // Move within b (same control): NO transition, nothing re-invalidated.
    b.control.needs_render = false;
    hov = pointerMove(&cv.control, b.control.rect.x, b.control.rect.y, hov);
    try testing.expect(hov == &b.control);
    try testing.expect(!b.control.needs_render); // unchanged ⇒ not re-dirtied

    // Move off every control: hover clears, returns null.
    hov = pointerMove(&cv.control, 99, 99, hov);
    try testing.expect(hov == null);
    try testing.expect(!b.control.sem_state.hovered);
}

test "pointerMove: no-op when the hit is unchanged and there was no prev (point misses, stays null)" {
    var a = TextBlock.init("a");
    var root = StackPanel.init(&.{&a.control});
    _ = root.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    const hov = pointerMove(&root.control, 99, 99, null);
    try testing.expect(hov == null);
}

test "hitTest: nested panels resolve to the deepest leaf" {
    var leaf = Button.init("deep", &.{.{ .verb = .invoke }});
    var inner = StackPanel.init(&.{&leaf.control});
    var outer = StackPanel.init(&.{&inner.control});
    _ = outer.control.measure(.{ .w = 16, .h = 4 }, core.layout.cell);
    outer.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 4 });
    const hit = hitTest(&outer.control, leaf.control.rect.x, leaf.control.rect.y);
    try testing.expect(hit == &leaf.control); // through outer → inner → leaf
}
