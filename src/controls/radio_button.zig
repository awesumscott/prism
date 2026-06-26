//! `RadioButton` — a mutually-exclusive toggle within a group.
//!
//! **Group mechanism**: radios share a `Signal(usize)` that holds the currently selected index.
//! Each `RadioButton` is given a `group` signal pointer and its own `index`. Selecting a radio
//! calls `group.set(index)`, which invalidates every other radio in the group (they are all
//! subscribers). This is zero-allocation — the signal lives in the caller's frame or a View;
//! radios hold a non-owning pointer to it. No `RadioGroup` wrapper struct needed.
//!
//! **Checked state**: `isChecked()` = `group.get() == index`. `sem_state.checked` is re-synced
//! in `widgetFn` + `renderFn` so the semantic projection + native backend are always current.
//!
//! **Reactivity**: `on_change` callback fires when THIS radio becomes selected (not on deselect).
//! Receives `(*Control, selected_index, ctx)`. Mirrors `Checkbox.on_change` in shape.
//!
//! **Semantic face**: `role = .toggle`, `State.checked` = selected, `Verb.toggle` (public action).
//! An agent drives it by invoking `.toggle` on the target radio. Maps to `WidgetKind.radio`.
//!
//! **Render**: `(•) label` when selected, `( ) label` when not; ASCII fallback `(*)`/`( )`.
//! Focus → accent colour (same as Checkbox/Button).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const CapSet = core.CapSet;

pub const RadioButton = struct {
    control: Control,
    label: []const u8,
    /// Index of this radio within its group.
    index: usize,
    /// Shared signal holding the currently selected index. All radios in a group share one signal.
    group: *Signal(usize),
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional caps required for the keyboard-driven selection (PUBLIC = 0 by default).
    invoke_caps: CapSet = .{},
    /// Callback fired when THIS radio becomes selected. Receives the selected index.
    on_change: ?*const fn (*Control, selected: usize, ctx: ?*anyopaque) void = null,
    /// Backend-selection opt-in (mirrors `Button.native_paint`, S4). When `true` AND the theme is pixel-
    /// capable, the native `paint` body draws a USER32 BS_RADIOBUTTON: a sunken `checkbox_box_px`-sized
    /// indicator + a center dot when selected + the proportional label + a focus ring. `false` (default)
    /// ⇒ the cell `render` / CellAdapter blit. The CELL path is UNTOUCHED. S7 generalizes the bool.
    native_paint: bool = false,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
        .paint = paintFn,
    };

    // The toggle action is auto-wired (public) so an agent can select this radio by verb.
    const actions = [_]core.Action{.{ .verb = .toggle, .handler = selectHandler }};

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const RadioButton = @fieldParentPtr("control", c);
        const checked = self.isChecked();
        return .{ .kind = .radio, .text = self.label, .checked = checked };
    }

    /// Initialise. `group` is a shared `Signal(usize)` — pass the same pointer to every radio in
    /// the group. The group signal holds the currently-selected index; set it before or after init.
    ///
    /// NOTE: does NOT auto-subscribe the control to the signal (the control address changes on
    /// copy-return — the caller must pin the variable first). Call `bindGroup(sig)` after the
    /// variable is pinned to get reactive repaints when another radio is selected.
    pub fn init(label: []const u8, index: usize, group: *Signal(usize)) RadioButton {
        return RadioButton{
            .control = .{
                .vtable = &vtable,
                .role = .toggle,
                .name = label,
                .actions = &actions,
                .on_key = onKey,
            },
            .label = label,
            .index = index,
            .group = group,
        };
    }

    /// Subscribe this radio to the group signal for reactive repaints.
    /// Call this AFTER the `RadioButton` variable is pinned (stored in its final location),
    /// i.e. after `var ra = RadioButton.init(...)` — not inside a chain.
    pub fn bindGroup(self: *RadioButton) void {
        self.group.subscribe(&self.control, .visual);
    }

    /// Whether this radio is currently selected.
    pub fn isChecked(self: *const RadioButton) bool {
        return self.group.get() == self.index;
    }

    /// Select this radio: set the group signal (all other subscribers invalidate automatically).
    /// Fires `on_change` if this radio wasn't already selected.
    pub fn select(self: *RadioButton) void {
        if (self.isChecked()) return;
        self.group.set(self.index);
        self.control.sem_state.checked = true;
        if (self.on_change) |h| h(&self.control, self.index, self.control.ctx);
    }

    fn selectHandler(c: *Control, _: ?*anyopaque) void {
        const self: *RadioButton = @fieldParentPtr("control", c);
        self.select();
    }

    fn onKey(c: *Control, key: u21) bool {
        if (key == ' ' or key == '\r' or key == '\n') {
            const self: *RadioButton = @fieldParentPtr("control", c);
            invokeAction(c, .toggle, self.invoke_caps) catch {};
            return true;
        }
        return false;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *RadioButton = @fieldParentPtr("control", c);
        // Reserve the "( ) " marker by MEASURING it through ctx (like Checkbox measures its mark box), so
        // it's right in every projection: 4 columns in the cell render, AND ~one circle-width of pixels in
        // the native projection (a raw `4` would be 4 DEVICE PIXELS there — far too narrow for the native
        // radio circle, truncating the label). Measuring the fixed ASCII "( ) " keeps the no-reflow-on-
        // glyph-tier-change property the cell render wants.
        const prefix_w: u16 = ctx.textWidth("( ) ");
        // Native button controls add internal padding around the label beyond its raw text extent, so the
        // exact text width truncates the last glyph. Add ~one char-cell of slack in a pixel projection
        // (unit_w > 1); zero in the cell render (unit_w == 1) so cell layout is unchanged.
        const native_pad: u16 = if (ctx.unit_w > 1) ctx.unit_w else 0;
        const w: u16 = @min(prefix_w +| ctx.textWidth(self.label) +| native_pad, avail.w);
        // Native: height = max(checkbox_box_px, line_height + 2×control_pad) so the round indicator
        // disc and the label text both fit vertically. Cell: line_height unchanged.
        return .{ .w = w, .h = ctx.nativeIndicatorH(avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const RadioButton = @fieldParentPtr("control", c);
        // Sync sem_state for the projection (render path is the cheapest point to do this).
        // SAFETY: render is `*const Control` but sem_state is conceptually per-frame derived state;
        // cast away const to sync — same pattern as frameworks that sync cached state on read.
        const ctrl: *Control = @constCast(c);
        ctrl.sem_state.checked = self.isChecked();

        const r = c.rect;
        const end = r.x +| r.w;
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;
        const bullet = if (self.isChecked()) "(•) " else "( ) ";
        const x = render.drawText(s, r.x, r.y, end, bullet, col);
        _ = render.drawText(s, x, r.y, end, self.label, col);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const RadioButton, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native USER32 radio). DEFINING feature: a
    /// round indicator disc (outer `fillCircle` in bg, inner `strokeCircle` ring in bevel, inner `fillCircle`
    /// dot when selected). Label to the right + a focus ring when focused. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const RadioButton = @fieldParentPtr("control", c);
        // Sync sem_state for the projection (same point the cell render does).
        @constCast(c).sem_state.checked = self.isChecked();
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        const bg_rgba = painter.resolveColor(theme.color(.bg), true);

        // 1) The round indicator — a disc: bg fill + sunken ring stroke, centered vertically at the left.
        //    Radius = half of the checkbox_box_px metric (so diameter ≈ the cell checkbox box size).
        const box: u32 = @min(@as(u32, m.checkbox_box_px), r.h);
        const r_outer: u32 = box / 2;
        const cx = r.x +| r_outer;
        const cy = r.y +| (r.h -| box) / 2 +| r_outer;
        // Fill the disc in bg (clear the indicator interior).
        painter.fillCircle(cx, cy, r_outer, bg_rgba);
        // Sunken ring: draw the dark arc over the inner top-left (approximated via strokeCircle in dark).
        const dark = painter.resolveColor(theme.color(.bevel_dark), false);
        painter.strokeCircle(cx, cy, r_outer, dark);

        const mark_color: Color = if (c.sem_state.focused) theme.color(.accent) else if (self.fg == .default) theme.color(.fg) else self.fg;
        const mark_rgba = painter.resolveColor(mark_color, false);

        // 2) The center DOT when selected — a small filled disc at the indicator centre (the "•" cue).
        if (self.isChecked()) {
            const dot_r: u32 = @max(r_outer / 2, 1);
            painter.fillCircle(cx, cy, dot_r, mark_rgba);
        }

        // 3) Proportional label to the right (box + control_gap), vertically centered.
        const label_x = r.x +| box +| @as(u32, m.control_gap);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const label_y = r.y +| (r.h -| @min(lh, r.h)) / 2;
        painter.drawText(label_x, label_y, self.label, mark_rgba, bg_rgba);

        // 4) Focus ring around the whole control.
        if (c.sem_state.focused) {
            const ring = painter.resolveColor(theme.color(.accent), false);
            painter.focusRing(r, ring, m.focus_ring_inset);
        }
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "RadioButton: maps to WidgetKind.radio, checked reflects group signal" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("Alpha", 0, &group);
    var rb = RadioButton.init("Beta", 1, &group);
    // Initially index 0 selected
    const wgt_a = ra.control.vtable.widget.?(&ra.control);
    const wgt_b = rb.control.vtable.widget.?(&rb.control);
    try testing.expectEqual(core.WidgetKind.radio, wgt_a.kind);
    try testing.expectEqual(core.WidgetKind.radio, wgt_b.kind);
    try testing.expect(wgt_a.checked);
    try testing.expect(!wgt_b.checked);
}

test "RadioButton: mutual exclusion — selecting one deselects siblings via shared signal" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("Alpha", 0, &group);
    var rb = RadioButton.init("Beta", 1, &group);
    var rc = RadioButton.init("Gamma", 2, &group);

    // Initially: 0 selected
    try testing.expect(ra.isChecked());
    try testing.expect(!rb.isChecked());
    try testing.expect(!rc.isChecked());

    // Select Beta
    rb.select();
    try testing.expect(!ra.isChecked());
    try testing.expect(rb.isChecked());
    try testing.expect(!rc.isChecked());

    // Select Gamma
    rc.select();
    try testing.expect(!ra.isChecked());
    try testing.expect(!rb.isChecked());
    try testing.expect(rc.isChecked());
}

test "RadioButton: select() is idempotent — on_change not fired if already selected" {
    var group = Signal(usize).init(1);
    var count: u32 = 0;
    const onChange = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const c: *u32 = @ptrCast(@alignCast(ctx.?));
            c.* += 1;
        }
    }.f;
    var rb = RadioButton.init("Beta", 1, &group);
    rb.on_change = onChange;
    rb.control.ctx = &count;
    rb.select(); // already selected ⇒ no-op
    try testing.expectEqual(@as(u32, 0), count);
}

test "RadioButton: Space/Enter route through the cap-checked action and select the radio" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("Alpha", 0, &group);
    var rb = RadioButton.init("Beta", 1, &group);

    // Press Space on Beta → it becomes selected
    try testing.expect(rb.control.on_key.?(&rb.control, ' '));
    try testing.expect(rb.isChecked());
    try testing.expect(!ra.isChecked());

    // Press Enter on Alpha → Alpha becomes selected again
    try testing.expect(ra.control.on_key.?(&ra.control, '\r'));
    try testing.expect(ra.isChecked());
    try testing.expect(!rb.isChecked());

    // A non-activating key is not consumed
    try testing.expect(!rb.control.on_key.?(&rb.control, 'x'));
}

test "RadioButton: on_change fires when selection changes" {
    var last_selected: usize = 99;
    const onChange = struct {
        fn f(_: *Control, selected: usize, ctx: ?*anyopaque) void {
            const p: *usize = @ptrCast(@alignCast(ctx.?));
            p.* = selected;
        }
    }.f;
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("Alpha", 0, &group);
    var rb = RadioButton.init("Beta", 1, &group);
    rb.on_change = onChange;
    rb.control.ctx = &last_selected;

    rb.select();
    try testing.expectEqual(@as(usize, 1), last_selected);

    // Selecting Alpha does NOT fire Beta's on_change
    last_selected = 99;
    ra.select();
    try testing.expectEqual(@as(usize, 99), last_selected); // unchanged
}

test "RadioButton: selection invalidates siblings (signal subscription via bindGroup)" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("Alpha", 0, &group);
    var rb = RadioButton.init("Beta", 1, &group);
    // Pin the variables first, then subscribe so the signal holds the final address.
    ra.bindGroup();
    rb.bindGroup();
    ra.control.needs_render = false;
    rb.control.needs_render = false;

    // Selecting Beta: the signal set invalidates all subscribers (ra + rb)
    rb.select();
    try testing.expect(ra.control.needs_render); // sibling invalidated
    try testing.expect(rb.control.needs_render); // self invalidated (as subscriber)
}

test "RadioButton: renders '(•) label' when selected, '( ) label' when not" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("X", 0, &group);
    _ = ra.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    ra.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);

    ra.control.render(&s);
    try testing.expectEqualStrings("(", s.at(0, 0).glyph()); // selected → "(•)"
    try testing.expectEqualStrings("\xE2\x80\xA2", s.at(1, 0).glyph()); // "•" U+2022

    var rb = RadioButton.init("Y", 1, &group);
    _ = rb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    rb.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    rb.control.render(&s);
    try testing.expectEqualStrings("(", s.at(0, 0).glyph()); // not selected → "( )"
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph()); // space inside parens
}

test "RadioButton: measures 4 + label width" {
    var group = Signal(usize).init(0);
    var rb = RadioButton.init("AB", 0, &group);
    const d = rb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), d.w); // "( ) " (4) + "AB" (2)
}

// ── S5: native pixel paint — RadioButton (USER32 BS_RADIOBUTTON: sunken box + center dot) ───────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .green, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

test "RadioButton native paint: a center dot appears when selected, absent when not" {
    var group = Signal(usize).init(0); // index 0 selected
    var ra = RadioButton.init("A", 0, &group); // selected
    var rb = RadioButton.init("B", 1, &group); // not selected
    ra.native_paint = true;
    rb.native_paint = true;
    ra.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
    rb.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };

    var ps_a = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_a.deinit(testing.allocator);
    var pa = PixelPainter.init(&ps_a, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
    ra.control.paint(&pa, ra.control.rect, &native_test_theme);

    var ps_b = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_b.deinit(testing.allocator);
    var pb = PixelPainter.init(&ps_b, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
    rb.control.paint(&pb, rb.control.rect, &native_test_theme);

    // The center dot inks the theme fg (green) at the box center for the SELECTED radio only.
    const fg = rgbaOf(.green);
    const box: u32 = 13;
    const box_y: u32 = (16 - box) / 2;
    const cx = box / 2;
    const cy = box_y + box / 2;
    try testing.expectEqual(fg, ps_a.get(cx, cy)); // selected → center dot present
    try testing.expect(ps_b.get(cx, cy) != fg); // not selected → no dot at center
}

test "RadioButton native paint: focused draws a focus ring in the accent color" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("A", 0, &group);
    ra.native_paint = true;
    ra.control.sem_state.focused = true;
    ra.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
    var ps = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
    ra.control.paint(&painter, ra.control.rect, &native_test_theme);
    const accent = rgbaOf(.yellow);
    var found = false;
    var x: u32 = 1;
    while (x <= 78) : (x += 1) {
        if (ps.get(x, 1) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found);
}

test "RadioButton native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("A", 0, &group);
    ra.native_paint = true;
    ra.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!ra.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
    ra.control.paint(&painter, ra.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "RadioButton native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("X", 0, &group); // native_paint = false (default)
    _ = ra.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    ra.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    ra.control.render(&s);
    try testing.expectEqualStrings("(", s.at(0, 0).glyph());
    try testing.expectEqualStrings("\xE2\x80\xA2", s.at(1, 0).glyph()); // "•" — selected, unperturbed
}

// ── native measure — indicator-box height via ctx.pixel ──────────────────────────────────────────

test "RadioButton: cell measure height = 1 (line_height, unchanged — revert-proof guard)" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("A", 0, &group);
    const d = ra.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "RadioButton: native measure height = max(checkbox_box_px, line_height + 2×control_pad)" {
    // Default PixelMetrics: checkbox_box_px=13, control_pad=4, line_height=8 → max(13, 16) = 16.
    const m = core.PixelMetrics{};
    const ctx = core.LayoutContext{ .textWidthFn = struct {
        fn tw(_: ?*const anyopaque, s: []const u8) u16 {
            return @intCast(s.len);
        }
    }.tw, .line_height = 8, .unit_w = 1, .unit_h = 1, .pixel = &m };
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("A", 0, &group);
    const d = ra.control.measure(.{ .w = 100, .h = 100 }, ctx);
    try testing.expectEqual(@as(u16, 16), d.h); // max(13, 8+8) = 16
}

test "RadioButton: native measure avail_h=0 returns zero height" {
    const m = core.PixelMetrics{};
    const ctx = core.LayoutContext{ .textWidthFn = struct {
        fn tw(_: ?*const anyopaque, s: []const u8) u16 {
            return @intCast(s.len);
        }
    }.tw, .line_height = 8, .unit_w = 1, .unit_h = 1, .pixel = &m };
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("A", 0, &group);
    const d = ra.control.measure(.{ .w = 100, .h = 0 }, ctx);
    try testing.expectEqual(@as(u16, 0), d.h);
}
