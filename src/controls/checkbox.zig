//! `Checkbox` — a focusable toggle. Renders `[x] label` / `[ ] label` (highlighted while focused), and
//! on Space/Enter flips its state. The flip runs through the SAME cap-checked `.toggle` semantic action
//! an agent would invoke (`invokeAction(.toggle)`), so the keyboard and the agent share one gated path
//! — and the built-in handler mirrors the new value into `sem_state.checked` (so render + the semantic
//! projection agree) and fires the optional `on_change` callback. Maps onto `Role.toggle` /
//! `State.checked` / `Verb.toggle`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const CapSet = core.CapSet;

pub const Checkbox = struct {
    /// The box glyphs (full prefix incl. trailing space). `on`/`off` should be equal display width so a
    /// toggle never reflows layout — measure reserves `max(on,off)` columns regardless. Unicode ballot
    /// boxes are width-1 (so the Unicode prefix is 2 cols vs ASCII's 4) — measure adapts automatically.
    pub const Marks = struct { off: []const u8, on: []const u8 };
    pub const ascii: Marks = .{ .off = "[ ] ", .on = "[x] " };
    pub const unicode: Marks = .{ .off = "☐ ", .on = "☑ " }; // U+2610 BALLOT BOX / U+2611 …WITH CHECK

    control: Control,
    label: []const u8,
    checked: bool = false,
    /// `null` ⇒ follow the library-wide glyph policy (`prism.glyphs`) — Unicode by default, ASCII when
    /// forced or when the backend detected a non-UTF-8 terminal. Set it to override one checkbox.
    marks: ?Marks = null,
    fg: Color = .default,
    invoke_caps: CapSet = .{}, // caps the keyboard presents when the user toggles (PUBLIC by default)
    on_change: ?*const fn (*Control, checked: bool, ctx: ?*anyopaque) void = null, // reaction to a toggle

    /// The marks this checkbox renders: its per-instance override, else the library policy's choice.
    /// Only `.unicode` has ballot boxes; `.cp437` (no ballot box) and `.ascii7` use `[ ]`/`[x]`.
    fn currentMarks(self: anytype) Marks {
        if (self.marks) |m| return m;
        return switch (core.glyphs.current()) {
            .unicode => unicode,
            .cp437, .ascii7 => ascii,
        };
    }

    // The toggle is auto-wired as a public `.toggle` action whose handler flips the state — so an agent
    // can drive the checkbox by verb, and the keyboard routes through the same action (below).
    const actions = [_]core.Action{.{ .verb = .toggle, .handler = toggleHandler }};
    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        return .{ .kind = .checkbox, .text = self.label, .checked = self.checked };
    }

    pub fn init(label: []const u8, checked: bool) Checkbox {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .toggle,
                .name = label,
                .actions = &actions,
                .sem_state = .{ .checked = checked },
                .on_key = onKey,
            },
            .label = label,
            .checked = checked,
        };
    }

    /// Set the checked state directly; mirrors `sem_state.checked`, repaints, and fires `on_change` —
    /// but only on an actual change (no spurious callback or invalidation).
    pub fn set(self: *Checkbox, v: bool) void {
        if (self.checked == v) return;
        self.checked = v;
        self.control.sem_state.checked = v;
        self.control.invalidate(.visual); // same width either way ⇒ repaint only
        if (self.on_change) |h| h(&self.control, v, self.control.ctx);
    }

    fn toggleHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Checkbox = @fieldParentPtr("control", c);
        self.set(!self.checked);
    }

    fn onKey(c: *Control, key: u21) bool {
        if (key == ' ' or key == '\r' or key == '\n') { // Space / Enter toggle
            const self: *Checkbox = @fieldParentPtr("control", c);
            invokeAction(c, .toggle, self.invoke_caps) catch {}; // cap-gated; the handler flips the state
            return true;
        }
        return false;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Checkbox = @fieldParentPtr("control", c);
        const m = self.currentMarks();
        // reserve the wider of the two marks so a toggle never reflows (handles uneven custom marks too)
        const box_w = @max(ctx.textWidth(m.off), ctx.textWidth(m.on));
        const w: u16 = @min(ctx.textWidth(self.label) +| box_w, avail.w);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        const r = c.rect;
        const end = r.x +| r.w;
        // Theme-resolved: focus → accent, otherwise the theme's fg (an explicit per-instance `fg`
        // override, ≠ .default, still wins).
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;
        const m = self.currentMarks();
        const box = if (self.checked) m.on else m.off;
        const x = render.drawText(s, r.x, r.y, end, box, col);
        _ = render.drawText(s, x, r.y, end, self.label, col);
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

var test_change_count: u32 = 0;
var test_last_value: bool = false;
fn testOnChange(_: *Control, v: bool, _: ?*anyopaque) void {
    test_change_count += 1;
    test_last_value = v;
}

test "Checkbox: maps to a native checkbox widget carrying its label + checked state" {
    var cb = Checkbox.init("On", true);
    const wgt = cb.control.vtable.widget.?(&cb.control);
    try testing.expectEqual(core.WidgetKind.checkbox, wgt.kind);
    try testing.expect(wgt.checked);
}

test "Checkbox: renders the box + label, measures '[x] ' + label" {
    var cb = Checkbox.init("Wrap", false);
    cb.marks = Checkbox.ascii; // pin ASCII (the default now follows the library-wide glyph policy)
    _ = cb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 8), cb.control.desired.w); // "[ ] " (4) + "Wrap" (4)
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), " ")); // unchecked ⇒ blank box
    try testing.expect(std.mem.eql(u8, s.at(4, 0).glyph(), "W")); // label after "[ ] "
    cb.set(true);
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "x")); // checked ⇒ "[x]"
}

test "Checkbox: Space toggles via the cap-checked action, mirrors sem_state, fires on_change" {
    test_change_count = 0;
    var cb = Checkbox.init("Wrap", false);
    cb.on_change = testOnChange;
    cb.control.needs_render = false; // observe the invalidation from the toggle
    try testing.expect(cb.control.on_key.?(&cb.control, ' ')); // Space consumed
    try testing.expect(cb.checked);
    try testing.expect(cb.control.sem_state.checked); // mirrored for render + projection
    try testing.expect(cb.control.needs_render); // repainted
    try testing.expectEqual(@as(u32, 1), test_change_count);
    try testing.expectEqual(true, test_last_value);
    try testing.expect(cb.control.on_key.?(&cb.control, '\r')); // Enter toggles back
    try testing.expect(!cb.checked);
    try testing.expectEqual(@as(u32, 2), test_change_count);
    // a non-activating key is not consumed and does not toggle
    try testing.expect(!cb.control.on_key.?(&cb.control, 'x'));
    try testing.expect(!cb.checked);
}

test "Checkbox: an agent drives it by verb (invokeAction .toggle), same as the keyboard" {
    var cb = Checkbox.init("Wrap", false);
    try invokeAction(&cb.control, .toggle, .{}); // public toggle ⇒ flips
    try testing.expect(cb.checked);
    try testing.expect(cb.control.sem_state.checked);
}

test "Checkbox: set() only fires/invalidates on an actual change" {
    test_change_count = 0;
    var cb = Checkbox.init("Wrap", true);
    cb.on_change = testOnChange;
    cb.control.needs_render = false;
    cb.set(true); // no change ⇒ silent
    try testing.expect(!cb.control.needs_render);
    try testing.expectEqual(@as(u32, 0), test_change_count);
}

test "Checkbox: follows the glyph tier — only .unicode gets the ballot box" {
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("Wrap", true);
    _ = cb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 12, .h = 1 });
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    core.glyphs.force(.unicode);
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "☑"));
    core.glyphs.force(.cp437); // CP437 has no ballot box ⇒ ASCII [x]
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "["));
    core.glyphs.force(.ascii7);
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "["));
}

test "Checkbox: Unicode marks measure 2 cols (vs ASCII's 4) and render the ballot box" {
    var cb = Checkbox.init("Wrap", false);
    cb.marks = Checkbox.unicode; // ☐ /☑ are width-1 ⇒ a 2-col prefix
    _ = cb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), cb.control.desired.w); // "☐ " (2) + "Wrap" (4)
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    var s = try Surface.init(testing.allocator, 6, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "☐")); // unchecked ballot box
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "W")); // label after "☐ "
    cb.set(true);
    cb.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "☑")); // checked ballot box
}
