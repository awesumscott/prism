//! `Button` — an interactive leaf that ties together focus + routed input + the semantic action path.
//! It renders `[ label ]` (highlighted while focused), is focusable, and on Enter/Space invokes its own
//! `.invoke` action (cap-checked through `invokeAction`). Pass the action(s) at construction —
//! typically a static `&.{ .{ .verb = .invoke, .handler = ... } }` — so the slice stays valid.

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
const Action = core.Action;
const CapSet = core.CapSet;

pub const Button = struct {
    control: Control,
    label: []const u8,
    fg: Color = .default,
    invoke_caps: CapSet = .{}, // caps the button presents when the user activates it (PUBLIC by default)
    /// Bevel affordance (Enix's theming.md elevation). A one-row button has no box frame, so the bevel rides the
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

    const vtable = Control.VTable{ .measure = measureFn, .arrange = core.noopArrange, .render = renderFn, .children = core.noopChildren, .widget = widgetFn, .paint = paintFn };

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const Button = @fieldParentPtr("control", c);
        return .{ .kind = .button, .text = self.label, .theme = self.theme };
    }

    /// Recover the `*Button` from its embedded control ONLY if `c` is genuinely one (its vtable matches). A host control
    /// that reports the same `WidgetKind` through its own descriptor returns null, so a native-widget consumer never
    /// `@fieldParentPtr`s into a struct that is not a Button.
    pub fn fromControl(c: *Control) ?*Button {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    pub fn init(label: []const u8, actions: []const Action) Button {
        return .{
            .control = .{ .vtable = &vtable, .role = .button, .name = label, .actions = actions, .on_keystroke = onKeystroke },
            .label = label,
        };
    }

    /// Enter or Space.
    fn isActivate(ks: Keystroke) bool {
        return switch (ks) {
            .text => |cp| cp == ' ',
            .chord => |ch| ch.key == .enter,
        };
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        if (isActivate(ks)) { // Enter / Space activate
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
        // Native: add bevel stroke + interior padding to the line height so the bevel frame doesn't
        // eat into the text area (the "sliver button" fix). Cell: line_height unchanged (bracket
        // chrome fits in one row). See LayoutContext.nativeControlH for the formula.
        return .{ .w = w, .h = ctx.nativeControlH(avail.h) };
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
        const col: Color = if (c.focused and s.host_focused) s.theme.color(.accent) else if (c.sem_state.hovered) s.theme.color(.hover) else base;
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

    /// Pixel-paint vtable body (rendering Projection 2 — the FIRST real native control). Draws a graphical
    /// native-looking button: a beveled (raised) or sunken (pressed) frame, a subtle face gradient, the
    /// label in centered text, and a focus ring when focused — all composed from the S2 `PixelPainter`
    /// primitives, dimensioned by S3's `Theme.pixel` (`PixelMetrics`), colored by S3's `Theme.bevel`.
    ///
    /// SELECTABILITY: this runs only when `paintEngages` is true (opt-in + pixel theme). When the theme is
    /// cell-only it FALLS BACK to the CellAdapter rasterization of the cell `render` — so the cell path is
    /// never regressed, and a cell-only `Theme.pixel == null` cannot reach the pixel primitives below (the
    /// `m` unwrap would otherwise be unsound). The pixel backend's `paintControl` already invokes this only
    /// for controls that `hasPaint()`; the theme-gate here is what makes the dispatch dual-MODE, not just
    /// dual-PATH.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Button = @fieldParentPtr("control", c);
        // Shared native-paint preamble (Dual-MODE gate + rect + metrics). `null` ⇒ paint doesn't engage
        // (cell-only theme / opt-out) or zero-area ⇒ leave the CellAdapter cell-render fallback intact.
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const pressed = c.sem_state.checked; // a momentary "armed/pressed" affordance rides `checked`
        const elevation: core.Elevation = if (pressed) .recessed else .raised;
        // S3 `Theme.bevel(elevation)` ALREADY resolves which token reads as lit vs shadowed for this
        // elevation (`.recessed` swaps bevel_light/bevel_dark). So `bv.light` is the color to place on the
        // TOP/LEFT edges and `bv.dark` on BOTTOM/RIGHT — for BOTH elevations — via the plain `bevelFrame`
        // (top/left = arg `light`). We do NOT also call `sunkenFrame`: that would invert a second time and
        // cancel the theme's inversion. (The S2 `sunkenFrame` is the spelling for a control that resolves
        // `.raised` colors and wants the geometry to do the flip; here the THEME does it.)
        // bevelPairPx resolves the lit edge from `bevel_light` and CALCULATES the shadow (shade), and for
        // `.recessed` swaps them — so the convex/concave placement is correct for either elevation in one call.
        const bv = painter.bevelPairPx(theme, elevation);
        const edge_tl = bv.light; // top/left
        const edge_br = bv.dark; // bottom/right
        // The lit highlight color (always the raised-sense light) drives the convex/concave face gradient.
        const light = painter.bevelPairPx(theme, .raised).light;

        // 1) Face fill / subtle gradient. The interior (inside the bevel stroke) carries the button face —
        //    a top→bottom gradient from the bg's lit edge toward bg gives the classic convex sheen; pressed
        //    flips the ramp so the face reads concave. Drawn first so the bevel + label sit on top.
        const bg_rgba = painter.fill(theme, .bg);
        // Hover tints the LIT stop (the face's bright end) toward the theme's `hover` role; pressed wins.
        const lit_stop = pixel_surface.hoverFace(c, painter, theme, m, light, pressed);
        const face_top = if (pressed) bg_rgba else lit_stop;
        const face_bot = if (pressed) lit_stop else bg_rgba;
        painter.gradientFill(r, face_top, face_bot, .vertical);

        // 2) The bevel frame at the theme's bevel_width. `bevelFrame` places arg1 (lit) on top/left, arg2
        //    (shadow) on bottom/right; the theme's elevation resolution already chose which token is which,
        //    so raised reads convex and pressed reads concave from one call site.
        painter.bevelFrame(r, edge_tl, edge_br, m.bevel_width);

        // 3) The label, centered, in the theme's fg (accent when focused — the diff-visible focus cue,
        //    matching the cell render's precedence). Text via the painter's font metrics: a
        //    self-contained path needing no caller-owned atlas. (Swapping in `drawTextProportional` for the
        //    proportional look is a later refinement once a Button carries/derives an atlas — see S8/adoption.)
        const label_color: Color = if (c.focused and painter.ps.host_focused)
            theme.color(.accent)
        else if (self.fg != .default)
            self.fg
        else
            theme.color(.fg);
        const label_rgba = painter.resolveColor(label_color, false);
        const ch = @as(u32, painter.ps.metrics.line_height);
        const text_w = @as(u32, painter.ps.metrics.textWidth(self.label));
        // Center within the inner face (inset by the bevel + the theme's control padding). A press nudges
        // the label down/right by 1px (the depressed-key affordance), as long as room remains.
        const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
        const inner_w = r.w -| (2 *| pad);
        const inner_h = r.h -| (2 *| pad);
        const off_x = pixel_surface.centerOffset(inner_w, text_w);
        const off_y = pixel_surface.centerOffset(inner_h, ch);
        const nudge: u32 = if (pressed) 1 else 0;
        const tx = r.x +| pad +| off_x +| nudge;
        const ty = r.y +| pad +| off_y +| nudge;
        // Transparent: the face is a gradient, so a flat `bg` block behind the glyphs would show as a box.
        painter.drawText(tx, ty, self.label, label_rgba, null);

        // 4) Focus ring — the keyboard-focus affordance, inset by the theme's focus_ring metrics, drawn LAST
        //    so it sits above the face + label. Only when focused.
        if (c.focused and painter.ps.host_focused) {
            const ring = painter.ink(theme, .accent);
            painter.focusRing(r, ring, m.focus_ring_inset);
        }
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
    // Enter routes through on_keystroke → invokeAction (public action) → handler runs
    try testing.expect(b.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), test_invoke_count);
    try testing.expect(!b.control.keystroke(Keystroke.char('x'))); // a non-activating key isn't consumed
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
    b.control.focused = true;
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
    b.control.focused = true; // focus + hover both set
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
    b.control.focused = true;
    renderButton(&b, &s);
    try testing.expectEqual(core.Color.magenta, s.at(2, 0).fg); // the custom accent reached the cell
    b.control.focused = false;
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

// ── Surface.host_focused — the visual half of the focus gate (focus-model.md; 01KZTV1BY) ──────────
//
// The cell-render consumption point's own paired test: the SAME focused Button tree, rendered into
// two Surfaces differing ONLY in `host_focused`, and a third genuinely-unfocused control as the
// negative's cross-check (a "they differ" assertion alone would pass on ANY pixel change, so the
// unfocused-surface leg must MATCH an actually-unfocused render, not merely differ from the lit one).
// Revert-proof: deleting `and s.host_focused` from `renderFn`'s `col` expression makes the backgrounded
// leg equal the focused-lit leg instead of the truly-unfocused one, failing the match below.

test "Button: renderFn reads the conjunction — host_focused=false suppresses the cue and MATCHES a genuinely-unfocused render" {
    var s_focused_owner = try Surface.init(testing.allocator, 6, 1); // focused=true, host_focused=true (default)
    defer s_focused_owner.deinit(testing.allocator);
    var b_owner = Button.init("Go", &.{});
    b_owner.control.focused = true;
    renderButton(&b_owner, &s_focused_owner);

    var s_focused_bg = try Surface.init(testing.allocator, 6, 1); // focused=true, but a BACKGROUNDED window
    defer s_focused_bg.deinit(testing.allocator);
    s_focused_bg.host_focused = false;
    var b_bg = Button.init("Go", &.{});
    b_bg.control.focused = true;
    renderButton(&b_bg, &s_focused_bg);

    var s_unfocused = try Surface.init(testing.allocator, 6, 1); // the cursor genuinely moved away
    defer s_unfocused.deinit(testing.allocator);
    var b_away = Button.init("Go", &.{}); // control.focused left at its default (false) — DISTINCT instance
    renderButton(&b_away, &s_unfocused);

    // POSITIVE: the cue-bearing cell (the label, x=2) really differs between the two `focused=true` trees —
    // proving `host_focused` genuinely gates the ink, not a no-op.
    try testing.expect(!std.meta.eql(s_focused_owner.at(2, 0), s_focused_bg.at(2, 0)));
    try testing.expectEqual(core.Color.yellow, s_focused_owner.at(2, 0).fg); // the owner sees the accent cue

    // NEGATIVE (the one a "they differ" check alone would miss): the backgrounded-but-focused surface
    // is not just DIFFERENT from the lit one, it is IDENTICAL to a surface whose control was never
    // focused at all — the cue is genuinely absent, not merely recolored.
    try testing.expect(std.meta.eql(s_focused_bg.at(2, 0), s_unfocused.at(2, 0)));
    try testing.expectEqual(core.Color.green, s_focused_bg.at(2, 0).fg); // theme fg, same as the truly-unfocused cell
}

// ── native measure — chrome-inclusive height via ctx.pixel (the "sliver button" fix) ──────────────
//
// The native measure pivot: when LayoutContext carries PixelMetrics, measureFn returns
// line_height + 2×(bevel_width + control_pad) so the bevel frame + interior padding have room.
// The cell measure is UNCHANGED (pixel=null → line_height=1).

test "Button: cell measure height = 1 (line_height, unchanged by pixel field)" {
    // Revert-proof: the cell context must ALWAYS return h=1 regardless of any new field.
    var b = Button.init("Go", &.{});
    const d = b.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Button: native measure height = line_height + 2×(bevel_width + control_pad) (the sliver fix)" {
    // Default PixelMetrics: bevel_width=2, control_pad=4 → 8 + 2×6 = 20 px.
    const m = core.PixelMetrics{};
    const ctx = core.LayoutContext{ .textWidthFn = struct {
        fn tw(_: ?*const anyopaque, s: []const u8) u16 {
            return @intCast(s.len);
        }
    }.tw, .line_height = 8, .unit_w = 1, .unit_h = 1, .pixel = &m };
    var b = Button.init("Go", &.{});
    const d = b.control.measure(.{ .w = 100, .h = 100 }, ctx);
    try testing.expectEqual(@as(u16, 20), d.h); // 8 + 2*(2+4) = 20 px
}

test "Button: native measure with avail_h=0 returns zero height (zero-height contract)" {
    const m = core.PixelMetrics{};
    const ctx = core.LayoutContext{ .textWidthFn = struct {
        fn tw(_: ?*const anyopaque, s: []const u8) u16 {
            return @intCast(s.len);
        }
    }.tw, .line_height = 8, .unit_w = 1, .unit_h = 1, .pixel = &m };
    var b = Button.init("Go", &.{});
    const d = b.control.measure(.{ .w = 100, .h = 0 }, ctx);
    try testing.expectEqual(@as(u16, 0), d.h);
}

// ── S4: native pixel paint — the first real native control (rendering Projection 2) ───────────────
//
// These tests drive the OPTIONAL `paint` vtable into a `PixelSurface` and assert the graphical
// affordances (bevel edges, label ink, focus ring, sunken-when-pressed). The dual-mode invariant is
// guarded too: the cell `render` is unchanged, and a cell-only theme never engages native paint.

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

// A prism Theme with DISTINCT bevel/accent/fg cell colors so each pixel edge is identifiable, plus a
// non-null `PixelMetrics` (pixel mode enabled). resolveColor maps these through the fixed default_palette.
const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .cyan, // raised top/left edge
    .bevel_dark = .red, // raised bottom/right edge
    .pixel = .{}, // pixel metrics at defaults → native paint is theme-eligible
};

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

// Drive a Button's native `paint` into a fresh PixelSurface. Arranges the button at `(0,0,w,h)` in
// PIXEL coordinates (the pixel backend's arrange unit) and dispatches paintFn directly.
fn paintNative(b: *Button, ps: *PixelSurface, w: u16, h: u16) void {
    b.control.native_paint = true;
    b.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    b.control.paint(&painter, b.control.rect, &native_test_theme);
}

test "Button native paint: a raised bevel — lit top/left edge, shadow bottom/right edge, label inked" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Button.init("Go", &.{});
    paintNative(&b, &ps, 48, 24);

    const lit = rgbaOf(.cyan); // bevel_light (raised top/left)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated darken (raised bottom/right)
    // Top-left corner pixel is on BOTH the top band and the left band → lit.
    try testing.expectEqual(lit, ps.get(0, 0));
    try testing.expectEqual(lit, ps.get(5, 0)); // along the top edge
    try testing.expectEqual(lit, ps.get(0, 5)); // along the left edge
    // Bottom-right corner is on the bottom + right bands → shadow.
    try testing.expectEqual(shadow, ps.get(47, 23));
    try testing.expectEqual(shadow, ps.get(40, 23)); // bottom edge
    try testing.expectEqual(shadow, ps.get(47, 18)); // right edge
    // The label is inked SOMEWHERE in the interior (unfocused ⇒ theme fg = green). Scan the central band.
    const label = rgbaOf(.green);
    var found_label = false;
    var y: u32 = 8;
    while (y < 16 and !found_label) : (y += 1) {
        var x: u32 = 8;
        while (x < 40) : (x += 1) {
            if (ps.get(x, y) == label) {
                found_label = true;
                break;
            }
        }
    }
    try testing.expect(found_label); // the proportional/cell label reached the face
}

test "Button native paint: focused draws a focus ring in the accent color" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Button.init("Go", &.{});
    b.control.focused = true;
    paintNative(&b, &ps, 48, 24);

    // The focus ring inks the accent (yellow) at focus_ring_inset (=1) inside the rect, every other pixel.
    const accent = rgbaOf(.yellow);
    var found_ring = false;
    // Inset = 1 ⇒ the ring's top edge runs along y=1, x in [1, 46]. Scan that row for an accent pixel.
    var x: u32 = 1;
    while (x <= 46) : (x += 1) {
        if (ps.get(x, 1) == accent) {
            found_ring = true;
            break;
        }
    }
    try testing.expect(found_ring); // the focus ring is present when focused
}

// PixelSurface.host_focused — the pixel twin of the Surface pair above, same shape: the SAME focused
// Button paints into two PixelSurfaces differing ONLY in `host_focused`, and the backgrounded leg must
// MATCH a genuinely-unfocused paint pixel-for-pixel (not merely differ from the lit one — "found_ring"
// alone would pass if the ring merely moved or recolored). Revert-proof: deleting `and painter.ps.
// host_focused` from `paintFn`'s focus-ring gate makes the backgrounded buffer equal the lit one instead
// of the truly-unfocused one, failing the `expectEqualSlices` below.
test "Button native paint: host_focused=false suppresses the focus ring and MATCHES a genuinely-unfocused paint" {
    var ps_owner = try PixelSurface.init(testing.allocator, 48, 24); // focused=true, host_focused=true
    defer ps_owner.deinit(testing.allocator);
    var b_owner = Button.init("Go", &.{});
    b_owner.control.focused = true;
    paintNative(&b_owner, &ps_owner, 48, 24);

    var ps_bg = try PixelSurface.init(testing.allocator, 48, 24); // focused=true, BACKGROUNDED window
    defer ps_bg.deinit(testing.allocator);
    ps_bg.host_focused = false;
    var b_bg = Button.init("Go", &.{});
    b_bg.control.focused = true;
    paintNative(&b_bg, &ps_bg, 48, 24);

    var ps_unfocused = try PixelSurface.init(testing.allocator, 48, 24); // the cursor genuinely moved away
    defer ps_unfocused.deinit(testing.allocator);
    var b_away = Button.init("Go", &.{}); // control.focused left at its default (false) — DISTINCT instance
    paintNative(&b_away, &ps_unfocused, 48, 24);

    // POSITIVE: the two `focused=true` paints genuinely differ SOMEWHERE (the ring pixel found earlier
    // above proves it's the ring; here we just need the buffers to be non-identical).
    try testing.expect(!std.mem.eql(u32, ps_owner.pixels, ps_bg.pixels));

    // NEGATIVE (the one "no ring found" alone would miss): the backgrounded-but-focused buffer is not
    // just different from the lit one, it is IDENTICAL, pixel-for-pixel, to a buffer painted from a
    // control that was never focused at all — the cue is genuinely absent, not merely recolored/moved.
    try testing.expectEqualSlices(u32, ps_unfocused.pixels, ps_bg.pixels);
}

test "Button native paint: pressed draws a SUNKEN bevel — shadow top/left, lit bottom/right (inverted)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Button.init("Go", &.{});
    b.control.sem_state.checked = true; // the "pressed/armed" affordance
    paintNative(&b, &ps, 48, 24);

    const lit = rgbaOf(.cyan); // bevel_light
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated darken
    // SUNKEN inverts the raised case: top/left now reads the SHADOW, bottom/right the LIT edge.
    try testing.expectEqual(shadow, ps.get(0, 0)); // was lit when raised
    try testing.expectEqual(shadow, ps.get(0, 5)); // left edge → shadow
    try testing.expectEqual(lit, ps.get(47, 23)); // bottom-right → lit (was shadow when raised)
    try testing.expectEqual(lit, ps.get(47, 18)); // right edge → lit
}

test "Button native paint: a cell-only theme (pixel == null) does NOT engage native paint (no crash)" {
    // The self-red-team case: paint must not crash and must NOT draw native pixels when the theme is
    // cell-only — paintEngages is false, so paintFn returns before any pixel primitive runs. The surface
    // stays the zeroed background (the CellAdapter fallback the backend supplies handles the actual draw).
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Button.init("Go", &.{});
    b.control.native_paint = true; // opted in...
    b.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 24 };
    const cell_only_theme = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
        // .pixel left null ⇒ cell-only.
    };
    try testing.expect(!b.control.paintEngages(&cell_only_theme)); // ...but the theme vetoes native paint
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 24 });
    b.control.paint(&painter, b.control.rect, &cell_only_theme); // must not crash
    // Nothing was drawn natively — the surface is still all-zero (the fallback path owns the real pixels).
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Button native paint: opt-OUT (native_paint = false) does not engage even with a pixel theme" {
    // The default Button keeps the cell behavior on the pixel backend (CellAdapter blit) — native paint is
    // strictly opt-in. paintEngages is false, so paintFn no-ops and leaves the surface to the fallback.
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Button.init("Go", &.{}); // native_paint defaults to false
    try testing.expect(!b.control.paintEngages(&native_test_theme));
    b.control.rect = .{ .x = 0, .y = 0, .w = 48, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 24 });
    b.control.paint(&painter, b.control.rect, &native_test_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p); // nothing native drawn
}

test "Button native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    // Adding the `paint` vtable + native_paint flag must not perturb the existing cell projection. Render the
    // default-theme Button through the cell path and assert the same contract the cell tests already pin.
    var b = Button.init("Go", &.{}); // native_paint = false, elevation = .raised (defaults)
    var s = try Surface.init(testing.allocator, 6, 1); // default theme (black/green)
    defer s.deinit(testing.allocator);
    renderButton(&b, &s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "[")); // chrome unchanged
    try testing.expectEqual(core.Color.white, s.at(0, 0).fg); // '[' bevelCell
    try testing.expectEqual(core.Color.white, s.at(5, 0).fg); // ']' bevelCell (uniform)
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "G")); // label glyph
    try testing.expectEqual(core.Color.green, s.at(2, 0).fg); // label inks theme fg
}

// ── hover face (01M8QEP4J): the lit gradient stop mixes toward the theme's `hover` role ───────────

const hover_w: u16 = 48;
const hover_h: u16 = 24;

// Paint into a 64x32 surface whose painter clip is the WHOLE surface, the button in its 48x24 corner, so
// "byte-equal outside the rect" is a real check on bleed and not a clip artifact.
fn paintHoverFixture(b: *Button, theme: *const Theme) !PixelSurface {
    var ps = try PixelSurface.init(testing.allocator, 64, 32);
    b.control.native_paint = true;
    b.control.rect = .{ .x = 0, .y = 0, .w = hover_w, .h = hover_h };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 32 });
    b.control.paint(&painter, b.control.rect, theme);
    return ps;
}

fn hoverTheme(mix: u8) core.Theme {
    var t = native_test_theme;
    t.pixel = .{ .hover_mix = mix };
    return t;
}

fn expectSame(a: PixelSurface, b: PixelSurface) !void {
    try testing.expectEqualSlices(u32, a.pixels, b.pixels);
}

test "Button hover face: hovered differs inside the rect, the lit stop is mixed toward `hover`, outside is untouched" {
    var th = hoverTheme(64);
    th.hover = .red; // distinct from bevel_light, so the mix is not a no-op
    var plain = Button.init("Go", &.{});
    var hov = Button.init("Go", &.{});
    hov.control.sem_state.hovered = true;
    var ps_plain = try paintHoverFixture(&plain, &th);
    defer ps_plain.deinit(testing.allocator);
    var ps_hov = try paintHoverFixture(&hov, &th);
    defer ps_hov.deinit(testing.allocator);

    try testing.expect(!std.mem.eql(u32, ps_plain.pixels, ps_hov.pixels));
    // The probe is a bare face pixel (inside the 2 px bevel, left of the label), row 2 of a 24-row ramp.
    const bg = rgbaOf(.black);
    const light = rgbaOf(.cyan); // bevel_light
    const mixed = pixel_surface.lerpRgba(light, rgbaOf(.red), 64, 256);
    try testing.expect(mixed != light);
    try testing.expectEqual(pixel_surface.lerpRgba(mixed, bg, 2, hover_h), ps_hov.get(4, 2));
    try testing.expectEqual(pixel_surface.lerpRgba(light, bg, 2, hover_h), ps_plain.get(4, 2));
    // Outside the 48x24 rect: byte-equal.
    var y: u32 = 0;
    while (y < 32) : (y += 1) {
        var x: u32 = 0;
        while (x < 64) : (x += 1) {
            if (x >= hover_w or y >= hover_h) try testing.expectEqual(ps_plain.get(x, y), ps_hov.get(x, y));
        }
    }
}

test "Button hover face: hover_mix 0, pressed, and disabled all paint exactly their un-hovered pixels" {
    var th = hoverTheme(64);
    th.hover = .red; // distinct from bevel_light, so a tint would show
    var th0 = hoverTheme(0);
    th0.hover = .red;

    var plain = Button.init("Go", &.{});
    var hov = Button.init("Go", &.{});
    hov.control.sem_state.hovered = true;
    var a = try paintHoverFixture(&plain, &th0);
    defer a.deinit(testing.allocator);
    var b = try paintHoverFixture(&hov, &th0);
    defer b.deinit(testing.allocator);
    try expectSame(a, b); // mix 0 = no hover face

    var pressed = Button.init("Go", &.{});
    pressed.control.sem_state.checked = true;
    var pressed_hov = Button.init("Go", &.{});
    pressed_hov.control.sem_state.checked = true;
    pressed_hov.control.sem_state.hovered = true;
    var c = try paintHoverFixture(&pressed, &th);
    defer c.deinit(testing.allocator);
    var d = try paintHoverFixture(&pressed_hov, &th);
    defer d.deinit(testing.allocator);
    try expectSame(c, d); // pressed > hovered

    var dis = Button.init("Go", &.{});
    dis.control.sem_state.disabled = true;
    var dis_hov = Button.init("Go", &.{});
    dis_hov.control.sem_state.disabled = true;
    dis_hov.control.sem_state.hovered = true;
    var e = try paintHoverFixture(&dis, &th);
    defer e.deinit(testing.allocator);
    var f = try paintHoverFixture(&dis_hov, &th);
    defer f.deinit(testing.allocator);
    try expectSame(e, f); // disabled shows no hover face
}

test "Button hover face: focused + hovered keeps the focus ring AND the tinted face" {
    var th = hoverTheme(64);
    th.hover = .red;
    var foc = Button.init("Go", &.{});
    foc.control.focused = true;
    var both = Button.init("Go", &.{});
    both.control.focused = true;
    both.control.sem_state.hovered = true;
    var a = try paintHoverFixture(&foc, &th);
    defer a.deinit(testing.allocator);
    var b = try paintHoverFixture(&both, &th);
    defer b.deinit(testing.allocator);
    const accent = rgbaOf(.yellow);
    var ring = false;
    var x: u32 = 1;
    while (x <= 46) : (x += 1) {
        try testing.expectEqual(a.get(x, 1), b.get(x, 1)); // ring row identical to the focused-only paint
        if (b.get(x, 1) == accent) ring = true;
    }
    try testing.expect(ring);
    try testing.expect(a.get(4, 3) != b.get(4, 3)); // face tinted
    const mixed = pixel_surface.lerpRgba(rgbaOf(.cyan), rgbaOf(.red), 64, 256);
    try testing.expectEqual(pixel_surface.lerpRgba(mixed, rgbaOf(.black), 3, hover_h), b.get(4, 3));
}

test "Button: wires on_keystroke; Enter and Space activate, other keys do not" {
    test_invoke_count = 0;
    var b = Button.init("Go", &.{.{ .verb = .invoke, .handler = testInvokeHandler }});
    try testing.expect(b.control.on_keystroke != null);
    try testing.expect(b.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(b.control.keystroke(Keystroke.char(' ')));
    try testing.expect(b.control.keystroke(Keystroke.with(.enter, .{ .alt = true })));
    try testing.expectEqual(@as(u32, 3), test_invoke_count);
    try testing.expect(!b.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expect(!b.control.keystroke(Keystroke.char(0xF003)));
    try testing.expect(!b.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(u32, 3), test_invoke_count);
}

test "Button native paint: the label is ink over the gradient face, with no flat bg block behind the glyphs (01M970B8K)" {
    var ps = try PixelSurface.init(testing.allocator, 48, 24);
    defer ps.deinit(testing.allocator);
    var b = Button.init("Go", &.{});
    paintNative(&b, &ps, 48, 24);
    const light = rgbaOf(.cyan);
    const bg = rgbaOf(.black);
    const label = rgbaOf(.green);
    // Inside the 2 px bevel every pixel is the face's gradient colour at its row or the label's ink: a glyph
    // block drawn with a flat bg would leave unlit pixels at `bg` instead of the gradient.
    var ink: usize = 0;
    var y: u32 = 2;
    while (y < 22) : (y += 1) {
        const face = pixel_surface.lerpRgba(light, bg, y, 24);
        var x: u32 = 2;
        while (x < 46) : (x += 1) {
            const p = ps.get(x, y);
            if (p == label) {
                ink += 1;
                continue;
            }
            try testing.expectEqual(face, p);
        }
    }
    try testing.expect(ink > 0);
}
