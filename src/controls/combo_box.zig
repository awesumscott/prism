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
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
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
