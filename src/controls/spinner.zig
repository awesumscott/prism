//! `Spinner` — a busy/activity indicator (the rotating progress glyph, not a numeric up-down).
//!
//! Cycles a small glyph sequence driven by caller-owned ticks: the caller calls `tick()` from its
//! frame loop to advance the animation; the spinner itself is purely stateful — no timers, no
//! threads. This mirrors the prism design principle of keeping controls free of scheduling side-effects.
//!
//! **Glyph tiers**:
//! - `unicode`/`cp437`: braille spinner `⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏` (8-frame)
//! - `ascii7`: `| / - \` (4-frame)
//!
//! **Optional label**: when `label` is non-empty it is rendered to the right of the glyph with a
//! separating space.
//!
//! **Semantic face**: `role = .region`. Not interactive (`on_key` null). `widget = null`.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

// Braille spinner frames (10-frame cycle, each is a 3-byte UTF-8 sequence in the U+28xx block).
const braille_frames: []const []const u8 = &.{
    "\xe2\xa0\x8b", // U+280B ⠋
    "\xe2\xa0\x99", // U+2819 ⠙
    "\xe2\xa0\xb9", // U+2839 ⠹
    "\xe2\xa0\xb8", // U+2838 ⠸
    "\xe2\xa0\xbc", // U+283C ⠼
    "\xe2\xa0\xb4", // U+2834 ⠴
    "\xe2\xa0\xa6", // U+2826 ⠦
    "\xe2\xa0\xa7", // U+2827 ⠧
    "\xe2\xa0\x87", // U+2807 ⠇
    "\xe2\xa0\x8f", // U+280F ⠏
};

// ASCII-7 fallback frames (4-frame cycle).
const ascii_frames: []const []const u8 = &.{ "|", "/", "-", "\\" };

pub const Spinner = struct {
    control: Control,
    /// Animation frame index. Advanced by `tick()`.
    frame: usize = 0,
    /// Optional label shown to the right of the glyph.
    label: []const u8 = "",
    /// Per-instance foreground; `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null
    };

    pub fn init() Spinner {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .region,
                // on_key null: purely a display indicator
            },
        };
    }

    /// Advance the animation by one frame. Safe to call every frame from the render loop.
    pub fn tick(self: *Spinner) void {
        const n = frameCount();
        self.frame = (self.frame + 1) % n;
        self.control.invalidate(.visual);
    }

    fn frameCount() usize {
        return switch (glyphs.current()) {
            .ascii7 => ascii_frames.len,
            .cp437, .unicode => braille_frames.len,
        };
    }

    fn currentGlyph(frame: usize) []const u8 {
        return switch (glyphs.current()) {
            .ascii7 => ascii_frames[frame % ascii_frames.len],
            .cp437, .unicode => braille_frames[frame % braille_frames.len],
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *const Spinner = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        // Width: 1 (glyph column, always 1 wide in cell context) + optional " label"
        const glyph_w: u16 = 1;
        const label_w: u16 = if (self.label.len > 0) 1 +| ctx.textWidth(self.label) else 0;
        const w: u16 = @min(glyph_w +| label_w, avail.w);
        return .{ .w = w, .h = ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Spinner = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const col: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const glyph_str = currentGlyph(self.frame);
        var x = render.drawText(s, r.x, r.y, end, glyph_str, col);
        if (self.label.len > 0 and x < end) {
            x = render.drawText(s, x, r.y, end, " ", col);
            _ = render.drawText(s, x, r.y, end, self.label, col);
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Spinner: init — frame 0, role = .region, no widget, not focusable" {
    const sp = Spinner.init();
    try testing.expectEqual(@as(usize, 0), sp.frame);
    try testing.expectEqual(core.Role.region, sp.control.role);
    try testing.expect(sp.control.vtable.widget == null);
    try testing.expect(sp.control.on_key == null);
}

test "Spinner: tick cycles through ascii7 frames (4-frame wrap)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    try testing.expectEqual(@as(usize, 0), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 1), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 2), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 3), sp.frame);
    sp.tick();
    try testing.expectEqual(@as(usize, 0), sp.frame); // wraps at 4
}

test "Spinner: tick cycles through braille frames (10-frame wrap)" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    for (0..10) |_| sp.tick();
    try testing.expectEqual(@as(usize, 0), sp.frame); // full cycle back to 0
}

test "Spinner: renders ascii7 glyph '|' at frame 0" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    _ = sp.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("|", s.at(0, 0).glyph()); // frame 0 = '|'
}

test "Spinner: renders ascii7 glyph '/' at frame 1" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    sp.tick(); // frame → 1
    _ = sp.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("/", s.at(0, 0).glyph()); // frame 1 = '/'
}

test "Spinner: label rendered after glyph with separator space" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    sp.label = "Loading";
    _ = sp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s);
    try testing.expectEqualStrings("|", s.at(0, 0).glyph()); // glyph
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph()); // separator
    try testing.expectEqualStrings("L", s.at(2, 0).glyph()); // label starts
    try testing.expectEqualStrings("o", s.at(3, 0).glyph());
}

test "Spinner: measures width = 1 (no label), 1 + 1 + label_len (with label)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var sp = Spinner.init();
    const d1 = sp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d1.w);
    sp.label = "Hi";
    const d2 = sp.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d2.w); // 1 (glyph) + 1 (space) + 2 (Hi)
}

test "Spinner: w=0/h=0 guard — render and measure do not panic" {
    var sp = Spinner.init();
    const d = sp.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
    sp.control.arrange(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    var s = try Surface.init(testing.allocator, 1, 1);
    defer s.deinit(testing.allocator);
    sp.control.render(&s); // must not panic
}

test "Spinner: no children" {
    const sp = Spinner.init();
    try testing.expectEqual(@as(usize, 0), sp.control.vtable.children(&sp.control).len);
}
