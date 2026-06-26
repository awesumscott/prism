//! `ComboBox` — a single-item-from-list selector (win32 COMBOBOX / GtkComboBox / NSPopUpButton).
//!
//! **Selection**: holds a selected index. Two reactivity modes — either a bound `Signal(usize)`
//! (call `bindIndex`) or an `on_change` callback — or both. When a signal is bound, `selectedIndex()`
//! reads through it and a `sig.set(n)` drives the combo externally. Both paths invalidate visually.
//!
//! **Keys**: Up/Down cycle through the items list (wrapping), Enter confirms (no-op: selection is
//! immediate). Tab/Escape are NOT consumed so a FocusRing can act on them.
//!
//! **Role**: `.list` — the combo IS a list selector; items are logically `.listitem` children but
//! are NOT represented as child `Control` nodes (they're a plain `[]const []const u8`), so the
//! semantic face summarises via `name` = selected item text and `NativeWidget.text` = same.
//! (If items ever need per-item cap gating, promote them to real children at that point.)
//!
//! **Render**: `selected_item ▼` (with a trailing down-arrow marker); unfocused ⇒ theme fg,
//! focused ⇒ theme accent. The `▼` is Unicode; falls back to "v" via the glyph-tier policy.
//! Maps to `WidgetKind.combo`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const ComboBox = struct {
    control: Control,
    /// The list of selectable items (caller-owned; must outlive the control).
    items: []const []const u8,
    /// Local selected index. Used when no signal is bound.
    index: usize = 0,
    /// Optional bound signal. When set, `selectedIndex()` reads through it.
    index_sig: ?*Signal(usize) = null,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired on selection change. Receives `(*Control, new_index, ctx)`.
    on_change: ?*const fn (*Control, index: usize, ctx: ?*anyopaque) void = null,
    /// Backend-selection opt-in (mirrors `Button.native_paint`, S4). When `true` AND the theme is pixel-
    /// capable, the native `paint` body draws a COMBOBOX: a SUNKEN edit field showing the selected item
    /// text plus a RAISED drop-down arrow button (a downward wedge) at the right end. `false` (default) ⇒
    /// the cell `render` / CellAdapter blit. The CELL path is UNTOUCHED. S7 generalizes the per-control
    /// bool into a per-surface policy.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
        .paint = paintFn,
    };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const ComboBox = @fieldParentPtr("control", c);
        return .{ .kind = .combo, .text = self.selectedText(), .items = self.items, .selected = self.selectedIndex() };
    }

    /// Initialise with a named label (sets `control.name` so the semantic projection identifies it).
    pub fn initNamed(name: []const u8, items: []const []const u8) ComboBox {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .list,
                .name = name,
                .on_key = onKey,
            },
            .items = items,
        };
    }

    /// Currently selected index (reads through the bound signal if one is set).
    pub fn selectedIndex(self: *const ComboBox) usize {
        return if (self.index_sig) |s| s.get() else self.index;
    }

    /// Text of the currently selected item ("" if items is empty).
    pub fn selectedText(self: *const ComboBox) []const u8 {
        if (self.items.len == 0) return "";
        return self.items[self.selectedIndex()];
    }

    /// Set the selected index directly (no signal). Clamps to valid range. Invalidates + fires callback.
    pub fn setIndex(self: *ComboBox, idx: usize) void {
        const clamped = if (self.items.len == 0) 0 else @min(idx, self.items.len - 1);
        const old = self.selectedIndex();
        self.index = clamped;
        if (self.index_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Bind to a `Signal(usize)`. Reads through the signal from now on; `sig.set(n)` drives the combo.
    pub fn bindIndex(self: *ComboBox, sig: *Signal(usize)) void {
        if (self.index_sig) |old| old.unsubscribe(&self.control);
        self.index_sig = sig;
        sig.subscribe(&self.control, .visual);
    }

    /// Drop the signal binding. Falls back to `self.index`.
    pub fn unbind(self: *ComboBox) void {
        if (self.index_sig) |s| {
            s.unsubscribe(&self.control);
            self.index_sig = null;
        }
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *ComboBox = @fieldParentPtr("control", c);
        if (self.items.len == 0) return false;
        return switch (key) {
            // Up arrow (0xF002) or 'k': cycle backward
            0xF002 => blk: {
                const cur = self.selectedIndex();
                const next = if (cur == 0) self.items.len - 1 else cur - 1;
                self.setIndex(next);
                break :blk true;
            },
            // Down arrow (0xF003) or 'j': cycle forward
            0xF003 => blk: {
                const cur = self.selectedIndex();
                const next = (cur + 1) % self.items.len;
                self.setIndex(next);
                break :blk true;
            },
            '\r', '\n' => true, // Enter: selection already live; consume but no-op
            '\t', 0x1B => false, // Tab / Escape: pass through to FocusRing
            else => false,
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ComboBox = @fieldParentPtr("control", c);
        // Width = widest item + 2 (space + "▼" marker). Minimum 4.
        var max_item_w: u16 = 0;
        for (self.items) |item| {
            const iw: u16 = @intCast(@min(ctx.textWidth(item), std.math.maxInt(u16)));
            if (iw > max_item_w) max_item_w = iw;
        }
        const w: u16 = @min(@max(max_item_w +| 2, 4), avail.w);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const ComboBox = @fieldParentPtr("control", c);
        const r = c.rect;
        const end = r.x +| r.w;
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;
        // Draw selected item text, then a space, then the "▼" dropdown marker.
        const text = self.selectedText();
        var x = render.drawText(s, r.x, r.y, end, text, col);
        x = render.drawText(s, x, r.y, end, " ", col);
        const marker = switch (core.glyphs.current()) {
            .unicode => "\xE2\x96\xBC", // "▼" U+25BC BLACK DOWN-POINTING TRIANGLE
            .cp437, .ascii7 => "v",
        };
        _ = render.drawText(s, x, r.y, end, marker, col);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const ComboBox, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native COMBOBOX). DEFINING feature: a SUNKEN
    /// edit field showing the selected item text, with a RAISED drop-down arrow BUTTON at the right end (a
    /// downward wedge composed of stacked `fillRect` rows — there is no triangle primitive). No-op when not
    /// engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const ComboBox = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        const bw = @as(u32, m.bevel_width);
        const light = painter.resolveColor(theme.color(.bevel_light), false);
        const dark = painter.resolveColor(theme.color(.bevel_dark), false);
        const field_bg = painter.resolveColor(theme.color(.bg), true);
        const fg_rgba = painter.resolveColor(theme.color(.fg), false);
        const btn_face = painter.resolveColor(theme.color(.bg), true);
        const arrow_rgba = painter.resolveColor(theme.color(.fg), false);

        // The drop-down button span at the right end (a square button on the field height).
        const btn_w: u32 = @min(@max(@as(u32, m.scrollbar_thick), r.h), r.w);
        const field_w: u32 = r.w -| btn_w;

        // 1) The SUNKEN edit field (left region).
        if (field_w > 0) {
            const field = PixelRect{ .x = r.x, .y = r.y, .w = field_w, .h = r.h };
            painter.fillRect(field, field_bg);
            painter.sunkenFrame(field, light, dark, bw);
            // The selected item text, inset by the bevel + pad.
            const pad = bw +| @as(u32, m.control_pad);
            const tx = r.x +| pad;
            const lh = @as(u32, painter.ps.metrics.line_height);
            const ty = r.y +| (if (r.h > lh) (r.h - lh) / 2 else 0);
            painter.drawText(tx, ty, self.selectedText(), fg_rgba, field_bg);
        }

        // 2) The RAISED drop-down arrow button (right region).
        const btn = PixelRect{ .x = r.x +| field_w, .y = r.y, .w = btn_w, .h = r.h };
        painter.fillRect(btn, btn_face);
        painter.bevelFrame(btn, light, dark, bw);

        // 3) The downward wedge marker, centered in the button: stacked fillRect rows, each narrower than
        //    the last, forming a ▼. Composed from fillRect (no triangle/line primitive exists).
        const cx = btn.x +| btn.w / 2;
        const wedge_h: u32 = @max(2, btn.h / 5);
        const wedge_top = btn.y +| (if (btn.h > wedge_h) (btn.h - wedge_h) / 2 else 0);
        var row: u32 = 0;
        while (row < wedge_h) : (row += 1) {
            // Width shrinks from full at the top to 1 at the bottom (point-down triangle).
            const half = (wedge_h -| row); // half-width in pixels at this row
            const rx = cx -| half;
            const rw = 2 *| half;
            if (rw > 0)
                painter.fillRect(.{ .x = rx, .y = wedge_top +| row, .w = rw, .h = 1 }, arrow_rgba);
        }

        // 4) Focus ring around the whole control when focused.
        if (c.sem_state.focused) {
            const ring = painter.resolveColor(theme.color(.accent), false);
            painter.focusRing(r, ring, m.focus_ring_inset);
        }
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

const test_items = [_][]const u8{ "Apple", "Banana", "Cherry" };

test "ComboBox: maps to WidgetKind.combo, selectedText readable" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    const wgt = cb.control.vtable.widget.?(&cb.control);
    try testing.expectEqual(core.WidgetKind.combo, wgt.kind);
    try testing.expectEqualStrings("Apple", wgt.text); // index 0
}

test "ComboBox: widget descriptor carries items + selected index" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.setIndex(2);
    const wgt = cb.control.vtable.widget.?(&cb.control);
    try testing.expectEqual(@as(usize, 3), wgt.items.len);
    try testing.expectEqualStrings("Apple", wgt.items[0]);
    try testing.expectEqualStrings("Cherry", wgt.items[2]);
    try testing.expectEqual(@as(usize, 2), wgt.selected); // tracks the selected index
    try testing.expectEqualStrings("Cherry", wgt.text);
}

test "ComboBox: selectedIndex defaults to 0, selectedText matches" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    try testing.expectEqual(@as(usize, 0), cb.selectedIndex());
    try testing.expectEqualStrings("Apple", cb.selectedText());
}

test "ComboBox: setIndex changes selection, clamps to valid range" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.setIndex(2);
    try testing.expectEqual(@as(usize, 2), cb.selectedIndex());
    try testing.expectEqualStrings("Cherry", cb.selectedText());
    cb.setIndex(99); // clamps to len-1
    try testing.expectEqual(@as(usize, 2), cb.selectedIndex());
}

test "ComboBox: Down arrow cycles forward through items (wrapping)" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    try testing.expect(cb.control.on_key.?(&cb.control, 0xF003)); // Down: 0→1
    try testing.expectEqual(@as(usize, 1), cb.selectedIndex());
    try testing.expect(cb.control.on_key.?(&cb.control, 0xF003)); // Down: 1→2
    try testing.expectEqual(@as(usize, 2), cb.selectedIndex());
    try testing.expect(cb.control.on_key.?(&cb.control, 0xF003)); // Down: 2→0 (wrap)
    try testing.expectEqual(@as(usize, 0), cb.selectedIndex());
}

test "ComboBox: Up arrow cycles backward through items (wrapping)" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    try testing.expect(cb.control.on_key.?(&cb.control, 0xF002)); // Up: 0→2 (wrap)
    try testing.expectEqual(@as(usize, 2), cb.selectedIndex());
    try testing.expect(cb.control.on_key.?(&cb.control, 0xF002)); // Up: 2→1
    try testing.expectEqual(@as(usize, 1), cb.selectedIndex());
}

test "ComboBox: Tab and Escape are not consumed" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    try testing.expect(!cb.control.on_key.?(&cb.control, '\t'));
    try testing.expect(!cb.control.on_key.?(&cb.control, 0x1B));
}

test "ComboBox: Enter is consumed (confirms selection, no-op)" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    try testing.expect(cb.control.on_key.?(&cb.control, '\r'));
}

test "ComboBox: on_change fires on selection change, not on same-index set" {
    var last_index: usize = 99;
    var change_count: u32 = 0;
    const Context = struct { last: *usize, count: *u32 };
    var ctx_data = Context{ .last = &last_index, .count = &change_count };
    const onChange = struct {
        fn f(_: *Control, idx: usize, ctx: ?*anyopaque) void {
            const c: *Context = @ptrCast(@alignCast(ctx.?));
            c.last.* = idx;
            c.count.* += 1;
        }
    }.f;
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.on_change = onChange;
    cb.control.ctx = &ctx_data;

    cb.setIndex(1);
    try testing.expectEqual(@as(usize, 1), last_index);
    try testing.expectEqual(@as(u32, 1), change_count);

    cb.setIndex(1); // same index ⇒ no callback
    try testing.expectEqual(@as(u32, 1), change_count);
}

test "ComboBox: signal binding — sig.set drives combo, invalidates control" {
    var sig = Signal(usize).init(0);
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.bindIndex(&sig);
    cb.control.needs_render = false;

    sig.set(2);
    try testing.expect(cb.control.needs_render); // signal invalidated
    try testing.expectEqual(@as(usize, 2), cb.selectedIndex());
    try testing.expectEqualStrings("Cherry", cb.selectedText());
}

test "ComboBox: unbind stops signal invalidation" {
    var sig = Signal(usize).init(0);
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.bindIndex(&sig);
    cb.unbind();
    cb.control.needs_render = false;
    sig.set(1);
    try testing.expect(!cb.control.needs_render);
}

test "ComboBox: measures width = max_item_width + 2, min 4" {
    var cb = ComboBox.initNamed("Fruit", &test_items);
    const d = cb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    // "Cherry" is 6 chars (widest) + 2 = 8
    try testing.expectEqual(@as(u16, 8), d.w);
}

test "ComboBox: renders selected item + dropdown marker" {
    const items = [_][]const u8{"Go"};
    var cb = ComboBox.initNamed("Lang", &items);
    _ = cb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    core.glyphs.force(.ascii7); // pin ASCII for deterministic glyph
    defer core.glyphs.mode = .auto;
    cb.control.render(&s);
    try testing.expectEqualStrings("G", s.at(0, 0).glyph()); // "Go"
    try testing.expectEqualStrings("o", s.at(1, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(2, 0).glyph()); // space before marker
    try testing.expectEqualStrings("v", s.at(3, 0).glyph()); // ASCII dropdown marker
}

// ── S9: native pixel paint — ComboBox (sunken edit field + raised drop-down arrow button) ───────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "ComboBox native paint: a sunken edit field + a raised drop-down arrow button" {
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.native_paint = true;
    cb.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    cb.control.paint(&painter, cb.control.rect, &native_test_theme);

    // The edit field is SUNKEN: its top-left band reads bevel_dark (shadow) on a sunken frame.
    try testing.expectEqual(rgbaOf(.red, false), ps.get(0, 0)); // sunken field shadow top-left

    // The drop-down button is RAISED at the right end: its top-left edge reads bevel_light (cyan). The
    // button span is scrollbar_thick (16) wide; its left edge is at x = 120 - 16 = 104.
    const btn_w: u32 = 24; // max(scrollbar_thick=16, h=24) = 24
    const btn_x: u32 = 120 - btn_w;
    const lit = rgbaOf(.cyan, false);
    try testing.expectEqual(lit, ps.get(btn_x, 0)); // raised button lit top-left edge

    // The downward wedge marker (fg = green) is inked somewhere in the button interior.
    const arrow = rgbaOf(.green, false);
    var found_arrow = false;
    var y: u32 = 2;
    while (y < 22 and !found_arrow) : (y += 1) {
        var x: u32 = btn_x + 2;
        while (x < 120 - 2) : (x += 1) {
            if (ps.get(x, y) == arrow) { found_arrow = true; break; }
        }
    }
    try testing.expect(found_arrow); // the dropdown wedge is present
}

test "ComboBox native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps.deinit(testing.allocator);
    var cb = ComboBox.initNamed("Fruit", &test_items);
    cb.native_paint = true;
    cb.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!cb.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    cb.control.paint(&painter, cb.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ComboBox native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const items = [_][]const u8{"Go"};
    var cb = ComboBox.initNamed("Lang", &items); // native_paint = false (default)
    _ = cb.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    cb.control.render(&s);
    try testing.expectEqualStrings("G", s.at(0, 0).glyph()); // selected text unchanged
    try testing.expectEqualStrings("v", s.at(3, 0).glyph()); // ASCII dropdown marker unchanged
}
