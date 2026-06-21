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
    /// Bevel affordance (theming.md elevation). A one-row button has no box frame, so the bevel rides the
    /// bracket chrome: the leading `[ ` inks in the lit token, the trailing ` ]` in the shadowed one —
    /// the cell-grid analogue of a raised 3-D button. Default is `.raised` (the INTENTIONAL default-look
    /// change vs the old flat brackets) so a button reads as pressable; `.recessed` (the pressed look)
    /// inverts the two; `.flat` keeps the old single-color brackets. The label itself always inks fg/
    /// accent (it's content, not a bevel edge), so an explicit `fg` override and the focus cue are
    /// unaffected. Per-control by the red-team verdict.
    elevation: core.Elevation = .raised,
    /// Optional prism `Theme` override for the native-widget draw path. When set, a native backend that
    /// supports owner-draw (win32 BS_OWNERDRAW + WM_DRAWITEM) paints the button using this theme's color
    /// tokens instead of the OS visual style. `null` (default) = OS draws with the system visual style.
    /// Pointer must outlive the realize pass; typically `&theme.default`, `&theme.classic`, etc.
    theme: ?*const core.Theme = null,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Button = @fieldParentPtr("control", c);
        return .{ .kind = .button, .text = self.label, .theme = self.theme };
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
        // Theme-resolved: focus cue → the theme's accent (diff-visible); otherwise the theme's fg —
        // unless this button carries an explicit per-instance `fg` override (≠ .default).
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        // Precedence: focus (accent) wins, then pointer-hover (the theme's hover token), then base
        // fg/override. `hovered` is set on `sem_state` by whoever owns the pointer (compositor/native).
        const col: Color = if (c.sem_state.focused) s.theme.color(.accent) else if (c.sem_state.hovered) s.theme.color(.hover) else base;
        // The bracket chrome carries the bevel (a one-row button has no box frame). On the cell/ASCII
        // projection both brackets ink in ONE uniform color (`theme.bevelCell`) — a left/right bracket in
        // different colours only reads as a bug, and the old `trail = bevel_dark` vanished on a black bg.
        // An explicit `fg` override forces both to it (the escape hatch). The label always inks `col`
        // (fg/accent) — content, not a bevel edge. (Elevation light/dark is reserved for a pixel renderer.)
        const edge: Color = if (self.fg != .default) self.fg else s.theme.bevelCell();
        const lead = edge;
        const trail = edge;
        var x = render.drawText(s, r.x, r.y, end, "[ ", lead);
        x = render.drawText(s, x, r.y, end, self.label, col);
        _ = render.drawText(s, x, r.y, end, " ]", trail);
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

fn renderButton(b: *Button, s: *Surface) void {
    _ = b.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    b.control.arrange(.{ .x = 0, .y = 0, .w = s.w, .h = 1 });
    b.control.render(s);
}

test "Button: the default theme inks fg from the theme, focus from its accent" {
    var b = Button.init("Go", &.{});
    var s = try Surface.init(testing.allocator, 6, 1); // default theme (black/green hacker identity)
    defer s.deinit(testing.allocator);
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.green, s.at(2, 0).fg); // unfocused ⇒ theme fg (green)
    b.control.sem_state.focused = true;
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.yellow, s.at(2, 0).fg); // focused ⇒ theme accent (yellow)
}

test "Button: pointer hover inks the theme's hover token; focus still wins over hover" {
    var b = Button.init("Go", &.{});
    var s = try Surface.init(testing.allocator, 6, 1); // default theme: hover = cyan, accent = yellow
    defer s.deinit(testing.allocator);
    b.control.sem_state.hovered = true; // pointer over the button (set by whoever owns the pointer)
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.cyan, s.at(2, 0).fg); // hovered ⇒ theme hover (cyan)
    b.control.sem_state.focused = true; // focus + hover both set
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.yellow, s.at(2, 0).fg); // focus takes precedence over hover
}

test "Button: a SWAPPED theme drives the focus color end-to-end (the seam works)" {
    // Build a Surface carrying a custom theme whose accent ≠ the default's, render a focused Button,
    // and assert the focused cell carries the CUSTOM accent — proving the theme seam end-to-end.
    const custom = core.Theme{
        .bg = .blue,
        .fg = .cyan,
        .accent = .magenta, // ≠ default's .yellow
        .danger = .red,
        .hover = .white,
        .border = .cyan,
        .bevel_light = .white,
        .bevel_dark = .blue,
    };
    var b = Button.init("Go", &.{});
    var s = try Surface.init(testing.allocator, 6, 1);
    defer s.deinit(testing.allocator);
    s.theme = &custom; // swap the per-window appearance policy
    b.control.sem_state.focused = true;
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.magenta, s.at(2, 0).fg); // the custom accent reached the cell
    b.control.sem_state.focused = false;
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.cyan, s.at(2, 0).fg); // unfocused ⇒ the custom fg
}

test "Button: cell bevel is uniform — both brackets ink bevel_light (the ']'-invisible regression)" {
    // The metal bug: the trailing ' ]' inked `bevel_dark` (= black = bg) → the closing bracket was
    // INVISIBLE while the lit '[' showed. The cell/ASCII projection now inks BOTH brackets in one
    // uniform color (`theme.bevelCell` = bevel_light), elevation-independent, so '[' and ']' match.
    var b = Button.init("Go", &.{}); // default elevation = .raised
    var s = try Surface.init(testing.allocator, 6, 1); // default theme: bevel_light=white, bg=black
    defer s.deinit(testing.allocator);
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.white, s.at(0, 0).fg); // '[' leading bracket = bevelCell (white)
    try testing.expectEqual(core.Color.white, s.at(5, 0).fg); // ']' trailing bracket = SAME (was black=bg → invisible)
    try testing.expectEqual(core.Color.green, s.at(2, 0).fg); // label still inks the theme fg (green)
    // Elevation does NOT change the cell projection's bevel color — uniform regardless (was inverted).
    b.elevation = .recessed;
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.white, s.at(0, 0).fg); // still uniform bevelCell
    try testing.expectEqual(core.Color.white, s.at(5, 0).fg);
}

test "Button: an explicit per-instance fg overrides the theme (escape hatch)" {
    var b = Button.init("Go", &.{});
    b.fg = .red; // explicit override (≠ .default) wins over the theme's fg
    var s = try Surface.init(testing.allocator, 6, 1);
    defer s.deinit(testing.allocator);
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.red, s.at(2, 0).fg);
}
