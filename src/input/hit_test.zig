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
    return applyHover(hitTest(root, x, y), prev);
}

/// The TRANSITION half of `pointerMove`, split out so a caller that resolves the hit over a FOREST
/// rather than one root (the overlay z-stack: `OverlayLayer.pointerMove`, and the C ABI's host-embed
/// seam through it) applies the identical rule instead of re-deriving it. Given the control under the
/// pointer and the one currently flagged, move the `hovered` flag and mark BOTH the loser and the
/// gainer `.visual` dirty; a hit equal to `prev` is a no-op (no re-dirty), which is what makes a
/// high-rate move stream cost one repaint per TRANSITION rather than one per move. Returns the new
/// hovered control (feed back as `prev`). Pure apart from the two flag writes; no allocation.
pub fn applyHover(hit: ?*Control, prev: ?*Control) ?*Control {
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

/// A hit with the routed-pointer fallback target captured during the SAME descent that found it.
/// `target` is the topmost control under the point (what `hitTest` returns); `pointer_handler` is the
/// deepest control on the path from root to `target` whose vtable sets `on_pointer` (or `null` if none).
/// We capture it on the way DOWN because `Control` has no parent pointer — there is nothing to walk up.
pub const Hit = struct { target: *Control, pointer_handler: ?*Control };

/// `hitTest`, but also threads the nearest `on_pointer`-bearing ancestor of the hit. Same last-painted-
/// wins recursion as `hitTest` (kept in ONE walk so hover and click can never disagree about what's under
/// the point). `carry` is the best `on_pointer` bearer seen so far on this path (the deeper one wins).
fn hitPathInner(root: *Control, x: u16, y: u16, carry: ?*Control) ?Hit {
    if (!root.rect.contains(x, y)) return null;
    const here: ?*Control = if (root.vtable.on_pointer != null) root else carry;
    const kids = root.vtable.children(root);
    var i: usize = kids.len;
    while (i > 0) {
        i -= 1;
        const child = kids[i];
        if (child.rect.contains(x, y)) {
            // The last covering child claims the point (it painted over earlier siblings + the parent).
            return hitPathInner(child, x, y, here) orelse Hit{ .target = child, .pointer_handler = here };
        }
    }
    return Hit{ .target = root, .pointer_handler = here }; // structural groups absorb the hit
}

/// Hit-test `(x, y)` and capture the `on_pointer`-bearing ancestor in one descent. `null` if the point
/// missed the tree. `pointer_handler` is the fallback `pointerDown` routes a non-`.invoke` click to.
pub fn hitTestPath(root: *Control, x: u16, y: u16) ?Hit {
    return hitPathInner(root, x, y, null);
}

/// Click routing — the click twin of the FocusRing's keyboard dispatch. Hit-test `(x, y)`, then:
///   1. if the hit control offers an `.invoke` action, fire it through `invokeAction` under `caps` (the
///      SAME cap-check the semantic projection uses to hide it — a pointer click is enforced identically
///      to an agent's verb; a hit whose invoke the viewer can't observe is `Denied` and no-ops); ELSE
///   2. on `ActionNotFound` ONLY (a hit with no `.invoke` — a TreeView row, a bare group/label), fall
///      back to the nearest `on_pointer`-bearing ancestor (captured during the hit-walk) and let IT
///      activate the click the way keyboard Enter would (TreeView: set the cursor to the clicked row +
///      toggle). A `Denied` from a real `.invoke` NEVER reaches the fallback — a cap denial must not
///      silently re-route to an unguarded handler.
/// Returns the hit control (whatever the outcome) so the caller can update focus/selection, or `null` if
/// the point missed the tree.
pub fn pointerDown(root: *Control, x: u16, y: u16, caps: CapSet) ?*Control {
    const hit = hitTestPath(root, x, y) orelse return null;
    invokeAction(hit.target, .invoke, caps) catch |err| switch (err) {
        // No invoke action on the hit ⇒ try the routed-pointer handler (the TreeView for a TreeItem hit).
        error.ActionNotFound => if (hit.pointer_handler) |h| {
            _ = h.vtable.on_pointer.?(h, x, y, caps);
        },
        error.Denied => {}, // a cap denial no-ops — it must NOT fall through to on_pointer (enforcement)
    };
    return hit.target;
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

var on_pointer_fired: u32 = 0;
var on_pointer_last_xy: struct { x: u16, y: u16 } = .{ .x = 0, .y = 0 };
fn testOnPointer(_: *Control, x: u16, y: u16, _: CapSet) bool {
    on_pointer_fired += 1;
    on_pointer_last_xy = .{ .x = x, .y = y };
    return true;
}

test "pointerDown: a hit with NO .invoke falls back to the nearest on_pointer ancestor (the click=key wire)" {
    // A group that sets on_pointer, with a plain (no-action, no-on_pointer) label child. A click on the
    // child hit-tests onto the LABEL (deepest), but the fallback routes to the on_pointer-bearing GROUP —
    // captured during the SAME descent (Control has no parent pointer to walk up).
    var lbl = TextBlock.init("row");
    var root = StackPanel.init(&.{&lbl.control});
    root.control.vtable = blk: {
        // shadow the StackPanel vtable with one that adds on_pointer (struct copy + field set)
        const Local = struct {
            var vt: core.Control.VTable = undefined;
        };
        Local.vt = root.control.vtable.*;
        Local.vt.on_pointer = testOnPointer;
        break :blk &Local.vt;
    };
    _ = root.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });

    on_pointer_fired = 0;
    const hit = pointerDown(&root.control, lbl.control.rect.x, lbl.control.rect.y, .{});
    try testing.expect(hit == &lbl.control); // still reports the deepest hit (the label)
    try testing.expectEqual(@as(u32, 1), on_pointer_fired); // …but the ANCESTOR's on_pointer activated it
    try testing.expectEqual(lbl.control.rect.x, on_pointer_last_xy.x); // absolute coords passed through
    try testing.expectEqual(lbl.control.rect.y, on_pointer_last_xy.y);
}

test "pointerDown: a DENIED .invoke does NOT fall through to on_pointer (cap enforcement, no bypass)" {
    const ADMIN: Cap = 1;
    // A button with a cap-gated .invoke AND an on_pointer: a click with no caps must DENY the invoke and
    // NOT silently re-route to on_pointer (a cap denial that fell through would be an enforcement hole).
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = hitInvokeHandler }});
    btn.control.vtable = blk: {
        const Local = struct {
            var vt: core.Control.VTable = undefined;
        };
        Local.vt = btn.control.vtable.*;
        Local.vt.on_pointer = testOnPointer;
        break :blk &Local.vt;
    };
    var root = StackPanel.init(&.{&btn.control});
    _ = root.control.measure(.{ .w = 12, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 3 });

    on_pointer_fired = 0;
    hit_invoke_count = 0;
    _ = pointerDown(&root.control, btn.control.rect.x, btn.control.rect.y, .{}); // no caps → Denied
    try testing.expectEqual(@as(u32, 0), hit_invoke_count); // the invoke handler did NOT run (denied)
    try testing.expectEqual(@as(u32, 0), on_pointer_fired); // and on_pointer did NOT fire (no bypass)
}

test "hitTestPath: captures the deepest on_pointer-bearing ancestor on the descent" {
    var lbl = TextBlock.init("x");
    var root = StackPanel.init(&.{&lbl.control});
    _ = root.control.measure(.{ .w = 8, .h = 2 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 2 });
    // No on_pointer anywhere ⇒ pointer_handler is null, target is the hit.
    const h0 = hitTestPath(&root.control, lbl.control.rect.x, lbl.control.rect.y) orelse unreachable;
    try testing.expect(h0.target == &lbl.control);
    try testing.expect(h0.pointer_handler == null);
    // A miss returns null entirely.
    try testing.expect(hitTestPath(&root.control, 99, 99) == null);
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
