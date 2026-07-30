//! `Popup` — a generic anchored transient container that floats an arbitrary `*Control` child in the
//! overlay layer (WPF Popup / GtkPopover / a flyout). It is the retained-control cousin of the modal
//! message box: a bordered box, shown (pushed into an `OverlayLayer`) at an anchor and hidden (popped) on
//! dismiss, wrapping ONE child it measures + arranges in its interior. `ContextMenu` is a specialization
//! of this idea (a popup whose child is a menu list); a Popup itself holds anything — a form, a color
//! grid, a date picker.
//!
//! ── dismiss / outside-click contract (the HOST owns it, by design) ─────────────────────────────────
//! A Popup is a pure control: it renders + lays out its child and exposes its semantic face. It does NOT
//! own the pointer or the keyboard, so it cannot itself decide "a click landed outside me ⇒ close". That
//! is the HOST loop's job (the thing driving the `OverlayLayer`), and the contract is:
//!   * ESCAPE → the host pops the topmost overlay (close this popup). `Popup.onEscape` is the hook the
//!     host calls; it returns true (consumed) so the key doesn't fall to the main tree.
//!   * OUTSIDE-CLICK → the host hit-tests the click against the overlay (`OverlayLayer.hitTest`); a NULL
//!     result means the point missed every overlay ⇒ the host closes the popup (and may or may not also
//!     route the click to the main tree — a "light-dismiss" flyout does both, a modal popup swallows it).
//!   * INSIDE-CLICK → routed normally (the child's controls invoke under their caps).
//! The Popup documents this contract and provides the helpers (`onEscape`, `wantsClose`) so every host
//! implements it identically, but the policy mechanism (which pointer events exist, when to pop) lives in
//! the host because only the host owns the input devices. `ContextMenu` follows the same contract.
//!
//! **Semantic face**: `role = .group` (a container; the child carries the interactive roles).
//! **Native mapping**: `widget` returns `.flyout_popup` (a discoverability tag only — the child subtree is
//! arbitrary, so it isn't scalar `NativeWidget` payload; see `core.WidgetKind.flyout_popup`'s doc comment).
//! The win32 backend's `showPopup` takes `*Popup` directly: it creates (or reuses) an OWNED `WS_POPUP`
//! shell window at `control.rect` (already anchored + sized by `rectFor` in whatever unit the active
//! `LayoutContext` uses — pixels in native mode), realizes `child` recursively INTO that shell (reusing
//! the same "swap `self.hwnd` to a different parent for the duration of a sub-realize" trick the rebar's
//! band children already use), and dismisses the shell on focus loss (`WM_ACTIVATE(WA_INACTIVE)`) — the
//! native analogue of the neutral outside-click contract above. `CompletionPopup` shares this same shell.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

fn box(unicode_form: []const u8, ascii_form: []const u8) []const u8 {
    return switch (glyphs.current()) {
        .ascii7 => ascii_form,
        .cp437, .unicode => unicode_form,
    };
}

pub const Popup = struct {
    control: Control,
    /// The single child shown inside the popup's bordered interior. Caller-owned, must outlive the popup.
    child: *Control,
    /// Whether the popup is currently shown. The host consults this; `show`/`hide` flip it. (The overlay
    /// stack is the source of truth for *painting*; this mirror lets a host query without the layer.)
    open: bool = false,
    /// Cached single-child slice for `children()`.
    _children: [1]*Control = undefined,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        .widget = widgetFn,
    };

    pub fn init(child: *Control) Popup {
        return .{
            .control = .{ .vtable = &vtable, .role = .group },
            .child = child,
        };
    }

    /// Mark shown (the host then pushes it into the overlay at a rect). Returns the rect the host should
    /// use for a given anchor + child desired size — call `rectFor` for that.
    pub fn show(self: *Popup) void {
        self.open = true;
    }
    /// Mark hidden (the host then pops/removes it from the overlay).
    pub fn hide(self: *Popup) void {
        self.open = false;
    }

    /// The overlay rect a popup wants for `child_size` anchored at `(ax, ay)` (typically a control's
    /// bottom-left, in absolute coords), clamped within `bounds`. Adds a 1-cell border on every side. If
    /// the box would overflow the right/bottom it shifts back onto the screen. Pure (host sizes the child
    /// first via `child.measure`, passes the desired size here).
    pub fn rectFor(child_size: Size, ax: u16, ay: u16, bounds: Size) Rect {
        const w = @min(child_size.w +| 2, bounds.w);
        const h = @min(child_size.h +| 2, bounds.h);
        var x = ax;
        var y = ay;
        if (x +| w > bounds.w) x = bounds.w -| w;
        if (y +| h > bounds.h) y = bounds.h -| h;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// The Escape hook: the host calls this when Escape is pressed while this popup is the topmost overlay.
    /// Hides the popup and returns true (the key was consumed — don't fall it to the main tree). The host
    /// still pops the overlay entry itself (the popup doesn't own the layer).
    pub fn onEscape(self: *Popup) bool {
        if (!self.open) return false;
        self.hide();
        return true;
    }

    /// Should an outside-click close this popup? The host hit-tests a click against the overlay; a null
    /// (missed everything) hit means it landed outside ⇒ true. Centralizes the light-dismiss rule so hosts
    /// agree. (`overlay_hit` is the host's `OverlayLayer.hitTest` result for the click point.)
    pub fn wantsClose(overlay_hit: ?*const Control) bool {
        return overlay_hit == null;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Popup = @fieldParentPtr("control", c);
        if (avail.w < 2 or avail.h < 2) return .{ .w = @min(avail.w, 2), .h = @min(avail.h, 2) };
        // Border eats 2 cols + 2 rows; the child measures into the interior.
        const cs = self.child.measure(.{ .w = avail.w - 2, .h = avail.h - 2 }, ctx);
        return .{ .w = @min(cs.w +| 2, avail.w), .h = @min(cs.h +| 2, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Popup = @fieldParentPtr("control", c);
        if (final.w < 3 or final.h < 3) return; // no interior to place the child in
        self.child.arrange(.{
            .x = final.x + 1,
            .y = final.y + 1,
            .w = final.w - 2,
            .h = final.h - 2,
        });
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Popup = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const border = s.theme.color(.border);
        const bg = s.theme.color(.bg);
        const fg = s.theme.color(.fg);
        drawBox(s, r, border, bg, fg);
        if (r.w >= 3 and r.h >= 3) self.child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Popup = @fieldParentPtr("control", c);
        if (!self.open) return &.{}; // when hidden, the child is not in the hit-test/semantic tree
        const self_mut: *Popup = @constCast(self);
        self_mut._children[0] = self.child;
        return self_mut._children[0..1];
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel theme;
    /// a cell-only theme NEVER engages (closes the no-crash red-team case before any pixel primitive runs).
    pub fn paintEngages(self: *const Popup, theme: *const Theme) bool {
        return self.control.paintEngages(theme);
    }

    /// Native-widget mapping (win32 owned `WS_POPUP` shell, see the file doc comment). A bare
    /// `.flyout_popup`-kind descriptor with no payload — the wrapped `child` is an arbitrary subtree, not
    /// scalar data a generic descriptor can carry; the win32 backend's `showPopup` takes `*Popup` directly
    /// and reaches `child` off it. Present only so `vtable.widget != null` is discoverable/host-testable.
    fn widgetFn(c: *const Control) core.NativeWidget {
        _ = c;
        return .{ .kind = .flyout_popup };
    }

    /// Pixel-paint vtable body (Projection 2) — a RAISED floating panel: an opaque bg fill under a raised
    /// bevel frame (the classic flyout/popover chrome). Draws ONLY this popup's own frame + field; the
    /// CHILD is descended by the pixel dispatcher (we never paint `self.child` here). No-op fallback when
    /// not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // Opaque field (so the popup occludes the tree beneath it) + the raised bevel frame.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        painter.bevelFrame(r, lit_c, dark_c, m.bevel_width);
    }
};

/// A bordered box: interior filled with `bg` blanks (so the popup is opaque over the main tree), frame in
/// `border`. `fg` is carried for symmetry with siblings (interior text is the child's job here).
fn drawBox(s: *Surface, r: Rect, border: Color, bg: Color, fg: Color) void {
    _ = fg;
    if (r.w < 2 or r.h < 2) return;
    const tl = box("┌", "+");
    const tr = box("┐", "+");
    const bl = box("└", "+");
    const br = box("┘", "+");
    const hh = box("─", "-");
    const vv = box("│", "|");
    const x1 = r.x + r.w - 1;
    const y1 = r.y + r.h - 1;
    var yy: u16 = r.y + 1;
    while (yy < y1) : (yy += 1) {
        var xx: u16 = r.x + 1;
        while (xx < x1) : (xx += 1) s.putCluster(xx, yy, " ", 1, border, bg);
    }
    s.putCluster(r.x, r.y, tl, 1, border, bg);
    s.putCluster(x1, r.y, tr, 1, border, bg);
    s.putCluster(r.x, y1, bl, 1, border, bg);
    s.putCluster(x1, y1, br, 1, border, bg);
    var x: u16 = r.x + 1;
    while (x < x1) : (x += 1) {
        s.putCluster(x, r.y, hh, 1, border, bg);
        s.putCluster(x, y1, hh, 1, border, bg);
    }
    var y: u16 = r.y + 1;
    while (y < y1) : (y += 1) {
        s.putCluster(r.x, y, vv, 1, border, bg);
        s.putCluster(x1, y, vv, 1, border, bg);
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;
const OverlayLayer = @import("../render/render.zig").OverlayLayer;

test "Popup: rectFor wraps the child with a 1-cell border and clamps on-screen" {
    const r = Popup.rectFor(.{ .w = 4, .h = 1 }, 2, 3, .{ .w = 40, .h = 20 });
    try testing.expectEqual(@as(u16, 6), r.w); // child 4 + 2 border
    try testing.expectEqual(@as(u16, 3), r.h); // child 1 + 2 border
    try testing.expectEqual(@as(u16, 2), r.x);
    try testing.expectEqual(@as(u16, 3), r.y);

    // Anchored near the right/bottom edge → shifts back so the box stays on-screen.
    const clamped = Popup.rectFor(.{ .w = 10, .h = 4 }, 38, 19, .{ .w = 40, .h = 20 });
    try testing.expect(clamped.x + clamped.w <= 40);
    try testing.expect(clamped.y + clamped.h <= 20);
}

test "Popup: show/hide gate the child's presence in the tree (children())" {
    var body = TextBlock.init("body");
    var pop = Popup.init(&body.control);
    try testing.expect(!pop.open);
    try testing.expectEqual(@as(usize, 0), pop.control.vtable.children(&pop.control).len); // hidden: empty
    pop.show();
    const ch = pop.control.vtable.children(&pop.control);
    try testing.expectEqual(@as(usize, 1), ch.len);
    try testing.expectEqual(&body.control, ch[0]);
    pop.hide();
    try testing.expectEqual(@as(usize, 0), pop.control.vtable.children(&pop.control).len);
}

test "Popup: renders a bordered box with the child inside (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var body = TextBlock.init("hi");
    var pop = Popup.init(&body.control);
    pop.show();
    var layer = OverlayLayer{};
    const r = Popup.rectFor(.{ .w = 2, .h = 1 }, 1, 1, .{ .w = 20, .h = 8 });
    _ = try layer.push(&pop.control, r);

    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // top-left corner
    // child text inside the border at (r.x+1, r.y+1)
    try testing.expectEqualStrings("h", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqualStrings("i", s.at(r.x + 2, r.y + 1).glyph());
}

test "Popup: onEscape hides + consumes; wantsClose on an outside (null) hit" {
    var body = TextBlock.init("x");
    var pop = Popup.init(&body.control);
    pop.show();
    try testing.expect(pop.onEscape()); // consumed
    try testing.expect(!pop.open); // hidden
    try testing.expect(!pop.onEscape()); // already hidden ⇒ not consumed

    // The light-dismiss rule: a click that missed every overlay (null hit) ⇒ close.
    try testing.expect(Popup.wantsClose(null));
    try testing.expect(!Popup.wantsClose(&body.control)); // a hit inside ⇒ keep open
}

test "Popup: role = .group" {
    var body = TextBlock.init("x");
    const pop = Popup.init(&body.control);
    try testing.expectEqual(core.Role.group, pop.control.role);
}

test "Popup: maps to WidgetKind.flyout_popup (native owned-window mapping)" {
    var body = TextBlock.init("x");
    const pop = Popup.init(&body.control);
    try testing.expect(pop.control.vtable.widget != null);
    const wgt = pop.control.vtable.widget.?(&pop.control);
    try testing.expectEqual(core.WidgetKind.flyout_popup, wgt.kind);
}

// ── native pixel paint — the raised floating panel (rendering Projection 2) ─────────────────────────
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
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "Popup native paint: a raised bevel frame over an opaque field (the defining feature)" {
    var body = TextBlock.init("x");
    var pop = Popup.init(&body.control);
    pop.control.native_paint = true;
    pop.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 40 };
    var ps = try PixelSurface.init(testing.allocator, 64, 40);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 40 });
    pop.control.paint(&painter, pop.control.rect, &native_test_theme);
    // Raised bevel: lit (bevel_light) top/left edge, shadow (calculated) bottom/right edge.
    const lit = rgbaOf(.cyan, false); // bevel_light
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(lit, ps.get(0, 0)); // lit top-left
    try testing.expectEqual(lit, ps.get(0, 5)); // lit left edge
    try testing.expectEqual(shadow, ps.get(63, 39)); // shadow bottom-right
    try testing.expectEqual(shadow, ps.get(63, 20)); // shadow right edge
}

test "Popup native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var body = TextBlock.init("x");
    var pop = Popup.init(&body.control);
    pop.control.native_paint = true;
    pop.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 40 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!pop.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 64, 40);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 40 });
    pop.control.paint(&painter, pop.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Popup native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var body = TextBlock.init("hi");
    var pop = Popup.init(&body.control); // native_paint = false (default)
    pop.show();
    var layer = OverlayLayer{};
    const r = Popup.rectFor(.{ .w = 2, .h = 1 }, 1, 1, .{ .w = 20, .h = 8 });
    _ = try layer.push(&pop.control, r);
    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);
    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // frame corner unchanged
    try testing.expectEqualStrings("h", s.at(r.x + 1, r.y + 1).glyph()); // child inside the frame
}
