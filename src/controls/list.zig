//! `List` — a dynamic control: a vertical stack of one row per item, built into a caller-supplied
//! allocator (the first "service" beyond a view-model — see `../docs/views.md`). Unlike the fixed
//! panels, its child count isn't known at compile time, so its rows live in the allocator (typically an
//! arena the owning View holds + frees on rebuild) and `init` is fallible. v1 rows are plain text; a
//! generic `List(comptime T)` with a per-item row factory is the documented generalization.
//!
//! **Selection model**: `selected` is the highlighted index (`null` = nothing selected). Up/Down arrow
//! keys move the selection (clamped; does not wrap). Enter confirms (fires `on_confirm` if set). The
//! selected row is rendered with the `accent` foreground and with `sem_state.selected` set on its row
//! control (so the semantic projection can report it). A `Signal(usize)` can be bound via `bindSelected`
//! — changes driven externally (sig.set) move the selection and invalidate; changes from keys/clicks
//! propagate back through the signal. Win32 native: `LBN_SELCHANGE` → `setSelected(idx, false)` and
//! `LBN_DBLCLK` → `setSelected(idx, true)` are wired in the win32 backend's `onCommand` pump.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const TextBlock = @import("text_block.zig").TextBlock;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const List = struct {
    control: Control,
    rows: []TextBlock, // one per item, allocated (stable addresses for the kid pointers)
    kids: []*Control, // parallel pointers into `rows`, for the tree walk / layout
    items: []const []const u8, // the source item strings (caller-owned; for the native LISTBOX descriptor)
    /// The currently highlighted row index, or `null` if nothing is selected.
    selected: ?usize = null,
    /// Optional bound signal. When set, `selectedIndex()` reads through it; external `sig.set` moves
    /// the selection. Local selection changes write back through the signal too (two-way).
    selected_sig: ?*Signal(usize) = null,
    /// Optional callback fired when the user confirms a selection (Enter key or click).
    /// Receives `(*Control, confirmed_index, ctx)`.
    on_confirm: ?*const fn (*Control, index: usize, ctx: ?*anyopaque) void = null,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
        .paint = paintFn,
        // Content-owning paint leaf: paintFn draws ALL rows + the selection highlight itself, so the pixel
        // paint walk must NOT recurse into the row children (that re-painted each row a second time at its
        // arranged rect — the metal "doubled-list" bug). Hit-test/semantics still walk the rows.
        .paints_subtree = true,
    };

    /// Build a row per item into `alloc`. The allocation is the caller's to free (e.g. reset the arena
    /// on rebuild); `List` doesn't free — its lifetime is the allocator's. The `items` slice itself is
    /// also caller-owned and must outlive the control (the native LISTBOX descriptor exposes it directly).
    pub fn init(alloc: std.mem.Allocator, items: []const []const u8) !List {
        const rows = try alloc.alloc(TextBlock, items.len);
        const kids = try alloc.alloc(*Control, items.len);
        for (items, 0..) |item, i| {
            rows[i] = TextBlock.init(item);
            kids[i] = &rows[i].control;
        }
        return .{
            .control = .{ .vtable = &vtable, .role = .list, .on_key = onKey },
            .rows = rows,
            .kids = kids,
            .items = items,
        };
    }

    /// The effective selected index (reads through the bound signal if one is set).
    pub fn selectedIndex(self: *const List) ?usize {
        if (self.selected_sig) |s| {
            const v = s.get();
            // A signal value past the current items length is treated as "nothing selected" gracefully.
            return if (self.items.len == 0 or v >= self.items.len) null else v;
        }
        return self.selected;
    }

    /// Set the selected index. Clamps to valid range (no-op on empty list). Propagates through the
    /// signal if one is bound, fires on_confirm if `confirm` is true, invalidates visually.
    pub fn setSelected(self: *List, idx: usize, confirm: bool) void {
        if (self.items.len == 0) return;
        const clamped = @min(idx, self.items.len - 1);
        const old = self.selected;
        self.selected = clamped;
        if (self.selected_sig) |s| s.set(clamped);
        if (old != clamped) self.control.invalidate(.visual);
        if (confirm) {
            if (self.on_confirm) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Bind to a `Signal(usize)`. External `sig.set(n)` drives the List selection.
    pub fn bindSelected(self: *List, sig: *Signal(usize)) void {
        if (self.selected_sig) |old| old.unsubscribe(&self.control);
        self.selected_sig = sig;
        // Sync local state from the signal's current value.
        if (self.items.len > 0) {
            const v = sig.get();
            self.selected = if (v < self.items.len) v else null;
        }
        sig.subscribe(&self.control, .visual);
    }

    /// Drop the signal binding.
    pub fn unbindSelected(self: *List) void {
        if (self.selected_sig) |s| {
            s.unsubscribe(&self.control);
            self.selected_sig = null;
        }
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *List = @fieldParentPtr("control", c);
        if (self.items.len == 0) return false;
        switch (key) {
            0x26, 'k' => { // Up arrow
                const cur = self.selected orelse self.items.len; // if none, Up selects last
                if (cur > 0) self.setSelected(cur - 1, false);
                return true;
            },
            0x28, 'j' => { // Down arrow
                const cur = self.selected orelse std.math.maxInt(usize);
                const next = if (cur == std.math.maxInt(usize)) 0 else cur + 1;
                if (next < self.items.len) self.setSelected(next, false);
                return true;
            },
            '\r', '\n' => { // Enter: confirm current selection
                if (self.selected) |idx| self.setSelected(idx, true);
                return true;
            },
            else => return false,
        }
    }

    /// Native projection: a scrollable single-select row list. The cell render stays a stack of text rows
    /// (unchanged); only the native-widget backend consults this. Items come straight from the caller's
    /// slice (which `List.init` retained) so the backend can `LB_ADDSTRING` each row.
    /// Win32: `LBN_SELCHANGE` → `setSelected(idx, false)` and `LBN_DBLCLK` → `setSelected(idx, true)`
    /// are routed from the backend's `onCommand` pump (win32.zig) — wired, no action needed here.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const List = @fieldParentPtr("control", c);
        const sel = self.selectedIndex() orelse 0;
        return .{ .kind = .listbox, .items = self.items, .selected = sel };
    }

    // Vertical stack over the dynamic child set (the StackPanel algebra, unit-polymorphic via `ctx`).
    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *List = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.kids) |child| {
            const remaining = Size{ .w = avail.w, .h = if (avail.h > h) avail.h - h else 0 };
            const d = child.measure(remaining, ctx);
            w = @max(w, d.w);
            h +|= d.h;
        }
        // Native: add the LISTBOX frame inset the paintFn reserves (rows start at +pad and stop at
        // r.h-pad, pad = bevel_width+control_pad) so the field is tall enough for ALL rows — else the
        // last row falls past `inner_bottom` and clips (the metal "last item missing" bug).
        if (ctx.pixel) |m| h +|= 2 *| (m.bevel_width +| m.control_pad);
        return .{ .w = w, .h = h };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *List = @fieldParentPtr("control", c);
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.kids) |child| {
            if (y >= bottom) break;
            const ch = @min(child.desired.h, bottom - y);
            child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
            y +|= ch;
        }
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const List = @fieldParentPtr("control", c);
        const sel_idx = self.selectedIndex();
        for (self.kids, 0..) |child, i| {
            if (sel_idx != null and i == sel_idx.?) {
                // Render the selected row highlighted: draw it with accent color over its rect.
                child.render(s);
                // Overpaint the row's cells with accent foreground (recolor in place).
                const r = child.rect;
                const accent = s.theme.color(.accent);
                var col: u16 = r.x;
                while (col < r.x +| r.w) : (col += 1) {
                    var row: u16 = r.y;
                    while (row < r.y +| r.h) : (row += 1) {
                        var cell = s.at(col, row);
                        cell.fg = accent;
                        s.set(col, row, cell);
                    }
                }
            } else {
                child.render(s);
            }
        }
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const List = @fieldParentPtr("control", c);
        return self.kids;
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const List, theme: *const Theme) bool {
        return self.control.paintEngages(theme);
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native USER32 LISTBOX). DEFINING feature: a
    /// SUNKEN frame around a recessed row region, with the SELECTION highlight (accent-filled row) marking
    /// the selected item. Each row's text is drawn here (the pixel backend's `paintControl` is flat — it
    /// does not recurse into the row children), inset by the bevel + pad. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const List = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // 1) Recessed field fill + the sunken frame (the LISTBOX border).
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const light = bevel.light;
        const dark = bevel.dark; // calculated shadow
        painter.sunkenFrame(r, light, dark, m.bevel_width);

        // 2) Rows, one pixel-line-height apart, inset by the bevel + pad. The selected row gets an accent
        //    fill (the selection highlight) with the bg color inked over it; others ink fg over bg.
        const fg_rgba = painter.resolveColor(theme.color(.fg), false);
        const accent_rgba = painter.resolveColor(theme.color(.accent), true);
        const sel_text_rgba = painter.resolveColor(theme.color(.bg), false);
        const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const x0 = r.x +| pad;
        const inner_right = r.x +| r.w -| pad;
        const inner_bottom = r.y +| r.h -| pad;
        const sel_idx = self.selectedIndex();

        var i: usize = 0;
        while (i < self.rows.len) : (i += 1) {
            const ty = r.y +| pad +| @as(u32, @intCast(i)) *| lh;
            if (ty +| lh > inner_bottom) break; // past the inner field
            const is_sel = sel_idx != null and i == sel_idx.?;
            if (is_sel) {
                // Accent-filled highlight row spanning the inner width.
                const hl = PixelRect{ .x = x0, .y = ty, .w = inner_right -| x0, .h = lh };
                painter.fillRect(hl, accent_rgba);
                painter.drawText(x0, ty, self.items[i], sel_text_rgba, accent_rgba);
            } else {
                painter.drawText(x0, ty, self.items[i], fg_rgba, bg_rgba);
            }
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "List: builds an arena-allocated row per item, stacked vertically" {
    var buf: [4096]u8 = undefined; // a stack arena: no per-row free, no leak-tracking
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "alpha", "beta", "gamma" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), list.control.desired.w); // widest row ("alpha"/"gamma")
    try testing.expectEqual(@as(u16, 3), list.control.desired.h); // one row per item
    list.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "a")); // alpha  (row 0)
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "b")); // beta   (row 1)
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "g")); // gamma  (row 2)
}

test "List: an empty item set is a zero-size, child-free control" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var list = try List.init(fba.allocator(), &.{});
    const d = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
    try testing.expectEqual(@as(usize, 0), list.control.vtable.children(&list.control).len);
}

test "List: maps to WidgetKind.listbox, descriptor carries the source items" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "one", "two", "three" };
    var list = try List.init(fba.allocator(), &items);
    const wgt = list.control.vtable.widget.?(&list.control);
    try testing.expectEqual(core.WidgetKind.listbox, wgt.kind);
    try testing.expectEqual(@as(usize, 3), wgt.items.len);
    try testing.expectEqualStrings("one", wgt.items[0]);
    try testing.expectEqualStrings("three", wgt.items[2]);
    try testing.expectEqual(core.Role.list, list.control.role); // semantic role set in init
}

// ── selection model tests ────────────────────────────────────────────────────────────────────────

test "List: selected is null by default; setSelected changes it and invalidates" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
    list.control.needs_render = false;
    list.setSelected(1, false);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    try testing.expect(list.control.needs_render); // invalidated
}

test "List: setSelected clamps to valid range (no panic on out-of-bounds)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "X", "Y" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(99, false); // clamped to len-1 = 1
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
}

test "List: setSelected is no-op on empty list (no panic)" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var list = try List.init(fba.allocator(), &.{});
    list.setSelected(0, false); // must not panic
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
}

test "List: Up/Down keys move selection; Down from null selects first; clamped at ends" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    // Down from null → selects index 0
    _ = list.control.on_key.?(&list.control, 0x28);
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
    // Down → 1
    _ = list.control.on_key.?(&list.control, 0x28);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    // Down → 2
    _ = list.control.on_key.?(&list.control, 0x28);
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    // Down at end — clamped, stays at 2 (no wrap)
    _ = list.control.on_key.?(&list.control, 0x28);
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    // Up → 1
    _ = list.control.on_key.?(&list.control, 0x26);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    // Up → 0
    _ = list.control.on_key.?(&list.control, 0x26);
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
    // Up at 0 — clamped, stays at 0
    _ = list.control.on_key.?(&list.control, 0x26);
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
}

test "List: Enter key fires on_confirm with selected index" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var confirmed: usize = 999;
    const onConfirm = struct {
        fn f(_: *Control, idx: usize, ctx: ?*anyopaque) void {
            const p: *usize = @ptrCast(@alignCast(ctx.?));
            p.* = idx;
        }
    }.f;
    list.on_confirm = onConfirm;
    list.control.ctx = &confirmed;
    list.setSelected(2, false);
    _ = list.control.on_key.?(&list.control, '\r');
    try testing.expectEqual(@as(usize, 2), confirmed);
}

test "List: selected row is rendered with accent color; other rows use default fg" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false); // select "BB" (row 1)
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    const accent = s.theme.color(.accent);
    const fg = s.theme.color(.fg);
    // Row 1 ("BB" at y=1) must use accent color.
    try testing.expectEqual(accent, s.at(0, 1).fg);
    // Row 0 ("AA" at y=0) must use default fg (not accent).
    try testing.expectEqual(fg, s.at(0, 0).fg);
    // Row 2 ("CC" at y=2) must use default fg.
    try testing.expectEqual(fg, s.at(0, 2).fg);
}

test "List: signal binding — sig.set drives selection; local changes propagate back" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(0);
    list.bindSelected(&sig);
    // Signal-driven: external set → list sees it
    list.control.needs_render = false;
    sig.set(2);
    try testing.expect(list.control.needs_render); // signal invalidated
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    // Local-driven: setSelected writes back through the signal
    list.setSelected(1, false);
    try testing.expectEqual(@as(usize, 1), sig.get());
}

test "List: signal past list end is treated as no selection (graceful clamp)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(99); // way past the end
    list.bindSelected(&sig);
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
}

test "List: widget descriptor carries selected index" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "one", "two", "three" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(2, false);
    const wgt = list.control.vtable.widget.?(&list.control);
    try testing.expectEqual(@as(usize, 2), wgt.selected);
}

// ── S5: native pixel paint — List (USER32 LISTBOX: sunken frame + rows + selection highlight) ───────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .green, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "List native paint: a sunken frame + an accent-filled selection-highlight row" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "alpha", "beta", "gamma" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false); // select "beta" (row 1)
    list.control.native_paint = true;
    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };

    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &native_test_theme);

    // Sunken frame: top-left band reads the calculated shadow (a fixed darken of the lit edge).
    const lit = rgbaOf(.cyan, false); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0)); // shadow top-left (sunken)
    // The selection highlight inks the accent (yellow) as a row fill. The highlight starts at the inner
    // inset; row 1 sits one line height below row 0. Scan for an accent pixel in the highlight band.
    const accent = rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4; // bevel_width + control_pad
    const lh: u32 = 8; // font8x8 line height
    const row1_y = pad + lh;
    var found = false;
    var x: u32 = pad;
    while (x < 110) : (x += 1) {
        if (ps.get(x, row1_y + 2) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the selection highlight is present on the selected row
}

test "List native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B" };
    var list = try List.init(fba.allocator(), &items);
    list.control.native_paint = true;
    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!list.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "List native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items); // native_paint = false (default)
    list.setSelected(1, false);
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expectEqual(s.theme.color(.accent), s.at(0, 1).fg); // selected row accent — unperturbed
    try testing.expectEqual(s.theme.color(.fg), s.at(0, 0).fg); // unselected row fg
}
