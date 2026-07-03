//! `ScrollViewer` — wraps a single child that may be larger than the viewport, holding a scroll offset
//! (x, y); it measures the child with a large/unbounded avail (so the child takes its natural extent),
//! arranges it at the child's full size, and CLIPS rendering to its own rect (WPF ScrollViewer /
//! GtkScrolledWindow / NSScrollView). Arrow keys / PageUp/PageDown move the offset, clamped to
//! `child_extent − viewport`.
//!
//! CLIPPING — the correctness piece. `Surface.set` clips to the *surface's* bounds, but a child laid
//! out larger than the viewport would still paint cells inside the surface yet *outside* the viewer's
//! rect (e.g. a sibling's area). The child is rendered into a private scratch `Surface` and only the
//! scrolled viewport window is blitted into the real surface at the viewer's rect.
//!
//! ROW-BAND SCRATCH — the efficiency piece. The scratch is sized to `(child_w × viewport_h)`, NOT to
//! the full `(child_w × child_h)`. A child with 100 000 rows still only costs `viewport_h` rows of
//! scratch allocation. The trick: `Surface.origin_y` is set to `scroll_y` before rendering the child.
//! A control writing to surface row `scroll_y` lands at scratch row 0; rows before `scroll_y` wrap to
//! huge values and are clipped by `Surface.set`'s bounds check; rows past `scroll_y + vp_h` are ≥
//! scratch.h and are also clipped. The child's arrange (at y=0) is UNCHANGED across frames. After the
//! child render, `origin_y` is reset to 0 and the scratch rows 0..vp_h are blitted directly into the
//! real surface (horizontal scroll is applied at blit time via `self.scroll_x`). The scratch buffer
//! is allocated from a caller-supplied allocator (like `List`) and reused/grown across frames. This
//! composites the scroll in software, so there is NO native widget mapping (a native ScrollViewer would
//! instead clip via the toolkit's own scrolled-window — noted as a follow-on; `widget` is left null).
//!
//! SCROLLBAR GUTTER — set `show_scrollbar = true` to reveal a 1-cell-wide proportional vertical gutter
//! at the right edge of the viewer's rect. The gutter renders a thumb sized to `viewport_h / child_h`
//! using the same glyphs as `ScrollBar` (▲/▼ arrows, █ thumb, ` ` track — or ascii7 equivalents). The
//! child viewport is narrowed by 1 cell. The gutter is decorative (it does not accept focus or input;
//! the ScrollViewer's own arrow keys scroll the content). When `child_h <= viewport_h` (no overflow),
//! the gutter still renders but the thumb fills the full track (ratio = 1.0), signalling no scroll needed.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Cell = core.Cell;

pub const ScrollViewer = struct {
    control: Control,
    child: *Control,
    alloc: std.mem.Allocator,
    /// Current scroll offset, in cells (the top-left of the child that aligns with the viewport's
    /// top-left). Clamped in `clampScroll` to [0, child_extent − viewport].
    scroll_x: u16 = 0,
    scroll_y: u16 = 0,
    /// The child's measured full extent (cached from measure; the clamp uses it).
    child_w: u16 = 0,
    child_h: u16 = 0,
    /// Per-keypress step (lines/cols for arrows). PageUp/Down move by the viewport height.
    step: u16 = 1,
    /// When true, a 1-cell-wide vertical scrollbar gutter is rendered at the right edge of the viewer.
    /// The child viewport is narrowed by 1 column to make room. The gutter is decorative (no focus/input).
    show_scrollbar: bool = false,
    // Reusable scratch surface for the off-screen child render.
    // Sized to (child_w × viewport_h) — a row-band covering only what will be blitted — not the full
    // child extent. This keeps the allocation proportional to the VIEWPORT, not the content height,
    // so a huge child (e.g. 100 000 rows) does not trigger a proportionally huge allocation. The child
    // is arranged at its full logical extent (0,0,child_w,child_h) but rendered with a clipping offset
    // so only the viewport-band rows land in the scratch. Width stays full (horizontal scroll works the
    // same way — the band is child_w wide, and horizontal blitting clips within the viewport window).
    scratch: ?Surface = null,
    scratch_w: u16 = 0,
    scratch_h: u16 = 0, // always == viewport height (not child_h)

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(alloc: std.mem.Allocator, child: *Control) ScrollViewer {
        return .{ .control = .{ .vtable = &vtable, .role = .region, .on_key = onKey }, .child = child, .alloc = alloc };
    }

    pub fn deinit(self: *ScrollViewer) void {
        if (self.scratch) |*s| s.deinit(self.alloc);
        self.scratch = null;
    }

    /// The width of the scrollbar gutter: 1 when show_scrollbar is true and there's room, else 0.
    fn gutterW(self: *const ScrollViewer) u16 {
        if (!self.show_scrollbar) return 0;
        const vp = self.control.rect;
        return if (vp.w >= 2) 1 else 0;
    }

    /// The child viewport width (viewer width minus the gutter, if any).
    fn childViewW(self: *const ScrollViewer) u16 {
        const vp = self.control.rect;
        return vp.w -| self.gutterW();
    }

    fn viewport(self: *const ScrollViewer) Size {
        return .{ .w = self.childViewW(), .h = self.control.rect.h };
    }

    /// Clamp the scroll offset so the viewport never scrolls past the child's content.
    fn clampScroll(self: *ScrollViewer) void {
        const vp = self.viewport();
        const max_x: u16 = if (self.child_w > vp.w) self.child_w - vp.w else 0;
        const max_y: u16 = if (self.child_h > vp.h) self.child_h - vp.h else 0;
        self.scroll_x = @min(self.scroll_x, max_x);
        self.scroll_y = @min(self.scroll_y, max_y);
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        const vp = self.viewport();
        const page: u16 = if (vp.h > 1) vp.h - 1 else 1; // PageUp/Down leave one row of overlap
        switch (key) {
            0x26, 'k' => self.scrollBy(0, -@as(i32, self.step)), // Up
            0x28, 'j' => self.scrollBy(0, @as(i32, self.step)), // Down
            0x25 => self.scrollBy(-@as(i32, self.step), 0), // Left
            0x27 => self.scrollBy(@as(i32, self.step), 0), // Right
            0x21 => self.scrollBy(0, -@as(i32, page)), // PageUp
            0x22 => self.scrollBy(0, @as(i32, page)), // PageDown
            else => return false,
        }
        return true;
    }

    fn scrollBy(self: *ScrollViewer, dx: i32, dy: i32) void {
        self.scroll_x = applyDelta(self.scroll_x, dx);
        self.scroll_y = applyDelta(self.scroll_y, dy);
        self.clampScroll();
        self.control.invalidate(.visual); // scrolling re-paints (layout of the child is unchanged)
    }

    /// Scroll minimally to make the range `[y, y+h)` (content-space rows) visible in the viewport.
    /// Driven by a focusable child (e.g. a `List` with `follow_sv` set) after its cursor moves, so
    /// the viewport follows the selection without the host needing to manage scroll offsets manually.
    /// No-op when the range is already fully inside the current window. X-axis is not adjusted.
    pub fn ensureVisible(self: *ScrollViewer, y: u16, h: u16) void {
        const vp = self.viewport();
        if (y < self.scroll_y) {
            // Range starts above the viewport — snap up so `y` is at the top.
            self.scroll_y = y;
        } else {
            const bottom = y +| h;
            const vp_bottom = self.scroll_y +| vp.h;
            if (bottom > vp_bottom) {
                // Range extends below the viewport — advance minimally so the range bottom aligns
                // with the viewport bottom (cursor-follow, least-motion scroll).
                self.scroll_y = bottom -| vp.h;
            }
        }
        self.clampScroll();
        self.control.invalidate(.visual);
    }

    fn applyDelta(v: u16, d: i32) u16 {
        const nv = @as(i32, v) + d;
        if (nv < 0) return 0;
        return @intCast(nv);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        // Measure the child with a LARGE avail so it takes its natural (possibly oversized) extent —
        // the whole point of a scroll viewer is that the child isn't constrained to the viewport.
        const big = Size{ .w = std.math.maxInt(u16), .h = std.math.maxInt(u16) };
        const d = self.child.measure(big, ctx);
        self.child_w = d.w;
        self.child_h = d.h;
        // The viewer itself wants at most the avail (it doesn't grow to the child — it scrolls).
        return .{ .w = @min(d.w, avail.w), .h = @min(d.h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = final; // the viewport is `c.rect` (set by the base before this); the child gets its full extent
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        // Arrange the child at its FULL extent (origin 0,0 in the scratch surface's space). The scroll
        // offset is applied at blit-time, not by moving the child's rect.
        self.child.arrange(.{ .x = 0, .y = 0, .w = self.child_w, .h = self.child_h });
        self.clampScroll(); // the viewport may have shrunk ⇒ re-clamp
    }

    /// Ensure the scratch surface is at least `(w, h)` cells. Grown but never shrunk.
    fn ensureScratch(self: *ScrollViewer, w: u16, h: u16) ?*Surface {
        const nw = @max(w, 1);
        const nh = @max(h, 1);
        if (self.scratch == null or nw > self.scratch_w or nh > self.scratch_h) {
            if (self.scratch) |*s| s.deinit(self.alloc);
            self.scratch = Surface.init(self.alloc, nw, nh) catch {
                self.scratch = null;
                return null;
            };
            self.scratch_w = nw;
            self.scratch_h = nh;
        }
        return &(self.scratch.?);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *ScrollViewer = @constCast(@fieldParentPtr("control", c));
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        // Row-band scratch: sized to (child_w × viewport_h). This keeps the allocation proportional to
        // the VIEWPORT rather than the full content height. A child with 100 000 rows still only costs
        // viewport_h rows of scratch. Width remains child_w so horizontal scrolling is handled at blit.
        //
        // We use `Surface.origin_y` to translate the child's natural row coordinates into the band.
        // Setting `scratch.origin_y = scroll_y` means: a write to row `scroll_y` lands at band row 0;
        // rows before `scroll_y` wrap to huge values and are clipped by the bounds check in `set`;
        // rows past `scroll_y + vp_h` are >= scratch.h and clipped. The child's arrange is UNCHANGED
        // (still at y=0) — only the surface's y-origin shifts.
        const vp_h = r.h;
        const scratch_w = @max(self.child_w, 1);
        const scratch_h = @max(vp_h, 1);
        const scratch = self.ensureScratch(scratch_w, scratch_h) orelse return;
        scratch.theme = s.theme;
        scratch.origin_y = self.scroll_y; // translate: child row scroll_y → band row 0
        @memset(scratch.cells, .{});
        self.child.render(scratch);
        scratch.origin_y = 0; // reset after render (surface is reused; leave it neutral)
        // Blit the band (rows 0..vp_h of the scratch = rows scroll_y..scroll_y+vp_h of the child)
        // into the real surface at the viewer's rect, applying horizontal scroll offset.
        const gw = self.gutterW();
        const content_w = r.w -| gw;
        var dy: u16 = 0;
        while (dy < r.h) : (dy += 1) {
            if (dy >= scratch.h) break;
            var dx: u16 = 0;
            while (dx < content_w) : (dx += 1) {
                const sx = self.scroll_x +| dx;
                if (sx >= scratch.w) break;
                const cell = scratch.at(sx, dy); // origin_y is 0 now; reads band row dy directly
                if (cell.cont) continue; // the right half of a wide glyph — owned by the cell to its left
                // A wide glyph whose continuation would fall outside the viewport must not be drawn half.
                if (cell.width == 2 and dx + 1 >= content_w) {
                    s.set(r.x + dx, r.y + dy, .{});
                } else {
                    s.set(r.x + dx, r.y + dy, cell);
                }
            }
        }
        // Draw the scrollbar gutter (if enabled and there's room).
        if (gw > 0 and r.h >= 1) {
            renderGutter(self, s, r);
        }
    }

    /// Render a 1-cell-wide vertical gutter at the right edge of the viewer rect.
    /// Uses the same glyph convention as `ScrollBar` (▲/▼/█ or ascii7 fallbacks).
    fn renderGutter(self: *const ScrollViewer, s: *Surface, r: Rect) void {
        const gx = r.x + r.w - 1; // rightmost column
        const vp_h = r.h;
        const accent    = s.theme.color(.accent);
        const track_col = s.theme.color(.border);
        const fg_col    = s.theme.color(.fg);
        const uni = core.glyphs.current() == .unicode or core.glyphs.current() == .cp437;
        const up_g:    []const u8 = if (uni) "▲" else "^";
        const dn_g:    []const u8 = if (uni) "▼" else "v";
        const thumb_g: []const u8 = if (uni) "█" else "#";

        _ = render.drawText(s, gx, r.y, gx + 1, up_g, fg_col);
        if (vp_h >= 2)
            _ = render.drawText(s, gx, r.y + vp_h - 1, gx + 1, dn_g, fg_col);

        if (vp_h >= 3) {
            const track_h: u16 = vp_h - 2;
            // thumb_ratio = min(viewport_h, child_h) / max(child_h, 1)
            const child_h_f: f32 = @floatFromInt(@max(self.child_h, 1));
            const view_h_f: f32  = @floatFromInt(vp_h);
            const ratio: f32     = std.math.clamp(view_h_f / child_h_f, 0.0, 1.0);
            // Thumb length: round(ratio * track_h), minimum 1, at most track_h.
            const raw_len: u16 = @intFromFloat(@max(1.0, @round(ratio * @as(f32, @floatFromInt(track_h)))));
            const thumb_h: u16 = @min(raw_len, track_h);
            const travel: u16  = track_h - thumb_h;
            // Position the thumb based on scroll_y / max_scroll_y.
            const vp = self.viewport();
            const max_scroll: u16 = if (self.child_h > vp.h) self.child_h - vp.h else 0;
            const scroll_frac: f32 = if (max_scroll > 0)
                @as(f32, @floatFromInt(self.scroll_y)) / @as(f32, @floatFromInt(max_scroll))
            else 0.0;
            const start: u16 = @intFromFloat(@round(scroll_frac * @as(f32, @floatFromInt(travel))));
            var row: u16 = 0;
            while (row < track_h) : (row += 1) {
                const gy = r.y + 1 + row;
                const is_t = row >= start and row < start + thumb_h;
                _ = render.drawText(s, gx, gy, gx + 1,
                    if (is_t) thumb_g else " ",
                    if (is_t) accent   else track_col);
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const ScrollViewer = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;
const StackPanel = @import("panels/panels.zig").StackPanel;

// A tall stack of single-char rows, so we can scroll vertically over content larger than the viewport.
fn tallStack(alloc: std.mem.Allocator, labels: []const []const u8) !struct { rows: []TextBlock, kids: []*Control, sp: StackPanel } {
    const rows = try alloc.alloc(TextBlock, labels.len);
    const kids = try alloc.alloc(*Control, labels.len);
    for (labels, 0..) |l, i| {
        rows[i] = TextBlock.init(l);
        kids[i] = &rows[i].control;
    }
    return .{ .rows = rows, .kids = kids, .sp = StackPanel.init(kids) };
}

test "ScrollViewer: clips an oversized child — a child cell outside the viewport is NOT painted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 5 rows ("A".."E"), viewport only 2 tall: rows C/D/E are outside the viewport.
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), sv.child_h); // child measured at full 5-row extent
    sv.control.arrange(.{ .x = 1, .y = 1, .w = 4, .h = 2 }); // viewport 2 tall at (1,1)
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // viewport rows: A at (1,1), B at (1,2). Row C (would be the 3rd) must NOT appear anywhere.
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "A"));
    try testing.expect(std.mem.eql(u8, s.at(1, 2).glyph(), "B"));
    // the cell just below the viewport (y=3) is untouched (blank) — C was clipped, not painted
    try testing.expect(std.mem.eql(u8, s.at(1, 3).glyph(), " "));
    // and nothing painted left of / above the viewer rect either
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), " "));
}

test "ScrollViewer: scrolling the offset moves the visible content" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 });
    // scroll down two rows: now C/D are visible at the top of the viewport
    _ = sv.control.on_key.?(&sv.control, 0x28); // Down
    _ = sv.control.on_key.?(&sv.control, 0x28); // Down
    try testing.expectEqual(@as(u16, 2), sv.scroll_y);
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "C")); // row C now at the viewport top
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "D"));
}

test "ScrollViewer: the offset clamps to child_extent − viewport (no over-scroll)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" }); // 5 rows
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 }); // viewport 2 tall
    // hammer Down far past the end: max scroll = 5 - 2 = 3
    for (0..20) |_| _ = sv.control.on_key.?(&sv.control, 0x28);
    try testing.expectEqual(@as(u16, 3), sv.scroll_y); // clamped at 3, not 17
    // Up past the top clamps at 0
    for (0..20) |_| _ = sv.control.on_key.?(&sv.control, 0x26);
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "ScrollViewer: it composites in software — no native widget mapping" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    try testing.expect(sv.control.vtable.widget == null);
}

test "ScrollViewer: the single child is the only tree child" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    const kids = sv.control.vtable.children(&sv.control);
    try testing.expectEqual(@as(usize, 1), kids.len);
    try testing.expectEqual(&t.control, kids[0]);
}

// ── scrollbar gutter tests ───────────────────────────────────────────────────────────────────────

test "ScrollViewer: show_scrollbar narrows the child viewport by 1 column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 3 rows of content, viewport 3 wide + gutter
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    // Arrange at 5-wide, 3-tall → content area = 4 wide, gutter at col 4
    _ = sv.control.measure(.{ .w = 5, .h = 3 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 3 });
    // child viewport width should be 4 (viewer width 5 - gutter 1)
    try testing.expectEqual(@as(u16, 4), sv.childViewW());
    // content must not bleed into the gutter column (col 4)
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // "A" at col 0, gutter at col 4 (not blank — it's the scrollbar arrow or thumb)
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    // The gutter column (col 4) must not be blank (it has scrollbar glyphs)
    try testing.expect(!std.mem.eql(u8, s.at(4, 0).glyph(), "A")); // "A" never painted into gutter
}

test "ScrollViewer: gutter thumb is proportional to viewport/content ratio (ascii7 tier)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 10-row content, 5-row viewport → ratio = 0.5 → thumb fills ~50% of track
    // Track height = viewport_h - 2 (arrows) = 3; thumb_h = round(0.5 * 3) = 2 (min 1)
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E", "F", "G", "H", "I", "J" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    _ = sv.control.measure(.{ .w = 4, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 5 });
    // scroll_y = 0 → thumb at top of track
    var s = try Surface.init(testing.allocator, 5, 6);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // gutter at col 3: row 0 = "^" (up arrow), row 4 = "v" (down arrow)
    try testing.expectEqualStrings("^", s.at(3, 0).glyph()); // up arrow
    try testing.expectEqualStrings("v", s.at(3, 4).glyph()); // down arrow
    // At scroll_y=0, thumb is at the top of the track (rows 1..thumb_h inclusive).
    // With ratio≈0.5 and track_h=3, thumb_h≈2 → rows 1 and 2 should be "#" (thumb).
    try testing.expectEqualStrings("#", s.at(3, 1).glyph()); // thumb
    try testing.expectEqualStrings("#", s.at(3, 2).glyph()); // thumb
    // Track below the thumb (row 3) should be " " (track space).
    try testing.expectEqualStrings(" ", s.at(3, 3).glyph()); // track (no thumb here)
}

test "ScrollViewer: gutter thumb moves down when scrolled to the bottom" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E", "F", "G", "H", "I", "J" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    _ = sv.control.measure(.{ .w = 4, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 5 });
    // scroll to the bottom (max_scroll = 10 - 4 = 6, since show_scrollbar reduces child viewport by 1 col
    // but NOT height — height is still 5; actual vp_h = 5)
    for (0..20) |_| _ = sv.control.on_key.?(&sv.control, 0x28); // scroll past end
    var s = try Surface.init(testing.allocator, 5, 6);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // At max scroll, the thumb is at the bottom of the track.
    // track_h = 3, thumb_h ≈ 2, travel = 1; start = 1 → thumb at rows 2..3.
    try testing.expectEqualStrings(" ", s.at(3, 1).glyph()); // track (above thumb)
    try testing.expectEqualStrings("#", s.at(3, 2).glyph()); // thumb
    try testing.expectEqualStrings("#", s.at(3, 3).glyph()); // thumb
}

test "ScrollViewer: show_scrollbar=false (default) — gutter not drawn, full width used" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    // default: show_scrollbar = false
    try testing.expect(!sv.show_scrollbar);
    try testing.expectEqual(@as(u16, 0), sv.gutterW());
}

// ── row-band scratch test ────────────────────────────────────────────────────────────────────────

test "ScrollViewer: row-band scratch — huge child does not allocate a full-extent scratch" {
    // Build a 200-row child. The scratch must be sized to the VIEWPORT (h=5), not to child_h (200).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 200 single-char rows
    const labels = blk: {
        var arr: [200][]const u8 = undefined;
        for (&arr, 0..) |*p, i| p.* = if (i % 3 == 0) "A" else if (i % 3 == 1) "B" else "C";
        break :blk arr;
    };
    var built = try tallStack(a, &labels);
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    const vp_h: u16 = 5;
    _ = sv.control.measure(.{ .w = 4, .h = vp_h }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = vp_h });
    try testing.expectEqual(@as(u16, 200), sv.child_h); // child measured at full 200-row extent

    var s = try Surface.init(testing.allocator, 4, vp_h);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);

    // The scratch must be viewport-sized, not child_h-sized.
    try testing.expectEqual(vp_h, sv.scratch_h); // band height = viewport height, not 200
    try testing.expect(sv.scratch_w >= 1);
    try testing.expect(sv.scratch_h < sv.child_h); // scratch is strictly smaller than the child

    // Correctness: visible content at scroll_y=0 is rows 0..4 (A, B, C, A, B)
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(0, 1).glyph());
    try testing.expectEqualStrings("C", s.at(0, 2).glyph());
    try testing.expectEqualStrings("A", s.at(0, 3).glyph());
    try testing.expectEqualStrings("B", s.at(0, 4).glyph());

    // Scroll down 3 rows and verify band content shifts.
    // labels[i] = A(i%3==0), B(i%3==1), C(i%3==2); rows 3..7 = A, B, C, A, B.
    for (0..3) |_| _ = sv.control.on_key.?(&sv.control, 0x28);
    @memset(s.cells, .{});
    sv.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph()); // row 3 (3%3==0 → A) → viewport row 0
    try testing.expectEqualStrings("B", s.at(0, 1).glyph()); // row 4 → B
    try testing.expectEqualStrings("C", s.at(0, 2).glyph()); // row 5 → C
    // Scratch is still viewport-sized after scrolling.
    try testing.expectEqual(vp_h, sv.scratch_h);
}

// ── ensureVisible tests — cursor-follow for cell-mode List integration ───────────────────────────

test "ScrollViewer.ensureVisible: no-op when range is already inside the viewport" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    sv.scroll_y = 5;
    sv.child_h = 20;
    sv.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 }; // viewport rows 5..9
    sv.ensureVisible(5, 1); // row 5 is exactly at the viewport top — already visible
    try testing.expectEqual(@as(u16, 5), sv.scroll_y); // unchanged
    sv.ensureVisible(9, 1); // row 9 is exactly at the viewport bottom — visible
    try testing.expectEqual(@as(u16, 5), sv.scroll_y); // unchanged
}

test "ScrollViewer.ensureVisible: range above viewport — snaps scroll_y to y" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    sv.scroll_y = 10;
    sv.child_h = 30;
    sv.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 }; // viewport rows 10..14
    sv.ensureVisible(3, 1); // row 3 is above the viewport top (3 < 10)
    try testing.expectEqual(@as(u16, 3), sv.scroll_y); // snapped to bring row 3 to the top
}

test "ScrollViewer.ensureVisible: range below viewport — advances scroll_y minimally" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    sv.scroll_y = 0;
    sv.child_h = 30;
    sv.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 }; // viewport rows 0..4
    sv.ensureVisible(8, 1); // row 8 is below the viewport bottom (8+1=9 > 0+5=5)
    // Minimal advance: scroll_y = (8+1) - 5 = 4 → viewport rows 4..8, row 8 at the bottom.
    try testing.expectEqual(@as(u16, 4), sv.scroll_y);
}

test "ScrollViewer.ensureVisible: clamps so viewport never exceeds content" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    sv.child_h = 8;
    sv.child_w = 10;
    sv.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 }; // viewport h=5; max scroll = 8-5 = 3
    sv.ensureVisible(7, 1); // row 7: bottom = 8; scroll_y = 8-5 = 3 → clamped (child_h-vp_h=3)
    try testing.expectEqual(@as(u16, 3), sv.scroll_y); // at most child_h - vp_h
}
