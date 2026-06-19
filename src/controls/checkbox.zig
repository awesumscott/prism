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
    /// Bevel affordance for the mark-box (the `[ ]`/`[x]` frame). `.flat` (default) keeps the current
    /// single-color brackets — no change for existing callers. `.recessed` inks the `[` in the theme's
    /// `bevel_dark` token and `]` in `bevel_light` — the sunken-inset read that signals "this is a
    /// pressable input field". `.raised` inverts (rarely useful, but symmetric with Button/Border).
    /// Unicode marks (☐/☑) draw no brackets so the bevel only applies to ASCII marks.
    /// The label always inks its own `col` (fg/accent), unaffected by the bevel — per Button/Border.
    elevation: core.Elevation = .flat,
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

        // Bevel: only meaningful on ASCII marks which have explicit `[` and `]` brackets. Unicode
        // ballot boxes (☐/☑) draw a single glyph with no separable frame edges — bevel is a no-op
        // on those. Discriminate by the first byte: ASCII `[` vs UTF-8 leading byte of ☐ (0xE2).
        const apply_bevel = self.elevation != .flat and m.off.len >= 4 and m.off[0] == '[';
        if (apply_bevel) {
            // Render `[` in lit color, inner mark + space in col, `]` in shadow color, trailing space in col.
            // `bv.light` = the "lit edge" color (top+left for raised, bottom+right for recessed per the
            // Elevation contract); the left bracket IS the left edge.
            const bv = s.theme.bevel(self.elevation);
            // `[` = left edge → lit color (raised: bevel_light; recessed: bevel_dark)
            var x = render.drawText(s, r.x, r.y, end, "[", bv.light);
            // inner mark: the char between [ and ] — `' '` (unchecked) or `'x'` (checked)
            const inner: []const u8 = if (self.checked) "x" else " ";
            x = render.drawText(s, x, r.y, end, inner, col);
            // `]` = right edge → shadow color (raised: bevel_dark; recessed: bevel_light)
            x = render.drawText(s, x, r.y, end, "]", bv.dark);
            // trailing space in col (part of the box prefix, separates from label)
            x = render.drawText(s, x, r.y, end, " ", col);
            _ = render.drawText(s, x, r.y, end, self.label, col);
        } else {
            // Default / Unicode marks: render the whole box string in col (no bevel = no bracket split).
            const x = render.drawText(s, r.x, r.y, end, box, col);
            _ = render.drawText(s, x, r.y, end, self.label, col);
        }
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

// ── bevel tests ───────────────────────────────────────────────────────────────────────────────────

test "Checkbox: .recessed bevel inks `[` in bevel_dark and `]` in bevel_light (ASCII marks)" {
    // default theme: bevel_light=white, bevel_dark=black.
    // .recessed: lit = bevel_dark (black), dark = bevel_light (white).
    // `[` = left edge = lit → bevel_dark = black.
    // `]` = right edge = shadow → bevel_light = white.
    core.glyphs.force(.ascii7); // ensure ASCII marks are used
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("On", false);
    cb.elevation = .recessed;
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    // `[` at cell 0: lit edge for recessed = bevel_dark = black
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.black, s.at(0, 0).fg); // bevel_dark
    // `]` at cell 2: shadow edge for recessed = bevel_light = white
    try testing.expectEqualStrings("]", s.at(2, 0).glyph());
    try testing.expectEqual(core.Color.white, s.at(2, 0).fg); // bevel_light
}

test "Checkbox: .raised bevel inks `[` in bevel_light and `]` in bevel_dark (ASCII marks)" {
    // .raised: lit = bevel_light (white), dark = bevel_dark (black).
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("On", false);
    cb.elevation = .raised;
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    try testing.expectEqual(core.Color.white, s.at(0, 0).fg); // `[` = lit = bevel_light
    try testing.expectEqual(core.Color.black, s.at(2, 0).fg); // `]` = shadow = bevel_dark
}

test "Checkbox: .flat bevel keeps single-color brackets (no bevel, backward-compatible)" {
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("On", false);
    // elevation = .flat (default): no bevel applied
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    // both brackets use the theme fg (same color, no bevel split)
    const fg = core.default_theme.color(.fg); // green
    try testing.expectEqual(fg, s.at(0, 0).fg); // `[` = fg color (no bevel)
    try testing.expectEqual(fg, s.at(2, 0).fg); // `]` = fg color (no bevel)
}

test "Checkbox: bevel is no-op on Unicode marks (no brackets to split)" {
    // Unicode marks (☐/☑) don't have `[`/`]` brackets; elevation should not crash or corrupt.
    core.glyphs.force(.unicode);
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("On", false);
    cb.elevation = .recessed; // recessed on Unicode: no-op (no brackets detected)
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    // The Unicode ballot box renders at cell 0 (not '[')
    try testing.expectEqualStrings("☐", s.at(0, 0).glyph());
}

test "Checkbox: bevel theme tokens come from the surface theme (theme drives bevel)" {
    // Swap to a custom theme with distinct bevel tokens; the bevel must use those.
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("Ok", false);
    cb.elevation = .raised;
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    const custom = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .magenta, .bevel_dark = .blue,
    };
    s.theme = &custom;
    cb.control.render(&s);
    // raised: lit = bevel_light = magenta (for `[`); shadow = bevel_dark = blue (for `]`)
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // `[` lit = magenta
    try testing.expectEqual(core.Color.blue, s.at(2, 0).fg);    // `]` shadow = blue
}
