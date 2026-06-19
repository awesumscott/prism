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
const Signal = @import("../reactivity/reactivity.zig").Signal;
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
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
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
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
