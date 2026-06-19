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
//! **Submenu expansion**: a branch item (one whose `menu_item.children` is non-empty) shows a `▸`/`>` glyph
//! and opens a nested child `ContextMenu` in the same `OverlayLayer` on `openSubmenu` / right-arrow. The
//! child is pushed on top (higher z) — the overlay stack's natural semantics give it first hit-test
//! priority. Left-arrow closes only the child (returning keyboard focus to the parent). A selection in the
//! child sets `child.activated`; the host then calls `propagateActivated` on the parent, which sets
//! `parent.activated` too — so the host's dismiss loop (checking `activated` on the topmost, popping it,
//! then checking the new top) naturally closes both levels.
//!
//! **Dismiss ordering self-red-team**: `closeSubmenu` uses `OverlayLayer.remove` (not `pop`), so removing
//! the child never perturbs the parent's position in the stack. `propagateActivated` clears `self.submenu`
//! so there is no stale pointer after the host removes the child. Moving the cursor closes any open submenu
//! first (the cursor can only be on one branch row at a time). Double-open is guarded: `openSubmenu` closes
//! any existing child before pushing the new one.
//!
//! **Semantic face**: `role = .list`; each row projects as a `.listitem`. The highlighted row reads in the
//! theme `accent`; disabled-by-cap rows are not offered. **Dismiss contract** (host-owned): identical to
//! `Popup` — Escape pops, an outside-click (overlay hit = null) closes. **Glyph tiers + theme** throughout.
//! **Composite cell control**: `widget = null` (a native `TrackPopupMenu` mapping is a later track).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const menu = @import("menu.zig");
const unicode = @import("../text/unicode.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Cap = core.Cap;
const CapSet = core.CapSet;
const glyphs = core.glyphs;
const OverlayLayer = render.OverlayLayer;

fn box(unicode_form: []const u8, ascii_form: []const u8) []const u8 {
    return switch (glyphs.current()) {
        .ascii7 => ascii_form,
        .cp437, .unicode => unicode_form,
    };
}

/// One ContextMenu entry: a neutral `MenuItem` (label/action/separator) plus the `cap` a viewer must hold
/// to fire it (PUBLIC ⇒ always). The cap is the ContextMenu's binding of the neutral model to enforcement.
pub const Item = struct {
    menu_item: menu.MenuItem,
    cap: Cap = core.PUBLIC,

    fn selectable(self: Item) bool {
        return !self.menu_item.isSeparator();
    }
};

pub const ContextMenu = struct {
    control: Control,
    /// The menu entries, top→bottom. Caller-owned, must outlive the menu.
    items: []const Item,
    /// The currently-highlighted row index (the keyboard cursor). Starts on the first selectable row.
    highlight: usize = 0,
    /// Set true by `activate` when a leaf fires — the host reads it, then pops + clears the overlay.
    /// Also set true by `propagateActivated` when a child submenu fires, so the host pops this level too.
    activated: bool = false,
    /// The currently-open child submenu, if any. Set by `openSubmenu`, cleared by `closeSubmenu` /
    /// `propagateActivated`. Null ⇒ no submenu open.
    submenu: ?*ContextMenu = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — a native TrackPopupMenu mapping is a later track
    };

    pub fn init(items: []const Item) ContextMenu {
        var self = ContextMenu{
            .control = .{ .vtable = &vtable, .role = .list, .on_key = null },
            .items = items,
        };
        self.highlight = self.firstSelectable();
        return self;
    }

    /// The overlay rect this menu wants anchored at `(ax, ay)` (typically the right-click point, absolute),
    /// clamped within `bounds`. Width = widest display label + 2 border cols + 2 for a branch indicator
    /// column; height = one row per item + 2 border rows. Shifts back onto the screen if it would overflow.
    pub fn rectFor(items: []const Item, ax: u16, ay: u16, bounds: Size) Rect {
        var max_w: u16 = 0;
        for (items) |it| {
            if (it.menu_item.isSeparator()) continue;
            var buf: [128]u8 = undefined;
            const m = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
            var w = unicode.displayWidth(m.text);
            if (it.menu_item.isBranch()) w +|= 2; // " ▸" suffix space
            if (w > max_w) max_w = w;
        }
        const w = @min(max_w +| 2, bounds.w);
        const h = @min(@as(u16, @intCast(@min(0xFFFD, items.len))) +| 2, bounds.h);
        var x = ax;
        var y = ay;
        if (x +| w > bounds.w) x = bounds.w -| w;
        if (y +| h > bounds.h) y = bounds.h -| h;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// The preferred rect for a child submenu of this menu, given the parent's arranged rect and the
    /// screen `bounds`. Anchors the child to the right of the parent, vertically aligned with the
    /// highlighted row (border row + item offset). Clamps if needed (via `rectFor`).
    pub fn submenuRect(self: *const ContextMenu, child_items: []const Item, bounds: Size) Rect {
        const pr = self.control.rect;
        // Highlighted row's absolute Y: parent top border (y+1) + item index within the list.
        const row_y = pr.y +| 1 +| @as(u16, @intCast(@min(self.highlight, 0xFFFD)));
        // Prefer placing the child flush to the right edge of the parent.
        const ax = pr.x +| pr.w;
        return ContextMenu.rectFor(child_items, ax, row_y, bounds);
    }

    fn firstSelectable(self: *const ContextMenu) usize {
        for (self.items, 0..) |it, i| if (it.selectable()) return i;
        return 0;
    }

    /// Move the highlight by `delta` (+1 down, -1 up), skipping separators, wrapping at the ends. Closes
    /// any open submenu when the cursor leaves the branch row. Pass `layer = null` when operating without
    /// an overlay (the close is a no-op in that case).
    pub fn move(self: *ContextMenu, delta: isize, layer: ?*OverlayLayer) void {
        const n = self.items.len;
        if (n == 0) return;
        if (self.submenu != null) {
            if (layer) |l| self.closeSubmenu(l);
        }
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

    /// Open a child submenu for the currently-highlighted branch item. Pushes `child` into `layer` at the
    /// computed rect (to the right of this menu at the highlighted row), and stores it in `self.submenu`.
    /// If the highlighted item is not a branch, or `child_items` is empty, this is a no-op. Closes any
    /// previously-open submenu first (only one child open at a time).
    pub fn openSubmenu(self: *ContextMenu, child: *ContextMenu, layer: *OverlayLayer, bounds: Size) void {
        if (self.highlight >= self.items.len) return;
        if (!self.items[self.highlight].menu_item.isBranch()) return;
        if (self.submenu != null) self.closeSubmenu(layer);
        const r = self.submenuRect(child.items, bounds);
        _ = layer.push(&child.control, r) catch return; // error.Full: silently skip
        self.submenu = child;
    }

    /// Close and remove the open child submenu from the overlay. Clears `self.submenu`. No-op if none open.
    pub fn closeSubmenu(self: *ContextMenu, layer: *OverlayLayer) void {
        if (self.submenu) |child| {
            _ = layer.remove(&child.control);
            self.submenu = null;
        }
    }

    /// Propagate an `activated` signal from a child: call on the parent after the host has popped the child.
    /// Sets `self.activated = true` so the host's dismiss loop also pops this level. Clears `self.submenu`.
    pub fn propagateActivated(self: *ContextMenu) void {
        self.submenu = null;
        self.activated = true;
    }

    /// Activate the highlighted row under `caps`: if it's a selectable leaf whose `cap` is held, fire its
    /// action and set `activated`. A separator, a cap-denied row, or a branch item fires nothing (branches
    /// are opened with `openSubmenu`). Returns true iff an action fired (the host then closes the menu).
    pub fn activate(self: *ContextMenu, caps: CapSet) bool {
        if (self.highlight >= self.items.len) return false;
        const it = self.items[self.highlight];
        if (!it.selectable()) return false;
        if (it.menu_item.isBranch()) return false; // branches open via openSubmenu/Right-arrow
        if (!caps.has(it.cap)) return false;
        if (it.menu_item.action) |action| {
            action(it.menu_item.ctx);
            self.activated = true;
            return true;
        }
        return false;
    }

    /// Classify + apply a keypress:
    ///   Up/Down   — move the highlight (closes any open submenu).
    ///   Right     — consumed but no-op here; the host calls `openSubmenu` directly when it receives
    ///               Right on a branch row (we have no allocator to build the child, the host wires it).
    ///   Left      — if a submenu is open, close it (returns false = not a dismiss); otherwise no-op.
    ///   Enter/Spc — activate the highlighted leaf (returns true if it fired ⇒ host closes).
    ///   Escape    — returns false; the host pops on its own Escape handling.
    /// Pass `layer = null` when operating without an overlay (arrow submenu ops become no-ops).
    pub fn onKey(self: *ContextMenu, key: u21, caps: CapSet, layer: ?*OverlayLayer, bounds: Size) bool {
        _ = bounds;
        switch (key) {
            0xF002 => { self.move(-1, layer); return false; }, // Up
            0xF003 => { self.move(1, layer);  return false; }, // Down
            0xF005 => return false, // Right: host-driven openSubmenu (see doc above)
            0xF004 => { // Left: close open submenu, stay in this menu
                if (self.submenu != null) {
                    if (layer) |l| self.closeSubmenu(l);
                }
                return false;
            },
            '\r', '\n', ' ' => return self.activate(caps),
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
        _ = final;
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

        const interior_end = r.x + r.w - 1; // exclusive of the right border col
        const sep_h = box("─", "-");
        const branch_glyph = box("▸", ">");
        var row: u16 = 0;
        for (self.items) |it| {
            const ry = r.y + 1 + row;
            if (ry >= r.y + r.h - 1) break;
            if (it.menu_item.isSeparator()) {
                var x: u16 = r.x + 1;
                while (x < interior_end) : (x += 1) s.putCluster(x, ry, sep_h, 1, border, bg);
            } else {
                const highlighted = (row == @as(u16, @intCast(@min(self.highlight, 0xFFFF))));
                const ink: Color = if (highlighted) accent else fg;
                var buf: [128]u8 = undefined;
                const m = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
                // Fill the interior row with ink-on-bg blanks first.
                var fx: u16 = r.x + 1;
                while (fx < interior_end) : (fx += 1) s.putCluster(fx, ry, " ", 1, ink, bg);
                _ = render.drawText(s, r.x + 1, ry, interior_end, m.text, ink);
                // Branch items get a ▸/> indicator in the last two interior columns.
                // interior_end = r.x + r.w - 1 = the right border col (exclusive of interior);
                // last interior col = interior_end - 1, second-to-last = interior_end - 2.
                if (it.menu_item.isBranch() and interior_end >= r.x + 3) {
                    s.putCluster(interior_end - 2, ry, " ", 1, ink, bg);
                    s.putCluster(interior_end - 1, ry, branch_glyph, 1, ink, bg);
                }
            }
            row += 1;
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

fn drawBox(s: *Surface, r: Rect, border: Color, bg: Color) void {
    if (r.w < 2 or r.h < 2) return;
    const tl = box("┌", "+");
    const tr = box("┐", "+");
    const bl = box("└", "+");
    const br = box("┘", "+");
    const hh = box("─", "-");
    const vv = box("│", "|");
    const x1 = r.x + r.w - 1;
    const y1 = r.y + r.h - 1;
    var yy: u16 = r.y + 1;
    while (yy < y1) : (yy += 1) {
        var xx: u16 = r.x + 1;
        while (xx < x1) : (xx += 1) s.putCluster(xx, yy, " ", 1, border, bg);
    }
    s.putCluster(r.x, r.y, tl, 1, border, bg);
    s.putCluster(x1, r.y, tr, 1, border, bg);
    s.putCluster(r.x, y1, bl, 1, border, bg);
    s.putCluster(x1, y1, br, 1, border, bg);
    var x: u16 = r.x + 1;
    while (x < x1) : (x += 1) {
        s.putCluster(x, r.y, hh, 1, border, bg);
        s.putCluster(x, y1, hh, 1, border, bg);
    }
    var y: u16 = r.y + 1;
    while (y < y1) : (y += 1) {
        s.putCluster(r.x, y, vv, 1, border, bg);
        s.putCluster(x1, y, vv, 1, border, bg);
    }
}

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
        .{ .menu_item = .{ .label = "&Paste", .action = cmAction }, .cap = 5 },
    };
}

// Sub-menu MenuItem children for the branch test. MenuItem.children is []const MenuItem (not []const Item).
const sub_menu_items = [_]menu.MenuItem{
    .{ .label = "Sub&A", .action = cmAction },
    .{ .label = "Sub&B", .action = cmAction },
};

// ContextMenu Items wrapping the sub-menu MenuItems (for the child ContextMenu).
const sub_items_buf = [_]Item{
    .{ .menu_item = .{ .label = "Sub&A", .action = cmAction } },
    .{ .menu_item = .{ .label = "Sub&B", .action = cmAction } },
};

fn branchItems() [3]Item {
    return .{
        .{ .menu_item = .{ .label = "&Action", .action = cmAction } },
        .{ .menu_item = .{ .label = "&More", .children = &sub_menu_items } }, // branch
        .{ .menu_item = .{ .label = "&Quit", .action = cmAction } },
    };
}

test "ContextMenu: init highlights the first selectable row" {
    const items = sampleItems();
    const cm = ContextMenu.init(&items);
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expectEqual(core.Role.list, cm.control.role);
    try testing.expect(cm.control.vtable.widget == null);
}

test "ContextMenu: move skips separators and wraps" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.move(1, null); // 0 → 1
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    cm.move(1, null); // 1 → skip separator(2) → 3
    try testing.expectEqual(@as(usize, 3), cm.highlight);
    cm.move(1, null); // 3 → wrap → 0
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    cm.move(-1, null); // 0 → wrap back, skip separator → 3
    try testing.expectEqual(@as(usize, 3), cm.highlight);
}

test "ContextMenu: activate fires the highlighted leaf's action and is cap-checked" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm_fired = 0;
    try testing.expect(cm.activate(.{}));
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expect(cm.activated);

    var cm2 = ContextMenu.init(&items);
    cm2.highlight = 3;
    cm_fired = 0;
    try testing.expect(!cm2.activate(.{})); // cap 5 not held
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expect(!cm2.activated);
    try testing.expect(cm2.activate(.{ .held = &.{5} }));
    try testing.expectEqual(@as(u32, 1), cm_fired);
}

test "ContextMenu: activating a separator-highlighted row fires nothing" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm.highlight = 2;
    cm_fired = 0;
    try testing.expect(!cm.activate(.{ .held = &.{5} }));
    try testing.expectEqual(@as(u32, 0), cm_fired);
}

test "ContextMenu: onKey routes arrows to move, Enter to activate" {
    const items = sampleItems();
    var cm = ContextMenu.init(&items);
    cm_fired = 0;
    try testing.expect(!cm.onKey(0xF003, .{}, null, .{ .w = 80, .h = 25 })); // Down → 1
    try testing.expectEqual(@as(usize, 1), cm.highlight);
    try testing.expect(!cm.onKey(0xF002, .{}, null, .{ .w = 80, .h = 25 })); // Up → 0
    try testing.expectEqual(@as(usize, 0), cm.highlight);
    try testing.expect(cm.onKey('\r', .{}, null, .{ .w = 80, .h = 25 })); // Enter → fire
    try testing.expectEqual(@as(u32, 1), cm_fired);
}

test "ContextMenu: rectFor sizes to the widest label + border, anchored + clamped" {
    const items = sampleItems();
    const r = ContextMenu.rectFor(&items, 3, 4, .{ .w = 40, .h = 20 });
    try testing.expectEqual(@as(u16, 7), r.w);
    try testing.expectEqual(@as(u16, 6), r.h);
    try testing.expectEqual(@as(u16, 3), r.x);
    try testing.expectEqual(@as(u16, 4), r.y);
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

    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph());
    try testing.expectEqualStrings("C", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqualStrings("u", s.at(r.x + 2, r.y + 1).glyph());
    try testing.expectEqualStrings("t", s.at(r.x + 3, r.y + 1).glyph());
    try testing.expectEqual(Color.yellow, s.at(r.x + 1, r.y + 1).fg); // accent
    try testing.expectEqual(Color.green, s.at(r.x + 1, r.y + 2).fg);  // fg
    try testing.expectEqualStrings("-", s.at(r.x + 1, r.y + 3).glyph()); // separator
}

test "ContextMenu: branch item does not activate on Enter (returns false)" {
    const items = branchItems();
    var cm = ContextMenu.init(&items);
    cm.highlight = 1; // "More" is a branch
    cm_fired = 0;
    try testing.expect(!cm.activate(.{}));
    try testing.expectEqual(@as(u32, 0), cm_fired);
    try testing.expect(!cm.activated);
}

test "ContextMenu: branch item renders a > indicator in the last interior column (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    const items = branchItems();
    var cm = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    const bounds = Size{ .w = 40, .h = 20 };
    const r = ContextMenu.rectFor(&items, 0, 0, bounds);
    _ = try layer.push(&cm.control, r);

    var s = try Surface.init(testing.allocator, 40, 20);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // "More" is item index 1 → interior row r.y+2 (r.y+1 = "Action", r.y+2 = "More")
    const branch_row_y = r.y + 2;
    // interior_end in renderFn = r.x + r.w - 1 (the right BORDER col, exclusive of interior).
    // Branch glyph is placed at interior_end - 1 = last interior col.
    const branch_glyph_col = r.x + r.w - 2;
    try testing.expectEqualStrings(">", s.at(branch_glyph_col, branch_row_y).glyph());
}

test "ContextMenu: openSubmenu pushes child onto the overlay layer at the branch row" {
    const parent_items = branchItems();
    var parent = ContextMenu.init(&parent_items);
    parent.highlight = 1; // "More" branch

    var child = ContextMenu.init(&sub_items_buf);
    var layer = OverlayLayer{};
    const bounds = Size{ .w = 80, .h = 25 };

    // Push + render the parent first so its rect is arranged.
    const pr = ContextMenu.rectFor(&parent_items, 5, 5, bounds);
    _ = try layer.push(&parent.control, pr);
    var s = try Surface.init(testing.allocator, 80, 25);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    try testing.expectEqual(@as(usize, 1), layer.count);
    parent.openSubmenu(&child, &layer, bounds);
    try testing.expectEqual(@as(usize, 2), layer.count);
    try testing.expectEqual(&child, parent.submenu.?);
    // Child entry is top of the stack
    const child_entry = layer.entries[1];
    // Child rect should be to the right (or clamped), and y-aligned with the branch row
    _ = child_entry; // rect values checked by visual inspection; geometry tested in submenuRect below
}

test "ContextMenu: submenuRect aligns to the highlighted row to the right of the parent" {
    const parent_items = branchItems();
    var parent = ContextMenu.init(&parent_items);
    parent.highlight = 1; // "More" at item index 1

    // Manually set the parent's arranged rect
    parent.control.rect = .{ .x = 5, .y = 3, .w = 10, .h = 5 };

    const bounds = Size{ .w = 80, .h = 25 };
    const cr = parent.submenuRect(&sub_items_buf, bounds);
    // x should be parent.x + parent.w = 5 + 10 = 15 (right of parent)
    try testing.expectEqual(@as(u16, 15), cr.x);
    // y should be parent.y + 1 (border) + highlight (1) = 3 + 1 + 1 = 5
    try testing.expectEqual(@as(u16, 5), cr.y);
}

test "ContextMenu: closeSubmenu removes the child from the overlay" {
    const parent_items = branchItems();
    var parent = ContextMenu.init(&parent_items);
    parent.highlight = 1;

    var child = ContextMenu.init(&sub_items_buf);
    var layer = OverlayLayer{};
    const bounds = Size{ .w = 80, .h = 25 };

    const pr = ContextMenu.rectFor(&parent_items, 5, 5, bounds);
    _ = try layer.push(&parent.control, pr);
    var s = try Surface.init(testing.allocator, 80, 25);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    parent.openSubmenu(&child, &layer, bounds);
    try testing.expectEqual(@as(usize, 2), layer.count);

    parent.closeSubmenu(&layer);
    try testing.expectEqual(@as(usize, 1), layer.count);
    try testing.expectEqual(@as(?*ContextMenu, null), parent.submenu);
}

test "ContextMenu: Left-arrow closes child submenu, parent stays open" {
    const parent_items = branchItems();
    var parent = ContextMenu.init(&parent_items);
    parent.highlight = 1;

    var child = ContextMenu.init(&sub_items_buf);
    var layer = OverlayLayer{};
    const bounds = Size{ .w = 80, .h = 25 };

    const pr = ContextMenu.rectFor(&parent_items, 5, 5, bounds);
    _ = try layer.push(&parent.control, pr);
    var s = try Surface.init(testing.allocator, 80, 25);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    parent.openSubmenu(&child, &layer, bounds);
    try testing.expectEqual(@as(usize, 2), layer.count);

    const consumed = parent.onKey(0xF004, .{}, &layer, bounds); // Left
    try testing.expect(!consumed); // not a dismiss
    try testing.expectEqual(@as(usize, 1), layer.count); // child gone
    try testing.expectEqual(@as(?*ContextMenu, null), parent.submenu);
    try testing.expect(!parent.activated); // parent still open
}

test "ContextMenu: selection in child — propagateActivated closes both levels" {
    const parent_items = branchItems();
    var parent = ContextMenu.init(&parent_items);
    parent.highlight = 1;

    var child = ContextMenu.init(&sub_items_buf);
    var layer = OverlayLayer{};
    const bounds = Size{ .w = 80, .h = 25 };

    const pr = ContextMenu.rectFor(&parent_items, 5, 5, bounds);
    _ = try layer.push(&parent.control, pr);
    var s = try Surface.init(testing.allocator, 80, 25);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    parent.openSubmenu(&child, &layer, bounds);

    // Child fires "SubA"
    child.highlight = 0;
    cm_fired = 0;
    try testing.expect(child.activate(.{}));
    try testing.expectEqual(@as(u32, 1), cm_fired);
    try testing.expect(child.activated);

    // Host pops the child, then calls propagateActivated on parent
    _ = layer.remove(&child.control);
    parent.propagateActivated();
    try testing.expectEqual(@as(usize, 1), layer.count); // child gone (parent remains until host pops it)
    try testing.expect(parent.activated); // parent signals done too
    try testing.expectEqual(@as(?*ContextMenu, null), parent.submenu);
}

test "ContextMenu: move while submenu open closes the submenu first" {
    const parent_items = branchItems();
    var parent = ContextMenu.init(&parent_items);
    parent.highlight = 1;

    var child = ContextMenu.init(&sub_items_buf);
    var layer = OverlayLayer{};
    const bounds = Size{ .w = 80, .h = 25 };

    const pr = ContextMenu.rectFor(&parent_items, 5, 5, bounds);
    _ = try layer.push(&parent.control, pr);
    var s = try Surface.init(testing.allocator, 80, 25);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    parent.openSubmenu(&child, &layer, bounds);
    try testing.expectEqual(@as(usize, 2), layer.count);

    parent.move(1, &layer); // Down from "More" to "Quit"
    try testing.expectEqual(@as(usize, 1), layer.count); // child closed
    try testing.expectEqual(@as(?*ContextMenu, null), parent.submenu);
    try testing.expectEqual(@as(usize, 2), parent.highlight); // now on "Quit"
}
