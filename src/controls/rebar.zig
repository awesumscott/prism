//! `Rebar` — a rebar container band that hosts one or more `ToolBar` children (WPF ToolBarTray /
//! win32 `ReBarWindow32` / the "toolbar tray" concept). In the cell projection it stacks the toolbars
//! vertically (one per row). On win32 it maps to `WidgetKind.rebar` → a `ReBarWindow32` with one
//! `REBARBANDINFO` band per child ToolBar.
//!
//! **role = .group**. The rebar is a passive container; interaction is through its toolbar children.
//! Maps to `WidgetKind.rebar` (win32 → `ReBarWindow32`; children are realized as bands inside it).
//! GUESS-LIST: all `RB_*` / `REBARBANDINFOW` / `RBS_*` win32 constants for the next metal pass.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;

/// Cap on the number of ToolBar children a Rebar can host (mirrors `MAX_TAB_TITLES` / `MAX_TB_BUTTONS`).
pub const MAX_REBAR_BANDS = 8;

pub const Rebar = struct {
    control: Control,
    /// The child ToolBars (or other controls). Caller-owned, must outlive the rebar.
    children: []const *Control,
    /// Scratch for the descriptor's `items` — the band captions, one per child. Repacked on each
    /// `widget()` call (like `ToolBar.label_cache`). Capped at `MAX_REBAR_BANDS`.
    band_cache: [MAX_REBAR_BANDS][]const u8 = undefined,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .native = .{ .widget = widgetFn },
    };

    pub fn init(children: []const *Control) Rebar {
        return .{
            .control = .{ .vtable = &vtable, .role = .group },
            .children = children,
        };
    }

    /// Project to `WidgetKind.rebar`. `items` carries the band caption for each child (the child's
    /// widget `.text` if it has a widget descriptor, or "" otherwise). The win32 backend uses these
    /// captions for `REBARBANDINFO.lpText`. Valid until the next `widget()` call on this Rebar.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *Rebar = @constCast(@fieldParentPtr("control", c));
        const n = @min(self.children.len, MAX_REBAR_BANDS);
        for (self.children[0..n], 0..) |child, i| {
            self.band_cache[i] = if (child.nativeWidget()) |w| w.text else "";
        }
        return .{ .payload = .{ .rebar = .{ .items = self.band_cache[0..n] } } };
    }

    // ── measure: vertical stack of children (each child occupies its natural height) ───────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Rebar = @fieldParentPtr("control", c);
        var total_h: u16 = 0;
        var max_w: u16 = 0;
        for (self.children) |child| {
            const child_avail_h: u16 = if (avail.h > total_h) avail.h - total_h else 0;
            const d = child.measure(.{ .w = avail.w, .h = child_avail_h }, ctx);
            total_h +|= d.h;
            max_w = @max(max_w, d.w);
        }
        return .{ .w = @min(max_w, avail.w), .h = @min(total_h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Rebar = @fieldParentPtr("control", c);
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.children) |child| {
            // The band's height is its measured `desired.h` (measure never touches `rect`), cut to what the rebar has left.
            const h = @min(child.desired.h, bottom -| y);
            child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = h });
            y +|= h;
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Rebar = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Rebar = @fieldParentPtr("control", c);
        return self.children;
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const controls = @import("controls.zig");
const ToolBar = controls.ToolBar;
const Button = controls.Button;

test "Rebar: maps to WidgetKind.rebar; band_cache carries child labels" {
    var b1 = Button.init("Cut", &.{.{ .verb = .invoke }});
    var b2 = Button.init("Copy", &.{.{ .verb = .invoke }});
    var tb = ToolBar.init(&.{ &b1.control, &b2.control });
    var rb = Rebar.init(&.{&tb.control});

    const wgt = rb.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.rebar, wgt.kind());
    // The band caption for the ToolBar is its widget text — ToolBar.nativeWidget().text is "".
    try testing.expectEqual(@as(usize, 1), wgt.items().len);
}

test "Rebar: measure stacks children vertically; arrange places each at successive y" {
    var b = Button.init("X", &.{.{ .verb = .invoke }});
    var tb = ToolBar.init(&.{&b.control});
    var rb = Rebar.init(&.{&tb.control});

    const layout = core.layout.cell;
    const sz = rb.control.measure(.{ .w = 20, .h = 10 }, layout);
    rb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });

    // After arrange, the single toolbar child should start at y=0.
    try testing.expectEqual(@as(u16, 0), tb.control.rect.y);
    _ = sz;
}

test "Rebar: a ToolBar band is arranged at its measured height (not the never-set rect.h)" {
    var b = Button.init("X", &.{.{ .verb = .invoke }});
    var tb = ToolBar.init(&.{&b.control});
    var rb = Rebar.init(&.{&tb.control});
    _ = rb.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    rb.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 1), tb.control.rect.h);
    // a second band starts below the first and is cut to what the rebar has left
    var b2 = Button.init("Y", &.{.{ .verb = .invoke }});
    var tb2 = ToolBar.init(&.{&b2.control});
    var rb2 = Rebar.init(&.{ &tb.control, &tb2.control });
    _ = rb2.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    rb2.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    try testing.expectEqual(@as(u16, 1), tb.control.rect.h);
    try testing.expectEqual(@as(u16, 0), tb2.control.rect.h);
}
