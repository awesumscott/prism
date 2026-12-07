//! `window_leaf` — the OPAQUE-PIXEL tiling leaf (Enix's tiling-as-prism.md §"Two pieces that aren't free" #1).
//!
//! `RemotePane` (its sibling in `remote_pane.zig`) embeds a peer's *semantic* projection — perfect for a
//! prism-native peer, useless for a program that only blits pixels (a game, a raw-framebuffer app). General
//! tiling needs the other leaf kind: a GEOMETRY-ONLY control that carries a window handle, receives an
//! arranged rect from the prism layout pass, and lets the compositor pixel-composite that window's backing
//! into the rect — exactly as `recomposeTilingBand` does today. This is the KEYSTONE of tiling-as-prism: it
//! is what lets a prism control tree drive the WM's tiling geometry for an ARBITRARY program (not just prism
//! peers), and it is the lighter half of the deferred `01KVQ9G85` opaque-pixel-embedding path — lighter
//! because the compositor ALREADY composites window backings into rects; the only new work is letting a
//! prism leaf CARRY a handle + receive an arranged rect, not a new pixel pipeline.
//!
//! **Platform-free, like every prism control.** `WindowLeaf` holds an OPAQUE `handle` (a compositor window
//! id — prism never dereferences it) and an `incarnation` (identity guard, below). It draws NOTHING on a
//! cell `Surface`: its pixels are the remote window's backing, which only the compositor can blit. `render`
//! is a deliberate no-op — the leaf contributes GEOMETRY (an arranged rect the compositor reads via
//! `paneRect`), not cells. So the whole file is host-testable with zero syscalls: the tests assert the
//! arranged rect, the greedy measure, the identity/incarnation predicates, and the vtable-keyed downcast the
//! compositor uses.
//!
//! **The incarnation guard (Enix's tiling-as-prism.md; the design's now-retired open-question "WindowLeaf ↔
//! ring/backing lifecycle").** A window handle is a winpool SLOT; a died-and-reused slot hosts a DIFFERENT
//! window incarnation with a bumped `WinInfo.incarnation` (winpool's alloc-only slot-reuse token —
//! resize-INVARIANT, and DELIBERATELY DISTINCT from `WinInfo.epoch`, the resize-sensitive pixel-stride
//! token the compositor's `pane_win_epoch` mouse-hit guard uses — see winpool's `Epoch`/`Incarnation`
//! split, 01KWHRTG4). A leaf bound to `(handle, incarnation)` must therefore refuse to inherit a pane whose
//! incarnation has moved on — else a stale leaf would composite the NEW window's backing into the OLD
//! leaf's rect. A top-level RESIZE bumps `epoch` but NOT `incarnation`, so it must NOT trip this guard: a
//! resize is the SAME incarnation, same pane, same leaf — only a genuine slot reuse (alloc) does.
//! `isStale(current_incarnation)` is that refusal: the compositor checks it before blitting and skips (or
//! rebinds) a stale leaf.

const std = @import("std");
const core = @import("../core/core.zig");

const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

/// A geometry-only tiling leaf: it carries a remote window's identity and receives an arranged rect, into
/// which the COMPOSITOR (not this control) pixel-composites the window's backing. Composes like any other
/// control — a `SplitView` half, a node in the WM's prism tiling tree — but paints no cells of its own.
pub const WindowLeaf = struct {
    /// A compositor window handle (the winpool SLOT id), distinct from `Incarnation` so the two cannot be swapped.
    pub const WinHandle = enum(u32) { _ };
    /// A winpool incarnation counter (`WinInfo.incarnation`), distinct from `WinHandle`.
    pub const Incarnation = enum(u32) { _ };

    control: Control,
    /// The compositor window handle whose backing fills this leaf's arranged rect. Opaque to prism — it is
    /// the winpool SLOT id the compositor blits from; prism never dereferences it. Addresses the window by
    /// HANDLE, never by focus (the same discipline `RemotePane` follows: an embedded leaf is never `focused`).
    handle: WinHandle,
    /// The winpool incarnation (`WinInfo.incarnation`, bumped ONLY on alloc — resize-INVARIANT, 01KWHRTG4)
    /// this leaf was bound to. The IDENTITY guard: a slot reused by a new window bumps its incarnation, so
    /// a leaf whose `incarnation` no longer matches the live one must not inherit the pane (`isStale`). A
    /// top-level RESIZE bumps the winpool `epoch` (the pixel-stride token) but NOT `incarnation` — the SAME
    /// incarnation, so this guard must NOT fire on a mere resize. Bound at `init`/`rebind` time from the
    /// compositor's current incarnation for `handle`.
    incarnation: Incarnation,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // NOT owner_draw and NOT a native widget: the leaf paints no cells and maps to no toolkit widget —
        // its pixels are the remote window's backing, composited by the compositor into `control.rect`. A
        // layout-only backend leaves it blank on purpose (the compositor fills it); the cell path is a no-op.
    };

    /// Bind a leaf to remote window `handle` at winpool `incarnation`. Starts UNARRANGED (its rect is
    /// the zero rect until the first `arrange` pass places it in the tiling tree).
    pub fn init(handle: WinHandle, incarnation: Incarnation) WindowLeaf {
        return .{ .control = .{ .vtable = &vtable, .role = .region }, .handle = handle, .incarnation = incarnation };
    }

    /// `init` from the raw `u32` pair the C ABI (and a foreign compositor) carries: handle first, incarnation second.
    pub fn fromRaw(handle: u32, incarnation: u32) WindowLeaf {
        return init(@fromBackingInt(@intCast(handle)), @fromBackingInt(@intCast(incarnation)));
    }

    /// Re-point this leaf at a (possibly new) window incarnation `(handle, incarnation)` and mark it for
    /// repaint. The reuse path: when a tiling slot is re-tenanted by a fresh incarnation, the layout tree
    /// keeps the leaf node but rebinds its identity so `isStale` clears and the compositor resumes
    /// compositing. A no-op rebind to the SAME identity does not invalidate (nothing changed) — in
    /// particular, a mere RESIZE (incarnation unchanged) is never a rebind.
    pub fn rebind(self: *WindowLeaf, handle: WinHandle, incarnation: Incarnation) void {
        if (self.handle == handle and self.incarnation == incarnation) return;
        self.handle = handle;
        self.incarnation = incarnation;
        self.control.invalidate(.visual); // identity changed ⇒ the compositor re-blits a different backing
    }

    /// True iff this leaf still names the incarnation `current_incarnation` describes for its handle. The
    /// compositor calls this before blitting: a mismatch means the slot was reused by a NEW window (a
    /// bumped winpool incarnation), so this leaf is STALE and must not composite the new window's backing
    /// into the old leaf's rect — the guard against a died-and-reused handle inheriting a stale pane. A
    /// mere resize (incarnation unchanged) must NOT read as stale here — only a genuine slot reuse does.
    pub fn isStale(self: *const WindowLeaf, current_incarnation: Incarnation) bool {
        return self.incarnation != current_incarnation;
    }

    /// True iff this leaf names exactly the incarnation `(handle, incarnation)` — the identity match the
    /// compositor uses to find the leaf for a given live window (handle AND incarnation, so a reused slot
    /// never matches the prior tenant's leaf).
    pub fn matches(self: *const WindowLeaf, handle: WinHandle, incarnation: Incarnation) bool {
        return self.handle == handle and self.incarnation == incarnation;
    }

    /// The arranged rect the compositor pixel-composites the window backing into — the leaf's contribution to
    /// the tiling geometry. Valid only after an `arrange` pass; the zero rect before then.
    pub fn paneRect(self: *const WindowLeaf) Rect {
        return self.control.rect;
    }

    /// Recover a `*WindowLeaf` from a `*Control` iff that control IS a window leaf (vtable-keyed downcast —
    /// the same shape the pixel dispatcher uses to identify a control type). The compositor walks a mixed
    /// prism tree (SplitView internal nodes, WindowLeaf / RemotePane leaves) and uses this to pick out the
    /// leaves it must blit a window backing for, versus the nodes it only descends. Returns null for any
    /// other control type.
    pub fn fromControl(c: *Control) ?*WindowLeaf {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    // ── layout: greedy geometry, no cells ─────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        _ = ctx;
        return avail; // greedy — the leaf fills whatever the parent grants (a SplitView half, the panel), the
        // same greed as RemotePane: a window backing scales to its pane, it has no intrinsic cell size.
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // the base already stored `rect` (== the compositor's blit target); no sub-controls to place.
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        _ = c;
        _ = s; // DELIBERATE no-op: the leaf's pixels are the remote window's backing, composited by the
        // compositor into `control.rect`. On a cell Surface there is nothing to draw (an opaque pixel leaf
        // has no semantic cell projection) — the rect is a hole the compositor fills, never garbage prism paints.
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // a leaf: the window lives across the compositor boundary, not as prism child controls.
    }
};

// ── host tests: geometry, the greedy measure, the incarnation guard, and the compositor's downcast seam ─
const testing = std.testing;
fn H(n: u32) WindowLeaf.WinHandle {
    return @fromBackingInt(@intCast(n));
}
fn I(n: u32) WindowLeaf.Incarnation {
    return @fromBackingInt(@intCast(n));
}
const cell = core.layout.cell;

test "WindowLeaf: greedy measure fills the parent's grant (a window backing scales to its pane)" {
    var leaf = WindowLeaf.init(H(7), I(1));
    const d = leaf.control.measure(.{ .w = 80, .h = 25 }, cell);
    try testing.expectEqual(@as(u16, 80), d.w);
    try testing.expectEqual(@as(u16, 25), d.h);
}

test "WindowLeaf: arrange stores the rect the compositor blits into (paneRect)" {
    var leaf = WindowLeaf.init(H(7), I(1));
    try testing.expectEqual(Rect{}, leaf.paneRect()); // unarranged ⇒ the zero rect
    leaf.control.arrange(.{ .x = 10, .y = 2, .w = 30, .h = 20 });
    try testing.expectEqual(Rect{ .x = 10, .y = 2, .w = 30, .h = 20 }, leaf.paneRect());
    try testing.expectEqual(leaf.control.rect, leaf.paneRect()); // paneRect IS the arranged rect
}

test "WindowLeaf: renders NOTHING on a cell surface (the compositor owns its pixels)" {
    var leaf = WindowLeaf.init(H(3), I(1));
    leaf.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var cells: [@as(usize, 20) * 10]core.Cell = @splat(.{});
    var surface = Surface{ .cells = &cells, .w = 20, .h = 10 };
    leaf.control.render(&surface); // must not crash; must paint no cells
    var x: u16 = 0;
    while (x < surface.w) : (x += 1) {
        var y: u16 = 0;
        while (y < surface.h) : (y += 1) try testing.expect(std.mem.eql(u8, surface.at(x, y).glyph(), " "));
    }
}

test "WindowLeaf: it is a childless leaf, role .region, no native widget, not owner-draw" {
    var leaf = WindowLeaf.init(H(1), I(1));
    try testing.expectEqual(@as(usize, 0), leaf.control.vtable.children(&leaf.control).len);
    try testing.expectEqual(core.Role.region, leaf.control.role);
    try testing.expect(leaf.control.vtable.widget == null);
    try testing.expect(!leaf.control.vtable.owner_draw); // it draws no cells — pixels are the window backing
}

test "WindowLeaf: the incarnation guard — a bumped incarnation makes the bound leaf stale" {
    var leaf = WindowLeaf.init(H(5), I(3)); // handle 5, incarnation 3
    try testing.expect(leaf.matches(H(5), I(3))); // exact identity
    try testing.expect(!leaf.isStale(I(3))); // same incarnation ⇒ live, the compositor blits
    // The slot 5 dies and is reused by a NEW window: the winpool incarnation advances to 4.
    try testing.expect(leaf.isStale(I(4))); // the leaf no longer names the live incarnation ⇒ do NOT inherit
    try testing.expect(!leaf.matches(H(5), I(4))); // and it is not the new incarnation's leaf
    try testing.expect(!leaf.matches(H(6), I(3))); // nor a different handle's
}

test "WindowLeaf: rebind re-points identity, clears staleness, invalidates for a re-blit" {
    var leaf = WindowLeaf.init(H(5), I(3));
    leaf.control.needs_render = false; // simulate a clean, already-painted frame
    leaf.rebind(H(5), I(4)); // slot 5 re-tenanted by the next incarnation
    try testing.expect(leaf.matches(H(5), I(4)));
    try testing.expect(!leaf.isStale(I(4))); // staleness cleared against the new live incarnation
    try testing.expect(leaf.control.needs_render); // identity changed ⇒ the compositor must re-composite

    // A no-op rebind to the same identity does not invalidate (nothing to re-blit).
    leaf.control.needs_render = false;
    leaf.rebind(H(5), I(4));
    try testing.expect(!leaf.control.needs_render);
}

test "WindowLeaf.fromControl: vtable-keyed downcast finds a window leaf, rejects other controls" {
    var leaf = WindowLeaf.init(H(9), I(2));
    const got = WindowLeaf.fromControl(&leaf.control) orelse return error.LeafNotRecognized;
    try testing.expectEqual(H(9), got.handle);
    try testing.expectEqual(I(2), got.incarnation);

    // A different control type (its own distinct vtable) is NOT a window leaf ⇒ null.
    const TextBlock = @import("text_block.zig").TextBlock;
    var tb = TextBlock.init("not a leaf");
    try testing.expect(WindowLeaf.fromControl(&tb.control) == null);
}

test "WindowLeaf: composes as a SplitView half — the tiling tree receives a real arranged pane rect" {
    // The keystone property: a WindowLeaf placed in a prism split gets a real arranged rect (the pane the
    // compositor blits into), exactly like any other control composed into a SplitView.
    const SplitView = @import("split_view.zig").SplitView;
    var left = WindowLeaf.init(H(11), I(1));
    var right = WindowLeaf.init(H(22), I(1));
    var sv = SplitView.init(&left.control, &right.control);
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 40, .h = 10 }, cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 10 });
    // ratio 0.5 over 40 cols: firstExtent(40, 0.5) = floor(0.5*39) = 19; divider at x=19; second at x=20 w=20.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 19, .h = 10 }, left.paneRect());
    try testing.expectEqual(Rect{ .x = 20, .y = 0, .w = 20, .h = 10 }, right.paneRect());
    // Each leaf still names its own window — the compositor blits handle 11 into the left pane, 22 into the right.
    try testing.expectEqual(H(11), left.handle);
    try testing.expectEqual(H(22), right.handle);
}

test "WindowLeaf: fromRaw takes the raw u32 pair (handle, incarnation); the typed init cannot be called swapped (01M970B92)" {
    const leaf = WindowLeaf.fromRaw(7, 3);
    try testing.expectEqual(H(7), leaf.handle);
    try testing.expectEqual(I(3), leaf.incarnation);
    // WindowLeaf.init(I(3), H(7)) does not compile: the two are distinct enum types.
    try testing.expect(WindowLeaf.WinHandle != WindowLeaf.Incarnation);
}
