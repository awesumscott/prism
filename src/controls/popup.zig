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
//!   * ESCAPE → the host pops the topmost overlay (close this popup) and treats the key as consumed so
//!     it doesn't fall to the main tree. Popping IS the close: open-state is overlay membership.
//!   * OUTSIDE-CLICK → the host hit-tests the click against the overlay (`OverlayLayer.hitTest`); a NULL
//!     result means the point missed every overlay ⇒ the host closes the popup (and may or may not also
//!     route the click to the main tree — a "light-dismiss" flyout does both, a modal popup swallows it).
//!     OPT-IN SHORTCUT (01M93RT8J): a host that wants plain light-dismiss flags the entry
//!     (`OverlayLayer.setDismissOnOutside`); the `PointerRouter` then closes it on a press that misses every
//!     entry and consumes that press (the click does NOT also reach the tree). Default off, so the policy
//!     above stays the host's unless it asks.
//!   * INSIDE-CLICK → routed normally (the child's controls invoke under their caps).
//! The Popup documents this contract and provides the helper (`wantsClose`) so every host
//! implements it identically, but the policy mechanism (which pointer events exist, when to pop) lives in
//! the host because only the host owns the input devices. `ContextMenu` follows the same contract.
//!
//! **Semantic face**: `role = .group` (a container; the child carries the interactive roles).
//! **Native mapping**: `widget` returns `.flyout_popup` (a discoverability tag only — the child subtree is
//! arbitrary, so it isn't scalar `NativeWidget` payload; see `core.WidgetKind.flyout_popup`'s doc comment).
//! The win32 backend's overlay reconcile realizes a `.flyout_popup` entry into an OWNED `WS_POPUP` shell
//! at the entry's rect (anchored + sized by `rectFor` in whatever unit the active `LayoutContext` uses —
//! pixels in native mode), realizing `child` recursively INTO that shell (reusing the same "swap
//! `self.hwnd` to a different parent for the duration of a sub-realize" trick the rebar's band children
//! already use). Dismiss is the neutral outside-click contract above, routed through the layer: focus
//! loss (`WM_ACTIVATE(WA_INACTIVE)`) for a shell that took activation, an outside click on the main
//! window (its client, an island or a native child) for one that did not, and either way the ENTRY leaves the layer rather than the window being
//! hidden behind a still-open model (rendering-projections.md §3a item 4). `CompletionPopup` shares the
//! same shell.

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
const box_chrome = @import("box_chrome.zig");
const box = box_chrome.box;
const OverlayLayer = render.OverlayLayer;

pub const Popup = struct {
    control: Control,
    /// The single child shown inside the popup's bordered interior. Caller-owned, must outlive the popup.
    /// There is deliberately NO open flag: a popup is open iff it is an entry in its `OverlayLayer`
    /// (`layer.contains(&popup.control)`) — open IS the push, close IS any `pop`/`remove`/`clear` — so a
    /// close its owner did not initiate can never leave a stale "open" beside the layer (01M28TBWV;
    /// rendering-projections.md §3a's invariant).
    child: *Control,
    /// Cached single-child slice for `children()`.
    _children: [1]*Control = undefined,
    /// Per-side border room, recorded by `measure` from its context (`insetFor`) so `arrange` and the
    /// host's `rectFor` agree with it. 1 (one cell of border) until measured.
    inset: u16 = 1,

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

    /// The overlay rect a popup wants for `child_size` anchored at `(ax, ay)` (typically a control's
    /// bottom-left, in absolute coords), clamped within `bounds`. Adds `inset` (`ctx.boxInset()`) on every
    /// side. If the box would overflow the right/bottom it shifts back onto the screen. Pure (host sizes
    /// the child first via `child.measure`, passes the desired size here).
    pub fn rectFor(child_size: Size, inset: u16, ax: u16, ay: u16, bounds: Size) Rect {
        const w = @min(child_size.w +| 2 *| inset, bounds.w);
        const h = @min(child_size.h +| 2 *| inset, bounds.h);
        var x = ax;
        var y = ay;
        if (x +| w > bounds.w) x = bounds.w -| w;
        if (y +| h > bounds.h) y = bounds.h -| h;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// Open this popup in `layer` anchored at `(ax, ay)`: measure it against `layer.bounds` under `ctx` (the
    /// unit the layer's entries are laid out in — pixels under a pixel context), then push it at `rectFor`'s
    /// clamped rect, floating from `anchor` (`OverlayLayer.Entry.anchor`). No caller passes a size.
    /// `error.NoBounds` before any projection has published the layer's bounds; `error.AlreadyOpen` if it
    /// is already in the layer; `error.Full` past `MAX_OVERLAYS`.
    pub fn openIn(self: *Popup, layer: *OverlayLayer, anchor: ?*const Control, ax: u16, ay: u16, ctx: core.LayoutContext) OverlayLayer.OpenError!void {
        const bounds = layer.bounds orelse return error.NoBounds;
        if (layer.contains(&self.control)) return error.AlreadyOpen;
        const outer = self.control.measure(bounds, ctx); // also records `inset` from `ctx`
        const b = 2 *| self.inset;
        const rect = rectFor(.{ .w = outer.w -| b, .h = outer.h -| b }, self.inset, ax, ay, bounds);
        _ = try layer.push(&self.control, rect, anchor);
    }

    /// Should an outside-click close this popup? The host hit-tests a click against the overlay; a null
    /// (missed everything) hit means it landed outside ⇒ true. Centralizes the light-dismiss rule so hosts
    /// agree. (`overlay_hit` is the host's `OverlayLayer.hitTest` result for the click point.)
    pub fn wantsClose(overlay_hit: ?*const Control) bool {
        return overlay_hit == null;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Popup = @fieldParentPtr("control", c);
        self.inset = ctx.boxInset();
        const b = 2 *| self.inset;
        if (avail.w < b or avail.h < b) return .{ .w = @min(avail.w, b), .h = @min(avail.h, b) };
        // The border eats `inset` per side; the child measures into the interior.
        const cs = self.child.measure(.{ .w = avail.w - b, .h = avail.h - b }, ctx);
        return .{ .w = @min(cs.w +| b, avail.w), .h = @min(cs.h +| b, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Popup = @fieldParentPtr("control", c);
        const b = 2 *| self.inset;
        if (final.w <= b or final.h <= b) return; // no interior to place the child in
        self.child.arrange(.{
            .x = final.x +| self.inset,
            .y = final.y +| self.inset,
            .w = final.w - b,
            .h = final.h - b,
        });
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Popup = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const border = s.theme.color(.border);
        const bg = s.theme.color(.bg);
        drawBox(s, r, border, bg);
        if (r.w >= 3 and r.h >= 3) self.child.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Popup = @fieldParentPtr("control", c);
        // Always the child: a popup is walked (laid out, hit-tested, rendered) only while it floats in its
        // layer, so "closed" needs no gating here — it simply isn't in the overlay to be walked.
        const self_mut: *Popup = @constCast(self);
        self_mut._children[0] = self.child;
        return self_mut._children[0..1];
    }

    /// Native-widget mapping (win32 owned `WS_POPUP` shell, see the file doc comment). A bare
    /// `.flyout_popup`-kind descriptor with no payload — the wrapped `child` is an arbitrary subtree, not
    /// scalar data a generic descriptor can carry; the win32 reconcile casts back to `*Popup` and reaches
    /// `child` off it. Present only so `vtable.widget != null` is discoverable/host-testable.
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

const drawBox = box_chrome.drawBox;

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

test "Popup: rectFor wraps the child with a 1-cell border and clamps on-screen" {
    const r = Popup.rectFor(.{ .w = 4, .h = 1 }, 1, 2, 3, .{ .w = 40, .h = 20 });
    try testing.expectEqual(@as(u16, 6), r.w); // child 4 + 2 border
    try testing.expectEqual(@as(u16, 3), r.h); // child 1 + 2 border
    try testing.expectEqual(@as(u16, 2), r.x);
    try testing.expectEqual(@as(u16, 3), r.y);

    // Anchored near the right/bottom edge → shifts back so the box stays on-screen.
    const clamped = Popup.rectFor(.{ .w = 10, .h = 4 }, 1, 38, 19, .{ .w = 40, .h = 20 });
    try testing.expect(clamped.x + clamped.w <= 40);
    try testing.expect(clamped.y + clamped.h <= 20);
}

test "Popup: open-state is overlay membership; children() is always the child" {
    var body = TextBlock.init("body");
    var pop = Popup.init(&body.control);
    const ch = pop.control.vtable.children(&pop.control);
    try testing.expectEqual(@as(usize, 1), ch.len);
    try testing.expectEqual(&body.control, ch[0]);
    var layer = OverlayLayer{};
    try testing.expect(!layer.contains(&pop.control));
    _ = try layer.push(&pop.control, Popup.rectFor(.{ .w = 4, .h = 1 }, 1, 0, 0, .{ .w = 20, .h = 8 }), null);
    try testing.expect(layer.contains(&pop.control)); // open = pushed
    layer.clear(); // any close — here a clear — is a whole close
    try testing.expect(!layer.contains(&pop.control));
}

test "Popup: renders a bordered box with the child inside (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var body = TextBlock.init("hi");
    var pop = Popup.init(&body.control);
    var layer = OverlayLayer{};
    const r = Popup.rectFor(.{ .w = 2, .h = 1 }, 1, 1, 1, .{ .w = 20, .h = 8 });
    _ = try layer.push(&pop.control, r, null);

    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // top-left corner
    // child text inside the border at (r.x+1, r.y+1)
    try testing.expectEqualStrings("h", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqualStrings("i", s.at(r.x + 2, r.y + 1).glyph());
}

test "Popup: wantsClose on an outside (null) hit" {
    var body = TextBlock.init("x");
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
    try testing.expect(!pop.control.paintEngages(&cell_only));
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
    var pop = Popup.init(&body.control);
    var layer = OverlayLayer{};
    const r = Popup.rectFor(.{ .w = 2, .h = 1 }, 1, 1, 1, .{ .w = 20, .h = 8 });
    _ = try layer.push(&pop.control, r, null);
    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);
    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // frame corner unchanged
    try testing.expectEqualStrings("h", s.at(r.x + 1, r.y + 1).glyph()); // child inside the frame
}

test "Popup native: the child sits fieldInset inside the rect, clear of the bevel stroke, and rectFor sizes with the same inset (01M970B8R)" {
    const pixel = render.pixel_surface;
    var body = TextBlock.init("hi");
    var pop = Popup.init(&body.control);
    const pm = core.PixelMetrics{};
    const ctx = pixel.layoutContextNative(pixel.font8x8_metrics, &pm);
    const d = pop.control.measure(.{ .w = 200, .h = 100 }, ctx);
    const inset = ctx.fieldInset();
    try testing.expect(inset > pm.bevel_width);
    try testing.expectEqual(body.control.desired.w + 2 * inset, d.w);
    pop.control.arrange(.{ .x = 10, .y = 10, .w = d.w, .h = d.h });
    try testing.expectEqual(@as(u16, 10) + inset, body.control.rect.x);
    try testing.expectEqual(@as(u16, 10) + inset, body.control.rect.y);
    try testing.expectEqual(d.w - 2 * inset, body.control.rect.w);
    const r = Popup.rectFor(body.control.desired, ctx.boxInset(), 0, 0, .{ .w = 200, .h = 100 });
    try testing.expectEqual(d.w, r.w);
    try testing.expectEqual(d.h, r.h);
}

test "Popup.openIn: sizes from its child against layer.bounds; NoBounds, then AlreadyOpen" {
    var body = TextBlock.init("hello");
    var pop = Popup.init(&body.control);
    var layer = OverlayLayer{};
    try testing.expectError(error.NoBounds, pop.openIn(&layer, null, 2, 3, core.layout.cell));
    try testing.expectEqual(@as(usize, 0), layer.count);
    layer.bounds = .{ .w = 40, .h = 20 };
    try pop.openIn(&layer, null, 2, 3, core.layout.cell);
    try testing.expectEqual(Rect{ .x = 2, .y = 3, .w = 7, .h = 3 }, layer.entries[0].rect); // 5 wide + 2 border, 1 tall + 2
    try testing.expectError(error.AlreadyOpen, pop.openIn(&layer, null, 2, 3, core.layout.cell));
    try testing.expect(layer.remove(&pop.control)); // one remove closes it
    try testing.expect(!layer.contains(&pop.control));
}
