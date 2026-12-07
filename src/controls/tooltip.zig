//! `Tooltip` — a hover-triggered transient label that floats in the overlay layer near a target control.
//! It is NOT in the retained layout tree: it's a small bordered label a host shows (pushes into an
//! `OverlayLayer`) when its target control is `hovered`, and hides (pops) when the hover leaves. The
//! Tooltip itself is a pure `*Control` — it just renders a bordered one-line label; the TRIGGER (deciding
//! when to show it) rides the host's `pointerMove`/`sem_state.hovered` loop, which is the part that owns
//! the pointer. `rectFor` computes where to anchor it relative to the target's arranged rect.
//!
//! **Semantic face**: `role = .label` (an advisory annotation, not interactive — no actions, no keys).
//! `name` is DERIVED from `text` at every projection walk (`vtable.semanticName`, `control.zig`'s doc),
//! never copied once at construction: a live Tooltip is a single instance a host reuses and re-texts
//! per hovered target (see the win32 backend note below — one `*Tooltip`, `.text` rewritten in place,
//! no setter), so an author-set `name` would go stale the instant that happened with nothing to catch
//! it. Rejected: a `setText` that also writes `name` — every existing/future caller (win32_tooltip.zig,
//! a Zig host) would have to remember to route through it instead of the plain field `render`/`paint`
//! already read live, reopening the exact two-sources-of-truth drift this fix exists to close.
//! **Glyph tiers**: a real box frame on cp437/unicode, ASCII `+ - |` on ascii7. Theme: `hover` border
//! token (it reads as the hover affordance), `fg` text on the `bg` field.
//! **Native mapping**: `widget` returns `.tooltip` (a discoverability tag only — see
//! `core.WidgetKind.tooltip`'s doc comment). The win32 backend's overlay reconcile realizes a `.tooltip`
//! entry onto a SHARED `TOOLTIPS_CLASS` control in TRACKING mode (`TTF_TRACK` +
//! `TTM_TRACKACTIVATE`/`TTM_TRACKPOSITION` — see `win32_tooltip.zig`'s module doc for why TRACK mode: it
//! needs no backend-owned continuous mouse tracking, which win32.zig does not have, tracker 01KXK2Q75).
//! WHEN a tip shows is the same trigger contract documented above, expressed as the entry's presence in
//! the layer; the tooltip is non-activating and key-transparent, as it is in every projection.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const unicode = @import("../text/unicode.zig");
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

pub const Tooltip = struct {
    control: Control,
    /// The label text shown inside the bordered box.
    text: []const u8,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        .widget = widgetFn,
        .semanticName = semanticNameFn,
    };

    pub fn init(text: []const u8) Tooltip {
        return .{
            .control = .{ .vtable = &vtable, .role = .label },
            .text = text,
        };
    }

    /// The full overlay rect a tooltip with this `text` wants: a bordered box one text-line tall (border
    /// adds 2 rows + 2 cols). Pure (no instance needed) so a host can size the overlay before showing.
    pub fn sizeFor(text: []const u8) Size {
        const inner_w = unicode.displayWidth(text);
        return .{ .w = inner_w +| 2, .h = 3 }; // +2 border cols; 3 rows = top border + text + bottom border
    }

    /// Where to anchor a tooltip for `target` (its arranged absolute rect), clamped within `bounds`
    /// (the screen). Default placement is BELOW the target's left edge; if it would overflow the bottom it
    /// flips ABOVE. Horizontal overflow clamps to the right screen edge. The host pushes the returned rect.
    pub fn rectFor(text: []const u8, target: Rect, bounds: Size) Rect {
        const sz = sizeFor(text);
        const w = @min(sz.w, bounds.w);
        const h = @min(sz.h, bounds.h);
        // Prefer below the target; flip above if it won't fit and there's room above.
        var y: u16 = target.y +| target.h;
        if (y +| h > bounds.h and target.y >= h) y = target.y -| h;
        if (y +| h > bounds.h) y = bounds.h -| h; // last-resort clamp
        var x: u16 = target.x;
        if (x +| w > bounds.w) x = bounds.w -| w; // clamp to the right edge
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// Open this tooltip in `layer` for `target`: `rectFor` against the target's arranged rect and
    /// `layer.bounds`, floating from `target` (`OverlayLayer.Entry.anchor`: projected only where it is).
    /// `error.NoBounds` before the layer has bounds, `error.AlreadyOpen`, `error.Full`.
    pub fn openIn(self: *Tooltip, layer: *OverlayLayer, target: *const Control) OverlayLayer.OpenError!void {
        const bounds = layer.bounds orelse return error.NoBounds;
        _ = try layer.push(&self.control, rectFor(self.text, target.rect, bounds), target);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Tooltip = @fieldParentPtr("control", c);
        _ = ctx;
        const want = sizeFor(self.text);
        return .{ .w = @min(want.w, avail.w), .h = @min(want.h, avail.h) };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Tooltip = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const border = s.theme.color(.hover); // a tooltip frame reads in the hover token
        const fg = s.theme.color(.fg);
        const bg = s.theme.color(.bg);
        drawBox(s, r, border, bg);
        // The text on the interior row (row r.y+1), inside the border (col r.x+1), clipped at the right border.
        if (r.h >= 3 and r.w >= 3) {
            const end = r.x + r.w - 1; // last interior col (exclusive of the right border)
            _ = render.drawText(s, r.x + 1, r.y + 1, end, self.text, fg);
        }
    }

    /// The semantic `name` derived fresh from `text` on every projection walk (`vtable.semanticName`,
    /// the file doc's "Semantic face") — reads whatever `.text` currently holds, so a host that rewrites
    /// `tip.text` in place between shows (no setter exists; the field is public and read live by
    /// `renderFn`/`win32_tooltip.zig` too) is reflected on the very next walk, never one behind it.
    fn semanticNameFn(c: *const Control) []const u8 {
        const self: *const Tooltip = @fieldParentPtr("control", c);
        return self.text;
    }

    /// `.tooltip`-kind descriptor with no payload — the win32 reconcile casts back to `*Tooltip` and
    /// reads `text` off it (the `.statusbar`/`.context_menu` kinds' `@fieldParentPtr` cast-back is the
    /// existing precedent for this shape). Present only so `vtable.widget != null` is a discoverable,
    /// host-testable "has a native mapping" contract, matching every other mapped control.
    fn widgetFn(c: *const Control) core.NativeWidget {
        _ = c;
        return .{ .kind = .tooltip };
    }

    /// Pixel-paint vtable body (Projection 2) — a RAISED info panel (the classic tooltip chrome): an opaque
    /// hover-tinted bg fill under a raised bevel frame, with the advisory `text` inked fg over it. No-op
    /// fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Tooltip = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // Opaque field + raised bevel frame.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        painter.bevelFrame(r, lit_c, dark_c, m.bevel_width);

        // The advisory text, inset by the bevel + pad, inked fg over the field bg.
        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const fg_rgba = painter.resolveColor(theme.color(.fg), false);
        painter.drawText(r.x +| pad, r.y +| pad, self.text, fg_rgba, bg_rgba);
    }
};

const drawBox = box_chrome.drawBox;

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Tooltip: sizeFor is text width + 2 border cols, 3 rows tall" {
    const sz = Tooltip.sizeFor("hello");
    try testing.expectEqual(@as(u16, 7), sz.w); // 5 + 2
    try testing.expectEqual(@as(u16, 3), sz.h);
}

test "Tooltip: rectFor anchors below the target, flips above near the bottom edge, clamps right" {
    const target = Rect{ .x = 4, .y = 2, .w = 6, .h = 1 };
    // Plenty of room below: anchored just under the target.
    const below = Tooltip.rectFor("hi", target, .{ .w = 40, .h = 20 });
    try testing.expectEqual(@as(u16, 3), below.y); // target.y + target.h = 2 + 1
    try testing.expectEqual(@as(u16, 4), below.x);

    // No room below (target near the bottom) → flips above.
    const tgt_low = Rect{ .x = 4, .y = 18, .w = 6, .h = 1 };
    const above = Tooltip.rectFor("hi", tgt_low, .{ .w = 40, .h = 20 });
    try testing.expect(above.y < tgt_low.y); // placed above the target

    // Far-right target → x clamps so the box stays on-screen.
    const tgt_right = Rect{ .x = 38, .y = 2, .w = 1, .h = 1 };
    const clamped = Tooltip.rectFor("wide tip", tgt_right, .{ .w = 40, .h = 20 });
    try testing.expect(clamped.x + clamped.w <= 40);
}

test "Tooltip: renders a bordered label into the overlay (ascii7 frame + text)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var tip = Tooltip.init("Hi");
    var layer = OverlayLayer{};
    const r = Tooltip.rectFor("Hi", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .{ .w = 20, .h = 8 });
    _ = try layer.push(&tip.control, r, null);

    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);

    // Corner + horizontal border drawn at the box's top-left.
    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph());
    try testing.expectEqualStrings("-", s.at(r.x + 1, r.y).glyph());
    // Text on the interior row, inside the left border.
    try testing.expectEqualStrings("H", s.at(r.x + 1, r.y + 1).glyph());
    try testing.expectEqualStrings("i", s.at(r.x + 2, r.y + 1).glyph());
}

test "Tooltip: role = .label, not interactive" {
    const tip = Tooltip.init("x");
    try testing.expectEqual(core.Role.label, tip.control.role);
    try testing.expect(!tip.control.takesKeys());
    try testing.expectEqual(@as(usize, 0), tip.control.vtable.children(&tip.control).len);
}

test "Tooltip a11y: semanticName tracks an in-place `.text` rewrite with no render pass in between" {
    // A hard-coded stub (name fixed at construction) would pass the FIRST assertion and fail the
    // second: the whole point of deriving from `text` is that a live Tooltip is reused and re-texted
    // for a new hovered target with no setter to also touch a stale `name` copy.
    var tip = Tooltip.init("first target");
    try testing.expect(tip.control.vtable.semanticName != null);
    try testing.expectEqualStrings("first target", tip.control.vtable.semanticName.?(&tip.control));
    tip.text = "second target"; // the only mutation path that exists (a public field, no setter)
    try testing.expectEqualStrings("second target", tip.control.vtable.semanticName.?(&tip.control));
}

test "Tooltip a11y: the projection emits the derived name, not the unset `control.name` field" {
    // `semanticView`'s open() visitor prefers `vtable.semanticName` over the plain `name` field
    // (projection.zig) -- confirm the field itself stays "" (nobody sets it) while the hook still
    // reports the real text, i.e. the emitted name comes from the hook, not a field a caller forgot.
    const tip = Tooltip.init("hover text");
    try testing.expectEqualStrings("", tip.control.name);
    try testing.expectEqualStrings("hover text", tip.control.vtable.semanticName.?(&tip.control));
}

test "Tooltip: maps to WidgetKind.tooltip (native TTF_TRACK mapping)" {
    const tip = Tooltip.init("x");
    try testing.expect(tip.control.vtable.widget != null);
    const wgt = tip.control.vtable.widget.?(&tip.control);
    try testing.expectEqual(core.WidgetKind.tooltip, wgt.kind);
}

// ── native pixel paint — the raised info panel + advisory text (rendering Projection 2) ─────────────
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

test "Tooltip native paint: a raised bevel frame + the advisory text inked fg (the defining feature)" {
    var tip = Tooltip.init("Hi");
    tip.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    tip.control.paint(&painter, tip.control.rect, &native_test_theme);
    // Raised bevel: lit top/left, shadow bottom/right.
    const lit = rgbaOf(.cyan, false);
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(lit, ps.get(0, 0)); // lit top-left
    try testing.expectEqual(shadow, ps.get(63, 23)); // shadow bottom-right (calculated)
    // The advisory text inks fg (green) somewhere in the interior.
    const fg = rgbaOf(.green, false);
    var found = false;
    var y: u32 = 4;
    while (y < 20 and !found) : (y += 1) {
        var x: u32 = 4;
        while (x < 60) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "Tooltip native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var tip = Tooltip.init("Hi");
    tip.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 24 };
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
    try testing.expect(!tip.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 64, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 24 });
    tip.control.paint(&painter, tip.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Tooltip native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var tip = Tooltip.init("Hi");
    var layer = OverlayLayer{};
    const r = Tooltip.rectFor("Hi", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .{ .w = 20, .h = 8 });
    _ = try layer.push(&tip.control, r, null);
    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    layer.render(&s, core.layout.cell);
    try testing.expectEqualStrings("+", s.at(r.x, r.y).glyph()); // frame corner unchanged
    try testing.expectEqualStrings("H", s.at(r.x + 1, r.y + 1).glyph()); // text inside the frame
}

test "Tooltip.openIn: placed under its target against layer.bounds, anchored to it; NoBounds, then AlreadyOpen" {
    var target = Tooltip.init("t"); // any control with a rect
    target.control.rect = .{ .x = 4, .y = 2, .w = 6, .h = 1 };
    var tip = Tooltip.init("hi");
    var layer = OverlayLayer{};
    try testing.expectError(error.NoBounds, tip.openIn(&layer, &target.control));
    layer.bounds = .{ .w = 40, .h = 20 };
    try tip.openIn(&layer, &target.control);
    try testing.expectEqual(Tooltip.rectFor("hi", target.control.rect, layer.bounds.?), layer.entries[0].rect);
    try testing.expectEqual(@as(?*const Control, &target.control), layer.entries[0].anchor);
    try testing.expectError(error.AlreadyOpen, tip.openIn(&layer, &target.control));
}
