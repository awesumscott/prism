//! `Button` — an interactive leaf that ties together focus + routed input + the semantic action path.
//! It renders `[ label ]` (highlighted while focused), is focusable, and on Enter/Space invokes its own
//! `.invoke` action (cap-checked through `invokeAction`). Pass the action(s) at construction —
//! typically a static `&.{ .{ .verb = .invoke, .handler = ... } }` — so the slice stays valid.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Action = core.Action;
const CapSet = core.CapSet;

pub const Button = struct {
    control: Control,
    label: []const u8,
    fg: Color = .default,
    invoke_caps: CapSet = .{}, // caps the button presents when the user activates it (PUBLIC by default)

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Button = @fieldParentPtr("control", c);
        return .{ .kind = .button, .text = self.label };
    }

    pub fn init(label: []const u8, actions: []const Action) Button {
        return .{
            .control = .{ .vtable = &vtable, .role = .button, .name = label, .actions = actions, .on_key = onKey },
            .label = label,
        };
    }

    fn onKey(c: *Control, key: u21) bool {
        if (key == '\r' or key == '\n' or key == ' ') { // Enter / Space activate
            const self: *Button = @fieldParentPtr("control", c);
            invokeAction(c, .invoke, self.invoke_caps) catch {}; // denied ⇒ no effect (cap-gated)
            return true;
        }
        return false;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Button = @fieldParentPtr("control", c);
        // measure the chrome it actually draws ("[ " + label + " ]") through the context, so the unit
        // scales (cell: 2 + label + 2; pixel: the font advance of the whole string).
        const w: u16 = @min(ctx.textWidth("[ ") +| ctx.textWidth(self.label) +| ctx.textWidth(" ]"), avail.w);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Button = @fieldParentPtr("control", c);
        const r = c.rect;
        const end = r.x +| r.w;
        const col: Color = if (c.sem_state.focused) .yellow else self.fg; // focus cue (fg, diff-visible)
        var x = render.drawText(s, r.x, r.y, end, "[ ", col);
        x = render.drawText(s, x, r.y, end, self.label, col);
        _ = render.drawText(s, x, r.y, end, " ]", col);
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

var test_invoke_count: u32 = 0;
fn testInvokeHandler(_: *Control, _: ?*anyopaque) void {
    test_invoke_count += 1;
}

test "Button: maps to a native button widget carrying its label" {
    var b = Button.init("Go", &.{});
    const wgt = b.control.vtable.widget.?(&b.control);
    try testing.expectEqual(core.WidgetKind.button, wgt.kind);
    try testing.expect(std.mem.eql(u8, "Go", wgt.text));
}

test "Button: focusable, renders [ label ], Enter invokes its action (cap-checked)" {
    test_invoke_count = 0;
    var b = Button.init("Go", &.{.{ .verb = .invoke, .handler = testInvokeHandler }});
    _ = b.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), b.control.desired.w); // "[ Go ]" = "[ " + Go + " ]"
    b.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    var s = try Surface.init(testing.allocator, 6, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "[")); // chrome
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "G")); // label
    // Enter routes through on_key → invokeAction (public action) → handler runs
    try testing.expect(b.control.on_key.?(&b.control, '\r'));
    try testing.expectEqual(@as(u32, 1), test_invoke_count);
    try testing.expect(!b.control.on_key.?(&b.control, 'x')); // a non-activating key isn't consumed
}
