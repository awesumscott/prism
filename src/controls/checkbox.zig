//! `Checkbox` — a focusable toggle. Renders `[x] label` / `[ ] label` (highlighted while focused), and
//! on Space/Enter flips its state. The flip runs through the SAME cap-checked `.toggle` semantic action
//! an agent would invoke (`invokeAction(.toggle)`), so the keyboard and the agent share one gated path
//! — and the built-in handler mirrors the new value into `sem_state.checked` (so render + the semantic
//! projection agree) and fires the optional `on_change` callback. Maps onto `Role.toggle` /
//! `State.checked` / `Verb.toggle`.

const std = @import("std");
const core = @import("../core/core.zig");
const text = @import("../text/text.zig");
const render = @import("../render/render.zig");
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const CapSet = core.CapSet;

pub const Checkbox = struct {
    control: Control,
    label: []const u8,
    checked: bool = false,
    fg: Color = .default,
    invoke_caps: CapSet = .{}, // caps the keyboard presents when the user toggles (PUBLIC by default)
    on_change: ?*const fn (*Control, checked: bool) void = null, // app reaction to a committed toggle

    // The toggle is auto-wired as a public `.toggle` action whose handler flips the state — so an agent
    // can drive the checkbox by verb, and the keyboard routes through the same action (below).
    const actions = [_]core.Action{.{ .verb = .toggle, .handler = toggleHandler }};
    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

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
        if (self.on_change) |h| h(&self.control, v);
    }

    fn toggleHandler(c: *Control) void {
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

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *Checkbox = @fieldParentPtr("control", c);
        const w: u16 = @min(text.displayWidth(self.label) +| 4, avail.w); // "[x] " + label
        return .{ .w = w, .h = if (avail.h == 0) 0 else 1 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        const r = c.rect;
        const end = r.x +| r.w;
        const col: Color = if (c.sem_state.focused) .yellow else self.fg; // focus cue (fg, diff-visible)
        const box = if (self.checked) "[x] " else "[ ] ";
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
fn testOnChange(_: *Control, v: bool) void {
    test_change_count += 1;
    test_last_value = v;
}

test "Checkbox: renders the box + label, measures '[x] ' + label" {
    var cb = Checkbox.init("Wrap", false);
    _ = cb.control.measure(.{ .w = 40, .h = 1 });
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
