//! `Pagination` — a horizontal page strip: `‹ 1 2 [3] 4 5 ›` (ascii7: `< 1 2 [3] 4 5 >`).
//!
//! **Value model**: holds a `current: usize` zero-based page index into `[0, page_count)`. Two reactivity
//! modes — either a bound `*Signal(usize)` (call `bindPage`) or direct `setPage`. Both paths clamp to
//! `[0, page_count - 1]` and invalidate visually. The selected page renders between `[` and `]` in the
//! theme accent; all others render in `fg`. With many pages the strip is windowed: `< 1 … 49 [50] 51 … 100 >`
//! (first, last, current and its neighbours; an ellipsis for a hidden run), so it stays short and the next arrow always draws. The prev (`‹`/`<`) and next (`›`/`>`) arrows sit at the far
//! left and right; they are dim when at the boundary.
//!
//! **Keys**: Left / Right move one page; digit keys `1`–`9` jump to that page number
//! (1-based, clamped). Tab/Escape NOT consumed.
//!
//! **Semantic face**: `role = .group`, focusable (on_keystroke set). No child Controls — the page buttons are
//! inline text only.
//!
//! **Widget**: `null` — cell-composite only, no native widget mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const bindOptional = @import("../reactivity/reactivity.zig").bindOptional;
const unbindOptional = @import("../reactivity/reactivity.zig").unbindOptional;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

pub const Pagination = struct {
    control: Control,
    /// Total number of pages, always >= 1. Read freely; written only by `init` and `setPageCount`, which
    /// keep `current` inside it.
    page_count: usize,
    /// Current page index (0-based, clamped to [0, page_count-1]).
    current: usize = 0,
    /// Optional bound signal. When set, `currentPage()` reads through it.
    page_sig: ?*Signal(usize) = null,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired when the page changes. Receives `(*Control, new_page, ctx)`.
    on_change: ?*const fn (*Control, page: usize, ctx: ?*anyopaque) void = null,

    /// Public `set_value` action: step forward one page (coarse verb — lets an agent drive navigation).
    const actions = [_]core.Action{.{ .verb = .set_value, .handler = nextPageHandler }};

    fn nextPageHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Pagination = @fieldParentPtr("control", c);
        const cur = self.currentPage();
        if (cur + 1 < self.page_count) self.setPage(cur + 1);
    }

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — cell-composite only
        .owner_draw = true,
    };

    /// Initialise with a total page count and starting page (0-based, clamped).
    pub fn init(page_count: usize, current: usize) Pagination {
        const n = if (page_count == 0) 1 else page_count;
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .actions = &actions,
                .on_keystroke = onKeystroke,
            },
            .page_count = n,
            .current = @min(current, n - 1),
        };
    }

    // ── prev/next glyph ─────────────────────────────────────────────────────────────────────────

    fn prevGlyph() []const u8 {
        return switch (glyphs.current()) {
            .ascii7, .cp437 => "<",
            .unicode => "\xe2\x80\xb9", // U+2039 ‹
        };
    }
    fn nextGlyph() []const u8 {
        return switch (glyphs.current()) {
            .ascii7, .cp437 => ">",
            .unicode => "\xe2\x80\xba", // U+203A ›
        };
    }

    // ── page-index logic ────────────────────────────────────────────────────────────────────────

    pub fn currentPage(self: *const Pagination) usize {
        const raw = if (self.page_sig) |s| s.get() else self.current;
        return @min(raw, self.page_count - 1);
    }

    pub fn setPage(self: *Pagination, p: usize) void {
        const clamped = @min(p, self.page_count - 1);
        const old = self.currentPage();
        self.current = clamped;
        if (self.page_sig) |s| s.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.measure); // the window moves with the page, so the strip's width does
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Change the number of pages (0 counts as 1), clamping the current page into the new range and
    /// invalidating the layout. A clamped current page fires `on_change` like any other page change.
    pub fn setPageCount(self: *Pagination, n: usize) void {
        const count = @max(n, 1);
        if (count == self.page_count) return;
        const old = self.currentPage();
        self.page_count = count;
        self.control.invalidate(.measure);
        const now = self.currentPage();
        if (now != old) {
            self.current = now;
            if (self.page_sig) |sg| sg.set(now);
            if (self.on_change) |h| h(&self.control, now, self.control.ctx);
        }
    }

    /// Bind to a `Signal(usize)`. Reads through the signal; `sig.set(p)` drives the pagination.
    pub fn bindPage(self: *Pagination, sig: *Signal(usize)) error{TooManySubscribers}!void {
        try bindOptional(usize, &self.page_sig, &self.control, sig, .measure); // the window moves with the page
        self.current = @min(sig.get(), self.page_count - 1);
    }

    /// Drop the signal binding.
    pub fn unbind(self: *Pagination) void {
        unbindOptional(usize, &self.page_sig, &self.current, &self.control);
    }

    // ── the strip: "< 1 … 49 [50] 51 … 100 >" ──────────────────────────────────────────────────
    // The strip shows the first and last page and the current page with one neighbour each side. A
    // run of hidden pages is an ellipsis, or the page itself when only one is hidden. The window is at
    // most `MAX_ITEMS` long however many pages there are, so measuring it is O(1).

    const Item = union(enum) { page: usize, gap };
    const MAX_ITEMS = 9; // 5 pages (first, cur-1, cur, cur+1, last) + 4 gaps

    fn window(cur: usize, n: usize, out: *[MAX_ITEMS]Item) []const Item {
        const cand = [_]usize{ 0, cur -| 1, cur, @min(cur +| 1, n - 1), n - 1 };
        var len: usize = 0;
        var prev: ?usize = null;
        for (cand) |p| {
            if (prev) |q| {
                if (p == q) continue;
                const hidden = p - q - 1;
                if (hidden == 1) {
                    out[len] = .{ .page = q + 1 };
                    len += 1;
                } else if (hidden > 1) {
                    out[len] = .gap;
                    len += 1;
                }
            }
            out[len] = .{ .page = p };
            len += 1;
            prev = p;
        }
        return out[0..len];
    }

    fn gapGlyph() []const u8 {
        return switch (glyphs.current()) {
            .ascii7, .cp437 => "..",
            .unicode => "\xe2\x80\xa6", // U+2026 …
        };
    }

    /// The text of `item` (a 1-based page number, or the ellipsis), in `buf`.
    fn itemText(item: Item, buf: *[24]u8) []const u8 {
        return switch (item) {
            .page => |p| std.mem.print(buf, "{d}", .{p + 1}) catch "?",
            .gap => gapGlyph(),
        };
    }

    /// Width of `item` as the cell strip draws it: its text, plus the brackets when it is the current page.
    fn itemWidth(item: Item, cur: usize, ctx: core.LayoutContext) u16 {
        var buf: [24]u8 = undefined;
        const w = ctx.textWidth(itemText(item, &buf));
        return switch (item) {
            .page => |p| if (p == cur) w +| ctx.textWidth("[") +| ctx.textWidth("]") else w,
            .gap => w,
        };
    }

    /// The whole strip's width: both arrows, the window's items and the spaces between them, and the
    /// field inset on each side in a pixel context.
    fn stripWidth(self: *const Pagination, ctx: core.LayoutContext) u16 {
        const cur = self.currentPage();
        var items: [MAX_ITEMS]Item = undefined;
        const win = window(cur, self.page_count, &items);
        const sp = ctx.textWidth(" ");
        var w: u16 = 2 *| ctx.fieldInset();
        w +|= ctx.textWidth(prevGlyph()) +| sp;
        for (win, 0..) |it, i| {
            w +|= itemWidth(it, cur, ctx);
            if (i + 1 < win.len) w +|= sp;
        }
        return w +| sp +| ctx.textWidth(nextGlyph());
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Pagination = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        const w = @min(self.stripWidth(ctx), avail.w);
        return .{ .w = w, .h = @min(ctx.nativeControlH(avail.h), avail.h) };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Pagination = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;

        const base_fg: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const accent = s.theme.color(.accent);
        const end = r.x +| r.w;
        const cur = self.currentPage();

        var x = r.x;
        // Prev arrow: dim if at first page
        const prev_col: Color = if (cur == 0) base_fg else accent;
        x = render.drawText(s, x, r.y, end, prevGlyph(), prev_col);
        x = render.drawText(s, x, r.y, end, " ", base_fg);

        // The window's items, each only if it still leaves room for " >": the next arrow always draws.
        var items: [MAX_ITEMS]Item = undefined;
        const win = window(cur, self.page_count, &items);
        const arrow_w = core.layout.cell.textWidth(" ") +| core.layout.cell.textWidth(nextGlyph());
        var buf: [24]u8 = undefined;
        for (win, 0..) |it, i| {
            const wi = itemWidth(it, cur, core.layout.cell);
            if (x +| wi +| arrow_w > end) break;
            const label = itemText(it, &buf);
            if (it == .page and it.page == cur) {
                x = render.drawText(s, x, r.y, end, "[", accent);
                x = render.drawText(s, x, r.y, end, label, accent);
                x = render.drawText(s, x, r.y, end, "]", accent);
            } else {
                x = render.drawText(s, x, r.y, end, label, base_fg);
            }
            if (i + 1 < win.len) x = render.drawText(s, x, r.y, end, " ", base_fg);
        }

        // Next arrow: dim if at last page
        x = render.drawText(s, x, r.y, end, " ", base_fg);
        const next_col: Color = if (cur + 1 >= self.page_count) base_fg else accent;
        _ = render.drawText(s, x, r.y, end, nextGlyph(), next_col);
    }

    /// Pixel-paint vtable body (Projection 2) — the page strip is mostly inline text, so the honest native
    /// projection is a flat panel band (bg fill) carrying the prev/next arrows + each page number, with the
    /// CURRENT page drawn as a RAISED accent button (the active-element cue). No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Pagination = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // Flat panel band.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);

        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const adv = @as(u32, painter.ps.metrics.textWidth("0"));
        const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
        const base_rgba = painter.resolveColor(base, false);
        const accent_cell: Color = theme.color(.accent);
        const accent_rgba = painter.resolveColor(accent_cell, false);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        const cur = self.currentPage();
        const ty = r.y +| pad;

        var x = r.x +| pad;
        // Prev arrow ("<"): accent when not at first page, else dim fg.
        painter.drawText(x, ty, "<", if (cur == 0) base_rgba else accent_rgba, bg_rgba);
        x +|= 2 *| adv;

        var items: [MAX_ITEMS]Item = undefined;
        const win = window(cur, self.page_count, &items);
        const right = r.x +| r.w -| pad -| adv; // the next arrow's cell
        var buf: [24]u8 = undefined;
        for (win) |it| {
            const label = itemText(it, &buf);
            const lw = @as(u32, painter.ps.metrics.textWidth(label));
            if (x +| lw +| adv > right) break; // keep the next arrow's room
            if (it == .page and it.page == cur) {
                // Raised accent button under the current page.
                const btn = PixelRect{ .x = x -| 1, .y = r.y +| @as(u32, m.bevel_width), .w = lw +| 2, .h = r.h -| 2 *| @as(u32, m.bevel_width) };
                painter.fillRect(btn, painter.resolveColor(accent_cell, true));
                painter.bevelFrame(btn, lit_c, dark_c, m.bevel_width);
                painter.drawText(x, ty, label, painter.resolveColor(theme.color(.bg), false), painter.resolveColor(accent_cell, true));
            } else {
                painter.drawText(x, ty, label, base_rgba, bg_rgba);
            }
            x +|= lw +| adv;
        }

        // Next arrow (">") at the right edge: accent when more pages remain.
        const nx = right;
        painter.drawText(nx, ty, ">", if (cur + 1 >= self.page_count) base_rgba else accent_rgba, bg_rgba);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Pagination = @fieldParentPtr("control", c);
        switch (ks) {
            .chord => |ch| switch (ch.key) {
                .arrow_left => { // Left arrow — previous page
                    const cur = self.currentPage();
                    if (cur > 0) self.setPage(cur - 1);
                    return true;
                },
                .arrow_right => { // Right arrow — next page
                    const cur = self.currentPage();
                    if (cur + 1 < self.page_count) self.setPage(cur + 1);
                    return true;
                },
                .tab, .escape => return false, // Tab / Escape: pass through
                else => return false,
            },
            .text => |cp| switch (cp) {
                '1'...'9' => { // digit jump (1-based, clamped)
                    self.setPage(cp - '1');
                    return true;
                },
                else => return false,
            },
        }
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Pagination: init clamps current to page_count-1" {
    var pg = Pagination.init(5, 10);
    try testing.expectEqual(@as(usize, 4), pg.currentPage());
}

test "Pagination: page_count=0 normalised to 1" {
    const pg = Pagination.init(0, 0);
    try testing.expectEqual(@as(usize, 1), pg.page_count);
}

test "Pagination: setPage clamps and does not fire on same value" {
    var fired: u32 = 0;
    const cb = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    }.f;
    var pg = Pagination.init(5, 0);
    pg.on_change = cb;
    pg.control.ctx = &fired;

    pg.setPage(3);
    try testing.expectEqual(@as(usize, 3), pg.currentPage());
    try testing.expectEqual(@as(u32, 1), fired);

    pg.setPage(3); // same value — no callback
    try testing.expectEqual(@as(u32, 1), fired);

    pg.setPage(99); // clamps to 4
    try testing.expectEqual(@as(usize, 4), pg.currentPage());
}

test "Pagination: Left/Right key changes page; clamped at boundaries" {
    var pg = Pagination.init(3, 1); // start at page 1 (middle)
    try testing.expectEqual(@as(usize, 1), pg.currentPage());

    try testing.expect(pg.control.keystroke(Keystroke.key(.arrow_left))); // Left → 0
    try testing.expectEqual(@as(usize, 0), pg.currentPage());
    try testing.expect(pg.control.keystroke(Keystroke.key(.arrow_left))); // Left at boundary — no change, consumed
    try testing.expectEqual(@as(usize, 0), pg.currentPage());

    try testing.expect(pg.control.keystroke(Keystroke.key(.arrow_right))); // Right → 1
    try testing.expectEqual(@as(usize, 1), pg.currentPage());
    try testing.expect(pg.control.keystroke(Keystroke.key(.arrow_right))); // Right → 2
    try testing.expectEqual(@as(usize, 2), pg.currentPage());
    try testing.expect(pg.control.keystroke(Keystroke.key(.arrow_right))); // Right at last — no change
    try testing.expectEqual(@as(usize, 2), pg.currentPage());
}

test "Pagination: digit keys jump 1-based; Tab/Escape not consumed" {
    var pg = Pagination.init(9, 0);

    try testing.expect(pg.control.keystroke(Keystroke.char('3'))); // '3' → page 2 (0-based)
    try testing.expectEqual(@as(usize, 2), pg.currentPage());

    try testing.expect(pg.control.keystroke(Keystroke.char('1'))); // '1' → page 0
    try testing.expectEqual(@as(usize, 0), pg.currentPage());

    try testing.expect(!pg.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!pg.control.keystroke(Keystroke.key(.escape)));
}

test "Pagination: signal binding — sig.set drives page, invalidates control" {
    var sig = Signal(usize).init(0);
    var pg = Pagination.init(5, 0);
    try pg.bindPage(&sig);
    pg.control.needs_render = false;
    sig.set(3);
    try testing.expect(pg.control.needs_render);
    try testing.expectEqual(@as(usize, 3), pg.currentPage());
}

test "Pagination: unbind stops signal invalidation" {
    var sig = Signal(usize).init(0);
    var pg = Pagination.init(5, 0);
    try pg.bindPage(&sig);
    pg.unbind();
    pg.control.needs_render = false;
    sig.set(4);
    try testing.expect(!pg.control.needs_render);
}

test "Pagination: setPage writes signal when bound" {
    var sig = Signal(usize).init(0);
    var pg = Pagination.init(5, 0);
    try pg.bindPage(&sig);
    pg.setPage(2);
    try testing.expectEqual(@as(usize, 2), sig.get());
}

test "Pagination: measure returns non-zero for 3-page strip" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var pg = Pagination.init(3, 1);
    const d = pg.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    // "< 1 [2] 3 >" = 1+1+1+1+1+3+1+1+1+1 = 12
    try testing.expectEqual(@as(u16, 1), d.h);
    try testing.expect(d.w > 0);
}

test "Pagination: measure clamps to avail.w" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var pg = Pagination.init(10, 0);
    const d = pg.control.measure(.{ .w = 5, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), d.w);
}

test "Pagination: avail.h == 0 returns zero size" {
    var pg = Pagination.init(3, 0);
    const d = pg.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Pagination: children always empty" {
    var pg = Pagination.init(5, 2);
    try testing.expectEqual(@as(usize, 0), pg.control.vtable.children(&pg.control).len);
}

test "Pagination: role = .group, focusable, no native widget" {
    const pg = Pagination.init(5, 0);
    try testing.expectEqual(core.Role.group, pg.control.role);
    try testing.expect(pg.control.on_keystroke != null);
    try testing.expect(pg.control.vtable.widget == null);
}

test "Pagination: render — current page bracketed in accent (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // 3 pages, current=1 (page 2). Expected: "< 1 [2] 3 >"
    // positions: <(0) sp(1) 1(2) sp(3) [(4) 2(5) ](6) sp(7) 3(8) sp(9) >(10)
    var pg = Pagination.init(3, 1);
    _ = pg.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);

    try testing.expectEqualStrings("<", s.at(0, 0).glyph()); // prev arrow
    try testing.expectEqualStrings("1", s.at(2, 0).glyph()); // page 1 label
    try testing.expectEqual(core.Color.green, s.at(2, 0).fg); // not selected → fg
    try testing.expectEqualStrings("[", s.at(4, 0).glyph()); // open bracket for current
    try testing.expectEqualStrings("2", s.at(5, 0).glyph()); // page 2 label
    try testing.expectEqual(core.Color.yellow, s.at(5, 0).fg); // selected → accent
    try testing.expectEqualStrings("]", s.at(6, 0).glyph());
    try testing.expectEqualStrings("3", s.at(8, 0).glyph()); // page 3 label
    try testing.expectEqualStrings(">", s.at(10, 0).glyph()); // next arrow
}

test "Pagination: render — prev arrow accent when not at first; next dim at last" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // 3 pages at last page (2): prev = accent, next = fg
    var pg = Pagination.init(3, 2);
    _ = pg.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);

    // "<" = accent (can go back), ">" = fg (can't go forward)
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // prev arrow = accent
    // find ">" — it's at position 10 in "< 1 2 [3] >"
    // "< 1 2 [3] >" = <(0) sp(1) 1(2) sp(3) 2(4) sp(5) [(6) 3(7) ](8) sp(9) >(10)
    try testing.expectEqualStrings(">", s.at(10, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(10, 0).fg); // next arrow = fg (dim)
}

test "Pagination: semantic face — set_value action steps to next page" {
    var pg = Pagination.init(5, 2);
    try testing.expectEqual(@as(usize, 1), pg.control.actions.len);
    try testing.expectEqual(core.Verb.set_value, pg.control.actions[0].verb);
    // invoke next-page handler
    pg.control.actions[0].handler.?(&pg.control, null);
    try testing.expectEqual(@as(usize, 3), pg.currentPage());
    // at last page: handler is a no-op (does not wrap)
    pg.setPage(4);
    pg.control.actions[0].handler.?(&pg.control, null);
    try testing.expectEqual(@as(usize, 4), pg.currentPage());
}

// ── native pixel paint — the page strip + raised current-page button (rendering Projection 2) ───────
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

test "Pagination native paint: a panel band + a raised accent button under the current page (defining)" {
    var pg = Pagination.init(5, 2); // current = page 2 (0-based)
    pg.control.native_paint = true;
    pg.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };
    var ps = try PixelSurface.init(testing.allocator, 200, 20);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 20 });
    pg.control.paint(&painter, pg.control.rect, &native_test_theme);
    // The current-page button fills accent (yellow as bg) somewhere on the strip.
    const accent_bg = rgbaOf(.yellow, true);
    var found = false;
    var y: u32 = 0;
    while (y < 20 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 200) : (x += 1) {
            if (ps.get(x, y) == accent_bg) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "Pagination native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var pg = Pagination.init(5, 0);
    pg.control.native_paint = true;
    pg.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };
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
    try testing.expect(!pg.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 200, 20);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 20 });
    pg.control.paint(&painter, pg.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Pagination native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var pg = Pagination.init(3, 1); // native_paint = false (default)
    _ = pg.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    try testing.expectEqualStrings("<", s.at(0, 0).glyph()); // strip unchanged
    try testing.expectEqualStrings("[", s.at(4, 0).glyph()); // current page bracketed
    try testing.expectEqual(core.Color.yellow, s.at(5, 0).fg); // selected → accent
}

test "Pagination: digits are text" {
    var pg = Pagination.init(9, 0);
    try testing.expect(pg.control.keystroke(Keystroke.char('3')));
    try testing.expectEqual(@as(usize, 2), pg.currentPage());
    try testing.expect(!pg.control.keystroke(Keystroke.key(.digit3)));
    try testing.expectEqual(@as(usize, 2), pg.currentPage());
}

fn rowText(s: *const Surface, w: u16, out: []u8) []const u8 {
    var n: usize = 0;
    var x: u16 = 0;
    while (x < w) : (x += 1) {
        const g = s.at(x, 0).glyph();
        @memcpy(out[n..][0..g.len], g);
        n += g.len;
    }
    return out[0..n];
}

test "Pagination: 100 pages at page 50 in 40 columns shows the windowed strip with [50] and the next arrow" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var pg = Pagination.init(100, 49);
    const d = pg.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 26), d.w); // "< 1 .. 49 [50] 51 .. 100 >", not 100 numbers
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 1 });
    var s = try Surface.init(testing.allocator, 40, 1);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings("< 1 .. 49 [50] 51 .. 100 >", std.mem.trimEnd(u8, rowText(&s, 40, &out), " "));
}

test "Pagination: a narrow strip still draws the next arrow; measure is O(1) in the page count" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var pg = Pagination.init(100, 49);
    pg.control.arrange(.{ .x = 0, .y = 0, .w = 14, .h = 1 });
    var s = try Surface.init(testing.allocator, 14, 1);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    var out: [64]u8 = undefined;
    const text = std.mem.trimEnd(u8, rowText(&s, 14, &out), " ");
    try testing.expect(std.mem.endsWith(u8, text, ">"));
    // A page count no loop could walk measures at once.
    var huge = Pagination.init(std.math.maxInt(u32), 1);
    const d = huge.control.measure(.{ .w = 200, .h = 1 }, core.layout.cell);
    try testing.expect(d.w > 0 and d.w < 40);
}

test "Pagination: the strip's width follows the window's actual numbers, not the widest" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var pg = Pagination.init(3, 0);
    var many = Pagination.init(3, 0);
    many.setPageCount(300);
    const a = pg.control.measure(.{ .w = 80, .h = 1 }, core.layout.cell).w;
    pg.setPageCount(7); // 1 and 2 shown, four hidden, 7 shown
    const b = pg.control.measure(.{ .w = 80, .h = 1 }, core.layout.cell).w;
    try testing.expectEqual(@as(u16, 11), a); // "< [1] 2 3 >"
    try testing.expectEqual(@as(u16, 14), b); // "< [1] 2 .. 7 >"
    // 300 pages at page 1: "< [1] 2 .. 300 >": the 300 costs three columns, the others one.
    try testing.expectEqual(@as(u16, 16), many.control.measure(.{ .w = 80, .h = 1 }, core.layout.cell).w);
}

test "Pagination: setPageCount normalises to >= 1, clamps current and fires on_change once" {
    var fired: u32 = 0;
    var pg = Pagination.init(10, 8);
    pg.on_change = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    }.f;
    pg.control.ctx = &fired;
    pg.control.needs_measure = false;
    pg.setPageCount(5);
    try testing.expectEqual(@as(usize, 4), pg.currentPage());
    try testing.expectEqual(@as(u32, 1), fired);
    try testing.expect(pg.control.needs_measure);
    pg.setPageCount(0);
    try testing.expectEqual(@as(usize, 1), pg.page_count);
    try testing.expectEqual(@as(usize, 0), pg.currentPage());
}

test "Pagination: a page change re-measures, so the wider strip is not clipped to the old width (review b7 P1)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;
    const StackPanel = @import("panels/stack_panel.zig").StackPanel;
    const Scheduler = @import("../scheduling/scheduling.zig").Scheduler;

    var pg = Pagination.init(100, 0);
    var row = StackPanel.init(&.{&pg.control});
    row.orientation = .horizontal;
    var sched = Scheduler.init(&row.control);
    const area = Rect{ .x = 0, .y = 0, .w = 40, .h = 1 };
    try testing.expect(sched.frameLayout(area));
    try testing.expectEqual(@as(u16, 16), pg.control.rect.w); // "< [1] 2 .. 100 >"

    try testing.expect(pg.control.keystroke(Keystroke.key(.arrow_right))); // page 2: "< 1 [2] 3 .. 100 >"
    try testing.expect(sched.frameLayout(area)); // no manual re-measure
    try testing.expectEqual(@as(u16, 18), pg.control.rect.w);
    var s = try Surface.init(testing.allocator, 40, 1);
    defer s.deinit(testing.allocator);
    pg.control.render(&s);
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings("< 1 [2] 3 .. 100 >", std.mem.trimEnd(u8, rowText(&s, 40, &out), " "));

    // The same through a bound signal.
    var sig = Signal(usize).init(1);
    try pg.bindPage(&sig);
    sig.set(0);
    try testing.expect(sched.frameLayout(area));
    try testing.expectEqual(@as(u16, 16), pg.control.rect.w);
}
