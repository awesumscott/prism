//! `SplitView` — two child controls separated by a draggable 1-cell divider (GridSplitter built in).
//!
//! **Orientation**:
//!   - `.horizontal` = children side-by-side, vertical divider bar (`│` / `|` on ascii7).
//!   - `.vertical`   = children stacked, horizontal divider bar (`─` / `-` on ascii7).
//!
//! **Ratio** (`ratio: f32` in [0, 1]) splits the available main-axis extent: `first` gets
//! `floor(ratio * pool)` units where `pool = extent - divider * sash_px` (a cell divider is 1 unit; a pixel host's sash is
//! `sash_px` wide), the divider follows, `second` takes the rest.
//! Ratio is clamped to [min_ratio, 1 - min_ratio] (default 0.1) so neither pane vanishes.
//!
//! **Minimum pane** (`min_pane`, layout units, default 0 = none) is a second floor under each pane, scaled by the
//! projection's unit on the main axis like `Grid.Track.fixed`, so a 3-row list keeps 3 rows on a short window whatever
//! the ratio says. `arrange`, `measure`, the pixel paint, a drag and the keys all resolve through the one `geometry`;
//! when the extent cannot honor both floors the panes split evenly.
//!
//! **Native projection** (win32): the control maps to no widget but is not an island either; both children are
//! realized as whatever they are, and `sash` (the `VTable.sash` seam) hands the backend the divider strip, which the
//! backend hosts as a small child window. That window's pointer and arrow keys are forwarded to `on_pointer_event` /
//! `onKeystroke` below, so the drag arithmetic is this module's. The strip is `divider * LayoutContext.sash_px` pixels
//! thick there (the OS sash is wider than a one-cell bar). `layoutContextNative` sets `sash_px` to `layout.sashGripPx`, so the
//! software-pixel gap, hit zone and painted grip are all that strip.
//!
//! **Keys**: Left/Right (horizontal) or Up/Down (vertical) nudge the ratio by `step` (default 0.05), or move the
//! divider exactly `step_cells` layout units when that is set, and invalidate at `.measure` (the children are
//! measured against their share, so a ratio change is a measure change). A key (and a drag) is a no-op while the split
//! has no pool or is too short for both `min_pane` floors: the stored ratio is left untouched for when it grows back.
//!
//! **Pointer drag**: its `on_pointer_event` takes a primary press on the divider (capture), follows the
//! pointer along the main axis through `setRatio` (clamped to `min_ratio`), and ends on the release.
//!
//! **Composite layout** — `widget = null`, both children always in `children()`.
//! **role = .group**. Divider is drawn with `theme.color(.border)`.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const pointer = @import("../input/pointer.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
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
    /// Minimum fraction for each pane (clamped to keep them both visible). Set through `setMinRatio`, which keeps it
    /// in [0, 0.5]: a negative or NaN value would reach `geometry`'s float-to-int and the clamp's assert.
    _min_ratio: f32 = 0.1,
    /// Minimum size of each pane along the main axis, in layout units (scaled by the projection's `unit_w` /
    /// `unit_h` like `Grid.Track.fixed`; one cell on the cell projection). `0` = no floor beyond `min_ratio`; the
    /// stricter of the two wins.
    min_pane: u16 = 0,
    /// Main-axis extent reserved for the divider/sash between the two panes, in layout units. The
    /// DEFAULT `1` is the 1-cell draggable divider (unchanged for every existing consumer). `0` makes the
    /// panes **adjacent** (no gap, no drawn divider, not draggable) — `first` gets `floor(ratio·extent)`,
    /// `second` the remainder — which a pixel-exact tiler wants (it matches a gapless binary split; the
    /// compositor's tiling-as-prism tree sets this). A themed pane gap is `divider > 1`.
    divider: u16 = 1,
    /// Keyboard nudge step per keypress (fraction of the [0, 1] range).
    step: f32 = 0.05,
    /// When nonzero, a key moves the divider by exactly this many layout units (cells on the cell projection)
    /// instead of `step` of the ratio, once laid out. `0` = use `step`.
    step_cells: u16 = 0,
    /// True while a pointer-drag of the divider is in progress.
    drag_active: bool = false,
    /// Where on the sash a drag took hold, from its leading edge, so a wide sash does not jump to the pointer.
    _grab: u16 = 0,
    /// Main-axis size of one layout unit and the thickness of one divider unit, in this projection's measure units,
    /// as of the last `measure` (`arrange` and the pointer have no context of their own). Cell defaults.
    _unit: u16 = 1,
    _sash_px: u16 = 1,
    /// Cached child list — always both children.
    _children_buf: [2]*Control = undefined,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        // widget = null — composite layout. NOT owner_draw: on the native projection both children are realized as
        // themselves (an island would rasterize native children into a bitmap) and the divider is the `sash` strip.
        .sash = sashFn,
    };

    pub fn init(first: *Control, second: *Control) SplitView {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_keystroke = onKeystroke,
                .on_pointer_event = onPointer,
            },
            .first = first,
            .second = second,
        };
    }

    /// Set the minimum pane fraction, held to [0, 0.5] (NaN reads as 0.5, an even split). Re-clamps the stored ratio.
    pub fn setMinRatio(self: *SplitView, r: f32) void {
        self._min_ratio = if (std.math.isNan(r)) 0.5 else std.math.clamp(r, 0.0, 0.5);
        self.ratio = self.clampRatio(self.ratio);
        self.control.invalidate(.measure);
    }

    pub fn minRatio(self: *const SplitView) f32 {
        return self._min_ratio;
    }

    /// Set the split ratio directly. Clamps to [min_ratio, 1 - min_ratio] and, once laid out, to the minimum pane
    /// sizes at the current extent (so a key past the floor is not a dead press), then invalidates at `.measure`:
    /// `measureFn` measures each child against its own share, so a new ratio is a new avail for both children, and a
    /// persistent scheduler (one `FrameGate` for the whole run) would otherwise arrange them from the old measures.
    /// `.measure` also marks the spine arrange-dirty, so the one call covers both passes.
    pub fn setRatio(self: *SplitView, r: f32) void {
        const clamped = self.clampRatioFor(r, self.mainExtent(self.control.rect));
        if (clamped == self.ratio) return;
        self.ratio = clamped;
        self.control.invalidate(.measure);
    }

    /// The divider strip in the control's own coordinate space (`Control.rect`'s): empty for a `divider == 0` split.
    /// The native backend hosts a window here.
    pub fn sashRect(self: *const SplitView) Rect {
        return self.sashAt(self.control.rect);
    }

    /// The divider strip of a split arranged at `r`.
    fn sashAt(self: *const SplitView, r: Rect) Rect {
        const g = self.geometry(self.mainExtent(r));
        if (g.divider == 0) return .{ .x = r.x, .y = r.y };
        return switch (self.orientation) {
            .horizontal => .{ .x = r.x +| g.first, .y = r.y, .w = g.divider, .h = r.h },
            .vertical => .{ .x = r.x, .y = r.y +| g.first, .w = r.w, .h = g.divider },
        };
    }

    fn sashFn(c: *const Control) core.Sash {
        const self: *const SplitView = @fieldParentPtr("control", c);
        return .{ .rect = self.sashRect(), .vertical_bar = self.orientation == .horizontal };
    }

    /// The pointer on the divider (`Control.on_pointer_event`; `x`, `y` count from the split's own origin).
    /// A primary `down` on the sash (the divider's width on the main axis; a `divider == 0` split has an
    /// empty sash and is never draggable) takes capture and starts a drag. Each `move` then puts the sash's
    /// leading edge under the pointer (less where on the sash it was grabbed) over the pool (extent less the
    /// divider), wherever the pointer is, through `setRatio`, which clamps to the minimum pane sizes; a relayout
    /// in between does not end it. The `up` (a synthetic one when the gesture was taken away) ends it.
    fn onPointer(c: *Control, ev: pointer.PointerEvent, caps: core.CapSet) bool {
        _ = caps; // a split ratio is view state, as its keys already are
        const self: *SplitView = @fieldParentPtr("control", c);
        const r = self.control.rect;
        const ext = self.mainExtent(r);
        switch (ev.phase) {
            .down => {
                if (ev.button != .primary) return false;
                if (ev.x < 0 or ev.y < 0 or ev.x >= r.w or ev.y >= r.h) return false;
                const g = self.geometry(ext);
                const at: i32 = if (self.orientation == .horizontal) ev.x else ev.y;
                if (at < g.first or at >= @as(i32, g.first) + g.divider) return false;
                self._grab = @intCast(at - g.first);
                self.drag_active = true;
                return true;
            },
            .move => {
                if (!self.drag_active) return false;
                const g = self.geometry(ext);
                const at: i32 = if (self.orientation == .horizontal) ev.x else ev.y;
                if (self.noRoom(g)) return true; // the drag is still ours, but it cannot move anything
                self.setRatio(dragRatio(at, self._grab, ext, g.divider));
                return true;
            },
            .up => {
                self.drag_active = false;
                return false;
            },
            .enter, .leave => return false,
        }
    }

    /// The ratio that puts the sash's leading edge under the pointer at `at` (main-axis offset from the split's
    /// origin) having grabbed it `grab` in. Unclamped: `setRatio` clamps. The pool is the extent less the divider.
    fn dragRatio(at: i32, grab: u16, extent: u16, divider: u16) f32 {
        const pool: f32 = @floatFromInt(extent -| divider);
        if (pool <= 0) return 0.5;
        const edge: i32 = std.math.clamp(at - @as(i32, grab), 0, @as(i32, extent) - 1);
        return @as(f32, @floatFromInt(edge)) / pool;
    }

    fn mainExtent(self: *const SplitView, r: Rect) u16 {
        return if (self.orientation == .horizontal) r.w else r.h;
    }

    /// The resolved main-axis split of `extent`. THE one place the ratio, the ratio floor, the pane floor and the
    /// divider thickness meet; `measure`, `arrange`, `render`, the pixel paint, the sash and the pointer all read it.
    const Geometry = struct { first: u16, divider: u16, second: u16 };

    fn geometry(self: *const SplitView, extent: u16) Geometry {
        if (extent == 0) return .{ .first = 0, .divider = 0, .second = 0 };
        const div: u16 = if (self.divider == 0) 0 else @min(self.divider *| self._sash_px, extent);
        const pool: u16 = extent - div;
        const lo = self.min_pane *| self._unit;
        // The epsilon keeps a ratio that was derived FROM a cell count (a drag, a floor) from flooring one cell short on float error.
        const raw: u16 = @min(@as(u16, @intFromFloat(@floor(self.clampRatio(self.ratio) * @as(f32, @floatFromInt(pool)) + 1e-3))), pool);
        // One position only (see `pinned`): an even split. Otherwise the ratio, held to the pane floor.
        const first: u16 = if (self.pinned(pool)) pool / 2 else std.math.clamp(raw, lo, pool - lo);
        return .{ .first = first, .divider = div, .second = pool - first };
    }

    /// True when a pool of `pool` cells leaves the divider ONE possible position, so `ratio` has no say: no pool, a pool
    /// too short for both pane floors (an even split; the floor is a promise to both panes), a pool of exactly twice the
    /// floor (the floors meet), or a `min_ratio` >= 0.5 (the ratio clamp's own range is empty). THE shared test:
    /// `geometry`, `clampRatioFor` and `noRoom` all read it, so what a user can move and what is shown cannot drift apart.
    fn pinned(self: *const SplitView, pool: u32) bool {
        return pool == 0 or self._min_ratio >= 1.0 - self._min_ratio or @as(u32, self.min_pane *| self._unit) * 2 >= pool;
    }

    fn clampRatio(self: *const SplitView, r: f32) f32 {
        if (std.math.isNan(r)) return 0.5;
        const lo = self._min_ratio;
        const hi = 1.0 - self._min_ratio;
        // Guard against degenerate min_ratio (>= 0.5 would invert the clamp).
        if (lo >= hi) return 0.5;
        return std.math.clamp(r, lo, hi);
    }

    /// `clampRatio` plus the pane floor at `extent` (0 = not laid out yet: the ratio floor alone).
    fn clampRatioFor(self: *const SplitView, r: f32, extent: u16) f32 {
        const base = self.clampRatio(r);
        const g = self.geometry(extent);
        const pool: f32 = @floatFromInt(g.first +| g.second);
        const floor_px: f32 = @floatFromInt(self.min_pane *| self._unit);
        if (extent == 0 or pool <= 0 or self.pinned(g.first +| g.second)) return base;
        const lo = @max(self._min_ratio, floor_px / pool);
        const hi = @min(1.0 - self._min_ratio, 1.0 - floor_px / pool);
        if (lo >= hi) return 0.5;
        return std.math.clamp(r, lo, hi);
    }

    // ── measure ─────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *SplitView = @fieldParentPtr("control", c);
        // The projection's main-axis unit and divider thickness, kept for `arrange` and the pointer (no context there).
        self._unit = @max(1, if (self.orientation == .horizontal) ctx.unit_w else ctx.unit_h);
        self._sash_px = if (ctx.sash_px > 0) ctx.sash_px else 1;
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };

        switch (self.orientation) {
            .horizontal => {
                const g = self.geometry(avail.w);
                const first_size = self.first.measure(.{ .w = g.first, .h = avail.h }, ctx);
                const second_size = self.second.measure(.{ .w = g.second, .h = avail.h }, ctx);
                return .{
                    .w = avail.w,
                    .h = @max(first_size.h, second_size.h),
                };
            },
            .vertical => {
                const g = self.geometry(avail.h);
                const first_size = self.first.measure(.{ .w = avail.w, .h = g.first }, ctx);
                const second_size = self.second.measure(.{ .w = avail.w, .h = g.second }, ctx);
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
                const g = self.geometry(final.w);
                // first, the divider (`g.divider` columns; drawn in render, 0 = none), then second
                self.first.arrange(.{ .x = final.x, .y = final.y, .w = g.first, .h = final.h });
                self.second.arrange(.{ .x = final.x +| g.first +| g.divider, .y = final.y, .w = g.second, .h = final.h });
            },
            .vertical => {
                const g = self.geometry(final.h);
                self.first.arrange(.{ .x = final.x, .y = final.y, .w = final.w, .h = g.first });
                self.second.arrange(.{ .x = final.x, .y = final.y +| g.first +| g.divider, .w = final.w, .h = g.second });
            },
        }
    }

    // ── render ───────────────────────────────────────────────────────────────────────────────────────

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const SplitView = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;

        const border_col = c.style.fg orelse s.theme.color(.border); // the divider: `style.fg`
        const tier = glyphs.current();

        // The divider: `g.divider` columns (horizontal split) or rows (vertical), across the full other axis.
        const horizontal = self.orientation == .horizontal;
        const g = self.geometry(if (horizontal) r.w else r.h);
        const glyph: []const u8 = switch (tier) {
            .ascii7 => if (horizontal) "|" else "-",
            .cp437, .unicode => if (horizontal) "\xe2\x94\x82" else "\xe2\x94\x80", // U+2502 │ / U+2500 ─
        };
        const cross: u16 = if (horizontal) r.h else r.w;
        var k: u16 = 0;
        while (k < g.divider) : (k += 1) {
            var i: u16 = 0;
            while (i < cross) : (i += 1) {
                const x = if (horizontal) r.x +| g.first +| k else r.x +| i;
                const y = if (horizontal) r.y +| i else r.y +| g.first +| k;
                _ = render.drawText(s, x, y, x +| 1, glyph, border_col);
                render.focusCue(s, c, x, x +| 1, y); // the sash is what the arrow keys move: reverse it when focus-lit
            }
        }

        // Render both children (their rects have already been arranged by arrangeFn).
        self.first.render(s);
        self.second.render(s);
    }

    // ── children ─────────────────────────────────────────────────────────────────────────────────────

    fn childrenFn(c: *Control) []const *Control {
        const self: *SplitView = @fieldParentPtr("control", c);
        self._children_buf[0] = self.first;
        self._children_buf[1] = self.second;
        return self._children_buf[0..2];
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
        // `style.fg` is the divider: the sash face and a flat edge in that ink (the bevel would hide the face at 2px).
        const fg_ink: ?pixel_surface.Rgba = if (c.style.fg) |f| painter.resolveColor(f, false) else null;
        const edge_tl = fg_ink orelse bv.light;
        const edge_br = fg_ink orelse bv.dark;
        const face = fg_ink orelse painter.ink(theme, .border);
        if (self.divider == 0) return; // adjacent panes (gapless tiler): no sash to paint

        // Exactly the sash the layout reserved and the pointer hits: the paint, the gap and the hit zone agree.
        const sr = self.sashAt(rect);
        const sash = PixelRect{ .x = sr.x, .y = sr.y, .w = sr.w, .h = sr.h };
        painter.fillRect(sash, face);
        painter.bevelFrame(sash, edge_tl, edge_br, m.bevel_width);
        // Focus ring on the sash (the whole control's rect also holds both panes, which must not be ringed). A
        // sash too thin for the theme's inset still rings, hugging its edge.
        var sash_m = m;
        if (sash.w <= 2 *| m.focus_ring_inset or sash.h <= 2 *| m.focus_ring_inset) sash_m.focus_ring_inset = 0;
        painter.focusCue(c, theme, sash, sash_m);
    }

    // ── keyboard ─────────────────────────────────────────────────────────────────────────────────────

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *SplitView = @fieldParentPtr("control", c);
        const ch = switch (ks) {
            .text => return false,
            .chord => |ch| ch,
        };
        const dir: i32 = switch (self.orientation) {
            .horizontal => switch (ch.key) {
                .arrow_left => -1,
                .arrow_right => 1,
                else => return false,
            },
            // Up: the divider moves up. Down: it moves down.
            .vertical => switch (ch.key) {
                .arrow_up => -1,
                .arrow_down => 1,
                else => return false,
            },
        };
        self.nudge(dir);
        return true;
    }

    /// True when `g` leaves the user nothing to move: the divider has a single position (`pinned`), where `geometry`
    /// ignores `ratio`. User input derived from that
    /// geometry would overwrite the stored ratio with a value nothing shows, so the key and drag paths (the native
    /// sash calls `onKeystroke` directly) do nothing there; `setRatio` by the app still stores.
    fn noRoom(self: *const SplitView, g: Geometry) bool {
        const pool: u32 = @as(u32, g.first) + g.second;
        return self.pinned(pool);
    }

    /// One key press toward `dir` (-1 / +1): `step` of the ratio, or `step_cells` layout units exactly.
    fn nudge(self: *SplitView, dir: i32) void {
        const ext = self.mainExtent(self.control.rect);
        const g = self.geometry(ext);
        if (self.noRoom(g)) return;
        const pool: u16 = g.first +| g.second;
        if (self.step_cells == 0 or pool == 0) {
            self.setRatio(self.ratio + @as(f32, @floatFromInt(dir)) * self.step);
            return;
        }
        const delta: i32 = dir * @as(i32, self.step_cells) * self._unit;
        const first: i32 = std.math.clamp(@as(i32, g.first) + delta, 0, pool);
        self.setRatio(@as(f32, @floatFromInt(first)) / @as(f32, @floatFromInt(pool)));
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────────────
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;
const StackPanel = @import("panels/stack_panel.zig").StackPanel;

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
    laidOut(&sv, 40, 40, core.layout.cell); // a key needs a laid-out split (01M9452AD)
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_right))); // Right → 0.6
    try testing.expectApproxEqAbs(@as(f32, 0.6), sv.ratio, 1e-5);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_left))); // Left → 0.5
    try testing.expectApproxEqAbs(@as(f32, 0.5), sv.ratio, 1e-5);
}

test "SplitView(horizontal): Up/Down are NOT consumed" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_up))); // Up — not consumed
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_down))); // Down — not consumed
}

test "SplitView(vertical): Up/Down nudge ratio by step" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.ratio = 0.5;
    sv.step = 0.1;
    laidOut(&sv, 40, 40, core.layout.cell); // a key needs a laid-out split (01M9452AD)
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_down))); // Down → 0.6
    try testing.expectApproxEqAbs(@as(f32, 0.6), sv.ratio, 1e-5);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_up))); // Up → 0.5
    try testing.expectApproxEqAbs(@as(f32, 0.5), sv.ratio, 1e-5);
}

test "SplitView(vertical): Left/Right are NOT consumed" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_left))); // Left — not consumed
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_right))); // Right — not consumed
}

test "SplitView: keyboard nudge clamps ratio at min_ratio" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.15;
    sv.step = 0.1;
    laidOut(&sv, 40, 40, core.layout.cell); // a key needs a laid-out split (01M9452AD)
    // Left nudge: 0.15 - 0.1 = 0.05 → clamped to min_ratio=0.1
    _ = sv.control.keystroke(Keystroke.key(.arrow_left));
    try testing.expectApproxEqAbs(@as(f32, 0.1), sv.ratio, 1e-5);
}

// ── render ───────────────────────────────────────────────────────────────────────────────────────

test "SplitView(horizontal, ascii7): divider column renders '|' in border color" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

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
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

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
    const restore = glyphs.force(.unicode);
    defer restore.restore();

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
    const restore = glyphs.force(.unicode);
    defer restore.restore();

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

test "SplitView: role=.group, takes keystrokes, no native widget" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    const sv = SplitView.init(&a.control, &b.control);
    try testing.expectEqual(core.Role.group, sv.control.role);
    try testing.expect(sv.control.takesKeys());
    try testing.expect(sv.control.nativeWidget() == null);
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
    sv.setMinRatio(0.2);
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

fn paintSplitNative(sv: *SplitView, ps: *PixelSurface, w: u16, h: u16) void {
    const pm = core.PixelMetrics{};
    _ = sv.control.measure(.{ .w = w, .h = h }, pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm));
    sv.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    sv.control.paint(&painter, sv.control.rect, &pxt.nativeWithBorder(.magenta));
}

test "SplitView native paint(horizontal): a beveled SASH is drawn at the divider (the defining feature)" {
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    var ps = try PixelSurface.init(testing.allocator, 40, 24);
    defer ps.deinit(testing.allocator);
    paintSplitNative(&sv, &ps, 40, 24);
    // ratio 0.5 over 40px, a 4px sash: pool 36, first = 18 ⇒ sash starts at x=18.
    const div_x: u32 = 18;
    const grip: u32 = 4; // @max(bevel_width*2, 4) at default bevel_width=2
    // The sash is a raised bevel grip: lit (cyan) on its left edge, shadow (red) on its right edge.
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(div_x, 12)); // sash left edge = lit bevel
    try testing.expectEqual(pixel_surface.shade(pxt.rgbaOf(.cyan, false), pixel_surface.bevel_shadow_pct), ps.get(div_x + grip - 1, 12)); // sash right edge = calculated shadow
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
    const div_y: u32 = 18; // pool 36, first = 18
    const grip: u32 = 4;
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(12, div_y)); // sash top edge = lit bevel
    try testing.expectEqual(pixel_surface.shade(pxt.rgbaOf(.cyan, false), pixel_surface.bevel_shadow_pct), ps.get(12, div_y + grip - 1)); // sash bottom edge = calculated shadow
    try testing.expectEqual(@as(Rgba, 0), ps.get(12, 2)); // off the sash ⇒ unpainted
}

test "SplitView native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    var ps = try PixelSurface.init(testing.allocator, 40, 24);
    defer ps.deinit(testing.allocator);
    sv.control.rect = .{ .x = 0, .y = 0, .w = 40, .h = 24 };
    try testing.expect(!sv.control.paintEngages(&pxt.cellOnlyWithBorder(.magenta)));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 40, .h = 24 });
    sv.control.paint(&painter, sv.control.rect, &pxt.cellOnlyWithBorder(.magenta)); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "SplitView native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const restore = glyphs.force(.unicode);
    defer restore.restore();
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    _ = sv.control.measure(.{ .w = 20, .h = 4 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 4 });
    var s = try Surface.init(testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    // geometry(20).first = floor(0.5*19) = 9 ⇒ divider at x=9, drawn as U+2502 in the border token.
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

// ── minimum pane + the native sash seam ─────────────────────────────────────────────────────────

/// A native-shaped context: pixels, 8 wide / 16 tall layout units, a 6px sash per divider unit.
fn nativeCtx() core.LayoutContext {
    var c = core.layout.cell;
    c.unit_w = 8;
    c.unit_h = 16;
    c.sash_px = 6;
    return c;
}

fn laidOut(sv: *SplitView, w: u16, h: u16, ctx: core.LayoutContext) void {
    _ = sv.control.measure(.{ .w = w, .h = h }, ctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
}

test "SplitView min_pane: a vertical split keeps its bottom pane at 3 rows whatever the ratio says" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.setMinRatio(0.0);
    sv.min_pane = 3;
    sv.ratio = 0.99;
    laidOut(&sv, 20, 10, core.layout.cell); // pool 9: second floored at 3 => first 6
    try testing.expectEqual(@as(u16, 6), a.control.rect.h);
    try testing.expectEqual(@as(u16, 3), b.control.rect.h);
    try testing.expectEqual(@as(u16, 7), b.control.rect.y);
    sv.ratio = 0.0;
    sv.control.invalidate(.arrange);
    laidOut(&sv, 20, 10, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), a.control.rect.h);
    try testing.expectEqual(@as(u16, 6), b.control.rect.h);
}

test "SplitView min_pane: a pane floor the extent cannot honor for both panes splits evenly" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.ratio = 0.9;
    laidOut(&sv, 10, 3, core.layout.cell); // pool 9 < 2*5
    try testing.expectEqual(@as(u16, 4), a.control.rect.w);
    try testing.expectEqual(@as(u16, 5), b.control.rect.w);
}

test "SplitView min_pane: layout units scale by the projection's main-axis unit (pixel context)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.setMinRatio(0.0);
    sv.min_pane = 3; // 3 * unit_h 16 = 48 px
    sv.ratio = 0.99;
    laidOut(&sv, 100, 200, nativeCtx()); // divider 1 * 6 = 6px; pool 194; second floored at 48
    try testing.expectEqual(@as(u16, 146), a.control.rect.h);
    try testing.expectEqual(@as(u16, 152), b.control.rect.y);
    try testing.expectEqual(@as(u16, 48), b.control.rect.h);
    // The same split side by side scales by unit_w instead: 3 * 8 = 24 px.
    sv.orientation = .horizontal;
    sv.ratio = 0.0;
    sv.control.invalidate(.measure);
    laidOut(&sv, 200, 100, nativeCtx());
    try testing.expectEqual(@as(u16, 24), a.control.rect.w);
}

test "SplitView min_pane: a drag stops at the floor, and a key past it is not a dead press" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.setMinRatio(0.0);
    sv.min_pane = 3;
    sv.ratio = 0.5;
    laidOut(&sv, 20, 10, core.layout.cell); // pool 9, first 4, divider row 4
    try testing.expect(pDown(&sv, 5, 4));
    pMove(&sv, 5, 9); // past the bottom floor
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 3), b.control.rect.h);
    pMove(&sv, 5, 0); // past the top floor
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    try testing.expectEqual(@as(u16, 3), a.control.rect.h);
    pUp(&sv);
    // The stored ratio is the floor itself, so one step back moves the divider at once.
    const before = sv.ratio;
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expect(sv.ratio > before);
}

test "SplitView min_pane: default 0 leaves the cell geometry as it was" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    laidOut(&sv, 20, 5, core.layout.cell);
    try testing.expectEqual(@as(u16, 9), a.control.rect.w);
    try testing.expectEqual(@as(u16, 10), b.control.rect.x);
}

test "SplitView sash: the native seam names the divider strip and which cursor it takes" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    try testing.expect(sv.control.vtable.sash != null);
    try testing.expect(!sv.control.isOwnerDraw()); // not an island: the children are realized as themselves
    sv.ratio = 0.5;
    laidOut(&sv, 200, 100, nativeCtx()); // divider 6px; pool 194; first 97
    var sash = sv.control.vtable.sash.?(&sv.control);
    try testing.expectEqual(Rect{ .x = 97, .y = 0, .w = 6, .h = 100 }, sash.rect);
    try testing.expect(sash.vertical_bar);
    try testing.expectEqual(@as(u16, 103), b.control.rect.x); // the second pane starts where the strip ends
    sv.orientation = .vertical;
    sv.control.invalidate(.measure);
    laidOut(&sv, 200, 100, nativeCtx());
    sash = sv.control.vtable.sash.?(&sv.control);
    try testing.expect(!sash.vertical_bar);
    try testing.expectEqual(@as(u16, 200), sash.rect.w);
    try testing.expectEqual(@as(u16, 6), sash.rect.h);
    // No divider, no strip.
    sv.divider = 0;
    laidOut(&sv, 200, 100, nativeCtx());
    try testing.expectEqual(@as(u16, 0), sv.sashRect().h);
}

test "SplitView sash: the strip follows the ratio and the split's origin" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.25;
    _ = sv.control.measure(.{ .w = 200, .h = 80 }, nativeCtx());
    sv.control.arrange(.{ .x = 10, .y = 20, .w = 200, .h = 80 });
    try testing.expectEqual(Rect{ .x = 10 + 48, .y = 20, .w = 6, .h = 80 }, sv.sashRect()); // floor(0.25 * 194) = 48
    sv.setRatio(0.5);
    sv.control.arrange(.{ .x = 10, .y = 20, .w = 200, .h = 80 });
    try testing.expectEqual(@as(u16, 10 + 97), sv.sashRect().x);
}

test "SplitView sash: a wide strip is dragged by where it was grabbed, not jumped to the pointer" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    laidOut(&sv, 200, 100, nativeCtx()); // strip x 97..103
    try testing.expect(!pDown(&sv, 96, 50)); // a pane
    try testing.expect(!pDown(&sv, 103, 50));
    try testing.expect(pDown(&sv, 100, 50)); // grabbed 3 in
    pMove(&sv, 100, 50); // not moved: the ratio holds
    try testing.expectApproxEqAbs(@as(f32, 97.0 / 194.0), sv.ratio, 1e-4);
    pMove(&sv, 70, 50); // the strip's leading edge goes to 67
    try testing.expectApproxEqAbs(@as(f32, 67.0 / 194.0), sv.ratio, 1e-4);
    pUp(&sv);
}

test "SplitView sash: the arrow keys the sash forwards move the strip the way the cell keys do" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.ratio = 0.5;
    laidOut(&sv, 200, 100, nativeCtx());
    const x0 = sv.sashRect().x;
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_right)));
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 100 });
    try testing.expect(sv.sashRect().x > x0);
}

const FrameGate = @import("../scheduling/frame_gate.zig").FrameGate;

/// One persistent gate, the terminal loop's shape: each frame is `begin` then the cell render, and the second pane's
/// text is read back from the surface at the origin `arrange` gave it.
fn gateFrame(gate: *FrameGate, surf: *Surface, area: Rect) !void {
    @memset(surf.cells, .{});
    try testing.expect(gate.begin(area, false));
    gate.sched.root.render(surf);
}

/// A pane that depends on its measure: a wrapped line inside a `StackPanel`, whose arrange hands the line the height
/// its LAST measure reported, so a stale measure (taken against the old share) shows as a clipped or blank pane.
const Pane = struct {
    tb: TextBlock,
    panel: StackPanel,
    kids: [1]*Control = undefined,
    fn init(self: *Pane, str: []const u8) void {
        self.tb = TextBlock.init(str);
        self.tb.setWrap(true);
        self.kids = .{&self.tb.control};
        self.panel = StackPanel.init(&self.kids);
    }
};

/// Every character of the pane's 20-char wrapped text is on the surface inside the pane, in as many rows as its share needs.
fn expectPaneDrawn(surf: *const Surface, pane: *const Pane, ch: u8) !void {
    const r = pane.panel.control.rect;
    try testing.expect(r.w > 0);
    const want_rows: u16 = (20 + r.w - 1) / r.w;
    try testing.expectEqual(want_rows, pane.tb.control.rect.h);
    var y: u16 = 0;
    var seen: usize = 0;
    while (y < r.h) : (y += 1) {
        var x: u16 = 0;
        while (x < r.w) : (x += 1) {
            if (surf.at(r.x + x, r.y + y).glyph()[0] == ch) seen += 1;
        }
    }
    try testing.expectEqual(@as(usize, 20), seen);
}

test "SplitView: alternating nudges through one persistent FrameGate keep the second pane drawn every frame (01M9422ZV)" {
    var a: Pane = undefined;
    var b: Pane = undefined;
    a.init("aaaaaaaaaaaaaaaaaaaa");
    b.init("bbbbbbbbbbbbbbbbbbbb");
    var sv = SplitView.init(&a.panel.control, &b.panel.control);
    sv.ratio = 0.5;
    sv.step = 0.2; // big enough that each press changes the wrapped row count
    var surf = try Surface.init(testing.allocator, 25, 12);
    defer surf.deinit(testing.allocator);
    const area = Rect{ .w = 25, .h = 12 };
    var gate = FrameGate.init(&sv.control, null);
    try gateFrame(&gate, &surf, area);
    try expectPaneDrawn(&surf, &b, 'b');
    var press: usize = 0;
    while (press < 8) : (press += 1) {
        // alternate Right, Left, Right, ...: the odd presses are the ones that went stale
        try testing.expect(sv.control.keystroke(if (press % 2 == 0) Keystroke.key(.arrow_right) else Keystroke.key(.arrow_left)));
        try gateFrame(&gate, &surf, area);
        try expectPaneDrawn(&surf, &a, 'a');
        try expectPaneDrawn(&surf, &b, 'b');
    }
}

test "SplitView: a sash drag through one persistent FrameGate re-places both panes every frame (01M9422ZV)" {
    var a: Pane = undefined;
    var b: Pane = undefined;
    a.init("aaaaaaaaaaaaaaaaaaaa");
    b.init("bbbbbbbbbbbbbbbbbbbb");
    var sv = SplitView.init(&a.panel.control, &b.panel.control);
    var surf = try Surface.init(testing.allocator, 25, 12);
    defer surf.deinit(testing.allocator);
    const area = Rect{ .w = 25, .h = 12 };
    var gate = FrameGate.init(&sv.control, null);
    try gateFrame(&gate, &surf, area);
    const g0 = sv.geometry(25);
    try testing.expect(pDown(&sv, g0.first, 1));
    for ([_]i32{ 8, 14, 9, 15, 11 }) |x| {
        pMove(&sv, x, 1);
        try gateFrame(&gate, &surf, area);
        try testing.expectEqual(@as(u16, @intCast(x)), sv.geometry(25).first);
        try expectPaneDrawn(&surf, &a, 'a');
        try expectPaneDrawn(&surf, &b, 'b');
    }
    pUp(&sv);
}

test "SplitView step_cells: a key moves the divider by exactly that many cells, whatever the extent" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.orientation = .vertical;
    sv.step_cells = 1;
    var gate = FrameGate.init(&sv.control, null);
    var surf = try Surface.init(testing.allocator, 4, 23);
    defer surf.deinit(testing.allocator);
    const area = Rect{ .w = 4, .h = 23 };
    try gateFrame(&gate, &surf, area);
    var expect_first = a.control.rect.h;
    var i: usize = 0;
    while (i < 6) : (i += 1) {
        try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_down)));
        expect_first += 1;
        try gateFrame(&gate, &surf, area);
        try testing.expectEqual(expect_first, a.control.rect.h);
    }
    while (i > 0) : (i -= 1) {
        try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_up)));
        expect_first -= 1;
        try gateFrame(&gate, &surf, area);
        try testing.expectEqual(expect_first, a.control.rect.h);
    }
}

fn expectRatioBits(want: f32, sv: *const SplitView) !void {
    try testing.expectEqual(@as(u32, @bitCast(want)), @as(u32, @bitCast(sv.ratio)));
}

test "SplitView: a step_cells key on a split too short for its floors leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.step_cells = 1;
    sv.ratio = 0.72;
    laidOut(&sv, 10, 3, core.layout.cell); // pool 9 < 2*5: geometry is the even split
    for ([_]Keystroke{ Keystroke.key(.arrow_left), Keystroke.key(.arrow_right), Keystroke.key(.arrow_right), Keystroke.key(.arrow_left) }) |k| {
        try testing.expect(sv.control.keystroke(k));
        try expectRatioBits(0.72, &sv);
    }
}

test "SplitView: a plain step key on a too-short, not-laid-out or collapsed split leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.ratio = 0.72;
    laidOut(&sv, 10, 3, core.layout.cell); // too short
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_left)));
    try expectRatioBits(0.72, &sv);

    var c = TextBlock.init("c");
    var d = TextBlock.init("d");
    var pre = SplitView.init(&c.control, &d.control); // pool 0: never laid out
    pre.ratio = 0.72;
    try testing.expect(pre.control.keystroke(Keystroke.key(.arrow_right)));
    try expectRatioBits(0.72, &pre);

    var e = TextBlock.init("e");
    var f = TextBlock.init("f");
    var col = SplitView.init(&e.control, &f.control); // collapsed to the divider alone
    col.ratio = 0.72;
    laidOut(&col, 1, 3, core.layout.cell);
    try testing.expect(col.control.keystroke(Keystroke.key(.arrow_left)));
    try expectRatioBits(0.72, &col);

    // an app's own setRatio is not user input: it still stores
    pre.setRatio(0.3);
    try expectRatioBits(0.3, &pre);
}

test "SplitView: a pointer drag on a too-short split leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.ratio = 0.72;
    laidOut(&sv, 10, 3, core.layout.cell);
    const g = sv.geometry(10);
    try testing.expect(pDown(&sv, g.first, 1));
    for ([_]i32{ 1, 8, 3 }) |x| {
        pMove(&sv, x, 1);
        try expectRatioBits(0.72, &sv);
    }
    pUp(&sv);
}

test "SplitView: a move during a drag is consumed even when the divider fills the extent (01M98VCD2)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.divider = 10;
    sv.ratio = 0.72;
    laidOut(&sv, 10, 3, core.layout.cell);
    try testing.expect(pDown(&sv, 0, 1));
    try testing.expect(pEvent(&sv, .move, 5, 1));
    try expectRatioBits(0.72, &sv);
    pUp(&sv);
}

test "SplitView: at pool == 2*min_pane (the floors meet) a step key leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.ratio = 0.72;
    laidOut(&sv, 11, 3, core.layout.cell); // pool 10: geometry is pinned at 5, whatever the ratio
    try testing.expectEqual(@as(u16, 5), sv.geometry(11).first);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_left)));
    try expectRatioBits(0.72, &sv);
}

test "SplitView: at pool == 2*min_pane a step_cells key leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.step_cells = 1;
    sv.ratio = 0.72;
    laidOut(&sv, 11, 3, core.layout.cell);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_right)));
    try expectRatioBits(0.72, &sv);
}

test "SplitView: at pool == 2*min_pane a pointer drag leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.ratio = 0.72;
    laidOut(&sv, 11, 3, core.layout.cell);
    const g = sv.geometry(11);
    try testing.expect(pDown(&sv, g.first, 1));
    pMove(&sv, 8, 1);
    try expectRatioBits(0.72, &sv);
    pUp(&sv);
}

test "SplitView: a min_ratio >= 0.5 pins the divider, so a key leaves the stored ratio bit-identical (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.setMinRatio(0.5);
    sv.ratio = 0.72;
    laidOut(&sv, 40, 3, core.layout.cell);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_left)));
    try expectRatioBits(0.72, &sv);
}

test "SplitView: one cell above the floors' meeting point (pool 11, min_pane 5) a nudge still moves the divider (01M9452AD)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.step_cells = 1;
    sv.ratio = 0.72;
    laidOut(&sv, 12, 3, core.layout.cell); // pool 11: the divider can sit at 5 or 6
    try testing.expectEqual(@as(u16, 6), sv.geometry(12).first);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_left)));
    try expectRatioBits(5.0 / 11.0, &sv);
    try testing.expectEqual(@as(u16, 5), sv.geometry(12).first);
}

test "SplitView: takes Keystrokes; a text scalar in the old sentinel block moves nothing" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    try testing.expect(sv.control.on_keystroke != null);
    const before = sv.ratio;
    try testing.expect(!sv.control.keystroke(Keystroke.char(0xF004)));
    try testing.expect(!sv.control.keystroke(Keystroke.char(0xF005)));
    try testing.expectEqual(before, sv.ratio);
}

test "SplitView native: the gap, the hit zone and the painted grip are all sash_px wide (01M970B8H)" {
    var a = TextBlock.init("l");
    var b = TextBlock.init("r");
    var sv = SplitView.init(&a.control, &b.control);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    try testing.expectEqual(core.layout.sashGripPx(pm.bevel_width), ctx.sash_px);
    laidOut(&sv, 100, 40, ctx);
    const sash = sv.sashRect();
    try testing.expectEqual(ctx.sash_px, sash.w);
    try testing.expectEqual(sash.x +| sash.w, b.control.rect.x); // the gap is the strip
    // Hit zone: the strip's first and last pixel take the drag, the pixel past it does not.
    try testing.expect(pDown(&sv, sash.x, 5));
    pUp(&sv);
    try testing.expect(pDown(&sv, sash.x + sash.w - 1, 5));
    pUp(&sv);
    try testing.expect(!pDown(&sv, sash.x + sash.w, 5));
    // Painted: the bevel's lit left edge at the strip's first column, the shadow at its last, nothing beyond.
    var ps = try PixelSurface.init(testing.allocator, 100, 40);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 100, .h = 40 });
    sv.control.paint(&painter, sv.control.rect, &pxt.nativeWithBorder(.magenta));
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(sash.x, 20));
    try testing.expectEqual(pixel_surface.shade(pxt.rgbaOf(.cyan, false), pixel_surface.bevel_shadow_pct), ps.get(sash.x + sash.w - 1, 20));
    try testing.expectEqual(@as(Rgba, 0), ps.get(sash.x + sash.w, 20));
}

test "SplitView.setRatio: a pool of exactly twice the pane floor still stores the ratio (01M970B8H)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.min_pane = 5;
    sv.setMinRatio(0.0);
    laidOut(&sv, 11, 3, core.layout.cell); // pool 10 == 2 * 5: the divider cannot move
    sv.setRatio(0.3);
    try testing.expectApproxEqAbs(@as(f32, 0.3), sv.ratio, 1e-6);
    // The same as a pool shorter than both floors.
    laidOut(&sv, 9, 3, core.layout.cell); // pool 8 < 10
    sv.setRatio(0.3);
    try testing.expectApproxEqAbs(@as(f32, 0.3), sv.ratio, 1e-6);
}

test "SplitView cell render: divider = 2 draws both columns, vertical both rows (01M970B8H)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();
    var a = TextBlock.init("");
    var b = TextBlock.init("");
    var sv = SplitView.init(&a.control, &b.control);
    sv.divider = 2;
    laidOut(&sv, 10, 3, core.layout.cell); // pool 8, first 4: divider at x = 4, 5
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    sv.control.render(&s);
    try testing.expectEqualStrings("|", s.at(4, 1).glyph());
    try testing.expectEqualStrings("|", s.at(5, 1).glyph());
    try testing.expect(!std.mem.eql(u8, "|", s.at(6, 1).glyph()));
    try testing.expect(!std.mem.eql(u8, "|", s.at(3, 1).glyph()));

    sv.orientation = .vertical;
    sv.control.invalidate(.measure);
    laidOut(&sv, 3, 10, core.layout.cell);
    var s2 = try Surface.init(testing.allocator, 3, 10);
    defer s2.deinit(testing.allocator);
    sv.control.render(&s2);
    try testing.expectEqualStrings("-", s2.at(1, 4).glyph());
    try testing.expectEqualStrings("-", s2.at(1, 5).glyph());
    try testing.expect(!std.mem.eql(u8, "-", s2.at(1, 6).glyph()));
}

test "SplitView.setMinRatio: a negative or NaN minimum is held to [0, 0.5] and never panics (01M970B8H)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    sv.setMinRatio(-1.0);
    try testing.expectEqual(@as(f32, 0.0), sv.minRatio());
    laidOut(&sv, 20, 3, core.layout.cell);
    sv.setMinRatio(std.math.nan(f32));
    try testing.expectEqual(@as(f32, 0.5), sv.minRatio());
    laidOut(&sv, 20, 3, core.layout.cell);
    sv.setMinRatio(7.0);
    try testing.expectEqual(@as(f32, 0.5), sv.minRatio());
    sv.ratio = std.math.nan(f32);
    sv.setMinRatio(0.1);
    laidOut(&sv, 20, 3, core.layout.cell); // a NaN ratio reads as an even split, not a float-to-int panic
    try testing.expectEqual(@as(u16, 9), a.control.rect.w);
}
