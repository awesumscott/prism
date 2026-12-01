//! `SplitView` — two child controls separated by a draggable 1-cell divider (GridSplitter built in).
//!
//! **Orientation**:
//!   - `.horizontal` = children side-by-side, vertical divider bar (`│` / `|` on ascii7).
//!   - `.vertical`   = children stacked, horizontal divider bar (`─` / `-` on ascii7).
//!
//! **Ratio** (`ratio: f32` in [0, 1]) splits the available main-axis extent: `first` gets
//! `floor(ratio * (extent - 1))` cells, the 1-cell divider follows, `second` takes the rest.
//! Ratio is clamped to [min_ratio, 1 - min_ratio] (default 0.1) so neither pane vanishes.
//!
//! **Keys**: Left/Right (horizontal) or Up/Down (vertical) nudge the ratio by `step` (default 0.05)
//! and invalidate at `.arrange`.
//!
//! **Pointer drag**: its `on_pointer_event` takes a primary press on the divider (capture), follows the
//! pointer along the main axis through `setRatio` (clamped to `min_ratio`), and ends on the release.
//!
//! **Composite layout** — `widget = null`, both children always in `children()`.
//! **role = .group**. Divider is drawn with `theme.color(.border)`.

const std = @import("std");
const core = @import("../core/core.zig");
const KS = core.KeySentinel;
const pointer = @import("../input/pointer.zig");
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

pub const Orientation = @import("panels/stack_panel.zig").Orientation;

pub const SplitView = struct {
    control: Control,
    /// The first (left/top) child control.
    first: *Control,
    /// The second (right/bottom) child control.
    second: *Control,
    /// Split axis. `.horizontal` = side-by-side; `.vertical` = stacked.
    orientation: Orientation = .horizontal,
    /// Split position in [0, 1]: fraction of the main-axis space given to `first`
    /// (BEFORE subtracting the 1-cell divider). Clamped to [min_ratio, 1 - min_ratio].
    ratio: f32 = 0.5,
    /// Minimum fraction for each pane (clamped to keep them both visible).
    min_ratio: f32 = 0.1,
    /// Main-axis extent reserved for the divider/sash between the two panes, in layout units. The
    /// DEFAULT `1` is the 1-cell draggable divider (unchanged for every existing consumer). `0` makes the
    /// panes **adjacent** (no gap, no drawn divider, not draggable) — `first` gets `floor(ratio·extent)`,
    /// `second` the remainder — which a pixel-exact tiler wants (it matches a gapless binary split; the
    /// compositor's tiling-as-prism tree sets this). A themed pane gap is `divider > 1`.
    divider: u16 = 1,
    /// Keyboard nudge step per keypress (fraction of the [0, 1] range).
    step: f32 = 0.05,
    /// True while a pointer-drag of the divider is in progress.
    drag_active: bool = false,
    /// Cached child list — always both children.
    _children_buf: [2]*Control = undefined,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite layout; no direct native mapping
        .owner_draw = true,
    };

    pub fn init(first: *Control, second: *Control) SplitView {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_key = onKey,
                .on_pointer_event = onPointer,
            },
            .first = first,
            .second = second,
        };
    }

    /// Set the split ratio directly. Clamps to [min_ratio, 1 - min_ratio] and invalidates at
    /// `.arrange` (geometry changes; no measure cascade needed because the total size is fixed).
    pub fn setRatio(self: *SplitView, r: f32) void {
        const clamped = self.clampRatio(r);
        if (clamped == self.ratio) return;
        self.ratio = clamped;
        self.control.invalidate(.arrange);
    }

    /// The pointer on the divider (`Control.on_pointer_event`; `x`, `y` count from the split's own origin).
    /// A primary `down` on the sash (`divider` units wide on the main axis; a `divider == 0` split has an
    /// empty sash and is never draggable) takes capture and starts a drag. Each `move` then sets the ratio
    /// from the pointer's position along the main axis over the pool (extent less the divider), wherever the
    /// pointer is, through `setRatio`, which clamps to the minimum pane sizes; a relayout in between does not
    /// end it. The `up` (a synthetic one when the gesture was taken away) ends it.
    fn onPointer(c: *Control, ev: pointer.PointerEvent, caps: core.CapSet) bool {
        _ = caps; // a split ratio is view state, as its keys already are
        const self: *SplitView = @fieldParentPtr("control", c);
        const r = self.control.rect;
        switch (ev.phase) {
            .down => {
                if (ev.button != .primary) return false;
                if (ev.x < 0 or ev.y < 0 or ev.x >= r.w or ev.y >= r.h) return false;
                const ext = if (self.orientation == .horizontal) r.w else r.h;
                const first = firstExtent(ext, self.clampRatio(self.ratio), self.divider);
                const at: i32 = if (self.orientation == .horizontal) ev.x else ev.y;
                if (at < first or at >= @as(i32, first) + self.divider) return false;
                self.drag_active = true;
                return true;
            },
            .move => {
                if (!self.drag_active) return false;
                const ext = if (self.orientation == .horizontal) r.w else r.h;
                if (ext <= self.divider) return false;
                const pool: f32 = @floatFromInt(ext - self.divider);
                const at: i32 = if (self.orientation == .horizontal) ev.x else ev.y;
                const offset: f32 = @floatFromInt(std.math.clamp(at, 0, @as(i32, ext) - 1));
                self.setRatio(offset / pool);
                return true;
            },
            .up => {
                self.drag_active = false;
                return false;
            },
            .enter, .leave => return false,
        }
    }

    fn clampRatio(self: *const SplitView, r: f32) f32 {
        const lo = self.min_ratio;
        const hi = 1.0 - self.min_ratio;
        // Guard against degenerate min_ratio (>= 0.5 would invert the clamp).
        if (lo >= hi) return 0.5;
        return std.math.clamp(r, lo, hi);
    }

    // ── measure ─────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *SplitView = @fieldParentPtr("control", c);
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };

        switch (self.orientation) {
            .horizontal => {
                // Main axis = width; divider takes `self.divider` columns.
                const first_w = firstExtent(avail.w, self.clampRatio(self.ratio), self.divider);
                const second_w = secondExtent(avail.w, first_w, self.divider);
                const first_size = self.first.measure(.{ .w = first_w, .h = avail.h }, ctx);
                const second_size = self.second.measure(.{ .w = second_w, .h = avail.h }, ctx);
                return .{
                    .w = avail.w,
                    .h = @max(first_size.h, second_size.h),
                };
            },
            .vertical => {
                // Main axis = height; divider takes `self.divider` rows.
                const first_h = firstExtent(avail.h, self.clampRatio(self.ratio), self.divider);
                const second_h = secondExtent(avail.h, first_h, self.divider);
                const first_size = self.first.measure(.{ .w = avail.w, .h = first_h }, ctx);
                const second_size = self.second.measure(.{ .w = avail.w, .h = second_h }, ctx);
                return .{
                    .w = @max(first_size.w, second_size.w),
                    .h = avail.h,
                };
            },
        }
    }

    // ── arrange ──────────────────────────────────────────────────────────────────────────────────────

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *SplitView = @fieldParentPtr("control", c);

        switch (self.orientation) {
            .horizontal => {
                if (final.w == 0) {
                    self.first.arrange(.{ .x = final.x, .y = final.y, .w = 0, .h = final.h });
                    self.second.arrange(.{ .x = final.x, .y = final.y, .w = 0, .h = final.h });
                    return;
                }
                const first_w = firstExtent(final.w, self.clampRatio(self.ratio), self.divider);
                const second_w = secondExtent(final.w, first_w, self.divider);
                // divider occupies `self.divider` cells at x = final.x + first_w (drawn in render; 0 = none)
                self.first.arrange(.{
                    .x = final.x,
                    .y = final.y,
                    .w = first_w,
                    .h = final.h,
                });
                const second_x = final.x +| first_w +| self.divider; // skip the divider cells
                self.second.arrange(.{
                    .x = second_x,
                    .y = final.y,
                    .w = second_w,
                    .h = final.h,
                });
            },
            .vertical => {
                if (final.h == 0) {
                    self.first.arrange(.{ .x = final.x, .y = final.y, .w = final.w, .h = 0 });
                    self.second.arrange(.{ .x = final.x, .y = final.y, .w = final.w, .h = 0 });
                    return;
                }
                const first_h = firstExtent(final.h, self.clampRatio(self.ratio), self.divider);
                const second_h = secondExtent(final.h, first_h, self.divider);
                self.first.arrange(.{
                    .x = final.x,
                    .y = final.y,
                    .w = final.w,
                    .h = first_h,
                });
                const second_y = final.y +| first_h +| self.divider; // skip the divider rows
                self.second.arrange(.{
                    .x = final.x,
                    .y = second_y,
                    .w = final.w,
                    .h = second_h,
                });
            },
        }
    }

    // ── render ───────────────────────────────────────────────────────────────────────────────────────

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const SplitView = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;

        const border_col = s.theme.color(.border);
        const tier = glyphs.current();

        switch (self.orientation) {
            .horizontal => {
                // Vertical divider bar: `self.divider` columns, full height (none when divider == 0).
                const first_w = firstExtent(r.w, self.clampRatio(self.ratio), self.divider);
                const div_x = r.x +| first_w;
                if (self.divider > 0 and div_x < r.x +| r.w) {
                    const glyph: []const u8 = switch (tier) {
                        .ascii7 => "|",
                        .cp437, .unicode => "\xe2\x94\x82", // U+2502 │
                    };
                    var y = r.y;
                    const y_end = r.y +| r.h;
                    while (y < y_end) : (y += 1) {
                        _ = render.drawText(s, div_x, y, div_x + 1, glyph, border_col);
                    }
                }
            },
            .vertical => {
                // Horizontal divider bar: `self.divider` rows, full width (none when divider == 0).
                const first_h = firstExtent(r.h, self.clampRatio(self.ratio), self.divider);
                const div_y = r.y +| first_h;
                if (self.divider > 0 and div_y < r.y +| r.h) {
                    const glyph: []const u8 = switch (tier) {
                        .ascii7 => "-",
                        .cp437, .unicode => "\xe2\x94\x80", // U+2500 ─
                    };
                    var x = r.x;
                    const x_end = r.x +| r.w;
                    while (x < x_end) : (x += 1) {
                        _ = render.drawText(s, x, div_y, x + 1, glyph, border_col);
                    }
                }
            },
        }

        // Render both children (their rects have already been arranged by arrangeFn).
        self.first.render(s);
        self.second.render(s);
    }

    // ── children ─────────────────────────────────────────────────────────────────────────────────────

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const SplitView = @fieldParentPtr("control", c);
        const m: *SplitView = @constCast(self);
        m._children_buf[0] = self.first;
        m._children_buf[1] = self.second;
        return m._children_buf[0..2];
    }

    /// Pixel-paint vtable body (Projection 2) — draws the divider SASH only: a raised beveled grip at the
    /// split position (a wider, 3-D grip than the 1-cell cell divider). The two child panes are descended by
    /// the dispatcher, not painted here.
    ///
    /// CHILD DESCENT: this paints ONLY the sash, NOT `first`/`second` (the pixel dispatcher owns child
    /// descent). The cell `render` descends both children itself; the pixel dispatcher (`paintNode`) now
    /// recurses for a mixed native/cell subtree — after the sash paints, each pane paints native or
    /// cell-rasterizes at its arranged rect, clipped to its half.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const SplitView = @fieldParentPtr("control", c);
        // cell-only / opt-out / zero-area ⇒ CellAdapter fallback owns it. Body works in `rect` directly.
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;

        // The sash is a raised bevel: lit top/left, shadow bottom/right (a 3-D grip). Width = a few px around
        // the divider line so it reads as a draggable handle (the cell divider is 1 cell; pixel gives a grip).
        const bv = painter.bevelPairPx(theme, .raised); // lit from bevel_light, shadow calculated
        const edge_tl = bv.light;
        const edge_br = bv.dark;
        const face = painter.resolveColor(theme.color(.border), false);
        const grip = @max(@as(u32, m.bevel_width) *| 2, 4); // sash thickness in px
        if (self.divider == 0) return; // adjacent panes (gapless tiler): no sash to paint

        switch (self.orientation) {
            .horizontal => {
                // Vertical sash: a grip-wide column, full height, centered on the divider line.
                const first_w = firstExtent(rect.w, self.clampRatio(self.ratio), self.divider);
                const div_x = @as(u32, rect.x) +| @as(u32, first_w);
                const sash = PixelRect{ .x = div_x, .y = rect.y, .w = grip, .h = rect.h };
                painter.fillRect(sash, face);
                painter.bevelFrame(sash, edge_tl, edge_br, m.bevel_width);
            },
            .vertical => {
                // Horizontal sash: a grip-tall row, full width, centered on the divider line.
                const first_h = firstExtent(rect.h, self.clampRatio(self.ratio), self.divider);
                const div_y = @as(u32, rect.y) +| @as(u32, first_h);
                const sash = PixelRect{ .x = rect.x, .y = div_y, .w = rect.w, .h = grip };
                painter.fillRect(sash, face);
                painter.bevelFrame(sash, edge_tl, edge_br, m.bevel_width);
            },
        }
    }

    // ── keyboard ─────────────────────────────────────────────────────────────────────────────────────

    fn onKey(c: *Control, key: u21) bool {
        const self: *SplitView = @fieldParentPtr("control", c);
        switch (self.orientation) {
            .horizontal => switch (key) {
                KS.left => {
                    self.setRatio(self.ratio - self.step);
                    return true;
                }, // Left
                KS.right => {
                    self.setRatio(self.ratio + self.step);
                    return true;
                }, // Right
                else => {},
            },
            .vertical => switch (key) {
                KS.up => {
                    self.setRatio(self.ratio - self.step);
                    return true;
                }, // Up: the divider moves up
                KS.down => {
                    self.setRatio(self.ratio + self.step);
                    return true;
                }, // Down: the divider moves down
                else => {},
            },
        }
        return false;
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────────────

    /// The cells given to `first` along the main axis, given total `extent`, clamped `ratio`, and the
    /// `divider` width reserved between the panes. At least 0; at most `extent - divider`.
    fn firstExtent(extent: u16, ratio: f32, divider: u16) u16 {
        if (extent == 0) return 0;
        // Reserve `divider` cells for the sash (0 = adjacent panes); distribute the rest by ratio.
        const pool: u16 = extent -| divider;
        const raw: u16 = @intFromFloat(@floor(ratio * @as(f32, @floatFromInt(pool))));
        return @min(raw, pool);
    }

    /// The cells given to `second`: everything after `first` and the `divider`-wide sash.
    fn secondExtent(extent: u16, first: u16, divider: u16) u16 {
        // extent = first + divider + second  →  second = extent - first - divider
        if (extent <= first +| divider) return 0;
        return extent - first - divider;
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;

fn pEvent(sv: *SplitView, phase: pointer.Phase, x: i32, y: i32) bool {
    return sv.control.on_pointer_event.?(&sv.control, .{ .phase = phase, .x = x, .y = y }, .{});
}
fn pDown(sv: *SplitView, x: i32, y: i32) bool {
    return pEvent(sv, .down, x, y);
}
fn pMove(sv: *SplitView, x: i32, y: i32) void {
    _ = pEvent(sv, .move, x, y);
}
fn pUp(sv: *SplitView) void {
    _ = pEvent(sv, .up, 0, 0);
}

// ── ratio split geometry ─────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal): ratio=0.5 in 20 cols → first=9, divider=1, second=10" {
    var a = TextBlock.init("left");
    var b = TextBlock.init("right");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // first gets floor(0.5 * 19) = 9
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 9), a.control.rect.w);
    // second starts at 9 + 1 (divider) = 10, gets 20 - 9 - 1 = 10
    try testing.expectEqual(@as(u16, 10), b.control.rect.x);
    try testing.expectEqual(@as(u16, 10), b.control.rect.w);
}

test "SplitView(horizontal): divider=0 → ADJACENT panes, no gap (the gapless-tiler case)" {
    // divider=0 pools the whole extent: first = floor(0.5*20) = 10, second = 20 - 10 - 0 = 10, second at
    // x = 10 (no divider skipped). The two panes are edge-to-edge and cover the full width — exactly a
    // gapless binary split (what the compositor's tiling-as-prism tree wants).
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    sv.divider = 0;
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 10), a.control.rect.w);
    try testing.expectEqual(@as(u16, 10), b.control.rect.x); // adjacent — no divider cell skipped
    try testing.expectEqual(@as(u16, 10), b.control.rect.w);
    // Full coverage, no gap: first.x .. second.x+second.w spans the whole 20.
    try testing.expectEqual(@as(u16, 20), b.control.rect.x + b.control.rect.w);
    // A divider=0 split is not draggable (empty sash range).
    try testing.expect(!pDown(&sv, 10, 2));
}

test "SplitView(horizontal): divider=2 → a 2-cell gap between panes" {
    // pool = 20 - 2 = 18; first = floor(0.5*18) = 9; second = 20 - 9 - 2 = 9; second at x = 9 + 2 = 11.
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    sv.divider = 2;
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 9), a.control.rect.w);
    try testing.expectEqual(@as(u16, 11), b.control.rect.x); // 9 + 2-cell divider
    try testing.expectEqual(@as(u16, 9), b.control.rect.w);
    // The wider sash is draggable across its whole 2-cell span (x=9 and x=10), not off it (x=8, x=11).
    try testing.expect(pDown(&sv, 9, 2));
    pUp(&sv);
    try testing.expect(pDown(&sv, 10, 2));
    pUp(&sv);
    try testing.expect(!pDown(&sv, 8, 2));
    try testing.expect(!pDown(&sv, 11, 2));
}

test "SplitView(horizontal): ratio=0.0 → clamped to min_ratio=0.1" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.0; // will be clamped to min_ratio=0.1
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // clamped ratio = 0.1 → first = floor(0.1 * 19) = 1
    try testing.expectEqual(@as(u16, 1), a.control.rect.w);
    // second starts at 2
    try testing.expectEqual(@as(u16, 2), b.control.rect.x);
}

test "SplitView(vertical): ratio=0.5 in 10 rows → first=4, divider=1, second=5" {
    var a = TextBlock.init("top");
    var b = TextBlock.init("bottom");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // pool = 9; first = floor(0.5 * 9) = 4
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    try testing.expectEqual(@as(u16, 4), a.control.rect.h);
    // second starts at 4 + 1 = 5, gets 10 - 4 - 1 = 5
    try testing.expectEqual(@as(u16, 5), b.control.rect.y);
    try testing.expectEqual(@as(u16, 5), b.control.rect.h);
}

test "SplitView(vertical): ratio=1.0 clamped to 1-min_ratio → second still visible" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 1.0; // clamped to 0.9
    _ = sv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    // second must have h > 0
    try testing.expect(b.control.rect.h > 0);
}

// ── divider position ─────────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal): divider column = first.w; second starts after divider" {
    var a = TextBlock.init("L");
    var b = TextBlock.init("R");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.25; // pool=19, floor(0.25*19)=4
    _ = sv.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    try testing.expectEqual(@as(u16, 4), a.control.rect.w);
    try testing.expectEqual(@as(u16, 5), b.control.rect.x); // 4 + 1 divider
}

test "SplitView: children() always returns both children" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    const ch = sv.control.vtable.children(&sv.control);
    try testing.expectEqual(@as(usize, 2), ch.len);
    try testing.expectEqual(&a.control, ch[0]);
    try testing.expectEqual(&b.control, ch[1]);
}

// ── keyboard nudge ───────────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal): Left/Right nudge ratio by step" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    sv.step = 0.1;
    try testing.expect(sv.control.on_key.?(&sv.control, KS.right)); // Right → 0.6
    try testing.expectApproxEqAbs(@as(f32, 0.6), sv.ratio, 1e-5);
    try testing.expect(sv.control.on_key.?(&sv.control, KS.left)); // Left → 0.5
    try testing.expectApproxEqAbs(@as(f32, 0.5), sv.ratio, 1e-5);
}

test "SplitView(horizontal): Up/Down are NOT consumed" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    try testing.expect(!sv.control.on_key.?(&sv.control, KS.up)); // Up — not consumed
    try testing.expect(!sv.control.on_key.?(&sv.control, KS.down)); // Down — not consumed
}

test "SplitView(vertical): Up/Down nudge ratio by step" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5;
    sv.step = 0.1;
    try testing.expect(sv.control.on_key.?(&sv.control, KS.down)); // Down → 0.6
    try testing.expectApproxEqAbs(@as(f32, 0.6), sv.ratio, 1e-5);
    try testing.expect(sv.control.on_key.?(&sv.control, KS.up)); // Up → 0.5
    try testing.expectApproxEqAbs(@as(f32, 0.5), sv.ratio, 1e-5);
}

test "SplitView(vertical): Left/Right are NOT consumed" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    try testing.expect(!sv.control.on_key.?(&sv.control, KS.left)); // Left — not consumed
    try testing.expect(!sv.control.on_key.?(&sv.control, KS.right)); // Right — not consumed
}

test "SplitView: keyboard nudge clamps ratio at min_ratio" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.15;
    sv.step = 0.1;
    // Left nudge: 0.15 - 0.1 = 0.05 → clamped to min_ratio=0.1
    _ = sv.control.on_key.?(&sv.control, KS.left);
    try testing.expectApproxEqAbs(@as(f32, 0.1), sv.ratio, 1e-5);
}

// ── render ───────────────────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal, ascii7): divider column renders '|' in border color" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = TextBlock.init("L");
    var b = TextBlock.init("R");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5; // pool=9, first=4 → divider at x=4
    _ = sv.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);

    const border_col = s.theme.color(.border);
    // Divider at x=4, all rows
    var row: u16 = 0;
    while (row < 3) : (row += 1) {
        try testing.expectEqualStrings("|", s.at(4, row).glyph());
        try testing.expectEqual(border_col, s.at(4, row).fg);
    }
    // Children rendered in their panes
    try testing.expectEqualStrings("L", s.at(0, 0).glyph());
    try testing.expectEqualStrings("R", s.at(5, 0).glyph());
}

test "SplitView(vertical, ascii7): divider row renders '-' in border color" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var a = TextBlock.init("T");
    var b = TextBlock.init("B");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5; // pool=5, first=2 → divider at y=2
    _ = sv.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    var s = try Surface.init(testing.allocator, 10, 6);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);

    const border_col = s.theme.color(.border);
    // Divider at y=2, all columns
    var col: u16 = 0;
    while (col < 10) : (col += 1) {
        try testing.expectEqualStrings("-", s.at(col, 2).glyph());
        try testing.expectEqual(border_col, s.at(col, 2).fg);
    }
    try testing.expectEqualStrings("T", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(0, 3).glyph());
}

test "SplitView(unicode): horizontal divider uses U+2502 │" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // U+2502 │ at divider column (4 for pool=9, ratio=0.5, floor=4)
    try testing.expectEqualStrings("\xe2\x94\x82", s.at(4, 0).glyph());
}

test "SplitView(unicode): vertical divider uses U+2500 ─" {
    const saved = glyphs.mode;
    glyphs.force(.unicode);
    defer glyphs.mode = saved;

    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    var s = try Surface.init(testing.allocator, 10, 6);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // U+2500 ─ at divider row (floor(0.5*5)=2)
    try testing.expectEqualStrings("\xe2\x94\x80", s.at(0, 2).glyph());
}

// ── role / focus / widget ────────────────────────────────────────────────────────────────────────

test "SplitView: role=.group, on_key set, no native widget" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    const sv = SplitView.init(&a.control, &b.control);
    try testing.expectEqual(core.Role.group, sv.control.role);
    try testing.expect(sv.control.on_key != null);
    try testing.expect(sv.control.vtable.widget == null);
}

// ── w==0 / h==0 guard ────────────────────────────────────────────────────────────────────────────

test "SplitView: zero available size → zero measure, no crash" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    const d = sv.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    // Both children get zero size, no crash.
    try testing.expectEqual(@as(u16, 0), a.control.rect.w);
    try testing.expectEqual(@as(u16, 0), b.control.rect.w);
}

// ── setRatio API ─────────────────────────────────────────────────────────────────────────────────

test "SplitView: setRatio clamps and marks needs_arrange" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.control.needs_arrange = false;
    sv.setRatio(2.0); // clamped to 0.9
    try testing.expectApproxEqAbs(@as(f32, 0.9), sv.ratio, 1e-5);
    try testing.expect(sv.control.needs_arrange);
}

test "SplitView: setRatio with same value → no invalidation" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    sv.control.needs_arrange = false;
    sv.setRatio(0.5);
    try testing.expect(!sv.control.needs_arrange);
}

// ── pointer drag ─────────────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal): pointer-down on divider enters drag, updates ratio on move" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5; // pool=19, first=floor(0.5*19)=9, divider at x=9
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // Divider is at absolute x=9. Down on it.
    try testing.expect(pDown(&sv, 9, 2));
    try testing.expect(sv.drag_active);
    // Move to x=4: ratio = 4/19 ≈ 0.21 → clamped to min_ratio 0.1 if below, but 0.21 > 0.1.
    pMove(&sv, 4, 2);
    const expected_ratio = 4.0 / 19.0;
    try testing.expectApproxEqAbs(expected_ratio, sv.ratio, 1e-4);
    // Up ends drag.
    pUp(&sv);
    try testing.expect(!sv.drag_active);
}

test "SplitView(vertical): pointer-down on divider enters drag, updates ratio on move" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5; // pool=9 (10 rows), first=floor(0.5*9)=4, divider at y=4
    _ = sv.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expect(pDown(&sv, 5, 4));
    try testing.expect(sv.drag_active);
    pMove(&sv, 5, 2); // ratio = 2/9 ≈ 0.222
    try testing.expectApproxEqAbs(2.0 / 9.0, sv.ratio, 1e-4);
    pUp(&sv);
    try testing.expect(!sv.drag_active);
}

test "SplitView: pointer-down off the divider does NOT start drag" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5; // divider at x=9 in a 20-wide layout
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // Down in the first pane (x=3, not the divider at x=9).
    try testing.expect(!pDown(&sv, 3, 2));
    try testing.expect(!sv.drag_active);
    // Down in the second pane (x=14).
    try testing.expect(!pDown(&sv, 14, 2));
    try testing.expect(!sv.drag_active);
}

test "SplitView: drag clamps ratio to min/max pane sizes" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    sv.min_ratio = 0.2;
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    // Manually enter drag (as if a press had landed on the divider).
    sv.drag_active = true;
    // Move to x=0: raw ratio=0/19=0 → clamped to min_ratio=0.2.
    pMove(&sv, 0, 2);
    try testing.expectApproxEqAbs(@as(f32, 0.2), sv.ratio, 1e-5);
    // Move to x=19 (far right): raw ratio=19/19=1.0 → clamped to 1-min_ratio=0.8.
    pMove(&sv, 19, 2);
    try testing.expectApproxEqAbs(@as(f32, 0.8), sv.ratio, 1e-5);
}

test "SplitView: pointerMove while NOT dragging is a no-op" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    pMove(&sv, 3, 2); // no drag_active → no change
    try testing.expectApproxEqAbs(@as(f32, 0.5), sv.ratio, 1e-5);
}

// ── both children arranged ────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal): both children have correct widths and x positions" {
    var a = TextBlock.init("aaaa");
    var b = TextBlock.init("bbbb");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.4; // pool=19, floor(0.4*19)=7
    _ = sv.control.measure(.{ .w = 20, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 2 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x);
    try testing.expectEqual(@as(u16, 7), a.control.rect.w);
    try testing.expectEqual(@as(u16, 8), b.control.rect.x); // 7 + 1 divider
    try testing.expectEqual(@as(u16, 12), b.control.rect.w); // 20 - 7 - 1
}

test "SplitView(vertical): both children at correct y positions with correct heights" {
    var a = TextBlock.init("top");
    var b = TextBlock.init("bot");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.3; // pool=9, floor(0.3*9)=2
    _ = sv.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.y);
    // floor(0.3 * 9) = 2
    try testing.expectEqual(@as(u16, 2), a.control.rect.h);
    try testing.expectEqual(@as(u16, 3), b.control.rect.y); // 2 + 1 divider
    try testing.expectEqual(@as(u16, 7), b.control.rect.h); // 10 - 2 - 1
}

// ── S6: native pixel paint — the beveled divider sash (rendering Projection 2) ──────────────────────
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
    .border = .magenta,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color) Rgba {
    return palette[paletteIndex(col, false)];
}
fn paintSplitNative(sv: *SplitView, ps: *PixelSurface, w: u16, h: u16) void {
    sv.control.native_paint = true;
    sv.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    sv.control.paint(&painter, sv.control.rect, &native_test_theme);
}

test "SplitView native paint(horizontal): a beveled SASH is drawn at the divider (the defining feature)" {
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    var ps = try PixelSurface.init(testing.allocator, 40, 24);
    defer ps.deinit(testing.allocator);
    paintSplitNative(&sv, &ps, 40, 24);
    // ratio 0.5 over 40px: firstExtent(40, 0.5) = floor(0.5*39) = 19 ⇒ sash starts at x=19.
    const div_x: u32 = 19;
    const grip: u32 = 4; // @max(bevel_width*2, 4) at default bevel_width=2
    // The sash is a raised bevel grip: lit (cyan) on its left edge, shadow (red) on its right edge.
    try testing.expectEqual(rgbaOf(.cyan), ps.get(div_x, 12)); // sash left edge = lit bevel
    try testing.expectEqual(pixel_surface.shade(rgbaOf(.cyan), pixel_surface.bevel_shadow_pct), ps.get(div_x + grip - 1, 12)); // sash right edge = calculated shadow
    // Off the sash (well to the left) nothing is painted ⇒ zero.
    try testing.expectEqual(@as(Rgba, 0), ps.get(2, 12));
}

test "SplitView native paint(vertical): a horizontal sash row is drawn at the divider" {
    var a = TextBlock.init("t");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5;
    var ps = try PixelSurface.init(testing.allocator, 24, 40);
    defer ps.deinit(testing.allocator);
    paintSplitNative(&sv, &ps, 24, 40);
    const div_y: u32 = 19; // firstExtent(40, 0.5) = 19
    const grip: u32 = 4;
    try testing.expectEqual(rgbaOf(.cyan), ps.get(12, div_y)); // sash top edge = lit bevel
    try testing.expectEqual(pixel_surface.shade(rgbaOf(.cyan), pixel_surface.bevel_shadow_pct), ps.get(12, div_y + grip - 1)); // sash bottom edge = calculated shadow
    try testing.expectEqual(@as(Rgba, 0), ps.get(12, 2)); // off the sash ⇒ unpainted
}

test "SplitView native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    var ps = try PixelSurface.init(testing.allocator, 40, 24);
    defer ps.deinit(testing.allocator);
    sv.control.native_paint = true;
    sv.control.rect = .{ .x = 0, .y = 0, .w = 40, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .magenta,
        .bevel_light = .white,
        .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!sv.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 40, .h = 24 });
    sv.control.paint(&painter, sv.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "SplitView native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    glyphs.force(.unicode);
    defer glyphs.mode = .auto;
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 20, .h = 4 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 4 });
    var s = try Surface.init(testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // firstExtent(20, 0.5) = floor(0.5*19) = 9 ⇒ divider at x=9, drawn as U+2502 in the border token.
    try testing.expect(std.mem.eql(u8, s.at(9, 0).glyph(), "\xe2\x94\x82")); // divider unchanged (cell)
    try testing.expectEqual(core.default_theme.color(.border), s.at(9, 0).fg); // inks the default border token
}

test "SplitView pointer: a drag from the divider through the router changes the ratio, clamps at both ends and survives relayouts" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5; // pool 19, first 9, divider at x = 9
    _ = sv.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var router = pointer.PointerRouter{};
    const scene = pointer.Scene{ .root = &sv.control };
    try testing.expect(!router.input(scene, .{ .down = .{ .x = 3, .y = 2 } }).captured); // a pane, not the sash
    _ = router.input(scene, .{ .up = .{ .x = 3, .y = 2 } });
    const down = router.input(scene, .{ .down = .{ .x = 9, .y = 2 } });
    try testing.expect(down.consumed and down.captured and sv.drag_active);
    _ = router.input(scene, .{ .move = .{ .x = 4, .y = 2 } });
    try testing.expectApproxEqAbs(@as(f32, 4.0 / 19.0), sv.ratio, 1e-4);
    // The ratio change relays out; the capture and the drag stay.
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    _ = router.input(scene, .{ .move = .{ .x = 12, .y = 2 } });
    try testing.expectApproxEqAbs(@as(f32, 12.0 / 19.0), sv.ratio, 1e-4);
    _ = router.input(scene, .{ .move = .{ .x = -8, .y = 2 } });
    try testing.expectApproxEqAbs(@as(f32, 0.1), sv.ratio, 1e-5); // min_ratio
    _ = router.input(scene, .{ .move = .{ .x = 70, .y = 2 } });
    try testing.expectApproxEqAbs(@as(f32, 0.9), sv.ratio, 1e-5); // 1 - min_ratio
    _ = router.input(scene, .{ .up = .{ .x = 70, .y = 2 } });
    try testing.expect(!sv.drag_active);
    // A taken-away gesture (a synthetic up) ends the drag too.
    _ = router.input(scene, .{ .down = .{ .x = 17, .y = 2 } });
    try testing.expect(sv.drag_active);
    router.release(scene);
    try testing.expect(!sv.drag_active);
}
