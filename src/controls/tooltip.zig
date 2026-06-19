//! `Tooltip` — a hover-triggered transient label that floats in the overlay layer near a target control.
//! It is NOT in the retained layout tree: it's a small bordered label a host shows (pushes into an
//! `OverlayLayer`) when its target control is `hovered`, and hides (pops) when the hover leaves. The
//! Tooltip itself is a pure `*Control` — it just renders a bordered one-line label; the TRIGGER (deciding
//! when to show it) rides the host's `pointerMove`/`sem_state.hovered` loop, which is the part that owns
//! the pointer. `rectFor` computes where to anchor it relative to the target's arranged rect.
//!
//! **Semantic face**: `role = .label` (an advisory annotation, not interactive — no actions, no keys).
//! **Glyph tiers**: a real box frame on cp437/unicode, ASCII `+ - |` on ascii7. Theme: `hover` border
//! token (it reads as the hover affordance), `fg` text on the `bg` field.
//! **Composite cell control**: `widget = null` (a later track maps it to a native tooltip / `TTM_*`).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const unicode = @import("../text/unicode.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

fn box(unicode_form: []const u8, ascii_form: []const u8) []const u8 {
    return switch (glyphs.current()) {
        .ascii7 => ascii_form,
        .cp437, .unicode => unicode_form,
    };
}

pub const Tooltip = struct {
    control: Control,
    /// The label text shown inside the bordered box.
    text: []const u8,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — a native tooltip mapping is a later track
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

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Tooltip = @fieldParentPtr("control", c);
        _ = ctx;
        const want = sizeFor(self.text);
        return .{ .w = @min(want.w, avail.w), .h = @min(want.h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // a leaf: the base already stored `rect`; nothing else to place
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

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

/// A bordered box (shared with the popup family's look): interior filled with `bg` blanks, frame in `fg`.
fn drawBox(s: *Surface, r: Rect, fg: Color, bg: Color) void {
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
        while (xx < x1) : (xx += 1) s.putCluster(xx, yy, " ", 1, fg, bg);
    }
    s.putCluster(r.x, r.y, tl, 1, fg, bg);
    s.putCluster(x1, r.y, tr, 1, fg, bg);
    s.putCluster(r.x, y1, bl, 1, fg, bg);
    s.putCluster(x1, y1, br, 1, fg, bg);
    var x: u16 = r.x + 1;
    while (x < x1) : (x += 1) {
        s.putCluster(x, r.y, hh, 1, fg, bg);
        s.putCluster(x, y1, hh, 1, fg, bg);
    }
    var y: u16 = r.y + 1;
    while (y < y1) : (y += 1) {
        s.putCluster(r.x, y, vv, 1, fg, bg);
        s.putCluster(x1, y, vv, 1, fg, bg);
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const OverlayLayer = @import("../render/render.zig").OverlayLayer;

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
    _ = try layer.push(&tip.control, r);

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

test "Tooltip: role = .label, not interactive, no native widget" {
    const tip = Tooltip.init("x");
    try testing.expectEqual(core.Role.label, tip.control.role);
    try testing.expect(tip.control.on_key == null);
    try testing.expect(tip.control.vtable.widget == null);
    try testing.expectEqual(@as(usize, 0), tip.control.vtable.children(&tip.control).len);
}
