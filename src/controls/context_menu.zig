//! `ContextMenu` — a right-click / invoke popup built on the neutral `menu.MenuItem` model, rendered as a
//! bordered vertical list at an anchor in the overlay layer. It's the floating cousin of a menu bar's
//! drop-down: arrow keys move the highlight, Enter activates, Escape closes, and activating a leaf fires
//! its CAP-CHECKED action and closes the menu. A separator is a non-selectable divider the cursor skips.
//!
//! **How it was opened** (01M9VAYHQ): a menu opened from the keyboard (a `ContextRequest` whose `source` is `.keyboard`:
//! Shift+F10, the Menu key; pass it with `openFor`, or set `opened_by`) starts with its first selectable row highlighted, so
//! Enter runs it. One opened by the pointer (plain `open`, `.pointer`) starts with nothing highlighted (`highlight` is null,
//! Windows' default): Down goes to the first row, Up to the last, hover sets it, and Enter / Space with nothing highlighted
//! closes the menu without firing. A cascade child always opens on its first row. The Win32 native menu follows the same rule
//! (`win32_overlay.preselectsFirstItem`).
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
//! CALLER-OWNED storage (a `Cascade(depth)` the host keeps stable, wired as `submenu`); `openSubmenu(child, ...)`
//! inits it and pushes it. Enter, Space or Right-arrow on a highlighted branch opens it; Left or Escape in the
//! child closes that level (`close`) and the parent is the keyboard's owner again. A leaf in the child fires its
//! action exactly as a top-level leaf does (same cap-check enforcement), and `closeCascade` closes the whole chain
//! so no overlay entry is orphaned.
//!
//! **Per-child cap attenuation (the membrane down the tree)**: a branch's children may carry their OWN
//! caps via `Item.sub_items` (a `[]const Item`, the cap-carrying submenu — distinct from the neutral,
//! cap-agnostic `MenuItem.children`, which stays PUBLIC). When a submenu opens, each child's declared
//! cap is **attenuated against the parent branch's cap** (`attenuateChildCap`): a branch can only
//! delegate authority it holds, so a child may require AT MOST the parent's cap (`capSubset`: PUBLIC ⊆
//! all, a cap ⊆ itself, distinct non-public caps incomparable). A child whose cap exceeds the parent's
//! (over-broad / forged) is attenuated to a null cap — it stays visible but can never be invoked and
//! projects no verb (fail-closed, projection==enforcement). Attenuation re-applies at EACH open, so the membrane
//! composes down arbitrarily deep nesting. A branch with empty `sub_items` falls back to the legacy
//! cap-agnostic `MenuItem.children` path (children are PUBLIC; a row's `MenuItem.id` carries over, so
//! it is addressable and actable on the wire like any other row).
//!
//! **Semantic face**: `role = .list`; each non-separator row projects as a `.menuitem` child with:
//! - `name` = the display label (mnemonic `&` stripped)
//! - `id` = `Item.id`, the author-assigned automation id (01M296ERP), copied verbatim onto the row's stub
//!   every walk — never derived from the row's index or label, so it is stable across a rebuild that
//!   inserts a sibling (`Item.id`'s doc comment has the full argument). An actable row (leaf or branch)
//!   left with the default empty id has its verb withheld on the wire (`FLAG_BAD_ID`) by the SAME id
//!   authoring gate every other actable `Control` answers to (`wire_sink.zig`'s `SemanticWire.open`) —
//!   this control supplies the id, it does not special-case the gate.
//! - a branch row is NOT `disabled`: it has no leaf action of its own, but it is always activatable through
//!   the submenu-open verb (`scroll`)
//! - `actions` = `{invoke}` for leaf items (have an action), `{scroll}` for branch items (have children
//!   — `scroll` is the closest existing Verb to "expand submenu") — both gated by the item's cap.
//! - the highlighted row carries `selected` and the tree-local `focused` (`deriveSemFace`); an OPEN menu
//!   is projected as a floating layer after the base tree (Enix's semantic-ui.md "What floats above the tree").
//! The name arena + stub Controls are fixed at `MAX_SEM_ITEMS` (64) and re-derived at the menu's CURRENT
//! address on every `children()` call, never baked in at construction — so a menu is an ordinary movable
//! value (`init` by value, a copy into an arena slot, a struct field) with no fix-up step for a caller to
//! forget (01M28T85G BUG 6; TabControl's children() already derives the same way). Items beyond
//! `MAX_SEM_ITEMS`, or labels past the name arena, are dropped from the semantic face (the visual render
//! is unaffected); `semFaceFits` is the check a boundary that never clamps silently runs first (the C ABI).
//! Separators are excluded from the semantic tree (they are presentation-only, not interactive).
//! **Keyboard authority**: a menu owns the keyboard while it is the topmost overlay entry — its generic
//! `on_keystroke` is what every run loop and `prism_tree_key` route to (one rule in every projection,
//! rendering-projections.md §3a). Up/Down move, Enter/Space fire a leaf under `invoke_caps` (then the
//! whole cascade closes) or open a branch, Right opens a branch, Left closes a cascade child, Escape
//! closes this level. Closing is a `layer.remove` — open-state is overlay membership, never a flag here.
//! **Pointer** (cell projection, 01M93RT8J): `on_pointer_event` is the mouse twin of `on_keystroke` — hover (and a
//! drag across the menu) moves the highlight, a press on a branch opens it, a primary release over a leaf
//! fires it under `invoke_caps` and closes the whole cascade. Rows are in the menu's own unit
//! (`unit()`): the pointer arrives menu-local in cells for the cell projection and in pixels for a pixel host, and
//! `rowAt` maps it with that unit's `boxInset` and `line_height`. The native `TrackPopupMenuEx` menu owns its own pointer.
//! A right-click on the open menu is swallowed unless `right_button_activates` (default false) is set, which makes the
//! secondary button act as the primary and passes `TPM_RIGHTBUTTON` on win32; a context request (the browser's
//! `contextmenu`) landing on the open menu is always consumed (01M9SY30V).
//! **Dismiss contract** (host-owned): identical to `Popup` — Escape pops, an outside-click closes. The
//! outside-click half is opt-in on the layer: `layer.setDismissOnOutside(&menu.control, true)` makes the
//! `PointerRouter` close the menu (and its cascade, which inherits the flag) on a press that misses every entry.
//! **Glyph tiers + theme** throughout.
//! **Native mapping**: `widget` returns `.context_menu` (a discoverability tag only — see
//! `core.WidgetKind.context_menu`'s doc comment). The win32 backend's overlay reconcile reads `items`/
//! `sub_items` DIRECTLY off this struct (not through the generic descriptor) and drives a real
//! `TrackPopupMenuEx` cascade — the WHOLE `sub_items` tree as ONE OS object, so a cascade child opened
//! above a natively-projected root is subsumed into it rather than given a second surface — cap-gating
//! each entry (`MF_GRAYED`) against this menu's own `invoke_caps`, the same set its keyboard path
//! presents. A chosen row is fired by pointing `highlight` at it and running `activate`, so the native
//! and keyboard paths are one model step; the OS-owned highlight and cascade are folded back into
//! `highlight` / `openSubmenu` so the semantic face never shows a stale cursor
//! (rendering-projections.md §3a items 2/4/7). TrackPopupMenu owns its own popup HWND, dismiss and
//! focus — no shell-window plumbing needed (contrast `Popup`/`CompletionPopup`, which share one).

const std = @import("std");
const core = @import("../core/core.zig");
const sem_items = @import("sem_items.zig");
const scroll_cursor = @import("scroll_cursor.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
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
/// (over-broad / forged) ⇒ null (no cap at all: never invocable, fail-closed). A null `child` or `parent`
/// (itself never invocable) stays null. Re-applied at every open, so the membrane composes down the whole
/// menu tree.
pub fn attenuateChildCap(parent: ?Cap, child: ?Cap) ?Cap {
    const p = parent orelse return null;
    const c = child orelse return null;
    return if (capSubset(c, p)) c else null;
}

/// One ContextMenu entry: a neutral `MenuItem` (label/action/separator) plus the `cap` a viewer must hold
/// to fire it (PUBLIC ⇒ always; null ⇒ never: an attenuated row no viewer can invoke). The cap is the ContextMenu's binding of the neutral model to enforcement.
///
/// `sub_items` is the **cap-carrying submenu**: when non-empty, this Item is a branch whose children are
/// these `Item`s (each with its own cap), and opening it attenuates every child cap against THIS item's
/// `cap` (see `attenuateChildCap`). It takes precedence over the neutral `menu_item.children` (which is
/// cap-agnostic and opens children at PUBLIC — the legacy path, unchanged). Caller-owned, must outlive
/// the menu (the whole nested tree of `sub_items` is referenced by pointer while submenus are open).
pub const Item = struct {
    menu_item: menu.MenuItem,
    cap: ?Cap = core.PUBLIC,
    sub_items: []const Item = &.{},

    /// The row's author-assigned automation id (01M296ERP; `Control.id`'s own contract, Enix's semantic-ui.md
    /// §Relocation) — REQUIRED for a leaf or branch row's verb (`invoke`/`scroll`) to be disclosed on the
    /// wire; empty is the same "unaddressable, so unactable" refusal (`FLAG_BAD_ID`) every other
    /// action-bearing `Control` already gets. Not a NEW convention: every other actable control in prism
    /// already carries an author-set `Control.id` (`.control.id = "run"` etc.) assigned ONCE, directly on
    /// the control, at construction. `ContextMenu` cannot follow that shape verbatim because its rows
    /// are not distinct author-held `Control`s — they're re-derived stub `Control`s
    /// (`deriveSemFace`) at whatever address the menu currently lives, on EVERY walk (01M28T85G BUG 6).
    /// So the author-assigned value has to live on the data the author DOES hold directly — this `Item`
    /// — and travel through the re-derivation unchanged, copied verbatim onto that walk's stub. This is
    /// what makes it stable under a rebuild that inserts a new sibling: the id sits on the ITEM VALUE
    /// itself, never computed from the row's position or count in the (possibly just-changed) `items`
    /// slice, so an insert anywhere else in the array cannot perturb an existing item's own id (contrast
    /// a row-index-derived id, which shifts under exactly that edit, or a content/label-derived one,
    /// which breaks under localization or a duplicate label — session-rag finding
    /// 20260728182455 on the same class of bug: an identifier recomputed against the current population
    /// is unstable across a mutation of that population; the fix is always to mint once and carry it
    /// with the data, never rederive it from the data's current shape).
    id: []const u8 = "",

    /// pub (01M28J4MT): a caller building the tree once and driving the cascade externally (the C ABI's
    /// `prism_contextmenu_open_submenu`, which cannot reach into this module's private helpers) needs the
    /// same "is this row a live, non-separator row" predicate `move`/`activate` use internally.
    pub fn selectable(self: Item) bool {
        return !self.menu_item.isSeparator();
    }

    /// Does `caps` let a viewer invoke this row? A null cap (attenuated away) is held by no one.
    pub fn permits(self: Item, caps: CapSet) bool {
        const c = self.cap orelse return false;
        return caps.has(c);
    }

    /// A branch iff it has a cap-carrying submenu (`sub_items`) OR a neutral submenu (`menu_item.children`).
    pub fn isBranch(self: Item) bool {
        return self.sub_items.len > 0 or self.menu_item.isBranch();
    }
};

/// Maximum non-separator items exposed in the semantic face (the visual render is unbounded).
pub const MAX_SEM_ITEMS = sem_items.MAX_SEM_ITEMS;

/// Maximum children in a submenu (branch MenuItem.children). Items beyond this are silently dropped.
pub const MAX_SUB_ITEMS: usize = 64;

/// Bytes of scratch `displayLabel` strips a label's mnemonic markers into.
const DISPLAY_BUF = 256;

/// A row's display text: the label with its `&` mnemonic markers stripped (`menu.parseMnemonic`), written
/// into `buf`. A label whose stripped text overflows `buf` is cut to its first `DISPLAY_BUF` bytes (at a
/// UTF-8 boundary) and stripped from there, so an over-long label still never shows a raw `&` marker.
fn displayLabel(buf: *[DISPLAY_BUF]u8, label: []const u8) []const u8 {
    if (menu.parseMnemonic(buf, label)) |m| return m.text else |_| {}
    // Stripping only ever shortens, so the cut label (<= DISPLAY_BUF bytes) always fits.
    return (menu.parseMnemonic(buf, unicode.cutScalar(label, DISPLAY_BUF)) catch unreachable).text;
}

pub const ContextMenu = struct {
    control: Control,
    /// The menu entries, top→bottom. Caller-owned, must outlive the menu.
    items: []const Item,
    /// Whether the secondary (right) button works the menu like the primary. Default false: a right-click on the open
    /// menu is swallowed (nothing runs, the menu stays open), like Windows 11's own menus. True is the classic
    /// context-menu convention: a right-button release over a leaf fires it, a right-press over a branch opens it, and
    /// win32 passes `TPM_RIGHTBUTTON`. A cascade child inherits its parent's value. `init` sets it false;
    /// `resetForOpen` leaves it.
    right_button_activates: bool = false,
    /// The currently-highlighted row index (the keyboard cursor); null = nothing highlighted, the state a menu
    /// opened by the pointer starts in (Windows' default). A menu opened from the keyboard (`opened_by`) starts on
    /// the first selectable row, so Enter runs it. Down from null goes to the first selectable row, Up to the last;
    /// Enter / Space with null closes the menu without firing; hover sets it.
    highlight: ?usize = null,
    /// How the root menu is being opened, read by `open` / `openIn` to decide the starting `highlight`. `openFor`
    /// sets it from a `ContextRequest`; plain `open` leaves it as is (`.pointer` from `init`, so nothing is
    /// highlighted). A cascade child ignores it (see `openSubmenu`).
    opened_by: core.ContextRequest.Source = .pointer,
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
    sem_names: core.FixedBuf(SEM_NAMES_CAP) = .{},

    // ── Keyboard authority (the generic `on_keystroke`; see the file doc) ────────────────────────────────
    /// The overlay this menu is open in — recorded by `open`/`openSubmenu` (or set by a host that pushes
    /// it itself). The keyboard closes a level by removing it from here; null ⇒ the keys still move and
    /// fire, but nothing can close (there is no layer to leave).
    layer: ?*OverlayLayer = null,
    /// The menu this one cascades from; null ⇒ a root. Set by `openSubmenu`.
    parent_menu: ?*ContextMenu = null,
    /// The cascade child this menu last opened (`openSubmenu`); null ⇒ none. `closeCascade` walks it down so a
    /// leaf fired from a level closes every descendant too. May go stale when the child closes on its own;
    /// every use re-checks `child.parent_menu == this`.
    open_child: ?*ContextMenu = null,
    /// Caps the keyboard presents on Enter/Space and on a keyboard submenu open (mirrors
    /// `Button.invoke_caps`; PUBLIC by default). A cascade child inherits its parent's at every open.
    invoke_caps: CapSet = .{},
    /// Screen bounds a keyboard-opened submenu is clamped to (recorded by `open`/`openSubmenu`).
    bounds: Size = .{ .w = 0xFFFF, .h = 0xFFFF },
    /// The unit this menu was sized in at `open`/`openIn` (the anchor's or the given context); public, read via
    /// `unit()` and set by `open`, `openIn` and the cascade (`child.open_ctx = self.unit()`). A cascade child opens
    /// before anything has measured this menu, when `control.last_ctx` is still unset, so it sizes in this, not in
    /// cells. A host that places a child itself (the C ABI) may set it before pushing the child.
    open_ctx: core.LayoutContext = core.layout.cell,
    /// How Right/Enter on a branch gets the child's storage — the host's call, since the host owns it
    /// (`Cascade` for a Zig host; the C ABI supplies its per-row Node). null ⇒ a branch can't be entered
    /// from the keyboard (the key is still consumed). A cascade child inherits its parent's.
    submenu: ?Submenu = null,

    /// The host's submenu-storage hook for the keyboard path: open `menu`'s highlighted branch (the same
    /// contract as `openSubmenu`, storage supplied by the host). Returns true iff a child opened.
    pub const Submenu = struct {
        ctx: ?*anyopaque = null,
        open: *const fn (ctx: ?*anyopaque, menu: *ContextMenu) bool,
        /// Called by `closeCascade` once the levels are closed, with the menu whose leaf fired: the host drops
        /// its bookkeeping for every child below it. null ⇒ nothing to reset.
        closed: ?*const fn (ctx: ?*anyopaque, menu: *ContextMenu) void = null,
    };

    /// Name-arena capacity (bytes of mnemonic-stripped label text across one menu level's items).
    pub const SEM_NAMES_CAP = sem_items.SEM_NAMES_CAP;

    pub const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // paintFn draws every row itself; the row stubs are semantic leaves, never painted (01M9STC93).
        .paints_subtree = true,
        .native = .{ .widget = widgetFn },
    };

    /// Recover the `*ContextMenu` from its embedded control ONLY if `c` is genuinely one (its vtable matches). A host control
    /// that reports the same `WidgetKind` through its own descriptor returns null, so a native-widget consumer never
    /// `@fieldParentPtr`s into a struct that is not a ContextMenu.
    pub fn fromControl(c: *Control) ?*ContextMenu {
        return core.downcast(ContextMenu, c);
    }

    /// A menu over `items`, highlight on the first selectable row (a menu shown in the tree, or driven directly,
    /// has a keyboard cursor from the start; `open` / `openIn` / `resetForOpen` then set the starting highlight by
    /// how the menu is opened: the first row for the keyboard, none for the pointer). An ordinary value: the semantic face is
    /// derived at whatever address the menu lives at when it is walked (`childrenFn`), so returning it by
    /// value, copying it into a field or an arena slot, all need nothing further.
    pub fn init(items: []const Item) ContextMenu {
        var m: ContextMenu = .{
            .control = .{ .vtable = &vtable, .role = .list, .on_keystroke = onKeystrokeFn, .on_pointer_event = onPointerFn, .on_context_request = onContextRequestFn },
            .items = items,
        };
        m.highlight = m.firstSelectable();
        return m;
    }

    /// `init`, written straight into `self` — for storage that already exists (an overlay child slot)
    /// where a by-value assignment would only be a copy. Resets EVERY field, the keyboard context
    /// included; `openSubmenu` re-records what a cascade child inherits right after.
    pub fn initInPlace(self: *ContextMenu, items: []const Item) void {
        self.* = init(items);
    }

    /// Ready an already-built menu for another open: nothing highlighted (`open` sets the keyboard's first row),
    /// `opened_by` back to the pointer, the `activated` latch cleared. Touches nothing else — a host that owns fields on the control (the C
    /// ABI's `ctx`, name, id, action slots) keeps them across every reopen (01M28T85G BUG 3: a reopen
    /// used to re-init in place and null them).
    pub fn resetForOpen(self: *ContextMenu) void {
        self.highlight = null;
        self.opened_by = .pointer;
        self.activated = false;
        self.open_child = null; // a stale child from the last open is not this open's
        self.control.invalidate(.visual);
    }

    /// Would `items`' semantic face fit without a drop — at most `MAX_SEM_ITEMS` non-separator rows and
    /// their mnemonic-stripped labels within `SEM_NAMES_CAP`? The Zig face drops the surplus (the visual
    /// render is unaffected); a boundary that never clamps silently (the C ABI, c-abi.md §9b) rejects a
    /// level that fails this instead (01M28T85G RISK 16).
    pub fn semFaceFits(items: []const Item) bool {
        var rows: usize = 0;
        var bytes: usize = 0;
        for (items) |it| {
            if (it.menu_item.isSeparator()) continue;
            rows += 1;
            var buf: [DISPLAY_BUF]u8 = undefined;
            bytes += displayLabel(&buf, it.menu_item.label).len;
        }
        return sem_items.semFits(rows, bytes);
    }

    /// Derive `sem_nodes` / `sem_kids` / `sem_actions` / `sem_names` from `items` AT `self`'s current
    /// address — every one of them is self-referential (`sem_kids[i] = &self.sem_nodes[i]`, each stub's
    /// `name`/`actions` slice into this struct), so it runs on every `childrenFn` call rather than once at
    /// construction: a baked-in address goes stale the moment the value moves (`init` returning by value
    /// did exactly that — 01M28T85G BUG 6; 01M28K3BR/01M1SZMYSK were earlier instances of the same class
    /// fixed one caller at a time). Separators are skipped; each stub gets:
    ///   role = .menuitem, name = the display text (mnemonic `&` stripped)
    ///   id = item.id, copied VERBATIM (01M296ERP) — the author-assigned automation id travels with the
    ///     `Item` value itself, never recomputed from this walk's row index, so it survives a rebuild that
    ///     inserts a sibling anywhere else in `items` (`Item.id`'s own doc). Empty ⇒ the wire sink's id
    ///     authoring gate withholds this row's verb (`FLAG_BAD_ID`) exactly as for any other actable
    ///     `Control` with no id — this file does not re-implement that gate, it only supplies the id.
    ///   actions[0] = { .verb = .invoke, .cap = item.cap } for leaf items (have an action)
    ///              = { .verb = .scroll, .cap = item.cap } for branch items (have children, open submenu)
    ///              No action entry for items with neither (action=null, children=0).
    ///   the HIGHLIGHTED row: `selected` (the menu's current row — true wherever the keyboard is, e.g. a
    ///     cascade parent whose child is open) and the tree-local `focused` (the menu's own keyboard cursor,
    ///     the `TableView` cell precedent; the walk emits it only while this menu owns the keys and the
    ///     window has them — focus-model.md "The forest"). Re-derived here, from `highlight`, on every walk,
    ///     so there is no second copy of the highlight to drift from it.
    /// Stubs are born CLEAN (no dirty flags): they draw nothing themselves (the menu's own render draws
    /// every row), and a stub re-derived dirty on every walk would read as a permanently dirty tree to the
    /// frame scheduler.
    fn deriveSemFace(self: *ContextMenu) void {
        self.sem_n = 0;
        self.sem_names.len = 0;
        for (self.items, 0..) |it, item_index| {
            if (it.menu_item.isSeparator()) continue;
            if (self.sem_n >= MAX_SEM_ITEMS) break;
            const n = self.sem_n;

            // Strip the mnemonic & from the label, store display text in the name arena.
            var buf: [DISPLAY_BUF]u8 = undefined;
            const text = displayLabel(&buf, it.menu_item.label);
            const start = self.sem_names.len;
            self.sem_names.put(text);
            const name_slice = self.sem_names.slice()[start..self.sem_names.len];

            // Choose the verb + action count based on the item shape.
            // A null cap (attenuated away) emits no verb at all: the row is shown, never offered.
            const is_leaf = (it.menu_item.action != null);
            const is_branch = it.isBranch();
            const n_actions: usize = if ((is_leaf or is_branch) and it.cap != null) 1 else 0;
            self.sem_actions[n] = if (is_branch)
                .{.{ .verb = .scroll, .cap = it.cap orelse core.PUBLIC, .handler = stubOpenBranch }}
            else
                .{.{ .verb = .invoke, .cap = it.cap orelse core.PUBLIC, .handler = stubFireLeaf }};

            // The row's rect, where `renderFn` / `paintFn` draw it: inside the `boxInset` border, one
            // `line_height` per item (separators take a row too), in this menu's own unit. Without it a
            // stub's rect is empty and a rect-reading host (the web mirror) puts the element at the menu's corner.
            const geo = self.rowGeo();
            const mr = self.control.rect;
            const band = geo.rowRect(mr, item_index);
            const row_rect: Rect = if (mr.w > 2 *| geo.inset) band orelse .{} else .{};

            const highlighted = if (self.highlight) |h| item_index == h else false;
            self.sem_nodes[n] = Control{
                .rect = row_rect,
                .parent = &self.control,
                .vtable = &core.semantic_stub_vtable,
                .role = .menuitem,
                .name = name_slice,
                .id = it.id,
                .ctx = self,
                .sem_state = .{ .selected = highlighted },
                .focused = highlighted,
                .actions = if (n_actions > 0) self.sem_actions[n][0..1] else &.{},
                .needs_measure = false,
                .needs_arrange = false,
                .needs_render = false,
            };
            self.sem_kids[n] = &self.sem_nodes[n];
            self.sem_n += 1;
        }
    }

    /// The `.scroll` handler of a branch row's semantic stub: highlight that row and open its submenu through
    /// the host's `submenu` hook — the keyboard's Right path (`openFromKeyboard`), so an agent's verb and a
    /// keypress open the same child. The stub's `ctx` is its `*ContextMenu`; its row is its offset in
    /// `sem_nodes`. A menu with no hook (or not in a layer) opens nothing, as the keyboard does.
    fn stubOpenBranch(node: *Control, ctx: ?*anyopaque) void {
        const self: *ContextMenu = @ptrCast(@alignCast(ctx orelse return));
        const n = (@intFromPtr(node) - @intFromPtr(&self.sem_nodes)) / @sizeOf(Control);
        var seen: usize = 0;
        for (self.items, 0..) |it, i| {
            if (it.menu_item.isSeparator()) continue;
            if (seen == n) {
                self.highlight = i;
                self.control.invalidate(.visual);
                _ = self.openFromKeyboard();
                return;
            }
            seen += 1;
        }
    }

    /// The `.invoke` handler of a leaf row's semantic stub: highlight that row, fire its action and close the cascade,
    /// as Enter does (`fireOrOpen`). `invokeAction` has already checked the verb's cap against the agent's, so the
    /// action fires without `invoke_caps` (the keyboard's caps) being consulted again.
    fn stubFireLeaf(node: *Control, ctx: ?*anyopaque) void {
        const self: *ContextMenu = @ptrCast(@alignCast(ctx orelse return));
        const n = (@intFromPtr(node) - @intFromPtr(&self.sem_nodes)) / @sizeOf(Control);
        var seen: usize = 0;
        for (self.items, 0..) |it, i| {
            if (it.menu_item.isSeparator()) continue;
            if (seen == n) {
                self.highlight = i;
                self.control.invalidate(.visual);
                if (it.menu_item.action) |action| {
                    action(it.menu_item.ctx);
                    self.activated = true;
                    self.closeCascade();
                }
                return;
            }
            seen += 1;
        }
    }

    /// Open this menu as a ROOT: push it into `layer` at `rectFor(items, ax, ay, layer.bounds)`, floating from
    /// `anchor` (the control it is a menu FOR — a right-clicked row; null = the tree's root; see
    /// `OverlayLayer.Entry.anchor`: the menu is projected only where its anchor is, and `(ax, ay)` is in the
    /// anchor's layout space), and record the layer + bounds its keyboard path closes and cascades against.
    /// The surface it sizes and clamps against is `layer.bounds` — whatever projection composites the layer
    /// publishes it, so no caller passes (or invents) a size. The menu is sized in the unit `anchor` was last
    /// measured under (a pixel projection's pixels), cells for no anchor or an unmeasured one; `openIn` names
    /// the unit explicitly. `error.NoBounds` before any projection has (the C ABI's `PRISM_ERR_STATE`);
    /// `error.AlreadyOpen` if this menu is already in the layer (`close` or `resetForOpen` first to reopen
    /// elsewhere); `error.Full` past `MAX_OVERLAYS`.
    pub fn open(self: *ContextMenu, layer: *OverlayLayer, anchor: ?*const Control, ax: u16, ay: u16) OverlayLayer.OpenError!void {
        return self.openIn(layer, anchor, ax, ay, unitOf(anchor));
    }

    /// `open` for the menu a `ContextRequest` asked for: at the request's point, floating from `anchor`, and opened
    /// the way the request came, so a keyboard request (Shift+F10, the Menu key) highlights the first selectable
    /// row and a pointer request highlights nothing. Public API (01M9VAYHQ).
    pub fn openFor(self: *ContextMenu, layer: *OverlayLayer, anchor: ?*const Control, req: core.ContextRequest) OverlayLayer.OpenError!void {
        self.opened_by = req.source;
        errdefer self.opened_by = .pointer;
        return self.open(layer, anchor, req.x, req.y);
    }

    /// `open` with the sizing unit given. Public API (parameter order matches `Popup.openIn`): the menu's text,
    /// rows and border are `ctx` quantities (cells for `core.layout.cell`, pixels for a pixel context), `(ax, ay)`
    /// is in the same unit, and the menu's pointer handler reads `ctx` too (recorded in `open_ctx`, read back by
    /// `unit()`). Same errors as `open`. Callers: `open` (with the anchor's unit) and the C ABI's
    /// `prism_contextmenu_open`, whose anchor is null (the projected root, whatever it is) yet whose surface is not
    /// cells, so it passes its pixel session's `LayoutContext`.
    pub fn openIn(self: *ContextMenu, layer: *OverlayLayer, anchor: ?*const Control, ax: u16, ay: u16, ctx: core.LayoutContext) OverlayLayer.OpenError!void {
        const bounds = layer.bounds orelse return error.NoBounds;
        _ = try layer.push(&self.control, rectForIn(self.items, ctx, ax, ay, bounds), anchor);
        self.layer = layer;
        self.bounds = bounds;
        self.open_ctx = ctx;
        self.highlight = if (self.opened_by == .keyboard) self.firstSelectable() else null;
        self.control.invalidate(.visual);
    }

    /// Close this menu level (remove it from its layer), and forget how it was opened: `opened_by` returns to the
    /// pointer so a later plain `open` never inherits a stale keyboard open. A no-op on the layer when it isn't open.
    pub fn close(self: *ContextMenu) void {
        self.opened_by = .pointer;
        if (self.layer) |l| _ = l.remove(&self.control);
    }

    /// Close every level that cascades from this one (not this level itself), following `open_child` only while
    /// each link still names the level it came from (`cur.parent_menu == prev`).
    fn closeBelow(self: *ContextMenu) void {
        var d = self.open_child;
        self.open_child = null;
        var prev: *ContextMenu = self;
        while (d) |cur| {
            if (cur.parent_menu != prev) break;
            const next = cur.open_child;
            cur.open_child = null;
            cur.close();
            prev = cur;
            d = next;
        }
    }

    /// Close this level and every level it cascades from — what a fired leaf does to the whole menu. The
    /// walk down follows `open_child` only while each link still names the level it came from
    /// (`cur.parent_menu == prev`): two roots sharing one `Cascade` reuse its child slots, so a root's
    /// recorded child may by now belong to the OTHER root — and that submenu is not ours to close.
    pub fn closeCascade(self: *ContextMenu) void {
        self.closeBelow();
        var m: ?*ContextMenu = self;
        while (m) |cur| : (m = cur.parent_menu) cur.close();
        if (self.submenu) |sm| if (sm.closed) |f| f(sm.ctx, self);
    }

    /// The overlay rect this menu wants anchored at `(ax, ay)` (typically the right-click point, absolute),
    /// clamped within `bounds`. Width = widest display label + 2 border cols (+ 1 for the branch `▶`
    /// indicator if any branch items are present); height = one row per item + 2 border rows. Shifts back
    /// onto the screen if it would overflow.
    pub fn rectFor(items: []const Item, ax: u16, ay: u16, bounds: Size) Rect {
        return rectForIn(items, core.layout.cell, ax, ay, bounds);
    }

    /// The layout unit a menu opened from `anchor` is sized in: the context `anchor` was last measured under (a pixel
    /// projection's pixels, where the menu's text, rows and border are pixel quantities), cells for no anchor or an
    /// unmeasured one. The cell look's context is the cell one, so it sizes as `rectFor` always has.
    fn unitOf(anchor: ?*const Control) core.LayoutContext {
        const a = anchor orelse return core.layout.cell;
        return a.last_ctx orelse core.layout.cell;
    }

    /// `rectFor` in `ctx`'s unit: the widest label's `textWidth`, one `line_height` per item and `boxInset` a side.
    fn rectForIn(items: []const Item, ctx: core.LayoutContext, ax: u16, ay: u16, bounds: Size) Rect {
        var max_w: u16 = 0;
        var has_branch = false;
        for (items) |it| {
            if (it.menu_item.isSeparator()) continue;
            if (it.isBranch()) has_branch = true;
            var buf: [DISPLAY_BUF]u8 = undefined;
            const w = ctx.textWidth(displayLabel(&buf, it.menu_item.label));
            if (w > max_w) max_w = w;
        }
        // The branch indicator's column on the right interior edge, if any branch is present: one glyph in the
        // cell look, a triangle and its margin in pixels.
        const label_w = if (has_branch) max_w +| (if (ctx.pixel != null) ctx.line_height / 2 +| 4 else 1) else max_w;
        const inset = 2 *| ctx.boxInset();
        const rows: u16 = @intCast(@min(0xFFFD, items.len));
        return render.placeBox(.{ .w = label_w +| inset, .h = rows *| ctx.line_height +| inset }, ax, ay, bounds);
    }

    /// Compute the submenu rect for a child ContextMenu anchored to the right of this menu's rect at the
    /// highlighted branch row. The child opens to the right (x = parent.x + parent.w); if it would
    /// overflow the right edge it falls back to the left of the parent. The y is the branch row's y.
    /// `parent_rect` is the absolute rect this ContextMenu is rendered at (from the overlay entry).
    pub fn subRectFor(child_items: []const Item, parent_rect: Rect, row_idx: usize, bounds: Size) Rect {
        return subRectForIn(child_items, core.layout.cell, scroll_cursor.RowStack.box(core.layout.cell), parent_rect, row_idx, bounds);
    }

    /// The unit this menu is sized in: what it was last measured under, else what it was opened in (`open_ctx`).
    /// Public: `rowAt`, painting and the cascade read it, and a host that places or hit-tests the menu itself (the
    /// C ABI, via `prism_contextmenu_*`) must use it so its rows agree with the menu's (cells or pixels).
    pub fn unit(self: *const ContextMenu) core.LayoutContext {
        return self.control.last_ctx orelse self.open_ctx;
    }

    /// The row geometry of this menu: the one stack its paint, `rowAt` and semantic stub rects all derive their bands
    /// from. It is taken from `unit()`, the layout context captured at measure (else at open), never from the
    /// painter's font, whose line height an atlas layout context need not share. Rows are items, separators
    /// included (a separator is a row whose ink is a rule).
    fn rowGeo(self: *const ContextMenu) scroll_cursor.RowStack {
        return scroll_cursor.RowStack.box(self.unit());
    }

    /// `subRectFor` for a child of this menu's highlighted branch, in this menu's own unit (pixels when it was
    /// opened under a pixel anchor) — the form a host that places the child itself (the C ABI) takes. Public: the
    /// child's rect is in the same unit as `parent_rect` and `bounds`, and the child is sized at this menu's
    /// current `highlight` row.
    pub fn subRectOf(self: *const ContextMenu, child_items: []const Item, parent_rect: Rect, bounds: Size) Rect {
        return subRectForIn(child_items, self.unit(), self.rowGeo(), parent_rect, self.highlight orelse 0, bounds);
    }

    /// `subRectFor` in `ctx`'s unit (a menu opened under a pixel anchor cascades in pixels).
    fn subRectForIn(child_items: []const Item, ctx: core.LayoutContext, parent_geo: scroll_cursor.RowStack, parent_rect: Rect, row_idx: usize, bounds: Size) Rect {
        // `rectFor` clamps the child back onto the screen, so its x says nothing about overflow: test the
        // UNCLAMPED right edge (parent's right edge + the child's width) instead.
        const child_w = rectForIn(child_items, ctx, 0, 0, bounds).w;
        const unclamped_right = @as(u32, parent_rect.x) + parent_rect.w + child_w;
        // The branch row's absolute y: border + row_idx rows + parent top.
        const row_y: u16 = @intCast(@min(parent_geo.bandTop(parent_rect, row_idx), std.math.maxInt(u16)));
        // Prefer opening to the right of the parent.
        const ax_right: u16 = parent_rect.x +| parent_rect.w;
        // If right-side overflow AND there's enough room on the left, flip.
        if (unclamped_right > bounds.w and parent_rect.x >= child_w) {
            const ax_left: u16 = parent_rect.x -| child_w;
            return rectForIn(child_items, ctx, ax_left, row_y, bounds);
        }
        return rectForIn(child_items, ctx, ax_right, row_y, bounds);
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
    /// Idempotency: it always (re-)initialises `child` — first removing it from `layer` if it is already
    /// open there, so reopening never pushes it twice.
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
        const hi = self.highlight orelse return false;
        if (hi >= self.items.len) return false;
        const it = self.items[hi];
        if (!it.selectable()) return false;
        if (!it.isBranch()) return false;
        if (!it.permits(caps)) return false; // branch cap-gate (a null cap is held by no one)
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
                child_items_buf[i] = .{ .menu_item = child_mi, .cap = core.PUBLIC, .id = child_mi.id };
            }
        }
        const child_slice = child_items_buf[0..n];
        if (layer.contains(&child.control)) { // a reopen of a child that is still up: one entry, never two,
            child.closeBelow(); // and its own open grandchild goes with it, not orphaned under the re-inited child
            _ = layer.remove(&child.control);
        }
        child.initInPlace(child_slice);
        // `initInPlace` left the child on its first selectable row: a cascade child opens that way however the
        // branch was opened (the keyboard's Right / Enter, or a pointer press on the branch row: as before 01M9VAYHQ).
        // The cascade shares one keyboard context: the child closes into the same layer, clamps against
        // the same bounds, presents the same caps and gets its own children the same way; Left/Escape in
        // it hand the keyboard back to this menu (the new top).
        child.layer = layer;
        child.parent_menu = self;
        self.open_child = child;
        child.invoke_caps = self.invoke_caps;
        child.right_button_activates = self.right_button_activates;
        child.open_ctx = self.unit();
        child.bounds = bounds;
        child.submenu = self.submenu;
        // Push the child into the overlay, floating from THIS menu: it is projected only while this menu is
        // (a cascade child is never more visible than the level it opened from).
        const child_rect = self.subRectOf(child_slice, parent_rect, bounds);
        const idx = layer.push(&child.control, child_rect, &self.control) catch return false; // overlay full
        // A child of a light-dismissed menu is light-dismissed with it (one flag on the root covers the cascade).
        layer.entries[idx].dismiss_on_outside = layer.dismissesOnOutside(&self.control);
        return true;
    }

    /// Caller-owned storage for a keyboard-driven cascade `depth` levels deep below a root — the Zig
    /// host's `Submenu` hook. Point a root's `submenu` at `hook()`; a Right/Enter on a branch at nesting
    /// level `d` (the root is 0) opens into `children[d]`. Opening at a level first closes whatever is
    /// open from that level (one open child per menu, as in the C ABI).
    pub fn Cascade(comptime depth: usize) type {
        return struct {
            const Self = @This();
            children: [depth]ContextMenu = undefined,
            bufs: [depth][MAX_SUB_ITEMS]Item = undefined,
            /// `children[d]` currently open (as a child of level d) — so a reopen can close the old one.
            open_at: [depth]bool = @splat(false),

            pub fn hook(self: *Self) Submenu {
                return .{ .ctx = self, .open = openFn, .closed = closedFn };
            }

            fn closedFn(ctx: ?*anyopaque, m: *ContextMenu) void {
                const self: *Self = @ptrCast(@alignCast(ctx.?));
                var d: usize = 0;
                var p = m.parent_menu;
                while (p) |pm| : (p = pm.parent_menu) d += 1;
                var k = d;
                while (k < depth) : (k += 1) self.open_at[k] = false;
            }

            fn openFn(ctx: ?*anyopaque, m: *ContextMenu) bool {
                const self: *Self = @ptrCast(@alignCast(ctx.?));
                var d: usize = 0;
                var p = m.parent_menu;
                while (p) |pm| : (p = pm.parent_menu) d += 1;
                if (d >= depth) return false;
                const layer = m.layer orelse return false;
                // Close what is open from this level (and anything it opened) before reusing the slot.
                var k = d;
                while (k < depth) : (k += 1) {
                    if (self.open_at[k]) self.children[k].close();
                    self.open_at[k] = false;
                }
                const rect = for (layer.entries[0..layer.count]) |e| {
                    if (e.control == &m.control) break e.rect;
                } else return false;
                if (!m.openSubmenu(&self.children[d], &self.bufs[d], layer, rect, m.bounds, m.invoke_caps)) return false;
                self.open_at[d] = true;
                return true;
            }
        };
    }

    /// The first selectable row, or null when no row is selectable (an all-separator or empty menu).
    pub fn firstSelectable(self: *const ContextMenu) ?usize {
        for (self.items, 0..) |it, i| if (it.selectable()) return i;
        return null;
    }
    fn lastSelectable(self: *const ContextMenu) ?usize {
        var i = self.items.len;
        while (i > 0) {
            i -= 1;
            if (self.items[i].selectable()) return i;
        }
        return null;
    }

    /// Move the highlight by `delta` (+1 down, -1 up), skipping separators, wrapping at the ends. A no-op
    /// if there is no selectable row.
    pub fn move(self: *ContextMenu, delta: isize) void {
        const n = self.items.len;
        if (n == 0) return;
        const from = self.highlight orelse { // from nothing: Down lands on the first selectable row, Up on the last
            self.highlight = if (delta >= 0) self.firstSelectable() else self.lastSelectable();
            self.control.invalidate(.visual);
            return;
        };
        var steps: usize = 0;
        var idx: isize = @intCast(from);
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
        const hi = self.highlight orelse return false;
        if (hi >= self.items.len) return false;
        const it = self.items[hi];
        if (!it.selectable()) return false;
        if (!it.permits(caps)) return false; // cap-gated: not held (or attenuated to no cap) ⇒ no-op (projection==enforcement)
        if (it.menu_item.action) |action| {
            action(it.menu_item.ctx);
            self.activated = true;
            return true;
        }
        return false; // a branch (submenu) has no action of its own in this slice
    }

    /// The generic key handler (`Control.on_keystroke`) — how a menu owns the keyboard as the topmost overlay
    /// entry in every projection (`OverlayLayer.routeKey`; the file doc's "Keyboard authority"). Returns
    /// true iff the key did something: a menu that is not in a layer (a gallery showcase in the main
    /// tree) consumes nothing it cannot act on, so its Escape still reaches the loop.
    fn onKeystrokeFn(c: *Control, ks: Keystroke) bool {
        const self: *ContextMenu = @fieldParentPtr("control", c);
        switch (ks) {
            .text => |cp| switch (cp) {
                ' ' => self.fireOrOpen(),
                else => return false,
            },
            .chord => |ch| switch (ch.key) {
                .arrow_up => self.move(-1),
                .arrow_down => self.move(1),
                .arrow_right => { // Right: enter a branch
                    _ = self.openFromKeyboard();
                },
                .arrow_left => { // Left: back out of a cascade child (a root has nowhere to go back to)
                    if (self.parent_menu == null or self.layer == null) return false;
                    self.close();
                },
                .escape => { // close this level; the parent (if any) is the new top again
                    if (self.layer == null) return false;
                    self.close();
                },
                .enter => self.fireOrOpen(),
                else => return false,
            },
        }
        return true;
    }

    /// Enter / Space: open the highlighted branch, or fire the highlighted leaf and close the cascade.
    fn fireOrOpen(self: *ContextMenu) void {
        const hi = self.highlight orelse { // nothing highlighted: close without firing (Windows)
            self.closeCascade();
            return;
        };
        if (hi < self.items.len and self.items[hi].isBranch()) {
            _ = self.openFromKeyboard();
        } else if (self.activate(self.invoke_caps)) {
            self.closeCascade(); // a fired leaf closes the whole menu
        }
    }

    /// The item row under a menu-local point, or null on the border, past the last row or off the menu.
    /// Rows are one `line_height` each inside the `boxInset` border, separators included (the order `renderFn`
    /// draws them), in the menu's own `unit()`: cells under the cell look, pixels under a pixel host.
    fn rowAt(self: *const ContextMenu, lx: i32, ly: i32) ?usize {
        const r = self.control.rect;
        const geo = self.rowGeo();
        const inset: i32 = geo.inset;
        if (lx < inset or lx >= @as(i32, r.w) - inset or ly < 0) return null;
        const row = geo.rowAtOffset(@intCast(ly), 0, self.items.len, self.items.len) orelse return null;
        _ = geo.rowRect(.{ .x = 0, .y = 0, .w = r.w, .h = r.h }, row) orelse return null; // an unpainted partial band is no row
        return row;
    }

    /// The generic pointer handler (`Control.on_pointer_event`): the pointer twin of `onKeystrokeFn`, so a menu
    /// open in the cell projection takes the mouse the way it takes the keyboard (01M93RT8J). Hover (and a
    /// drag across the open menu) moves the highlight; a press on a branch opens it (the keyboard's Right);
    /// a primary release over a leaf fires it under `invoke_caps` and closes the whole cascade, exactly as
    /// Enter does. Every press inside the menu is taken, so a click on its border or a separator neither
    /// falls through to the tree behind nor routes a bogus `.invoke`. A cascade child is its own overlay
    /// entry and so its own recipient: the router's top-down overlay hit picks it.
    fn onPointerFn(c: *Control, ev: pointer_mod.PointerEvent, caps: CapSet) bool {
        _ = caps; // the menu presents its own `invoke_caps`, the set its keyboard path uses
        const self: *ContextMenu = @fieldParentPtr("control", c);
        const row = self.rowAt(ev.x, ev.y);
        switch (ev.phase) {
            .enter, .move => {
                const rw = row orelse return false;
                if (!self.items[rw].selectable()) return false;
                if (self.highlight != rw) {
                    self.highlight = rw;
                    self.control.invalidate(.visual);
                }
                return true;
            },
            .down => {
                if (!self.takesButton(ev.button)) return true;
                const rw = row orelse return true;
                if (!self.items[rw].selectable()) return true;
                self.highlight = rw;
                self.control.invalidate(.visual);
                if (self.items[rw].isBranch()) _ = self.openFromKeyboard();
                return true;
            },
            .up => {
                if (!self.takesButton(ev.button) or ev.synthetic) return true;
                const rw = row orelse return true;
                const it = self.items[rw];
                if (!it.selectable() or it.isBranch()) return true;
                self.highlight = rw;
                if (self.activate(self.invoke_caps)) self.closeCascade();
                return true;
            },
            .leave => return false,
        }
    }

    /// Whether a pointer button works the menu: the primary always, the secondary only under `right_button_activates`.
    fn takesButton(self: *const ContextMenu, b: pointer_mod.Button) bool {
        return b == .primary or (b == .secondary and self.right_button_activates);
    }

    /// A context request (the browser's `contextmenu`, a cell/pixel right-click) landing on an open menu is always
    /// consumed, so no browser or host menu opens over this one, whatever `right_button_activates` says.
    fn onContextRequestFn(c: *Control, req: core.ContextRequest) bool {
        _ = c;
        _ = req;
        return true;
    }

    fn openFromKeyboard(self: *ContextMenu) bool {
        const sm = self.submenu orelse return false;
        return sm.open(sm.ctx, self);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ContextMenu = @fieldParentPtr("control", c);
        const want = rectForIn(self.items, ctx, 0, 0, .{ .w = 0xFFFF, .h = 0xFFFF });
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
        const branch_glyph = glyphs.set(.branch); // branch indicator: rightward triangle / ASCII fallback
        var row: u16 = 0;
        for (self.items) |it| {
            const ry = r.y + 1 + row;
            if (ry >= r.y + r.h - 1) break; // out of interior rows
            if (it.menu_item.isSeparator()) {
                // a divider rule across the interior
                var x: u16 = r.x + 1;
                while (x < interior_end) : (x += 1) s.putCluster(x, ry, sep_h, 1, border, bg);
            } else {
                const highlighted = (if (self.highlight) |h| row == @as(u16, @intCast(@min(h, 0xFFFF))) else false);
                const ink: Color = if (highlighted) accent else fg;
                var buf: [DISPLAY_BUF]u8 = undefined;
                const text = displayLabel(&buf, it.menu_item.label);
                // Fill the row's interior with bg first (so the highlight reads as a full-width bar look).
                var fx: u16 = r.x + 1;
                while (fx < interior_end) : (fx += 1) s.putCluster(fx, ry, " ", 1, ink, bg);
                _ = render.drawText(s, r.x + 1, ry, interior_end, text, ink);
                // Branch indicator: draw `▶`/`>` in the last interior column.
                if (it.isBranch() and interior_end > r.x + 1) {
                    s.putCluster(interior_end - 1, ry, branch_glyph, 1, ink, bg);
                }
            }
            row += 1;
        }
    }

    fn childrenFn(c: *Control) []const *Control {
        // The semantic stubs (separators excluded) — the item-level nodes the a11y projection walks:
        // role=.menuitem, name=display label, actions cap-gated. Derived HERE, at the address being
        // walked, on every call (`deriveSemFace`'s doc) — the TabControl children() shape
        // (`children` takes `*Control`, so the write needs no cast). The visual render never reads them.
        const self: *ContextMenu = @fieldParentPtr("control", c);
        self.deriveSemFace();
        return self.sem_kids[0..self.sem_n];
    }

    /// Native-widget mapping (win32 `TrackPopupMenuEx`, see the file doc comment). Returns a bare
    /// `.context_menu`-kind descriptor with NO item payload — unlike a leaf's caption or a list's flat
    /// `items`, a cascading cap-carrying submenu tree isn't a scalar the generic `NativeWidget` descriptor
    /// can carry without re-deriving `attenuateChildCap`'s membrane a second time; the win32 reconcile
    /// casts back to `*ContextMenu` and reads `items`/`sub_items` off it (the
    /// `.statusbar` kind's `@fieldParentPtr` cast-back is the existing precedent for this shape). Present
    /// only so `vtable.native == .widget` is a discoverable, host-testable "has a native mapping" contract.
    fn widgetFn(c: *const Control) core.NativeWidget {
        _ = c;
        return .{ .payload = .context_menu };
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
        const inner = painter.raisedPanel(r, theme, m);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit = bevel.light;
        const dark = bevel.dark; // calculated shadow (the separator rule's two walls)

        // 2) Rows: one pixel-line-height apart, inset by the bevel + pad. A separator is an etched 1px rule;
        //    the highlighted row gets an accent fill with bg-inked text; others ink fg over bg.
        // The geometry the layout unit captured (see `rowGeo`), so a painted row sits where `rowAt` and the stubs
        // put it; the painter's own only for a menu that was never measured nor opened in a pixel unit.
        const geo: scroll_cursor.RowStack = if (self.unit().pixel != null) self.rowGeo() else .{ .pitch = painter.ps.metrics.line_height, .inset = @intCast(inner.x -| r.x) };
        const lh: u32 = geo.pitch;
        const pr = scroll_cursor.rectOf(r);

        var row: usize = 0;
        for (self.items) |it| {
            const band = geo.rowRect(pr, row) orelse break; // past the inner field
            const ty: u32 = band.y;
            const x0: u32 = band.x;
            const inner_right: u32 = @as(u32, band.x) + band.w;
            if (it.menu_item.isSeparator()) {
                // an etched 1px rule across the interior (dark wall traced by a lit wall).
                const sy = ty +| lh / 2;
                painter.fillRect(.{ .x = x0, .y = sy, .w = inner_right -| x0, .h = 1 }, dark);
                painter.fillRect(.{ .x = x0, .y = sy +| 1, .w = inner_right -| x0, .h = 1 }, lit);
            } else {
                const highlighted = (row == (self.highlight orelse std.math.maxInt(usize)));
                var buf: [DISPLAY_BUF]u8 = undefined;
                const text = displayLabel(&buf, it.menu_item.label);
                const cue: core.RowCue = if (highlighted) .selected_focused else .plain;
                const ink = painter.resolveColor(cue.ink(theme), false);
                painter.rowBand(theme, .{ .x = x0, .y = ty, .w = inner_right -| x0, .h = lh }, cue);
                painter.rowText(theme, x0, ty, text, cue);
                // Branch indicator: a filled right-pointing triangle in the last interior column (the
                // pixel twin of the cell render's `▶`), inked like the row's text.
                if (it.isBranch()) {
                    const tri_h = @max(@as(u32, 4), lh / 2);
                    const tri_w = tri_h / 2;
                    const tx = inner_right -| tri_w -| 2;
                    const t0 = ty +| (lh -| tri_h) / 2;
                    painter.fillTriangle(tx, t0, tx, t0 +| tri_h, tx +| tri_w, t0 +| tri_h / 2, ink);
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
        .{ .menu_item = .{ .label = "&Paste", .action = cmAction }, .cap = @fromBackingInt(@intCast(5)) }, // cap-gated
    };
}

// ── how the menu was opened (01M9VAYHQ): the keyboard highlights the first row, the pointer none ──────────

fn leadingSepItems() [4]Item {
    return .{
        .{ .menu_item = .{ .separator = true } },
        .{ .menu_item = .{ .label = "&Cut", .action = cmAction } },
        .{ .menu_item = .{ .separator = true } },
        .{ .menu_item = .{ .label = "C&opy", .action = cmAction } },
    };
}

test "ContextMenu open: a keyboard request highlights the first selectable row (past a leading separator), a pointer request none, cell and pixel" {
    const items = leadingSepItems();
    const pm = core.PixelMetrics{};
    const px = core.LayoutContext{
        .textWidthFn = struct {
            fn tw(_: ?*const anyopaque, str: []const u8) u16 {
                return 8 * unicode.displayWidth(str);
            }
        }.tw,
        .line_height = 16,
        .pixel = &pm,
    };
    var anchor = ContextMenu.init(&items);
    anchor.control.last_ctx = px;
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 600, .h = 400 };
    for ([_]?*const Control{ null, &anchor.control }) |a| { // cell (no anchor) and pixel (a measured anchor)
        var cm = ContextMenu.init(&items);
        try cm.openFor(&layer, a, .{ .x = 4, .y = 4, .source = .keyboard });
        try testing.expectEqual(@as(?usize, 1), cm.highlight);
        cm.close();
        cm.resetForOpen();
        try testing.expectEqual(@as(?usize, null), cm.highlight);
        try cm.openFor(&layer, a, .{ .x = 4, .y = 4, .source = .pointer });
        try testing.expectEqual(@as(?usize, null), cm.highlight);
        cm.close();
        cm.resetForOpen();
        try cm.open(&layer, a, 4, 4); // plain `open` is the pointer's
        try testing.expectEqual(@as(?usize, null), cm.highlight);
        cm.close();
    }
}

test "ContextMenu close: forgets a keyboard open, so a later plain open highlights nothing (fix-menus 4)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 12 };
    try cm.openFor(&layer, null, .{ .x = 1, .y = 1, .source = .keyboard });
    try testing.expect(cm.highlight != null);
    cm.close(); // no resetForOpen: close alone must clear how it was opened
    try cm.open(&layer, null, 1, 1);
    try testing.expectEqual(@as(?usize, null), cm.highlight);
}

test "ContextMenu open: a pointer-opened menu paints no highlighted row and projects no focused menuitem" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 12 };
    try cm.open(&layer, null, 1, 1);
    try testing.expectEqual(@as(?usize, null), cm.highlight);
    for (ContextMenu.childrenFn(&cm.control)) |k| {
        try testing.expect(!k.focused);
        try testing.expect(!k.sem_state.selected);
    }
}

test "ContextMenu open: Enter and Space on a pointer-opened menu close it without firing" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 12 };
    for ([_]Keystroke{ Keystroke.key(.enter), .{ .text = ' ' } }) |ks| {
        cm_fired = 0;
        try cm.open(&layer, null, 1, 1);
        try testing.expect(cm.control.on_keystroke.?(&cm.control, ks));
        try testing.expectEqual(@as(u32, 0), cm_fired);
        try testing.expectEqual(@as(usize, 0), layer.count);
        cm.resetForOpen();
    }
    // opened from the keyboard, the same Enter runs the first row
    cm_fired = 0;
    try cm.openFor(&layer, null, .{ .x = 1, .y = 1, .source = .keyboard });
    try testing.expect(cm.control.on_keystroke.?(&cm.control, Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 0), layer.count);
}

test "ContextMenu open: Down from nothing goes to the first row, Up to the last, separators skipped" {
    const items = leadingSepItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 12 };
    try cm.open(&layer, null, 1, 1);
    try testing.expect(cm.control.on_keystroke.?(&cm.control, Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(?usize, 1), cm.highlight);
    cm.close();
    cm.resetForOpen();
    try cm.open(&layer, null, 1, 1);
    try testing.expect(cm.control.on_keystroke.?(&cm.control, Keystroke.key(.arrow_up)));
    try testing.expectEqual(@as(?usize, 3), cm.highlight);
    cm.close();
}

test "ContextMenu: init highlights the first selectable row" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expectEqual(core.Role.list, cm.control.role);
    // Three non-separator items → three semantic child stubs.
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(@as(usize, 3), kids.len);
    try testing.expectEqual(core.Role.menuitem, kids[0].role);
}

test "ContextMenu: maps to WidgetKind.context_menu (native TrackPopupMenu mapping)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    try testing.expect(cm.control.hasNativeWidget());
    const wgt = cm.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.context_menu, wgt.kind());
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
    try testing.expect(cm2.activate(.{ .held = &.{@fromBackingInt(@intCast(5))} })); // holding cap 5 ⇒ fires
    try testing.expectEqual(@as(u32, 1), cm_fired);
}

test "ContextMenu: activating a separator-highlighted row fires nothing" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.highlight = 2; // the separator
    cm_fired = 0;
    try testing.expect(!cm.activate(.{ .held = &.{@fromBackingInt(@intCast(5))} }));
    try testing.expectEqual(@as(u32, 0), cm_fired);
}

test "ContextMenu: the generic key handler moves on arrows and fires on Enter" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm_fired = 0;
    try testing.expect(cm.control.keystroke(Keystroke.key(.arrow_down))); // Down → 1 (no fire)
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    try testing.expect(cm.control.keystroke(Keystroke.key(.arrow_up))); // Up → 0
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expect(cm.control.keystroke(Keystroke.key(.enter))); // Enter → fire "Cut"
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

test "ContextMenu.open under a pixel anchor sizes in pixels, not cells (01M9RTFE2: a 9x3-px sliver on web)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 600, .h = 400 };
    const pm = core.PixelMetrics{};
    // eight pixels a column
    const wide = core.LayoutContext{
        .textWidthFn = struct {
            fn tw(_: ?*const anyopaque, str: []const u8) u16 {
                return 8 * unicode.displayWidth(str);
            }
        }.tw,
        .line_height = 16,
        .pixel = &pm,
    };
    var anchor = ContextMenu.init(&items); // any control the host has measured
    anchor.control.last_ctx = wide;
    try cm.open(&layer, &anchor.control, 40, 30);
    const r = layer.entries[0].rect;
    const inset = wide.boxInset();
    try testing.expectEqual(@as(u16, 8 * 5 + 2 * inset), r.w); // "Paste" is the widest label
    try testing.expectEqual(@as(u16, 4 * 16 + 2 * inset), r.h); // four rows, the separator one too
    try testing.expectEqual(@as(u16, 40), r.x);
    // an unmeasured anchor (and a null one) keeps the cell units
    cm.close();
    try cm.open(&layer, null, 3, 4);
    try testing.expectEqual(ContextMenu.rectFor(&items, 3, 4, layer.bounds.?), layer.entries[0].rect);
}

test "ContextMenu: each menuitem stub's rect is its painted row, in the menu's own unit (01M9RY7G1)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 600, .h = 400 };
    const pm = core.PixelMetrics{};
    const wide = core.LayoutContext{
        .textWidthFn = struct {
            fn tw(_: ?*const anyopaque, str: []const u8) u16 {
                return 8 * unicode.displayWidth(str);
            }
        }.tw,
        .line_height = 16,
        .pixel = &pm,
    };
    var anchor = ContextMenu.init(&items);
    anchor.control.last_ctx = wide;
    try cm.open(&layer, &anchor.control, 40, 30);
    cm.control.rect = layer.entries[0].rect; // what the layer's arrange pass does before a semantic walk
    const mr = cm.control.rect;
    const inset = wide.boxInset();
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(@as(usize, 3), kids.len);
    // Cut, Copy, [separator = row 2], Paste = row 3
    const rows = [_]u16{ 0, 1, 3 };
    for (kids, rows) |k, row| {
        try testing.expectEqual(mr.x + inset, k.rect.x);
        try testing.expectEqual(mr.y + inset + row * 16, k.rect.y);
        try testing.expectEqual(mr.w - 2 * inset, k.rect.w);
        try testing.expectEqual(@as(u16, 16), k.rect.h);
    }
    // the cell look: one row, one border cell
    cm.close();
    try cm.open(&layer, null, 3, 4);
    cm.control.rect = layer.entries[0].rect;
    const ck = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(cm.control.rect.x + 1, ck[0].rect.x);
    try testing.expectEqual(cm.control.rect.y + 1 + 3, ck[2].rect.y);
    try testing.expectEqual(@as(u16, 1), ck[2].rect.h);
}

test "ContextMenu: renders a bordered list, the highlighted row in accent (ascii7)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = ContextMenu.rectFor(&items, 0, 0, .{ .w = 20, .h = 10 });
    _ = try layer.push(&cm.control, r, null);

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
    var cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    // 4 items, 1 separator → 3 semantic children
    try testing.expectEqual(@as(usize, 3), kids.len);
    // Each child is role=.menuitem
    for (kids) |k| try testing.expectEqual(core.Role.menuitem, k.role);
}

test "ContextMenu a11y: reading order matches item order, names are mnemonic-stripped" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    // kids[0] = "Cut" (from "&Cut"), kids[1] = "Copy" (from "C&opy"), kids[2] = "Paste" (from "&Paste")
    try testing.expectEqualStrings("Cut", kids[0].name);
    try testing.expectEqualStrings("Copy", kids[1].name);
    try testing.expectEqualStrings("Paste", kids[2].name);
}

test "ContextMenu a11y: leaf items carry invoke verb gated by their cap" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    // "Cut" (PUBLIC) → 1 action, verb=invoke, cap=PUBLIC
    try testing.expectEqual(@as(usize, 1), kids[0].actions.len);
    try testing.expectEqual(core.Verb.invoke, kids[0].actions[0].verb);
    try testing.expectEqual(core.PUBLIC, kids[0].actions[0].cap);
    // "Paste" (cap 5) → 1 action, verb=invoke, cap=5
    try testing.expectEqual(@as(usize, 1), kids[2].actions.len);
    try testing.expectEqual(core.Verb.invoke, kids[2].actions[0].verb);
    try testing.expectEqual(@as(core.Cap, @fromBackingInt(@intCast(5))), kids[2].actions[0].cap);
}

test "ContextMenu a11y: branch item carries scroll verb (submenu-open), no-action item has no actions" {
    // A branch item: children but no action
    const sub = [_]menu.MenuItem{.{ .label = "Sub1", .action = cmAction }};
    const items2 = [_]Item{
        .{ .menu_item = .{ .label = "Edit", .children = &sub } }, // branch
        .{ .menu_item = .{ .label = "NoOp" } }, // no action, no children → 0 actions
    };
    var cm = ContextMenu.init(&items2);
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
    var cm = ContextMenu.init(&items);
    var v = semantic.SemanticText{};
    semantic.semanticView(&cm.control, .{ .caps = .{ .held = &.{@fromBackingInt(@intCast(5))} }, .host_focused = true, .overlay = null }, &v);
    const out = v.slice();
    // The list root appears first, then 3 menuitem children indented.
    try testing.expect(std.mem.find(u8, out, "list") != null);
    try testing.expect(std.mem.find(u8, out, "menuitem \"Cut\"") != null);
    try testing.expect(std.mem.find(u8, out, "menuitem \"Copy\"") != null);
    try testing.expect(std.mem.find(u8, out, "menuitem \"Paste\"") != null);
    // With cap 5 held, "Paste"'s invoke action is visible.
    try testing.expect(std.mem.find(u8, out, "\"Paste\" {invoke}") != null);
    // Separator is excluded entirely.
    try testing.expect(std.mem.find(u8, out, "separator") == null);
}

test "ContextMenu a11y: revert-proof — without the stubs, no menuitem nodes appear" {
    // This test documents what the old behavior was (childrenFn returned &.{}).
    // We prove the stubs ARE there by checking kids.len > 0; if someone removes deriveSemFace()
    // the count drops to 0 and this test fails — demonstrating the guard.
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expect(kids.len > 0); // was 0 before this change
    // Also prove the old code path (no kids) would have produced no menuitem in the text projection.
    // We can't un-init, so just confirm the item-level role appears in the actual output.
    var v = semantic.SemanticText{};
    semantic.semanticView(&cm.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "menuitem") != null);
}

// ── automation id tests (01M296ERP) ─────────────────────────────────────────────────────────────

test "ContextMenu wire: a row with an authored id gets its verb disclosed, not FLAG_BAD_ID" {
    // A branch AND a leaf, both authored with ids, alongside a leaf left WITHOUT one — proves the
    // gate is per-row (RED without the fix: every row lacked an id field at all, so this whole stream
    // came back FLAG_BAD_ID with all three verbs withheld).
    const sub = [_]menu.MenuItem{.{ .label = "Sub", .action = cmAction }};
    const items = [_]Item{
        .{ .menu_item = .{ .label = "Cut", .action = cmAction }, .id = "cut" }, // leaf, authored id
        .{ .menu_item = .{ .label = "More", .children = &sub }, .id = "more" }, // branch, authored id
    };
    var cm = ContextMenu.init(&items);
    var sink = semantic.SemanticWire{};
    semantic.semanticView(&cm.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & semantic.SemanticWire.FLAG_BAD_ID) == 0); // no authoring defect

    var rd = semantic.SemWireReader.init(buf[0..n]);
    var saw_cut = false;
    var saw_more = false;
    while (rd.next()) |e| {
        if (e.kind != .open) continue;
        if (std.mem.eql(u8, e.name, "Cut")) {
            try testing.expectEqualStrings("cut", e.id);
            try testing.expectEqual(@as(usize, 1), e.verbs.len); // invoke disclosed
            saw_cut = true;
        } else if (std.mem.eql(u8, e.name, "More")) {
            try testing.expectEqualStrings("more", e.id);
            try testing.expectEqual(@as(usize, 1), e.verbs.len); // scroll disclosed
            saw_more = true;
        }
    }
    try testing.expect(saw_cut and saw_more);
}

test "ContextMenu wire: a row left WITHOUT an id still withholds its verb (paired negative — the gate itself is untouched)" {
    // "Cut" is authored with an id; "Paste" is not (default ""). Same sink, one instance apiece, so
    // the two rows can only differ by the one variable under test.
    const items = [_]Item{
        .{ .menu_item = .{ .label = "Cut", .action = cmAction }, .id = "cut" },
        .{ .menu_item = .{ .label = "Paste", .action = cmAction } }, // no id — the authoring defect
    };
    var cm = ContextMenu.init(&items);
    var sink = semantic.SemanticWire{};
    semantic.semanticView(&cm.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & semantic.SemanticWire.FLAG_BAD_ID) != 0); // "Paste"'s missing id trips the gate

    var rd = semantic.SemWireReader.init(buf[0..n]);
    while (rd.next()) |e| {
        if (e.kind != .open) continue;
        if (std.mem.eql(u8, e.name, "Cut")) {
            try testing.expectEqual(@as(usize, 1), e.verbs.len); // the AUTHORED row is unaffected
        } else if (std.mem.eql(u8, e.name, "Paste")) {
            try testing.expectEqual(@as(usize, 0), e.verbs.len); // withheld: unaddressable ⇒ never advertised actable
        }
    }
}

test "ContextMenu a11y: an item's id is carried on the ITEM, so it survives a rebuild that inserts a new sibling" {
    // Before: two items, ids "cut"/"paste", at indices 0/1.
    const before = [_]Item{
        .{ .menu_item = .{ .label = "Cut", .action = cmAction }, .id = "cut" },
        .{ .menu_item = .{ .label = "Paste", .action = cmAction }, .id = "paste" },
    };
    var cm_before = ContextMenu.init(&before);
    const kids_before = cm_before.control.vtable.children(&cm_before.control);
    try testing.expectEqualStrings("cut", kids_before[0].id);
    try testing.expectEqualStrings("paste", kids_before[1].id);

    // After: the SAME two items, unchanged, but a new "Copy" is INSERTED between them — "paste" is now
    // at index 2, not 1. An index-derived id would have silently become "row 1"'s id instead of
    // following "Paste" to its new slot; the authored id does not move.
    const after = [_]Item{
        .{ .menu_item = .{ .label = "Cut", .action = cmAction }, .id = "cut" },
        .{ .menu_item = .{ .label = "Copy", .action = cmAction }, .id = "copy" },
        .{ .menu_item = .{ .label = "Paste", .action = cmAction }, .id = "paste" },
    };
    var cm_after = ContextMenu.init(&after);
    const kids_after = cm_after.control.vtable.children(&cm_after.control);
    try testing.expectEqual(@as(usize, 3), kids_after.len);
    try testing.expectEqualStrings("cut", kids_after[0].id); // unmoved
    try testing.expectEqualStrings("copy", kids_after[1].id); // the new sibling
    try testing.expectEqualStrings("paste", kids_after[2].id); // followed "Paste" to index 2, unchanged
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
    .{ .menu_item = .{ .label = "&Format", .children = &sub_children_global }, .cap = @fromBackingInt(@intCast(7)) }, // branch, cap=7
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
    _ = try layer.push(&cm.control, parent_rect, null);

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
    _ = try layer.push(&cm.control, parent_rect, null);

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
    _ = try layer.push(&cm.control, parent_rect, null);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    // Without cap 7: denied.
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 1), layer.count); // only the parent

    // With cap 7: succeeds.
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    try testing.expectEqual(@as(usize, 2), layer.count);
}

test "ContextMenu submenu: openSubmenu on a leaf (no children) returns false" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);
    cm.highlight = 1; // "&View" — leaf

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);

    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 1), layer.count);
}

test "ContextMenu keyboard: Right and Enter open a branch (no leaf fires), Left backs out of the child, Enter on a leaf fires and closes the cascade" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global); // highlight 0: "Edit", a branch
    var cascade = ContextMenu.Cascade(2){};
    cm.submenu = cascade.hook();
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    cm.opened_by = .keyboard;
    try cm.open(&layer, null, 2, 2);
    const child = &cascade.children[0];
    sub_fired = 0;
    cm_fired = 0;

    // Right opens the branch's submenu.
    try testing.expect(cm.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expectEqual(&child.control, layer.top().?);

    // Left in the child backs out to the parent.
    try testing.expect(child.control.keystroke(Keystroke.key(.arrow_left)));
    try testing.expectEqual(@as(usize, 1), layer.count);
    try testing.expectEqual(&cm.control, layer.top().?);

    // Enter on a branch opens it too, and fires no leaf.
    try testing.expect(cm.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 0), sub_fired + cm_fired);
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expect(child.control.keystroke(Keystroke.key(.arrow_left)));

    // Enter on the leaf "View" fires its action and closes the whole menu.
    cm.move(1);
    try testing.expect(cm.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 0), layer.count);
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

test "ContextMenu submenu: openSubmenu builds the child's semantic nodes at the child's OWN stable address, not a dead frame" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global); // highlight=0, "Edit" — a branch with Sub1/Sub2

    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);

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

// 01M28T85G BUG 6: `init` returns by value, so whatever self-pointers it baked in pointed into its own
// dead frame. `buildMenuInADeadFrame` is the gallery's shape (`self.p7_ctx = ContextMenu.init(...)`) with
// the frame made provably dead; the MOVED copy must still project its own items from its own storage.
fn buildMenuInADeadFrame(items: []const Item) ContextMenu {
    return ContextMenu.init(items);
}

test "ContextMenu: a by-value init()'d menu MOVED to its final home projects its own items from its own storage" {
    const items = sampleItems();
    var cm = buildMenuInADeadFrame(&items);
    clobberStack();
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(@as(usize, 3), kids.len);
    // Structural, independent of whatever a stale address happens to hold: every stub pointer and every
    // name slice lies INSIDE this moved value, never in the frame `init` returned from.
    const lo = @intFromPtr(&cm);
    const hi = lo + @sizeOf(ContextMenu);
    for (kids, 0..) |k, i| {
        try testing.expectEqual(&cm.sem_nodes[i], k);
        const np = @intFromPtr(k.name.ptr);
        try testing.expect(np >= lo and np < hi);
        const ap = @intFromPtr(k.actions.ptr);
        try testing.expect(ap >= lo and ap < hi);
    }
    try testing.expectEqualStrings("Cut", kids[0].name);
    try testing.expectEqualStrings("Paste", kids[2].name);
    // …and a second move (a copy into another slot) re-derives against the NEW home too.
    var moved = cm;
    const kids2 = moved.control.vtable.children(&moved.control);
    try testing.expectEqual(&moved.sem_nodes[0], kids2[0]);
    try testing.expectEqualStrings("Copy", kids2[1].name);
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
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var cm = ContextMenu.init(&branch_items_global);
    const bounds = Size{ .w = 60, .h = 20 };
    var layer = OverlayLayer{};
    const r = ContextMenu.rectFor(&branch_items_global, 0, 0, bounds);
    _ = try layer.push(&cm.control, r, null);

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
const paletteIndex = pixel_surface.paletteIndex;

test "ContextMenu native paint: a RAISED panel + an accent-filled selection-highlight row" {
    const items = sampleItems(); // highlight starts on row 0 ("Cut")
    var cm = ContextMenu.init(&items);
    cm.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 80 };
    var ps = try PixelSurface.init(testing.allocator, 120, 80);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 80 });
    cm.control.paint(&painter, cm.control.rect, &pxt.native_theme);

    const lit = pxt.rgbaOf(.cyan, false); // bevel_light (raised top/left)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow (raised bottom/right)
    // Raised panel: top-left lit, bottom-right shadow.
    try testing.expectEqual(lit, ps.get(0, 0));
    try testing.expectEqual(shadow, ps.get(119, 79));
    // The highlighted row 0 carries an accent fill. Scan the first row's inner band for an accent pixel.
    const accent = pxt.rgbaOf(.yellow, true);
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

test "ContextMenu native paint: the pixel walk leaves the menu's own rows, not a cell flush over them (01M9STC93)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 200, .h = 120 };
    const pm = core.PixelMetrics{};
    const wide = core.LayoutContext{
        .textWidthFn = struct {
            fn tw(_: ?*const anyopaque, str: []const u8) u16 {
                return 8 * unicode.displayWidth(str);
            }
        }.tw,
        .line_height = 16,
        .pixel = &pm,
    };
    var anchor = ContextMenu.init(&items);
    anchor.control.last_ctx = wide;
    try cm.open(&layer, &anchor.control, 10, 10);
    cm.control.rect = layer.entries[0].rect; // the layer's arrange pass; the stubs then take real row rects
    try testing.expect(cm.control.paintsSubtree()); // the menu owns its rows' paint, not only by paintNode's stub skip
    var own = try PixelSurface.init(testing.allocator, 200, 120);
    defer own.deinit(testing.allocator);
    var walked = try PixelSurface.init(testing.allocator, 200, 120);
    defer walked.deinit(testing.allocator);
    var painter = PixelPainter.init(&own, .{ .x = 0, .y = 0, .w = 200, .h = 120 });
    cm.control.paint(&painter, cm.control.rect, &pxt.native_theme);
    var adapter = try pixel_surface.CellAdapter.init(testing.allocator, &walked);
    defer adapter.deinit(testing.allocator);
    pixel_surface.paintControl(&cm.control, &walked, &pxt.native_theme, &adapter);
    try testing.expectEqualSlices(pixel_surface.Rgba, own.pixels[0 .. 200 * 120], walked.pixels[0 .. 200 * 120]);
}

test "ContextMenu native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 80 };
    try testing.expect(!cm.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 120, 80);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 80 });
    cm.control.paint(&painter, cm.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ContextMenu native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = ContextMenu.rectFor(&items, 0, 0, .{ .w = 20, .h = 10 });
    _ = try layer.push(&cm.control, r, null);
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);
    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // border corner — unperturbed
    try testing.expectEqualStrings("C", s.at(r.x + 1, r.y + 1).glyph()); // "Cut" first row
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 1).fg); // highlighted row in accent
}

// ── per-child cap attenuation (the membrane down the menu tree) ─────────────────────────────────────
// A branch's cap-carrying `sub_items` are attenuated against the branch's own cap on open: a child may
// require AT MOST the parent's authority; an over-broad (forged) child is rejected to a null cap.

// A cap-carrying submenu under a branch gated by cap=7.
//   "InScope" cap=7        → ⊆ parent(7) → honored (7)
//   "Public"  cap=PUBLIC   → PUBLIC ⊆ all → honored (PUBLIC)
//   "Forged"  cap=9        → ⊄ parent(7) → REJECTED → null (never invocable)
const att_sub_items = [_]Item{
    .{ .menu_item = .{ .label = "InScope", .action = subAction }, .cap = @fromBackingInt(@intCast(7)) },
    .{ .menu_item = .{ .label = "Public", .action = subAction }, .cap = core.PUBLIC },
    .{ .menu_item = .{ .label = "Forged", .action = subAction }, .cap = @fromBackingInt(@intCast(9)) },
};
const att_branch_items = [_]Item{
    .{ .menu_item = .{ .label = "&Tools" }, .cap = @fromBackingInt(@intCast(7)), .sub_items = &att_sub_items }, // branch via sub_items
};

test "ContextMenu attenuation: capSubset + attenuateChildCap honor PUBLIC/self, reject over-broad" {
    // capSubset: the opaque single-token lattice — PUBLIC is bottom, a cap ⊆ itself, others incomparable.
    try testing.expect(capSubset(core.PUBLIC, @fromBackingInt(@intCast(7)))); // PUBLIC ⊆ anything
    try testing.expect(capSubset(@fromBackingInt(@intCast(7)), @fromBackingInt(@intCast(7)))); // reflexive
    try testing.expect(!capSubset(@fromBackingInt(@intCast(9)), @fromBackingInt(@intCast(7)))); // distinct non-public ⇒ incomparable ⇒ over-broad
    try testing.expect(capSubset(core.PUBLIC, core.PUBLIC));
    // attenuateChildCap: honored ⇒ child's cap unchanged; over-broad ⇒ null.
    try testing.expectEqual(@as(?Cap, @fromBackingInt(@intCast(7))), attenuateChildCap(@fromBackingInt(@intCast(7)), @fromBackingInt(@intCast(7))));
    try testing.expectEqual(@as(?Cap, core.PUBLIC), attenuateChildCap(@fromBackingInt(@intCast(7)), core.PUBLIC));
    try testing.expectEqual(@as(?Cap, null), attenuateChildCap(@fromBackingInt(@intCast(7)), @fromBackingInt(@intCast(9))));
    try testing.expectEqual(@as(?Cap, null), attenuateChildCap(null, core.PUBLIC)); // a never-invocable parent delegates nothing
    try testing.expectEqual(@as(?Cap, null), attenuateChildCap(@fromBackingInt(@intCast(7)), null));
    // A PUBLIC parent can delegate ONLY PUBLIC (it holds no real authority to grant).
    try testing.expectEqual(@as(?Cap, core.PUBLIC), attenuateChildCap(core.PUBLIC, core.PUBLIC));
    try testing.expectEqual(@as(?Cap, null), attenuateChildCap(core.PUBLIC, @fromBackingInt(@intCast(7))));
}

test "ContextMenu attenuation: sub_items child caps are attenuated against the branch cap on open" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&att_branch_items); // highlight 0 = "&Tools" (branch via sub_items, cap=7)
    try testing.expect(att_branch_items[0].isBranch());
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&att_branch_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;

    // The branch cap (7) gates the open.
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    try testing.expectEqual(@as(usize, 3), child_cm.items.len);
    // InScope(7) honored, Public(0) honored, Forged(9) → null.
    try testing.expectEqual(@as(?Cap, @fromBackingInt(@intCast(7))), child_cm.items[0].cap);
    try testing.expectEqual(@as(?Cap, core.PUBLIC), child_cm.items[1].cap);
    try testing.expectEqual(@as(?Cap, null), child_cm.items[2].cap);
}

test "ContextMenu attenuation: a forged (over-broad) child cannot be invoked even holding its declared cap" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&att_branch_items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&att_branch_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));

    sub_fired = 0;
    child_cm.highlight = 2; // "Forged" → attenuated to a null cap
    // Holding its ORIGINAL declared cap (9) must NOT fire it — the membrane rewrote the effective cap.
    try testing.expect(!child_cm.activate(.{ .held = &.{@fromBackingInt(@intCast(9))} }));
    // No cap at all can fire it: the row has none (null), not a reserved value a CapSet could hold.
    try testing.expect(!child_cm.activate(.{ .held = &.{ @fromBackingInt(@intCast(7)), @fromBackingInt(@intCast(9)), core.PUBLIC, @fromBackingInt(@intCast(std.math.maxInt(u16))) } }));
    try testing.expectEqual(@as(u32, 0), sub_fired);

    // The honored in-scope child (cap 7) DOES fire when its cap is held.
    child_cm.highlight = 0; // "InScope"
    try testing.expect(child_cm.activate(.{ .held = &.{@fromBackingInt(@intCast(7))} }));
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
        .{ .menu_item = .{ .label = "Empty" }, .cap = @fromBackingInt(@intCast(3)), .sub_items = &.{} },
    };
    try testing.expect(!items[0].isBranch());
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    // Not a branch ⇒ openSubmenu refuses even with the cap held; nothing is pushed.
    try testing.expect(!cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(3))} }));
    try testing.expectEqual(@as(usize, 1), layer.count);
}

test "ContextMenu attenuation: openSubmenu writes attenuated COPIES into the caller buffer (lifetime contract)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&att_branch_items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&att_branch_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    // The child's items alias the caller's scratch buffer (the attenuated copies live there) —
    // NOT the source att_sub_items. So child storage + the buffer must outlive the open submenu.
    try testing.expect(child_cm.items.ptr == @as([*]const Item, &child_buf));
    // The source declarations are UNMUTATED (attenuation never writes back into sub_items).
    try testing.expectEqual(@as(Cap, @fromBackingInt(@intCast(9))), att_sub_items[2].cap); // "Forged" still carries its declared 9
}

// ── deep nesting: the membrane composes down the tree (red-team deep-nesting) ────────────────────────
// Shared grandchildren: one PUBLIC, one cap=7.
const gc_items = [_]Item{
    .{ .menu_item = .{ .label = "GcPublic", .action = subAction }, .cap = core.PUBLIC },
    .{ .menu_item = .{ .label = "GcCap7", .action = subAction }, .cap = @fromBackingInt(@intCast(7)) },
};
// Path A — authority PRESERVED: GP(7) → Mid(7, honored) → grandchildren attenuated vs 7.
const mid_items_keep = [_]Item{
    .{ .menu_item = .{ .label = "MidCap7" }, .cap = @fromBackingInt(@intCast(7)), .sub_items = &gc_items },
};
const gp_items_keep = [_]Item{
    .{ .menu_item = .{ .label = "&GPK" }, .cap = @fromBackingInt(@intCast(7)), .sub_items = &mid_items_keep },
};
// Path B — authority NARROWED at the intermediate: GP(7) → Mid(PUBLIC, honored→PUBLIC) → grandchildren
// attenuated vs PUBLIC, so a cap=7 grandchild is now over-broad (the narrowing composed downward).
const mid_items_narrow = [_]Item{
    .{ .menu_item = .{ .label = "MidPublic" }, .cap = core.PUBLIC, .sub_items = &gc_items },
};
const gp_items_narrow = [_]Item{
    .{ .menu_item = .{ .label = "&GPN" }, .cap = @fromBackingInt(@intCast(7)), .sub_items = &mid_items_narrow },
};

test "ContextMenu attenuation: deep nesting preserves authority when each level matches the parent cap" {
    const bounds = Size{ .w = 80, .h = 30 };
    var gp = ContextMenu.init(&gp_items_keep);
    var layer = OverlayLayer{};
    const gp_rect = ContextMenu.rectFor(&gp_items_keep, 1, 1, bounds);
    _ = try layer.push(&gp.control, gp_rect, null);

    // Level 2: Mid declared cap=7 ⊆ GP(7) → honored as 7.
    var mid: ContextMenu = undefined;
    var mid_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(gp.openSubmenu(&mid, &mid_buf, &layer, gp_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    try testing.expectEqual(@as(Cap, @fromBackingInt(@intCast(7))), mid.items[0].cap);
    try testing.expect(mid.items[0].isBranch());

    // Level 3: opening Mid (effective cap 7) attenuates grandchildren vs 7.
    const mid_rect = ContextMenu.subRectFor(mid.items, gp_rect, 0, bounds);
    var leaf: ContextMenu = undefined;
    var leaf_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(mid.openSubmenu(&leaf, &leaf_buf, &layer, mid_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    try testing.expectEqual(@as(usize, 2), leaf.items.len);
    try testing.expectEqual(@as(?Cap, core.PUBLIC), leaf.items[0].cap); // GcPublic honored
    try testing.expectEqual(@as(Cap, @fromBackingInt(@intCast(7))), leaf.items[1].cap); // GcCap7 honored (7 ⊆ 7)
}

test "ContextMenu submenu: reopening a child that has its own open grandchild closes the grandchild too (b11 A2)" {
    const bounds = Size{ .w = 80, .h = 30 };
    const caps7 = CapSet{ .held = &.{@fromBackingInt(@intCast(7))} };
    var gp = ContextMenu.init(&gp_items_keep);
    var layer = OverlayLayer{};
    const gp_rect = ContextMenu.rectFor(&gp_items_keep, 1, 1, bounds);
    _ = try layer.push(&gp.control, gp_rect, null);
    var mid: ContextMenu = undefined;
    var mid_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(gp.openSubmenu(&mid, &mid_buf, &layer, gp_rect, bounds, caps7));
    const mid_rect = ContextMenu.subRectFor(mid.items, gp_rect, 0, bounds);
    var leaf: ContextMenu = undefined;
    var leaf_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(mid.openSubmenu(&leaf, &leaf_buf, &layer, mid_rect, bounds, caps7));
    try testing.expectEqual(@as(usize, 3), layer.count);
    // Reopen Mid from GP: Mid's grandchild must not stay behind, anchored to a re-inited Mid that no longer knows it.
    try testing.expect(gp.openSubmenu(&mid, &mid_buf, &layer, gp_rect, bounds, caps7));
    try testing.expect(!layer.contains(&leaf.control));
    try testing.expectEqual(@as(usize, 2), layer.count);
}

test "ContextMenu attenuation: narrowing an intermediate restricts the whole subtree below it" {
    const bounds = Size{ .w = 80, .h = 30 };
    var gp = ContextMenu.init(&gp_items_narrow);
    var layer = OverlayLayer{};
    const gp_rect = ContextMenu.rectFor(&gp_items_narrow, 1, 1, bounds);
    _ = try layer.push(&gp.control, gp_rect, null);

    // Level 2: Mid declared PUBLIC ⊆ GP(7) → honored as PUBLIC (the intermediate narrowed itself).
    var mid: ContextMenu = undefined;
    var mid_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(gp.openSubmenu(&mid, &mid_buf, &layer, gp_rect, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    try testing.expectEqual(@as(?Cap, core.PUBLIC), mid.items[0].cap);

    // Level 3: Mid's effective cap is PUBLIC, so it can open with NO cap and can delegate ONLY PUBLIC.
    const mid_rect = ContextMenu.subRectFor(mid.items, gp_rect, 0, bounds);
    var leaf: ContextMenu = undefined;
    var leaf_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(mid.openSubmenu(&leaf, &leaf_buf, &layer, mid_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 2), leaf.items.len);
    try testing.expectEqual(@as(?Cap, core.PUBLIC), leaf.items[0].cap); // GcPublic ⊆ PUBLIC → honored
    try testing.expectEqual(@as(?Cap, null), leaf.items[1].cap); // GcCap7 ⊄ PUBLIC → rejected (narrowing composed)
}

// ── pointer input in the cell projection (01M93RT8J) ────────────────────────────────────────────
const pointer_mod = @import("../input/pointer.zig");

/// A menu open in `layer` at (10, 5), arranged (what a composited frame does), under a bare root.
fn pointerMenuScene(cm: *ContextMenu, layer: *OverlayLayer, root: *Control, items: []const Item) !Rect {
    const bounds = Size{ .w = 80, .h = 24 };
    layer.bounds = bounds;
    try cm.open(layer, null, 10, 5);
    const r = ContextMenu.rectFor(items, 10, 5, bounds);
    cm.control.arrange(r);
    _ = root;
    return r;
}

fn pressAt(router: *pointer_mod.PointerRouter, scene: pointer_mod.Scene, x: i32, y: i32) pointer_mod.Result {
    var r = router.input(scene, .{ .move = .{ .x = x, .y = y } });
    _ = &r;
    const d = router.input(scene, .{ .down = .{ .x = x, .y = y, .button = .primary } });
    const u = router.input(scene, .{ .up = .{ .x = x, .y = y, .button = .primary } });
    return .{ .hit = u.hit orelse d.hit, .consumed = d.consumed or u.consumed, .hover_changed = d.hover_changed or u.hover_changed };
}

test "ContextMenu pointer: a press+release on a leaf fires it and closes the cascade (01M93RT8J repro)" {
    var root = ContextMenu.init(&.{}); // any inert control as the tree root
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    cm_fired = 0;
    // Row 1 ("Copy") is at interior row index 1 → y = r.y + 1 + 1.
    const res = pressAt(&router, scene, r.x + 2, r.y + 2);
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    try testing.expectEqual(@as(usize, 0), layer.count);
    try testing.expect(res.consumed);
}

fn clickAs(router: *pointer_mod.PointerRouter, scene: pointer_mod.Scene, x: i32, y: i32, b: pointer_mod.Button) pointer_mod.Result {
    _ = router.input(scene, .{ .move = .{ .x = x, .y = y } });
    const d = router.input(scene, .{ .down = .{ .x = x, .y = y, .button = b } });
    const u = router.input(scene, .{ .up = .{ .x = x, .y = y, .button = b } });
    return .{ .hit = u.hit orelse d.hit, .consumed = d.consumed or u.consumed, .hover_changed = d.hover_changed or u.hover_changed };
}

test "ContextMenu pointer (cell): a right-click on a leaf is swallowed by default; right_button_activates makes it fire and close (01M9SY30V)" {
    var root = ContextMenu.init(&.{});
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    cm_fired = 0;
    const res = clickAs(&router, scene, r.x + 2, r.y + 2, .secondary);
    try testing.expect(res.consumed);
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expectEqual(@as(usize, 1), layer.count);
    cm.right_button_activates = true;
    _ = clickAs(&router, scene, r.x + 2, r.y + 2, .secondary);
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 0), layer.count);
}

test "ContextMenu pointer (pixel): a right-click on a leaf is swallowed by default; right_button_activates makes it fire and close (01M9SY30V)" {
    var root = ContextMenu.init(&.{});
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 600, .h = 400 };
    const pm = core.PixelMetrics{};
    const wide = core.LayoutContext{
        .textWidthFn = struct {
            fn tw(_: ?*const anyopaque, str: []const u8) u16 {
                return 8 * unicode.displayWidth(str);
            }
        }.tw,
        .line_height = 16,
        .pixel = &pm,
    };
    var anchor = ContextMenu.init(&items);
    anchor.control.last_ctx = wide;
    try cm.open(&layer, &anchor.control, 40, 30);
    const r = layer.entries[0].rect;
    cm.control.arrange(r);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    const y: i32 = r.y + wide.boxInset() + 16 + 4; // row 1, "Copy"
    cm_fired = 0;
    const res = clickAs(&router, scene, r.x + 12, y, .secondary);
    try testing.expect(res.consumed);
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expectEqual(@as(usize, 1), layer.count);
    cm.right_button_activates = true;
    _ = clickAs(&router, scene, r.x + 12, y, .secondary);
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 0), layer.count);
}

var cm_ctx_under: u32 = 0;
fn underContext(_: *Control, _: core.ContextRequest) bool {
    cm_ctx_under += 1;
    return true;
}

test "ContextMenu pointer: right_button_activates with the browser's contextmenu AFTER the release fires once and reopens nothing (01M9SY30V)" {
    var root = ContextMenu.init(&.{});
    root.control.on_context_request = underContext;
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 80, .h = 30 });
    cm.right_button_activates = true;
    var router = pointer_mod.PointerRouter{ .synth_context = false };
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    cm_fired = 0;
    cm_ctx_under = 0;
    const x = r.x + 2;
    const y = r.y + 2;
    _ = router.input(scene, .{ .move = .{ .x = x, .y = y } });
    _ = router.input(scene, .{ .down = .{ .x = x, .y = y, .button = .secondary } });
    _ = router.input(scene, .{ .up = .{ .x = x, .y = y, .button = .secondary } });
    try testing.expectEqual(@as(usize, 0), layer.count);
    const c = router.input(scene, .{ .context = .{ .x = x, .y = y } });
    try testing.expect(c.consumed);
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(u32, 0), cm_ctx_under);
}

test "ContextMenu pointer: a right-button press on a branch opens it only under right_button_activates (01M9SY30V)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var root = ContextMenu.init(&.{});
    var cm = ContextMenu.init(&branch_items_global);
    var cascade = ContextMenu.Cascade(2){};
    cm.submenu = cascade.hook();
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    try cm.open(&layer, null, 2, 2);
    const r = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    cm.control.arrange(r);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    _ = router.input(scene, .{ .down = .{ .x = r.x + 2, .y = r.y + 1, .button = .secondary } });
    try testing.expectEqual(@as(usize, 1), layer.count);
    _ = router.input(scene, .{ .up = .{ .x = r.x + 2, .y = r.y + 1, .button = .secondary } });
    cm.right_button_activates = true;
    _ = router.input(scene, .{ .down = .{ .x = r.x + 2, .y = r.y + 1, .button = .secondary } });
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expect(cascade.children[0].right_button_activates); // the cascade child inherits the flag
}

test "ContextMenu pointer: a context request on the open menu is consumed, flag or not (01M9SY30V)" {
    var root = ContextMenu.init(&.{});
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    try testing.expect(router.input(scene, .{ .context = .{ .x = r.x + 2, .y = r.y + 2 } }).consumed);
    cm.right_button_activates = true;
    try testing.expect(router.input(scene, .{ .context = .{ .x = r.x + 2, .y = r.y + 2 } }).consumed);
    try testing.expectEqual(@as(usize, 1), layer.count);
    // the browser's `contextmenu` follows the secondary PRESS (Chromium on Linux: before the release) while the menu holds that
    // press's capture; it is consumed then too
    cm.right_button_activates = false;
    _ = router.input(scene, .{ .down = .{ .x = r.x + 2, .y = r.y + 2, .button = .secondary } });
    try testing.expect(router.input(scene, .{ .context = .{ .x = r.x + 2, .y = r.y + 2 } }).consumed);
    _ = router.input(scene, .{ .up = .{ .x = r.x + 2, .y = r.y + 2, .button = .secondary } });
    try testing.expectEqual(@as(usize, 1), layer.count);
}

test "ContextMenu pointer: hover moves the highlight, over a separator it stays" {
    var root = ContextMenu.init(&.{});
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    _ = router.input(scene, .{ .move = .{ .x = r.x + 2, .y = r.y + 2 } });
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    _ = router.input(scene, .{ .move = .{ .x = r.x + 2, .y = r.y + 3 } }); // the separator row
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    _ = router.input(scene, .{ .move = .{ .x = r.x + 2, .y = r.y + 4 } });
    try testing.expectEqual(@as(usize, 3), cm.highlight);
}

test "ContextMenu pointer: a cap-denied leaf fires nothing and the menu stays open; border and separator presses are swallowed" {
    var root = ContextMenu.init(&.{});
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    cm_fired = 0;
    _ = pressAt(&router, scene, r.x + 2, r.y + 4); // "Paste", cap 5, menu holds none
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expectEqual(@as(usize, 1), layer.count);
    cm.invoke_caps = .{ .held = &.{@fromBackingInt(@intCast(5))} };
    _ = pressAt(&router, scene, r.x + 2, r.y + 3); // separator
    _ = pressAt(&router, scene, r.x, r.y + 2); // left border
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expectEqual(@as(usize, 1), layer.count);
    _ = pressAt(&router, scene, r.x + 2, r.y + 4); // now held: fires
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 0), layer.count);
}

test "ContextMenu pointer: a press on a branch opens the cascade; a press on the child's leaf fires it and closes both" {
    const bounds = Size{ .w = 60, .h = 20 };
    var root = ContextMenu.init(&.{});
    var cm = ContextMenu.init(&branch_items_global);
    var cascade = ContextMenu.Cascade(2){};
    cm.submenu = cascade.hook();
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    try cm.open(&layer, null, 2, 2);
    const r = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    cm.control.arrange(r);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    sub_fired = 0;
    _ = pressAt(&router, scene, r.x + 2, r.y + 1); // "Edit", a branch
    try testing.expectEqual(@as(usize, 2), layer.count);
    const child = &cascade.children[0];
    const cr = layer.entries[1].rect;
    child.control.arrange(cr);
    _ = pressAt(&router, scene, cr.x + 2, cr.y + 2); // child row 1 = "Sub2"
    try testing.expectEqual(@as(u32, 1), sub_fired);
    try testing.expectEqual(@as(usize, 1), child.highlight);
    try testing.expectEqual(@as(usize, 0), layer.count);
}

test "ContextMenu pointer: a root leaf firing while a cascade child is open closes the child too (01M93YAKB)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var root = ContextMenu.init(&.{});
    var cm = ContextMenu.init(&branch_items_global);
    var cascade = ContextMenu.Cascade(2){};
    cm.submenu = cascade.hook();
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    try cm.open(&layer, null, 2, 2);
    const r = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    cm.control.arrange(r);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    cm_fired = 0;
    _ = pressAt(&router, scene, r.x + 2, r.y + 1); // "Edit": the child opens
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expect(cascade.open_at[0]);
    _ = pressAt(&router, scene, r.x + 2, r.y + 2); // "View", a leaf of the ROOT, under the open child
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 0), layer.count);
    try testing.expect(!cascade.open_at[0]);
    try testing.expectEqual(@as(?usize, null), layer.keyOwner());
}

test "OverlayLayer dismiss_on_outside: a flagged entry closes on a press that misses every entry, and the press is consumed" {
    var root = ContextMenu.init(&.{});
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const r = try pointerMenuScene(&cm, &layer, &root.control, &items);
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    // Unflagged (the default): the miss changes nothing, the press is not consumed.
    var res = router.input(scene, .{ .down = .{ .x = 0, .y = 0, .button = .primary } });
    _ = router.input(scene, .{ .up = .{ .x = 0, .y = 0, .button = .primary } });
    try testing.expect(!res.consumed);
    try testing.expectEqual(@as(usize, 1), layer.count);
    // A press INSIDE a flagged entry does not dismiss it.
    try testing.expect(layer.setDismissOnOutside(&cm.control, true));
    _ = router.input(scene, .{ .down = .{ .x = r.x + 2, .y = r.y + 3, .button = .primary } }); // separator
    _ = router.input(scene, .{ .up = .{ .x = r.x + 2, .y = r.y + 3, .button = .primary } });
    try testing.expectEqual(@as(usize, 1), layer.count);
    // Flagged: the outside press closes it and is consumed, and nothing fires.
    cm_fired = 0;
    res = router.input(scene, .{ .down = .{ .x = 0, .y = 0, .button = .primary } });
    try testing.expect(res.consumed);
    try testing.expectEqual(@as(usize, 0), layer.count);
    try testing.expectEqual(@as(u32, 0), cm_fired);
}

test "OverlayLayer dismiss_on_outside: only flagged entries close, and a cascade child inherits the root's flag" {
    const bounds = Size{ .w = 60, .h = 20 };
    var root = ContextMenu.init(&.{});
    var plain = ContextMenu.init(&.{});
    var cm = ContextMenu.init(&branch_items_global);
    var cascade = ContextMenu.Cascade(2){};
    cm.submenu = cascade.hook();
    var layer = OverlayLayer{};
    _ = try layer.push(&plain.control, .{ .x = 40, .y = 15, .w = 5, .h = 3 }, null); // unflagged, stays
    layer.bounds = bounds;
    cm.opened_by = .keyboard;
    try cm.open(&layer, null, 2, 2);
    try testing.expect(layer.setDismissOnOutside(&cm.control, true));
    try testing.expect(cm.openFromKeyboard());
    try testing.expect(layer.dismissesOnOutside(&cascade.children[0].control));
    var router = pointer_mod.PointerRouter{};
    const scene = pointer_mod.Scene{ .root = &root.control, .overlay = &layer };
    const res = router.input(scene, .{ .down = .{ .x = 0, .y = 19, .button = .primary } });
    try testing.expect(res.consumed);
    try testing.expectEqual(@as(usize, 1), layer.count);
    try testing.expectEqual(&plain.control, layer.top().?);
}

test "ContextMenu: takes Keystrokes" {
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    try testing.expect(cm.control.on_keystroke != null);
}

test "ContextMenu: Space (text) activates the highlighted leaf" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm_fired = 0;
    try testing.expect(cm.control.keystroke(Keystroke.char(' ')));
    try testing.expectEqual(@as(u32, 1), cm_fired);
}

test "ContextMenu: Ctrl+M is not Enter" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm_fired = 0;
    const ctrl_m = Keystroke.with(.m, .{ .ctrl = true });
    try testing.expect(!cm.control.keystroke(ctrl_m));
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expect(!cm.activated);
}

// ── overlay + menus hardening (01M970B99) ───────────────────────────────────────────────────────

test "ContextMenu.open: reads layer.bounds; null bounds is NoBounds, a second open is AlreadyOpen" {
    var cm = ContextMenu.init(&branch_items_global);
    var layer = OverlayLayer{};
    try testing.expectError(error.NoBounds, cm.open(&layer, null, 1, 1));
    try testing.expectEqual(@as(usize, 0), layer.count);
    layer.bounds = .{ .w = 60, .h = 20 };
    try cm.open(&layer, null, 1, 1);
    try testing.expectEqual(@as(usize, 1), layer.count);
    try testing.expectEqual(ContextMenu.rectFor(&branch_items_global, 1, 1, layer.bounds.?), layer.entries[0].rect);
    try testing.expectError(error.AlreadyOpen, cm.open(&layer, null, 5, 5));
    try testing.expectEqual(@as(usize, 1), layer.count);
    cm.close(); // one close closes it, and it can open again
    try testing.expectEqual(@as(usize, 0), layer.count);
    try cm.open(&layer, null, 5, 5);
    try testing.expectEqual(@as(u16, 5), layer.entries[0].rect.x);
}

test "ContextMenu submenu: a child near the right edge opens on the LEFT of its parent" {
    const bounds = Size{ .w = 60, .h = 20 };
    // The child's unclamped right edge (parent right edge + child width) passes bounds.w, and the parent has
    // room to its left: it flips. `rectFor`'s clamp used to hide the overflow, so it never did.
    const parent = Rect{ .x = 50, .y = 3, .w = 7, .h = 5 };
    const r = ContextMenu.subRectFor(&sub_children_global_items, parent, 0, bounds);
    try testing.expectEqual(@as(u16, 6), r.w);
    try testing.expect(r.x + r.w <= parent.x); // wholly left of the parent
    try testing.expectEqual(@as(u16, 44), r.x);
    // Room on the right: it stays on the right.
    const near = ContextMenu.subRectFor(&sub_children_global_items, .{ .x = 10, .y = 3, .w = 7, .h = 5 }, 0, bounds);
    try testing.expectEqual(@as(u16, 17), near.x);
    // Overflows right but the parent has no room on the left either: the clamp keeps it on the surface.
    const tight = ContextMenu.subRectFor(&sub_children_global_items, .{ .x = 2, .y = 3, .w = 57, .h = 5 }, 0, bounds);
    try testing.expect(tight.x + tight.w <= bounds.w);
}

test "ContextMenu submenu: opening the same child twice leaves ONE entry" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&branch_items_global, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    try testing.expectEqual(@as(usize, 2), layer.count);
    _ = layer.remove(&child_cm.control); // one remove is a whole close
    try testing.expect(!layer.contains(&child_cm.control));
}

const id_children = [_]menu.MenuItem{
    .{ .label = "One", .action = subAction, .id = "one" },
    .{ .label = "Two", .action = subAction, .id = "two" },
};
const id_items = [_]Item{
    .{ .menu_item = .{ .label = "&Edit", .children = &id_children }, .id = "edit" },
};

test "ContextMenu submenu: legacy children rows keep their ids and project invoke" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&id_items);
    var layer = OverlayLayer{};
    const parent_rect = ContextMenu.rectFor(&id_items, 2, 2, bounds);
    _ = try layer.push(&cm.control, parent_rect, null);
    var child_cm: ContextMenu = undefined;
    var child_buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child_cm, &child_buf, &layer, parent_rect, bounds, .{}));
    const kids = child_cm.control.vtable.children(&child_cm.control);
    try testing.expectEqual(@as(usize, 2), kids.len);
    try testing.expectEqualStrings("one", kids[0].id);
    try testing.expectEqualStrings("two", kids[1].id);
    try testing.expectEqual(core.Verb.invoke, kids[0].actions[0].verb);
    var v = semantic.SemanticText{};
    semantic.semanticView(&child_cm.control, .{ .caps = .{}, .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "\"Two\" {invoke}") != null);
}

test "ContextMenu cascade: two roots sharing one Cascade -- closing A's leaf leaves B's submenu" {
    const bounds = Size{ .w = 60, .h = 20 };
    var a = ContextMenu.init(&branch_items_global);
    var b = ContextMenu.init(&branch_items_global);
    var cascade = ContextMenu.Cascade(2){};
    a.submenu = cascade.hook();
    b.submenu = cascade.hook();
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    a.opened_by = .keyboard;
    b.opened_by = .keyboard;
    try a.open(&layer, null, 2, 2);
    try b.open(&layer, null, 30, 2);
    try testing.expect(a.openFromKeyboard()); // children[0] is A's child ...
    try testing.expect(b.openFromKeyboard()); // ... then the shared slot is reused as B's
    const shared = &cascade.children[0];
    try testing.expect(layer.contains(&shared.control));
    try testing.expectEqual(@as(?*ContextMenu, &b), shared.parent_menu);
    try testing.expectEqual(@as(?*ContextMenu, shared), a.open_child); // A's record is stale
    a.closeCascade();
    try testing.expect(!layer.contains(&a.control));
    try testing.expect(layer.contains(&b.control));
    try testing.expect(layer.contains(&shared.control)); // B's submenu survives A's close
}

test "ContextMenu: resetForOpen drops a stale open_child" {
    var cm = ContextMenu.init(&branch_items_global);
    var other = ContextMenu.init(&branch_items_global);
    cm.open_child = &other;
    cm.resetForOpen();
    try testing.expect(cm.open_child == null);
}

test "ContextMenu a11y: an agent's scroll on a branch row opens its submenu (the keyboard Right path)" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global); // Edit (branch), View (leaf), Format (branch, cap 7)
    var cascade = ContextMenu.Cascade(2){};
    cm.submenu = cascade.hook();
    cm.invoke_caps = .{ .held = &.{@fromBackingInt(@intCast(7))} };
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    try cm.open(&layer, null, 2, 2);
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expect(kids[0].actions[0].handler != null);
    try semantic.invokeAction(kids[0], .scroll, .{});
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expect(layer.contains(&cascade.children[0].control));
    // The cap gates the verb, as everywhere: Format needs 7.
    try testing.expectError(error.Denied, semantic.invokeAction(kids[2], .scroll, .{}));
    try semantic.invokeAction(kids[2], .scroll, .{ .held = &.{@fromBackingInt(@intCast(7))} });
    try testing.expectEqual(@as(usize, 2), cm.highlight); // the verb moved the cursor to that row
    try testing.expectEqual(@as(usize, 2), layer.count); // one open child per level: Format replaced Edit
}

test "ContextMenu a11y: an agent's invoke on a leaf row fires it and closes the cascade" {
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&branch_items_global); // Edit (branch), View (leaf), Format (branch, cap 7)
    var layer = OverlayLayer{};
    layer.bounds = bounds;
    try cm.open(&layer, null, 2, 2);
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expect(kids[1].actions[0].handler != null);
    cm_fired = 0;
    try semantic.invokeAction(kids[1], .invoke, .{});
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expectEqual(@as(usize, 1), cm.highlight); // the verb moved the cursor to that row
    try testing.expect(cm.activated);
    try testing.expectEqual(@as(usize, 0), layer.count); // a fired leaf closes the menu
}

test "ContextMenu a11y: an attenuated (null cap) row is shown but projects no verb" {
    const sub = [_]Item{
        .{ .menu_item = .{ .label = "Ok", .action = subAction }, .cap = @fromBackingInt(@intCast(7)) },
        .{ .menu_item = .{ .label = "Forged", .action = subAction }, .cap = @fromBackingInt(@intCast(9)) },
    };
    const top = [_]Item{.{ .menu_item = .{ .label = "&Tools" }, .cap = @fromBackingInt(@intCast(7)), .sub_items = &sub }};
    const bounds = Size{ .w = 60, .h = 20 };
    var cm = ContextMenu.init(&top);
    var layer = OverlayLayer{};
    const pr = ContextMenu.rectFor(&top, 2, 2, bounds);
    _ = try layer.push(&cm.control, pr, null);
    var child: ContextMenu = undefined;
    var buf: [MAX_SUB_ITEMS]Item = undefined;
    try testing.expect(cm.openSubmenu(&child, &buf, &layer, pr, bounds, .{ .held = &.{@fromBackingInt(@intCast(7))} }));
    const kids = child.control.vtable.children(&child.control);
    try testing.expectEqual(@as(usize, 2), kids.len); // still listed
    try testing.expectEqual(@as(usize, 1), kids[0].actions.len);
    try testing.expectEqual(@as(usize, 0), kids[1].actions.len); // the null-cap row offers nothing, even to cap 9's holder
}

test "ContextMenu: a >128-byte label is stripped of its mnemonic markers everywhere it is shown" {
    // 150 bytes of text with a marker up front: past the old 128-byte buffer, whose fallback kept the raw `&`.
    const label_arr = comptime blk: {
        var b: [150]u8 = @splat('x');
        b[0] = '&';
        break :blk b;
    };
    const label: []const u8 = &label_arr;
    var buf: [DISPLAY_BUF]u8 = undefined;
    const text = displayLabel(&buf, label);
    try testing.expectEqual(@as(usize, 149), text.len);
    try testing.expect(std.mem.find(u8, text, "&") == null);
    // Past the display buffer itself: still stripped, cut at the buffer (never raw, never mid-codepoint).
    var huge_arr: [601]u8 = undefined; // 600 bytes of 3-byte codepoints behind one marker
    huge_arr[0] = '&';
    for (0..200) |i| @memcpy(huge_arr[1 + 3 * i ..][0..3], "\u{20AC}");
    const huge: []const u8 = &huge_arr;
    const cut = displayLabel(&buf, huge);
    try testing.expect(cut.len <= DISPLAY_BUF);
    try testing.expect(std.mem.find(u8, cut, "&") == null);
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
    // And the semantic name + the sized rect agree.
    const items = [_]Item{.{ .menu_item = .{ .label = label, .action = cmAction } }};
    var cm = ContextMenu.init(&items);
    const kids = cm.control.vtable.children(&cm.control);
    try testing.expectEqual(@as(usize, 149), kids[0].name.len);
    try testing.expectEqual(@as(u16, 151), ContextMenu.rectFor(&items, 0, 0, .{ .w = 400, .h = 20 }).w);
}

fn inkedRightHalf(items: []const Item) !usize {
    var ps = try PixelSurface.init(testing.allocator, 120, 48);
    defer ps.deinit(testing.allocator);
    var cm = ContextMenu.init(items);
    cm.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 48 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 48 });
    cm.control.paint(&painter, cm.control.rect, &pxt.native_theme);
    const fg = pixel_surface.default_palette[pixel_surface.paletteIndex(.green, false)];
    var n: usize = 0;
    var y: u32 = 0;
    while (y < 48) : (y += 1) {
        var x: u32 = 60;
        while (x < 118) : (x += 1) {
            if (ps.get(x, y) == fg) n += 1;
        }
    }
    return n;
}

test "ContextMenu pixel paint: a branch row draws an arrow at its right edge, a leaf row does not" {
    const sub = [_]menu.MenuItem{.{ .label = "s", .action = subAction }};
    const as_branch = [_]Item{
        .{ .menu_item = .{ .label = "A", .action = cmAction } },
        .{ .menu_item = .{ .label = "B", .children = &sub } },
    };
    const as_leaf = [_]Item{
        .{ .menu_item = .{ .label = "A", .action = cmAction } },
        .{ .menu_item = .{ .label = "B", .action = cmAction } },
    };
    try testing.expectEqual(@as(usize, 0), try inkedRightHalf(&as_leaf)); // the labels sit well left of x=60
    try testing.expect(try inkedRightHalf(&as_branch) > 0);
}

test "ContextMenu: paint, hit-test and stub rects share one row pitch when the layout line height is not the painter's (01M9V1JDS)" {
    const ga = @import("../render/glyph_atlas.zig");
    var at = ga.test_atlas;
    at.line_height = 12; // an atlas taller than the painter's 8px font
    var actx = pixel_surface.AtlasContext{ .atlas = &at };
    var lctx = pixel_surface.atlasLayoutContext(&at, &actx);
    const pm = core.PixelMetrics{};
    lctx.pixel = &pm;
    const items = sampleItems(); // Cut, Copy, ---, Paste
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 200, .h = 120 };
    var anchor = ContextMenu.init(&items);
    anchor.control.last_ctx = lctx;
    try cm.open(&layer, &anchor.control, 10, 10);
    cm.control.rect = layer.entries[0].rect;
    const mr = cm.control.rect;
    const accent = pxt.rgbaOf(.yellow, true);
    const rows = [_]usize{ 0, 1, 3 };
    for (rows) |row| {
        cm.highlight = row;
        var ps = try PixelSurface.init(testing.allocator, 200, 120);
        defer ps.deinit(testing.allocator);
        var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 120 });
        cm.control.paint(&painter, mr, &pxt.native_theme);
        // the painted highlight band, down the column just inside the left frame
        const x: u32 = mr.x + 2 * pm.fieldInset();
        var top: ?u32 = null;
        var bot: u32 = 0;
        var y: u32 = mr.y;
        while (y < mr.y + mr.h) : (y += 1) {
            if (ps.get(x, y) == accent) {
                if (top == null) top = y;
                bot = y + 1;
            }
        }
        const t = top orelse return error.NoBandPainted;
        // hit-test: both edges of the band land on the row
        try testing.expectEqual(@as(?usize, row), cm.rowAt(@as(i32, @intCast(x)) - mr.x, @as(i32, @intCast(t)) - mr.y));
        try testing.expectEqual(@as(?usize, row), cm.rowAt(@as(i32, @intCast(x)) - mr.x, @as(i32, @intCast(bot)) - 1 - mr.y));
        // the semantic stub for the same row
        const kids = cm.control.vtable.children(&cm.control);
        const k = kids[if (row == 3) 2 else row];
        try testing.expectEqual(@as(u16, @intCast(t)), k.rect.y);
        try testing.expectEqual(@as(u16, @intCast(bot - t)), k.rect.h);
    }
}

test "ContextMenu: a partially fitting last band (the menu clipped by layer.bounds) is not a row: rowAt is null and no row paints there (01M9V1JDS)" {
    const pm = core.PixelMetrics{};
    const lctx = core.LayoutContext{
        .textWidthFn = struct {
            fn tw(_: ?*const anyopaque, str: []const u8) u16 {
                return 8 * unicode.displayWidth(str);
            }
        }.tw,
        .line_height = 16,
        .pixel = &pm,
    };
    const items = sampleItems(); // Cut, Copy, ---, Paste
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const inset: u16 = lctx.boxInset();
    // three whole bands and half of the fourth
    layer.bounds = .{ .w = 200, .h = 2 * inset + 3 * 16 + 8 };
    var anchor = ContextMenu.init(&items);
    anchor.control.last_ctx = lctx;
    try cm.open(&layer, &anchor.control, 10, 0);
    const mr = layer.entries[0].rect;
    cm.control.arrange(mr);
    try testing.expect(mr.h < 2 * inset + 4 * 16); // clipped: the Paste band does not fit
    const lx: i32 = 12;
    const last_top: i32 = inset + 3 * 16;
    try testing.expectEqual(@as(?usize, null), cm.rowAt(lx, last_top + 2));
    try testing.expectEqual(@as(?usize, null), cm.rowAt(lx, last_top + 7));
    try testing.expectEqual(@as(?usize, 1), cm.rowAt(lx, inset + 16 + 2)); // whole bands still hit
    // paint: highlighting the partial row paints no accent band at all
    cm.highlight = 3;
    var ps = try PixelSurface.init(testing.allocator, 200, 120);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 120 });
    cm.control.paint(&painter, mr, &pxt.native_theme);
    const accent = pxt.rgbaOf(.yellow, true);
    var y: u32 = mr.y;
    while (y < @as(u32, mr.y) + mr.h) : (y += 1) {
        var x: u32 = mr.x;
        while (x < @as(u32, mr.x) + mr.w) : (x += 1) try testing.expect(ps.get(x, y) != accent);
    }
}
