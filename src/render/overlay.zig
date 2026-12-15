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
//!    Open is membership, so a control is at most ONE entry: `push` of one already open is `error.AlreadyOpen`
//!    (never a second entry that one close would leave half-open). A control that opens itself reads
//!    `bounds` (published by the projection that composites the layer) rather than being handed a size:
//!    `ContextMenu.open`, `Popup.openIn`, `CompletionPopup.openIn`, `Tooltip.openIn` (`OpenError.NoBounds`
//!    before the first composite).
//!  * EMPTY/DEGENERATE. A zero-w/zero-h entry rect renders nothing and contains nothing (the universal
//!    clip floor + half-open `contains`). An empty layer renders nothing and hit-tests to null.

const std = @import("std");
const core = @import("../core/core.zig");
const hit_test = @import("../input/hit_test.zig");
const pixel_surface = @import("pixel_surface.zig");
const FocusRing = @import("../input/focus.zig").FocusRing;
const input = @import("../input/input.zig");
const Keystroke = @import("../input/key.zig").Keystroke;
const Control = core.Control;
const Surface = core.Surface;
const Rect = core.Rect;
const CapSet = core.CapSet;

/// Max simultaneously-stacked overlays. A popup + its submenu + a tooltip is the realistic ceiling; a
/// loud cap beats an unbounded heap alloc in a pure host-tested library. Bump if a real consumer needs it.
pub const MAX_OVERLAYS = 8;

/// Where a box of `content_size` (its chrome already included) anchored at `(ax, ay)` lands inside `bounds`:
/// the size is capped to `bounds`, and a box that would overflow the right/bottom edge shifts back onto the
/// screen. The one clamp Popup, ContextMenu, CompletionPopup and Tooltip place themselves with.
pub fn placeBox(content_size: core.Size, ax: u16, ay: u16, bounds: core.Size) Rect {
    const w = @min(content_size.w, bounds.w);
    const h = @min(content_size.h, bounds.h);
    return .{
        .x = if (ax +| w > bounds.w) bounds.w -| w else ax,
        .y = if (ay +| h > bounds.h) bounds.h -| h else ay,
        .w = w,
        .h = h,
    };
}

/// One floating entry: a control subtree and the ABSOLUTE screen rect it occupies (its anchor + size,
/// already resolved by whoever pushed it). The layer measures+arranges the control at this rect each
/// render, so the entry's children land in absolute space (hit-testable without translation).
pub const Entry = struct {
    control: *Control,
    rect: Rect,
    /// The control this entry floats FROM — a Repl for its completion popup, the parent menu for a
    /// cascade child, a Tooltip's target; null = the tree's root (a menu opened at a point, any C ABI
    /// push). The semantic face projects an entry only where its anchor is itself projected, so an entry
    /// is never more visible than what opened it (Enix's semantic-ui.md "What floats above the tree"); the rect
    /// is expressed in the anchor's layout space (rendering-projections.md §3a item 6). Borrowed, like
    /// `control`.
    anchor: ?*const Control,
    /// Opt-in light-dismiss (01M93RT8J): a press that misses every entry of the layer closes this one
    /// (`OverlayLayer.dismissOutside`, which the `PointerRouter` runs on a miss) and is consumed. Default
    /// false: an entry the host did not flag keeps the host-owned contract (the host sees the miss and
    /// decides), so existing hosts are unchanged. Set with `setDismissOnOutside` after the push.
    dismiss_on_outside: bool = false,
};

/// The overlay/z-layer host: a fixed-depth stack of floating entries painted above — and hit-tested
/// before — the main tree. Pure mechanism; the host loop owns dismiss/modality policy. Default-construct
/// with `.{}` (an empty layer).
pub const OverlayLayer = struct {
    /// What opening a control into a layer can refuse (`ContextMenu.open`, the `openIn` helpers): the
    /// stack is full, the layer has no bounds yet (nothing has composited it, so there is no surface to
    /// size and clamp against), or the control is already open.
    pub const OpenError = error{ Full, NoBounds, AlreadyOpen };

    entries: [MAX_OVERLAYS]Entry = undefined,
    count: usize = 0,
    /// The layer's change GENERATION — bumped by every stack mutation (`push`/`pop`/`remove`/`clear`) and
    /// by any entry's own invalidation (folded in by `changedSince`). Each consumer that composites this
    /// layer (the C ABI's headless seam, a terminal run loop) keeps its OWN last-seen value and asks
    /// `changedSince`, so one consumer observing a change never hides it from another: a single
    /// read-and-cleared dirty bit let the headless `prism_tree_frame` steal an open/close from a running
    /// loop, which then never drew (or never erased) it (01M28T85G RISK 10). Every mutation funnels through
    /// these methods, so a new consumer or a new overlay-pushing control gets a correct signal for free
    /// (01M28PCSY finding 5). Starts at 1 so a consumer's zeroed `seen` composites on its first frame.
    gen: u32 = 1,
    /// The size of the surface this layer is composited onto, published by whichever projection
    /// composites it (the live run loop while it runs, else the last headless layout) — what a control
    /// that opens an entry sizes and clamps it against (`ContextMenu.rectFor`, the Repl's completion
    /// popup). null ⇒ no projection has composited yet.
    bounds: ?core.Size = null,

    /// Push `control` onto the top of the stack at absolute `rect` (it becomes the visually-topmost,
    /// first-hit-tested overlay), floating from `anchor` (`Entry.anchor`; null = the root). `anchor` has
    /// no default on purpose: a forgotten anchor would read as "floats from the root" and project a
    /// library-built entry wherever the root is visible — fail-open — so every push states it. Returns
    /// its stack index. `error.Full` if `MAX_OVERLAYS` are already open; `error.AlreadyOpen` if `control`
    /// is already an entry (open is membership: one control is one entry, so one close closes it).
    pub fn push(self: *OverlayLayer, control: *Control, rect: Rect, anchor: ?*const Control) error{ Full, AlreadyOpen }!usize {
        if (self.contains(control)) return error.AlreadyOpen;
        if (self.count >= MAX_OVERLAYS) return error.Full;
        self.entries[self.count] = .{ .control = control, .rect = rect, .anchor = anchor, .dismiss_on_outside = false };
        self.count += 1;
        self.gen +%= 1;
        return self.count - 1;
    }

    /// Pop the topmost entry (close the most-recently-opened popup), if any. Returns it, or null if empty.
    pub fn pop(self: *OverlayLayer) ?Entry {
        if (self.count == 0) return null;
        self.count -= 1;
        self.gen +%= 1;
        return self.entries[self.count];
    }

    /// Is `control` an entry of this layer — i.e. is it OPEN? Open-state is membership, never a flag kept
    /// beside the layer, so every close (whoever performs it) is a whole close (01M28TBWV;
    /// rendering-projections.md §3a).
    pub fn contains(self: *const OverlayLayer, control: *const Control) bool {
        for (self.entries[0..self.count]) |e| if (e.control == control) return true;
        return false;
    }

    /// Has the layer changed since this consumer last looked (`seen.*`)? Updates `seen` to the current
    /// generation. First folds in any entry's OWN content change: an entry is a root (nothing above it
    /// in the main tree to propagate to), so a `ContextMenu.move` highlight or any re-render request
    /// inside an entry lands only on its own `needs_render` — read and cleared here into the shared
    /// generation, where every consumer sees it (01M28T85G RISK 11). A `true` means "repaint the base
    /// and re-composite".
    pub fn changedSince(self: *OverlayLayer, seen: *u32) bool {
        for (self.entries[0..self.count]) |e| {
            if (e.control.needs_render) {
                e.control.needs_render = false;
                self.gen +%= 1;
            }
        }
        if (seen.* == self.gen) return false;
        seen.* = self.gen;
        return true;
    }

    /// The KEY OWNER: the stack index of the topmost entry with a `takesKeys()`, or null when no entry
    /// has one. Entries above it are key-transparent (no key handler — a Tooltip, a CompletionPopup its
    /// opener drives): keys pass through them to it, never around it to the tree. THE one definition both
    /// consumers of the fact read — `routeKey` (where keys go) and the semantic walk (where `focused` may
    /// be claimed, focus-model.md "The forest") — so the projected focus can never disagree with routing.
    pub fn keyOwner(self: *const OverlayLayer) ?usize {
        var i: usize = self.count;
        while (i > 0) {
            i -= 1;
            if (self.entries[i].control.takesKeys()) return i;
        }
        return null;
    }

    /// THE key-routing rule every projection shares (`prism_tree_key`, both terminal loops; the native
    /// reconcile realizes the same rule — rendering-projections.md §3a): the key owner (`keyOwner`, the
    /// topmost entry with a `takesKeys()`) owns the keyboard, exclusively — whether or not it consumes
    /// this key, nothing behind it sees the key (an open popup never leaks keys to the tree beneath, and
    /// so never lets Escape reach the loop's quit path: 01M28T85G RISK 9). A key-transparent entry pushed
    /// ABOVE the owner (a tooltip over an open menu) does not hand the keys back to the tree. Returns the
    /// owner's verdict, or null when no entry owns keys, in which case the caller routes the key normally.
    pub fn routeKey(self: *OverlayLayer, ks: Keystroke) ?bool {
        const i = self.keyOwner() orelse return null;
        const c = self.entries[i].control;
        return c.keystroke(ks);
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
                self.gen +%= 1;
                return true;
            }
        }
        return false;
    }

    /// Flag (or unflag) the entry for `control` for light-dismiss (`Entry.dismiss_on_outside`). Returns
    /// false if `control` is not an entry. A cascade child opened by `ContextMenu.openSubmenu` inherits its
    /// parent's flag, so one call on the root menu covers the whole cascade.
    pub fn setDismissOnOutside(self: *OverlayLayer, control: *const Control, on: bool) bool {
        for (self.entries[0..self.count]) |*e| if (e.control == control) {
            e.dismiss_on_outside = on;
            return true;
        };
        return false;
    }

    /// Is `control` an entry flagged for light-dismiss?
    pub fn dismissesOnOutside(self: *const OverlayLayer, control: *const Control) bool {
        for (self.entries[0..self.count]) |e| if (e.control == control) return e.dismiss_on_outside;
        return false;
    }

    /// Close every entry flagged `dismiss_on_outside`, leaving the rest stacked in order. Returns how many
    /// closed. The caller has already established the press missed every entry (`hitTestAt` null): the
    /// `PointerRouter` does, on every `down`, and consumes the press when this is nonzero.
    pub fn dismissOutside(self: *OverlayLayer) usize {
        var closed: usize = 0;
        var i: usize = self.count;
        while (i > 0) {
            i -= 1;
            if (!self.entries[i].dismiss_on_outside) continue;
            var j = i;
            while (j + 1 < self.count) : (j += 1) self.entries[j] = self.entries[j + 1];
            self.count -= 1;
            closed += 1;
        }
        if (closed != 0) self.gen +%= 1;
        return closed;
    }

    /// Close every overlay (dismiss the whole stack).
    pub fn clear(self: *OverlayLayer) void {
        if (self.count != 0) self.gen +%= 1;
        self.count = 0;
    }

    /// Is anything floating? (The host uses this to decide whether overlays get first dibs on input.)
    pub fn isEmpty(self: *const OverlayLayer) bool {
        return self.count == 0;
    }

    /// The topmost entry's control, or null — the visually-topmost popup. (Which entry owns the keyboard
    /// is `keyOwner`: the top entry only when it `takesKeys()`.)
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

    /// `render`'s PIXEL twin — measure + arrange every entry at its rect, then paint each through the
    /// native-widget dispatch (`pixel_surface.paintSurface`), bottom-up, over an already-painted main
    /// tree. The C ABI's host-embed seam composites the layer with this (`c-abi.md` §9c), so an entry
    /// pushed by a program that renders into a HOST's window is as visible there as in a terminal run —
    /// "one tree, many projections: every projection shows the same open-state"
    /// (`rendering-projections.md` §3a).
    ///
    /// It cannot be `render` plus a cell→pixel flush: under a pixel `LayoutContext` the entry's rects are
    /// pixel coordinates, so a cell render of it writes at pixel-indexed cell positions — the same
    /// mispositioning the main tree's own pixel path exists to avoid. `adapter` is the CellAdapter
    /// `paintSurface` falls back to for a node with no `paint` body; a paint-capable entry needs no
    /// further setup to paint natively.
    ///
    /// The ARRANGE half matters beyond the pixels: `hitTest` requires absolute rects on the entry's
    /// CHILDREN, so a layer that was pushed but never composited hit-tests only to the entry root.
    pub fn paintPixels(
        self: *const OverlayLayer,
        ps: *pixel_surface.PixelSurface,
        theme: *const core.Theme,
        adapter: *pixel_surface.CellAdapter,
        ctx: core.LayoutContext,
    ) void {
        self.paintPixelsClipped(ps, theme, adapter, ctx, null);
    }

    /// `paintPixels` confined to `clip` (surface pixels; null = whole surface): an entry is still measured
    /// and arranged, but only the part of it inside `clip` is drawn, and an entry outside it draws nothing.
    pub fn paintPixelsClipped(
        self: *const OverlayLayer,
        ps: *pixel_surface.PixelSurface,
        theme: *const core.Theme,
        adapter: *pixel_surface.CellAdapter,
        ctx: core.LayoutContext,
        clip: ?pixel_surface.PixelRect,
    ) void {
        var i: usize = 0;
        while (i < self.count) : (i += 1) {
            const e = self.entries[i];
            if (e.rect.w == 0 or e.rect.h == 0) continue;
            _ = e.control.measure(.{ .w = e.rect.w, .h = e.rect.h }, ctx);
            e.control.arrange(e.rect);
            if (clip) |c| pixel_surface.paintSurfaceClipped(e.control, ps, theme, adapter, c) else pixel_surface.paintSurface(e.control, ps, theme, adapter);
        }
    }

    /// Hit-test the overlay stack TOP-DOWN: the topmost entry whose subtree covers `(x, y)` wins (its
    /// `hitTest` resolves the deepest node). Returns null if the point misses every overlay — the host then
    /// hit-tests the main tree (or, for a modal popup, treats null as an outside-click → dismiss). Requires
    /// a completed render pass (entries are arranged in `render`).
    pub fn hitTest(self: *const OverlayLayer, x: u16, y: u16) ?*Control {
        return self.hitTestAt(x, y);
    }

    /// `hitTest` at a signed point.
    pub fn hitTestAt(self: *const OverlayLayer, x: i32, y: i32) ?*Control {
        var i: usize = self.count;
        while (i > 0) {
            i -= 1;
            const e = self.entries[i];
            if (e.rect.containsSigned(x, y))
                return hit_test.hitTestAt(e.control, x, y) orelse e.control;
        }
        return null;
    }

    /// `hitTestCombined` at a signed point.
    pub fn hitTestAtCombined(self: *const OverlayLayer, mainRoot: *Control, x: i32, y: i32) ?*Control {
        return self.hitTestAt(x, y) orelse hit_test.hitTestAt(mainRoot, x, y);
    }

    /// Convenience for the common NON-MODAL case: hit-test overlays first, falling through to `mainRoot`
    /// when the point misses every overlay. (A modal host should NOT use this — it wants to catch the miss
    /// as an outside-click dismiss; it calls `hitTest` and handles null itself.)
    pub fn hitTestCombined(self: *const OverlayLayer, mainRoot: *Control, x: u16, y: u16) ?*Control {
        return self.hitTestAtCombined(mainRoot, x, y);
    }

    /// Route a click: the topmost entry covering `(x, y)` takes it through `hit_test.pointerDown` — the
    /// SAME route the main tree uses (a cap-checked `.invoke`, else the nearest `activate_at` ancestor,
    /// so a TreeView in a flyout selects the clicked row). Returns the hit control (whatever the outcome;
    /// the entry root, invoked like a hit, when the point lands on the entry but on none of its nodes), or null if the point
    /// missed every overlay (the host decides: fall to the main tree, or dismiss a modal).
    pub fn pointerDown(self: *const OverlayLayer, x: u16, y: u16, caps: CapSet) ?*Control {
        var i: usize = self.count;
        while (i > 0) {
            i -= 1;
            const e = self.entries[i];
            if (!e.rect.contains(x, y)) continue;
            // An entry not yet arranged to its rect (a click before the first composite) has no node under the
            // point: the click still lands on the entry, so it invokes the entry's own control.
            return hit_test.pointerDown(e.control, x, y, caps) orelse {
                @import("../semantic/semantic.zig").invokeAction(e.control, .invoke, caps) catch {};
                return e.control;
            };
        }
        return null;
    }

    /// Route a pointer MOVE over the forest: resolve the hit overlays-first (falling through to
    /// `mainRoot`), then apply `hit_test.applyHover`'s one transition rule. Returns the new hovered
    /// control — thread it back as `prev`, exactly as `hit_test.pointerMove`'s single-root form.
    ///
    /// It takes `mainRoot` where `pointerDown` above does NOT, and the asymmetry is the routing, not an
    /// oversight: a DOWN that misses every overlay still has to be *routed* by the main tree, and that
    /// route is richer than a hit (the `activate_at` ancestor fallback `hit_test.pointerDown` captures on
    /// its own descent), so the caller does the fall-through with the function that owns it. A MOVE has
    /// no routing at all — only a hit — so the combined hit-test IS the whole job, and splitting it in
    /// two would let the two halves disagree about which control the pointer is over.
    pub fn pointerMove(self: *const OverlayLayer, mainRoot: *Control, x: u16, y: u16, prev: ?*Control) ?*Control {
        return hit_test.applyHover(self.hitTestCombined(mainRoot, x, y), prev);
    }
};

/// What a run loop does with one decoded key.
pub const LoopKey = enum {
    handled,
    quit,
    /// A key nobody consumed that the host may use: an arrow the focused control (and the caret and radio rules) did
    /// not take (arrows never move focus between controls; a browser page scrolls), or an Alt+letter/digit chord no
    /// control's mnemonic claimed (the platform keeps it).
    declined,
};

/// An app's own key hook, offered a keystroke after the overlay's key owner and before the focus ring (the
/// terminal loop's `RunOptions.on_keystroke`). True = consumed.
pub const HostKeyHook = struct {
    f: *const fn (ctx: ?*anyopaque, ks: Keystroke) bool,
    ctx: ?*anyopaque = null,

    pub fn offer(self: HostKeyHook, ks: Keystroke) bool {
        return self.f(self.ctx, ks);
    }
};

/// Route one DECODED keystroke the way every cell run loop does (the hosted `terminal.zig` loop and the
/// freestanding `run_app.zig` loop call this, so they cannot drift from each other or from
/// `prism_tree_key`). `ks` is the decoded keystroke:
///   1. the overlay's key owner, exclusively (`OverlayLayer.routeKey`) — with a menu open, no key reaches
///      the app or the ring behind it, and Escape can never reach the quit path (01M28T85G RISK 9);
///   2. the app's hook (`host`);
///   2a. an access-key chord (`mnemonic.chordChar`: Alt with a letter or digit): the focused control first (one with
///      its own use for the chord keeps it), then `mnemonic.route` over the focused control's window or overlay tree;
///      neither took it: `.declined`, a chord nothing claimed that the host may leave to its platform;
///   3. the chord Escape → the focus ring; unconsumed ⇒ `.quit` (a control with its own use for Escape — a
///      Repl closing its completion popup — keeps the loop alive, RISK-2/01M0VHVAX);
///   4. an arrow chord → `FocusRing.handleArrow` (the focused control first; a text field keeps its
///      caret arrows; a radio moves within its group), or (`raw_arrows`) `handleKey` alone: the focused
///      control. An arrow never moves focus between controls; one nobody keeps answers `.declined`;
///   5. a context request (`Keystroke.isContextRequest`: the Menu key, Shift+F10) → the ring like any key;
///      declined, a keyboard `ContextRequest` at the bottom-left of the focused control's shown rect (the
///      cell below its first column), offered from the focused control outward through `parent` to the
///      first `on_context_request` that answers true;
///   6. any other keystroke → the ring (Tab cycles focus, the rest reach the focused control). Routing
///      reads chords only: text, whatever its value, reaches only step 6 and the focused control.
pub fn routeLoopKey(overlay: ?*OverlayLayer, host: ?HostKeyHook, ring: *FocusRing, ks: Keystroke, raw_arrows: bool) LoopKey {
    if (overlay) |layer| if (layer.routeKey(ks) != null) return .handled;
    if (host) |hk| if (hk.offer(ks)) return .handled;
    if (input.mnemonic.chordChar(ks)) |ch| {
        if (ring.handleKey(ks)) return .handled;
        if (input.mnemonic.scopeRoot(ring)) |root| if (input.mnemonic.route(root, ring, ch, .{})) return .handled;
        return .declined;
    }
    if (ks == .chord and ks.chord.key == .escape) return if (ring.handleKey(ks)) .handled else .quit;
    if (ks.isArrow()) {
        const taken = if (raw_arrows) ring.handleKey(ks) else ring.handleArrow(ks);
        return if (taken) .handled else .declined;
    } else if (ks.isContextRequest()) {
        if (!ring.handleKey(ks)) _ = keyboardContextRequest(ring);
    } else {
        _ = ring.handleKey(ks);
    }
    return .handled;
}

/// The keyboard form of a context request: the focused control's shown bottom-left (`x`, `y + h`, saturated
/// to the layout space: where a menu opened for it can sit without covering it), offered outward from the
/// focused control. False when nothing is focused or shown, or no control on the path took it.
pub fn keyboardContextRequest(ring: *FocusRing) bool {
    const f = ring.focused() orelse return false;
    const r = core.shownRect(f) orelse return false;
    const sat = std.math.maxInt(u16);
    const req = core.ContextRequest{
        .x = @intCast(@min(@as(i32, r.x), sat)),
        .y = @intCast(@min(@as(i32, r.y) + r.h, sat)),
        .source = .keyboard,
        .hit = null,
    };
    var c: ?*Control = f;
    while (c) |n| : (c = n.parent) {
        const h = n.on_context_request orelse continue;
        if (h(n, req)) return true;
    }
    return false;
}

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

    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 3, .h = 1 }, null);
    _ = try layer.push(&b.control, .{ .x = 0, .y = 1, .w = 3, .h = 1 }, null);
    _ = try layer.push(&c.control, .{ .x = 0, .y = 2, .w = 3, .h = 1 }, null);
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
    var tbs: [MAX_OVERLAYS + 1]TextBlock = undefined;
    for (&tbs) |*tb| tb.* = TextBlock.init("x");
    var layer = OverlayLayer{};
    var i: usize = 0;
    while (i < MAX_OVERLAYS) : (i += 1) _ = try layer.push(&tbs[i].control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    try testing.expectError(error.Full, layer.push(&tbs[MAX_OVERLAYS].control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null));
}

test "OverlayLayer: renders entries OVER the main tree (last-painted-wins)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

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
    _ = try layer.push(&pop.control, .{ .x = 0, .y = 0, .w = 3, .h = 1 }, null);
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
    _ = try layer.push(&lower.control, .{ .x = 2, .y = 2, .w = 4, .h = 2 }, null);
    _ = try layer.push(&upper.control, .{ .x = 3, .y = 2, .w = 4, .h = 2 }, null); // overlaps lower at x=3..5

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
    _ = try layer.push(&over.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, null);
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
    const ADMIN: Cap = @fromBackingInt(@intCast(7));
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = overlayInvokeHandler }});
    var layer = OverlayLayer{};
    _ = try layer.push(&btn.control, .{ .x = 1, .y = 1, .w = 8, .h = 1 }, null);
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

test "OverlayLayer.pointerDown: a click on an entry not yet arranged still invokes the entry (01M98VCD2 item 17)" {
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .handler = overlayInvokeHandler }});
    var layer = OverlayLayer{};
    _ = try layer.push(&btn.control, .{ .x = 1, .y = 1, .w = 8, .h = 1 }, null);
    // no render: the button's own rect is still empty, so no node lies under (1, 1)
    overlay_invoke_count = 0;
    try testing.expectEqual(&btn.control, layer.pointerDown(1, 1, .{}).?);
    try testing.expectEqual(@as(u32, 1), overlay_invoke_count);
}

test "OverlayLayer.pointerDown: a TreeView in a flyout takes row clicks (the activate_at fallback)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var s0_kids = [_]controls.TreeNode{.{ .label = "a" }};
    var s1_kids = [_]controls.TreeNode{.{ .label = "b" }};
    var roots = [_]controls.TreeNode{ .{ .label = "one", .children = &s0_kids }, .{ .label = "two", .children = &s1_kids } };
    var tv = try controls.TreeView.init(arena.allocator(), &roots);
    var layer = OverlayLayer{};
    _ = try layer.push(&tv.control, .{ .x = 2, .y = 1, .w = 12, .h = 6 }, null);
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // Row 1 ("two") sits at y = 1 + 1: the click must select AND expand it, not no-op on `.invoke`.
    try testing.expect(layer.pointerDown(3, 2, .{}) != null);
    try testing.expectEqual(@as(usize, 1), tv.cursor);
    try testing.expect(roots[1].expanded);
    try testing.expect(!roots[0].expanded);
}

test "OverlayLayer.push: a control already open is AlreadyOpen; one remove closes it" {
    var over = TextBlock.init("over");
    var layer = OverlayLayer{};
    _ = try layer.push(&over.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, null);
    const gen = layer.gen;
    try testing.expectError(error.AlreadyOpen, layer.push(&over.control, .{ .x = 1, .y = 1, .w = 4, .h = 1 }, null));
    try testing.expectEqual(@as(usize, 1), layer.count);
    try testing.expectEqual(gen, layer.gen); // a refused push is not a mutation
    try testing.expect(layer.remove(&over.control));
    try testing.expect(!layer.contains(&over.control));
    try testing.expect(layer.isEmpty());
}

test "OverlayLayer.pointerMove: hover crosses the z-stack -- an entry takes it FROM the main tree and gives it back" {
    // The main tree's button and an overlay entry over PART of its row, so one move sequence walks
    // main -> overlay -> main and each leg is asserted in BOTH directions (the flag that gained it AND
    // the flag that lost it): a router that only ever set the new hover would pass a one-sided check.
    var main_btn = Button.init("main", &.{.{ .verb = .invoke }});
    var root = StackPanel.init(&.{&main_btn.control});
    _ = root.control.measure(.{ .w = 12, .h = 3 }, core.layout.cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 3 });

    var over = TextBlock.init("over");
    var layer = OverlayLayer{};
    _ = try layer.push(&over.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, null);
    var s = try Surface.init(testing.allocator, 12, 3);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell); // entries arranged -- hitTest needs absolute child rects

    const row = main_btn.control.rect.y;
    try testing.expect(main_btn.control.rect.contains(6, row)); // a main-tree-only column exists

    // Leg 1: onto the MAIN tree (the point misses every entry) -- the overlay does not swallow it.
    var hov = layer.pointerMove(&root.control, 6, row, null);
    try testing.expectEqual(&main_btn.control, hov.?);
    try testing.expect(main_btn.control.sem_state.hovered);
    try testing.expect(!over.control.sem_state.hovered);

    // Leg 2: onto the OVERLAY -- it takes the hover, and the main tree's flag is CLEARED.
    hov = layer.pointerMove(&root.control, 0, 0, hov);
    try testing.expectEqual(&over.control, hov.?);
    try testing.expect(over.control.sem_state.hovered);
    try testing.expect(!main_btn.control.sem_state.hovered); // the losing half

    // Leg 3: the SAME point again -- no transition, and (the part that matters for a move stream) the
    // entry is not re-dirtied.
    over.control.needs_render = false;
    hov = layer.pointerMove(&root.control, 0, 0, hov);
    try testing.expectEqual(&over.control, hov.?);
    try testing.expect(!over.control.needs_render);

    // Leg 4: back onto the main tree -- the entry gives the hover back, and both flags flip again.
    hov = layer.pointerMove(&root.control, 6, row, hov);
    try testing.expectEqual(&main_btn.control, hov.?);
    try testing.expect(main_btn.control.sem_state.hovered);
    try testing.expect(!over.control.sem_state.hovered);

    // Leg 5: off everything -- the hover clears entirely (null, not "stuck on the last control").
    // The point is outside the ROOT's own rect too, not merely off every child: a point inside the
    // panel would hit the panel itself (a structural group absorbs), which is a hover, not a miss.
    try testing.expect(!root.control.rect.contains(11, 9));
    hov = layer.pointerMove(&root.control, 11, 9, hov);
    try testing.expectEqual(@as(?*Control, null), hov);
    try testing.expect(!main_btn.control.sem_state.hovered);
    try testing.expect(!over.control.sem_state.hovered);
}

test "OverlayLayer: changedSince is PER CONSUMER -- one consumer seeing a change never hides it from another" {
    var a = TextBlock.init("a");
    var layer = OverlayLayer{};
    var headless_seen: u32 = 0;
    var loop_seen: u32 = 0;
    try testing.expect(layer.changedSince(&headless_seen)); // first look: composite
    try testing.expect(layer.changedSince(&loop_seen));
    try testing.expect(!layer.changedSince(&headless_seen)); // idle
    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    try testing.expect(layer.changedSince(&headless_seen)); // the headless frame sees the open first…
    try testing.expect(layer.changedSince(&loop_seen)); // …and the running loop STILL sees it
    try testing.expect(!layer.changedSince(&loop_seen));
    _ = layer.pop();
    try testing.expect(layer.changedSince(&loop_seen)); // a close too
}

test "OverlayLayer: an entry's OWN invalidation is a layer change every consumer sees" {
    var a = TextBlock.init("a");
    var layer = OverlayLayer{};
    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    var s1: u32 = 0;
    var s2: u32 = 0;
    _ = layer.changedSince(&s1);
    _ = layer.changedSince(&s2);
    try testing.expect(!layer.changedSince(&s1));
    a.control.invalidate(.visual); // e.g. a ContextMenu.move repainting its highlight
    try testing.expect(layer.changedSince(&s1));
    try testing.expect(layer.changedSince(&s2));
    try testing.expect(!layer.changedSince(&s2));
}

var route_hits: u32 = 0;
fn routeDecline(_: *Control, _: Keystroke) bool {
    route_hits += 1;
    return false;
}

test "OverlayLayer.routeKey: the top entry with on_keystroke owns the key EXCLUSIVELY; a key-transparent top or an empty layer routes normally" {
    var layer = OverlayLayer{};
    try testing.expectEqual(@as(?bool, null), layer.routeKey(Keystroke.key(.escape))); // empty ⇒ caller routes
    var plain = TextBlock.init("p");
    _ = try layer.push(&plain.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    try testing.expectEqual(@as(?bool, null), layer.routeKey(Keystroke.key(.escape))); // key-transparent top ⇒ caller routes
    var owner = TextBlock.init("o");
    owner.control.on_keystroke = routeDecline;
    _ = try layer.push(&owner.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    route_hits = 0;
    // The owner declines Escape — still the owner's verdict (false), NOT null: the caller must not fall
    // through to its focus ring or its quit path.
    try testing.expectEqual(@as(?bool, false), layer.routeKey(Keystroke.key(.escape)));
    try testing.expectEqual(@as(u32, 1), route_hits);
}

test "OverlayLayer.keyOwner: a key-transparent entry pushed OVER the owner does not hand the keys back to the tree" {
    var owner = TextBlock.init("menu");
    owner.control.on_keystroke = routeDecline;
    var tip = TextBlock.init("tip"); // no on_keystroke: key-transparent
    var layer = OverlayLayer{};
    try testing.expectEqual(@as(?usize, null), layer.keyOwner());
    _ = try layer.push(&owner.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    _ = try layer.push(&tip.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    try testing.expectEqual(@as(?usize, 0), layer.keyOwner()); // not the top — the topmost WITH on_keystroke
    route_hits = 0;
    try testing.expectEqual(@as(?bool, false), layer.routeKey(Keystroke.key(.escape))); // the owner's verdict, never null
    try testing.expectEqual(@as(u32, 1), route_hits);
    _ = layer.remove(&owner.control);
    try testing.expectEqual(@as(?usize, null), layer.keyOwner()); // only a transparent entry left
    try testing.expectEqual(@as(?bool, null), layer.routeKey(Keystroke.key(.escape)));
}

test "routeLoopKey: a key the overlay's owner DECLINES is still handled -- never the app hook, the ring, or the quit path" {
    var base = TextBlock.init("base");
    base.control.on_keystroke = routeDecline; // would count a hit if a key leaked to the ring
    const items = [_]*Control{&base.control};
    var ring = FocusRing.init(&items);
    var owner = TextBlock.init("menu");
    owner.control.on_keystroke = routeDecline;
    var layer = OverlayLayer{};
    _ = try layer.push(&owner.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    route_hits = 0;
    try testing.expectEqual(LoopKey.handled, routeLoopKey(&layer, null, &ring, Keystroke.key(.escape), false)); // not .quit
    try testing.expectEqual(@as(u32, 1), route_hits); // the owner saw it; the focused base control did not
    // With the layer empty, the same unclaimed Escape IS the quit.
    _ = layer.pop();
    route_hits = 0;
    try testing.expectEqual(LoopKey.quit, routeLoopKey(&layer, null, &ring, Keystroke.key(.escape), false));
    try testing.expectEqual(@as(u32, 1), route_hits); // offered to the ring's focused control first
}

test "routeLoopKey: a ContextMenu owning the keys over a focused List -- Down moves the menu row only, even though the menu declines it" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const rows = [_][]const u8{ "r0", "r1", "r2" };
    var list = try controls.List.init(fba.allocator(), &rows);
    const items = [_]*Control{&list.control};
    var ring = FocusRing.init(&items);
    const menu_items = [_]controls.context_menu.Item{
        .{ .menu_item = .{ .label = "One" } },
        .{ .menu_item = .{ .label = "Two" } },
    };
    var cm = controls.ContextMenu.init(&menu_items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 10 };
    cm.opened_by = .keyboard;
    try cm.open(&layer, null, 0, 0);
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    const sel_before = list.selectedIndex();
    // ContextMenu's handler moves its row and returns false for Down: the arrow still reaches nothing
    // behind the menu (not the List, not the ring).
    try testing.expectEqual(LoopKey.handled, routeLoopKey(&layer, null, &ring, Keystroke.key(.arrow_down), false));
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    try testing.expectEqual(sel_before, list.selectedIndex());
    try testing.expect(list.control.focused);
    // Left is an arrow the menu has no use for at all: nothing behind it moves either.
    try testing.expectEqual(LoopKey.handled, routeLoopKey(&layer, null, &ring, Keystroke.key(.arrow_left), false));
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    try testing.expectEqual(sel_before, list.selectedIndex());
    // Menu closed: the same Down now reaches the List.
    cm.close();
    try testing.expectEqual(LoopKey.handled, routeLoopKey(&layer, null, &ring, Keystroke.key(.arrow_down), false));
    try testing.expect(list.selectedIndex() != sel_before);
    try testing.expectEqual(@as(usize, 1), cm.highlight);
}

test "OverlayLayer.contains: membership is open-state" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var layer = OverlayLayer{};
    try testing.expect(!layer.contains(&a.control));
    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, null);
    try testing.expect(layer.contains(&a.control));
    try testing.expect(!layer.contains(&b.control));
    _ = layer.remove(&a.control);
    try testing.expect(!layer.contains(&a.control));
}

test "the cell projections IGNORE an entry's anchor: the same rect composites identically with and without one (rendering-projections.md §3a item 6)" {
    // `Entry.anchor` names the control whose LAYOUT SPACE the rect is in. The cell projections have ONE
    // space, so the field is pure metadata to them — only the native projection composes an island's
    // transform from it. A composite that translated by the anchor would make a Repl's popup land in a
    // different place here than in the headless seam; this pins that it cannot.
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var anchor_ctl = TextBlock.init("anchor");
    _ = anchor_ctl.control.measure(.{ .w = 6, .h = 1 }, core.layout.cell);
    anchor_ctl.control.arrange(.{ .x = 5, .y = 3, .w = 6, .h = 1 }); // far from the entry's own rect

    const rect = Rect{ .x = 1, .y = 1, .w = 3, .h = 1 };
    var unanchored = TextBlock.init("POP");
    var anchored = TextBlock.init("POP");

    var s_plain = try Surface.init(testing.allocator, 12, 4);
    defer s_plain.deinit(testing.allocator);
    var layer_plain = OverlayLayer{};
    _ = try layer_plain.push(&unanchored.control, rect, null);
    layer_plain.render(&s_plain, core.layout.cell);

    var s_anchored = try Surface.init(testing.allocator, 12, 4);
    defer s_anchored.deinit(testing.allocator);
    var layer_anchored = OverlayLayer{};
    _ = try layer_anchored.push(&anchored.control, rect, &anchor_ctl.control);
    layer_anchored.render(&s_anchored, core.layout.cell);

    var y: u16 = 0;
    while (y < 4) : (y += 1) {
        var x: u16 = 0;
        while (x < 12) : (x += 1) {
            try testing.expectEqualStrings(s_plain.at(x, y).glyph(), s_anchored.at(x, y).glyph());
        }
    }
    // …and the entry still landed at its own rect, not the anchor's.
    try testing.expectEqual(@as(u16, 1), anchored.control.rect.x);
    try testing.expectEqual(@as(u16, 1), anchored.control.rect.y);
}

test "OverlayLayer: zero-size entry renders nothing and contains nothing" {
    var tb = TextBlock.init("ghost");
    var layer = OverlayLayer{};
    _ = try layer.push(&tb.control, .{ .x = 0, .y = 0, .w = 0, .h = 0 }, null);
    var s = try Surface.init(testing.allocator, 5, 2);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell); // no crash, paints nothing
    // The "ghost" text never reached the surface — (0,0) is still the fresh blank space, not 'g'.
    try testing.expectEqualStrings(" ", s.at(0, 0).glyph()); // default blank, not the entry's glyph
    try testing.expectEqual(@as(?*Control, null), layer.hitTest(0, 0)); // half-open: empty rect claims nothing
}

var ctx_reqs: u32 = 0;
fn ctxCount(_: *Control, _: core.ContextRequest) bool {
    ctx_reqs += 1;
    return true;
}
var last_ks: ?Keystroke = null;
fn recordKs(_: *Control, ks: Keystroke) bool {
    last_ks = ks;
    return false;
}

test "routeLoopKey reads chords only" {
    var tb = TextBlock.init("row");
    tb.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 1 };
    tb.control.on_context_request = ctxCount;
    tb.control.on_keystroke = recordKs;
    const items = [_]*Control{&tb.control};
    var ring = FocusRing.init(&items);
    ctx_reqs = 0;
    _ = routeLoopKey(null, null, &ring, Keystroke.key(.context_menu), false);
    try testing.expectEqual(@as(u32, 1), ctx_reqs);
    _ = routeLoopKey(null, null, &ring, Keystroke.with(.f10, .{ .shift = true }), false);
    try testing.expectEqual(@as(u32, 2), ctx_reqs);
    last_ks = null;
    _ = routeLoopKey(null, null, &ring, Keystroke.char(0xF00E), false);
    try testing.expectEqual(@as(u32, 2), ctx_reqs);
    try testing.expectEqual(@as(u21, 0xF00E), last_ks.?.text);
    _ = routeLoopKey(null, null, &ring, Keystroke.key(.f10), false);
    try testing.expectEqual(@as(u32, 2), ctx_reqs);
}

var hook_typed: ?Keystroke = null;
fn typedHook(_: ?*anyopaque, ks: Keystroke) bool {
    hook_typed = ks;
    return true;
}

test "HostKeyHook.offer" {
    const th = HostKeyHook{ .f = typedHook };
    const ks = Keystroke.with(.c, .{ .ctrl = true });
    try testing.expect(th.offer(ks));
    try testing.expectEqualDeep(ks, hook_typed.?);
}

test "OverlayLayer.routeKey's keystroke parameter is typed" {
    try testing.expect(@typeInfo(@TypeOf(OverlayLayer.routeKey)).@"fn".param_types[1].? == Keystroke);
}

test "routeLoopKey's keystroke parameter is typed" {
    try testing.expect(@typeInfo(@TypeOf(routeLoopKey)).@"fn".param_types[3].? == Keystroke);
}

test "placeBox: caps the size to bounds and shifts an overflowing box back on-screen (01M970B9T)" {
    const b = core.Size{ .w = 40, .h = 20 };
    const fit = placeBox(.{ .w = 6, .h = 3 }, 2, 3, b);
    try std.testing.expectEqual(Rect{ .x = 2, .y = 3, .w = 6, .h = 3 }, fit);
    const shifted = placeBox(.{ .w = 10, .h = 4 }, 38, 19, b);
    try std.testing.expectEqual(Rect{ .x = 30, .y = 16, .w = 10, .h = 4 }, shifted);
    const huge = placeBox(.{ .w = 90, .h = 90 }, 5, 5, b);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 40, .h = 20 }, huge);
}
