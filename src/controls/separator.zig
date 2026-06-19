//! `Separator` — a 1-cell horizontal (or vertical) divider line drawn with box-drawing glyphs
//! (WPF Separator / GtkSeparator / NSBox divider). Uses the theme `border` color. Not focusable.
//! role = `.region`.
//!
//! **Cell render**: horizontal draws `─` (U+2500, or `-` on ascii7) across its full width;
//! vertical draws `│` (U+2502, or `|`) down its full height, one column wide.
//!
//! **Native mapping**: no native widget — a separator is purely visual chrome; `widget` is null.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const glyphs = core.glyphs;

pub const Orientation = @import("panels/stack_panel.zig").Orientation;

pub const Separator = struct {
    control: Control,
    orientation: Orientation = .horizontal,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — no native widget (purely visual)
    };

    pub fn init() Separator {
        return .{ .control = .{ .vtable = &vtable, .role = .region } };
    }

    pub fn initOriented(o: Orientation) Separator {
        return .{ .control = .{ .vtable = &vtable, .role = .region }, .orientation = o };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Separator = @fieldParentPtr("control", c);
        return switch (self.orientation) {
            .horizontal => .{
                .w = avail.w,
                .h = if (avail.h == 0) 0 else ctx.line_height,
            },
            .vertical => .{
                .w = 1,
                .h = avail.h,
            },
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Separator = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const col = s.theme.color(.border);
        const tier = glyphs.current();
        switch (self.orientation) {
            .horizontal => {
                const glyph: []const u8 = switch (tier) {
                    .ascii7 => "-",
                    .cp437, .unicode => "\xe2\x94\x80", // U+2500 ─
                };
                var x = r.x;
                const x_end = r.x +| r.w;
                while (x < x_end) : (x += 1) {
                    _ = render.drawText(s, x, r.y, x + 1, glyph, col);
                }
            },
            .vertical => {
                const glyph: []const u8 = switch (tier) {
                    .ascii7 => "|",
                    .cp437, .unicode => "\xe2\x94\x82", // U+2502 │
                };
                var y = r.y;
                const y_end = r.y +| r.h;
                while (y < y_end) : (y += 1) {
                    _ = render.drawText(s, r.x, y, r.x + 1, glyph, col);
                }
            },
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Separator(horizontal): measures full width × 1 row" {
    var sep = Separator.init();
    const d = sep.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 20), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Separator(vertical): measures 1 col × full height" {
    var sep = Separator.initOriented(.vertical);
    const d = sep.control.measure(.{ .w = 10, .h = 8 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.w);
    try testing.expectEqual(@as(u16, 8), d.h);
}

test "Separator: avail h=0 → zero height (horizontal)" {
    var sep = Separator.init();
    const d = sep.control.measure(.{ .w = 20, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Separator: not focusable (on_key is null), no native widget" {
    const sep = Separator.init();
    try testing.expect(sep.control.on_key == null);
    try testing.expect(sep.control.vtable.widget == null);
}

test "Separator(horizontal): renders a line glyph in border color across its width" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var sep = Separator.init();
    _ = sep.control.measure(.{ .w = 5, .h = 1 }, core.layout.cell);
    sep.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 1 });
    var s = try Surface.init(testing.allocator, 5, 1);
    defer s.deinit(testing.allocator);
    sep.control.render(&s);
    const border_col = s.theme.color(.border);
    var x: u16 = 0;
    while (x < 5) : (x += 1) {
        try testing.expectEqual(border_col, s.at(x, 0).fg);
    }
    // Not blank — carries a drawing glyph.
    try testing.expect(!std.mem.eql(u8, s.at(0, 0).glyph(), " "));
}

test "Separator(vertical): renders a vertical glyph down its column" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var sep = Separator.initOriented(.vertical);
    _ = sep.control.measure(.{ .w = 1, .h = 4 }, core.layout.cell);
    sep.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 4 });
    var s = try Surface.init(testing.allocator, 1, 4);
    defer s.deinit(testing.allocator);
    sep.control.render(&s);
    const border_col = s.theme.color(.border);
    var y: u16 = 0;
    while (y < 4) : (y += 1) {
        try testing.expectEqual(border_col, s.at(0, y).fg);
        try testing.expect(!std.mem.eql(u8, s.at(0, y).glyph(), " "));
    }
}

test "Separator(ascii7 tier): uses '-' and '|' rather than box-drawing glyphs" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sep_h = Separator.init();
    _ = sep_h.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    sep_h.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var sh = try Surface.init(testing.allocator, 3, 1);
    defer sh.deinit(testing.allocator);
    sep_h.control.render(&sh);
    try testing.expectEqualStrings("-", sh.at(0, 0).glyph());

    var sep_v = Separator.initOriented(.vertical);
    _ = sep_v.control.measure(.{ .w = 1, .h = 2 }, core.layout.cell);
    sep_v.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 2 });
    var sv = try Surface.init(testing.allocator, 1, 2);
    defer sv.deinit(testing.allocator);
    sep_v.control.render(&sv);
    try testing.expectEqualStrings("|", sv.at(0, 0).glyph());
}
