//! `Avatar` — initials in a small bordered/inverted cell. Cell projection: 1–2 chars in an
//! inverted cell (bg/fg swapped — the "filled circle" affordance on a cell grid). In unicode/cp437
//! mode we wrap in `[` `]` brackets for a slight elevation cue; in ascii7 the same brackets serve.
//!
//! **Layout**: `[AB]` = 4 cells wide (bracket + 1–2 initials + bracket); h = 1 cell.
//! **Colors**: the initials ink the theme `bg` color (inverted); the brackets/background cell inks
//!   the theme `accent` — so it reads as a colored avatar chip. Caller can override via `fg`.
//! **Semantic face**: `role = .label`. No native widget — composite cell only.
//! **Design call**: we limit to 2 initials max (truncated silently); longer strings render clipped.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

pub const Avatar = struct {
    control: Control,
    /// The initials to display (1–2 chars; longer strings are silently clipped to 2).
    initials: []const u8,
    /// Per-instance background/fill color. `.default` ⇒ theme `accent`.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — composite cell only
    };

    pub fn init(initials: []const u8) Avatar {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = initials },
            .initials = initials,
        };
    }

    /// The visible initials string: at most 2 bytes (ASCII path — initials are typically A–Z).
    /// Design call: we take byte-level slicing and let the render clip; this is fine for ASCII
    /// initials. Callers with multi-byte initials get clipped at the render boundary, which is
    /// safe (drawText clips at `end`).
    fn visibleInitials(self: *const Avatar) []const u8 {
        if (self.initials.len <= 2) return self.initials;
        return self.initials[0..2];
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Avatar = @fieldParentPtr("control", c);
        // "[" + initials (1–2 chars) + "]"
        const init_w: u16 = @min(@as(u16, @intCast(self.visibleInitials().len)), 2);
        const w: u16 = @min(1 +| init_w +| 1, avail.w); // "[" + initials + "]"
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Avatar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;

        // Fill color: caller override or the theme's accent (the "colored chip" identity).
        const fill: Color = if (self.fg != .default) self.fg else s.theme.color(.accent);
        // Inverted: text inks the surface background color so it reads as "light text on dark chip".
        const text_col: Color = s.theme.color(.bg);

        var x = render.drawText(s, r.x, r.y, end, "[", fill);
        x = render.drawText(s, x, r.y, end, self.visibleInitials(), text_col);
        _ = render.drawText(s, x, r.y, end, "]", fill);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Avatar: measure — 1 initial: width = 3" {
    var a = Avatar.init("A");
    const d = a.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d.w); // "[" + "A" + "]"
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Avatar: measure — 2 initials: width = 4" {
    var a = Avatar.init("AB");
    const d = a.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w); // "[" + "AB" + "]"
}

test "Avatar: measure — >2 initials clipped to 2, width = 4" {
    var a = Avatar.init("ABC");
    const d = a.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d.w); // visibleInitials = "AB"
}

test "Avatar: measure — zero height returns zero size" {
    var a = Avatar.init("AB");
    const d = a.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Avatar: render — brackets in accent, initials in bg (inverted chip)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = Avatar.init("JD");
    _ = a.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    a.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    a.control.render(&s);
    // Default theme: accent = yellow, bg = black
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // bracket = accent
    try testing.expectEqualStrings("J", s.at(1, 0).glyph());
    try testing.expectEqual(core.Color.black, s.at(1, 0).fg); // initials = bg (inverted)
    try testing.expectEqualStrings("D", s.at(2, 0).glyph());
    try testing.expectEqualStrings("]", s.at(3, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(3, 0).fg); // bracket = accent
}

test "Avatar: explicit fg override replaces accent for brackets" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = Avatar.init("SC");
    a.fg = .cyan; // explicit fill override
    _ = a.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    a.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    a.control.render(&s);
    try testing.expectEqual(core.Color.cyan, s.at(0, 0).fg); // bracket uses explicit fill
}

test "Avatar: role = .label, widget = null, name = initials" {
    const a = Avatar.init("JS");
    try testing.expectEqual(core.Role.label, a.control.role);
    try testing.expect(a.control.vtable.widget == null);
    try testing.expectEqualStrings("JS", a.control.name);
}

test "Avatar: children returns empty slice" {
    var a = Avatar.init("AB");
    const ch = a.control.vtable.children(&a.control);
    try testing.expectEqual(@as(usize, 0), ch.len);
}
