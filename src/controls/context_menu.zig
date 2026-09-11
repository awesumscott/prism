//! `ContextMenu` — a right-click / invoke popup built on the neutral `menu.MenuItem` model, rendered as a
//! bordered vertical list at an anchor in the overlay layer. It's the floating cousin of a menu bar's
//! drop-down: arrow keys move the highlight, Enter activates, Escape closes, and activating a leaf fires
//! its CAP-CHECKED action and closes the menu. A separator is a non-selectable divider the cursor skips.
//!
//! It REUSES `menu.MenuItem` (the same `&File` mnemonic + branch/leaf/separator model the menu bar uses)
//! but pairs each entry with an optional `cap`: the neutral `MenuItem.action` is cap-agnostic by design
//! ("the binding to a cap-checked Action lives where a menu is wired to a View" — menu.zig), and a
//! ContextMenu IS that binding point. `activate` re-checks the cap before calling the action, so a pointer
//! click or an Enter is enforced exactly like an agent's verb — a viewer who can't hold the cap can't fire
//! it (same projection==enforcement discipline as `invokeAction`).
//!
//! **Submenu cascade**: a branch item (children.len > 0) opens a CHILD ContextMenu pushed into the SAME
//! `OverlayLayer`, anchored adjacent to its row (to the right — a horizontal cascade). The child is
//! CALLER-OWNED storage (a `ContextMenu` variable the host keeps stable); `openSubmenu(child, ...)` inits
//! it and pushes it. Enter or Right-arrow on a highlighted branch calls `openSubmenu`; Escape in the child
//! (host logic) calls `closeSubmenu(child, layer)` and returns focus to the parent. A leaf in the child
//! fires its action exactly as a top-level leaf does (same cap-check enforcement). The host must call
//! `closeSubmenu` before popping the parent to avoid orphaned overlay entries.
//!
//! **Per-child cap attenuation (the membrane down the tree)**: a branch's children may carry their OWN
//! caps via `Item.sub_items` (a `[]const Item`, the cap-carrying submenu — distinct from the neutral,
//! cap-agnostic `MenuItem.children`, which stays PUBLIC). When a submenu opens, each child's declared
//! cap is **attenuated against the parent branch's cap** (`attenuateChildCap`): a branch can only
//! delegate authority it holds, so a child may require AT MOST the parent's cap (`capSubset`: PUBLIC ⊆
//! all, a cap ⊆ itself, distinct non-public caps incomparable). A child whose cap exceeds the parent's
//! (over-broad / forged) is attenuated to `UNREACHABLE` — it stays visible but can never be invoked
//! (fail-closed, projection==enforcement). Attenuation re-applies at EACH open, so the membrane
//! composes down arbitrarily deep nesting. A branch with empty `sub_items` falls back to the legacy
//! cap-agnostic `MenuItem.children` path (children default to PUBLIC — unchanged behavior).
//!
//! **Semantic face**: `role = .list`; each non-separator row projects as a `.menuitem` child with:
//! - `name` = the display label (mnemonic `&` stripped)
//! - `state.disabled` = true for items whose `menu_item.children.len > 0` (branch, no action at this
//!   level) — reuse `disabled` since there is no "has-submenu" bit in `State`; a branch IS always
//!   activatable via the submenu-open verb
//! - `actions` = `{invoke}` for leaf items (have an action), `{scroll}` for branch items (have children
//!   — `scroll` is the closest existing Verb to "expand submenu") — both gated by the item's cap.
//! The name arena + stub Controls are fixed at `MAX_SEM_ITEMS` (64) and populated in `init`; items beyond
//! that bound are silently dropped from the semantic face (the visual render is unaffected).
//! Separators are excluded from the semantic tree (they are presentation-only, not interactive).
//! **Dismiss contract** (host-owned): identical to `Popup` — Escape pops, an outside-click closes.
//! **Glyph tiers + theme** throughout.
//! **Native mapping**: `widget` returns `.context_menu` (a discoverability tag only — see
//! `core.WidgetKind.context_menu`'s doc comment). The win32 backend's `showContextMenu` reads `items`/
//! `sub_items` DIRECTLY off this struct (not through the generic descriptor) and drives a real
//! `TrackPopupMenuEx` cascade, cap-gating each entry (`MF_GRAYED`) against a caller-supplied `CapSet` and
//! re-checking the fired item's cap before invoking its action (the same fail-closed enforcement
//! `activate` performs for the cell/pixel projections). TrackPopupMenu owns its own popup HWND, dismiss,
//! and focus — no shell-window plumbing needed (contrast `Popup`/`CompletionPopup`, which share one).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const menu = @import("menu.zig");
const unicode = @import("../text/unicode.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const Cap = core.Cap;
const CapSet = core.CapSet;
const glyphs = core.glyphs;
const OverlayLayer = render.OverlayLayer;
const box_chrome = @import("box_chrome.zig");
const box = box_chrome.box;

/// A reserved cap id no real grant table ever issues, hence no `CapSet` can hold it. A child whose
/// declared cap exceeds its parent branch's authority is attenuated to `UNREACHABLE` — it stays in the
/// projection (visible, cap-gated) but can never be invoked (fail-closed). `activate` also short-circuits
/// on it defensively, so even a malformed `CapSet` containing `UNREACHABLE` cannot fire such an item.
pub const UNREACHABLE: Cap = std.math.maxInt(Cap);

/// `child ⊆ parent` in the opaque single-token cap lattice: `PUBLIC` is the bottom (⊆ everything), a cap
/// is ⊆ itself, and two distinct non-public caps are incomparable. A single opaque token has no internal
/// structure, so this is the honest minimal lattice; a richer CapSet-authority model (a branch delegating
/// a *set* of caps) is a documented follow-on, not needed for the per-item membrane.
pub fn capSubset(child: Cap, parent: Cap) bool {
    return child == core.PUBLIC or child == parent;
}

/// Attenuate a child item's declared invocation `child` cap against its parent branch's `parent` cap.
/// The capability membrane: a branch can only delegate authority it itself holds, so a submenu item may
/// require AT MOST the parent's cap. `child ⊆ parent` ⇒ the child's cap is honored unchanged; otherwise
/// (over-broad / forged) ⇒ `UNREACHABLE` (rejected, fail-closed). Re-applied at every open, so the
/// membrane composes down the whole menu tree.
pub fn attenuateChildCap(parent: Cap, child: Cap) Cap {
    return if (capSubset(child, parent)) child else UNREACHABLE;
}

/// One ContextMenu entry: a neutral `MenuItem` (label/action/separator) plus the `cap` a viewer must hold
/// to fire it (PUBLIC ⇒ always). The cap is the ContextMenu's binding of the neutral model to enforcement.
///
/// `sub_items` is the **cap-carrying submenu**: when non-empty, this Item is a branch whose children are
/// these `Item`s (each with its own cap), and opening it attenuates every child cap against THIS item's
/// `cap` (see `attenuateChildCap`). It takes precedence over the neutral `menu_item.children` (which is
/// cap-agnostic and opens children at PUBLIC — the legacy path, unchanged). Caller-owned, must outlive
/// the menu (the whole nested tree of `sub_items` is referenced by pointer while submenus are open).
pub const Item = struct {
    menu_item: menu.MenuItem,
    cap: Cap = core.PUBLIC,
    sub_items: []const Item = &.{},

    /// pub (01M28J4MT): a caller building the tree once and driving the cascade externally (the C ABI's
    /// `prism_contextmenu_open_submenu`, which cannot reach into this module's private helpers) needs the
    /// same "is this row a live, non-separator row" predicate `move`/`activate` use internally.
    pub fn selectable(self: Item) bool {
        return !self.menu_item.isSeparator();
    }

    /// A branch iff it has a cap-carrying submenu (`sub_items`) OR a neutral submenu (`menu_item.children`).
    pub fn isBranch(self: Item) bool {
        return self.sub_items.len > 0 or self.menu_item.isBranch();
    }
};

/// Maximum non-separator items exposed in the semantic face (the visual render is unbounded).
pub const MAX_SEM_ITEMS: usize = 64;

/// Maximum children in a submenu (branch MenuItem.children). Items beyond this are silently dropped.
pub const MAX_SUB_ITEMS: usize = 64;

/// A dummy vtable for semantic-stub Control nodes (no layout/render; children() → &.{}).
/// These stubs are leaf nodes in the projection — the projection only calls `children` on them.
const stub_vtable = Control.VTable{
    .measure = stubMeasure,
    .arrange = stubArrange,
    .render = stubRender,
    .children = stubChildren,
};
fn stubMeasure(_: *Control, _: Size, _: core.LayoutContext) Size {
    return .{};
}
fn stubArrange(_: *Control, _: Rect) void {}
fn stubRender(_: *const Control, _: *Surface) void {}
fn stubChildren(_: *const Control) []const *Control {
    return &.{};
}

pub const ContextMenu = struct {
    control: Control,
    /// The menu entries, top→bottom. Caller-owned, must outlive the menu.
    items: []const Item,
    /// The currently-highlighted row index (the keyboard cursor). Starts on the first selectable row.
    highlight: usize = 0,
    /// Set true by `activate` when a leaf fires — the host reads it, then pops + clears the overlay.
    activated: bool = false,

    // ── Semantic-face backing (item-level projection) ─────────────────────────────────────────────
    /// Per-item semantic stub Controls (role=.menuitem, name=display label, state, actions).
    sem_nodes: [MAX_SEM_ITEMS]Control = undefined,
    /// Per-item action backing: one [1]Action per item stub so sem_nodes[i].actions points into this.
    sem_actions: [MAX_SEM_ITEMS][1]core.Action = undefined,
    /// Pointers into sem_nodes — what childrenFn returns.
    sem_kids: [MAX_SEM_ITEMS]*Control = undefined,
    /// Number of valid entries in sem_nodes / sem_kids (≤ MAX_SEM_ITEMS, separators excluded).
    sem_n: usize = 0,
    /// Name arena: display text (mnemonic-stripped) for all items, contiguous.
    sem_names: core.FixedBuf(MAX_SEM_ITEMS * 64) = .{},

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        .widget = widgetFn,
    };

    pub fn init(items: []const Item) ContextMenu {
        var self: ContextMenu = undefined;
        self.initInPlace(items);
        return self;
    }

    /// Initialize `self` IN PLACE at its final address — no by-value return, no intermediate copy for a
    /// caller to forget to re-fix. `init` above is a convenience for a caller that constructs on its own
    /// stack and never moves the result (the overwhelming common case: the doc comment on `buildSemNodes`
    /// explains why that's safe); ANY caller that is about to write the result into storage that already
    /// has its own stable, final address (an overlay child slot, an arena-allocated tree node) should call
    /// THIS instead, directly on that address, so the self-referential `sem_nodes`/`sem_kids`/
    /// `sem_actions`/`sem_names` wiring `buildSemNodes` writes is correct from the start — never a stale
    /// address baked in during construction that the caller must remember to re-fix (01M28K3BR: the bug
    /// class this closes at the source — `openSubmenu` below is the first caller fixed this way; the C ABI
    /// adapter's `node.body.contextmenu.buildSemNodes()` re-fixup, `cabi/generated.zig`'s
    /// `prism_contextmenu_new`, is the same idea applied one level removed, since arena construction can't
    /// avoid an initial by-value write into the union).
    pub fn initInPlace(self: *ContextMenu, items: []const Item) void {
        self.* = .{
            .control = .{ .vtable = &vtable, .role = .list, .on_key = null },
            .items = items,
        };
        self.highlight = self.firstSelectable();
        self.buildSemNodes();
    }

    /// Populate `sem_nodes` / `sem_kids` from `items`. Called once in `init`. Separators are skipped;
    /// the display name (mnemonic `&` stripped) is interned in `sem_names`; each stub gets:
    ///   role = .menuitem
    ///   name = display text slice into sem_names
    ///   state.disabled = true iff the item has no action AND no children (neither leaf nor branch)
    ///   actions[0] = { .verb = .invoke, .cap = item.cap } for leaf items (have an action)
    ///              = { .verb = .scroll, .cap = item.cap } for branch items (have children, open submenu)
    ///              No action entry for items with neither (action=null, children=0).
    ///
    /// PUBLIC (01M1SZMYSK) so a caller that copies a freshly-`init`ed ContextMenu to its FINAL address
    /// (e.g. the C ABI, which builds it locally then stores it into a tree-owned Node) can call this
    /// AGAIN at that final address: every `sem_nodes[i]`/`sem_kids[i]`/`sem_actions[i]`/`sem_names` slice
    /// this function writes is SELF-REFERENTIAL (`sem_kids[i] = &self.sem_nodes[i]`, etc.) and therefore
    /// bakes in `self`'s address at call time — exactly the `Accordion._accordion`-dangling-back-pointer
    /// class of bug (session-rag 20260626080253/080458), just not previously caught here because nothing
    /// exercised ContextMenu's semantic children after a by-value move until this wave's C ABI adapter
    /// did (a TableView sharing the same tree/arena was enough to overwrite the stale addresses' backing
    /// memory, turning a a dangling-but-still-readable pointer into a real segfault). `init` itself is
    /// unaffected for a caller that never moves the returned value after construction.
    pub fn buildSemNodes(self: *ContextMenu) void {
        self.sem_n = 0;
        self.sem_names.len = 0;
        for (self.items) |it| {
            if (it.menu_item.isSeparator()) continue;
            if (self.sem_n >= MAX_SEM_ITEMS) break;
            const n = self.sem_n;

            // Strip the mnemonic & from the label, store display text in the name arena.
            var buf: [128]u8 = undefined;
            const m = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
            const start = self.sem_names.len;
            self.sem_names.put(m.text);
            const name_slice = self.sem_names.slice()[start..self.sem_names.len];

            // Choose the verb + action count based on the item shape.
            const is_leaf = (it.menu_item.action != null);
            const is_branch = it.isBranch();
            const n_actions: usize = if (is_leaf or is_branch) 1 else 0;
            const verb: core.Verb = if (is_branch) .scroll else .invoke;
            self.sem_actions[n] = .{.{ .verb = verb, .cap = it.cap }};

            self.sem_nodes[n] = Control{
                .vtable = &stub_vtable,
                .role = .menuitem,
                .name = name_slice,
                .sem_state = .{},
                .actions = if (n_actions > 0) self.sem_actions[n][0..1] else &.{},
            };
            self.sem_kids[n] = &self.sem_nodes[n];
            self.sem_n += 1;
        }
    }

    /// The overlay rect this menu wants anchored at `(ax, ay)` (typically the right-click point, absolute),
    /// clamped within `bounds`. Width = widest display label + 2 border cols (+ 1 for the branch `▶`
    /// indicator if any branch items are present); height = one row per item + 2 border rows. Shifts back
    /// onto the screen if it would overflow.
    pub fn rectFor(items: []const Item, ax: u16, ay: u16, bounds: Size) Rect {
        var max_w: u16 = 0;
        var has_branch = false;
        for (items) |it| {
            if (it.menu_item.isSeparator()) continue;
            if (it.isBranch()) has_branch = true;
            var buf: [128]u8 = undefined;
            const m = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
            const w = unicode.displayWidth(m.text);
            if (w > max_w) max_w = w;
        }
        // +1 for branch indicator glyph (`▶`/`>`) column on the right interior edge, if any branch present.
        const label_w = if (has_branch) max_w +| 1 else max_w;
        const w = @min(label_w +| 2, bounds.w);
        const h = @min(@as(u16, @intCast(@min(0xFFFD, items.len))) +| 2, bounds.h);
        var x = ax;
        var y = ay;
        if (x +| w > bounds.w) x = bounds.w -| w;
        if (y +| h > bounds.h) y = bounds.h -| h;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// Compute the submenu rect for a child ContextMenu anchored to the right of this menu's rect at the
    /// highlighted branch row. The child opens to the right (x = parent.x + parent.w); if it would
    /// overflow the right edge it falls back to the left of the parent. The y is the branch row's y.
    /// `parent_rect` is the absolute rect this ContextMenu is rendered at (from the overlay entry).
    pub fn subRectFor(child_items: []const Item, parent_rect: Rect, row_idx: usize, bounds: Size) Rect {
        // The branch row's absolute y: border(1) + row_idx rows + parent top.
        const row_y: u16 = parent_rect.y +| 1 +| @as(u16, @intCast(@min(row_idx, 0xFFFD)));
        // Prefer opening to the right of the parent.
        const ax_right: u16 = parent_rect.x +| parent_rect.w;
        const child_r_right = rectFor(child_items, ax_right, row_y, bounds);
        // If right-side overflow AND there's enough room on the left, flip.
        if (child_r_right.x +| child_r_right.w > bounds.w and parent_rect.x >= child_r_right.w) {
            const ax_left: u16 = parent_rect.x -| child_r_right.w;
            return rectFor(child_items, ax_left, row_y, bounds);
        }
        return child_r_right;
    }

    /// Open a submenu for the currently-highlighted branch item, initialising `child` and pushing it
    /// into `layer` at a rect derived from `parent_rect` (the absolute rect this menu occupies in the
    /// overlay) and `bounds` (screen size). `child` is CALLER-OWNED storage — it must remain stable
    /// (not moved) while the submenu is open, since the overlay holds a pointer to `child.control`.
    /// Typically the host has `var child_cm: ContextMenu = undefined` on the stack or as a field.
    ///
    /// The branch item's cap must be held in `caps`. Returns true if opened; false if:
    ///   - The highlighted item is not a branch, or
    ///   - The branch cap is not held, or
    ///   - `layer` is full (`error.Full`).
    /// Idempotency: call `closeSubmenu` first if `child` was already pushed — this function always
    /// (re-)initialises `child` and pushes it; it does NOT guard against double-push.
    /// Child item caps: the cap-carrying `sub_items` path attenuates each child's cap against the branch
    /// cap (`attenuateChildCap` — the membrane); the legacy `menu_item.children` path opens at PUBLIC.
    pub fn openSubmenu(
        self: *ContextMenu,
        child: *ContextMenu,
        child_items_buf: []Item, // caller-provided scratch: min MAX_SUB_ITEMS slots
        layer: *OverlayLayer,
        parent_rect: Rect,
        bounds: Size,
        caps: CapSet,
    ) bool {
        if (self.highlight >= self.items.len) return false;
        const it = self.items[self.highlight];
        if (!it.selectable()) return false;
        if (!it.isBranch()) return false;
        if (!caps.has(it.cap)) return false; // branch cap-gate
        // Notify the branch (on_open callback, if set).
        it.menu_item.fireOpen();
        // Build the child Item slice. PREFER the cap-carrying `sub_items` (per-child caps attenuated
        // against the branch's own cap — the membrane); fall back to the neutral, cap-agnostic
        // `menu_item.children` (PUBLIC — legacy behavior). `n` is clamped to the scratch buffer + cap.
        var n: usize = 0;
        if (it.sub_items.len > 0) {
            n = @min(it.sub_items.len, @min(child_items_buf.len, MAX_SUB_ITEMS));
            for (it.sub_items[0..n], 0..) |child_item, i| {
                var ci = child_item;
                ci.cap = attenuateChildCap(it.cap, child_item.cap); // ← attenuate down the tree
                child_items_buf[i] = ci;
            }
        } else {
            const children = it.menu_item.children;
            n = @min(children.len, @min(child_items_buf.len, MAX_SUB_ITEMS));
            for (children[0..n], 0..) |child_mi, i| {
                child_items_buf[i] = .{ .menu_item = child_mi, .cap = core.PUBLIC };
            }
        }
        const child_slice = child_items_buf[0..n];
        // initInPlace, NOT `child.* = ContextMenu.init(child_slice)`: `child` is already at its final,
        // caller-owned address (the overlay holds a pointer to `child.control` for as long as the
        // submenu is open), so building the self-referential sem_nodes/sem_kids/sem_actions/sem_names
        // wiring directly against `child` is correct from the start — no by-value copy that could leave
        // it pointing into a dead frame (01M28K3BR).
        // initInPlace, NOT `child.* = ContextMenu.init(child_slice)`: `child` is already at its final,
        // caller-owned address (the overlay holds a pointer to `child.control` for as long as the
        // submenu is open), so building the self-referential sem_nodes/sem_kids/sem_actions/sem_names
        // wiring directly against `child` is correct from the start — no by-value copy that could leave
        // it pointing into a dead frame (01M28K3BR).
        child.initInPlace(child_slice);
        // Push the child into the overlay.
        const child_rect = subRectFor(child_slice, parent_rect, self.highlight, bounds);
        _ = layer.push(&child.control, child_rect) catch return false; // overlay full
        return true;
    }

    /// Remove `child` from `layer` (if present). The host calls this on Escape-in-child or
    /// outside-click, before popping the parent, to avoid orphaned overlay entries.
    pub fn closeSubmenu(child: *ContextMenu, layer: *OverlayLayer) void {
        _ = layer.remove(&child.control);
    }

    fn firstSelectable(self: *const ContextMenu) usize {
        for (self.items, 0..) |it, i| if (it.selectable()) return i;
        return 0;
    }

    /// Move the highlight by `delta` (+1 down, -1 up), skipping separators, wrapping at the ends. A no-op
    /// if there is no selectable row.
    pub fn move(self: *ContextMenu, delta: isize) void {
        const n = self.items.len;
        if (n == 0) return;
        var steps: usize = 0;
        var idx: isize = @intCast(self.highlight);
        while (steps < n) : (steps += 1) {
            idx = @mod(idx + delta, @as(isize, @intCast(n)));
            const ui: usize = @intCast(idx);
            if (self.items[ui].selectable()) {
                self.highlight = ui;
                self.control.invalidate(.visual);
                return;
            }
        }
    }

    /// Activate the highlighted row under `caps`: if it's a selectable leaf whose `cap` is held, fire its
    /// action and set `activated` (the host then closes the menu). A separator, a cap-denied row, or a
    /// branch fires nothing. Returns true iff an action fired (the menu should close). This is the
    /// cap-check enforcement point — the same gate `invokeAction` applies to a control's action.
    pub fn activate(self: *ContextMenu, caps: CapSet) bool {
        if (self.highlight >= self.items.len) return false;
        const it = self.items[self.highlight];
        if (!it.selectable()) return false;
        if (it.cap == UNREACHABLE) return false; // fail-closed: an attenuated/forged child never fires
        if (!caps.has(it.cap)) return false; // cap-gated: not held ⇒ no-op (projection==enforcement)
        if (it.menu_item.action) |action| {
            action(it.menu_item.ctx);
            self.activated = true;
            return true;
        }
        return false; // a branch (submenu) has no action of its own in this slice
    }

    /// Classify + apply a keypress: Up/Down move the highlight, Enter/Space activate a leaf (returns true
    /// if it fired ⇒ host closes), Escape requests close (returns false, host pops on its own Escape
    /// handling). Enter on a branch returns false (no leaf fired) — the host should call `openSubmenu`.
    /// Right-arrow (0xF004) opens a branch submenu when called via `onKeyInOverlay`; here it returns false
    /// without a layer reference. Mirrors `message_box.classifyKey`'s virtual-key codes.
    pub fn onKey(self: *ContextMenu, key: u21, caps: CapSet) bool {
        switch (key) {
            0xF002 => {
                self.move(-1);
                return false;
            }, // Up
            0xF003 => {
                self.move(1);
                return false;
            }, // Down
            '\r', '\n', ' ' => return self.activate(caps),
            else => return false,
        }
    }

    /// Full overlay-aware key handler: identical to `onKey` but with access to the overlay layer,
    /// parent rect, and caller-provided child storage so it can open/close submenus inline. The host
    /// should call THIS method (not `onKey`) when the ContextMenu is in an overlay and submenu
    /// cascades are desired. `child` and `child_items_buf` are the same caller-owned storage passed to
    /// `openSubmenu`; the host keeps them stable for the duration the submenu may be open.
    ///   Enter/Space on a branch → `openSubmenu` (returns false, submenu opened, no leaf fired).
    ///   Right-arrow (0xF004) on a branch → `openSubmenu` (same as Enter for a branch).
    ///   Left-arrow  (0xF001) → `closeSubmenu` on `child` (returns false, child dismissed).
    ///   All other keys → same as `onKey`.
    pub fn onKeyInOverlay(
        self: *ContextMenu,
        key: u21,
        caps: CapSet,
        child: *ContextMenu,
        child_items_buf: []Item,
        layer: *OverlayLayer,
        parent_rect: Rect,
        bounds: Size,
    ) bool {
        switch (key) {
            0xF002 => {
                self.move(-1);
                return false;
            }, // Up
            0xF003 => {
                self.move(1);
                return false;
            }, // Down
            0xF004 => { // Right-arrow: open submenu on a branch
                _ = self.openSubmenu(child, child_items_buf, layer, parent_rect, bounds, caps);
                return false;
            },
            0xF001 => { // Left-arrow: close child submenu (return focus to parent)
                closeSubmenu(child, layer);
                return false;
            },
            '\r', '\n', ' ' => {
                // For a branch: open its submenu (don't fire a leaf action).
                if (self.highlight < self.items.len and self.items[self.highlight].isBranch()) {
                    _ = self.openSubmenu(child, child_items_buf, layer, parent_rect, bounds, caps);
                    return false;
                }
                return self.activate(caps);
            },
            else => return false,
        }
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ContextMenu = @fieldParentPtr("control", c);
        _ = ctx;
        const want = rectFor(self.items, 0, 0, .{ .w = 0xFFFF, .h = 0xFFFF });
        return .{ .w = @min(want.w, avail.w), .h = @min(want.h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // rows are drawn directly in render against `rect`; no child controls to place
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ContextMenu = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const border = s.theme.color(.border);
        const bg = s.theme.color(.bg);
        const fg = s.theme.color(.fg);
        const accent = s.theme.color(.accent);
        drawBox(s, r, border, bg);
        if (r.w < 3 or r.h < 3) return;

        const interior_end = r.x + r.w - 1; // exclusive of the right border
        const sep_h = box("─", "-");
        const branch_glyph = box("▶", ">"); // branch indicator: rightward triangle / ASCII fallback
        var row: u16 = 0;
        for (self.items) |it| {
            const ry = r.y + 1 + row;
            if (ry >= r.y + r.h - 1) break; // out of interior rows
            if (it.menu_item.isSeparator()) {
                // a divider rule across the interior
                var x: u16 = r.x + 1;
                while (x < interior_end) : (x += 1) s.putCluster(x, ry, sep_h, 1, border, bg);
            } else {
                const highlighted = (row == @as(u16, @intCast(@min(self.highlight, 0xFFFF))));
                const ink: Color = if (highlighted) accent else fg;
                var buf: [128]u8 = undefined;
                const m = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
                // Fill the row's interior with bg first (so the highlight reads as a full-width bar look).
                var fx: u16 = r.x + 1;
                while (fx < interior_end) : (fx += 1) s.putCluster(fx, ry, " ", 1, ink, bg);
                _ = render.drawText(s, r.x + 1, ry, interior_end, m.text, ink);
                // Branch indicator: draw `▶`/`>` in the last interior column.
                if (it.isBranch() and interior_end > r.x + 1) {
                    s.putCluster(interior_end - 1, ry, branch_glyph, 1, ink, bg);
                }
            }
            row += 1;
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const ContextMenu = @fieldParentPtr("control", c);
        // Return the semantic stubs (populated in init, separators excluded). These are the item-level
        // nodes the a11y projection walks — role=.menuitem, name=display label, actions cap-gated.
        // The visual render is unchanged (drawRect directly from items); the stubs are projection-only.
        return self.sem_kids[0..self.sem_n];
    }

    /// Native-widget mapping (win32 `TrackPopupMenuEx`, see the file doc comment). Returns a bare
    /// `.context_menu`-kind descriptor with NO item payload — unlike a leaf's caption or a list's flat
    /// `items`, a cascading cap-carrying submenu tree isn't a scalar the generic `NativeWidget` descriptor
    /// can carry without re-deriving `attenuateChildCap`'s membrane a second time; the win32 backend's
    /// `showContextMenu` takes `*ContextMenu` directly and reads `items`/`sub_items` off it (the
    /// `.statusbar` kind's `@fieldParentPtr` cast-back is the existing precedent for this shape). Present
    /// only so `vtable.widget != null` is a discoverable, host-testable "has a native mapping" contract.
    fn widgetFn(c: *const Control) core.NativeWidget {
        _ = c;
        return .{ .kind = .context_menu };
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the USER32 `TrackPopupMenu` panel). DEFINING
    /// feature: a RAISED popup panel — a `bevelFrame` (lit top/left, shadow bottom/right) over a bg fill —
    /// carrying one text row per item, an accent-filled selection highlight on the highlighted row, and a
    /// separator item drawn as a thin etched 1px rule. Each row's text is drawn here (the pixel backend's
    /// `paintControl` is flat — it does not recurse into the semantic stubs). No-op when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ContextMenu = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) Panel face fill + a raised bevel frame (the popup pops UP off the surface).
        const bg = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit = bevel.light;
        const dark = bevel.dark; // calculated shadow
        painter.bevelFrame(r, lit, dark, m.bevel_width);

        // 2) Rows: one pixel-line-height apart, inset by the bevel + pad. A separator is an etched 1px rule;
        //    the highlighted row gets an accent fill with bg-inked text; others ink fg over bg.
        const fg = painter.resolveColor(theme.color(.fg), false);
        const accent = painter.resolveColor(theme.color(.accent), true);
        const sel_text = painter.resolveColor(theme.color(.bg), false);
        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const x0 = r.x +| pad;
        const inner_right = r.x +| r.w -| pad;
        const inner_bottom = r.y +| r.h -| pad;

        var row: usize = 0;
        for (self.items) |it| {
            const ty = r.y +| pad +| @as(u32, @intCast(row)) *| lh;
            if (ty +| lh > inner_bottom) break; // past the inner field
            if (it.menu_item.isSeparator()) {
                // an etched 1px rule across the interior (dark wall traced by a lit wall).
                const sy = ty +| lh / 2;
                painter.fillRect(.{ .x = x0, .y = sy, .w = inner_right -| x0, .h = 1 }, dark);
                painter.fillRect(.{ .x = x0, .y = sy +| 1, .w = inner_right -| x0, .h = 1 }, lit);
            } else {
                const highlighted = (row == @min(self.highlight, std.math.maxInt(usize)));
                var buf: [128]u8 = undefined;
                const mn = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
                if (highlighted) {
                    painter.fillRect(.{ .x = x0, .y = ty, .w = inner_right -| x0, .h = lh }, accent);
                    painter.drawText(x0, ty, mn.text, sel_text, accent);
                } else {
                    painter.drawText(x0, ty, mn.text, fg, bg);
                }
            }
            row += 1;
        }
    }
};

const drawBox = box_chrome.drawBox;

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

var cm_fired: u32 = 0;
fn cmAction(_: ?*anyopaque) void {
    cm_fired += 1;
}

fn sampleItems() [4]Item {
    return .{
        .{ .menu_item = .{ .label = "&Cut", .action = cmAction } },
        .{ .menu_item = .{ .label = "C&opy", .action = cmAction } },
        .{ .menu_item = .{ .separator = true } },
        .{ .menu_item = .{ .label = "&Paste", .action = cmAction }, .cap = 5 }, // cap-gated
    };
}

test "ContextMenu: init highlights the first selectable row" {
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expectEqual(core.Role.list, cm.control.role);
    // Three non-separator items → three semantic child stubs.
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(@as(usize, 3), kids.len);
    try testing.expectEqual(core.Role.menuitem, kids[0].role);
}

test "ContextMenu: maps to WidgetKind.context_menu (native TrackPopupMenu mapping)" {
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    try testing.expect(cm.control.vtable.widget != null);
    const wgt = cm.control.vtable.widget.?(&cm.control);
    try testing.expectEqual(core.WidgetKind.context_menu, wgt.kind);
}

test "ContextMenu: move skips separators and wraps" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.move(1); // 0 → 1
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    cm.move(1); // 1 → skip separator(2) → 3
    try testing.expectEqual(@as(usize, 3), cm.highlight);
    cm.move(1); // 3 → wrap → 0
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    cm.move(-1); // 0 → wrap back, skip separator → 3
    try testing.expectEqual(@as(usize, 3), cm.highlight);
}

test "ContextMenu: activate fires the highlighted leaf's action and is cap-checked" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items); // highlight on "Cut" (PUBLIC)
    cm_fired = 0;
    try testing.expect(cm.activate(.{})); // no caps needed for Cut
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expect(cm.activated);

    // Move to the cap-gated "Paste" (cap 5).
    var cm2 = ContextMenu.init(&items);
    cm2.highlight = 3;
    cm_fired = 0;
    try testing.expect(!cm2.activate(.{})); // cap 5 not held ⇒ denied, fires nothing
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expect(!cm2.activated);
    try testing.expect(cm2.activate(.{ .held = &.{5} })); // holding cap 5 ⇒ fires
    try testing.expectEqual(@as(u32, 1), cm_fired);
}

test "ContextMenu: activating a separator-highlighted row fires nothing" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.highlight = 2; // the separator
    cm_fired = 0;
    try testing.expect(!cm.activate(.{ .held = &.{5} }));
    try testing.expectEqual(@as(u32, 0), cm_fired);
}

test "ContextMenu: onKey routes arrows to move, Enter to activate" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm_fired = 0;
    try testing.expect(!cm.onKey(0xF003, .{})); // Down → 1 (no fire)
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    try testing.expect(!cm.onKey(0xF002, .{})); // Up → 0
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expect(cm.onKey('\r', .{})); // Enter → fire "Cut"
    try testing.expectEqual(@as(u32, 1), cm_fired);
}

test "ContextMenu: rectFor sizes to the widest label + border, anchored + clamped" {
    const items = sampleItems();
    const r = ContextMenu.rectFor(&items, 3, 4, .{ .w = 40, .h = 20 });
    // widest display label is "Paste" (5) → +2 border = 7; 4 items + 2 border = 6 rows
    try testing.expectEqual(@as(u16, 7), r.w);
    try testing.expectEqual(@as(u16, 6), r.h);
    try testing.expectEqual(@as(u16, 3), r.x);
    try testing.expectEqual(@as(u16, 4), r.y);
    // anchored at the far corner → shifts onto screen
    const clamped = ContextMenu.rectFor(&items, 39, 19, .{ .w = 40, .h = 20 });
    try testing.expect(clamped.x + clamped.w <= 40 and clamped.y + clamped.h <= 20);
}

test "ContextMenu: renders a bordered list, the highlighted row in accent (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = ContextMenu.rectFor(&items, 0, 0, .{ .w = 20, .h = 10 });
    _ = try layer.push(&cm.control, r);

    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // border corner
    // first row label "Cut" inside the border (display text strips the & mnemonic)
    try testing.expectEqualStrings("C", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqualStrings("u", s.at(r.x + 2, r.y + 1).glyph());
    try testing.expectEqualStrings("t", s.at(r.x + 3, r.y + 1).glyph());
    // the highlighted (first) row inks in the accent token (yellow in the default theme)
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 1).fg);
    // a non-highlighted row inks in fg (green)
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 2).fg);
    // the separator row (3rd item, surface row r.y+3) is a divider rule
    try testing.expectEqualStrings("-", s.at(r.x + 1, r.y + 3).glyph());
}

// ── a11y / semantic projection tests ────────────────────────────────────────────────────────────
const semantic = @import("../semantic/semantic.zig");

test "ContextMenu a11y: sem children are role=menuitem, separators excluded" {
    // Arrange: Cut/Copy/---/Paste(cap-gated)
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    // 4 items, 1 separator → 3 semantic children
    try testing.expectEqual(@as(usize, 3), kids.len);
    // Each child is role=.menuitem
    for (kids) |k| try testing.expectEqual(core.Role.menuitem, k.role);
}

test "ContextMenu a11y: reading order matches item order, names are mnemonic-stripped" {
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    // kids[0] = "Cut" (from "&Cut"), kids[1] = "Copy" (from "C&opy"), kids[2] = "Paste" (from "&Paste")
    try testing.expectEqualStrings("Cut", kids[0].name);
    try testing.expectEqualStrings("Copy", kids[1].name);
    try testing.expectEqualStrings("Paste", kids[2].name);
}

test "ContextMenu a11y: leaf items carry invoke verb gated by their cap" {
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    // "Cut" (PUBLIC) → 1 action, verb=invoke, cap=PUBLIC
    try testing.expectEqual(@as(usize, 1), kids[0].actions.len);
    try testing.expectEqual(core.Verb.invoke, kids[0].actions[0].verb);
    try testing.expectEqual(core.PUBLIC, kids[0].actions[0].cap);
    // "Paste" (cap 5) → 1 action, verb=invoke, cap=5
    try testing.expectEqual(@as(usize, 1), kids[2].actions.len);
    try testing.expectEqual(core.Verb.invoke, kids[2].actions[0].verb);
    try testing.expectEqual(@as(core.Cap, 5), kids[2].actions[0].cap);
}

test "ContextMenu a11y: branch item carries scroll verb (submenu-open), no-action item has no actions" {
    // A branch item: children but no action
    const sub = [_]menu.MenuItem{.{ .label = "Sub1", .action = cmAction }};
    const items2 = [_]Item{
        .{ .menu_item = .{ .label = "Edit", .children = &sub } }, // branch
        .{ .menu_item = .{ .label = "NoOp" } }, // no action, no children → 0 actions
    };
    const cm = ContextMenu.init(&items2);
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(@as(usize, 2), kids.len);
    // Branch "Edit" → verb=.scroll (submenu-open), cap=PUBLIC
    try testing.expectEqual(@as(usize, 1), kids[0].actions.len);
    try testing.expectEqual(core.Verb.scroll, kids[0].actions[0].verb);
    // "NoOp" (no action, no children) → 0 actions
    try testing.expectEqual(@as(usize, 0), kids[1].actions.len);
}

test "ContextMenu a11y: semantic projection emits one menuitem per non-separator in reading order" {
    // Revert-proof: confirm the projection actually walks the stubs, not a static &.{}.
    // If childrenFn returned &.{} the way it used to, this test would see zero children and fail.
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    var v = semantic.SemanticText{};
    semantic.semanticView(&cm.control, .{ .caps = .{ .held = &.{5} }, .host_focused = true }, &v);
    const out = v.slice();
    // The list root appears first, then 3 menuitem children indented.
    try testing.expect(std.mem.indexOf(u8, out, "list") != null);
    try testing.expect(std.mem.indexOf(u8, out, "menuitem \"Cut\"") != null);
    try testing.expect(std.mem.indexOf(u8, out, "menuitem \"Copy\"") != null);
    try testing.expect(std.mem.indexOf(u8, out, "menuitem \"Paste\"") != null);
    // With cap 5 held, "Paste"'s invoke action is visible.
    try testing.expect(std.mem.indexOf(u8, out, "\"Paste\" {invoke}") != null);
    // Separator is excluded entirely.
    try testing.expect(std.mem.indexOf(u8, out, "separator") == null);
}

test "ContextMenu a11y: revert-proof — without the stubs, no menuitem nodes appear" {
    // This test documents what the old behavior was (childrenFn returned &.{}).
    // We prove the stubs ARE there by checking kids.len > 0; if someone removes buildSemNodes()
    // the count drops to 0 and this test fails — demonstrating the guard.
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expect(kids.len > 0); // was 0 before this change
    // Also prove the old code path (no kids) would have produced no menuitem in the text projection.
    // We can't un-init, so just confirm the item-level role appears in the actual output.
    var v = semantic.SemanticText{};
    semantic.semanticView(&cm.control, .{ .host_focused = true }, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "menuitem") != null);
}

// ── submenu cascade tests ────────────────────────────────────────────────────────────────────────
// The legacy cap-agnostic `menu_item.children` path opens children at PUBLIC (the branch's own cap gates
// the open). The cap-carrying `Item.sub_items` path attenuates each child against the branch cap — see
// the "per-child cap attenuation" tests below.

var sub_fired: u32 = 0;
fn subAction(_: ?*anyopaque) void {
    sub_fired += 1;
}

// File-scope stable data for all submenu tests.
const sub_children_global = [_]menu.MenuItem{
    .{ .label = "Sub1", .action = subAction },
    .{ .label = "Sub2", .action = subAction },
};
const branch_items_global = [_]Item{
    .{ .menu_item = .{ .label = "&Edit", .children = &sub_children_global } }, // branch, PUBLIC
    .{ .menu_item = .{ .label = "&View", .action = cmAction } }, // leaf, PUBLIC
    .{ .menu_item = .{ .label = "&Format", .children = &sub_children_global }, .cap = 7 }, // branch, cap=7
};
const sub_children_global_items = [_]Item{
    .{ .menu_item = sub_children_global[0] },
    .{ .menu_item = sub_children_global[1] },
};

test "ContextMenu submenu: openSubmenu on a branch pushes a child into the overlay" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);
    try testing.expectEqual(@as(usize, 0), cm.highlight); // "Edit" — a branch

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    // Caller-owned child storage.
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    // The overlay now has 2 entries: parent + child.
    try testing.expectEqual(@as(usize, 2), layer.count);
    // The topmost entry is the child.
    try testing.expectEqual(&child_cm.control, layer.top().?);
    // The child has 2 items (Sub1, Sub2).
    try testing.expectEqual(@as(usize, 2), child_cm.items.len);
}

test "ContextMenu submenu: invoking a child leaf fires its action (cap-checked)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));

    sub_fired = 0;
    try testing.expectEqual(@as(usize, 0), child_cm.highlight); // first selectable
    try testing.expect(child_cm.activate(.{})); // cap=PUBLIC → fires
    try testing.expectEqual(@as(u32, 1), sub_fired);
    try testing.expect(child_cm.activated);
}

test "ContextMenu submenu: cap-denied branch stays closed" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);
    cm.highlight = 2; // "&Format" — branch, cap=7

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    // Without cap 7: denied.
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 1), layer.count); // only the parent

    // With cap 7: succeeds.
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{7} }));
    try testing.expectEqual(@as(usize, 2), layer.count);
}

test "ContextMenu submenu: closeSubmenu removes the child from the overlay" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 2), layer.count);

    ContextMenu.closeSubmenu(&child_cm, &layer);
    try testing.expectEqual(@as(usize, 1), layer.count); // parent still in overlay
    try testing.expectEqual(&cm.control, layer.top().?);
}

test "ContextMenu submenu: openSubmenu on a leaf (no children) returns false" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);
    cm.highlight = 1; // "&View" — leaf

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 1), layer.count);
}

test "ContextMenu submenu: onKeyInOverlay Right-arrow opens branch, Left-arrow closes it" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    // Right-arrow: opens the submenu.
    _ = cm.onKeyInOverlay(0xF004, .{}, &child_cm, &child_buf, &layer, parent_rect, bounds);
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expectEqual(&child_cm.control, layer.top().?);

    // Left-arrow: closes the child.
    _ = cm.onKeyInOverlay(0xF001, .{}, &child_cm, &child_buf, &layer, parent_rect, bounds);
    try testing.expectEqual(@as(usize, 1), layer.count);
    try testing.expectEqual(&cm.control, layer.top().?);
}

test "ContextMenu submenu: onKeyInOverlay Enter on a branch opens submenu (no leaf fired)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global); // highlight=0, "Edit" is a branch

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    sub_fired = 0;
    const result = cm.onKeyInOverlay('\r', .{}, &child_cm, &child_buf, &layer, parent_rect, bounds);
    try testing.expect(!result); // false: submenu opened, no leaf action fired
    try testing.expectEqual(@as(u32, 0), sub_fired);
    try testing.expectEqual(@as(usize, 2), layer.count); // child pushed
}

test "ContextMenu submenu: onKeyInOverlay Enter on a leaf fires action and returns true" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);
    cm.highlight = 1; // "&View" — leaf

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    cm_fired = 0;
    const result = cm.onKeyInOverlay('\r', .{}, &child_cm, &child_buf, &layer, parent_rect, bounds);
    try testing.expect(result); // true: leaf fired
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 1), layer.count); // no child pushed
}

// Helper for the 01M28K3BR regression test below: calls `openSubmenu` from ITS OWN stack frame so that
// frame (and `openSubmenu`'s, and the OLD `ContextMenu.init`'s local `self` inside it) is entirely dead
// once this function returns to its caller — the shape the bug needed (`buildSemNodes` baking in an
// address that belongs to a frame nobody holds any more).
fn openSubmenuInADeadFrame(
    cm: *ContextMenu,
    child: *ContextMenu,
    child_buf: []Item,
    layer: *OverlayLayer,
    parent_rect: Rect,
    bounds: Size,
) void {
    _ = cm.openSubmenu(child, child_buf, layer, parent_rect, bounds, .{});
}

// Stomps a large stack region with recognizable non-zero bytes — turns a dangling-but-still-readable
// pointer into visibly WRONG data instead of a pointer that happens to still read back correctly (the
// class of false-negative the old bug's doc comment calls out: "ContextMenu alone often 'got lucky'").
fn clobberStack() void {
    var junk: [8192]u8 = undefined;
    for (&junk, 0..) |*b, i| b.* = @truncate(i +% 0x5a);
    std.mem.doNotOptimizeAway(&junk);
}

test "ContextMenu submenu: openSubmenu builds the child's semantic nodes at the child's OWN stable address, not a dead frame (01M28K3BR)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global); // highlight=0, "Edit" — a branch with Sub1/Sub2

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);

    // Caller-owned child storage, stable in THIS test frame (never moved after this call).
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    // Open the submenu from a frame that is dead the instant this call returns...
    openSubmenuInADeadFrame(&cm, &child_cm, &child_buf, &layer, parent_rect, bounds);
    // ...then stomp the stack region that dead frame occupied.
    clobberStack();

    // If `buildSemNodes` had run against a stale (now-clobbered) address, these reads would see garbage
    // (wrong role, corrupted/empty name slices, wrong lengths) rather than the real Sub1/Sub2 data.
    const kids = child_cm.control.vtable.children(&child_cm.control);
    try testing.expectEqual(@as(usize, 2), kids.len);
    for (kids) |k| try testing.expectEqual(core.Role.menuitem, k.role);
    try testing.expectEqualStrings("Sub1", kids[0].name);
    try testing.expectEqualStrings("Sub2", kids[1].name);
    try testing.expectEqual(@as(usize, 1), kids[0].actions.len);
    try testing.expectEqual(core.Verb.invoke, kids[0].actions[0].verb);

    // Structural check, independent of whatever garbage happens to be readable at a stale address: the
    // sem_kids/name-slice pointers must point INTO child_cm's OWN storage, not some other frame's copy.
    const names_start = @intFromPtr(&child_cm.sem_names);
    const names_end = names_start + @sizeOf(@TypeOf(child_cm.sem_names));
    const name_ptr = @intFromPtr(kids[0].name.ptr);
    try testing.expect(name_ptr >= names_start and name_ptr < names_end);
    try testing.expectEqual(&child_cm.sem_nodes[0], kids[0]);
}

test "ContextMenu submenu: subRectFor anchors child to the right of parent" {
    const bounds = Size{ .w = 60, .h = 20 };
    const parent_rect = Rect{ .x = 2, .y = 2, .w = 10, .h = 5 };
    const child_r = ContextMenu.subRectFor(&sub_children_global_items, parent_rect, 0, bounds);
    // Child x = parent.x(2) + parent.w(10) = 12.
    try testing.expectEqual(@as(u16, 12), child_r.x);
    // Child y = parent.y(2) + border(1) + row(0) = 3.
    try testing.expectEqual(@as(u16, 3), child_r.y);
}

test "ContextMenu submenu: branch indicator renders `>` in ascii7 mode" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var cm = ContextMenu.init(&branch_items_global);
    const bounds = Size{ .w = 60, .h = 20 };
    var layer = OverlayLayer{};
    const r = ContextMenu.rectFor(&branch_items_global, 0, 0, bounds);
    _ = try layer.push(&cm.control, r);

    var s = try Surface.init(testing.allocator, 60, 20);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // First row is "Edit" (a branch) — the last interior cell should be `>`.
    const interior_end: u16 = r.x + r.w - 1; // right border column (exclusive of interior)
    try testing.expectEqualStrings(">", s.at(interior_end - 1, r.y + 1).glyph());
    // Second row is "View" (a leaf) — no branch indicator there.
    try testing.expectEqualStrings(" ", s.at(interior_end - 1, r.y + 2).glyph());
}

// ── native pixel paint — the raised popup panel + selection highlight (rendering Projection 2) ──────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "ContextMenu native paint: a RAISED panel + an accent-filled selection-highlight row" {
    const items = sampleItems(); // highlight starts on row 0 ("Cut")
    var cm = ContextMenu.init(&items);
    cm.control.native_paint = true;
    cm.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 80 };
    var ps = try PixelSurface.init(testing.allocator, 120, 80);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 80 });
    cm.control.paint(&painter, cm.control.rect, &native_test_theme);

    const lit = rgbaOf(.cyan, false); // bevel_light (raised top/left)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow (raised bottom/right)
    // Raised panel: top-left lit, bottom-right shadow.
    try testing.expectEqual(lit, ps.get(0, 0));
    try testing.expectEqual(shadow, ps.get(119, 79));
    // The highlighted row 0 carries an accent fill. Scan the first row's inner band for an accent pixel.
    const accent = rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4; // bevel_width + control_pad
    var found = false;
    var x: u32 = pad;
    while (x < 110) : (x += 1) {
        if (ps.get(x, pad + 2) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the selection highlight is present on the highlighted row
}

test "ContextMenu native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.control.native_paint = true;
    cm.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 80 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .blue,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!cm.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 120, 80);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 80 });
    cm.control.paint(&painter, cm.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ContextMenu native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;
    const items = sampleItems(); // native_paint = false (default)
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = ContextMenu.rectFor(&items, 0, 0, .{ .w = 20, .h = 10 });
    _ = try layer.push(&cm.control, r);
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);
    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // border corner — unperturbed
    try testing.expectEqualStrings("C", s.at(r.x + 1, r.y + 1).glyph()); // "Cut" first row
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 1).fg); // highlighted row in accent
}

// ── per-child cap attenuation (the membrane down the menu tree) ─────────────────────────────────────
// A branch's cap-carrying `sub_items` are attenuated against the branch's own cap on open: a child may
// require AT MOST the parent's authority; an over-broad (forged) child is rejected to UNREACHABLE.

// A cap-carrying submenu under a branch gated by cap=7.
//   "InScope" cap=7        → ⊆ parent(7) → honored (7)
//   "Public"  cap=PUBLIC   → PUBLIC ⊆ all → honored (PUBLIC)
//   "Forged"  cap=9        → ⊄ parent(7) → REJECTED → UNREACHABLE
const att_sub_items = [_]Item{
    .{ .menu_item = .{ .label = "InScope", .action = subAction }, .cap = 7 },
    .{ .menu_item = .{ .label = "Public", .action = subAction }, .cap = core.PUBLIC },
    .{ .menu_item = .{ .label = "Forged", .action = subAction }, .cap = 9 },
};
const att_branch_items = [_]Item{
    .{ .menu_item = .{ .label = "&Tools" }, .cap = 7, .sub_items = &att_sub_items }, // branch via sub_items
};

test "ContextMenu attenuation: capSubset + attenuateChildCap honor PUBLIC/self, reject over-broad" {
    // capSubset: the opaque single-token lattice — PUBLIC is bottom, a cap ⊆ itself, others incomparable.
    try testing.expect(capSubset(core.PUBLIC, 7)); // PUBLIC ⊆ anything
    try testing.expect(capSubset(7, 7)); // reflexive
    try testing.expect(!capSubset(9, 7)); // distinct non-public ⇒ incomparable ⇒ over-broad
    try testing.expect(capSubset(core.PUBLIC, core.PUBLIC));
    // attenuateChildCap: honored ⇒ child's cap unchanged; over-broad ⇒ UNREACHABLE.
    try testing.expectEqual(@as(Cap, 7), attenuateChildCap(7, 7));
    try testing.expectEqual(@as(Cap, core.PUBLIC), attenuateChildCap(7, core.PUBLIC));
    try testing.expectEqual(UNREACHABLE, attenuateChildCap(7, 9));
    // A PUBLIC parent can delegate ONLY PUBLIC (it holds no real authority to grant).
    try testing.expectEqual(@as(Cap, core.PUBLIC), attenuateChildCap(core.PUBLIC, core.PUBLIC));
    try testing.expectEqual(UNREACHABLE, attenuateChildCap(core.PUBLIC, 7));
}

test "ContextMenu attenuation: sub_items child caps are attenuated against the branch cap on open" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&att_branch_items); // highlight 0 = "&Tools" (branch via sub_items, cap=7)
    try testing.expect(att_branch_items[0].isBranch());
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&att_branch_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    // The branch cap (7) gates the open.
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{7} }));
    try testing.expectEqual(@as(usize, 3), child_cm.items.len);
    // InScope(7) honored, Public(0) honored, Forged(9) → UNREACHABLE.
    try testing.expectEqual(@as(Cap, 7), child_cm.items[0].cap);
    try testing.expectEqual(@as(Cap, core.PUBLIC), child_cm.items[1].cap);
    try testing.expectEqual(UNREACHABLE, child_cm.items[2].cap);
}

test "ContextMenu attenuation: a forged (over-broad) child cannot be invoked even holding its declared cap" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&att_branch_items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&att_branch_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{7} }));

    sub_fired = 0;
    child_cm.highlight = 2; // "Forged" → attenuated to UNREACHABLE
    // Holding its ORIGINAL declared cap (9) must NOT fire it — the membrane rewrote the effective cap.
    try testing.expect(!child_cm.activate(.{ .held = &.{9} }));
    // Even a malformed CapSet that holds the UNREACHABLE sentinel must NOT fire it (defensive guard).
    try testing.expect(!child_cm.activate(.{ .held = &.{UNREACHABLE} }));
    try testing.expectEqual(@as(u32, 0), sub_fired);

    // The honored in-scope child (cap 7) DOES fire when its cap is held.
    child_cm.highlight = 0; // "InScope"
    try testing.expect(child_cm.activate(.{ .held = &.{7} }));
    try testing.expectEqual(@as(u32, 1), sub_fired);

    // The PUBLIC child fires with no caps held at all.
    child_cm.highlight = 1; // "Public"
    sub_fired = 0;
    try testing.expect(child_cm.activate(.{}));
    try testing.expectEqual(@as(u32, 1), sub_fired);
}

test "ContextMenu attenuation: empty sub_items is NOT a branch (no submenu opens) — red-team empty-children" {
    const bounds = Size{ .w = 60, .h = 20 };
    // sub_items explicitly empty AND no neutral children ⇒ a plain (cap-gated) leaf/no-op, not a branch.
    const items = [_]Item{
        .{ .menu_item = .{ .label = "Empty" }, .cap = 3, .sub_items = &.{} },
    };
    try testing.expect(!items[0].isBranch());
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    // Not a branch ⇒ openSubmenu refuses even with the cap held; nothing is pushed.
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{3} }));
    try testing.expectEqual(@as(usize, 1), layer.count);
}

test "ContextMenu attenuation: openSubmenu writes attenuated COPIES into the caller buffer (lifetime contract)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&att_branch_items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&att_branch_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{7} }));
    // The child's items alias the caller's scratch buffer (the attenuated copies live there) —
    // NOT the source att_sub_items. So child storage + the buffer must outlive the open submenu.
    try testing.expect(child_cm.items.ptr == @as([*]const Item, &child_buf));
    // The source declarations are UNMUTATED (attenuation never writes back into sub_items).
    try testing.expectEqual(@as(Cap, 9), att_sub_items[2].cap); // "Forged" still carries its declared 9
}

// ── deep nesting: the membrane composes down the tree (red-team deep-nesting) ────────────────────────
// Shared grandchildren: one PUBLIC, one cap=7.
const gc_items = [_]Item{
    .{ .menu_item = .{ .label = "GcPublic", .action = subAction }, .cap = core.PUBLIC },
    .{ .menu_item = .{ .label = "GcCap7", .action = subAction }, .cap = 7 },
};
// Path A — authority PRESERVED: GP(7) → Mid(7, honored) → grandchildren attenuated vs 7.
const mid_items_keep = [_]Item{
    .{ .menu_item = .{ .label = "MidCap7" }, .cap = 7, .sub_items = &gc_items },
};
const gp_items_keep = [_]Item{
    .{ .menu_item = .{ .label = "&GPK" }, .cap = 7, .sub_items = &mid_items_keep },
};
// Path B — authority NARROWED at the intermediate: GP(7) → Mid(PUBLIC, honored→PUBLIC) → grandchildren
// attenuated vs PUBLIC, so a cap=7 grandchild is now over-broad (the narrowing composed downward).
const mid_items_narrow = [_]Item{
    .{ .menu_item = .{ .label = "MidPublic" }, .cap = core.PUBLIC, .sub_items = &gc_items },
};
const gp_items_narrow = [_]Item{
    .{ .menu_item = .{ .label = "&GPN" }, .cap = 7, .sub_items = &mid_items_narrow },
};

test "ContextMenu attenuation: deep nesting preserves authority when each level matches the parent cap" {
    const bounds = Size{ .w = 80, .h = 30 };
    var gp = ContextMenu.init(&gp_items_keep);
    var layer = OverlayLayer{};
    const gp_rect = ContextMenu.rectFor(&gp_items_keep, 1, 1, bounds);
    _ = try layer.push(&gp.control, gp_rect);

    // Level 2: Mid declared cap=7 ⊆ GP(7) → honored as 7.
    var mid: ContextMenu = undefined;
    var mid_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(gp.openSubmenu(&mid, &mid_buf, &layer, gp_rect, bounds, .{ .held = &.{7} }));
    try testing.expectEqual(@as(Cap, 7), mid.items[0].cap);
    try testing.expect(mid.items[0].isBranch());

    // Level 3: opening Mid (effective cap 7) attenuates grandchildren vs 7.
    const mid_rect = ContextMenu.subRectFor(mid.items, gp_rect, 0, bounds);
    var leaf: ContextMenu = undefined;
    var leaf_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(mid.openSubmenu(&leaf, &leaf_buf, &layer, mid_rect, bounds, .{ .held = &.{7} }));
    try testing.expectEqual(@as(usize, 2), leaf.items.len);
    try testing.expectEqual(@as(Cap, core.PUBLIC), leaf.items[0].cap); // GcPublic honored
    try testing.expectEqual(@as(Cap, 7), leaf.items[1].cap); // GcCap7 honored (7 ⊆ 7)
}

test "ContextMenu attenuation: narrowing an intermediate restricts the whole subtree below it" {
    const bounds = Size{ .w = 80, .h = 30 };
    var gp = ContextMenu.init(&gp_items_narrow);
    var layer = OverlayLayer{};
    const gp_rect = ContextMenu.rectFor(&gp_items_narrow, 1, 1, bounds);
    _ = try layer.push(&gp.control, gp_rect);

    // Level 2: Mid declared PUBLIC ⊆ GP(7) → honored as PUBLIC (the intermediate narrowed itself).
    var mid: ContextMenu = undefined;
    var mid_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(gp.openSubmenu(&mid, &mid_buf, &layer, gp_rect, bounds, .{ .held = &.{7} }));
    try testing.expectEqual(@as(Cap, core.PUBLIC), mid.items[0].cap);

    // Level 3: Mid's effective cap is PUBLIC, so it can open with NO cap and can delegate ONLY PUBLIC.
    const mid_rect = ContextMenu.subRectFor(mid.items, gp_rect, 0, bounds);
    var leaf: ContextMenu = undefined;
    var leaf_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(mid.openSubmenu(&leaf, &leaf_buf, &layer, mid_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 2), leaf.items.len);
    try testing.expectEqual(@as(Cap, core.PUBLIC), leaf.items[0].cap); // GcPublic ⊆ PUBLIC → honored
    try testing.expectEqual(UNREACHABLE, leaf.items[1].cap); // GcCap7 ⊄ PUBLIC → rejected (narrowing composed)
}
