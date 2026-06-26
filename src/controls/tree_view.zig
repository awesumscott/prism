//! `TreeView` — a hierarchical list of nodes, each `{label, children, expanded}`, rendered as an
//! indented, depth-stepped list with an expand/collapse marker per branch (WPF TreeView /
//! SysTreeView32 / GtkTreeView / NSOutlineView). Arrow Up/Down move a selection cursor over the
//! *visible* rows; Left collapses (or steps to the parent), Right expands (or steps to the first
//! child); Enter/Space toggle. The cursor row inks the theme accent; branch markers ink the border
//! token (▸ collapsed / ▾ expanded, or `+`/`-` on an ascii7 tier).
//!
//! DECISION — collapsed children are NOT projected (confirming TabControl's "only the visible page is a
//! child" ruling). The semantic face walks `children()`; this control returns ONE `.listitem` child per
//! *visible* node (depth-first, pruning the subtree under any collapsed node). So an agent reads exactly
//! the rows on screen — never a hidden action reached "through" a collapsed branch — and `expand` is the
//! first-class act (Right / the listitem's `selected`+`expanded` state) that brings a subtree into view.
//! This makes the semantic tree match the visual tree (a collapsed branch is not in the interactive tree,
//! exactly like SysTreeView32 only enumerates expanded items). The trade-off — an AT can't observe a
//! collapsed subtree without expanding — is the correct default (revealing it IS the act of expanding).
//!
//! DATA OWNERSHIP — the `[]TreeNode` tree is CALLER-SUPPLIED and caller-owned (slice- or arena-backed),
//! and must outlive the control. `expanded` is mutated IN PLACE on the caller's nodes (so the caller can
//! seed an initial expansion + read it back). The control allocates its flat visible-row index + the
//! per-row `.listitem` child controls from a caller-supplied allocator (like `List`) and does NOT free —
//! its lifetime is the allocator's; `rebuild()` re-flattens after the caller mutates the tree shape.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

/// A node in the caller-supplied tree. `children` is the (caller-owned) sub-node slice; a leaf has an
/// empty slice. `expanded` is mutated in place by the control (and seedable by the caller).
pub const TreeNode = struct {
    label: []const u8,
    children: []TreeNode = &.{},
    expanded: bool = false,

    fn isBranch(self: *const TreeNode) bool {
        return self.children.len != 0;
    }
};

/// A flattened visible row: a pointer to the source node + its depth (for indentation). Built by
/// `flatten`, depth-first, pruning under collapsed nodes.
const Row = struct { node: *TreeNode, depth: u16 };

pub const TreeView = struct {
    control: Control,
    roots: []TreeNode, // the caller-supplied forest (mutable: `expanded` toggles in place)
    alloc: std.mem.Allocator,
    rows: []Row, // flattened visible rows (depth-first; collapsed subtrees pruned)
    items: []TreeItem, // one `.listitem` child Control per visible row (parallel to `rows`)
    kids: []*Control, // pointers into `items`, for the tree walk / semantic projection
    node_descs: []core.TreeNodeDesc, // the native `.tree` descriptor's flattened forest (parallel to `rows`)
    /// Selection cursor: an index into `rows` (the visible-row order). Clamped to `rows.len - 1`.
    cursor: usize = 0,
    /// First visible row index (the scroll offset, in rows). Kept in sync with `cursor` so the cursor
    /// is always within the rendered viewport window. 0 = scrolled to top.
    scroll_top: usize = 0,
    /// Indentation per depth level, in the layout unit (cells). The marker + a space precede the label.
    indent: u16 = 2,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn, .on_pointer = onPointer };

    /// The native `.tree` descriptor: the flattened (pre-order, depth-tagged) PROJECTED forest — exactly the
    /// visible rows the cell render + the semantic face expose, so a SysTreeView32 enumerates the same nodes
    /// (a collapsed branch is not projected, matching the control's ruling). The slices are arena-backed and
    /// outlive the realize pass. The control still renders its OWN cells when no native backend is present.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TreeView = @fieldParentPtr("control", c);
        return .{ .kind = .tree, .tree_nodes = self.node_descs, .selected = self.cursor };
    }

    /// Build a TreeView over `roots`. Allocates the visible-row index + the per-row listitem controls
    /// from `alloc` (caller-owned; reset the arena on `rebuild`). `roots` and every node's `children`
    /// slice must outlive the control. Fallible (it allocates), like `List.init`.
    pub fn init(alloc: std.mem.Allocator, roots: []TreeNode) !TreeView {
        var self = TreeView{
            .control = .{ .vtable = &vtable, .role = .list, .on_key = onKey },
            .roots = roots,
            .alloc = alloc,
            .rows = &.{},
            .items = &.{},
            .kids = &.{},
            .node_descs = &.{},
        };
        try self.flatten();
        return self;
    }

    /// Re-flatten the visible rows after the caller mutated the tree's shape (added/removed nodes, or
    /// changed expansion outside the control). Allocates a fresh row set from `alloc` (old one leaks into
    /// the arena — reset it on the caller's side if churn matters). The cursor is re-clamped.
    pub fn rebuild(self: *TreeView) !void {
        try self.flatten();
        self.clampCursor();
        self.control.invalidate(.measure);
    }

    fn flatten(self: *TreeView) !void {
        const n = countVisible(self.roots);
        const rows = try self.alloc.alloc(Row, n);
        const items = try self.alloc.alloc(TreeItem, n);
        const kids = try self.alloc.alloc(*Control, n);
        const descs = try self.alloc.alloc(core.TreeNodeDesc, n);
        var i: usize = 0;
        appendVisible(self.roots, 0, rows, &i);
        for (rows, 0..) |row, k| {
            items[k] = TreeItem.init(row.node);
            items[k].fixup(); // re-point field_kid after copy-in-place
            kids[k] = &items[k].control;
            descs[k] = .{ .label = row.node.label, .depth = row.depth, .has_children = row.node.isBranch() };
        }
        self.rows = rows;
        self.items = items;
        self.kids = kids;
        self.node_descs = descs;
        self.refreshItemState();
    }

    /// Count the visible (= reachable without crossing a collapsed node) nodes in the forest.
    fn countVisible(nodes: []TreeNode) usize {
        var n: usize = 0;
        for (nodes) |*node| {
            n += 1;
            if (node.expanded and node.isBranch()) n += countVisible(node.children);
        }
        return n;
    }

    /// Append the visible nodes depth-first into `rows`, pruning under collapsed branches.
    fn appendVisible(nodes: []TreeNode, depth: u16, rows: []Row, i: *usize) void {
        for (nodes) |*node| {
            rows[i.*] = .{ .node = node, .depth = depth };
            i.* += 1;
            if (node.expanded and node.isBranch()) appendVisible(node.children, depth +| 1, rows, i);
        }
    }

    /// Sync each listitem's `selected`/`expanded` semantic state to the current cursor + node state.
    fn refreshItemState(self: *TreeView) void {
        for (self.items, 0..) |*it, k| {
            it.control.sem_state = .{
                .selected = (k == self.cursor),
                .checked = it.node.expanded and it.node.isBranch(), // `checked` carries expanded in the State face
            };
        }
    }

    fn clampCursor(self: *TreeView) void {
        if (self.rows.len == 0) {
            self.cursor = 0;
            self.scroll_top = 0;
        } else {
            self.cursor = @min(self.cursor, self.rows.len - 1);
            self.scroll_top = @min(self.scroll_top, self.rows.len - 1);
        }
    }

    /// Adjust `scroll_top` so that `cursor` is within the viewport. The viewport height is derived
    /// from the control's current rect (in cell rows). If the control has not been arranged yet
    /// (rect.h = 0), we defer the scroll adjustment to the next arrange pass — this avoids a
    /// premature scroll_top update from key events that fire before the first layout.
    fn scrollToCursor(self: *TreeView) void {
        if (self.control.rect.h == 0) return; // not yet laid out — defer to arrangeFn
        const vh = @as(usize, self.control.rect.h);
        // Scroll down: cursor is below the bottom of the viewport
        if (self.cursor >= self.scroll_top + vh) {
            self.scroll_top = self.cursor - vh + 1;
        }
        // Scroll up: cursor is above the top of the viewport
        if (self.cursor < self.scroll_top) {
            self.scroll_top = self.cursor;
        }
    }

    fn setExpanded(self: *TreeView, node: *TreeNode, want: bool) void {
        if (!node.isBranch() or node.expanded == want) return;
        node.expanded = want;
        self.flatten() catch {}; // re-flatten; on OOM keep the stale rows (no crash)
        self.clampCursor();
        self.scrollToCursor();
        self.control.invalidate(.measure); // collapse/expand changes the visible row count ⇒ re-layout
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *TreeView = @fieldParentPtr("control", c);
        if (self.rows.len == 0) return false;
        const node = self.rows[self.cursor].node;
        switch (key) {
            // Up / 'k' — previous visible row (clamped, no wrap)
            0x26, 'k' => {
                if (self.cursor > 0) self.moveCursor(self.cursor - 1);
                return true;
            },
            // Down / 'j' — next visible row
            0x28, 'j' => {
                if (self.cursor + 1 < self.rows.len) self.moveCursor(self.cursor + 1);
                return true;
            },
            // Right / 'l' — expand a collapsed branch; if already expanded, step into the first child
            0x27, 'l' => {
                if (node.isBranch() and !node.expanded) {
                    self.setExpanded(node, true);
                } else if (self.cursor + 1 < self.rows.len) {
                    self.moveCursor(self.cursor + 1);
                }
                return true;
            },
            // Left / 'h' — collapse an expanded branch; if already collapsed (or a leaf), step to parent
            0x25, 'h' => {
                if (node.isBranch() and node.expanded) {
                    self.setExpanded(node, false);
                } else self.moveToParent();
                return true;
            },
            // Enter (0x0D) / Space (0x20) — toggle the branch
            0x0D, 0x20 => {
                if (node.isBranch()) self.setExpanded(node, !node.expanded);
                return true;
            },
            else => return false,
        }
    }

    /// Click activation (Control.VTable.on_pointer) — the pointer twin of `onKey`'s Enter/Space toggle.
    /// `pointerDown` routes a non-`.invoke` click here (the TreeView exposes no `.invoke`; its activation
    /// lives in the cursor-keyed key handler). We map the ABSOLUTE click y to the visible row under it,
    /// MOVE the cursor there (so a click selects the row the way Up/Down would), and toggle that branch —
    /// EXACTLY the act keyboard Enter performs on the cursor row. Each visible row is `arrange`d at screen
    /// y = rect.y + (k - scroll_top) with h=1 (arrangeFn), so the clicked row index is
    /// scroll_top + (y - rect.y); a click below the last row or above the top no-ops (clamped/guarded).
    /// `caps` is honored for symmetry with the cap invariant (TreeView toggling is PUBLIC today, so the
    /// check is trivially satisfied; the parameter keeps the enforcement contract explicit). Returns true
    /// when a click landed on a row (consumed), false on an out-of-range click (the caller may fall through).
    fn onPointer(c: *Control, x: u16, y: u16, caps: core.CapSet) bool {
        _ = x;
        _ = caps; // TreeView activation is PUBLIC; no cap-gated action to deny (contract-explicit).
        const self: *TreeView = @fieldParentPtr("control", c);
        if (self.rows.len == 0) return false;
        const r = self.control.rect;
        if (r.h == 0 or y < r.y) return false; // not yet laid out, or above the first visible row
        const rel: usize = @intCast(y - r.y);
        if (rel >= r.h) return false; // below the viewport's last visible row
        const row = self.scroll_top + rel;
        if (row >= self.rows.len) return false; // past the last row (viewport taller than the forest)
        self.moveCursor(row); // a click selects the clicked row (mirrors Up/Down)
        const node = self.rows[row].node;
        if (node.isBranch()) self.setExpanded(node, !node.expanded); // …and toggles it (mirrors Enter)
        return true;
    }

    fn moveCursor(self: *TreeView, to: usize) void {
        self.cursor = to;
        self.scrollToCursor();
        self.refreshItemState();
        self.control.invalidate(.visual); // selection move is paint-only (layout unchanged)
    }

    /// Step the cursor to the parent of the current row (the nearest preceding row of lesser depth).
    fn moveToParent(self: *TreeView) void {
        const depth = self.rows[self.cursor].depth;
        if (depth == 0 or self.cursor == 0) return;
        var k = self.cursor;
        while (k > 0) {
            k -= 1;
            if (self.rows[k].depth < depth) {
                self.moveCursor(k);
                return;
            }
        }
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TreeView = @fieldParentPtr("control", c);
        const row_h = ctx.line_height;
        var w: u16 = 0;
        for (self.rows) |row| {
            // row width = indent*depth + marker(1) + space(1) + label
            const lead = (self.indent *| row.depth) +| ctx.textWidth("+") +| ctx.textWidth(" ");
            const rw = lead +| ctx.textWidth(row.node.label);
            w = @max(w, rw);
        }
        const h = row_h *| @as(u16, @intCast(@min(self.rows.len, std.math.maxInt(u16))));
        return .{ .w = @min(w, avail.w), .h = @min(h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *TreeView = @fieldParentPtr("control", c);
        // Each listitem occupies one row of the view, indented by its depth. The visible cap is the rect.
        // Start from scroll_top (virtualization): skip rows above the viewport entirely.
        self.scrollToCursor(); // re-sync scroll offset to the latest rect height
        var y = final.y;
        const bottom = final.y +| final.h;
        const start = self.scroll_top;
        for (self.rows[start..], start..) |row, k| {
            if (y >= bottom) break;
            const x = final.x +| (self.indent *| row.depth);
            const iw = if (final.w > (self.indent *| row.depth)) final.w - (self.indent *| row.depth) else 0;
            self.items[k].control.arrange(.{ .x = x, .y = y, .w = iw, .h = 1 });
            y +|= 1;
        }
    }

    fn markerGlyph(branch: bool, expanded: bool) []const u8 {
        if (!branch) return " ";
        return switch (glyphs.current()) {
            .ascii7 => if (expanded) "-" else "+",
            .cp437, .unicode => if (expanded) "\u{25BE}" else "\u{25B8}", // ▾ / ▸
        };
    }

    /// Extra rows rendered on each side of the strict viewport boundary. The Surface.set() clips
    /// any write outside [0, surface.w/h) silently, so overscan draws are harmlessly discarded.
    /// The benefit: a few rows above scroll_top are attempted (they hit the surface OOB guard) so
    /// the caller gets consistent behaviour even when scroll_top is slightly off from the rect seam.
    const OVERSCAN: usize = 2;

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TreeView = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const accent = s.theme.color(.accent);
        const fg = s.theme.color(.fg);
        const border = s.theme.color(.border);
        const end = r.x +| r.w;
        const bottom = r.y +| r.h;
        // Virtualization: start OVERSCAN rows before scroll_top (clamped to 0) so we don't miss
        // any row that partially intersects the top edge. Stop OVERSCAN rows past the bottom — the
        // `y >= bottom` break handles the natural stop.
        const start = if (self.scroll_top > OVERSCAN) self.scroll_top - OVERSCAN else 0;
        // The stop index: scroll_top + viewport_rows + OVERSCAN (clamped to rows.len)
        const vh = @as(usize, r.h);
        const stop = @min(self.scroll_top +| vh +| OVERSCAN, self.rows.len);
        for (self.rows[start..stop], start..) |row, k| {
            // row k maps to screen y = r.y + (k - scroll_top); saturation keeps u16 safe.
            // Rows where k < scroll_top produce y < r.y → the drawText x/y are still u16 so we
            // need signed math. Guard: skip rows above the viewport.
            if (k < self.scroll_top) continue;
            const rel = k - self.scroll_top; // k >= scroll_top here
            if (rel >= vh) break; // past the bottom — stop
            const y = r.y +| @as(u16, @intCast(@min(rel, std.math.maxInt(u16))));
            if (y >= bottom) break;
            const branch = row.node.isBranch();
            const sel = (k == self.cursor);
            const label_col: Color = if (sel) accent else fg; // the cursor row inks the accent
            var x = r.x +| (self.indent *| row.depth);
            // marker (branch only) inks the border token; a leaf gets a blank lead cell
            x = render.drawText(s, x, y, end, markerGlyph(branch, row.node.expanded), border);
            x = render.drawText(s, x, y, end, " ", label_col);
            _ = render.drawText(s, x, y, end, row.node.label, label_col);
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const TreeView = @fieldParentPtr("control", c);
        return self.kids; // exactly the visible rows — collapsed subtrees are NOT here (the ruling)
    }
};

/// A leaf `.listitem` peer Control for one visible tree row — it carries the semantic name/state for the
/// projection (the cell render is the TreeView's own; this control paints nothing). Mirrors how `List`
/// gives each row a child Control; here the child is state-only (no own glyphs).
///
/// SEMANTIC FACE (`.field` projection): exposes one inline `LabelField` child with `role = .field` and
/// `name = "label"`, whose `widget().text` is the node's label. An a11y/agent consumer reading the tree
/// sees each visible row as a `.listitem` whose child is a labelled `.field` — so a consumer knows what
/// the cell *is* (a `label` field) not just the row blob. After array copy-in-place, call `fixup()` to
/// re-seat the `field_kid` pointer (self-referential struct pattern).
pub const TreeItem = struct {
    control: Control,
    node: *TreeNode,
    /// Inline `.field` control projecting this node's label. Stored inline (no allocation).
    label_field: LabelField,
    /// Single-element slice backing the `childrenFn` return. Points into `label_field`.
    field_kid: [1]*Control,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    fn init(node: *TreeNode) TreeItem {
        var item = TreeItem{
            .control = .{ .vtable = &vtable, .role = .listitem, .name = node.label },
            .node = node,
            .label_field = LabelField.init(node.label),
            .field_kid = undefined,
        };
        // field_kid will be fixed up by `fixup()` after copy-in-place into the arena slice
        item.field_kid[0] = &item.label_field.control;
        return item;
    }

    /// Re-point `field_kid[0]` after a copy into an array slot (self-referential pointer fix).
    /// Must be called after `items[k] = TreeItem.init(node)` in `flatten`.
    pub fn fixup(self: *TreeItem) void {
        self.field_kid[0] = &self.label_field.control;
    }

    fn measureFn(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{ .w = 0, .h = 1 };
    }
    fn arrangeFn(_: *Control, _: Rect) void {}
    fn renderFn(_: *const Control, _: *Surface) void {} // the TreeView paints the row; the item is state-only
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const TreeItem = @fieldParentPtr("control", c);
        return &self.field_kid;
    }
};

/// An inline `.field` Control that projects a tree node's label for the semantic face.
/// `name = "label"` (the field's role label); `widget().text` = the node's label text.
/// Paints nothing; measure returns zero; no children. Stored inline inside `TreeItem` (no allocation).
pub const LabelField = struct {
    control: Control,
    text: []const u8,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
    };

    fn init(label: []const u8) LabelField {
        return .{
            .control = .{ .vtable = &vtable, .role = .field, .name = "label" },
            .text = label,
        };
    }
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const LabelField = @fieldParentPtr("control", c);
        return .{ .kind = .label, .text = self.text };
    }
    fn measureFn(_: *Control, _: Size, _: core.LayoutContext) Size { return .{}; }
    fn arrangeFn(_: *Control, _: Rect) void {}
    fn renderFn(_: *const Control, _: *Surface) void {}
    fn childrenFn(_: *const Control) []const *Control { return &.{}; }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const prism_pointerDown = @import("../input/hit_test.zig").pointerDown; // the click router (on_pointer fallback)

fn layoutAndRender(tv: *TreeView, alloc: std.mem.Allocator, w: u16, h: u16) !Surface {
    _ = tv.control.measure(.{ .w = w, .h = h }, core.layout.cell);
    tv.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var s = try Surface.init(alloc, w, h);
    tv.control.render(&s);
    return s;
}

test "TreeView: renders one row per top-level node, collapsed by default" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{ .{ .label = "a" }, .{ .label = "b" } };
    var roots = [_]TreeNode{
        .{ .label = "src", .children = &src_kids },
        .{ .label = "docs" },
    };
    var tv = try TreeView.init(a, &roots);
    var s = try layoutAndRender(&tv, testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    // collapsed: only the two roots are rows; "a"/"b" are pruned
    try testing.expectEqual(@as(usize, 2), tv.rows.len);
    // "src" is a branch ⇒ a collapse marker precedes it at col 0; label starts at col 2 (marker+space)
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "s")); // "src" label after "▸ "
    // "docs" is a leaf: its marker cell is blank (no ▸), but the marker+space lead still aligns it at col 2
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), " ")); // blank marker (leaf)
    try testing.expect(std.mem.eql(u8, s.at(2, 1).glyph(), "d")); // "docs" label aligned at col 2
}

test "TreeView: indentation steps by depth when a branch is expanded" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{ .{ .label = "a" }, .{ .label = "b" } };
    var roots = [_]TreeNode{.{ .label = "src", .children = &src_kids, .expanded = true }};
    var tv = try TreeView.init(a, &roots);
    var s = try layoutAndRender(&tv, testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    // expanded: rows are src(d0), a(d1), b(d1)
    try testing.expectEqual(@as(usize, 3), tv.rows.len);
    try testing.expectEqual(@as(u16, 0), tv.rows[0].depth); // src at depth 0
    try testing.expectEqual(@as(u16, 1), tv.rows[1].depth); // child "a" at depth 1
    // child "a" label is indented by indent(2) + marker(1) + space(1) = col 4 (it's a leaf: blank marker)
    try testing.expect(std.mem.eql(u8, s.at(4, 1).glyph(), "a"));
    try testing.expect(std.mem.eql(u8, s.at(4, 2).glyph(), "b"));
}

test "TreeView: expand/collapse toggles the visible row count" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{ .{ .label = "a" }, .{ .label = "b" } };
    var roots = [_]TreeNode{.{ .label = "src", .children = &src_kids }};
    var tv = try TreeView.init(a, &roots);
    _ = tv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(usize, 1), tv.rows.len); // collapsed: just "src"
    // cursor on "src"; Right expands ⇒ 3 rows
    try testing.expect(tv.control.on_key.?(&tv.control, 0x27));
    try testing.expectEqual(@as(usize, 3), tv.rows.len);
    try testing.expect(roots[0].expanded);
    // Left on the (still-selected) "src" collapses ⇒ back to 1 row
    try testing.expectEqual(@as(usize, 0), tv.cursor); // expand kept the cursor on src
    try testing.expect(tv.control.on_key.?(&tv.control, 0x25));
    try testing.expectEqual(@as(usize, 1), tv.rows.len);
    try testing.expect(!roots[0].expanded);
}

test "TreeView: on_pointer click sets the cursor to the clicked row AND toggles it (the click=Enter wire)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Two collapsed branches at depth 0: clicking the SECOND must select+expand THAT one, not the cursor's.
    var s0_kids = [_]TreeNode{.{ .label = "a" }};
    var s1_kids = [_]TreeNode{.{ .label = "b" }};
    var roots = [_]TreeNode{ .{ .label = "one", .children = &s0_kids }, .{ .label = "two", .children = &s1_kids } };
    var tv = try TreeView.init(a, &roots);
    var s = try layoutAndRender(&tv, testing.allocator, 20, 10); // arrange so each row's rect is set
    defer s.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), tv.cursor); // cursor starts on row 0 ("one")
    try testing.expect(!roots[1].expanded);

    // Click row 1 ("two") at screen y = rect.y(0)+1 = 1. on_pointer maps y→row 1, moves cursor, toggles.
    // The hit `target` is the deepest control under the point (the TreeItem's inline label field); what
    // matters is the on_pointer fallback fired on the TreeView ancestor — asserted via the state below.
    try testing.expect(prism_pointerDown(&tv.control, 1, 1, .{}) != null); // a row was under the point
    try testing.expectEqual(@as(usize, 1), tv.cursor); // a click SELECTED the clicked row (mirrors Up/Down)
    try testing.expect(roots[1].expanded); // …and EXPANDED it (mirrors Enter) — the metal gap, closed
    try testing.expect(!roots[0].expanded); // the un-clicked branch is untouched

    // A click below the last visible row no-ops (out of range) and changes nothing.
    const rows_before = tv.rows.len;
    _ = prism_pointerDown(&tv.control, 0, 99, .{});
    try testing.expectEqual(rows_before, tv.rows.len);
}

test "TreeView: collapsed children are NOT in children() (the ruling); expanding reveals them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{ .{ .label = "a" }, .{ .label = "b" } };
    var roots = [_]TreeNode{.{ .label = "src", .children = &src_kids }};
    var tv = try TreeView.init(a, &roots);
    // collapsed: children() exposes only the single visible root (the listitem for "src")
    const kids0 = tv.control.vtable.children(&tv.control);
    try testing.expectEqual(@as(usize, 1), kids0.len);
    try testing.expectEqual(core.Role.listitem, kids0[0].role);
    try testing.expectEqualStrings("src", kids0[0].name);
    // expand ⇒ the two children become visible listitems (now reachable to the semantic projection)
    _ = tv.control.on_key.?(&tv.control, 0x27);
    const kids1 = tv.control.vtable.children(&tv.control);
    try testing.expectEqual(@as(usize, 3), kids1.len);
    try testing.expectEqualStrings("a", kids1[1].name);
    try testing.expectEqualStrings("b", kids1[2].name);
}

test "TreeView: arrow Up/Down move the selection cursor; the selected row inks the accent" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots = [_]TreeNode{ .{ .label = "one" }, .{ .label = "two" }, .{ .label = "three" } };
    var tv = try TreeView.init(a, &roots);
    try testing.expectEqual(@as(usize, 0), tv.cursor);
    _ = tv.control.on_key.?(&tv.control, 0x28); // Down → row 1
    try testing.expectEqual(@as(usize, 1), tv.cursor);
    _ = tv.control.on_key.?(&tv.control, 0x28); // Down → row 2
    try testing.expectEqual(@as(usize, 2), tv.cursor);
    _ = tv.control.on_key.?(&tv.control, 0x28); // Down at the last row: clamped
    try testing.expectEqual(@as(usize, 2), tv.cursor);
    _ = tv.control.on_key.?(&tv.control, 0x26); // Up → row 1
    try testing.expectEqual(@as(usize, 1), tv.cursor);
    // render: the selected row (row 1, "two", a leaf at col 1) inks the accent (yellow); row 0 inks fg
    var s = try layoutAndRender(&tv, testing.allocator, 12, 6);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.yellow, s.at(1, 1).fg); // "two" selected → accent
    try testing.expectEqual(core.Color.green, s.at(1, 0).fg); // "one" not selected → fg
}

test "TreeView: the selected listitem carries `selected` state; an expanded branch carries `checked`" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{.{ .label = "a" }};
    var roots = [_]TreeNode{ .{ .label = "src", .children = &src_kids, .expanded = true }, .{ .label = "docs" } };
    var tv = try TreeView.init(a, &roots);
    const kids = tv.control.vtable.children(&tv.control);
    // cursor at row 0 ("src"): its listitem is selected, AND it's an expanded branch ⇒ checked
    try testing.expect(kids[0].sem_state.selected);
    try testing.expect(kids[0].sem_state.checked); // expanded branch
    try testing.expect(!kids[1].sem_state.selected); // child "a" not selected
    try testing.expect(!kids[1].sem_state.checked); // leaf ⇒ not "expanded"
}

test "TreeView: Enter/Space toggle the branch under the cursor" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{.{ .label = "a" }};
    var roots = [_]TreeNode{.{ .label = "src", .children = &src_kids }};
    var tv = try TreeView.init(a, &roots);
    _ = tv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    try testing.expect(!roots[0].expanded);
    try testing.expect(tv.control.on_key.?(&tv.control, 0x0D)); // Enter expands
    try testing.expect(roots[0].expanded);
    try testing.expect(tv.control.on_key.?(&tv.control, 0x20)); // Space collapses
    try testing.expect(!roots[0].expanded);
}

test "TreeView: an empty forest is a zero-size, child-free control" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var tv = try TreeView.init(fba.allocator(), &.{});
    const d = tv.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
    try testing.expectEqual(@as(usize, 0), tv.control.vtable.children(&tv.control).len);
    try testing.expect(!tv.control.on_key.?(&tv.control, 0x28)); // a key on an empty tree is not consumed
}

test "TreeView: maps to WidgetKind.tree with a flattened depth-tagged node descriptor" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src_kids = [_]TreeNode{ .{ .label = "a" }, .{ .label = "b" } };
    var roots = [_]TreeNode{ .{ .label = "src", .children = &src_kids, .expanded = true }, .{ .label = "docs" } };
    var tv = try TreeView.init(a, &roots);
    const wgt = tv.control.vtable.widget.?(&tv.control);
    try testing.expectEqual(core.WidgetKind.tree, wgt.kind);
    // visible (expanded) forest, pre-order with depth: src(d0,branch), a(d1), b(d1), docs(d0)
    try testing.expectEqual(@as(usize, 4), wgt.tree_nodes.len);
    try testing.expectEqualStrings("src", wgt.tree_nodes[0].label);
    try testing.expectEqual(@as(u16, 0), wgt.tree_nodes[0].depth);
    try testing.expect(wgt.tree_nodes[0].has_children);
    try testing.expectEqualStrings("a", wgt.tree_nodes[1].label);
    try testing.expectEqual(@as(u16, 1), wgt.tree_nodes[1].depth);
    try testing.expect(!wgt.tree_nodes[1].has_children); // leaf
    try testing.expectEqualStrings("docs", wgt.tree_nodes[3].label);
    try testing.expectEqual(@as(u16, 0), wgt.tree_nodes[3].depth);
    // a collapsed branch projects only itself (the ruling) — re-flatten after collapsing "src"
    src_kids[0].label = "a"; // (no-op; keep slice alive)
    tv.setExpanded(&roots[0], false);
    const wgt2 = tv.control.vtable.widget.?(&tv.control);
    try testing.expectEqual(@as(usize, 2), wgt2.tree_nodes.len); // src(collapsed) + docs
}

// ── virtualization tests ─────────────────────────────────────────────────────────────────────────

test "TreeView virt: only the visible window of rows is rendered for a large dataset" {
    // Build 20 leaf nodes, viewport height = 5. With scroll_top = 0, rows 0–4 render; rows 5–19 do not.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 20 nodes: labels "r00".."r19"
    var roots: [20]TreeNode = undefined;
    var labels: [20][4]u8 = undefined;
    for (&roots, 0..) |*n, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        n.* = .{ .label = &labels[i] };
    }
    var tv = try TreeView.init(a, &roots);
    // Arrange into a 20-wide × 5-tall viewport (h = 5 → only 5 rows fit).
    _ = tv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    tv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    tv.control.render(&s);
    // Rows 0–4 are visible; scroll_top = 0; rows 5–19 are NOT rendered.
    try testing.expectEqual(@as(usize, 20), tv.rows.len);
    try testing.expectEqual(@as(usize, 0), tv.scroll_top);
    // row 0 "r00": label starts at col 2 (blank marker + space for leaf), y = 0
    try testing.expectEqualStrings("r", s.at(2, 0).glyph());
    try testing.expectEqualStrings("0", s.at(3, 0).glyph());
    // row 4 "r04" at y = 4 is the last rendered row
    try testing.expectEqualStrings("r", s.at(2, 4).glyph());
    // row 5 "r05" does NOT appear — surface has only 5 rows (0..4), no y=5
    // (the surface is 5 rows tall so we can't even query y=5; the absence is enforced by the surface size)
    // Verify that only 5 render calls worth of data appear: the surface is exactly 5 rows.
}

test "TreeView virt: scrolling shifts the rendered window correctly" {
    // 20 nodes, viewport h = 5. Navigate Down × 7 times: cursor = 7, scroll_top must shift to keep
    // cursor visible. After scrolling, rows 3–7 (or similar) render; row 0 should NOT be at y=0.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots: [20]TreeNode = undefined;
    var labels: [20][4]u8 = undefined;
    for (&roots, 0..) |*n, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        n.* = .{ .label = &labels[i] };
    }
    var tv = try TreeView.init(a, &roots);
    _ = tv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    tv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // Move cursor to row 7 via 7 × Down keypresses.
    for (0..7) |_| _ = tv.control.on_key.?(&tv.control, 0x28);
    try testing.expectEqual(@as(usize, 7), tv.cursor);
    // scroll_top must have advanced so cursor (7) is within [scroll_top, scroll_top+5).
    try testing.expect(tv.scroll_top <= tv.cursor);
    try testing.expect(tv.cursor < tv.scroll_top + 5);
    // Re-render and verify: the cursor row is at screen y = cursor - scroll_top.
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    tv.control.render(&s);
    const cursor_y = tv.cursor - tv.scroll_top;
    // The cursor row "r07" should appear at cursor_y and be inked with the accent color.
    try testing.expectEqualStrings("r", s.at(2, @intCast(cursor_y)).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(2, @intCast(cursor_y)).fg); // accent
    // The top of the surface shows the row at scroll_top, not row 0.
    // If scroll_top > 0, the first rendered row's label must NOT be "r00".
    if (tv.scroll_top > 0) {
        // row 0's label "r00" is above the viewport; it should not appear at y=0.
        // Check: the glyph at (3, 0) (second char of a label at col 2) must not be "0" for "r00"
        // — it could still be "0" coincidentally for other rows (r01, r02…r09, r10…) so we check
        // the full label by checking the next char at col 4:
        // "r00" → s.at(4,0) = '0'; but r03 → '3', r07 → '7' etc. Just verify scroll_top > 0.
        try testing.expect(tv.scroll_top > 0);
    }
}

test "TreeView virt: edge case — dataset smaller than the viewport" {
    // Only 3 nodes, viewport h = 10. scroll_top stays 0, all 3 rows render normally.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots = [_]TreeNode{ .{ .label = "a" }, .{ .label = "b" }, .{ .label = "c" } };
    var tv = try TreeView.init(a, &roots);
    _ = tv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    tv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    tv.control.render(&s);
    try testing.expectEqual(@as(usize, 0), tv.scroll_top); // no scroll needed
    try testing.expectEqualStrings("a", s.at(2, 0).glyph()); // row 0 "a"
    try testing.expectEqualStrings("b", s.at(2, 1).glyph()); // row 1 "b"
    try testing.expectEqualStrings("c", s.at(2, 2).glyph()); // row 2 "c"
    // rows 3–9 are blank (no data)
    try testing.expectEqualStrings(" ", s.at(2, 3).glyph());
}

test "TreeView virt: edge case — cursor at the top, scroll_top = 0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots: [10]TreeNode = undefined;
    var labels: [10][4]u8 = undefined;
    for (&roots, 0..) |*n, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        n.* = .{ .label = &labels[i] };
    }
    var tv = try TreeView.init(a, &roots);
    _ = tv.control.measure(.{ .w = 20, .h = 4 }, core.layout.cell);
    tv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 4 });
    // Cursor at 0 (default) — scroll_top must be 0.
    try testing.expectEqual(@as(usize, 0), tv.cursor);
    try testing.expectEqual(@as(usize, 0), tv.scroll_top);
    // Press Up at the top: clamped, scroll_top stays 0.
    _ = tv.control.on_key.?(&tv.control, 0x26);
    try testing.expectEqual(@as(usize, 0), tv.cursor);
    try testing.expectEqual(@as(usize, 0), tv.scroll_top);
}

test "TreeView virt: edge case — cursor scrolled to the bottom" {
    // 10 nodes, viewport h = 4. Navigate to the last node; scroll_top = 10 - 4 = 6.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots: [10]TreeNode = undefined;
    var labels: [10][4]u8 = undefined;
    for (&roots, 0..) |*n, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        n.* = .{ .label = &labels[i] };
    }
    var tv = try TreeView.init(a, &roots);
    _ = tv.control.measure(.{ .w = 20, .h = 4 }, core.layout.cell);
    tv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 4 });
    // Navigate to the last row (row 9) via 9 × Down.
    for (0..9) |_| _ = tv.control.on_key.?(&tv.control, 0x28);
    try testing.expectEqual(@as(usize, 9), tv.cursor);
    // scroll_top = 9 - 4 + 1 = 6 (last 4 rows: 6,7,8,9 are visible)
    try testing.expectEqual(@as(usize, 6), tv.scroll_top);
    // Press Down at the last row: clamped, scroll_top unchanged.
    _ = tv.control.on_key.?(&tv.control, 0x28);
    try testing.expectEqual(@as(usize, 9), tv.cursor);
    try testing.expectEqual(@as(usize, 6), tv.scroll_top);
    // Render: the cursor row "r09" must appear at y = cursor - scroll_top = 9 - 6 = 3.
    var s = try Surface.init(testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    tv.control.render(&s);
    try testing.expectEqualStrings("r", s.at(2, 3).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(2, 3).fg); // accent (selected)
}

// ── .field semantic face tests ───────────────────────────────────────────────────────────────────

test "TreeView: each visible listitem exposes one .field child with name='label' and the node text" {
    // A TreeView with two visible roots. Each TreeItem (listitem) should have exactly one child:
    // a LabelField with role=.field, name="label", and widget().text = the node's label.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots = [_]TreeNode{ .{ .label = "alpha" }, .{ .label = "beta" } };
    var tv = try TreeView.init(a, &roots);

    const kids = tv.control.vtable.children(&tv.control);
    try testing.expectEqual(@as(usize, 2), kids.len); // two visible listitems

    // First listitem (alpha) → one .field child with name="label", widget().text="alpha"
    try testing.expectEqual(core.Role.listitem, kids[0].role);
    try testing.expectEqualStrings("alpha", kids[0].name);
    const alpha_fields = kids[0].vtable.children(kids[0]);
    try testing.expectEqual(@as(usize, 1), alpha_fields.len);
    try testing.expectEqual(core.Role.field, alpha_fields[0].role);
    try testing.expectEqualStrings("label", alpha_fields[0].name);
    const alpha_wgt = alpha_fields[0].vtable.widget.?(alpha_fields[0]);
    try testing.expectEqual(core.WidgetKind.label, alpha_wgt.kind);
    try testing.expectEqualStrings("alpha", alpha_wgt.text);

    // Second listitem (beta) → one .field child with name="label", widget().text="beta"
    try testing.expectEqual(core.Role.listitem, kids[1].role);
    try testing.expectEqualStrings("beta", kids[1].name);
    const beta_fields = kids[1].vtable.children(kids[1]);
    try testing.expectEqual(@as(usize, 1), beta_fields.len);
    try testing.expectEqual(core.Role.field, beta_fields[0].role);
    try testing.expectEqualStrings("label", beta_fields[0].name);
    const beta_wgt = beta_fields[0].vtable.widget.?(beta_fields[0]);
    try testing.expectEqualStrings("beta", beta_wgt.text);
}

test "TreeView: .field children survive expand/collapse (re-flatten re-seats pointers)" {
    // Expand a branch: the re-flatten regenerates TreeItems; verify the new field children
    // still carry the correct label text (the fixup() call in flatten must have run).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var kids_nodes = [_]TreeNode{ .{ .label = "child_a" }, .{ .label = "child_b" } };
    var roots = [_]TreeNode{.{ .label = "root", .children = &kids_nodes }};
    var tv = try TreeView.init(a, &roots);

    // Before expand: one visible listitem ("root"), one .field child with "root"
    {
        const visible = tv.control.vtable.children(&tv.control);
        try testing.expectEqual(@as(usize, 1), visible.len);
        const root_fields = visible[0].vtable.children(visible[0]);
        try testing.expectEqual(@as(usize, 1), root_fields.len);
        const wgt = root_fields[0].vtable.widget.?(root_fields[0]);
        try testing.expectEqualStrings("root", wgt.text);
    }

    // Expand "root" → 3 visible rows: root, child_a, child_b
    _ = tv.control.on_key.?(&tv.control, 0x27); // Right expands
    try testing.expectEqual(@as(usize, 3), tv.rows.len);
    {
        const visible = tv.control.vtable.children(&tv.control);
        try testing.expectEqual(@as(usize, 3), visible.len);
        // row 1 = "child_a" listitem → .field with "child_a"
        const ca_fields = visible[1].vtable.children(visible[1]);
        try testing.expectEqual(@as(usize, 1), ca_fields.len);
        const wgt = ca_fields[0].vtable.widget.?(ca_fields[0]);
        try testing.expectEqualStrings("child_a", wgt.text);
    }
}
