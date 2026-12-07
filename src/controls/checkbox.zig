//! `Checkbox` — a focusable toggle. Renders `[x] label` / `[ ] label` (highlighted while focused), and
//! on Space/Enter flips its state. The flip runs through the SAME cap-checked `.toggle` semantic action
//! an agent would invoke (`invokeAction(.toggle)`), so the keyboard and the agent share one gated path
//! — and the built-in handler flips the state (render + the semantic projection both read it, the
//! projection through the `semChecked` hook) and fires the optional `on_change` callback. Maps onto `Role.toggle` /
//! `State.checked` / `Verb.toggle`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Keystroke = core.Keystroke;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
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
    /// The state. Read it with `isChecked()`; `set()` is the only writer (it repaints and fires `on_change`).
    /// Zig has no private fields, so the underscore marks it as not for direct use.
    _checked: bool = false,
    /// `null` ⇒ follow the library-wide glyph policy (`prism.glyphs`) — Unicode by default, ASCII when
    /// forced or when the backend detected a non-UTF-8 terminal. Set it to override one checkbox.
    marks: ?Marks = null,
    fg: Color = .default,
    /// Bevel affordance for the mark-box (the `[ ]`/`[x]` frame). On the CELL/ASCII projection a bevel is
    /// drawn in ONE uniform color (`theme.bevelCell`) regardless of `.raised`/`.recessed` — a two-tone
    /// `[`/`]` reads as a bug (the light/dark edge shading is a pixel-projection affordance). `.flat`
    /// (default) draws no bevel at all (brackets in the content `col`). Unicode marks (☐/☑) draw no
    /// brackets so the bevel only applies to ASCII marks.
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
    const vtable = Control.VTable{ .measure = measureFn, .arrange = core.noopArrange, .render = renderFn, .children = core.noopChildren, .widget = widgetFn, .paint = paintFn, .semChecked = semCheckedFn };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        return .{ .kind = .checkbox, .text = self.label, .checked = self._checked };
    }

    /// Recover the `*Checkbox` from its embedded control ONLY if `c` is genuinely one (its vtable matches). A host control
    /// that reports the same `WidgetKind` through its own descriptor returns null, so a native-widget consumer never
    /// `@fieldParentPtr`s into a struct that is not a Checkbox.
    pub fn fromControl(c: *Control) ?*Checkbox {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    pub fn init(label: []const u8, checked: bool) Checkbox {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .toggle,
                .name = label,
                .actions = &actions,
                .on_keystroke = onKeystroke,
            },
            .label = label,
            ._checked = checked,
        };
    }

    pub fn isChecked(self: *const Checkbox) bool {
        return self._checked;
    }

    fn semCheckedFn(c: *const Control) bool {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        return self._checked;
    }

    /// Set the checked state directly; repaints and fires `on_change` — but only on an actual change
    /// (no spurious callback or invalidation).
    pub fn set(self: *Checkbox, v: bool) void {
        if (self._checked == v) return;
        self._checked = v;
        self.control.invalidate(.visual); // same width either way ⇒ repaint only
        if (self.on_change) |h| h(&self.control, v, self.control.ctx);
    }

    fn toggleHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Checkbox = @fieldParentPtr("control", c);
        self.set(!self._checked);
    }

    /// Enter or Space.
    fn isActivate(ks: Keystroke) bool {
        return switch (ks) {
            .text => |cp| cp == ' ',
            .chord => |ch| ch.key == .enter,
        };
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        if (isActivate(ks)) { // Space / Enter toggle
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
        // Native: height = max(checkbox_box_px, line_height + 2×control_pad) so both the indicator
        // square and the text glyph have room. Cell: line_height unchanged.
        return .{ .w = w, .h = ctx.nativeIndicatorH(avail.h) };
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        const r = c.rect;
        const end = r.x +| r.w;
        // Theme-resolved: focus → accent, otherwise the theme's fg (an explicit per-instance `fg`
        // override, ≠ .default, still wins).
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const col: Color = if (c.focused and s.host_focused) s.theme.color(.accent) else base;
        const m = self.currentMarks();
        const box = if (self._checked) m.on else m.off;

        // Bevel: only meaningful on ASCII marks which have explicit `[` and `]` brackets. Unicode
        // ballot boxes (☐/☑) draw a single glyph with no separable frame edges — bevel is a no-op
        // on those. Discriminate by the first byte: ASCII `[` vs UTF-8 leading byte of ☐ (0xE2).
        const apply_bevel = self.elevation != .flat and m.off.len >= 4 and m.off[0] == '[';
        if (apply_bevel) {
            // Render `[` in lit color, inner mark + space in col, `]` in shadow color, trailing space in col.
            // `bv.light` = the "lit edge" color (top+left for raised, bottom+right for recessed per the
            // Elevation contract); the left bracket IS the left edge.
            // Cell/ASCII projection: both brackets ink in ONE uniform color (`theme.bevelCell`) — a
            // two-tone `[`/`]` reads as a bug, and the old `]`=bevel_dark vanished on a black bg.
            const edge = s.theme.bevelCell();
            var x = render.drawText(s, r.x, r.y, end, "[", edge);
            // inner mark: the glyph between the brackets of the current mark (`[x] `, `[*] `, ...)
            const inner: []const u8 = if (box.len >= 4 and box[0] == '[') box[1 .. box.len - 2] else " ";
            x = render.drawText(s, x, r.y, end, inner, col);
            x = render.drawText(s, x, r.y, end, "]", edge);
            // trailing space in col (part of the box prefix, separates from label)
            x = render.drawText(s, x, r.y, end, " ", col);
            _ = render.drawText(s, x, r.y, end, self.label, col);
        } else {
            // Default / Unicode marks: render the whole box string in col (no bevel = no bracket split).
            const x = render.drawText(s, r.x, r.y, end, box, col);
            _ = render.drawText(s, x, r.y, end, self.label, col);
        }
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native USER32 checkbox). DEFINING feature: a
    /// SUNKEN `checkbox_box_px` indicator box with a check glyph when checked, the proportional label to its
    /// right, and a focus ring when focused. No-op fallback when not engaged (cell path never regressed,
    /// `Theme.pixel == null` can't reach a primitive).
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Checkbox = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const bg_rgba = painter.resolveColor(theme.color(.bg), true);

        // 1) The indicator box — a sunken `checkbox_box_px` square, vertically centered at the left.
        const box: u32 = @min(@as(u32, m.checkbox_box_px), r.h);
        const box_y = r.y +| (r.h -| box) / 2;
        const box_rect = PixelRect{ .x = r.x, .y = box_y, .w = box, .h = box };
        // Sunken white-ish field for the box interior so the check reads against it.
        painter.fillRect(box_rect, pixel_surface.hoverFace(c, painter, theme, m, bg_rgba, false));
        const bevel = painter.bevelPairPx(theme, .raised);
        const light = bevel.light;
        const dark = bevel.dark; // calculated shadow
        painter.sunkenFrame(box_rect, light, dark, m.bevel_width);

        // 2) The check glyph — a `✓` (proportional/cell) inside the box when checked, in the fg/accent.
        const mark_color: Color = if (c.focused and painter.ps.host_focused) theme.color(.accent) else if (self.fg == .default) theme.color(.fg) else self.fg;
        const mark_rgba = painter.resolveColor(mark_color, false);
        if (self._checked) {
            const inset = @as(u32, m.bevel_width) +| 1;
            // Transparent: the box face is `hoverFace` (tinted while hovered), not the flat theme bg.
            painter.drawText(box_rect.x +| inset, box_rect.y +| inset, "x", mark_rgba, null);
        }

        // 3) The proportional label, to the right of the box (box + control_gap), vertically centered.
        const label_x = r.x +| box +| @as(u32, m.control_gap);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const label_y = r.y +| (r.h -| @min(lh, r.h)) / 2;
        painter.drawText(label_x, label_y, self.label, mark_rgba, bg_rgba);

        // 4) Focus ring around the whole control when focused.
        if (c.focused and painter.ps.host_focused) {
            const ring = painter.resolveColor(theme.color(.accent), false);
            painter.focusRing(r, ring, m.focus_ring_inset);
        }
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

test "Checkbox: Space toggles via the cap-checked action, derives the semantic state, fires on_change" {
    test_change_count = 0;
    var cb = Checkbox.init("Wrap", false);
    cb.on_change = testOnChange;
    cb.control.needs_render = false; // observe the invalidation from the toggle
    try testing.expect(cb.control.keystroke(Keystroke.char(' '))); // Space consumed
    try testing.expect(cb.isChecked());
    try testing.expect(cb.control.vtable.semChecked.?(&cb.control)); // derived for the projection
    try testing.expect(cb.control.needs_render); // repainted
    try testing.expectEqual(@as(u32, 1), test_change_count);
    try testing.expectEqual(true, test_last_value);
    try testing.expect(cb.control.keystroke(Keystroke.key(.enter))); // Enter toggles back
    try testing.expect(!cb.isChecked());
    try testing.expectEqual(@as(u32, 2), test_change_count);
    // a non-activating key is not consumed and does not toggle
    try testing.expect(!cb.control.keystroke(Keystroke.char('x')));
    try testing.expect(!cb.isChecked());
}

test "Checkbox: an agent drives it by verb (invokeAction .toggle), same as the keyboard" {
    var cb = Checkbox.init("Wrap", false);
    try invokeAction(&cb.control, .toggle, .{}); // public toggle ⇒ flips
    try testing.expect(cb.isChecked());
    try testing.expect(cb.control.vtable.semChecked.?(&cb.control));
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

test "Checkbox: cell bevel is uniform — both ASCII brackets ink bevelCell, elevation-independent" {
    // The cell/ASCII projection inks BOTH brackets in one color (theme.bevelCell = bevel_light): a
    // two-tone '['/']' reads as a bug, and the old shadow bracket (bevel_dark=black) vanished on the
    // black bg. Default theme: bevel_light=white. .recessed and .raised give IDENTICAL colors now.
    core.glyphs.force(.ascii7); // ensure ASCII marks are used
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("On", false);
    cb.elevation = .recessed;
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.white, s.at(0, 0).fg); // bevelCell (bevel_light)
    try testing.expectEqualStrings("]", s.at(2, 0).glyph());
    try testing.expectEqual(core.Color.white, s.at(2, 0).fg); // SAME uniform color (not two-tone)
    // .raised yields the IDENTICAL colors — elevation no longer recolors the cell projection.
    cb.elevation = .raised;
    cb.control.render(&s);
    try testing.expectEqual(core.Color.white, s.at(0, 0).fg);
    try testing.expectEqual(core.Color.white, s.at(2, 0).fg); // was bevel_dark=black (invisible) → now visible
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
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .magenta,
        .bevel_dark = .blue,
    };
    s.theme = &custom;
    cb.control.render(&s);
    // Cell projection: both brackets ink bevelCell = bevel_light = magenta (uniform, not two-tone).
    try testing.expectEqual(core.Color.magenta, s.at(0, 0).fg); // `[` = bevelCell = magenta
    try testing.expectEqual(core.Color.magenta, s.at(2, 0).fg); // `]` = SAME (was bevel_dark=blue)
}

// ── S5: native pixel paint — Checkbox (the USER32 BS_CHECKBOX: sunken box + check + label) ──────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

fn paintCb(cb: *Checkbox, ps: *PixelSurface, w: u16, h: u16) void {
    cb.control.native_paint = true;
    cb.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    cb.control.paint(&painter, cb.control.rect, &native_test_theme);
}

test "Checkbox native paint: sunken indicator box (shadow top/left), check glyph when checked" {
    var ps_off = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_off.deinit(testing.allocator);
    var cb_off = Checkbox.init("On", false);
    paintCb(&cb_off, &ps_off, 80, 16);
    // The box is sunken: its top-left band reads the bevel_dark (shadow). box_y centers a 13px box in 16px.
    const lit = rgbaOf(.cyan); // bevel_light
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    const box_y: u32 = (16 - 13) / 2;
    try testing.expectEqual(shadow, ps_off.get(0, box_y)); // box top-left → shadow (sunken)

    // Checked: a check glyph (theme fg green) inks inside the box; unchecked: no fg pixel inside the box.
    var ps_on = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_on.deinit(testing.allocator);
    var cb_on = Checkbox.init("On", true);
    paintCb(&cb_on, &ps_on, 80, 16);
    const fg = rgbaOf(.green);
    var found_on = false;
    var found_off = false;
    var y: u32 = box_y;
    while (y < box_y + 13) : (y += 1) {
        var x: u32 = 0;
        while (x < 13) : (x += 1) {
            if (ps_on.get(x, y) == fg) found_on = true;
            if (ps_off.get(x, y) == fg) found_off = true;
        }
    }
    try testing.expect(found_on); // check mark present when checked
    try testing.expect(!found_off); // no check mark when unchecked
}

test "Checkbox native paint: focused draws a focus ring in the accent color" {
    var ps = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps.deinit(testing.allocator);
    var cb = Checkbox.init("On", false);
    cb.control.focused = true;
    paintCb(&cb, &ps, 80, 16);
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

test "Checkbox native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps.deinit(testing.allocator);
    var cb = Checkbox.init("On", true);
    cb.control.native_paint = true;
    cb.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!cb.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
    cb.control.paint(&painter, cb.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Checkbox native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("Wrap", false); // native_paint = false (default)
    cb.marks = Checkbox.ascii;
    _ = cb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 1 });
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph()); // unchecked box, unperturbed
    try testing.expectEqualStrings("W", s.at(4, 0).glyph()); // label after "[ ] "
}

// ── native measure — indicator-box height via ctx.pixel ──────────────────────────────────────────

test "Checkbox: cell measure height = 1 (line_height, unchanged — revert-proof guard)" {
    var cb = Checkbox.init("Opt", false);
    const d = cb.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Checkbox: native measure height = max(checkbox_box_px, line_height + 2×control_pad)" {
    // Default PixelMetrics: checkbox_box_px=13, control_pad=4, line_height=8 → max(13, 16) = 16.
    const m = core.PixelMetrics{};
    const ctx = core.LayoutContext{ .textWidthFn = struct {
        fn tw(_: ?*const anyopaque, s: []const u8) u16 {
            return @intCast(s.len);
        }
    }.tw, .line_height = 8, .unit_w = 1, .unit_h = 1, .pixel = &m };
    var cb = Checkbox.init("Opt", false);
    const d = cb.control.measure(.{ .w = 100, .h = 100 }, ctx);
    try testing.expectEqual(@as(u16, 16), d.h); // max(13, 8+8) = 16
}

test "Checkbox: native measure avail_h=0 returns zero height" {
    const m = core.PixelMetrics{};
    const ctx = core.LayoutContext{ .textWidthFn = struct {
        fn tw(_: ?*const anyopaque, s: []const u8) u16 {
            return @intCast(s.len);
        }
    }.tw, .line_height = 8, .unit_w = 1, .unit_h = 1, .pixel = &m };
    var cb = Checkbox.init("Opt", false);
    const d = cb.control.measure(.{ .w = 100, .h = 0 }, ctx);
    try testing.expectEqual(@as(u16, 0), d.h);
}

// ── hover face (01M8QEP4J): the indicator box fill mixes toward the theme's `hover` role ──────────

fn hoverCbTheme(mix: u8) core.Theme {
    var t = native_test_theme;
    t.hover = .red; // distinct from bg, so the mix is not a no-op
    t.pixel = .{ .hover_mix = mix };
    return t;
}

// 96x24 surface with the painter clipped to all of it and the control in its 80x16 corner, so "byte-equal
// outside the rect" checks bleed rather than a clip artifact.
fn paintCbHover(cb: *Checkbox, th: *const core.Theme) !PixelSurface {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    cb.control.native_paint = true;
    cb.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    cb.control.paint(&painter, cb.control.rect, th);
    return ps;
}

test "Checkbox hover face: the indicator box fill is mixed toward `hover`; the rest, and outside the rect, is not" {
    const th = hoverCbTheme(64);
    var plain = Checkbox.init("On", false);
    var hov = Checkbox.init("On", false);
    hov.control.sem_state.hovered = true;
    var a = try paintCbHover(&plain, &th);
    defer a.deinit(testing.allocator);
    var b = try paintCbHover(&hov, &th);
    defer b.deinit(testing.allocator);

    const bg = rgbaOf(.black);
    const mixed = pixel_surface.lerpRgba(bg, rgbaOf(.red), 64, 256);
    try testing.expect(mixed != bg);
    try testing.expectEqual(bg, a.get(8, 6)); // interior of the box (bevel 2 px, glyph absent: unchecked)
    try testing.expectEqual(mixed, b.get(8, 6));
    var y: u32 = 0;
    while (y < 24) : (y += 1) {
        var x: u32 = 0;
        while (x < 96) : (x += 1) {
            const in_box = x < 13 and y >= 1 and y < 14;
            if (!in_box) try testing.expectEqual(a.get(x, y), b.get(x, y)); // label, edges, outside: unchanged
        }
    }
}

test "Checkbox hover face: hover_mix 0 and disabled paint their un-hovered pixels; focus ring stays beside the tinted face" {
    var hov = Checkbox.init("On", true);
    hov.control.sem_state.hovered = true;
    var plain = Checkbox.init("On", true);
    const th0 = hoverCbTheme(0);
    var a = try paintCbHover(&plain, &th0);
    defer a.deinit(testing.allocator);
    var b = try paintCbHover(&hov, &th0);
    defer b.deinit(testing.allocator);
    try testing.expectEqualSlices(u32, a.pixels, b.pixels);

    const th = hoverCbTheme(64);
    var dis = Checkbox.init("On", true);
    dis.control.sem_state.disabled = true;
    var dis_hov = Checkbox.init("On", true);
    dis_hov.control.sem_state.disabled = true;
    dis_hov.control.sem_state.hovered = true;
    var c = try paintCbHover(&dis, &th);
    defer c.deinit(testing.allocator);
    var d = try paintCbHover(&dis_hov, &th);
    defer d.deinit(testing.allocator);
    try testing.expectEqualSlices(u32, c.pixels, d.pixels);

    var foc = Checkbox.init("On", false);
    foc.control.focused = true;
    var foc_hov = Checkbox.init("On", false);
    foc_hov.control.focused = true;
    foc_hov.control.sem_state.hovered = true;
    var e = try paintCbHover(&foc, &th);
    defer e.deinit(testing.allocator);
    var f = try paintCbHover(&foc_hov, &th);
    defer f.deinit(testing.allocator);
    const accent = rgbaOf(.yellow);
    var ring = false;
    var x: u32 = 1;
    while (x <= 78) : (x += 1) {
        try testing.expectEqual(e.get(x, 1), f.get(x, 1));
        if (f.get(x, 1) == accent) ring = true;
    }
    try testing.expect(ring);
    try testing.expect(e.get(8, 6) != f.get(8, 6)); // face tinted
}

test "Checkbox: wires on_keystroke; Enter and Space activate, other keys do not" {
    var cb = Checkbox.init("Wrap", false);
    try testing.expect(cb.control.on_keystroke != null);
    try testing.expect(cb.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(cb.isChecked());
    try testing.expect(cb.control.keystroke(Keystroke.char(' ')));
    try testing.expect(!cb.isChecked());
    try testing.expect(cb.control.keystroke(Keystroke.with(.enter, .{ .alt = true })));
    try testing.expect(cb.isChecked());
    try testing.expect(!cb.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expect(!cb.control.keystroke(Keystroke.char(0xF003)));
    try testing.expect(!cb.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expect(cb.isChecked());
}

test "Checkbox native paint: the check mark is ink over the hovered box face, not a flat bg block (01M970B8K)" {
    const th = hoverCbTheme(64);
    var cb = Checkbox.init("On", true);
    cb.control.sem_state.hovered = true;
    var ps = try paintCbHover(&cb, &th);
    defer ps.deinit(testing.allocator);
    const mixed = pixel_surface.lerpRgba(rgbaOf(.black), rgbaOf(.red), 64, 256); // the hovered face
    const mark = rgbaOf(.green);
    var ink: usize = 0;
    // The box interior (13 px box at y = 1, a 2 px bevel): the face colour or the mark, nothing else.
    var y: u32 = 3;
    while (y < 12) : (y += 1) {
        var x: u32 = 2;
        while (x < 11) : (x += 1) {
            const p = ps.get(x, y);
            if (p == mark) {
                ink += 1;
                continue;
            }
            try testing.expectEqual(mixed, p);
        }
    }
    try testing.expect(ink > 0);
}

test "Checkbox: a custom [*] mark bevels with its own inner glyph, not a literal x (01M970B92)" {
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = .auto;
    var cb = Checkbox.init("On", true);
    cb.marks = .{ .off = "[ ] ", .on = "[*] " };
    cb.elevation = .raised;
    _ = cb.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    cb.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    cb.control.render(&s);
    try testing.expectEqualStrings("*", s.at(1, 0).glyph());
}
