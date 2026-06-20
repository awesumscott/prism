//! `Breadcrumb` — a horizontal navigation trail: `Home › Products › Widget` (ascii7: `Home > Products > Widget`).
//!
//! **Segments**: a `[]const Segment` slice; the last segment is the active/current one and renders in the
//! theme accent. Earlier segments are plain `fg`; the separator (`›` unicode / `>` ascii7) between them is
//! also `fg` (dim navigation chrome). Each segment may carry an optional `.invoke` action gated by a cap
//! (`PUBLIC` = 0 means no gate — navigating is almost always public).
//!
//! **Semantic face**: `role = .group`; all segments are inline text (no child `Control` allocation needed).
//! An agent wishing to navigate to a segment can invoke the action carried in `Segment.action.handler`
//! via the semantic invocation path (the control holds its own action slice).
//!
//! **Layout**: single-row horizontal composite. `measure` sums the rendered widths: segment text + "sep "
//! between each pair, clamped to `avail.w`. `children()` is always empty — no sub-tree management.
//!
//! **Widget**: `null` — composite cell-only, no native widget mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

/// A single step in the breadcrumb trail.
pub const Segment = struct {
    /// Display label for this segment.
    label: []const u8,
    /// Optional navigate action. Set `handler` to wire navigation; `cap = PUBLIC` by default.
    action: core.Action = .{ .verb = .invoke, .cap = core.PUBLIC },
};

pub const Breadcrumb = struct {
    control: Control,
    /// The trail segments, ordered left-to-right; the last is the active/current location.
    segments: []const Segment,
    /// Foreground override for non-active segments. `.default` ⇒ theme `fg`.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — cell-composite only
    };

    pub fn init(segments: []const Segment) Breadcrumb {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                // No on_key: breadcrumbs are not keyboard-interactive (navigation is triggered via
                // the semantic invoke action, not the key route). Tab-focus falls to the container.
                // `name` = last segment label (the active/current location in the trail), so an agent
                // reading the semantic projection knows where the user is without inspecting children.
                .name = if (segments.len > 0) segments[segments.len - 1].label else "",
            },
            .segments = segments,
        };
    }

    // ── separator glyph ─────────────────────────────────────────────────────────────────────────

    fn sep() []const u8 {
        return switch (glyphs.current()) {
            .ascii7, .cp437 => ">",
            .unicode => "\xe2\x80\xba", // U+203A ›
        };
    }

    // ── inline width of the full trail ──────────────────────────────────────────────────────────

    fn trailWidth(self: *const Breadcrumb, ctx: core.LayoutContext) u16 {
        if (self.segments.len == 0) return 0;
        var w: u16 = 0;
        const sep_str = sep();
        for (self.segments, 0..) |seg, i| {
            w +|= ctx.textWidth(seg.label);
            if (i + 1 < self.segments.len) {
                // " sep " — a space before and after the separator
                w +|= ctx.textWidth(" ");
                w +|= ctx.textWidth(sep_str);
                w +|= ctx.textWidth(" ");
            }
        }
        return w;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Breadcrumb = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        const w = @min(self.trailWidth(ctx), avail.w);
        if (w == 0) return .{ .w = 0, .h = 0 }; // no content → no size
        return .{ .w = w, .h = @min(ctx.line_height, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
        // No child Controls to arrange; all paint is inline in renderFn.
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Breadcrumb = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0 or self.segments.len == 0) return;

        const base_fg: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const accent = s.theme.color(.accent);
        const end = r.x +| r.w;
        const sep_str = sep();
        const last_i = self.segments.len - 1;

        var x = r.x;
        for (self.segments, 0..) |seg, i| {
            if (x >= end) break;
            const col: Color = if (i == last_i) accent else base_fg;
            x = render.drawText(s, x, r.y, end, seg.label, col);
            if (i < last_i) {
                x = render.drawText(s, x, r.y, end, " ", base_fg);
                x = render.drawText(s, x, r.y, end, sep_str, base_fg);
                x = render.drawText(s, x, r.y, end, " ", base_fg);
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        // No child Controls — segments are inline text, not composited sub-trees.
        return &.{};
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Breadcrumb: empty segments → zero size" {
    var bc = Breadcrumb.init(&.{});
    const d = bc.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Breadcrumb: single segment measures exactly its label width" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var bc = Breadcrumb.init(&.{.{ .label = "Home" }});
    const d = bc.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    // "Home" = 4 chars; h = 1 (cell line_height)
    try testing.expectEqual(@as(u16, 4), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Breadcrumb: two segments measure label + sep widths" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // ascii7 sep = ">"; "A > B" = 1 + 1 + 1 + 1 + 1 = 5
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    const d = bc.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), d.w);
}

test "Breadcrumb: measure clamps to avail.w" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // "Products > Details" = 8 + 3 + 7 = 18; clamp to 10
    var bc = Breadcrumb.init(&.{ .{ .label = "Products" }, .{ .label = "Details" } });
    const d = bc.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 10), d.w);
}

test "Breadcrumb: avail.h == 0 returns zero size" {
    var bc = Breadcrumb.init(&.{.{ .label = "X" }});
    const d = bc.control.measure(.{ .w = 20, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Breadcrumb: children() always empty (inline text, no child controls)" {
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    try testing.expectEqual(@as(usize, 0), bc.control.vtable.children(&bc.control).len);
}

test "Breadcrumb: role = .group, no on_key, no native widget" {
    const bc = Breadcrumb.init(&.{.{ .label = "X" }});
    try testing.expectEqual(core.Role.group, bc.control.role);
    try testing.expect(bc.control.on_key == null);
    try testing.expect(bc.control.vtable.widget == null);
}

test "Breadcrumb: last segment renders in accent, earlier in fg (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // "A > B": A at x=0 (fg), sep at x=2, B at x=4 (accent)
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    _ = bc.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    bc.control.render(&s);

    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // default theme fg = green
    try testing.expectEqualStrings(">", s.at(2, 0).glyph());
    try testing.expectEqualStrings("B", s.at(4, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(4, 0).fg); // accent = yellow
}

test "Breadcrumb: three segments — separator between each pair, last is accent" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // "A > B > C": A(0) sp(1) >(2) sp(3) B(4) sp(5) >(6) sp(7) C(8)
    var bc = Breadcrumb.init(&.{
        .{ .label = "A" },
        .{ .label = "B" },
        .{ .label = "C" },
    });
    _ = bc.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    bc.control.render(&s);

    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings(">", s.at(2, 0).glyph());
    try testing.expectEqualStrings("B", s.at(4, 0).glyph());
    try testing.expectEqualStrings(">", s.at(6, 0).glyph());
    try testing.expectEqualStrings("C", s.at(8, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(8, 0).fg); // last = accent
    try testing.expectEqual(core.Color.green, s.at(4, 0).fg);  // middle = fg
}

test "Breadcrumb: render clips gracefully at rect boundary (narrow rect)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // Rect width=3 is narrower than the full "A > B"; should not crash
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    _ = bc.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    bc.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var s = try Surface.init(testing.allocator, 3, 1);
    defer s.deinit(testing.allocator);
    bc.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
}

test "Breadcrumb: semantic face — name = last segment label (current location)" {
    const bc = Breadcrumb.init(&.{
        .{ .label = "Home" },
        .{ .label = "Products" },
        .{ .label = "Widget" },
    });
    // The semantic projection uses `name` to identify WHERE the user is in the trail.
    try testing.expectEqualStrings("Widget", bc.control.name);
}

test "Breadcrumb: semantic face — empty segments gives empty name" {
    const bc = Breadcrumb.init(&.{});
    try testing.expectEqualStrings("", bc.control.name);
}

test "Breadcrumb: semantic face — single segment name is that segment" {
    const bc = Breadcrumb.init(&.{.{ .label = "Root" }});
    try testing.expectEqualStrings("Root", bc.control.name);
}
