//! `TabControl` — N titled pages, one selected; renders a tab strip (the titles, the selected one
//! highlighted via the theme accent) above the selected page's content (WPF TabControl /
//! SysTabControl32 / GtkNotebook / NSTabView). Left/Right switch the selected tab.
//!
//! DECISION — only the selected page is live. The selected page is the only one measured, arranged,
//! rendered, AND the only one returned by `children()`. So the semantic projection + focus ring see
//! exactly the visible page (no off-screen controls to tab into, no hidden actions an agent could
//! invoke "through" an unselected tab). This mirrors how a real notebook works: the inactive pages are
//! not in the visual or interactive tree. The trade-off — an agent can't observe an unselected page's
//! subtree without first selecting the tab — is the correct default for a tabbed container (selection is
//! itself the act of bringing a page into view); switching tabs is a first-class action (`scroll` verb /
//! Left-Right), so the unselected pages remain *reachable*, just not *present*. (A future variant could
//! expose the tab strip's page titles as tombstoned siblings if an AT needs the full page list without
//! switching — noted, not built.)

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

pub const Page = struct { title: []const u8, content: *Control };

pub const TabControl = struct {
    control: Control,
    pages: []const Page,
    /// Internal selected index (the source of truth). Clamped to `pages.len - 1`. A caller may instead
    /// bind a `*Signal(usize)` via `bindSelected` for the reactive path; when bound, the signal is the
    /// truth and `selected` mirrors it.
    selected: usize = 0,
    selected_sig: ?*Signal(usize) = null,
    /// Height of the tab strip in lines (cell ⇒ 1). Resolved in measure from the layout context.
    strip_h: u16 = 1,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn };

    pub fn init(pages: []const Page) TabControl {
        return .{
            .control = .{ .vtable = &vtable, .role = .group, .on_key = onKey },
            .pages = pages,
        };
    }

    /// Bind a `Signal(usize)` as the selected-index source. The signal drives the selection; switching
    /// tabs writes it (so a bound view re-renders reactively). Subscribe the control to it at `.measure`
    /// (a tab change re-lays-out the page).
    pub fn bindSelected(self: *TabControl, sig: *Signal(usize)) void {
        self.selected_sig = sig;
        sig.subscribe(&self.control, .measure);
        self.selected = self.clampIndex(sig.get());
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        _ = c;
        return .{ .kind = .tab };
    }

    fn clampIndex(self: *const TabControl, i: usize) usize {
        if (self.pages.len == 0) return 0;
        return @min(i, self.pages.len - 1);
    }

    fn selectedIndex(self: *const TabControl) usize {
        const raw = if (self.selected_sig) |s| s.get() else self.selected;
        return self.clampIndex(raw);
    }

    fn selectedPage(self: *const TabControl) ?*Control {
        if (self.pages.len == 0) return null;
        return self.pages[self.selectedIndex()].content;
    }

    fn setSelected(self: *TabControl, i: usize) void {
        const clamped = self.clampIndex(i);
        self.selected = clamped;
        if (self.selected_sig) |s| {
            s.set(clamped); // reactive: writing the signal invalidates the bound subscribers
        } else {
            self.control.invalidate(.measure); // a tab change re-lays-out the new page
        }
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *TabControl = @fieldParentPtr("control", c);
        if (self.pages.len <= 1) return false;
        const cur = self.selectedIndex();
        switch (key) {
            // Arrow Left / 'h' (vi-style) — previous tab (clamped, no wrap)
            0x25, 'h' => {
                if (cur > 0) self.setSelected(cur - 1);
                return true;
            },
            // Arrow Right / 'l' — next tab (clamped, no wrap)
            0x27, 'l' => {
                if (cur + 1 < self.pages.len) self.setSelected(cur + 1);
                return true;
            },
            else => return false,
        }
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TabControl = @fieldParentPtr("control", c);
        self.strip_h = ctx.line_height;
        // Tab strip width = sum of "[ title ]"-style cells across all titles (so a native strip /
        // the cell strip both fit); the page area gets the avail minus the strip height.
        var strip_w: u16 = 0;
        for (self.pages) |p| {
            strip_w +|= tabCellWidth(ctx, p.title);
        }
        const page_avail = Size{
            .w = avail.w,
            .h = if (avail.h > self.strip_h) avail.h - self.strip_h else 0,
        };
        var page_w: u16 = 0;
        var page_h: u16 = 0;
        if (self.selectedPage()) |pg| {
            const d = pg.measure(page_avail, ctx);
            page_w = d.w;
            page_h = d.h;
        }
        return .{ .w = @max(strip_w, page_w), .h = self.strip_h +| page_h };
    }

    /// Width one tab occupies in the strip: " title " (a space pad on each side), in the ctx unit.
    fn tabCellWidth(ctx: core.LayoutContext, title: []const u8) u16 {
        return ctx.textWidth(" ") +| ctx.textWidth(title) +| ctx.textWidth(" ");
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *TabControl = @fieldParentPtr("control", c);
        // The page occupies everything below the strip; only the selected page is arranged.
        if (self.selectedPage()) |pg| {
            const page_rect = Rect{
                .x = final.x,
                .y = final.y +| self.strip_h,
                .w = final.w,
                .h = if (final.h > self.strip_h) final.h - self.strip_h else 0,
            };
            pg.arrange(page_rect);
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TabControl = @fieldParentPtr("control", c);
        const r = c.rect;
        const sel = self.selectedIndex();
        const accent = s.theme.color(.accent);
        const fg = s.theme.color(.fg);
        const strip_end = r.x +| r.w;
        var x = r.x;
        for (self.pages, 0..) |p, i| {
            if (x >= strip_end) break;
            const col: Color = if (i == sel) accent else fg; // selected tab highlighted via accent
            x = render.drawText(s, x, r.y, strip_end, " ", col);
            x = render.drawText(s, x, r.y, strip_end, p.title, col);
            x = render.drawText(s, x, r.y, strip_end, " ", col);
        }
        // Only the selected page paints (it was the only one arranged).
        if (self.selectedPage()) |pg| pg.render(s);
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const TabControl = @fieldParentPtr("control", c);
        // Only the selected page is in the tree — focus + semantic projection follow the visible tab.
        if (self.pages.len == 0) return &.{};
        return (&self.pages[self.selectedIndex()].content)[0..1];
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

fn layoutAndRender(tc: *TabControl, alloc: std.mem.Allocator, w: u16, h: u16) !Surface {
    _ = tc.control.measure(.{ .w = w, .h = h }, core.layout.cell);
    tc.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var s = try Surface.init(alloc, w, h);
    tc.control.render(&s);
    return s;
}

test "TabControl: maps to a native tab widget" {
    var a = TextBlock.init("AAA");
    var tc = TabControl.init(&.{.{ .title = "One", .content = &a.control }});
    const wgt = tc.control.vtable.widget.?(&tc.control);
    try testing.expectEqual(core.WidgetKind.tab, wgt.kind);
}

test "TabControl: only the selected page is arranged + rendered; others are not" {
    var a = TextBlock.init("PAGE-A");
    var b = TextBlock.init("PAGE-B");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var s = try layoutAndRender(&tc, testing.allocator, 30, 5);
    defer s.deinit(testing.allocator);
    // selected page (A) content was arranged into the page area (y >= strip_h = 1) and rendered…
    try testing.expectEqual(@as(u16, 1), a.control.rect.y);
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "P")); // "PAGE-A" on the page row
    // …page B was never arranged (its rect stays at the default origin/zero) nor rendered
    try testing.expectEqual(@as(u16, 0), b.control.rect.h);
}

test "TabControl: only the selected page appears in children()" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    const kids0 = tc.control.vtable.children(&tc.control);
    try testing.expectEqual(@as(usize, 1), kids0.len);
    try testing.expectEqual(&a.control, kids0[0]); // tab 0 selected ⇒ page A is the only child
    tc.setSelected(1);
    const kids1 = tc.control.vtable.children(&tc.control);
    try testing.expectEqual(@as(usize, 1), kids1.len);
    try testing.expectEqual(&b.control, kids1[0]); // now page B
}

test "TabControl: Left/Right switch the selected tab (clamped, no wrap)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
        .{ .title = "C", .content = &c.control },
    });
    try testing.expectEqual(@as(usize, 0), tc.selectedIndex());
    // Left at the first tab is consumed (a tabbed container owns the arrow) but clamps — no movement.
    try testing.expect(tc.control.on_key.?(&tc.control, 0x25));
    try testing.expectEqual(@as(usize, 0), tc.selectedIndex());
    try testing.expect(tc.control.on_key.?(&tc.control, 0x27)); // Right → tab 1
    try testing.expectEqual(@as(usize, 1), tc.selectedIndex());
    try testing.expect(tc.control.on_key.?(&tc.control, 0x27)); // Right → tab 2
    try testing.expectEqual(@as(usize, 2), tc.selectedIndex());
    try testing.expect(tc.control.on_key.?(&tc.control, 0x27)); // Right at the last tab: clamped
    try testing.expectEqual(@as(usize, 2), tc.selectedIndex());
    try testing.expect(tc.control.on_key.?(&tc.control, 0x25)); // Left → tab 1
    try testing.expectEqual(@as(usize, 1), tc.selectedIndex());
}

test "TabControl: the selected tab title is highlighted via the theme accent" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var s = try layoutAndRender(&tc, testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    // strip is " A  B " — tab A at x=1, tab B at x=4. Default theme accent = yellow, fg = green.
    try testing.expectEqual(core.Color.yellow, s.at(1, 0).fg); // 'A' (selected) inks the accent
    try testing.expectEqual(core.Color.green, s.at(4, 0).fg); // 'B' (unselected) inks the fg
}

test "TabControl: a bound Signal drives the selection (reactive)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var sig = Signal(usize).init(0);
    tc.bindSelected(&sig);
    try testing.expectEqual(&a.control, tc.control.vtable.children(&tc.control)[0]);
    // switching via the key writes the signal…
    _ = tc.control.on_key.?(&tc.control, 0x27); // Right
    try testing.expectEqual(@as(usize, 1), sig.get());
    try testing.expectEqual(&b.control, tc.control.vtable.children(&tc.control)[0]);
    // …and writing the signal directly drives the selection too
    sig.set(0);
    try testing.expectEqual(&a.control, tc.control.vtable.children(&tc.control)[0]);
}
