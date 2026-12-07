//! `Accordion` — a vertical stack of titled expandable sections (like a stack of `Expander` controls).
//! Each section has a title + a single content child. Two modes:
//!   - `single_expand = false` (default): sections expand/collapse independently.
//!   - `single_expand = true`: opening one section collapses all others (radio-expand).
//! Semantically a `.group` (the accordion is a grouping region); each section header is focusable.
//! Up to `MAX_SECTIONS` sections (comptime constant — no allocator needed).
//!
//! **Keys** (when a section header is focused): Enter/Space toggle that section.
//! **Layout**: stacks sections vertically; each header row is the measured `nativeControlH` tall (1 cell, or a native control's height in pixels); content below.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Keystroke = core.Keystroke;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

/// Maximum number of sections in one Accordion (stack-allocated).
pub const MAX_SECTIONS = 16;

/// One section of the accordion: a title + a content child + its own sub-Control for focus routing.
pub const Section = struct {
    /// The title displayed in the header row.
    title: []const u8,
    /// The single collapsible content child.
    content: *Control,
    /// Whether this section is currently expanded.
    expanded: bool = false,
    /// The header sub-control — focus and key-routing hang off this.
    header_ctrl: Control = undefined,
    /// Back-pointer to the owning Accordion. Null until the first `children()` walk, which seats (and on every
    /// later walk re-seats) it: the Accordion is a movable value, so no address taken in `init` would stay
    /// valid. A header's key or verb is a no-op until then (every layout, render and semantic walk precedes one).
    _accordion: ?*Accordion = null,
    /// Index of this section within the Accordion (set by Accordion.init).
    _index: u8 = 0,
};

pub const Accordion = struct {
    control: Control,
    sections: []Section, // caller-owned slice
    single_expand: bool = false,
    /// Cached children list: header controls + expanded content controls, rebuilt in childrenFn.
    _children_buf: [MAX_SECTIONS * 2]*Control = undefined,
    _children_len: usize = 0,
    /// The header row height measure resolved (`nativeControlH`); arrange stacks sections with it, so the
    /// arranged header is the measured one in every projection.
    _header_h: u16 = 1,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite cell control, no native mapping
        .owner_draw = true,
    };

    /// vtable for each section header sub-control (registered at init).
    const header_vtable = Control.VTable{
        .measure = headerMeasureFn,
        .arrange = headerArrangeFn,
        .render = headerRenderFn,
        .children = headerChildrenFn,
        .paint = headerPaintFn,
    };

    /// Public toggle action for section headers: lets an agent expand/collapse a section by verb.
    const section_actions = [_]core.Action{.{ .verb = .toggle, .handler = sectionToggleHandler }};

    /// `sections` must outlive the Accordion (caller-owned, e.g. `var secs: [N]Section = ...`). More than
    /// `MAX_SECTIONS` sections is `error.TooManySections` (the children buffer is that size).
    pub fn init(sections: []Section, single_expand: bool) error{TooManySections}!Accordion {
        if (sections.len > MAX_SECTIONS) return error.TooManySections;
        const acc: Accordion = .{
            .control = .{ .vtable = &vtable, .role = .group },
            .sections = sections,
            .single_expand = single_expand,
        };
        for (sections, 0..) |*sec, i| {
            sec._index = @intCast(i);
            sec.header_ctrl = .{
                .vtable = &header_vtable,
                // role = .region: each section is a collapsible region; name = section title so the
                // semantic projection identifies it ("region \"Alpha\" *checked" when expanded).
                .role = .region,
                .name = sec.title,
                .actions = &section_actions,
                .on_keystroke = headerOnKeystroke,
            };
        }
        return acc;
    }

    /// Toggle section at `index`. If `single_expand`, collapses all others first.
    pub fn toggle(self: *Accordion, index: usize) void {
        if (index >= self.sections.len) return;
        const sec = &self.sections[index];
        const next = !sec.expanded;
        if (self.single_expand and next) {
            for (self.sections) |*s| s.expanded = false;
        }
        sec.expanded = next;
        self.control.invalidate(.measure);
    }

    // ── Accordion-level vtable ────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Accordion = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        // Native: each header row needs room for the bevel frame + padding. Cell: line_height (1).
        // avail.h > 0 is guaranteed by the guard above; pass 1 as the sentinel non-zero avail_h.
        const header_h = ctx.nativeControlH(1);
        self._header_h = header_h;
        // arrow glyph + space: measure through ctx so pixel projections scale correctly.
        // Use "> " (ascii7 form) — it's always 2 columns in cell, but ctx.textWidth scales to pixels.
        const arrow_w: u16 = ctx.textWidth("> ");
        var total_h: u16 = 0;
        var max_w: u16 = 0;
        for (self.sections) |*sec| {
            if (total_h +| header_h > avail.h) break;
            total_h +|= header_h;
            const hdr_w: u16 = arrow_w +| ctx.textWidth(sec.title);
            max_w = @max(max_w, hdr_w);
            if (sec.expanded) {
                const rem: u16 = if (avail.h > total_h) avail.h - total_h else 0;
                if (rem > 0) {
                    const cd = sec.content.measure(.{ .w = avail.w, .h = rem }, ctx);
                    total_h +|= cd.h;
                    max_w = @max(max_w, cd.w);
                }
            }
        }
        return .{ .w = @min(max_w, avail.w), .h = @min(total_h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Accordion = @fieldParentPtr("control", c);
        const header_h = self._header_h;
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.sections) |*sec| {
            if (y >= bottom) break;
            const row_h: u16 = @min(header_h, bottom -| y);
            sec.header_ctrl.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = row_h });
            y +|= row_h;
            if (sec.expanded and y < bottom) {
                const rem: u16 = bottom - y;
                sec.content.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = rem });
                y +|= sec.content.desired.h;
                if (y > bottom) y = bottom;
            }
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Accordion = @fieldParentPtr("control", c);
        for (self.sections) |*sec| {
            sec.header_ctrl.render(s);
            if (sec.expanded) {
                const hdr = sec.header_ctrl.rect;
                const content_y = hdr.y +| hdr.h;
                if (content_y < c.rect.y +| c.rect.h) {
                    sec.content.render(s);
                }
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Accordion = @fieldParentPtr("control", c);
        const self_mut: *Accordion = @constCast(self);
        var n: usize = 0;
        for (self.sections) |*sec| {
            // Re-seat the back-pointer at the Accordion's CURRENT address on every walk: `init` returns
            // by value, so the `&acc` it stored points into its own dead frame the moment the value lands
            // in its real home (01M28T85G BUG 6 audit — the ContextMenu/TreeItem class). Every layout,
            // render and semantic walk passes through here before a header can take a key or a verb.
            sec._accordion = self_mut;
            self_mut._children_buf[n] = &sec.header_ctrl;
            n += 1;
            if (sec.expanded) {
                self_mut._children_buf[n] = sec.content;
                n += 1;
            }
        }
        self_mut._children_len = n;
        return self_mut._children_buf[0..n];
    }

    /// Pixel-paint vtable body (Projection 2) — the Accordion's OWN chrome: a thin ETCHED frame around each
    /// EXPANDED section's body region (the engraved content-pane look). The section HEADER strips paint
    /// themselves (their own vtable `paint`); the content children paint themselves (the pixel dispatcher
    /// descends into both). No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Accordion = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        if (!self.control.paintEngages(theme)) return;
        _ = rect; // the frames are placed from each section's arranged header/content rects

        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        const bottom = c.rect.y +| c.rect.h;
        for (self.sections) |*sec| {
            if (!sec.expanded) continue;
            const hdr = sec.header_ctrl.rect;
            const body_y = hdr.y +| hdr.h;
            if (body_y >= bottom) continue;
            const body_h = sec.content.rect.h;
            if (body_h == 0) continue;
            const frame = PixelRect{ .x = c.rect.x, .y = body_y, .w = c.rect.w, .h = @min(body_h, bottom -| body_y) };
            if (frame.w == 0 or frame.h == 0) continue;
            painter.etchedFrame(frame, lit_c, dark_c);
        }
    }

    // ── Section header sub-control vtable ─────────────────────────────────────────────────────────

    fn headerMeasureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const sec = sectionFromHeader(c);
        // Sync sem_state so the semantic projection reflects expanded state.
        // NOTE: Accordion.measureFn doesn't call headerMeasureFn (it computes header sizes itself),
        // so this sync only fires when the caller measures header controls directly.
        @constCast(c).sem_state.checked = sec.expanded;
        // arrow glyph + space: measure through ctx so pixel projections scale correctly.
        const arrow_w: u16 = ctx.textWidth("> ");
        const w: u16 = @min(arrow_w +| ctx.textWidth(sec.title), avail.w);
        // Native: add bevel + control_pad so the header's bevel frame has room. Cell: line_height.
        return .{ .w = w, .h = ctx.nativeControlH(avail.h) };
    }

    fn headerArrangeFn(c: *Control, final: Rect) void {
        _ = final;
        // Sync sem_state.checked = expanded at arrange time. Accordion.arrangeFn calls
        // `sec.header_ctrl.arrange(...)` for each section, so this fires every layout pass.
        const sec = sectionFromHeader(c);
        c.sem_state.checked = sec.expanded;
    }

    fn headerRenderFn(c: *const Control, s: *Surface) void {
        const sec = sectionFromHeaderConst(c);
        // Sync sem_state.checked = expanded so projection stays current even without a measure pass.
        @constCast(c).sem_state.checked = sec.expanded;
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const base: Color = s.theme.color(.fg);
        const col: Color = if (c.focused and s.host_focused) s.theme.color(.accent) else base;
        const tier = glyphs.current();
        const arrow: []const u8 = switch (tier) {
            .ascii7 => if (sec.expanded) "v" else ">",
            .cp437, .unicode => if (sec.expanded)
                "\xe2\x96\xbe" // U+25BE ▾
            else
                "\xe2\x96\xb8", // U+25B8 ▸
        };
        var x = render.drawText(s, r.x, r.y, end, arrow, col);
        x = render.drawText(s, x, r.y, end, " ", col);
        _ = render.drawText(s, x, r.y, end, sec.title, col);
    }

    fn headerChildrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// Pixel-paint vtable body for a section HEADER sub-control (Projection 2) — a RAISED strip carrying a
    /// +/- expand marker (composed from `fillRect` bars: a horizontal bar always, plus a vertical bar when
    /// collapsed → "+"; just the horizontal → "-") and the section title inked fg (accent when focused).
    /// Engages on the owning Accordion's `native_paint` + a pixel theme. No-op fallback when not engaged.
    fn headerPaintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const sec = sectionFromHeaderConst(c);
        const painter = PixelPainter.from(painter_opaque);
        // Gate on the pixel theme alone: the pixel dispatcher only reaches a header's `paint` when the
        // Accordion opted into native rendering, and a cell-only theme (`pixel == null`) must no-op (the
        // self-red-team crash case). We do NOT deref the section's `_accordion` back-pointer here — that
        // pointer can dangle when an Accordion is constructed by value (it is null until a `children()` walk seats it).
        const m = if (theme.pixel) |px| px else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // Raised header strip.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        painter.bevelFrame(r, lit_c, dark_c, m.bevel_width);

        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);

        // The +/- marker box at the left (a "+" when collapsed, "-" when expanded).
        const mk: u32 = @min(lh, r.h -| 2);
        const mk_x = r.x +| pad;
        const mk_y = r.y +| r.h / 2 -| mk / 2;
        const marker_rgba = painter.resolveColor(theme.color(.fg), false);
        const bar: u32 = @max(mk / 4, 1);
        // horizontal bar (present for both + and -)
        painter.fillRect(.{ .x = mk_x, .y = mk_y +| mk / 2 -| bar / 2, .w = mk, .h = bar }, marker_rgba);
        if (!c.sem_state.checked) {
            // vertical bar → "+" (collapsed)
            painter.fillRect(.{ .x = mk_x +| mk / 2 -| bar / 2, .y = mk_y, .w = bar, .h = mk }, marker_rgba);
        }

        // Title text, inked fg (accent when focused), to the right of the marker.
        const col: Color = if (c.focused and painter.ps.host_focused) theme.color(.accent) else theme.color(.fg);
        const col_rgba = painter.resolveColor(col, false);
        painter.drawText(mk_x +| mk +| @as(u32, m.control_pad), r.y +| pad, sec.title, col_rgba, bg_rgba);
    }

    /// Enter or Space.
    fn isActivate(ks: Keystroke) bool {
        return switch (ks) {
            .text => |cp| cp == ' ',
            .chord => |ch| ch.key == .enter,
        };
    }

    fn headerOnKeystroke(c: *Control, ks: Keystroke) bool {
        if (isActivate(ks)) {
            const sec = sectionFromHeader(c);
            const acc = sec._accordion orelse return false; // not walked yet: no owner to toggle
            acc.toggle(sec._index);
            return true;
        }
        return false;
    }

    fn sectionFromHeader(c: *Control) *Section {
        return @fieldParentPtr("header_ctrl", c);
    }
    fn sectionFromHeaderConst(c: *const Control) *const Section {
        return @fieldParentPtr("header_ctrl", c);
    }

    fn sectionToggleHandler(c: *Control, _: ?*anyopaque) void {
        const sec = sectionFromHeader(c);
        if (sec._accordion) |acc| acc.toggle(sec._index); // unwalked: nothing to toggle
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

test "Accordion: initial state — all collapsed, children returns only header controls" {
    var c1 = TextBlock.init("content A");
    var c2 = TextBlock.init("content B");
    var secs = [_]Section{
        .{ .title = "Alpha", .content = &c1.control },
        .{ .title = "Beta", .content = &c2.control },
    };
    var acc = try Accordion.init(&secs, false);
    const ch = acc.control.vtable.children(&acc.control);
    try testing.expectEqual(@as(usize, 2), ch.len);
    try testing.expect(!secs[0].expanded);
    try testing.expect(!secs[1].expanded);
}

test "Accordion: toggle expands a section, children includes its content" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
    };
    var acc = try Accordion.init(&secs, false);
    acc.toggle(0);
    try testing.expect(secs[0].expanded);
    const ch = acc.control.vtable.children(&acc.control);
    try testing.expectEqual(@as(usize, 2), ch.len);
    try testing.expectEqual(&c1.control, ch[1]);
}

test "Accordion: single_expand — toggling one collapses others" {
    var c1 = TextBlock.init("A");
    var c2 = TextBlock.init("B");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
        .{ .title = "S2", .content = &c2.control },
    };
    var acc = try Accordion.init(&secs, true);
    acc.toggle(0);
    try testing.expect(secs[0].expanded);
    acc.toggle(1);
    try testing.expect(!secs[0].expanded);
    try testing.expect(secs[1].expanded);
}

test "Accordion: independent expand — both sections can be open simultaneously" {
    var c1 = TextBlock.init("A");
    var c2 = TextBlock.init("B");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
        .{ .title = "S2", .content = &c2.control },
    };
    var acc = try Accordion.init(&secs, false);
    acc.toggle(0);
    acc.toggle(1);
    try testing.expect(secs[0].expanded);
    try testing.expect(secs[1].expanded);
    const ch = acc.control.vtable.children(&acc.control);
    try testing.expectEqual(@as(usize, 4), ch.len);
}

test "Accordion: Enter/Space on a header toggles its section" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
    };
    var acc = try Accordion.init(&secs, false);
    _ = acc.control.vtable.children(&acc.control); // the walk seats the headers' back-pointer
    try testing.expect(!secs[0].expanded);
    try testing.expect(secs[0].header_ctrl.keystroke(Keystroke.key(.enter)));
    try testing.expect(secs[0].expanded);
    try testing.expect(secs[0].header_ctrl.keystroke(Keystroke.char(' ')));
    try testing.expect(!secs[0].expanded);
    try testing.expect(!secs[0].header_ctrl.keystroke(Keystroke.char('x')));
}

fn buildAccordionInADeadFrame(secs: []Section) error{TooManySections}!Accordion {
    return Accordion.init(secs, false);
}

test "Accordion: a by-value init()'d accordion MOVED to its final home is the one a header key invalidates" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try buildAccordionInADeadFrame(&secs);
    // Any walk re-seats the back-pointer at `acc`'s real address (it pointed into init's dead frame).
    _ = acc.control.measure(.{ .w = 20, .h = 4 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 4 });
    try testing.expectEqual(&acc, secs[0]._accordion);
    acc.control.needs_measure = false;
    try testing.expect(secs[0].header_ctrl.keystroke(Keystroke.key(.enter)));
    try testing.expect(secs[0].expanded);
    try testing.expect(acc.control.needs_measure); // THIS accordion relayouts, not a dead copy of it
}

test "Accordion: measure collapses to header-only height when all collapsed" {
    var c1 = TextBlock.init("content");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
        .{ .title = "S2", .content = &c1.control },
    };
    var acc = try Accordion.init(&secs, false);
    const d = acc.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "Accordion: measure grows by content height when a section is expanded" {
    var c1 = TextBlock.init("content");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
    };
    var acc = try Accordion.init(&secs, false);
    acc.toggle(0);
    const d = acc.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.h); // 1 header + 1 content (TextBlock h=1)
}

test "Accordion: header renders arrow + title in ascii7 mode" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var c1 = TextBlock.init("body");
    var secs = [_]Section{
        .{ .title = "Hi", .content = &c1.control },
    };
    var acc = try Accordion.init(&secs, false);
    _ = acc.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    acc.control.render(&s);
    try testing.expectEqualStrings(">", s.at(0, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph());
    try testing.expectEqualStrings("H", s.at(2, 0).glyph());
    try testing.expectEqualStrings("i", s.at(3, 0).glyph());
}

test "Accordion: role = .group, widget = null" {
    var c1 = TextBlock.init("x");
    var secs = [_]Section{.{ .title = "T", .content = &c1.control }};
    const acc = try Accordion.init(&secs, false);
    try testing.expectEqual(core.Role.group, acc.control.role);
    try testing.expect(acc.control.vtable.widget == null);
}

test "Accordion: section header semantic face — role=region, name=title, toggle action" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "Alpha", .content = &c1.control }};
    const acc = try Accordion.init(&secs, false);
    _ = acc; // init wires the section's header_ctrl fields; accessed via secs[0]
    const hdr = &secs[0].header_ctrl;
    try testing.expectEqual(core.Role.region, hdr.role);
    try testing.expectEqualStrings("Alpha", hdr.name);
    try testing.expectEqual(@as(usize, 1), hdr.actions.len);
    try testing.expectEqual(core.Verb.toggle, hdr.actions[0].verb);
}

test "Accordion: header sem_state.checked = expanded (synced at arrange)" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    // Before toggle: collapsed → checked = false after arrange
    _ = acc.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 10 });
    try testing.expect(!secs[0].header_ctrl.sem_state.checked);
    // Toggle: expanded → checked = true after arrange
    acc.toggle(0);
    _ = acc.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 10 });
    try testing.expect(secs[0].header_ctrl.sem_state.checked);
}

test "Accordion: sectionToggleHandler expands section via invokeAction" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    _ = acc.control.vtable.children(&acc.control); // the walk seats the headers' back-pointer
    try testing.expect(!secs[0].expanded);
    // invoke the toggle action on the header
    const hdr = &secs[0].header_ctrl;
    hdr.actions[0].handler.?(hdr, null);
    try testing.expect(secs[0].expanded);
    hdr.actions[0].handler.?(hdr, null); // toggle back
    try testing.expect(!secs[0].expanded);
}

// ── native pixel paint — raised header strips + etched body frames (rendering Projection 2) ─────────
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

test "Accordion native paint: a header strip draws a raised bevel + the title (the defining feature)" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "Alpha", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    acc.control.native_paint = true;
    const hdr = &secs[0].header_ctrl;
    hdr.rect = .{ .x = 0, .y = 0, .w = 160, .h = 20 };
    var ps = try PixelSurface.init(testing.allocator, 160, 20);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 20 });
    hdr.paint(&painter, hdr.rect, &native_test_theme);
    // Raised bevel: lit top/left, shadow bottom/right.
    const lit = rgbaOf(.cyan, false); // bevel_light
    try testing.expectEqual(lit, ps.get(0, 0)); // lit top-left
    try testing.expectEqual(pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct), ps.get(159, 19)); // shadow bottom-right (calculated)
    // The title inks fg (green) somewhere in the strip.
    const fg = rgbaOf(.green, false);
    var found = false;
    var y: u32 = 0;
    while (y < 20 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 160) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "Accordion native paint: an expanded section gets an etched body frame (the defining feature)" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    acc.control.native_paint = true;
    acc.toggle(0); // expand
    _ = acc.control.measure(.{ .w = 160, .h = 80 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 160, .h = 80 });
    // Give the content a real pixel height so the body frame is non-empty.
    secs[0].content.rect = .{ .x = 0, .y = 1, .w = 160, .h = 40 };
    acc.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 80 };
    secs[0].header_ctrl.rect = .{ .x = 0, .y = 0, .w = 160, .h = 20 };
    var ps = try PixelSurface.init(testing.allocator, 160, 80);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 80 });
    acc.control.paint(&painter, acc.control.rect, &native_test_theme);
    // The etched body frame sits below the header (y >= 20): outer line dark (calculated shadow) top/left.
    const lit = rgbaOf(.cyan, false); // bevel_light
    try testing.expectEqual(pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct), ps.get(0, 20)); // etched outer top-left wall = calculated shadow
}

test "Accordion native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    acc.control.native_paint = true;
    acc.toggle(0);
    acc.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 80 };
    secs[0].header_ctrl.rect = .{ .x = 0, .y = 0, .w = 160, .h = 20 };
    secs[0].content.rect = .{ .x = 0, .y = 20, .w = 160, .h = 40 };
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
    try testing.expect(!acc.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 160, 80);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 80 });
    acc.control.paint(&painter, acc.control.rect, &cell_only); // must not crash
    secs[0].header_ctrl.paint(&painter, secs[0].header_ctrl.rect, &cell_only); // header too
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Accordion native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "Hi", .content = &c1.control }}; // native_paint = false (default)
    var acc = try Accordion.init(&secs, false);
    _ = acc.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    acc.control.render(&s);
    try testing.expectEqualStrings(">", s.at(0, 0).glyph()); // collapsed arrow unchanged
    try testing.expectEqualStrings("H", s.at(2, 0).glyph()); // title unchanged
}

test "Accordion: measureFn arrow_w uses ctx.textWidth (revert-proof: scaled ctx gives different width)" {
    var c1 = TextBlock.init("x");
    var secs = [_]Section{.{ .title = "AB", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    // cell ctx: "> " = 2, "AB" = 2 → total = 4
    const d_cell = acc.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 4), d_cell.w);
    // A scaled ctx where textWidth returns 3× column count proves the constant is not hardcoded:
    const scaled_tw = struct {
        fn f(_: ?*const anyopaque, str: []const u8) u16 {
            return core.layout.cell.textWidth(str) * 3;
        }
    }.f;
    const scaled_ctx = core.LayoutContext{ .textWidthFn = scaled_tw, .line_height = 3 };
    const d_scaled = acc.control.measure(.{ .w = 120, .h = 30 }, scaled_ctx);
    // "> " = 6 (scaled), "AB" = 6 (scaled) → header 12. Raw constant 2+2=4 would give 4+6=10, not 12.
    try testing.expectEqual(@as(u16, 12), d_scaled.w);
}

test "Accordion: wires on_keystroke; Enter and Space activate, other keys do not" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    _ = acc.control.vtable.children(&acc.control); // the walk seats the headers' back-pointer
    const h = &secs[0].header_ctrl;
    try testing.expect(h.on_keystroke != null);
    try testing.expect(h.keystroke(Keystroke.key(.enter)));
    try testing.expect(secs[0].expanded);
    try testing.expect(h.keystroke(Keystroke.char(' ')));
    try testing.expect(!secs[0].expanded);
    try testing.expect(h.keystroke(Keystroke.with(.enter, .{ .alt = true })));
    try testing.expect(secs[0].expanded);
    try testing.expect(!h.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expect(!h.keystroke(Keystroke.char(0xF003)));
    try testing.expect(!h.keystroke(Keystroke.key(.arrow_down)));
    try testing.expect(secs[0].expanded);
}

test "Accordion native: the content starts one measured header below, and the header is nativeControlH (01M970B8H)" {
    var c1 = TextBlock.init("content");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
        .{ .title = "S2", .content = &c1.control },
    };
    var acc = try Accordion.init(&secs, false);
    acc.toggle(0);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = acc.control.measure(.{ .w = 200, .h = 200 }, ctx);
    acc.control.arrange(.{ .x = 0, .y = 10, .w = d.w, .h = d.h });
    const hdr = ctx.nativeControlH(200);
    try testing.expectEqual(hdr, secs[0].header_ctrl.rect.h);
    try testing.expectEqual(@as(u16, 10) + hdr, c1.control.rect.y);
    try testing.expectEqual(@as(u16, 10) + hdr + c1.control.desired.h, secs[1].header_ctrl.rect.y);
    try testing.expect(hdr > 1);
}

test "Accordion: a header key or verb before any children() walk does nothing instead of chasing a dead pointer (01M970B92)" {
    var c1 = TextBlock.init("body");
    var secs = [_]Section{.{ .title = "S1", .content = &c1.control }};
    var acc = try Accordion.init(&secs, false);
    try testing.expect(secs[0]._accordion == null);
    try testing.expect(!secs[0].header_ctrl.keystroke(Keystroke.key(.enter))); // not consumed: no owner yet
    secs[0].header_ctrl.actions[0].handler.?(&secs[0].header_ctrl, null);
    try testing.expect(!secs[0].expanded);
    _ = acc.control.vtable.children(&acc.control);
    try testing.expectEqual(&acc, secs[0]._accordion.?);
    try testing.expect(secs[0].header_ctrl.keystroke(Keystroke.key(.enter)));
    try testing.expect(secs[0].expanded);
}

test "Accordion: more than MAX_SECTIONS sections is error.TooManySections, not an out-of-bounds children buffer (01M970B92)" {
    var c1 = TextBlock.init("body");
    var secs: [MAX_SECTIONS + 1]Section = undefined;
    for (&secs) |*sec| sec.* = .{ .title = "S", .content = &c1.control };
    try testing.expectError(error.TooManySections, Accordion.init(&secs, false));
    var acc = try Accordion.init(secs[0..MAX_SECTIONS], false); // exactly the cap is fine, expanded and all
    for (acc.sections) |*sec| sec.expanded = true;
    try testing.expectEqual(@as(usize, MAX_SECTIONS * 2), acc.control.vtable.children(&acc.control).len);
}
