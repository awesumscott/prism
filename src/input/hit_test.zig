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

const Rect = core.Rect;

const Pt = struct { x: i32, y: i32 };

/// The child space of `c` for a point in `c`'s own space: the point less `c`'s `content_view` offset, or
/// null when `c` has a view and the point lies outside its clip (the point then belongs to `c` itself, not
/// to anything it shows). A control with no `content_view` shows its children where it arranged them.
fn intoChildren(c: *const Control, px: i32, py: i32) ?Pt {
    const f = c.vtable.content_view orelse return .{ .x = px, .y = py };
    const cv = f(c);
    if (!cv.clip.containsSigned(px, py)) return null;
    return .{ .x = px - cv.dx, .y = py - cv.dy };
}

/// The TOPMOST (deepest-in-tree, last-painted-wins) control whose SHOWN rect covers `(x, y)`, or `null`
/// if the point is outside `root` entirely. Walks depth-first over `vtable.children()`, translating the
/// point by each `content_view` it descends through (a scrolled `ScrollViewer`, a scrolled native `List`),
/// so a child is compared where it is shown, not where it was arranged; a point outside such a control's
/// clip (its gutter, its frame) hits the control itself. Returns a containing node REGARDLESS of role (a
/// structural group absorbs a hit the way it paints over the area); the caller/router decides whether
/// that node is actionable. Requires a completed `arrange` pass (every `rect` absolute, or, below a
/// `content_view`, in that control's child space). Pure: no allocation, no recursion past tree depth.
pub fn hitTest(root: *Control, x: u16, y: u16) ?*Control {
    return hitInner(root, x, y);
}

/// `hitTest` at a signed point (a pointer outside the surface, a drag): null when it covers nothing.
pub fn hitTestAt(root: *Control, x: i32, y: i32) ?*Control {
    return hitInner(root, x, y);
}

fn hitInner(root: *Control, x: i32, y: i32) ?*Control {
    if (!root.rect.containsSigned(x, y)) return null;
    // The point is inside root. Find the LAST child (paint order) that covers it and recurse; that child's
    // subtree wins over earlier siblings (it painted over them) and over root itself (it painted over it).
    const p = intoChildren(root, x, y) orelse return root;
    const kids = root.vtable.children(root);
    var i: usize = kids.len;
    while (i > 0) {
        i -= 1;
        const child = kids[i];
        // A semantic stub is a leaf only the projections walk (`core.semantic_stub_vtable`): never a hit target.
        if (child.vtable == &core.semantic_stub_vtable) continue;
        if (child.rect.containsSigned(p.x, p.y)) {
            // The last covering child claims the point. Its own walk is authoritative — even if it bottoms
            // out at itself (point in its rect, none of its children) we do NOT retreat to an earlier
            // sibling, because this child painted opaquely over that region.
            return hitInner(child, p.x, p.y) orelse child;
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
/// deepest control on the path from root to `target` whose vtable sets `activate_at` (or `null` if none).
/// We capture it on the way DOWN so the target and its handler come from ONE walk and can never disagree
/// about which control is under the point (`Control.parent` exists, but a walk up from the target would
/// repeat the descent's shown-geometry decisions).
///
/// `handler_x`/`handler_y` are the click point in the HANDLER's own space: the space its `rect` is in,
/// i.e. the point after every enclosing `content_view` shift (a TreeView inside a scrolled ScrollViewer
/// compares a click against its arranged rect, which is child space, not the surface point). Meaningful
/// only when `pointer_handler` is set.
pub const Hit = struct { target: *Control, pointer_handler: ?*Control, handler_x: u16 = 0, handler_y: u16 = 0 };

const Carry = struct { c: ?*Control = null, x: u16 = 0, y: u16 = 0 };

/// `hitTest`, but also threads the nearest `activate_at`-bearing ancestor of the hit. Same last-painted-
/// wins recursion as `hitTest` (kept in ONE walk so hover and click can never disagree about what's under
/// the point). `carry` is the best `activate_at` bearer seen so far on this path (the deeper one wins).
fn hitPathInner(root: *Control, x: i32, y: i32, carry: Carry) ?Hit {
    if (!root.rect.containsSigned(x, y)) return null;
    // `containsSigned` against a u16-origin rect keeps x,y inside u16 here.
    const here: Carry = if (root.vtable.activate_at != null) .{ .c = root, .x = @intCast(x), .y = @intCast(y) } else carry;
    const p = intoChildren(root, x, y) orelse return mkHit(root, here);
    const kids = root.vtable.children(root);
    var i: usize = kids.len;
    while (i > 0) {
        i -= 1;
        const child = kids[i];
        // A semantic stub is a leaf only the projections walk (`core.semantic_stub_vtable`): never a hit target.
        if (child.vtable == &core.semantic_stub_vtable) continue;
        if (child.rect.containsSigned(p.x, p.y)) {
            // The last covering child claims the point (it painted over earlier siblings + the parent).
            return hitPathInner(child, p.x, p.y, here) orelse mkHit(child, here);
        }
    }
    return mkHit(root, here); // structural groups absorb the hit
}

fn mkHit(target: *Control, from: Carry) Hit {
    return .{ .target = target, .pointer_handler = from.c, .handler_x = from.x, .handler_y = from.y };
}

/// Hit-test `(x, y)` and capture the `activate_at`-bearing ancestor in one descent. `null` if the point
/// missed the tree. `pointer_handler` is the fallback `pointerDown` routes a non-`.invoke` click to.
pub fn hitTestPath(root: *Control, x: u16, y: u16) ?Hit {
    return hitPathInner(root, x, y, .{});
}

/// Click routing — the click twin of the FocusRing's keyboard dispatch. Hit-test `(x, y)`, then:
///   1. if the hit control offers an `.invoke` action, fire it through `invokeAction` under `caps` (the
///      SAME cap-check the semantic projection uses to hide it — a pointer click is enforced identically
///      to an agent's verb; a hit whose invoke the viewer can't observe is `Denied` and no-ops); ELSE
///   2. on `ActionNotFound` ONLY (a hit with no `.invoke` — a TreeView row, a bare group/label), fall
///      back to the nearest `activate_at`-bearing ancestor (captured during the hit-walk) and let IT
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
            _ = h.vtable.activate_at.?(h, hit.handler_x, hit.handler_y, caps);
        },
        error.Denied => {}, // a cap denial no-ops — it must NOT fall through to activate_at (enforcement)
        error.Disabled, error.NoHandler => {}, // a disabled control, or an invoke nothing is wired to: a click does nothing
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

test "hitTest: a semantic stub child is never the hit, even where its rect covers the point (01M9RY7G1)" {
    var stub = Control{ .vtable = &core.semantic_stub_vtable, .role = .menuitem, .rect = .{ .x = 1, .y = 1, .w = 4, .h = 1 } };
    var kids = [_]*Control{&stub};
    const H = struct {
        var k: []const *Control = &.{};
        fn ch(_: *Control) []const *Control {
            return k;
        }
    };
    H.k = &kids;
    const vt = Control.VTable{ .measure = core.noopMeasure, .arrange = core.noopArrange, .render = core.noopRender, .children = H.ch };
    var root = Control{ .vtable = &vt, .rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 } };
    stub.parent = &root;
    try testing.expect(hitTest(&root, 2, 1) == &root);
    const h = hitTestPath(&root, 2, 1).?;
    try testing.expect(h.target == &root);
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

var disabled_hits: u32 = 0;
fn disabledHit(_: *Control, _: ?*anyopaque) void {
    disabled_hits += 1;
}

test "pointerDown: a click on a DISABLED control runs no handler (and does not fall through to activate_at)" {
    var btn = Button.init("go", &.{.{ .verb = .invoke, .handler = disabledHit }});
    btn.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 1 };
    disabled_hits = 0;
    _ = pointerDown(&btn.control, 1, 0, .{});
    try testing.expectEqual(@as(u32, 1), disabled_hits); // enabled: the click invokes
    btn.control.sem_state.disabled = true;
    _ = pointerDown(&btn.control, 1, 0, .{});
    try testing.expectEqual(@as(u32, 1), disabled_hits); // disabled: nothing runs
}

test "pointerDown: routes the click through invokeAction (held cap fires, unheld is denied)" {
    const ADMIN: Cap = @fromBackingInt(@intCast(1));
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

test "pointerDown: a hit with NO .invoke falls back to the nearest activate_at ancestor (the click=key wire)" {
    // A group that sets activate_at, with a plain (no-action, no-activate_at) label child. A click on the
    // child hit-tests onto the LABEL (deepest), but the fallback routes to the activate_at-bearing GROUP —
    // captured during the SAME descent as the hit (see `Hit`'s doc for why not a walk up `parent`).
    var lbl = TextBlock.init("row");
    var root = StackPanel.init(&.{&lbl.control});
    root.control.vtable = blk: {
        // shadow the StackPanel vtable with one that adds activate_at (struct copy + field set)
        const Local = struct {
            var vt: core.Control.VTable = undefined;
        };
        Local.vt = root.control.vtable.*;
        Local.vt.activate_at = testOnPointer;
        break :blk &Local.vt;
    };
    _ = root.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });

    on_pointer_fired = 0;
    const hit = pointerDown(&root.control, lbl.control.rect.x, lbl.control.rect.y, .{});
    try testing.expect(hit == &lbl.control); // still reports the deepest hit (the label)
    try testing.expectEqual(@as(u32, 1), on_pointer_fired); // …but the ANCESTOR's activate_at activated it
    try testing.expectEqual(lbl.control.rect.x, on_pointer_last_xy.x); // absolute coords passed through
    try testing.expectEqual(lbl.control.rect.y, on_pointer_last_xy.y);
}

test "pointerDown: a DENIED .invoke does NOT fall through to activate_at (cap enforcement, no bypass)" {
    const ADMIN: Cap = @fromBackingInt(@intCast(1));
    // A button with a cap-gated .invoke AND an activate_at: a click with no caps must DENY the invoke and
    // NOT silently re-route to activate_at (a cap denial that fell through would be an enforcement hole).
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = hitInvokeHandler }});
    btn.control.vtable = blk: {
        const Local = struct {
            var vt: core.Control.VTable = undefined;
        };
        Local.vt = btn.control.vtable.*;
        Local.vt.activate_at = testOnPointer;
        break :blk &Local.vt;
    };
    var root = StackPanel.init(&.{&btn.control});
    _ = root.control.measure(.{ .w = 12, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 3 });

    on_pointer_fired = 0;
    hit_invoke_count = 0;
    _ = pointerDown(&root.control, btn.control.rect.x, btn.control.rect.y, .{}); // no caps → Denied
    try testing.expectEqual(@as(u32, 0), hit_invoke_count); // the invoke handler did NOT run (denied)
    try testing.expectEqual(@as(u32, 0), on_pointer_fired); // and activate_at did NOT fire (no bypass)
}

test "hitTestPath: captures the deepest activate_at-bearing ancestor on the descent" {
    var lbl = TextBlock.init("x");
    var root = StackPanel.init(&.{&lbl.control});
    _ = root.control.measure(.{ .w = 8, .h = 2 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 2 });
    // No activate_at anywhere ⇒ pointer_handler is null, target is the hit.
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

// ── shown geometry: a point is compared where the control is SHOWN (01M8QSBDY) ─────────────────────────

/// 20 single-row TextBlocks in a StackPanel, in a ScrollViewer arranged at y = 5.
const ScrolledRows = struct {
    rows: [20]TextBlock = undefined,
    kids: [20]*Control = undefined,
    sp: StackPanel = undefined,
    sv: controls.ScrollViewer = undefined,
    fn init(self: *ScrolledRows, show_scrollbar: bool) void {
        for (&self.rows, 0..) |*r, i| {
            r.* = TextBlock.init("row");
            self.kids[i] = &r.control;
        }
        self.sp = StackPanel.init(&self.kids);
        self.sv = controls.ScrollViewer.init(testing.allocator, &self.sp.control);
        self.sv.show_scrollbar = show_scrollbar;
        _ = self.sv.control.measure(.{ .w = 8, .h = 6 }, core.layout.cell);
        self.sv.control.arrange(.{ .x = 0, .y = 5, .w = 8, .h = 6 });
    }
};

test "hitTest: a scrolled ScrollViewer answers the row shown under the point, not the row arranged there" {
    var f: ScrolledRows = undefined;
    f.init(false);
    defer f.sv.deinit();
    f.sv.setScroll(0, 3);
    // The viewer's first shown line (y = 5) shows row 3; the rows are arranged at (0, i).
    try testing.expectEqual(@as(?*Control, &f.rows[3].control), hitTest(&f.sv.control, 1, 5));
    try testing.expectEqual(@as(?*Control, &f.rows[8].control), hitTest(&f.sv.control, 1, 10));
    // Unscrolled it is the first row, and the path walk agrees with the plain one.
    f.sv.setScroll(0, 0);
    try testing.expectEqual(@as(?*Control, &f.rows[0].control), hitTest(&f.sv.control, 1, 5));
    f.sv.setScroll(0, 3);
    try testing.expectEqual(@as(?*Control, &f.rows[3].control), hitTestPath(&f.sv.control, 1, 5).?.target);
}

test "hitTest: a point in the ScrollViewer's gutter hits the viewer, not the row shown beside it" {
    var f: ScrolledRows = undefined;
    f.init(true);
    defer f.sv.deinit();
    f.sv.setScroll(0, 3);
    try testing.expectEqual(@as(?*Control, &f.rows[3].control), hitTest(&f.sv.control, 2, 5));
    try testing.expectEqual(@as(?*Control, &f.sv.control), hitTest(&f.sv.control, 7, 5)); // the gutter column
    try testing.expectEqual(@as(?*Control, &f.sv.control), hitTestPath(&f.sv.control, 7, 5).?.target);
    // Past the viewer is a miss, as before.
    try testing.expect(hitTest(&f.sv.control, 1, 11) == null);
}

fn nativeListCtx(pm: *const core.PixelMetrics) core.LayoutContext {
    const px = @import("../render/pixel_surface.zig");
    return px.layoutContextNative(px.font8x8_metrics, pm);
}

test "hitTest: a scrolled native List answers the row shown under the point; its frame hits the List" {
    var buf: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "i0", "i1", "i2", "i3", "i4", "i5", "i6", "i7", "i8", "i9" };
    var list = try controls.List.init(fba.allocator(), &items);
    const pm = core.PixelMetrics{}; // bevel 2 + pad 4 = 6; font8x8 line height 8
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeListCtx(&pm)); // 3 rows fit
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    list.setSelected(9, false); // scroll_top follows: rows 7, 8, 9 are shown
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    try testing.expectEqual(@as(usize, 7), list.win.top);
    // Row 9 is painted at inner.y + 2 * 8 = 22; row 7 at 6.
    try testing.expectEqual(@as(?*Control, list.kids[9]), hitTest(&list.control, 10, 24));
    try testing.expectEqual(@as(?*Control, list.kids[7]), hitTest(&list.control, 10, 6));
    // The frame (left of the inner field, above its first row) is the List's.
    try testing.expectEqual(@as(?*Control, &list.control), hitTest(&list.control, 2, 24));
    try testing.expectEqual(@as(?*Control, &list.control), hitTest(&list.control, 10, 3));
    // So is the slack under the last whole row.
    try testing.expectEqual(@as(?*Control, &list.control), hitTest(&list.control, 10, 32));
}

test "hitTest: an unscrolled native List still answers its first row where it is painted" {
    var buf: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "i0", "i1", "i2", "i3", "i4" };
    var list = try controls.List.init(fba.allocator(), &items);
    const pm = core.PixelMetrics{};
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeListCtx(&pm));
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    try testing.expectEqual(@as(?*Control, list.kids[0]), hitTest(&list.control, 10, 7));
    try testing.expectEqual(@as(?*Control, list.kids[1]), hitTest(&list.control, 10, 15));
}
