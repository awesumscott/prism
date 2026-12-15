//! The native projection's overlay reconcile — its platform-free half (rendering-projections.md §3a).
//!
//! §3a's chosen shape is "the native host RECONCILES `tree.overlay` into owned native surfaces, one per
//! entry, each realized by the richest native primitive for its kind". Two halves fall out of that: a
//! DECISION half (which entry becomes which kind of surface, which entry is subsumed into another's OS
//! object, which surface must open or close this tick, whether a surface takes activation) and a CALL
//! half (`TrackPopupMenuEx`, `CreateWindowExW`, `ShowWindow`). §3a's forces name why they are split:
//! "Native has no host-testable gate beyond the cross-build, so logic that can live in model code
//! should." Everything here is the decision half — pure `*Control`/`OverlayLayer` reasoning, no extern,
//! no `@compileError` guard — so `zig build test` runs its assertions on ANY host, exactly like
//! `win32_theme.zig` / `win32_coords.zig`. `win32.zig` owns the USER32 calls and asks this module what
//! to do.
//!
//! The one rule that is easy to get subtly wrong, and the reason this is a named module rather than a
//! few private helpers: **cascade-child subsumption is by LINEAGE recorded at open, never by stack
//! position** (§3a item 2). A `ContextMenu` opened as a submenu records `parent_menu` at open
//! (`ContextMenu.openSubmenu`) — a model fact. Stack position is the tempting shortcut ("the entry under
//! me is my parent") and it is wrong the moment anything else pushes between a parent and its child: a
//! tooltip over an open menu, a re-entrant push from a tick, a host's own flyout. Lineage answers
//! correctly under every one of those.

const std = @import("std");
const prism = @import("prism");
const realize_plan = @import("win32_realize.zig");
const w32 = @import("win32_consts.zig");

const Control = prism.Control;
const OverlayLayer = prism.OverlayLayer;
const ContextMenu = prism.ContextMenu;

/// How one overlay entry is realized as a native surface (§3a item 2 — "realization by kind", the main
/// tree's own rule: a mapped control gets its OS primitive, anything else its cell render in an
/// owner-draw surface).
pub const Realization = enum {
    /// `.context_menu` → `TrackPopupMenuEx`, the whole `sub_items` cascade as ONE OS object.
    os_menu,
    /// `.completion_list` → the shared shell hosting a native LISTBOX, non-activating.
    completion_shell,
    /// `.tooltip` → the shared tracking tooltip, non-activating.
    tooltip,
    /// `.flyout_popup` and everything else → the shared owned `WS_POPUP` shell, the entry realized into
    /// it by the main tree's realize rule (native HWNDs for mapped leaves, an owner-draw DIB otherwise).
    shell,
    /// A cascade child of a `ContextMenu` that is ITSELF an entry of this layer: the parent's OS menu
    /// object already contains this level (the eager `sub_items` build), so the child gets NO surface of
    /// its own. Never a second `TrackPopupMenuEx`.
    subsumed,
};

/// The concrete `*ContextMenu` behind `c`, or null when `c` is not one. The generic widget descriptor does not carry a
/// menu's `items`/`parent_menu`, so a consumer that needs them reads the concrete struct, through `ContextMenu.fromControl`
/// (a vtable check: any control, a host's included, can report `.context_menu`, and a cast keyed on that kind is UB for it).
pub fn contextMenuOf(c: *Control) ?*ContextMenu {
    return ContextMenu.fromControl(c);
}

/// The `TrackPopupMenuEx` flags for `cm`'s OS menu: `TPM_RETURNCMD`, plus `TPM_RIGHTBUTTON` only when the menu opts in with
/// `right_button_activates` (without it the OS ignores a right-click on an item, as the portable menu does) (01M9SY30V).
pub fn trackPopupFlags(cm: *const ContextMenu) u32 {
    return w32.TPM_RETURNCMD | if (cm.right_button_activates) w32.TPM_RIGHTBUTTON else 0;
}

/// Does `cm`'s OS menu open with its first item highlighted? Only a menu opened from the keyboard (`opened_by`, set by
/// `ContextMenu.openFor` from a Shift+F10 / Menu key request): `TrackPopupMenuEx` opens with nothing highlighted, which is what
/// a pointer-opened menu keeps (01M9VAYHQ). The host realizes it by posting one VK_DOWN to the owner just before the modal
/// call, which the menu loop takes as its own first Down (no owner-draw, the native menu is kept).
pub fn preselectsFirstItem(cm: *const ContextMenu) bool {
    return cm.opened_by == .keyboard;
}

/// Is `cm` a cascade child of a menu THIS layer already holds — i.e. does some ancestor along its
/// `parent_menu` chain sit in the layer? That ancestor's OS menu object already contains this level, so
/// `cm` is realized as part of it and never as a surface of its own (§3a item 2).
///
/// LINEAGE, NOT STACK POSITION. `parent_menu` is written by `ContextMenu.openSubmenu` at the moment the
/// child opens and is not affected by anything pushed onto the layer afterwards. Walking it is therefore
/// correct under re-entrancy — a tooltip pushed between a parent menu and its child, a second root menu
/// opened from a tick — where "the entry below me in the stack" is not.
///
/// The walk is bounded by `prism.MAX_OVERLAYS`-ish depth in practice, but a malformed cycle (a menu made its
/// own ancestor by a host writing `parent_menu` by hand) would spin, so it is hard-bounded.
pub fn hasLayerAncestor(layer: *const OverlayLayer, cm: *const ContextMenu) bool {
    var p = cm.parent_menu;
    var guard: usize = 0;
    while (p) |parent| : (p = parent.parent_menu) {
        guard += 1;
        if (guard > MAX_LINEAGE_DEPTH) return false;
        if (layer.contains(&parent.control)) return true;
    }
    return false;
}

/// Hard bound on the `parent_menu` walk — deeper than any real cascade (`prism.MAX_OVERLAYS`), so it only
/// ever trips on a malformed cycle, which it turns into "not subsumed" instead of a hang.
pub const MAX_LINEAGE_DEPTH: usize = 64;

comptime {
    std.debug.assert(MAX_LINEAGE_DEPTH > prism.MAX_OVERLAYS);
}

/// How `control` is realized AS AN ENTRY OF `layer` (the caller has already established it is one).
/// The reconcile asks by control, both when walking the layer and when checking a surface it already holds.
pub fn realizationOf(layer: *const OverlayLayer, control: *Control) Realization {
    if (contextMenuOf(control)) |cm| {
        if (hasLayerAncestor(layer, cm)) return .subsumed;
        return .os_menu;
    }
    const wgt = control.nativeWidget() orelse return .shell;
    return switch (wgt.kind()) {
        .completion_list => .completion_shell,
        .tooltip => .tooltip,
        else => .shell,
    };
}

/// The realization `control` STILL wants, or null when it wants no surface at all — either because it
/// left the layer (a model close, a view close the reconcile already folded back) or because it became
/// a subsumed cascade child. This is the "close it" test the reconcile runs over the surfaces it holds;
/// `realizationOf` is the "open it" test it runs over the layer's entries.
pub fn desiredRealization(layer: *const OverlayLayer, control: *Control) ?Realization {
    if (!layer.contains(control)) return null;
    const r = realizationOf(layer, control);
    return if (r == .subsumed) null else r;
}

/// Widget kinds that hold their OWN native keyboard focus (§3's focus partition: a realized child widget
/// keeps OS focus/traversal and never bubbles WM_CHAR to its top level). A surface containing one of
/// these must ACTIVATE, or the OS has no window to give that focus to.
fn isNativeFocusTarget(kind: prism.WidgetKind) bool {
    return switch (kind) {
        .edit,
        .textarea,
        .button,
        .checkbox,
        .radio,
        .combo,
        .listbox,
        .slider,
        .numericupdown,
        .tab,
        .tree,
        .table,
        .toolbar,
        .scrollbar,
        .scrollviewer,
        => true,
        // Non-interactive leaves and the owned-surface kinds (which never realize as a WS_CHILD widget
        // at all — win32.zig's `realize` returns before them).
        .label,
        .progress,
        .group,
        .statusbar,
        .rebar,
        // Prism-drawn here (`win32_realize.realizes`): an island paints them, no native window takes focus.
        .calendar,
        .datepicker,
        .timepicker,
        .separator,
        .context_menu,
        .flyout_popup,
        .completion_list,
        .tooltip,
        => false,
    };
}

/// Does the surface hosting `c` realize a control that will be a native focus target? The walk is `Window.realize`'s own:
/// `realize_plan.childrenToRealize` (an owner-draw island's subtree is painted into one window and never realizes a
/// child, so `Popup(Card(Button))` hosts nothing to focus). `c` is the entry's control; a `Popup` entry realizes its
/// wrapped child (`showEntryShell`), so that one root descends through `children()`.
pub fn hostsNativeFocusTarget(c: *Control) bool {
    if (c.nativeWidget()) |wgt| {
        const kind = wgt.kind();
        if (isNativeFocusTarget(kind)) return true;
        if (kind == .flyout_popup) {
            for (c.vtable.children(c)) |k| if (hostsNativeFocusTarget(k)) return true;
            return false;
        }
    }
    for (realize_plan.childrenToRealize(c)) |k| if (hostsNativeFocusTarget(k)) return true;
    return false;
}

/// Does the surface realizing this entry take ACTIVATION (§3a item 3, "activation follows the model's
/// key authority")?
///
/// Only a surface holding native focus targets does — then the OS's focus IS the key authority inside it
/// (§3's partition). Everything else stays non-activating (`WS_EX_NOACTIVATE` / `MA_NOACTIVATE`), which
/// is what keeps the ONE key rule intact: a key-transparent entry (a Tooltip, the Repl's CompletionPopup)
/// never becomes a second key authority beside the model's, and an owner-draw entry with its own `on_keystroke`
/// is reached through the top-level window's `routeKey`, not through a focus the OS handed its shell.
///
/// The rejected shape is exactly the inverse (§3a "Rejected": an activating CompletionPopup shell) —
/// it made the LISTBOX a second key authority beside `Repl.onKeystroke`, so Escape and Enter bypassed the
/// model and needed message-pump intercepts to patch back.
pub fn surfaceActivates(layer: *const OverlayLayer, control: *Control) bool {
    return switch (realizationOf(layer, control)) {
        // The OS menu owns the keyboard for its modal lifetime; the shell question doesn't arise.
        .os_menu, .subsumed => false,
        .completion_shell, .tooltip => false,
        .shell => hostsNativeFocusTarget(control),
    };
}

// ── tests (host) ────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

/// Test-only: how the entry at stack index `i` is realized (null out of range).
fn realizationAt(layer: *const OverlayLayer, i: usize) ?Realization {
    if (i >= layer.count) return null;
    return realizationOf(layer, layer.entries[i].control);
}

/// Test-only: the stack index of `control`, so a test can SHOW that a subsumption verdict survived a
/// stack reshuffle rather than asserting the reshuffle happened by construction.
fn indexOf(layer: *const OverlayLayer, control: *const Control) ?usize {
    for (layer.entries[0..layer.count], 0..) |e, i| if (e.control == control) return i;
    return null;
}

test "preselectsFirstItem: a keyboard-opened OS menu starts on its first item, a pointer-opened one on none (01M9VAYHQ)" {
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "A" } }};
    var cm = ContextMenu.init(&items);
    try std.testing.expect(!preselectsFirstItem(&cm));
    cm.opened_by = .keyboard;
    try std.testing.expect(preselectsFirstItem(&cm));
}

test "trackPopupFlags: TPM_RIGHTBUTTON follows right_button_activates (01M9SY30V)" {
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "A" } }};
    var cm = ContextMenu.init(&items);
    try std.testing.expectEqual(w32.TPM_RETURNCMD, trackPopupFlags(&cm));
    cm.right_button_activates = true;
    try std.testing.expectEqual(w32.TPM_RETURNCMD | w32.TPM_RIGHTBUTTON, trackPopupFlags(&cm));
}

test "realizationOf: each entry kind maps to its native primitive" {
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Cut" } }};
    var cm = prism.ContextMenu.init(&items);
    const candidates = [_][]const u8{"alpha"};
    var cp = prism.CompletionPopup.init(&candidates);
    var tip = prism.Tooltip.init("hi");
    var body = prism.TextBlock.init("body");
    var flyout = prism.Popup.init(&body.control);

    var layer = OverlayLayer{};
    _ = try layer.push(&cm.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    _ = try layer.push(&cp.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    _ = try layer.push(&tip.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    _ = try layer.push(&flyout.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);

    try testing.expectEqual(Realization.os_menu, realizationAt(&layer, 0).?);
    try testing.expectEqual(Realization.completion_shell, realizationAt(&layer, 1).?);
    try testing.expectEqual(Realization.tooltip, realizationAt(&layer, 2).?);
    try testing.expectEqual(Realization.shell, realizationAt(&layer, 3).?);
    try testing.expectEqual(@as(?Realization, null), realizationAt(&layer, 4));
}

test "a control with no widget descriptor at all realizes into the shell (the main tree's realize rule)" {
    // A bare TextBlock pushed straight into the layer (`prism_tree_overlay_push`'s shape): no OS
    // primitive claims it, so it is the owner-draw shell, never dropped.
    var tb = prism.TextBlock.init("floating");
    var layer = OverlayLayer{};
    _ = try layer.push(&tb.control, .{ .x = 1, .y = 1, .w = 9, .h = 1 }, null);
    try testing.expectEqual(Realization.shell, realizationAt(&layer, 0).?);
}

test "cascade-child subsumption is by LINEAGE, not stack position (§3a item 2)" {
    const sub = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Deep" } }};
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Branch" }, .sub_items = &sub }};
    var root = prism.ContextMenu.init(&items);
    var child: prism.ContextMenu = undefined;
    var child_buf: [prism.CTX_MAX_SUB_ITEMS]prism.ContextMenuItem = undefined;

    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 20 };
    try root.openFor(&layer, null, .{ .x = 0, .y = 0, .source = .keyboard });
    try testing.expect(root.openSubmenu(&child, &child_buf, &layer, root.control.rect, .{ .w = 40, .h = 20 }, .{}));

    // The child is subsumed into its parent's ONE OS menu object; the root is its own surface.
    try testing.expectEqual(Realization.os_menu, realizationOf(&layer, &root.control));
    try testing.expectEqual(Realization.subsumed, realizationOf(&layer, &child.control));
    try testing.expectEqual(@as(?Realization, null), desiredRealization(&layer, &child.control));

    // THE POSITION SHORTCUT WOULD NOW BE WRONG: push a tooltip BETWEEN parent and child by removing and
    // re-pushing the child above it. The child is no longer adjacent to its parent in the stack, and it
    // is still subsumed, because lineage did not move.
    var tip = prism.Tooltip.init("over the menu");
    try testing.expect(layer.remove(&child.control));
    _ = try layer.push(&tip.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    _ = try layer.push(&child.control, .{ .x = 5, .y = 1, .w = 6, .h = 3 }, &root.control);
    try testing.expectEqual(@as(usize, 1), indexOf(&layer, &tip.control).?);
    try testing.expectEqual(@as(usize, 2), indexOf(&layer, &child.control).?);
    try testing.expectEqual(Realization.subsumed, realizationOf(&layer, &child.control));

    // And a child whose PARENT has left the layer is no longer subsumed by it: it becomes its own OS
    // menu (nothing is left to contain it), which is also what keeps a surface from outliving its root.
    try testing.expect(layer.remove(&root.control));
    try testing.expectEqual(Realization.os_menu, realizationOf(&layer, &child.control));
}

test "subsumption walks the WHOLE lineage: a grandchild of a layer-held root is subsumed too" {
    const leaf = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Leaf" } }};
    const mid = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Mid" }, .sub_items = &leaf }};
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "Top" }, .sub_items = &mid }};
    var root = prism.ContextMenu.init(&items);
    var c1: prism.ContextMenu = undefined;
    var c2: prism.ContextMenu = undefined;
    var b1: [prism.CTX_MAX_SUB_ITEMS]prism.ContextMenuItem = undefined;
    var b2: [prism.CTX_MAX_SUB_ITEMS]prism.ContextMenuItem = undefined;
    const bounds = prism.Size{ .w = 60, .h = 20 };

    var layer = OverlayLayer{};
    layer.bounds = bounds;
    try root.openFor(&layer, null, .{ .x = 0, .y = 0, .source = .keyboard });
    try testing.expect(root.openSubmenu(&c1, &b1, &layer, root.control.rect, bounds, .{}));
    try testing.expect(c1.openSubmenu(&c2, &b2, &layer, c1.control.rect, bounds, .{}));
    try testing.expectEqual(Realization.subsumed, realizationOf(&layer, &c2.control));

    // Drop the MIDDLE level only: the grandchild's lineage still reaches the root, which is still held.
    try testing.expect(layer.remove(&c1.control));
    try testing.expectEqual(Realization.subsumed, realizationOf(&layer, &c2.control));
}

test "a root ContextMenu pushed beside another root is its OWN OS menu (no lineage between them)" {
    const a_items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "A" } }};
    const b_items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "B" } }};
    var a = prism.ContextMenu.init(&a_items);
    var b = prism.ContextMenu.init(&b_items);
    var layer = OverlayLayer{};
    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    _ = try layer.push(&b.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    try testing.expectEqual(Realization.os_menu, realizationOf(&layer, &a.control));
    try testing.expectEqual(Realization.os_menu, realizationOf(&layer, &b.control));
}

test "hasLayerAncestor: a parent_menu CYCLE is bounded, never a hang" {
    const items = [_]prism.ContextMenuItem{.{ .menu_item = .{ .label = "x" } }};
    var a = prism.ContextMenu.init(&items);
    var b = prism.ContextMenu.init(&items);
    a.parent_menu = &b;
    b.parent_menu = &a; // malformed: only a host writing the field by hand can build this
    var layer = OverlayLayer{};
    _ = try layer.push(&a.control, .{ .x = 0, .y = 0, .w = 2, .h = 2 }, null);
    // `a` IS in the layer and is `b`'s parent, so `b` is genuinely subsumed — found before the bound.
    try testing.expect(hasLayerAncestor(&layer, &b));
    // With nothing in the layer the walk terminates on the bound instead of spinning.
    layer.clear();
    try testing.expect(!hasLayerAncestor(&layer, &b));
}

test "desiredRealization: an entry that left the layer wants no surface (the reconcile's close test)" {
    var tip = prism.Tooltip.init("t");
    var layer = OverlayLayer{};
    _ = try layer.push(&tip.control, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null);
    try testing.expectEqual(Realization.tooltip, desiredRealization(&layer, &tip.control).?);
    _ = layer.pop();
    try testing.expectEqual(@as(?Realization, null), desiredRealization(&layer, &tip.control));
}

test "surfaceActivates: only a shell holding native focus targets takes activation (§3a item 3)" {
    // A flyout wrapping a Button: the button is a real HWND with its own OS focus ⇒ the shell activates.
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke }});
    var with_focus = prism.Popup.init(&btn.control);
    // A flyout wrapping a TextBlock: nothing inside can hold OS focus ⇒ non-activating.
    var label = prism.TextBlock.init("just text");
    var no_focus = prism.Popup.init(&label.control);
    const candidates = [_][]const u8{"alpha"};
    var cp = prism.CompletionPopup.init(&candidates);
    var tip = prism.Tooltip.init("t");

    var layer = OverlayLayer{};
    _ = try layer.push(&with_focus.control, .{ .x = 0, .y = 0, .w = 8, .h = 3 }, null);
    _ = try layer.push(&no_focus.control, .{ .x = 0, .y = 0, .w = 8, .h = 3 }, null);
    _ = try layer.push(&cp.control, .{ .x = 0, .y = 0, .w = 8, .h = 3 }, null);
    _ = try layer.push(&tip.control, .{ .x = 0, .y = 0, .w = 8, .h = 3 }, null);

    try testing.expect(surfaceActivates(&layer, &with_focus.control));
    try testing.expect(!surfaceActivates(&layer, &no_focus.control));
    // A completion shell is non-activating BY REALIZATION and never by inspection. Its LISTBOX is a real
    // native focus target, but the backend creates it — it is not in the model subtree at all — so an
    // implementation that reasoned "it holds a focus target, therefore activate" (the rejected
    // "activating CompletionPopup shell", which needed message-pump Escape/Enter intercepts to claw the
    // keys back from the OS) would be a hardcoded `true` here. That is what this row is red against.
    try testing.expect(!surfaceActivates(&layer, &cp.control));
    try testing.expect(!surfaceActivates(&layer, &tip.control));
}

test "surfaceActivates: Popup(Card(Button)) does not activate, the Card is an island that realizes no Button (01M970B8HX item 7)" {
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke }});
    var card = prism.Card.init("c", &btn.control);
    var flyout = prism.Popup.init(&card.control);
    var layer = OverlayLayer{};
    _ = try layer.push(&flyout.control, .{ .x = 0, .y = 0, .w = 8, .h = 3 }, null);
    try testing.expect(!surfaceActivates(&layer, &flyout.control));
    // A Button directly under a GroupBox (a native container) still activates it.
    var gb = prism.GroupBox.init("g", &btn.control);
    var flyout2 = prism.Popup.init(&gb.control);
    _ = try layer.push(&flyout2.control, .{ .x = 0, .y = 0, .w = 8, .h = 3 }, null);
    try testing.expect(surfaceActivates(&layer, &flyout2.control));
}

test "hostsNativeFocusTarget: finds a focusable leaf at depth, and reports none for a pure-text subtree" {
    var edit = prism.TextInput.init();
    var inner = prism.StackPanel.init(&.{&edit.control});
    var outer_kids = [_]*Control{&inner.control};
    var outer = prism.StackPanel.init(&outer_kids);
    try testing.expect(hostsNativeFocusTarget(&outer.control));

    var t1 = prism.TextBlock.init("a");
    var t2 = prism.TextBlock.init("b");
    var text_kids = [_]*Control{ &t1.control, &t2.control };
    var text_only = prism.StackPanel.init(&text_kids);
    try testing.expect(!hostsNativeFocusTarget(&text_only.control));
}
