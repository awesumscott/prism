//! `Expander` — a collapsible header + single content child (WPF Expander / GtkExpander /
//! NSDisclosure). A clickable header row toggles between collapsed (▸ + title) and expanded
//! (▾ + title); when COLLAPSED the content child is NOT measured, arranged, rendered, or included
//! in `children()` — mirroring TabControl/ScrollViewer's visibility discipline.
//!
//! **Keys**: Enter/Space on the header toggle expanded/collapsed.
//! **Semantic face**: `role = .group`, focusable (header is the interactive element).
//! **Composite layout**: total height = header row (1 cell) + content height (only when expanded).

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

pub const Expander = struct {
    control: Control,
    /// The title shown in the header row.
    title: []const u8,
    /// The single collapsible content child.
    content: *Control,
    /// Whether the content is currently visible (expanded).
    expanded: bool = false,
    /// Per-instance foreground for the header text. `.default` ⇒ theme fg/accent.
    fg: Color = .default,
    /// Cached child list: `&.{content}` when expanded, `&.{}` when collapsed.
    _expanded_children: [1]*Control = undefined,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — no direct native mapping in this wave
    };

    pub fn init(title: []const u8, content: *Control) Expander {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_key = onKey,
            },
            .title = title,
            .content = content,
        };
    }

    /// Toggle between expanded and collapsed states. Invalidates at the measure level
    /// because the visible content height changes.
    pub fn toggle(self: *Expander) void {
        self.expanded = !self.expanded;
        self.control.invalidate(.measure);
    }

    // ── header row height is always ctx.line_height ────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Expander = @fieldParentPtr("control", c);
        if (avail.h == 0) return .{ .w = 0, .h = 0 };
        const header_h = ctx.line_height;
        // Header width: "▸ " or "▾ " (2 cols) + title
        const arrow_w: u16 = 2; // arrow glyph (1 col) + space (1 col)
        const header_w: u16 = arrow_w +| ctx.textWidth(self.title);

        if (!self.expanded) {
            return .{
                .w = @min(header_w, avail.w),
                .h = @min(header_h, avail.h),
            };
        }

        // Expanded: measure content with the remaining height.
        const content_avail_h: u16 = if (avail.h > header_h) avail.h - header_h else 0;
        const content_size = self.content.measure(
            .{ .w = avail.w, .h = content_avail_h },
            ctx,
        );
        return .{
            .w = @min(@max(header_w, content_size.w), avail.w),
            .h = @min(header_h +| content_size.h, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Expander = @fieldParentPtr("control", c);
        // The header occupies the top row; content (if expanded) fills the rest.
        const header_h: u16 = 1; // cell context: 1 row
        if (self.expanded) {
            const content_y = final.y +| header_h;
            const content_h: u16 = if (final.h > header_h) final.h - header_h else 0;
            self.content.arrange(.{
                .x = final.x,
                .y = content_y,
                .w = final.w,
                .h = content_h,
            });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Expander = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;

        // Header row
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const hdr_col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;

        const tier = glyphs.current();
        // Arrow glyph: ▸ (collapsed) or ▾ (expanded); ascii7: ">" or "v"
        const arrow: []const u8 = switch (tier) {
            .ascii7 => if (self.expanded) "v" else ">",
            .cp437, .unicode => if (self.expanded)
                "\xe2\x96\xbe" // U+25BE ▾
            else
                "\xe2\x96\xb8", // U+25B8 ▸
        };

        var x = render.drawText(s, r.x, r.y, end, arrow, hdr_col);
        x = render.drawText(s, x, r.y, end, " ", hdr_col);
        _ = render.drawText(s, x, r.y, end, self.title, hdr_col);

        // Content (only when expanded and there's room below the header)
        if (self.expanded and r.h >= 2) {
            self.content.render(s);
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Expander = @fieldParentPtr("control", c);
        if (!self.expanded) return &.{}; // content is NOT in the tree when collapsed
        // Return a slice pointing to our cached single-element array.
        const self_mut: *Expander = @constCast(self);
        self_mut._expanded_children[0] = self.content;
        return self_mut._expanded_children[0..1];
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *Expander = @fieldParentPtr("control", c);
        if (key == '\r' or key == '\n' or key == ' ') {
            self.toggle();
            return true;
        }
        return false;
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

test "Expander: collapsed → header only (children returns empty)" {
    var content = TextBlock.init("hello");
    var exp = Expander.init("Section", &content.control);
    try testing.expect(!exp.expanded);
    try testing.expectEqual(@as(usize, 0), exp.control.vtable.children(&exp.control).len);
}

test "Expander: expanded → content included in children()" {
    var content = TextBlock.init("hello");
    var exp = Expander.init("Section", &content.control);
    exp.toggle();
    try testing.expect(exp.expanded);
    const ch = exp.control.vtable.children(&exp.control);
    try testing.expectEqual(@as(usize, 1), ch.len);
    try testing.expectEqual(&content.control, ch[0]);
}

test "Expander: collapsed measures only the header row" {
    var content = TextBlock.init("some long content here");
    var exp = Expander.init("Title", &content.control);
    // collapsed: h = 1 (just the header), w = len("▸ Title") = 2 + 5 = 7
    const d = exp.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
    // Width ≥ 7 (arrow + space + "Title")
    try testing.expect(d.w >= 7);
}

test "Expander: expanded measures header + content height" {
    var content = TextBlock.init("world");
    var exp = Expander.init("Hi", &content.control);
    exp.toggle(); // expand
    const d = exp.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    // Header (1) + content (1) = 2
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "Expander: Enter/Space toggle; other keys not consumed" {
    var content = TextBlock.init("x");
    var exp = Expander.init("T", &content.control);
    try testing.expect(!exp.expanded);
    try testing.expect(exp.control.on_key.?(&exp.control, '\r')); // Enter → expand
    try testing.expect(exp.expanded);
    try testing.expect(exp.control.on_key.?(&exp.control, ' ')); // Space → collapse
    try testing.expect(!exp.expanded);
    try testing.expect(!exp.control.on_key.?(&exp.control, 'x')); // 'x' not consumed
}

test "Expander: collapsed content is NOT arranged or rendered" {
    var content = TextBlock.init("hidden");
    var exp = Expander.init("T", &content.control);
    _ = exp.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // content should NOT have been arranged (rect stays zero from init).
    try testing.expectEqual(@as(u16, 0), content.control.rect.h);
}

test "Expander: header renders arrow + title into surface" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var content = TextBlock.init("body");
    var exp = Expander.init("Hi", &content.control);
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    exp.control.render(&s);
    try testing.expectEqualStrings(">", s.at(0, 0).glyph()); // collapsed arrow
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph()); // space
    try testing.expectEqualStrings("H", s.at(2, 0).glyph()); // title
    try testing.expectEqualStrings("i", s.at(3, 0).glyph());
}

test "Expander: expanded — content renders in the rows below the header" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var content = TextBlock.init("body");
    var exp = Expander.init("Hi", &content.control);
    exp.toggle(); // expand
    _ = exp.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    exp.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    exp.control.render(&s);
    try testing.expectEqualStrings("v", s.at(0, 0).glyph()); // expanded arrow
    // Content "body" should appear at row 1 (below the header).
    try testing.expectEqualStrings("b", s.at(0, 1).glyph());
    try testing.expectEqualStrings("o", s.at(1, 1).glyph());
}

test "Expander: role = .group, focusable, no native widget" {
    var content = TextBlock.init("x");
    const exp = Expander.init("T", &content.control);
    try testing.expectEqual(core.Role.group, exp.control.role);
    try testing.expect(exp.control.on_key != null);
    try testing.expect(exp.control.vtable.widget == null);
}
