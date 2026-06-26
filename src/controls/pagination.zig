//! `Pagination` — a horizontal page strip: `‹ 1 2 [3] 4 5 ›` (ascii7: `< 1 2 [3] 4 5 >`).
//!
//! **Value model**: holds a `current: usize` zero-based page index into `[0, page_count)`. Two reactivity
//! modes — either a bound `*Signal(usize)` (call `bindPage`) or direct `setPage`. Both paths clamp to
//! `[0, page_count - 1]` and invalidate visually. The selected page renders between `[` and `]` in the
//! theme accent; all others render in `fg`. The prev (`‹`/`<`) and next (`›`/`>`) arrows sit at the far
//! left and right; they are dim when at the boundary.
//!
//! **Keys**: Left (0xF004) / Right (0xF005) move one page; digit keys `1`–`9` jump to that page number
//! (1-based, clamped). Tab/Escape NOT consumed.
//!
//! **Semantic face**: `role = .group`, focusable (on_key set). No child Controls — the page buttons are
//! inline text only.
//!
//! **Widget**: `null` — cell-composite only, no native widget mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;

pub const Pagination = struct {
    control: Control,
    /// Total number of pages (> 0). Always kept >= 1 internally.
    page_count: usize,
    /// Current page index (0-based, clamped to [0, page_count-1]).
    current: usize = 0,
    /// Optional bound signal. When set, `currentPage()` reads through it.
    page_sig: ?*Signal(usize) = null,
    /// Per-instance foreground override. `.default` ⇒ `s.theme.color(.fg)`.
    fg: Color = .default,
    /// Optional callback fired when the page changes. Receives `(*Control, new_page, ctx)`.
    on_change: ?*const fn (*Control, page: usize, ctx: ?*anyopaque) void = null,
    /// Backend-selection opt-in (mirrors `Button.native_paint`). When `true` AND the theme is pixel-capable
    /// (`Theme.pixel != null`), the native `paint` body draws a raised page strip — a flat panel band with
    /// per-page text and a RAISED accent button under the current page — via `paintFn` instead of CellAdapter
    /// rasterization. The CELL `render` path is UNTOUCHED. S7 generalizes the per-control bool.
    native_paint: bool = false,

    /// Public `set_value` action: step forward one page (coarse verb — lets an agent drive navigation).
    const actions = [_]core.Action{.{ .verb = .set_value, .handler = nextPageHandler }};

    fn nextPageHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Pagination = @fieldParentPtr("control", c);
        const cur = self.currentPage();
        if (cur + 1 < self.page_count) self.setPage(cur + 1);
    }

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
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
                .on_key = onKey,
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
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Bind to a `Signal(usize)`. Reads through the signal; `sig.set(p)` drives the pagination.
    pub fn bindPage(self: *Pagination, sig: *Signal(usize)) void {
        if (self.page_sig) |old| old.unsubscribe(&self.control);
        self.page_sig = sig;
        sig.subscribe(&self.control, .visual);
        self.current = @min(sig.get(), self.page_count - 1);
    }

    /// Drop the signal binding.
    pub fn unbind(self: *Pagination) void {
        if (self.page_sig) |s| {
            s.unsubscribe(&self.control);
            self.page_sig = null;
        }
    }

    // ── measure: "< p1 p2 [p3] p4 p5 >" (each page number + brackets for current) ─────────────
    // Width = 1 (prev) + 1 (space) + per-page slots + 1 (space) + 1 (next)
    // Per-page slot: "[N]" for current (3+digits), "N" for others (digits) + 1 space separator.
    // Decision: a simple fixed-width model — each page uses max(digits(page_count)) columns, current
    // gets +2 for the brackets. This keeps the strip stable-width as the user pages through.

    fn pageNumWidth(page_count: usize, ctx: core.LayoutContext) u16 {
        // How many columns a page NUMBER occupies (the widest page number in the range).
        // page numbers are 1-based display: "1" through page_count.
        var n = page_count;
        var digits: u16 = 0;
        while (n > 0) : (n /= 10) digits += 1;
        if (digits == 0) digits = 1;
        // In cell context, textWidth of a digit is 1. Use ctx for correctness.
        var buf: [20]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}", .{page_count}) catch "9";
        return ctx.textWidth(s);
    }

    fn stripWidth(self: *const Pagination, ctx: core.LayoutContext) u16 {
        const n = self.page_count;
        const pnw = pageNumWidth(n, ctx); // width of widest page number
        const cur = self.currentPage();
        // sum: prev(1) + space(1) + for each page: number_w + (2 if current else 0) + sep(1) - trailing sep
        var w: u16 = 2; // "< " prefix
        for (0..n) |i| {
            w +|= pnw;
            if (i == cur) w +|= 2; // brackets "[" + "]"
            if (i + 1 < n) w +|= 1; // space separator between pages
        }
        w +|= 2; // " >" suffix
        return w;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Pagination = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        const w = @min(self.stripWidth(ctx), avail.w);
        return .{ .w = w, .h = @min(ctx.line_height, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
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

        // Page numbers
        var buf: [32]u8 = undefined;
        for (0..self.page_count) |i| {
            if (x >= end) break;
            const label = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch "?";
            if (i == cur) {
                x = render.drawText(s, x, r.y, end, "[", accent);
                x = render.drawText(s, x, r.y, end, label, accent);
                x = render.drawText(s, x, r.y, end, "]", accent);
            } else {
                x = render.drawText(s, x, r.y, end, label, base_fg);
            }
            if (i + 1 < self.page_count) {
                x = render.drawText(s, x, r.y, end, " ", base_fg);
            }
        }

        // Next arrow: dim if at last page
        x = render.drawText(s, x, r.y, end, " ", base_fg);
        const next_col: Color = if (cur + 1 >= self.page_count) base_fg else accent;
        _ = render.drawText(s, x, r.y, end, nextGlyph(), next_col);
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    /// The backend-select DECISION (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel theme;
    /// a cell-only theme NEVER engages (closes the no-crash red-team case before any pixel primitive runs).
    pub fn paintEngages(self: *const Pagination, theme: *const Theme) bool {
        return self.native_paint and theme.pixel != null;
    }

    /// Pixel-paint vtable body (Projection 2) — the page strip is mostly inline text, so the honest native
    /// projection is a flat panel band (bg fill) carrying the prev/next arrows + each page number, with the
    /// CURRENT page drawn as a RAISED accent button (the active-element cue). No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Pagination = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        // Flat panel band.
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);

        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const adv = @as(u32, painter.ps.metrics.textWidth(null, "0"));
        const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
        const base_rgba = painter.resolveColor(base, false);
        const accent_cell: Color = theme.color(.accent);
        const accent_rgba = painter.resolveColor(accent_cell, false);
        const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);
        const cur = self.currentPage();
        const ty = r.y +| pad;

        var x = r.x +| pad;
        // Prev arrow ("<"): accent when not at first page, else dim fg.
        painter.drawText(x, ty, "<", if (cur == 0) base_rgba else accent_rgba, bg_rgba);
        x +|= 2 *| adv;

        var buf: [32]u8 = undefined;
        for (0..self.page_count) |i| {
            if (x +| 3 *| adv > r.x +| r.w) break;
            const label = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch "?";
            const lw = @as(u32, painter.ps.metrics.textWidth(null, label));
            if (i == cur) {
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
        const nx = r.x +| r.w -| pad -| adv;
        painter.drawText(nx, ty, ">", if (cur + 1 >= self.page_count) base_rgba else accent_rgba, bg_rgba);
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *Pagination = @fieldParentPtr("control", c);
        switch (key) {
            0xF004 => { // Left arrow — previous page
                const cur = self.currentPage();
                if (cur > 0) self.setPage(cur - 1);
                return true;
            },
            0xF005 => { // Right arrow — next page
                const cur = self.currentPage();
                if (cur + 1 < self.page_count) self.setPage(cur + 1);
                return true;
            },
            '1'...'9' => { // digit jump (1-based, clamped)
                const page_1based: usize = key - '0';
                if (page_1based >= 1) self.setPage(page_1based - 1);
                return true;
            },
            '\t', 0x1B => return false, // Tab / Escape: pass through
            else => return false,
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

    try testing.expect(pg.control.on_key.?(&pg.control, 0xF004)); // Left → 0
    try testing.expectEqual(@as(usize, 0), pg.currentPage());
    try testing.expect(pg.control.on_key.?(&pg.control, 0xF004)); // Left at boundary — no change, consumed
    try testing.expectEqual(@as(usize, 0), pg.currentPage());

    try testing.expect(pg.control.on_key.?(&pg.control, 0xF005)); // Right → 1
    try testing.expectEqual(@as(usize, 1), pg.currentPage());
    try testing.expect(pg.control.on_key.?(&pg.control, 0xF005)); // Right → 2
    try testing.expectEqual(@as(usize, 2), pg.currentPage());
    try testing.expect(pg.control.on_key.?(&pg.control, 0xF005)); // Right at last — no change
    try testing.expectEqual(@as(usize, 2), pg.currentPage());
}

test "Pagination: digit keys jump 1-based; Tab/Escape not consumed" {
    var pg = Pagination.init(9, 0);

    try testing.expect(pg.control.on_key.?(&pg.control, '3')); // '3' → page 2 (0-based)
    try testing.expectEqual(@as(usize, 2), pg.currentPage());

    try testing.expect(pg.control.on_key.?(&pg.control, '1')); // '1' → page 0
    try testing.expectEqual(@as(usize, 0), pg.currentPage());

    try testing.expect(!pg.control.on_key.?(&pg.control, '\t'));
    try testing.expect(!pg.control.on_key.?(&pg.control, 0x1B));
}

test "Pagination: signal binding — sig.set drives page, invalidates control" {
    var sig = Signal(usize).init(0);
    var pg = Pagination.init(5, 0);
    pg.bindPage(&sig);
    pg.control.needs_render = false;
    sig.set(3);
    try testing.expect(pg.control.needs_render);
    try testing.expectEqual(@as(usize, 3), pg.currentPage());
}

test "Pagination: unbind stops signal invalidation" {
    var sig = Signal(usize).init(0);
    var pg = Pagination.init(5, 0);
    pg.bindPage(&sig);
    pg.unbind();
    pg.control.needs_render = false;
    sig.set(4);
    try testing.expect(!pg.control.needs_render);
}

test "Pagination: setPage writes signal when bound" {
    var sig = Signal(usize).init(0);
    var pg = Pagination.init(5, 0);
    pg.bindPage(&sig);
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
    try testing.expect(pg.control.on_key != null);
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
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "Pagination native paint: a panel band + a raised accent button under the current page (defining)" {
    var pg = Pagination.init(5, 2); // current = page 2 (0-based)
    pg.native_paint = true;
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
            if (ps.get(x, y) == accent_bg) { found = true; break; }
        }
    }
    try testing.expect(found);
}

test "Pagination native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var pg = Pagination.init(5, 0);
    pg.native_paint = true;
    pg.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 20 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!pg.paintEngages(&cell_only));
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
