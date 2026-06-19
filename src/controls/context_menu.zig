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
    activated: bool = false,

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
    /// clamped within `bounds`. Width = widest display label + 2 border cols; height = one row per item +
    /// 2 border rows. Shifts back onto the screen if it would overflow.
    pub fn rectFor(items: []const Item, ax: u16, ay: u16, bounds: Size) Rect {
        var max_w: u16 = 0;
        for (items) |it| {
            if (it.menu_item.isSeparator()) continue;
            var buf: [128]u8 = undefined;
            const m = menu.parseMnemonic(&buf, it.menu_item.label) catch menu.Mnemonic{ .text = it.menu_item.label };
            const w = unicode.displayWidth(m.text);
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
        if (!caps.has(it.cap)) return false; // cap-gated: not held ⇒ no-op (projection==enforcement)
        if (it.menu_item.action) |action| {
            action(it.menu_item.ctx);
            self.activated = true;
            return true;
        }
        return false; // a branch (submenu) has no action of its own in this slice
    }

    /// Classify + apply a keypress: Up/Down move the highlight, Enter/Space activate (returns true if it
    /// fired ⇒ host closes), Escape requests close (returns false, host pops on its own Escape handling).
    /// Mirrors `message_box.classifyKey`'s virtual-key codes. The host calls this for the topmost overlay.
    pub fn onKey(self: *ContextMenu, key: u21, caps: CapSet) bool {
        switch (key) {
            0xF002 => { self.move(-1); return false; }, // Up
            0xF003 => { self.move(1); return false; },  // Down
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
            }
            row += 1;
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // the rows are drawn directly; no retained child controls (semantic rows are a later track)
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
const OverlayLayer = @import("../render/render.zig").OverlayLayer;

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
    try testing.expect(cm.control.vtable.widget == null);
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
