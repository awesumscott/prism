//! `Accordion` — a vertical stack of titled expandable sections (like a stack of `Expander` controls).
//! Each section has a title + a single content child. Two modes:
//!   - `single_expand = false` (default): sections expand/collapse independently.
//!   - `single_expand = true`: opening one section collapses all others (radio-expand).
//! Semantically a `.group` (the accordion is a grouping region); each section header is focusable.
//! Up to `MAX_SECTIONS` sections (comptime constant — no allocator needed).
//!
//! **Keys** (when a section header is focused): Enter/Space toggle that section.
//! **Layout**: stacks sections vertically; each header row is 1 cell tall; content rows below.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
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
    /// Back-pointer to the owning Accordion (set by Accordion.init).
    _accordion: *Accordion = undefined,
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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — composite cell control, no native mapping
    };

    /// vtable for each section header sub-control (registered at init).
    const header_vtable = Control.VTable{
        .measure = headerMeasureFn,
        .arrange = headerArrangeFn,
        .render = headerRenderFn,
        .children = headerChildrenFn,
    };

    /// `sections` must outlive the Accordion (caller-owned, e.g. `var secs: [N]Section = ...`).
    pub fn init(sections: []Section, single_expand: bool) Accordion {
        var acc: Accordion = .{
            .control = .{ .vtable = &vtable, .role = .group },
            .sections = sections,
            .single_expand = single_expand,
        };
        for (sections, 0..) |*sec, i| {
            sec._accordion = &acc;
            sec._index = @intCast(i);
            sec.header_ctrl = .{
                .vtable = &header_vtable,
                .role = .group,
                .on_key = headerOnKey,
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
        const header_h = ctx.line_height;
        const arrow_w: u16 = 2; // arrow glyph + space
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
        const header_h: u16 = 1;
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

    // ── Section header sub-control vtable ─────────────────────────────────────────────────────────

    fn headerMeasureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const sec = sectionFromHeader(c);
        const arrow_w: u16 = 2;
        const w: u16 = @min(arrow_w +| ctx.textWidth(sec.title), avail.w);
        return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn headerArrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn headerRenderFn(c: *const Control, s: *Surface) void {
        const sec = sectionFromHeaderConst(c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;
        const base: Color = s.theme.color(.fg);
        const col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;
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

    fn headerOnKey(c: *Control, key: u21) bool {
        if (key == '\r' or key == '\n' or key == ' ') {
            const sec = sectionFromHeader(c);
            sec._accordion.toggle(sec._index);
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
    var acc = Accordion.init(&secs, false);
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
    var acc = Accordion.init(&secs, false);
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
    var acc = Accordion.init(&secs, true);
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
    var acc = Accordion.init(&secs, false);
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
    var acc = Accordion.init(&secs, false);
    _ = &acc; // acc is only accessed through secs[0].header_ctrl._accordion (set by init)
    try testing.expect(!secs[0].expanded);
    try testing.expect(secs[0].header_ctrl.on_key.?(&secs[0].header_ctrl, '\r'));
    try testing.expect(secs[0].expanded);
    try testing.expect(secs[0].header_ctrl.on_key.?(&secs[0].header_ctrl, ' '));
    try testing.expect(!secs[0].expanded);
    try testing.expect(!secs[0].header_ctrl.on_key.?(&secs[0].header_ctrl, 'x'));
}

test "Accordion: measure collapses to header-only height when all collapsed" {
    var c1 = TextBlock.init("content");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
        .{ .title = "S2", .content = &c1.control },
    };
    var acc = Accordion.init(&secs, false);
    const d = acc.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "Accordion: measure grows by content height when a section is expanded" {
    var c1 = TextBlock.init("content");
    var secs = [_]Section{
        .{ .title = "S1", .content = &c1.control },
    };
    var acc = Accordion.init(&secs, false);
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
    var acc = Accordion.init(&secs, false);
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
    const acc = Accordion.init(&secs, false);
    try testing.expectEqual(core.Role.group, acc.control.role);
    try testing.expect(acc.control.vtable.widget == null);
}
