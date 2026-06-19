//! `Badge` — a small inline count/status indicator. Renders short text in a themed accent-colored
//! pill/bracket: `(text)` in unicode/cp437, `[text]` in ascii7 (no curved brackets in 7-bit).
//! The text is typically a number ("3", "42") or a short status word ("NEW", "!").
//!
//! **Semantic face**: `role = .label`. No native widget — composite cell only.
//! **Layout**: `(` + text + `)` = text width + 2; height = 1 cell row.
//! **Colors**: bracket glyphs ink the theme's `accent`; the label text inks `accent` too (it's the
//! call-out color — the whole pill reads as a highlight). Callers may override via `fg`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

pub const Badge = struct {
    control: Control,
    /// The short text shown inside the badge (e.g. "3", "NEW", "!").
    text: []const u8,
    /// Per-instance color. `.default` ⇒ use the theme's `accent` token (the badge identity).
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — composite cell only
    };

    pub fn init(text: []const u8) Badge {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = text },
            .text = text,
        };
    }

    /// Leading/trailing bracket glyphs depending on the glyph tier.
    /// Unicode/CP437: curved brackets `(` `)`. ASCII-7: square brackets `[` `]`.
    /// Design call: `(` `)` are available in ASCII-7 too, so we use them for consistency across
    /// all tiers — the "pill" look is achieved by the accent color, not special glyphs.
    fn brackets(_: *const Badge) struct { lead: []const u8, trail: []const u8 } {
        // Design call: use `(` `)` at all tiers — they are ASCII. The pill is the color, not glyphs.
        _ = glyphs.current(); // consult tier (reserved for future glyph variants)
        return .{ .lead = "(", .trail = ")" };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Badge = @fieldParentPtr("control", c);
        // "(" + text + ")" — 2 bracket cells + text width
        const w: u16 = @min(
            ctx.textWidth("(") +| ctx.textWidth(self.text) +| ctx.textWidth(")"),
            avail.w,
        );
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
        // Leaf — no children to arrange.
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Badge = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        // Badge color: per-instance override wins, else the theme accent (the call-out identity).
        const col: Color = if (self.fg != .default) self.fg else s.theme.color(.accent);
        const br = self.brackets();
        var x = render.drawText(s, r.x, r.y, end, br.lead, col);
        x = render.drawText(s, x, r.y, end, self.text, col);
        _ = render.drawText(s, x, r.y, end, br.trail, col);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Badge: measure — brackets + text width" {
    var b = Badge.init("42");
    // "(" + "42" + ")" = 4 cells
    const d = b.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Badge: measure — zero height returns zero size" {
    var b = Badge.init("3");
    const d = b.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Badge: measure clamps to avail width" {
    var b = Badge.init("LONGTEXT");
    const d = b.control.measure(.{ .w = 4, .h = 5 }, core.layout.cell);
    try testing.expect(d.w <= 4);
}

test "Badge: render inks accent color by default" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var b = Badge.init("3");
    _ = b.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    b.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    // Default theme accent = yellow
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
    try testing.expectEqualStrings("(", s.at(0, 0).glyph());
    try testing.expectEqualStrings("3", s.at(1, 0).glyph());
    try testing.expectEqualStrings(")", s.at(2, 0).glyph());
}

test "Badge: explicit fg override wins over accent" {
    var b = Badge.init("!");
    b.fg = .red;
    _ = b.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    b.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    try testing.expectEqual(core.Color.red, s.at(0, 0).fg);
}

test "Badge: role = .label, widget = null, name = text" {
    const b = Badge.init("NEW");
    try testing.expectEqual(core.Role.label, b.control.role);
    try testing.expect(b.control.vtable.widget == null);
    try testing.expectEqualStrings("NEW", b.control.name);
}

test "Badge: children returns empty slice" {
    var b = Badge.init("0");
    const ch = b.control.vtable.children(&b.control);
    try testing.expectEqual(@as(usize, 0), ch.len);
}
