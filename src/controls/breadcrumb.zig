//! `Breadcrumb` — a horizontal navigation trail: `Home › Products › Widget` (ascii7: `Home > Products > Widget`).
//!
//! **Segments**: a `[]const Segment` slice; the last segment is the active/current one and renders in the
//! theme accent. Earlier segments are plain `fg`; the separator (`›` unicode / `>` ascii7) between them is
//! also `fg` (dim navigation chrome). Each segment may carry an optional `.invoke` action gated by a cap
//! (`PUBLIC` = 0 means no gate — navigating is almost always public).
//!
//! **Semantic face**: `role = .group`, named by the live last segment (`vtable.semanticName`, so reassigning
//! `segments` is followed). Each segment (the first `MAX_SEGMENT_STUBS`) is a `.button` stub child, the
//! TabControl pattern, offering an `invoke` verb under the segment's cap: `invokeAction(stub, .invoke, caps)`
//! navigates. `activate(index, caps)` is the same act by index (what the C ABI calls). Navigating runs the
//! segment's own `action.handler` (if set; it receives the breadcrumb's control) and then `on_navigate`
//! (if set; it receives the index). The stubs draw nothing and take no layout.
//!
//! **Layout**: single-row horizontal composite. `measure` sums the rendered widths: segment text + "sep "
//! between each pair, clamped to `avail.w`. `children()` is always empty — no sub-tree management.
//!
//! **Widget**: `null` — composite cell-only, no native widget mapping in this wave.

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
const Action = core.Action;

/// A single step in the breadcrumb trail.
pub const Segment = struct {
    /// Display label for this segment.
    label: []const u8,
    /// The navigate action's gate and handler. `cap = PUBLIC` by default; `handler`, when set, runs on navigation
    /// with the breadcrumb's `Control`. `verb` is always `.invoke` (the stubs offer that whatever is written here).
    action: core.Action = .{ .verb = .invoke, .cap = core.PUBLIC },
};

/// Segments past this many have no semantic stub (an agent can still `activate` them by index).
pub const MAX_SEGMENT_STUBS = 16;

pub const Breadcrumb = struct {
    control: Control,
    /// The trail segments, ordered left-to-right; the last is the active/current location.
    segments: []const Segment,
    /// Foreground override for non-active segments. `.default` ⇒ theme `fg`.
    fg: Color = .default,
    /// Called after a segment's own handler when a segment is navigated (stub invoke or `activate`), with the
    /// breadcrumb's control, the segment's index and `on_navigate_ctx`.
    on_navigate: ?*const fn (c: *Control, index: usize, ctx: ?*anyopaque) void = null,
    on_navigate_ctx: ?*anyopaque = null,
    /// Backing for the segment stubs: rebuilt by `childrenFn` at the address it is walked at.
    sem_stubs: [MAX_SEGMENT_STUBS]Control = undefined,
    sem_actions: [MAX_SEGMENT_STUBS][1]Action = undefined,
    sem_kids: [MAX_SEGMENT_STUBS]*Control = undefined,

    pub const ActivateError = error{ OutOfRange, Denied, Disabled };

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — cell-composite only
        .owner_draw = true,
        .semanticName = semanticNameFn,
    };

    const stub_vtable = Control.VTable{
        .measure = stubMeasure,
        .arrange = stubArrange,
        .render = stubRender,
        .children = core.noopChildren,
    };
    fn stubMeasure(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{};
    }
    fn stubArrange(_: *Control, _: Rect) void {}
    fn stubRender(_: *const Control, _: *Surface) void {}

    /// Navigate to segment `index` if `caps` holds its cap and the breadcrumb is not disabled: the segment's handler, then `on_navigate`.
    pub fn activate(self: *Breadcrumb, index: usize, caps: core.CapSet) ActivateError!void {
        if (index >= self.segments.len) return error.OutOfRange;
        if (!caps.has(self.segments[index].action.cap)) return error.Denied;
        if (self.control.sem_state.disabled) return error.Disabled; // as `invokeAction`: a disabled control refuses every verb
        self.fire(index);
    }

    fn fire(self: *Breadcrumb, index: usize) void {
        if (self.segments[index].action.handler) |h| h(&self.control, self.control.ctx);
        if (self.on_navigate) |f| f(&self.control, index, self.on_navigate_ctx);
    }

    /// The stubs' shared handler: `ctx` is the owning breadcrumb, the index is the stub's offset in `sem_stubs`.
    fn stubInvoke(node: *Control, ctx: ?*anyopaque) void {
        const self: *Breadcrumb = @ptrCast(@alignCast(ctx orelse return));
        const index = (@intFromPtr(node) - @intFromPtr(&self.sem_stubs)) / @sizeOf(Control);
        if (index < self.segments.len) self.fire(index);
    }

    /// The projected name is the live last segment, so assigning `segments` after init is followed.
    fn semanticNameFn(c: *const Control) []const u8 {
        const self: *const Breadcrumb = @fieldParentPtr("control", c);
        return if (self.segments.len > 0) self.segments[self.segments.len - 1].label else "";
    }

    pub fn init(segments: []const Segment) Breadcrumb {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                // No on_keystroke: breadcrumbs are not keyboard-interactive (navigation is triggered via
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
        const self: *Breadcrumb = @constCast(@fieldParentPtr("control", c));
        const n = @min(self.segments.len, MAX_SEGMENT_STUBS);
        // The segments are inline text; only their semantic stubs are children (zero rect, born clean, as
        // TabControl's). Rebuilt at the walked address, so a moved Breadcrumb's self-pointers stay valid.
        for (self.segments[0..n], 0..) |seg, i| {
            self.sem_actions[i] = .{.{ .verb = .invoke, .cap = seg.action.cap, .handler = stubInvoke }};
            self.sem_stubs[i] = Control{
                .vtable = &stub_vtable,
                .role = .button,
                .name = seg.label,
                .sem_state = .{ .selected = (i + 1 == self.segments.len), .disabled = c.sem_state.disabled },
                .actions = &self.sem_actions[i],
                .ctx = self,
                .needs_measure = false,
                .needs_arrange = false,
                .needs_render = false,
            };
            self.sem_kids[i] = &self.sem_stubs[i];
        }
        return self.sem_kids[0..n];
    }

    /// Pixel-paint vtable body (Projection 2) — the trail is inline text, so the honest native projection is
    /// a flat panel strip carrying each segment label (earlier segments fg, the last/current segment accent)
    /// joined by `sep()` separators (in the border token). No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Breadcrumb = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;
        if (self.segments.len == 0) return;

        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);

        const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
        const base_rgba = painter.resolveColor(base, false);
        const accent_rgba = painter.resolveColor(theme.color(.accent), false);
        const border_rgba = painter.resolveColor(theme.color(.border), false);
        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const right = r.x +| r.w -| pad;
        const ty = r.y +| pad;
        const last_i = self.segments.len - 1;

        var x = r.x +| pad;
        for (self.segments, 0..) |seg, i| {
            if (x >= right) break;
            const col_rgba = if (i == last_i) accent_rgba else base_rgba;
            painter.drawText(x, ty, seg.label, col_rgba, bg_rgba);
            x +|= @as(u32, painter.ps.metrics.textWidth(seg.label));
            if (i < last_i) {
                // " sep " — the same three pieces the trail's width counts
                for ([_][]const u8{ " ", sep(), " " }) |piece| {
                    painter.drawText(x, ty, piece, border_rgba, bg_rgba);
                    x +|= @as(u32, painter.ps.metrics.textWidth(piece));
                }
            }
        }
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

test "Breadcrumb: children() are one zero-size button stub per segment, nothing arranged or painted" {
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    const kids = bc.control.vtable.children(&bc.control);
    try testing.expectEqual(@as(usize, 2), kids.len);
    try testing.expectEqual(core.Role.button, kids[0].role);
    try testing.expectEqualStrings("A", kids[0].name);
    try testing.expect(!kids[0].sem_state.selected);
    try testing.expect(kids[1].sem_state.selected); // the current location
    try testing.expectEqual(@as(u16, 0), kids[0].rect.w);
    try testing.expectEqual(@as(usize, 0), bc.control.actions.len);
}

var nav_hits: [3]u32 = .{ 0, 0, 0 };
var nav_last: usize = 99;
fn segHandler(_: *Control, ctx: ?*anyopaque) void {
    const i: *const usize = @ptrCast(@alignCast(ctx.?));
    nav_hits[i.*] += 1;
}
fn onNav(_: *Control, index: usize, _: ?*anyopaque) void {
    nav_last = index;
}

test "Breadcrumb: invokeAction on segment 1's stub runs segment 1's handler (and on_navigate); no cap is Denied" {
    const invokeAction = @import("../semantic/semantic.zig").invokeAction;
    nav_hits = .{ 0, 0, 0 };
    nav_last = 99;
    var bc = Breadcrumb.init(&.{
        .{ .label = "A", .action = .{ .verb = .invoke, .handler = segHandler } },
        .{ .label = "B", .action = .{ .verb = .invoke, .cap = 7, .handler = segHandler } },
    });
    var which: usize = 1;
    bc.control.ctx = &which; // the handler reads the breadcrumb's ctx
    bc.on_navigate = onNav;
    const kids = bc.control.vtable.children(&bc.control);
    try testing.expectEqual(@as(usize, 1), kids[1].actions.len);
    try testing.expectEqual(core.Verb.invoke, kids[1].actions[0].verb);
    try testing.expectError(error.Denied, invokeAction(kids[1], .invoke, .{}));
    try testing.expectEqual(@as(u32, 0), nav_hits[1]);
    try invokeAction(kids[1], .invoke, .{ .held = &.{7} });
    try testing.expectEqual(@as(u32, 1), nav_hits[1]);
    try testing.expectEqual(@as(usize, 1), nav_last);
    try invokeAction(kids[0], .invoke, .{}); // PUBLIC
    try testing.expectEqual(@as(u32, 2), nav_hits[1]); // segment 0's handler ran too (it counts into ctx's slot, 1)
    try testing.expectEqual(@as(usize, 0), nav_last);
}

test "Breadcrumb: a segment with no handler still navigates through on_navigate (the stub is never NoHandler)" {
    const invokeAction = @import("../semantic/semantic.zig").invokeAction;
    nav_last = 99;
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    bc.on_navigate = onNav;
    const kids = bc.control.vtable.children(&bc.control);
    try invokeAction(kids[0], .invoke, .{});
    try testing.expectEqual(@as(usize, 0), nav_last);
}

test "Breadcrumb: activate checks the range and the cap, then navigates" {
    nav_last = 99;
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B", .action = .{ .verb = .invoke, .cap = 3 } } });
    bc.on_navigate = onNav;
    try testing.expectError(error.OutOfRange, bc.activate(2, .{}));
    try testing.expectError(error.Denied, bc.activate(1, .{}));
    try testing.expectEqual(@as(usize, 99), nav_last);
    try bc.activate(1, .{ .held = &.{3} });
    try testing.expectEqual(@as(usize, 1), nav_last);
}

test "Breadcrumb: activate on a disabled breadcrumb is refused and navigates nothing" {
    nav_last = 99;
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    bc.on_navigate = onNav;
    bc.control.sem_state.disabled = true;
    try testing.expectError(error.Disabled, bc.activate(1, .{}));
    try testing.expectEqual(@as(usize, 99), nav_last);
    bc.control.sem_state.disabled = false;
    try bc.activate(1, .{});
    try testing.expectEqual(@as(usize, 1), nav_last);
}

test "Breadcrumb: the projection lists an invoke verb per segment, attenuated by the viewer's caps" {
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B", .action = .{ .verb = .invoke, .cap = 3 } } });
    var v = @import("../semantic/text_sink.zig").SemanticText{};
    @import("../semantic/projection.zig").semanticView(&bc.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "button \"A\" {invoke}") != null);
    try testing.expect(std.mem.find(u8, v.slice(), "button \"B\"") != null);
    try testing.expect(std.mem.find(u8, v.slice(), "\"B\" {invoke}") == null); // cap 3 not held: attenuated away
}

test "Breadcrumb: reassigning `segments` is followed by the projected name" {
    var bc = Breadcrumb.init(&.{.{ .label = "Home" }});
    try testing.expectEqualStrings("Home", bc.control.vtable.semanticName.?(&bc.control));
    bc.segments = &.{ .{ .label = "Home" }, .{ .label = "Docs" } };
    try testing.expectEqualStrings("Docs", bc.control.vtable.semanticName.?(&bc.control));
    bc.segments = &.{};
    try testing.expectEqualStrings("", bc.control.vtable.semanticName.?(&bc.control));
}

test "Breadcrumb: role = .group, no on_keystroke, no native widget" {
    const bc = Breadcrumb.init(&.{.{ .label = "X" }});
    try testing.expectEqual(core.Role.group, bc.control.role);
    try testing.expect(!bc.control.takesKeys());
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
    try testing.expectEqual(core.Color.green, s.at(4, 0).fg); // middle = fg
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

// ── native pixel paint — the trail strip + accent last segment (rendering Projection 2) ─────────────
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
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "Breadcrumb native paint: the trail strip inks the last segment in accent (the defining feature)" {
    var bc = Breadcrumb.init(&.{ .{ .label = "Home" }, .{ .label = "Widget" } });
    bc.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };
    var ps = try PixelSurface.init(testing.allocator, 200, 20);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 20 });
    bc.control.paint(&painter, bc.control.rect, &native_test_theme);
    // The last segment inks accent (yellow) somewhere on the strip.
    const accent = rgbaOf(.yellow, false);
    var found_accent = false;
    var y: u32 = 0;
    while (y < 20 and !found_accent) : (y += 1) {
        var x: u32 = 0;
        while (x < 200) : (x += 1) {
            if (ps.get(x, y) == accent) {
                found_accent = true;
                break;
            }
        }
    }
    try testing.expect(found_accent);
    // Earlier segments ink fg (green).
    const fg = rgbaOf(.green, false);
    var found_fg = false;
    y = 0;
    while (y < 20 and !found_fg) : (y += 1) {
        var x: u32 = 0;
        while (x < 60) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found_fg = true;
                break;
            }
        }
    }
    try testing.expect(found_fg);
}

test "Breadcrumb native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    bc.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };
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
    try testing.expect(!bc.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 200, 20);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 20 });
    bc.control.paint(&painter, bc.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Breadcrumb native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    _ = bc.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    bc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    bc.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph()); // strip unchanged
    try testing.expectEqual(core.Color.yellow, s.at(4, 0).fg); // last segment accent
}

test "Breadcrumb native paint: the separator is sep(), not a hard-coded '>' (01M970B92)" {
    const saved = glyphs.mode;
    glyphs.force(.unicode); // sep() is U+203A here, so a literal " > " paints differently
    defer glyphs.mode = saved;
    var bc = Breadcrumb.init(&.{ .{ .label = "A" }, .{ .label = "B" } });
    bc.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 20 };
    var ps = try PixelSurface.init(testing.allocator, 80, 20);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 80, .h = 20 });
    bc.control.paint(&painter, bc.control.rect, &native_test_theme);

    // The reference: the same trail laid out by hand with sep().
    var rs = try PixelSurface.init(testing.allocator, 80, 20);
    defer rs.deinit(testing.allocator);
    var rp = PixelPainter.init(&rs, .{ .x = 0, .y = 0, .w = 80, .h = 20 });
    const bg = rgbaOf(.black, true);
    rp.fillRect(.{ .x = 0, .y = 0, .w = 80, .h = 20 }, bg);
    const m = core.PixelMetrics{};
    const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
    var x = pad;
    rp.drawText(x, pad, "A", rgbaOf(.green, false), bg);
    x += rs.metrics.textWidth("A");
    for ([_][]const u8{ " ", Breadcrumb.sep(), " " }) |piece| {
        rp.drawText(x, pad, piece, rgbaOf(.blue, false), bg);
        x += rs.metrics.textWidth(piece);
    }
    rp.drawText(x, pad, "B", rgbaOf(.yellow, false), bg);
    try testing.expectEqualSlices(u32, rs.pixels[0 .. 80 * 20], ps.pixels[0 .. 80 * 20]);
}
