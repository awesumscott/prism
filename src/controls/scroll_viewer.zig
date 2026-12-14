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
//! is allocated from a caller-supplied allocator (like `List`) and reused/grown across frames.
//!
//! NATIVE PIXEL PATH (rendering Projection 2) — the `paint` vtable. In native/pixel render mode the same
//! scroll is composited in PIXELS: the child is rendered into a private VIEWPORT-BANDED `PixelSurface`
//! scratch (h ≈ viewport, NOT child_h — the pixel twin of the cell row-band above), then the viewport window
//! is pixel-scroll-BLITTED into the real surface at the viewer's rect (offset by `scroll_x`/`scroll_y`, which
//! are pixel units in this mode because the tree was arranged on the pixel `LayoutContext`). This keeps ONE
//! coordinate unit end-to-end — the "mixed-coord composite" hazard (S10 finding) is closed by never mixing
//! cell and pixel coords in one pass: cell mode arranges + composites in cells (the row-band scratch above),
//! pixel mode arranges + composites in pixels. The scrollbar gutter re-draws as a pixel thumb (proportional
//! fill + ▲/▼ triangles).
//!
//! NATIVE WIDGET MAPPING (rendering Projection 3, win32 P3 01KXK2Q6) — `widget` maps to `WidgetKind
//! .scrollviewer`: the win32 backend hosts a plain `PrismScrollHost` child window with its OWN frame
//! scrollbars (WS_HSCROLL|WS_VSCROLL) and re-parents this ScrollViewer's SINGLE child subtree under it
//! (the Rebar kind's swapped-parent recursion, reused verbatim), so Windows clips + repositions the
//! subtree for free — the only way to get real native clipping/scrolling in a backend where every other
//! widget kind is a flat child of the top-level window. `setScroll` (below) is the absolute-position
//! entry point a native host drives from WM_HSCROLL/WM_VSCROLL (as opposed to `onKeystroke`'s relative
//! `scrollBy`). The widget mapping is independent of the pixel `paint` path above — a win32-hosted
//! ScrollViewer never engages `paintFn` (the OS clips/scrolls its real child HWNDs instead).
//!
//! PIXEL SCROLL-ORIGIN (the row-band's pixel analog). The scratch is bounded to the viewport via
//! `PixelSurface.origin_y` (the pixel twin of `Surface.origin_y`): the child paints at its natural full
//! extent but only the rows in the band land in the scratch. Because the cell-adapter grid is indivisible,
//! the origin is CELL-ALIGNED (`⌊scroll_y/line_h⌋·line_h`), the scratch carries one line of overhang, and the
//! SUB-CELL remainder is applied as the blit read-offset — so the native scroll is a smooth sub-cell pixel
//! translate (not row-quantized) while a very tall child no longer allocates a proportionally tall scratch.
//! (rendering-projections.md §"The pixel scroll-origin primitive".)
//!
//! SCROLLBAR GUTTER — set `show_scrollbar = true` to reveal a proportional vertical gutter
//! at the right edge of the viewer's rect. The gutter renders a thumb sized to `viewport_h / child_h`
//! using the same glyphs as `ScrollBar` (▲/▼ arrows, █ thumb, ` ` track — or ascii7 equivalents). The
//! child viewport is narrowed by the gutter's width (`gutterWidth`: one cell, or `scrollbar_thick` px in a
//! pixel look). The gutter takes no focus; the pointer drags it (`on_pointer_event`:
//! the thumb, a press on the track, the end arrows) and the wheel scrolls the content (`on_wheel`). When `child_h <= viewport_h` (no overflow),
//! the gutter still renders but the thumb fills the full track (ratio = 1.0), signalling no scroll needed.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const pointer = @import("../input/pointer.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Cell = core.Cell;
const Theme = core.Theme;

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
    /// Per-keypress step, in LINES/COLS — cell mode: 1 unit == 1 cell (unchanged); pixel/native mode:
    /// scaled by `line_h` (below) into an actual pixel stride, so an arrow press moves a whole line
    /// instead of crawling 1px at a time. PageUp/Down move by the viewport height (already
    /// unit-correct — `viewport()` reads `control.rect`, which carries whichever unit the tree was
    /// arranged in).
    step: u16 = 1,
    /// The measure-time `LayoutContext.line_height`, cached by `measureFn`: 1 in cell mode, the font's
    /// line height (e.g. 8/16px) in pixel/native mode. `onKeystroke` multiplies `step` by this to turn a
    /// cell-unit step into a pixel stride.
    line_h: u16 = 1,
    /// When true, a vertical scrollbar gutter (`gutterWidth`) is rendered at the right edge of the viewer.
    /// The child viewport is narrowed by its width to make room. The gutter takes no focus; it is dragged by the pointer.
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
    /// Observability counter (host-testable; no global registry — mirrors `AtlasCache`'s plain `u64`
    /// counter fields, `render/font.zig:68-71`): incremented every time `paintFn`'s private pixel
    /// child-composite scratch (`PixelSurface`/`CellAdapter`, allocated below) fails to allocate and the
    /// `catch break :child_blit` skips the whole child composite for that frame. Before this counter
    /// existed, that capacity miss rendered as a blank pane with ZERO diagnostic signal — a subtree
    /// silently vanishing, indistinguishable from "nothing to paint" (01KXMNW: a 64 KiB scratch this
    /// swallow hid for a full metal session). The swallow-and-degrade behavior is UNCHANGED (prism's
    /// established OOM convention — e.g. `controls/tree_view.zig`'s "on OOM keep the stale rows"); this
    /// only makes the miss loud. A consumer (e.g. Enix's udiag) polls this after paint and logs/counts it
    /// at the debug tier.
    child_composite_oom: u64 = 0,
    /// The wheel's remainders, per axis, in 120ths of a unit (a cell, or a pixel in the native look).
    wheel_x: pointer.WheelAccum = .{},
    wheel_y: pointer.WheelAccum = .{},
    /// A gutter drag is in progress, and how far below the thumb's top the pointer took hold of it.
    dragging: bool = false,
    drag_grab: u32 = 0,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // NATIVE pixel path (rendering Projection 2). The `paint` body composites the child in PIXELS
        // (render → private PixelSurface scratch → pixel-scroll blit); `paints_subtree = true` makes the
        // pixel `paintNode` walk treat ScrollViewer as a content-owning paint LEAF, so it does NOT recurse
        // into the child a SECOND time at the child's own (unscrolled, unclipped) arranged rect — the
        // ScrollViewer alone owns where the child's pixels land (the same discipline List/TableView use).
        // The cell path (renderFn) is UNTOUCHED — `paints_subtree` is read ONLY by the pixel walk, so cell
        // mode is byte-identical (the dual-mode invariant).
        .paint = paintFn,
        .paints_subtree = true,
        // NATIVE widget mapping (rendering Projection 3, win32 P3 01KXK2Q6) — see the file-header doc
        // comment "NATIVE WIDGET MAPPING". Independent of `paint` above (a different backend).
        .native = .{ .widget = widgetFn },
        .content_view = contentViewFn,
    };

    pub fn init(alloc: std.mem.Allocator, child: *Control) ScrollViewer {
        return .{ .control = .{ .vtable = &vtable, .role = .region, .on_keystroke = onKeystroke, .on_pointer_event = onPointer, .on_wheel = onWheel }, .child = child, .alloc = alloc };
    }

    /// The native-widget projection (win32 P3): `.scrollviewer`, carrying the child's full measured
    /// extent (`content_w`/`content_h`, cached by `measureFn`) and the current scroll offset
    /// (`scroll_x`/`scroll_y`) — everything a native host needs to size + position its own frame
    /// scrollbars (SetScrollInfo) without reaching into private fields.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const ScrollViewer = @fieldParentPtr("control", c);
        return .{ .payload = .{ .scrollviewer = .{ .content_w = self.child_w, .content_h = self.child_h, .scroll_x = self.scroll_x, .scroll_y = self.scroll_y } } };
    }

    /// Where the child is shown: it was arranged at (0, 0) and the blit scrolls it, so its shown origin is
    /// the viewer's origin minus the scroll. The clip is the viewport without the gutter (one cell wide:
    /// cell units in the cell look, the cell's pixel width in the native look, as `paintFn` draws it).
    fn contentViewFn(c: *const Control) core.ContentView {
        const self: *const ScrollViewer = @fieldParentPtr("control", c);
        const r = c.rect;
        const gutter = self.gutterWidth();
        return .{
            .dx = @as(i32, r.x) - self.scroll_x,
            .dy = @as(i32, r.y) - self.scroll_y,
            .clip = .{ .x = r.x, .y = r.y, .w = r.w -| gutter, .h = r.h },
        };
    }

    /// The gutter's geometry in the viewer's own coordinates (its unclipped shown origin, where a pointer
    /// event's `x`, `y` count from), in the unit the tree was arranged in: a column `w` wide at `x`, an
    /// arrow zone of `arrow` at each end (one cell, or a text line in the native look), and between them a
    /// track whose thumb is `thumb_h` long and travels `travel`. Null when there is no gutter. The cell
    /// and the pixel paint place the thumb by `thumbMetrics`, as this does.
    const Gutter = struct { x: u32, w: u32, arrow: u32, track_h: u32, thumb_h: u32, travel: u32, max_scroll: u32 };

    fn gutterGeom(self: *const ScrollViewer) ?Gutter {
        const r = self.control.rect;
        const w: u32 = self.gutterWidth();
        var arrow: u32 = 1;
        if (self.control.last_ctx) |lc| if (lc.pixel != null) {
            arrow = @max(lc.line_height, 1);
        };
        if (w == 0 or r.h == 0) return null;
        var g = Gutter{ .x = r.w - w, .w = w, .arrow = arrow, .track_h = 0, .thumb_h = 0, .travel = 0, .max_scroll = 0 };
        if (r.h > 2 * arrow) {
            const m = thumbMetrics(self.child_h, r.h, r.h - 2 * arrow);
            g.track_h = r.h - 2 * arrow;
            g.thumb_h = m.thumb_h;
            g.travel = m.travel;
            g.max_scroll = m.max_scroll;
        }
        return g;
    }

    /// The thumb of a `view_h`-tall viewport over `child_h` of content on a `track_h` track: its length is
    /// the visible fraction of the track (at least 1), `travel` the room it moves in, `max_scroll` the
    /// offset at its far end. The one place the gutter's proportions are decided.
    fn thumbMetrics(child_h: u32, view_h: u32, track_h: u32) struct { thumb_h: u32, travel: u32, max_scroll: u32 } {
        const child_h_f: f32 = @floatFromInt(@max(child_h, 1));
        const ratio: f32 = std.math.clamp(@as(f32, @floatFromInt(view_h)) / child_h_f, 0.0, 1.0);
        const raw_len: u32 = @intFromFloat(@max(1.0, @round(ratio * @as(f32, @floatFromInt(track_h)))));
        const thumb_h = @min(raw_len, track_h);
        return .{ .thumb_h = thumb_h, .travel = track_h - thumb_h, .max_scroll = child_h -| view_h };
    }

    /// The thumb's top within the track for the current offset.
    fn thumbTop(self: *const ScrollViewer, travel: u32, max_scroll: u32) u32 {
        if (max_scroll == 0) return 0;
        const frac: f32 = @as(f32, @floatFromInt(self.scroll_y)) / @as(f32, @floatFromInt(max_scroll));
        return @intFromFloat(@round(frac * @as(f32, @floatFromInt(travel))));
    }

    /// Scroll so the thumb's top sits at `top` within the track (clamped to its travel).
    fn scrollToThumb(self: *ScrollViewer, g: Gutter, top: i64) void {
        const t: u32 = @intCast(std.math.clamp(top, 0, @as(i64, g.travel)));
        const y: u32 = if (g.travel == 0) 0 else @intFromFloat(@round(@as(f32, @floatFromInt(t)) / @as(f32, @floatFromInt(g.travel)) * @as(f32, @floatFromInt(g.max_scroll))));
        self.setScroll(self.scroll_x, @intCast(@min(y, std.math.maxInt(u16))));
    }

    /// The gutter under the pointer, in both looks: the end arrows scroll a line, a press on the thumb
    /// grabs it where it was pressed, a press on the track beside it takes hold of the thumb by its middle
    /// and moves it there; moves then drag it. Scrolling is view state, so no cap gates it.
    fn onPointer(c: *Control, ev: pointer.PointerEvent, caps: core.CapSet) bool {
        _ = caps;
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        switch (ev.phase) {
            .down => {
                if (ev.button != .primary) return false;
                const g = self.gutterGeom() orelse return false;
                const r = self.control.rect;
                if (ev.x < g.x or ev.x >= g.x + g.w or ev.y < 0 or ev.y >= r.h) return false;
                const y: u32 = @intCast(ev.y);
                const stride: i32 = @as(i32, self.step *| self.line_h);
                if (g.track_h == 0) {
                    self.scrollBy(0, if (y < r.h / 2) -stride else stride);
                    return true;
                }
                if (y < g.arrow) {
                    self.scrollBy(0, -stride);
                    return true;
                }
                if (y >= r.h - g.arrow) {
                    self.scrollBy(0, stride);
                    return true;
                }
                const top = g.arrow + self.thumbTop(g.travel, g.max_scroll);
                self.dragging = true;
                if (y >= top and y < top + g.thumb_h) {
                    self.drag_grab = y - top;
                } else {
                    self.drag_grab = g.thumb_h / 2;
                    self.scrollToThumb(g, @as(i64, y) - g.arrow - self.drag_grab);
                }
                return true;
            },
            .move => {
                if (!self.dragging) return false;
                const g = self.gutterGeom() orelse {
                    self.dragging = false; // the gutter went away mid-drag: nothing left to drag
                    return false;
                };
                self.scrollToThumb(g, @as(i64, ev.y) - g.arrow - self.drag_grab);
                return true;
            },
            .up => {
                self.dragging = false;
                return false;
            },
            .enter, .leave => return false,
        }
    }

    /// The wheel scrolls the content: a line is `line_h` (a cell, or the font's line in pixels), a page the
    /// viewport less a line, a pixel one unit of the native look. False when neither offset moved, so a
    /// scroller at its limit hands the wheel to the one around it.
    fn onWheel(c: *Control, ev: pointer.WheelEvent) bool {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        const vp = self.viewport();
        const lh: i32 = @max(self.line_h, 1);
        const dy = self.wheel_y.take(ev.dy, ev.unit, .{ .per_line = lh, .per_page = @max(@as(i32, vp.h) - lh, 1) });
        const dx = self.wheel_x.take(ev.dx, ev.unit, .{ .per_line = lh, .per_page = @max(@as(i32, vp.w) - lh, 1) });
        if (dx == 0 and dy == 0) {
            // A fraction of a unit, kept for the next delta: taken (so a touchpad's small deltas do not leak
            // to an enclosing scroller one fraction at a time) unless every axis it is on is at that limit.
            return self.partialWheelTaken(ev, vp);
        }
        const ox = self.scroll_x;
        const oy = self.scroll_y;
        self.scrollBy(dx, dy);
        if (self.scroll_x != ox or self.scroll_y != oy) return true;
        self.wheel_x.reset();
        self.wheel_y.reset();
        return false;
    }

    /// The `pointer-model.md` at_limit rule for a wheel delta too small to move a whole unit: taken unless
    /// every axis it pushes on is already at that limit (whose remainder is dropped).
    fn partialWheelTaken(self: *ScrollViewer, ev: pointer.WheelEvent, vp: Size) bool {
        const max_x: u16 = self.child_w -| vp.w;
        const max_y: u16 = self.child_h -| vp.h;
        var taken = false;
        if (ev.dy != 0) {
            const at_limit = if (ev.dy > 0) self.scroll_y >= max_y else self.scroll_y == 0;
            if (at_limit) self.wheel_y.reset() else taken = true;
        }
        if (ev.dx != 0) {
            const at_limit = if (ev.dx > 0) self.scroll_x >= max_x else self.scroll_x == 0;
            if (at_limit) self.wheel_x.reset() else taken = true;
        }
        return taken;
    }

    pub fn deinit(self: *ScrollViewer) void {
        if (self.scratch) |*s| s.deinit(self.alloc);
        self.scratch = null;
    }

    /// The width of the scrollbar gutter in the unit the tree was measured in: `scrollbarThick()` of the
    /// last measure context (one cell in the cell look, `scrollbar_thick` px in a pixel look) when
    /// `show_scrollbar` is set and the content keeps at least as much room beside it, else 0. The ONE
    /// place the width is decided: the viewport, `contentViewFn`, `gutterGeom` and both paints read it.
    fn gutterWidth(self: *const ScrollViewer) u16 {
        if (!self.show_scrollbar) return 0;
        // `scrollbarThick()` under a pixel look; a context with no `PixelMetrics` (the software pixel one)
        // keeps a cell-wide strip, `textWidth(" ")` (1 in the cell look).
        const t: u16 = if (self.control.last_ctx) |lc| (if (lc.pixel != null) lc.scrollbarThick() else @max(lc.textWidth(" "), 1)) else 1;
        return if (t > 0 and self.control.rect.w >= 2 *| t) t else 0;
    }

    /// The child viewport width (viewer width minus the gutter, if any).
    fn childViewW(self: *const ScrollViewer) u16 {
        const vp = self.control.rect;
        return vp.w -| self.gutterWidth();
    }

    fn viewport(self: *const ScrollViewer) Size {
        return .{ .w = self.childViewW(), .h = self.control.rect.h };
    }

    /// Clamp the scroll offset so the viewport never scrolls past the child's content.
    fn clampScroll(self: *ScrollViewer) void {
        const vp = self.viewport();
        const max_x: u16 = self.child_w -| vp.w;
        const max_y: u16 = self.child_h -| vp.h;
        self.scroll_x = @min(self.scroll_x, max_x);
        self.scroll_y = @min(self.scroll_y, max_y);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        switch (ks) {
            .text => |cp| switch (cp) {
                'k' => return self.keyUp(),
                'j' => return self.keyDown(),
                else => return false,
            },
            .chord => |ch| switch (ch.key) {
                .arrow_up => return self.keyUp(),
                .arrow_down => return self.keyDown(),
                .arrow_left => return self.keyLeft(),
                .arrow_right => return self.keyRight(),
                .page_up => return self.keyPage(-1),
                .page_down => return self.keyPage(1),
                else => return false,
            },
        }
    }

    /// Arrow stride: `step` (lines/cols) × `line_h` (1 in cell mode ⇒ unchanged; the font's line
    /// height in pixel mode ⇒ a whole-line pixel stride instead of a 1px crawl). Saturating so a
    /// large step/line_h combination clamps instead of wrapping.
    fn arrowStride(self: *const ScrollViewer) i32 {
        return @as(i32, self.step *| self.line_h);
    }

    // An arrow on an axis with no scroll range is declined (the ring may move); on an axis that has
    // one it is kept even at the limit, so a held arrow does not run on into the next control.

    /// Up / 'k'.
    fn keyUp(self: *ScrollViewer) bool {
        if (self.child_h <= self.viewport().h) return false;
        self.scrollBy(0, -self.arrowStride());
        return true;
    }

    /// Down / 'j'.
    fn keyDown(self: *ScrollViewer) bool {
        if (self.child_h <= self.viewport().h) return false;
        self.scrollBy(0, self.arrowStride());
        return true;
    }

    fn keyLeft(self: *ScrollViewer) bool {
        if (self.child_w <= self.viewport().w) return false;
        self.scrollBy(-self.arrowStride(), 0);
        return true;
    }

    fn keyRight(self: *ScrollViewer) bool {
        if (self.child_w <= self.viewport().w) return false;
        self.scrollBy(self.arrowStride(), 0);
        return true;
    }

    /// PageUp / PageDown: one viewport less a line (`line_h`, the wheel's page too) of overlap, at least 1.
    /// Declined with no vertical range, like the arrows, so an enclosing scroller or the host sees the key.
    fn keyPage(self: *ScrollViewer, dir: i32) bool {
        const vp = self.viewport();
        if (self.child_h <= vp.h) return false;
        const page: u16 = @max(vp.h -| self.line_h, 1);
        self.scrollBy(0, dir * @as(i32, page));
        return true;
    }

    fn scrollBy(self: *ScrollViewer, dx: i32, dy: i32) void {
        self.scroll_x = applyDelta(self.scroll_x, dx);
        self.scroll_y = applyDelta(self.scroll_y, dy);
        self.clampScroll();
        self.control.invalidate(.visual); // scrolling re-paints (layout of the child is unchanged)
    }

    /// Set the scroll offset directly to the ABSOLUTE `(x, y)`, then clamp + invalidate — the counterpart
    /// to `scrollBy`'s relative delta. A native-widget backend (win32's `.scrollviewer` mapping, reading
    /// its own frame scrollbar's WM_HSCROLL/WM_VSCROLL) works in absolute positions, not deltas, so it
    /// drives the model through this rather than reconstructing a delta to feed `scrollBy`.
    pub fn setScroll(self: *ScrollViewer, x: u16, y: u16) void {
        self.scroll_x = x;
        self.scroll_y = y;
        self.clampScroll();
        self.control.invalidate(.visual);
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
        // A wheel can deliver any i32 (`prism_tree_pointer_wheel`), so the sum is clamped to u16 range
        // before the cast, not only below.
        return @intCast(std.math.clamp(@as(i64, v) + d, 0, std.math.maxInt(u16)));
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *ScrollViewer = @fieldParentPtr("control", c);
        // Cache the projection's line height for onKeystroke's pixel-mode arrow stride (1 in cell mode, the
        // font's line height in pixel/native mode — see `line_h`'s doc comment).
        self.line_h = @max(ctx.line_height, 1);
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
        const gw = self.gutterWidth();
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
        const accent = s.theme.color(.accent);
        const track_col = s.theme.color(.border);
        const fg_col = s.theme.color(.fg);
        const up_g = core.glyphs.set(.spin_up);
        const dn_g = core.glyphs.set(.spin_down);
        const thumb_g = core.glyphs.set(.thumb_v);

        _ = render.drawText(s, gx, r.y, gx + 1, up_g, fg_col);
        if (vp_h >= 2)
            _ = render.drawText(s, gx, r.y + vp_h - 1, gx + 1, dn_g, fg_col);

        if (vp_h >= 3) {
            const track_h: u16 = vp_h - 2;
            const m = thumbMetrics(self.child_h, vp_h, track_h);
            const thumb_h: u16 = @intCast(m.thumb_h);
            const start: u16 = @intCast(self.thumbTop(m.travel, m.max_scroll));
            var row: u16 = 0;
            while (row < track_h) : (row += 1) {
                const gy = r.y + 1 + row;
                const is_t = row >= start and row < start + thumb_h;
                _ = render.drawText(s, gx, gy, gx + 1, if (is_t) thumb_g else " ", if (is_t) accent else track_col);
                if (is_t) render.focusCue(s, &self.control, gx, gx + 1, gy); // the gutter thumb is the viewer's only own cell
            }
        }
    }

    // ── native pixel paint (rendering Projection 2) ──────────────────────────────────────────────────

    /// Pixel-paint vtable body. Composites the scroll in PIXELS (the cell path's pixel twin): fill the
    /// viewport bg, render the child into a private full-extent `PixelSurface` scratch via the SAME native
    /// paint pipeline the surface root uses (`child.render` → `paintControlPolicy`, so a mixed cell/native
    /// child subtree paints correctly), then pixel-scroll-BLIT the viewport window (offset by `scroll_x`/
    /// `scroll_y` px) into the real surface at the viewer's rect — clipped by `painter.put` to the painter's
    /// clip (viewport ∩ ancestors). Finally re-draw the scrollbar gutter as a pixel thumb. No-op fallback
    /// when native paint is not selected, leaving the CellAdapter cell-render fallback intact.
    ///
    /// MIXED-COORD (S10): every coordinate here is PIXELS — the tree was arranged on the pixel
    /// `LayoutContext`, so `child_w`/`child_h`/`scroll_x`/`scroll_y` are pixel units. The child is rendered
    /// and blitted entirely in pixel space; the scroll is a pure pixel blit offset. There is no cell↔pixel
    /// coord crossing in this pass (that crossing is exactly the hazard the finding warns about).
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *ScrollViewer = @constCast(@fieldParentPtr("control", c));
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const r = pc.r; // arranged pixel rect (PixelRect)
        if (r.w == 0 or r.h == 0) return;
        const ps = painter.ps;

        // Fill the viewport background — native present clears only what it paints, and the pixel walk does
        // NOT flush this node's cells (it took the native branch), so the viewport is exactly our output.
        const bg = painter.resolveColor(.default, true);
        painter.fillRect(r, bg);

        // Pixel gutter width: the same `gutterWidth()` the viewport, `contentViewFn` and `gutterGeom` read.
        const gutter_px: u32 = self.gutterWidth();
        const content_w = r.w -| gutter_px;
        const vp_h = r.h;

        // Composite the child into a VIEWPORT-BANDED pixel scratch (h ≈ viewport, not child_h), then blit
        // the scrolled window. The band uses `PixelSurface.origin_y` (the pixel twin of the cell row-band's
        // `Surface.origin_y`): the child paints at its natural FULL-extent coords but only the rows in
        // `[origin, origin + band_h)` land in the scratch. The origin is CELL-ALIGNED (`⌊scroll_y/lh⌋·lh`)
        // — the cell-adapter grid is indivisible, so it can only fold on whole-cell boundaries — and the
        // sub-cell remainder `rem = scroll_y − origin` is applied as the blit read-offset. That is what makes
        // the scroll a smooth SUB-CELL pixel translate while keeping the scratch viewport-bounded (a 100 000-px
        // child no longer allocates a 100 000-px scratch). See rendering-projections.md §"The pixel
        // scroll-origin primitive".
        child_blit: {
            if (content_w == 0 or self.child_w == 0 or self.child_h == 0) break :child_blit;
            // The band origin must land on the CELL grid (the adapter's rows are indivisible), and the grid is
            // the bitmap face's: for an atlas surface that is not the text line height. This is the very height
            // `CellAdapter.setOriginY` snaps to, so `origin_px` below is what it sets and `rem` stays true.
            const lh: u32 = @max(@as(u32, ps.cellFont().cellH()), 1);
            const origin_px: u32 = (@as(u32, self.scroll_y) / lh) * lh; // cell-aligned floor of scroll_y
            const rem: u32 = @as(u32, self.scroll_y) - origin_px; // sub-cell remainder ∈ [0, lh)
            // Band height = viewport + one line of overhang (covers the remainder so the topmost visible line
            // is fully rendered, its partial produced by the blit read-offset — NOT by clipping a glyph).
            // Capped at the child's extent below the origin so the scratch never exceeds the content it holds.
            const child_below: u32 = @as(u32, self.child_h) -| origin_px;
            const band_h: u32 = @min(vp_h +| lh, child_below);
            if (band_h == 0) break :child_blit;
            var pscr = pixel_surface.PixelSurface.init(self.alloc, self.child_w, band_h) catch {
                self.child_composite_oom += 1;
                break :child_blit;
            };
            defer pscr.deinit(self.alloc);
            // The scratch must paint with the SAME pixel theme and faces as the real surface, and force
            // the native backend (we want the child's pixel look, not a cell fallback, in the scratch).
            pscr.theme = ps.theme;
            pscr.metrics = ps.metrics;
            pscr.cell_metrics = ps.cell_metrics;
            pscr.backend_policy = .{ .override = .native };
            var adapter = pixel_surface.CellAdapter.init(self.alloc, &pscr) catch {
                self.child_composite_oom += 1;
                break :child_blit;
            };
            defer adapter.deinit(self.alloc);
            // Fold the child's absolute rows into the band: the PIXEL scratch folds pixel writes (native
            // leaves), the CELL adapter surface folds cell-row writes (paintless/cell subtrees). Both fold to
            // the SAME absolute origin (`origin_px == cell_origin·lh`), so a mixed cell/native child bands
            // coherently — a native leaf and a cell sibling land at matching band rows.
            std.debug.assert(adapter.setOriginY(origin_px) == origin_px); // origin_px is cell-aligned, so nothing snaps
            // Render the child's cell tree (harmless blanks for native leaves — never flushed), then paint
            // its native subtree over it. This is the surface-root pipeline applied to the child alone, so a
            // child that is itself a mixed cell/native tree composites exactly as it would at the top level.
            self.child.render(&adapter.surface);
            pixel_surface.paintControlPolicy(self.child, &pscr, theme, &adapter, .{ .override = .native });
            // Blit the viewport window into the viewer rect. The scratch is band-local now (origin reset to 0
            // so `get` reads buffer rows directly): read band row `rem + dy` (the sub-cell remainder recovers
            // the exact pixel offset) and column `scroll_x + dx` (horizontal scroll stays a blit offset — the
            // band is full child width). Each pixel routes through `painter.put`, clipped to the painter's
            // clip ∩ surface, so nothing escapes the viewport.
            pscr.origin_y = 0;
            var dy: u32 = 0;
            while (dy < vp_h) : (dy += 1) {
                const sy = rem +| dy; // band-local row
                if (sy >= band_h) break;
                if (origin_px +| sy >= self.child_h) break; // past the child's content
                var dx: u32 = 0;
                while (dx < content_w) : (dx += 1) {
                    const sx = @as(u32, self.scroll_x) +| dx;
                    if (sx >= self.child_w) break;
                    painter.put(r.x +| dx, r.y +| dy, pscr.get(sx, sy));
                }
            }
        }

        // Pixel scrollbar gutter (thumb) — mirrors `renderGutter`'s proportional math in pixel space.
        if (gutter_px > 0 and vp_h > 0) {
            self.renderGutterPx(painter, theme, r, gutter_px);
        }

        // Focus ring, last so it sits above the content: around the gutter when there is one, else the viewport.
        const m = pc.m;
        if (gutter_px > 0 and vp_h > 0) {
            painter.focusCue(c, theme, .{ .x = r.x +| r.w -| gutter_px, .y = r.y, .w = gutter_px, .h = r.h }, m);
        } else {
            painter.focusCue(c, theme, r, m);
        }
    }

    /// Draw the vertical scrollbar gutter in PIXELS at the right edge of `r`, `gutter_px` wide: a track
    /// fill, ▲/▼ arrow triangles in the top/bottom `line_height`-tall zones, and a proportional accent
    /// thumb whose length = `viewport_h / child_h` of the track and whose position tracks `scroll_y`.
    /// The pixel twin of `renderGutter` (same ratio/travel math, `fillRect`/`fillTriangle` instead of glyphs).
    fn renderGutterPx(self: *const ScrollViewer, painter: *pixel_surface.PixelPainter, theme: *const Theme, r: pixel_surface.PixelRect, gutter_px: u32) void {
        const ps = painter.ps;
        const ch = @as(u32, ps.metrics.line_height);
        const gx = r.x +| r.w -| gutter_px; // leftmost column of the gutter
        const track_col = painter.ink(theme, .border);
        const accent = painter.ink(theme, .accent);
        const fg = painter.ink(theme, .fg);

        // Track fill across the whole gutter column.
        painter.fillRect(.{ .x = gx, .y = r.y, .w = gutter_px, .h = r.h }, track_col);

        const arrow_h = @min(ch, r.h);
        // ▲ in the top zone, ▼ in the bottom zone (when there is room for both).
        if (arrow_h >= 1) painter.arrowIn(.{ .x = gx, .y = r.y, .w = gutter_px, .h = arrow_h }, .up, fg);
        if (r.h > arrow_h) painter.arrowIn(.{ .x = gx, .y = r.y +| r.h -| arrow_h, .w = gutter_px, .h = arrow_h }, .down, fg);

        // Thumb: proportional to viewport/content, positioned by scroll fraction, within the track between
        // the two arrow zones. Needs room for a track between arrows; otherwise the arrows fill the gutter.
        if (r.h > 2 *| ch) {
            const track_top = r.y +| ch;
            const track_h = r.h - 2 *| ch;
            const m = thumbMetrics(self.child_h, r.h, track_h);
            const thumb_h: u32 = m.thumb_h;
            const start: u32 = self.thumbTop(m.travel, m.max_scroll);
            painter.fillRect(.{ .x = gx, .y = track_top +| start, .w = gutter_px, .h = thumb_h }, accent);
        }
    }

    fn childrenFn(c: *Control) []const *Control {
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
    _ = sv.control.keystroke(Keystroke.key(.arrow_down)); // Down
    _ = sv.control.keystroke(Keystroke.key(.arrow_down)); // Down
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
    for (0..20) |_| _ = sv.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(u16, 3), sv.scroll_y); // clamped at 3, not 17
    // Up past the top clamps at 0
    for (0..20) |_| _ = sv.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "ScrollViewer: pixel-mode arrow key scrolls by line_h, not 1px" {
    // 4 bands × 8px (font8x8 line height) = a 32px child; a 16px viewport shows 2 bands at a time.
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    const W: u16 = 16;
    const H: u16 = 16;
    _ = sv.control.measure(.{ .w = W, .h = H }, pctx);
    try testing.expectEqual(@as(u16, 8), sv.line_h); // font8x8's line height, cached off the pixel ctx
    sv.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    // One Down press advances a WHOLE line (8px) — before this fix it advanced 1px regardless of mode.
    _ = sv.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(u16, 8), sv.scroll_y);

    // Hammering Down still clamps at child_h(32) − viewport_h(16) = 16, not a runaway overshoot.
    for (0..10) |_| _ = sv.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(u16, 16), sv.scroll_y);
}

test "ScrollViewer: cell-mode arrow-key stride is unaffected by the pixel-mode scaling (line_h == 1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), sv.line_h); // cell ctx ⇒ line_height 1 ⇒ stride unchanged
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 });
    _ = sv.control.keystroke(Keystroke.key(.arrow_down)); // Down: still a single cell row
    try testing.expectEqual(@as(u16, 1), sv.scroll_y);
}

test "ScrollViewer: maps to WidgetKind.scrollviewer, carrying content extent + scroll offset (win32 P3)" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 });
    _ = sv.control.keystroke(Keystroke.key(.arrow_down)); // Down: scroll_y becomes nonzero (clamped by content)
    const wgt = sv.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.scrollviewer, wgt.kind());
    try testing.expectEqual(sv.child_w, wgt.payload.scrollviewer.content_w);
    try testing.expectEqual(sv.child_h, wgt.payload.scrollviewer.content_h);
    try testing.expectEqual(sv.scroll_x, wgt.payload.scrollviewer.scroll_x);
    try testing.expectEqual(sv.scroll_y, wgt.payload.scrollviewer.scroll_y);
}

test "ScrollViewer.setScroll: sets the ABSOLUTE offset, clamped to child_extent − viewport" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try tallStack(a, &.{ "A", "B", "C", "D", "E" }); // 5 rows
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 }); // viewport 2 tall; max scroll = 5 - 2 = 3

    sv.setScroll(0, 2);
    try testing.expectEqual(@as(u16, 2), sv.scroll_y);

    // Past the end clamps to child_h - viewport_h (3), same clamp `scrollBy`/onKeystroke honor.
    sv.setScroll(0, 999);
    try testing.expectEqual(@as(u16, 3), sv.scroll_y);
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
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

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
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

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
    for (0..20) |_| _ = sv.control.keystroke(Keystroke.key(.arrow_down)); // scroll past end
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
    try testing.expectEqual(@as(u16, 0), sv.gutterWidth());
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
    for (0..3) |_| _ = sv.control.keystroke(Keystroke.key(.arrow_down));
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

// ── native pixel paint — ScrollViewer (Projection 2: pixel-scroll composite of the child) ───────────
const Color = core.Color;
const PixelSurface = pixel_surface.PixelSurface;
const PixelPainter = pixel_surface.PixelPainter;
const CellAdapter = pixel_surface.CellAdapter;
const Rgba = pixel_surface.Rgba;

/// A pixel-capable theme (pixel != null ⇒ `paintEngages` true). Cell tokens
/// match `theme.default` (black/green identity); `.accent` = yellow (the scrollbar thumb ink).
/// A cell-only theme (pixel == null): `paintEngages` returns false → paintFn is a no-op.
const sv_cell_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
};

/// A native-paint stub leaf: measures to a FIXED 16×line_height cell-band and, on `paint`, fills its whole
/// arranged pixel rect with a single color. Stacked in a `StackPanel`, several of these make a tall child
/// with distinct color bands so a vertical scroll is directly observable in the blitted pixels.
const BandStub = struct {
    control: Control,
    color: Color,
    const vt = Control.VTable{ .measure = m, .arrange = a, .render = rnd, .children = kids, .paint = pnt };
    fn init(color: Color) BandStub {
        return .{ .control = .{ .vtable = &vt }, .color = color };
    }
    fn m(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        return .{ .w = @min(@as(u16, 16), avail.w), .h = @min(ctx.line_height, avail.h) };
    }
    fn a(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }
    fn rnd(c: *const Control, s: *Surface) void {
        _ = c;
        _ = s;
    }
    fn kids(c: *Control) []const *Control {
        _ = c;
        return &.{};
    }
    fn pnt(c: *const Control, po: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const BandStub = @fieldParentPtr("control", c);
        const pcx = pixel_surface.beginPaint(c, po, rect, theme) orelse return;
        pcx.painter.fillRect(pcx.r, pcx.painter.resolveColor(self.color, false));
    }
};

test "ScrollViewer native paint: vertical scroll blits the correct child band; scrolling shifts it" {
    const dpt = pixel_surface.default_pixel_theme; // the default surface theme (band + expected colors)
    // 4 distinct 8px-tall color bands → a 32px-tall child; viewport 16px shows exactly 2 bands.
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    const W: u16 = 16;
    const H: u16 = 16;
    _ = sv.control.measure(.{ .w = W, .h = H }, pctx);
    try testing.expectEqual(@as(u16, 32), sv.child_h); // 4 bands × 8px (pixel-unit measure)
    sv.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    var ps = try PixelSurface.init(testing.allocator, W, H);
    defer ps.deinit(testing.allocator);
    var adapter = try CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);

    // scroll_y = 0: band0 (red) at rows 0..7, band1 (green) at rows 8..15.
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);
    try testing.expectEqual(dpt.resolveCell(.red, false), ps.get(0, 0));
    try testing.expectEqual(dpt.resolveCell(.green, false), ps.get(0, 8));

    // scroll down 8px: band1 (green) now at the viewport top, band2 (blue) below it.
    sv.scroll_y = 8;
    @memset(ps.pixels, 0);
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);
    try testing.expectEqual(dpt.resolveCell(.green, false), ps.get(0, 0));
    try testing.expectEqual(dpt.resolveCell(.blue, false), ps.get(0, 8));
}

test "ScrollViewer native paint: SUB-CELL scroll shifts content by the exact pixel remainder" {
    const dpt = pixel_surface.default_pixel_theme;
    // 2 bands (red rows [0,8), green rows [8,16)) → a 16px child; viewport 8px tall (line_height 8).
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var kids = [_]*Control{ &b0.control, &b1.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    const W: u16 = 8;
    const H: u16 = 8;
    _ = sv.control.measure(.{ .w = W, .h = H }, pctx);
    try testing.expectEqual(@as(u16, 16), sv.child_h); // 2 bands × 8px
    sv.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    var ps = try PixelSurface.init(testing.allocator, W, H);
    defer ps.deinit(testing.allocator);
    var adapter = try CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);

    // scroll_y = 4 — a SUB-CELL offset (line_height is 8, so this is NOT a whole-row scroll). The banded
    // scratch folds on the CELL-aligned origin (⌊4/8⌋·8 = 0) and the remainder (4) is the blit read-offset,
    // so content translates by EXACTLY 4px: the red→green boundary (content row 8) lands at viewport row 8−4=4.
    sv.scroll_y = 4;
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);
    try testing.expectEqual(dpt.resolveCell(.red, false), ps.get(0, 3)); // still red just above the boundary
    try testing.expectEqual(dpt.resolveCell(.green, false), ps.get(0, 4)); // green begins at viewport row 4
}

test "ScrollViewer native paint: content outside the viewport is clipped (pixel clip)" {
    const dpt = pixel_surface.default_pixel_theme;
    const SENTINEL: Rgba = 0x00FFFFFF; // a marker no band uses — proves pixels OUTSIDE the viewport are untouched
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    // Surface 16×24; viewport placed at y=4, only 16px tall → rows [0,4) and [20,24) are OUTSIDE it.
    _ = sv.control.measure(.{ .w = 16, .h = 16 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 4, .w = 16, .h = 16 });

    var ps = try PixelSurface.init(testing.allocator, 16, 24);
    defer ps.deinit(testing.allocator);
    @memset(ps.pixels, SENTINEL); // fill everything with the marker first
    var adapter = try CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);

    // The top of the viewport (y=4) shows band0 (red) — the composite landed at the arranged origin.
    try testing.expectEqual(dpt.resolveCell(.red, false), ps.get(0, 4));
    // Above the viewport (rows 0..3) and below it (rows 20..23) stay the SENTINEL — the pixel clip held,
    // so a child taller than the viewport never painted outside the viewer rect.
    var y: u32 = 0;
    while (y < 4) : (y += 1) try testing.expectEqual(SENTINEL, ps.get(0, y));
    y = 20;
    while (y < 24) : (y += 1) try testing.expectEqual(SENTINEL, ps.get(0, y));
}

test "ScrollViewer native paint: paintFn is a no-op under a cell-only theme (dual-mode gate)" {
    var b0 = BandStub.init(.red);
    var kids = [_]*Control{&b0.control};
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    try testing.expect(!sv.control.paintEngages(&sv_cell_theme)); // cell theme ⇒ paint does NOT engage

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    _ = sv.control.measure(.{ .w = 16, .h = 8 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 8 });

    var ps = try PixelSurface.init(testing.allocator, 16, 8);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 8 });
    // Directly invoke the paint vtable with a cell-only theme: it must bail (beginPaint → null) and write
    // nothing, leaving the CellAdapter cell-render fallback to carry the cell projection.
    sv.control.paint(&painter, sv.control.rect, &sv_cell_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "ScrollViewer native paint: pixel scrollbar thumb renders and moves down when scrolled" {
    const accent = pixel_surface.default_pixel_theme.resolveCell(.yellow, false); // native_theme.accent = .yellow
    // 8 bands (64px child) into a 24px viewport with the gutter shown → a real track (H > 2·cell_h) exists.
    var bands: [8]BandStub = undefined;
    var kids: [8]*Control = undefined;
    const cols = [_]Color{ .red, .green, .blue, .cyan, .magenta, .yellow, .white, .red };
    for (&bands, 0..) |*bnd, i| {
        bnd.* = BandStub.init(cols[i]);
        kids[i] = &bnd.control;
    }
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    const W: u16 = 24;
    const H: u16 = 24;
    _ = sv.control.measure(.{ .w = W, .h = H }, pctx);
    try testing.expectEqual(@as(u16, 64), sv.child_h);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    var ps = try PixelSurface.init(testing.allocator, W, H);
    defer ps.deinit(testing.allocator);
    var adapter = try CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);

    // Find the topmost row carrying the accent (thumb) ink in the gutter column (x = W-4, mid-gutter).
    const gx: u32 = W - 4;
    const firstAccentRow = struct {
        fn f(surf: *PixelSurface, x: u32, acc: Rgba) ?u32 {
            var yy: u32 = 0;
            while (yy < surf.height) : (yy += 1) if (surf.get(x, yy) == acc) return yy;
            return null;
        }
    }.f;

    // scroll_y = 0 → thumb sits at the top of the track.
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);
    const top0 = firstAccentRow(&ps, gx, accent) orelse return error.NoThumbAtTop;

    // scroll to the bottom (max = child_h - vp_h = 40) → thumb slides DOWN the track.
    sv.scroll_y = 40;
    @memset(ps.pixels, 0);
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);
    const top1 = firstAccentRow(&ps, gx, accent) orelse return error.NoThumbAtBottom;

    try testing.expect(top1 > top0); // the thumb moved down when scrolled
}

test "ScrollViewer: the native paint vtable + paints_subtree leaf flag are wired" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    try testing.expect(sv.control.hasPaint()); // a pixel paint body exists (Projection 2)
    try testing.expect(sv.control.paintsSubtree()); // it owns its child's paint — the walk does not recurse
    try testing.expect(sv.control.hasNativeWidget()); // ALSO maps to a win32 native widget (Projection 3)
}

// ── child-composite OOM signal (01KXMRZ) ────────────────────────────────────────────────────────
//
// `paintFn`'s private child-composite scratch (`PixelSurface`/`CellAdapter`, allocated from
// `self.alloc`) used to fail SILENTLY: a bare `catch break :child_blit` skipped the whole child
// composite for that frame with zero diagnostic signal — a subtree just vanished, indistinguishable
// from "nothing to paint" (01KXMNW: a 64 KiB scratch this hid for a full metal session before anyone
// noticed). These tests force each of the two allocation sites to fail in isolation (via
// `std.testing.FailingAllocator`, which fails exactly the Nth successful-allocation attempt) and
// assert `child_composite_oom` fires — the swallow itself is UNCHANGED (still degrades to a blank
// pane), but the miss is no longer invisible.
//
// `paintFn` is invoked DIRECTLY (as "paintFn is a no-op under a cell-only theme" above does), not via
// the outer `sv.control.render(...)` + `paintSurface(...)` pair the other native-paint tests use —
// that outer `.render()` call is the CELL row-band path (`renderFn`), which allocates its OWN scratch
// from the same `self.alloc` and would consume the `FailingAllocator`'s budget before `paintFn` ever
// runs. The destination `PixelSurface`/`PixelPainter` are built on a separate, healthy allocator
// (`testing.allocator`) — only the ScrollViewer's own private scratch is starved.

test "ScrollViewer paintFn: PixelSurface scratch OOM (the band `PixelSurface.init`) increments child_composite_oom" {
    // fail_index = 0: the VERY FIRST allocation `self.alloc` sees fails — that's the `PixelSurface.init`
    // call at the top of the child_blit block.
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(failing.allocator(), &t.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    _ = sv.control.measure(.{ .w = 16, .h = 8 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 8 });

    var ps = try PixelSurface.init(testing.allocator, 16, 8);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 8 });

    try testing.expectEqual(@as(u64, 0), sv.child_composite_oom);
    sv.control.paint(&painter, sv.control.rect, &pxt.native_theme);
    try testing.expectEqual(@as(u64, 1), sv.child_composite_oom); // the miss is now LOUD
}

test "ScrollViewer paintFn: CellAdapter scratch OOM (the `CellAdapter.init` cell Surface) increments child_composite_oom" {
    // fail_index = 1: the FIRST allocation (PixelSurface.init, the pixel band) succeeds; the SECOND
    // (CellAdapter.init's cell Surface) fails. Isolates the SECOND swallow site
    // from the first — both `catch` arms must independently signal, not just the earlier one.
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(failing.allocator(), &t.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    _ = sv.control.measure(.{ .w = 16, .h = 8 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 8 });

    var ps = try PixelSurface.init(testing.allocator, 16, 8);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 8 });

    try testing.expectEqual(@as(u64, 0), sv.child_composite_oom);
    sv.control.paint(&painter, sv.control.rect, &pxt.native_theme);
    try testing.expectEqual(@as(u64, 1), sv.child_composite_oom); // the SECOND site is loud too
}

test "ScrollViewer paintFn: a HEALTHY allocator never increments child_composite_oom (no false positives)" {
    // The counter must stay at 0 across ordinary paints — it signals an actual capacity miss, not
    // "a composite happened."
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();

    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    _ = sv.control.measure(.{ .w = 16, .h = 8 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 8 });

    var ps = try PixelSurface.init(testing.allocator, 16, 8);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 8 });

    sv.control.paint(&painter, sv.control.rect, &pxt.native_theme);
    try testing.expectEqual(@as(u64, 0), sv.child_composite_oom);
}

// ── wheel and gutter drag (pointer-model.md item 7) ─────────────────────────────────────────────

fn wheelOf(c: *Control, dy: i32, unit: pointer.WheelUnit) bool {
    return c.on_wheel.?(c, .{ .dy = dy, .unit = unit });
}

fn ptr(c: *Control, phase: pointer.Phase, x: i32, y: i32) bool {
    return c.on_pointer_event.?(c, .{ .phase = phase, .x = x, .y = y }, .{});
}

test "ScrollViewer wheel: a pixel wheel past the bottom of a 65535-row child clamps to the end, no overflow" {
    var t = TextBlock.init("x");
    var sv = ScrollViewer.init(testing.allocator, &t.control);
    defer sv.deinit();
    sv.child_h = std.math.maxInt(u16);
    sv.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 };
    sv.setScroll(0, std.math.maxInt(u16)); // clamped to the bottom
    const bottom = sv.scroll_y;
    try testing.expectEqual(@as(u16, std.math.maxInt(u16) - 5), bottom);
    _ = wheelOf(&sv.control, 2000, .pixel); // scroll_y + 2000 > 65535: a plain `@intCast` panics here
    try testing.expectEqual(bottom, sv.scroll_y);
    _ = wheelOf(&sv.control, std.math.maxInt(i32), .pixel);
    try testing.expectEqual(bottom, sv.scroll_y);
}

test "ScrollViewer wheel: one notch scrolls 3 lines in the cell look and in the native look; at the limit it declines" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var built = try tallStack(arena.allocator(), &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 5 });
    // 20 rows in a 5-row viewport: 3 lines per 360 (one detent of a three-line wheel).
    try testing.expect(wheelOf(&sv.control, 360, .line));
    try testing.expectEqual(@as(u16, 3), sv.scroll_y);
    try testing.expect(wheelOf(&sv.control, -120, .line));
    try testing.expectEqual(@as(u16, 2), sv.scroll_y);
    // A page is the viewport less a line.
    try testing.expect(wheelOf(&sv.control, 120, .page));
    try testing.expectEqual(@as(u16, 6), sv.scroll_y);
    sv.setScroll(0, 15); // the limit (20 - 5)
    try testing.expect(!wheelOf(&sv.control, 360, .line));
    try testing.expectEqual(@as(u16, 15), sv.scroll_y);
    sv.setScroll(0, 0);
    try testing.expect(!wheelOf(&sv.control, -360, .line));

    // Native look: the line is the font's 8 px, so one detent is 24 px; a pixel delta is itself.
    var bands: [8]BandStub = undefined;
    var kids: [8]*Control = undefined;
    for (&bands, 0..) |*b, i| {
        b.* = BandStub.init(.red);
        kids[i] = &b.control;
    }
    var sp = StackPanel.init(&kids);
    var nv = ScrollViewer.init(testing.allocator, &sp.control);
    defer nv.deinit();
    const pm = core.PixelMetrics{};
    const pctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    _ = nv.control.measure(.{ .w = 16, .h = 16 }, pctx);
    nv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 16 });
    try testing.expectEqual(@as(u16, 64), nv.child_h);
    try testing.expect(wheelOf(&nv.control, 360, .line));
    try testing.expectEqual(@as(u16, 24), nv.scroll_y);
    try testing.expect(wheelOf(&nv.control, 5, .pixel));
    try testing.expectEqual(@as(u16, 29), nv.scroll_y);
    nv.setScroll(0, 48);
    try testing.expect(!wheelOf(&nv.control, 360, .line));
    try testing.expectEqual(@as(u16, 48), nv.scroll_y);
}

test "ScrollViewer gutter drag, cell look: the thumb follows the pointer, a press on the track takes the thumb by its middle, the arrows step a line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var built = try tallStack(arena.allocator(), &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t" });
    var sv = ScrollViewer.init(testing.allocator, &built.sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    _ = sv.control.measure(.{ .w = 5, .h = 10 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 5, .h = 10 });
    // Gutter at x = 4; arrows at y = 0 and 9; track 8 rows, thumb 4 (10 of 20), travel 4, max scroll 10.
    try testing.expect(!ptr(&sv.control, .down, 2, 3)); // content is not the gutter's
    try testing.expect(ptr(&sv.control, .down, 4, 9)); // down arrow
    try testing.expectEqual(@as(u16, 1), sv.scroll_y);
    _ = ptr(&sv.control, .up, 4, 9);
    try testing.expect(ptr(&sv.control, .down, 4, 0)); // up arrow
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    _ = ptr(&sv.control, .up, 4, 0);
    // Grab the thumb at its first row (track row 0 = y 1), drag two rows down: thumb top 2 of travel 4.
    try testing.expect(ptr(&sv.control, .down, 4, 1));
    try testing.expect(ptr(&sv.control, .move, 0, 3)); // x is not the pointer's business while dragging
    try testing.expectEqual(@as(u16, 5), sv.scroll_y);
    try testing.expect(ptr(&sv.control, .move, 4, 40)); // past the end: the far limit
    try testing.expectEqual(@as(u16, 10), sv.scroll_y);
    try testing.expect(ptr(&sv.control, .move, 4, -9)); // past the start
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    _ = ptr(&sv.control, .up, 4, -9);
    try testing.expect(!ptr(&sv.control, .move, 4, 5)); // a move after the release drags nothing
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    // A press on the track below the thumb (y = 8, track row 7): the thumb's middle goes there.
    try testing.expect(ptr(&sv.control, .down, 4, 8));
    try testing.expectEqual(@as(u16, 10), sv.scroll_y);
}

test "ScrollViewer gutter drag, native look: the pixel thumb follows the pointer" {
    var bands: [8]BandStub = undefined;
    var kids: [8]*Control = undefined;
    for (&bands, 0..) |*b, i| {
        b.* = BandStub.init(.red);
        kids[i] = &b.control;
    }
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    const pm = core.PixelMetrics{};
    const pctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    _ = sv.control.measure(.{ .w = 48, .h = 40 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 48, .h = 40 });
    try testing.expectEqual(@as(u16, 64), sv.child_h);
    // Gutter scrollbar_thick (16) px wide at x = 32; arrow zones 8 px; track 24 px; thumb round(40/64 * 24) = 15; travel 9.
    try testing.expect(!ptr(&sv.control, .down, 10, 20));
    try testing.expect(ptr(&sv.control, .down, 36, 8)); // the thumb's top row
    try testing.expect(ptr(&sv.control, .move, 36, 8 + 9));
    try testing.expectEqual(@as(u16, 24), sv.scroll_y); // the far end: child less viewport
    try testing.expect(ptr(&sv.control, .move, 36, 8 + 4)); // 4 of 9 px of travel: round(4/9 * 24) = 11
    try testing.expectEqual(@as(u16, 11), sv.scroll_y);
    _ = ptr(&sv.control, .up, 20, 12);
    // A pointer-pressed arrow steps a text line (8 px).
    sv.setScroll(0, 0);
    try testing.expect(ptr(&sv.control, .down, 36, 39));
    try testing.expectEqual(@as(u16, 8), sv.scroll_y);
}

test "ScrollViewer native paint: a wheeled viewer paints differently from an unwheeled one" {
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    const pm = core.PixelMetrics{};
    const pctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    _ = sv.control.measure(.{ .w = 16, .h = 16 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 16 });

    var before = try PixelSurface.init(testing.allocator, 16, 16);
    defer before.deinit(testing.allocator);
    var after = try PixelSurface.init(testing.allocator, 16, 16);
    defer after.deinit(testing.allocator);
    var again = try PixelSurface.init(testing.allocator, 16, 16);
    defer again.deinit(testing.allocator);
    var adapter = try CellAdapter.init(testing.allocator, &before);
    defer adapter.deinit(testing.allocator);

    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &before, &pxt.native_theme, &adapter);
    pixel_surface.paintSurface(&sv.control, &again, &pxt.native_theme, &adapter);
    try testing.expect(wheelOf(&sv.control, 120, .line)); // one line = 8 px
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &after, &pxt.native_theme, &adapter);
    try testing.expect(std.mem.eql(Rgba, before.pixels, again.pixels)); // painting is deterministic
    try testing.expect(!std.mem.eql(Rgba, before.pixels, after.pixels)); // and the wheel moved it
}

test "ScrollViewer: arrows are declined on an axis with no range, kept at the limit of one that has" {
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    // Overflows vertically only (four rows in a two-row viewport; content 16 wide in a 19-wide viewport).
    _ = sv.control.measure(.{ .w = 20, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 2 });
    try testing.expect(sv.child_h > sv.viewport().h);
    try testing.expect(sv.child_w <= sv.viewport().w);
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_left)));
    for (0..10) |_| try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_down)));
    const bottom = sv.scroll_y;
    try testing.expect(bottom > 0);
    // At the limit Down is still kept, and nothing moves.
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectEqual(bottom, sv.scroll_y);
    for (0..10) |_| try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_up)));
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_up))); // top limit, still kept
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "ScrollViewer: content that overflows only horizontally keeps Left/Right (at the limit too) and declines Up/Down" {
    var b0 = BandStub.init(.red);
    var kids = [_]*Control{&b0.control};
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 10, .h = 8 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 8 });
    try testing.expect(sv.child_w > sv.viewport().w);
    try testing.expect(sv.child_h <= sv.viewport().h);
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_up)));
    try testing.expect(!sv.control.keystroke(Keystroke.key(.arrow_down)));
    for (0..20) |_| try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_right)));
    const right = sv.scroll_x;
    try testing.expect(right > 0);
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_right))); // at the limit, still kept
    try testing.expectEqual(right, sv.scroll_x);
    for (0..20) |_| try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_left)));
    try testing.expectEqual(@as(u16, 0), sv.scroll_x);
}

test "ScrollViewer: content that fits declines all four arrows" {
    var b0 = BandStub.init(.red);
    var kids = [_]*Control{&b0.control};
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 20, .h = 8 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 8 });
    try testing.expect(sv.child_h <= sv.viewport().h and sv.child_w <= sv.viewport().w);
    for ([_]Keystroke{ Keystroke.key(.arrow_up), Keystroke.key(.arrow_down), Keystroke.key(.arrow_left), Keystroke.key(.arrow_right) }) |k|
        try testing.expect(!sv.control.keystroke(k));
}

test "ScrollViewer: '\"' is declined, real PgDn/PgUp page" {
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 4, .h = 2 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 2 });
    try testing.expect(!sv.control.keystroke(Keystroke.char('"')));
    try testing.expect(!sv.control.keystroke(Keystroke.char('!')));
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    try testing.expect(sv.control.keystroke(Keystroke.key(.page_down)));
    try testing.expect(sv.scroll_y > 0);
    try testing.expect(sv.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "ScrollViewer: PgDn/PgUp page by the viewport less a line, in pixels too; declined with no vertical range" {
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    // A 24x16 viewport over a 32px child (font8x8 line height 8): one page is 16 - 8 = 8px, not 15.
    const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
    _ = sv.control.measure(.{ .w = 24, .h = 16 }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 16 });
    try testing.expect(sv.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(@as(u16, 8), sv.scroll_y);
    try testing.expect(sv.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    // No vertical range (the viewport shows the whole child): the key is declined.
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 32 });
    try testing.expect(!sv.control.keystroke(Keystroke.key(.page_down)));
    try testing.expect(!sv.control.keystroke(Keystroke.key(.page_up)));
}

test "ScrollViewer: takes Keystrokes; a text scalar in the old sentinel block scrolls nothing" {
    var b0 = TextBlock.init("x");
    var kids = [_]*Control{&b0.control};
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    try testing.expect(sv.control.on_keystroke != null);
    try testing.expect(!sv.control.keystroke(Keystroke.char(0xF002)));
    try testing.expect(!sv.control.keystroke(Keystroke.char(0xF003)));
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "ScrollViewer native paint: an ATLAS line straddling the band's top edge is drawn cut there, not skipped (01M970B8K review F1)" {
    // The atlas line is 12 px, the bitmap cell grid the band aligns to is 16: at scroll_y = 20 the band origin
    // is 16 and line 1 (rows 12..23) starts above it. Its rows 20..23 are the top of the viewport.
    const ga = render.glyph_atlas;
    const sheet: [2 * 12]u8 = @splat(255);
    const ents = [_]ga.GlyphEntry{
        .{ .codepoint = 'A', .u_start = 0, .v_start = 0, .width = 2, .height = 12, .bearing_x = 0, .bearing_y = 10, .advance = 3 },
    };
    const atlas = ga.GlyphAtlas.init(&ents, &.{}, .{ .sheet = &sheet, .sheet_w = 2, .sheet_h = 12, .fallback = ents[0], .ascent = 10, .descent = 2, .space_advance = 3 });
    var actx = ga.AtlasContext{ .atlas = &atlas };
    const metrics = ga.atlasMetrics(&actx);

    var t0 = TextBlock.init("A");
    var t1 = TextBlock.init("A");
    var t2 = TextBlock.init("A");
    var kids = [_]*Control{ &t0.control, &t1.control, &t2.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    const W: u16 = 16;
    const H: u16 = 16;
    _ = sv.control.measure(.{ .w = W, .h = H }, pixel_surface.layoutContext(metrics));
    try testing.expectEqual(@as(u16, 36), sv.child_h); // 3 lines x 12
    sv.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    var ps = try PixelSurface.init(testing.allocator, W, H);
    defer ps.deinit(testing.allocator);
    ps.metrics = metrics;
    ps.cell_metrics = pixel_surface.font8x16_metrics; // the grid, and so the band alignment, is 16 px
    var adapter = try CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    sv.scroll_y = 20;
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);

    // The first viewport rows are the tail of line 1: ink, the same colour as the rows of line 2 below them.
    const ink = ps.get(0, 8);
    try testing.expect(ink != 0);
    var y: u32 = 0;
    while (y < H) : (y += 1) try testing.expectEqual(ink, ps.get(0, y));
}

test "ScrollViewer native paint: the band origin and the blit remainder use the cell grid's own height (01M98VCD2 item 16)" {
    const dpt = pixel_surface.default_pixel_theme;
    var b0 = BandStub.init(.red);
    var b1 = BandStub.init(.green);
    var b2 = BandStub.init(.blue);
    var b3 = BandStub.init(.cyan);
    var kids = [_]*Control{ &b0.control, &b1.control, &b2.control, &b3.control };
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 16, .h = 16 }, pixel_surface.layoutContext(pixel_surface.font8x8_metrics));
    try testing.expectEqual(@as(u16, 32), sv.child_h); // 4 bands x 8 px
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 16 });

    var ps = try PixelSurface.init(testing.allocator, 16, 16);
    defer ps.deinit(testing.allocator);
    // A surface whose reported line height (12) is not its bitmap font's cell height (8): the grid is 8 px.
    var m = pixel_surface.font8x8_metrics;
    m.line_height = 12;
    ps.metrics = m;
    var adapter = try CellAdapter.init(testing.allocator, &ps);
    defer adapter.deinit(testing.allocator);
    sv.scroll_y = 20;
    sv.control.render(&adapter.surface);
    pixel_surface.paintSurface(&sv.control, &ps, &pxt.native_theme, &adapter);
    // Child y 20..23 is the tail of the blue band, 24..31 the cyan one.
    try testing.expectEqual(dpt.resolveCell(.blue, false), ps.get(0, 0));
    try testing.expectEqual(dpt.resolveCell(.blue, false), ps.get(0, 3));
    try testing.expectEqual(dpt.resolveCell(.cyan, false), ps.get(0, 4));
    try testing.expectEqual(dpt.resolveCell(.cyan, false), ps.get(0, 11));
}

fn nativeSv(sv: *ScrollViewer, w: u16, h: u16) void {
    const pm = core.PixelMetrics{};
    const pctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    _ = sv.control.measure(.{ .w = w, .h = h }, pctx);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
}

test "ScrollViewer native: the gutter is scrollbar_thick wide in every user, so a child one px wider than the shown width scrolls to its last column (01M970B8R)" {
    var bands: [8]BandStub = undefined;
    var kids: [8]*Control = undefined;
    for (&bands, 0..) |*b, i| {
        b.* = BandStub.init(.red);
        kids[i] = &b.control;
    }
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    nativeSv(&sv, 48, 40);
    const pm0 = core.PixelMetrics{};
    const thick = pm0.scrollbar_thick;
    try testing.expectEqual(thick, sv.gutterWidth());
    const shown: u16 = 48 - thick;
    try testing.expectEqual(shown, sv.viewport().w);
    try testing.expectEqual(shown, sv.control.vtable.content_view.?(&sv.control).clip.w);
    sv.child_w = shown + 1; // one column wider than what is shown
    try testing.expect(sv.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(u16, 1), sv.scroll_x); // max_x: the last column is reachable
    sv.setScroll(500, 0);
    try testing.expectEqual(@as(u16, 1), sv.scroll_x);
}

test "ScrollViewer native: a wheel delta short of a whole unit is taken unless already at that limit (01M970B8R)" {
    var bands: [8]BandStub = undefined;
    var kids: [8]*Control = undefined;
    for (&bands, 0..) |*b, i| {
        b.* = BandStub.init(.red);
        kids[i] = &b.control;
    }
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    nativeSv(&sv, 16, 40);
    try testing.expect(wheelOf(&sv.control, 10, .line)); // 10/120 of a line: no whole pixel, still ours
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    try testing.expect(!wheelOf(&sv.control, -10, .line)); // already at the top: handed on
    sv.setScroll(0, 24); // the bottom (64 - 40)
    try testing.expect(!wheelOf(&sv.control, 10, .line)); // already at the bottom
    try testing.expect(wheelOf(&sv.control, -10, .line));
}

test "ScrollViewer native: a drag ends when the gutter goes away mid-drag (01M970B8R)" {
    var bands: [8]BandStub = undefined;
    var kids: [8]*Control = undefined;
    for (&bands, 0..) |*b, i| {
        b.* = BandStub.init(.red);
        kids[i] = &b.control;
    }
    var sp = StackPanel.init(&kids);
    var sv = ScrollViewer.init(testing.allocator, &sp.control);
    defer sv.deinit();
    sv.show_scrollbar = true;
    nativeSv(&sv, 48, 40);
    try testing.expect(ptr(&sv.control, .down, 36, 12));
    try testing.expect(sv.dragging);
    sv.show_scrollbar = false;
    try testing.expect(!ptr(&sv.control, .move, 36, 20));
    try testing.expect(!sv.dragging);
}
