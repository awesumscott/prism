//! `PixelSession` — the stepped pixel host core ("rendering-projections.md" "Pixel hosts" item 2).
//!
//! A pixel presenter keeps the same state between calls: a pixel buffer, the cell grid tiling it, a
//! `FrameGate` on the matching `LayoutContext`, themes and font metrics, the hover and press targets and
//! whether the host holds focus. This owns all of it and exposes a stepped surface: `resize`, `frame`,
//! `pixels`, `pointer`, `click`, `key`, `hostFocus`. A host is whatever calls it (the C ABI's host-embed
//! seam, a browser page, a window). Platform-free: it takes an allocator and nothing else.
//!
//! Both looks of the dual-mode arc live here, chosen by `BackendPolicy.resolve(theme)`:
//!  - native: arranged in PIXELS, the cell grid left blank, painted by `paintSurface` and the overlay by
//!    `OverlayLayer.paintPixels`;
//!  - cell: arranged in CELLS, rendered by `Control.render` and `OverlayLayer.render`, then flushed whole
//!    through the `CellAdapter`. Every coordinate a host passes is still a surface pixel; the session
//!    divides it into cells itself.
//!
//! The session is heap-allocated (`init` returns a pointer) because the surfaces it builds point back
//! into it (the pixel theme, the scheduler's layout context).

const std = @import("std");
const core = @import("../core/core.zig");
const ps_mod = @import("pixel_surface.zig");
const overlay_mod = @import("overlay.zig");
const hit_test = @import("../input/hit_test.zig");
const FocusRing = @import("../input/focus.zig").FocusRing;
const FrameGate = @import("../scheduling/frame_gate.zig").FrameGate;

const Control = core.Control;
const OverlayLayer = overlay_mod.OverlayLayer;

pub const PixelSession = struct {
    pub const Config = struct {
        /// The cell/semantic token set a `paint` body reads. `pixel` must be set for the native look.
        theme: core.Theme = @import("../core/theme.zig").native,
        /// The truecolor twin. Null derives it from `theme` (`pixelThemeFrom`).
        ptheme: ?ps_mod.PixelTheme = null,
        /// A caller palette's eight values, copied into the session so `PixelTheme.palette` (a pointer)
        /// has a lifetime. Null leaves `ptheme.palette` as given.
        palette: ?[8]u32 = null,
        policy: ps_mod.BackendPolicy = .{},
        /// The face measure and paint share. Ignored when `atlas` is set.
        metrics: ps_mod.FontMetrics = ps_mod.font8x16_metrics,
        /// Proportional text through a baked atlas (native look only; the cell grid still tiles by the
        /// atlas's space advance). It must outlive the session.
        atlas: ?*const ps_mod.GlyphAtlas = null,
        /// Dots per inch the box model is scaled for; 0 = the reference 96.
        dpi: u16 = 0,
        ring: ?*FocusRing = null,
        overlay: ?*OverlayLayer = null,
        /// The capabilities a human at this surface holds: what `pointer` clicks run under.
        caps: core.CapSet = .{},
        on_tick: ?*const fn (ctx: ?*anyopaque, tick: core.Tick) void = null,
        tick_ctx: ?*anyopaque = null,
        /// A caller-owned flag read after the tick, in the same `frame`.
        quit_requested: ?*const bool = null,
    };

    pub const FrameResult = enum { idle, painted, quit };
    pub const Point = struct { x: u16, y: u16 };
    pub const PointerEvent = union(enum) { move: Point, down: Point, up: Point, leave };
    pub const PointerResult = struct {
        /// The control under the pointer (move/down), or the one a completed click landed on (up).
        hit: ?*Control = null,
        /// A move changed which control is hovered.
        hover_changed: bool = false,
    };

    alloc: std.mem.Allocator,
    root: *Control,
    cfg: Config,
    /// The theme as configured (box metrics before the DPI scale) and the working copy.
    base_theme: core.Theme,
    theme: core.Theme,
    ptheme: ps_mod.PixelTheme,
    palette: [8]u32 = .{0} ** 8,
    metrics: ps_mod.FontMetrics,
    atlas_ctx: ps_mod.AtlasContext = undefined,
    policy: ps_mod.BackendPolicy,
    look: ps_mod.Backend,
    gate: FrameGate,
    buf: []u32 = &.{},
    w: u16 = 0,
    h: u16 = 0,
    /// The cell grid tiling the pixel buffer: blank in the native look, the render target in the cell look.
    cells: ?core.Surface = null,
    host_focused: bool = true,
    hover: ?*Control = null,
    press: ?*Control = null,
    force: bool = true,

    pub fn init(alloc: std.mem.Allocator, root: *Control, cfg: Config) !*PixelSession {
        const self = try alloc.create(PixelSession);
        self.* = .{
            .alloc = alloc,
            .root = root,
            .cfg = cfg,
            .base_theme = cfg.theme,
            .theme = cfg.theme,
            .ptheme = cfg.ptheme orelse ps_mod.pixelThemeFrom(&cfg.theme),
            .metrics = cfg.metrics,
            .policy = cfg.policy,
            .look = undefined,
            .gate = FrameGate.init(root, cfg.overlay),
        };
        if (cfg.palette) |p| {
            self.palette = p;
            self.ptheme.palette = &self.palette;
        }
        if (cfg.atlas) |a| {
            self.atlas_ctx = .{ .atlas = a };
            self.metrics = ps_mod.atlasMetrics(&self.atlas_ctx);
        }
        self.applyLook();
        return self;
    }

    pub fn deinit(self: *PixelSession) void {
        self.dropTargets();
        if (self.buf.len > 0) self.alloc.free(self.buf);
        if (self.cells) |*c| c.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    /// Set the surface size (pixels) and the DPI the box model is scaled for (0 = reference). Allocates
    /// the new buffer and grid before releasing the old, so an OOM leaves the session as it was. A resize
    /// is a relayout: hover and press are dropped and the next `frame` paints in full.
    pub fn resize(self: *PixelSession, w: u16, h: u16, dpi: u16) !void {
        const npix = @as(usize, w) * @as(usize, h);
        const fresh = try self.alloc.alloc(u32, npix);
        errdefer self.alloc.free(fresh);
        @memset(fresh, 0);
        // The grid tiles the surface at the present face's cell size; `CellAdapter.init` sizes it.
        var probe = ps_mod.PixelSurface{
            .pixels = fresh,
            .width = w,
            .height = h,
            .pitch = w,
            .theme = &self.ptheme,
            .metrics = self.metrics,
        };
        const adapter = try ps_mod.CellAdapter.init(self.alloc, &probe);
        @memset(adapter.surface.cells, .{});
        if (self.buf.len > 0) self.alloc.free(self.buf);
        if (self.cells) |*c| c.deinit(self.alloc);
        self.buf = fresh;
        self.cells = adapter.surface;
        self.w = w;
        self.h = h;
        self.cfg.dpi = dpi;
        self.dropTargets();
        self.applyLook();
    }

    /// Switch the backend policy at runtime: a re-arrange in the new look, repainted whole.
    pub fn setPolicy(self: *PixelSession, policy: ps_mod.BackendPolicy) void {
        self.policy = policy;
        self.dropTargets();
        self.applyLook();
    }

    pub fn hostFocus(self: *PixelSession, focused: bool) void {
        if (self.host_focused == focused) return;
        self.host_focused = focused;
        self.root.invalidate(.visual); // the focus ring's ink reads it
    }

    /// The painted RGB words (`0x00RRGGBB`), `w` per row.
    pub fn pixels(self: *const PixelSession) []const u32 {
        return self.buf;
    }

    /// One frame: the app's tick, the quit check, the gate, the paint. `now` is the host's monotonic
    /// frame time, handed to the tick.
    pub fn frame(self: *PixelSession, now: core.Instant) FrameResult {
        if (self.cfg.on_tick) |tick| tick(self.cfg.tick_ctx, .{ .now = now });
        if (self.cfg.quit_requested) |qr| if (qr.*) return .quit;
        if (self.cells == null) return .idle;
        if (!self.gate.begin(self.area(), self.force)) return .idle;
        self.force = false;
        switch (self.look) {
            .native => self.paintNative(),
            .cell => self.paintCell(),
        }
        return .painted;
    }

    /// The pointer device. A move is the hover transition; `down` records the target (overlay first, then
    /// the root) and focuses it when it is a ring member; `up` over the same target is a click; `leave`
    /// clears the hover.
    pub fn pointer(self: *PixelSession, ev: PointerEvent) PointerResult {
        switch (ev) {
            .move => |p| {
                const a = self.toArea(p);
                const prev = self.hover;
                const hit = self.hitAt(a);
                self.hover = hit_test.applyHover(hit, prev);
                return .{ .hit = hit, .hover_changed = hit != prev };
            },
            .leave => {
                const changed = self.hover != null;
                self.hover = hit_test.applyHover(null, self.hover);
                return .{ .hover_changed = changed };
            },
            .down => |p| {
                const target = self.hitAt(self.toArea(p));
                self.press = target;
                if (target) |t| if (self.cfg.ring) |ring| {
                    _ = ring.focus(t);
                };
                return .{ .hit = target };
            },
            .up => |p| {
                const pressed = self.press;
                self.press = null;
                const target = self.hitAt(self.toArea(p));
                if (pressed != null and pressed == target) return .{ .hit = self.click(p.x, p.y, self.cfg.caps) };
                return .{ .hit = target };
            },
        }
    }

    /// The immediate cap-checked click at a surface pixel: the overlay stack top-down, then the root,
    /// the hit's `.invoke` run under `caps`. Returns the control hit, or null when the point missed.
    /// This is what the gesture in `pointer` runs on `up`; a host whose own toolkit already made the
    /// gesture calls it directly.
    pub fn click(self: *PixelSession, x: u16, y: u16, caps: core.CapSet) ?*Control {
        const a = self.toArea(.{ .x = x, .y = y });
        if (self.cfg.overlay) |layer| if (layer.pointerDown(a.x, a.y, caps)) |hit| return hit;
        return hit_test.pointerDown(self.root, a.x, a.y, caps);
    }

    /// One translated key through the shared loop rule (`routeLoopKey`): an open overlay's owner, then
    /// the ring. `.quit` is an Escape nothing claimed; a host that does not quit on it ignores it.
    pub fn key(self: *PixelSession, k: u21) overlay_mod.LoopKey {
        var none = FocusRing{ .items = &.{} };
        return overlay_mod.routeLoopKey(self.cfg.overlay, null, self.cfg.ring orelse &none, k, false);
    }

    // ── internals ──────────────────────────────────────────────────────────────────────────────

    fn cellSize(self: *const PixelSession) struct { w: u32, h: u32 } {
        return .{ .w = @max(self.metrics.font.cell_w, 1), .h = @max(self.metrics.line_height, 1) };
    }

    /// Re-derive everything that depends on the look: the DPI-scaled box metrics, the layout context, the
    /// native-paint opt-in, and a forced full relayout.
    fn applyLook(self: *PixelSession) void {
        self.theme = self.base_theme;
        if (self.theme.pixel) |pm| {
            if (self.cfg.dpi != 0 and self.cfg.dpi != core.PixelMetrics.reference_dpi)
                self.theme.pixel = pm.scaledFor(self.cfg.dpi);
        }
        self.look = self.policy.resolve(&self.theme);
        switch (self.look) {
            .cell => self.gate.sched.ctx = core.layout.cell,
            .native => {
                self.gate.sched.ctx = if (self.cfg.atlas) |a| blk: {
                    var c = ps_mod.atlasLayoutContext(a, &self.atlas_ctx);
                    c.pixel = &self.theme.pixel.?;
                    break :blk c;
                } else ps_mod.layoutContextNative(self.metrics, &self.theme.pixel.?);
                core.setNativePaintAll(self.root);
            },
        }
        self.force = true;
    }

    /// Hover and press belong to one layout: clear the `hovered` flag too, so a control nothing points
    /// at does not keep claiming it.
    fn dropTargets(self: *PixelSession) void {
        if (self.hover) |p| p.sem_state.hovered = false;
        self.hover = null;
        self.press = null;
    }

    fn area(self: *const PixelSession) core.Rect {
        return switch (self.look) {
            .native => .{ .x = 0, .y = 0, .w = self.w, .h = self.h },
            .cell => .{ .x = 0, .y = 0, .w = self.cells.?.w, .h = self.cells.?.h },
        };
    }

    /// A surface pixel in the units the tree is arranged in.
    fn toArea(self: *const PixelSession, p: Point) Point {
        return switch (self.look) {
            .native => p,
            .cell => blk: {
                const c = self.cellSize();
                break :blk .{ .x = @intCast(@min(p.x / c.w, std.math.maxInt(u16))), .y = @intCast(@min(p.y / c.h, std.math.maxInt(u16))) };
            },
        };
    }

    fn hitAt(self: *const PixelSession, a: Point) ?*Control {
        if (self.cfg.overlay) |layer| return layer.hitTestCombined(self.root, a.x, a.y);
        return hit_test.hitTest(self.root, a.x, a.y);
    }

    fn surface(self: *PixelSession) ps_mod.PixelSurface {
        return .{
            .pixels = self.buf,
            .width = self.w,
            .height = self.h,
            .pitch = self.w,
            .theme = &self.ptheme,
            .metrics = self.metrics,
            .atlas = self.cfg.atlas,
            .backend_policy = self.policy,
            .host_focused = self.host_focused,
        };
    }

    fn paintNative(self: *PixelSession) void {
        var ps = self.surface();
        // Clear to the theme background first: a native paint draws only the widgets, so any pixel no
        // node paints would otherwise keep the previous frame.
        @memset(ps.pixels, self.ptheme.bg);
        var adapter = ps_mod.CellAdapter{ .ps = &ps, .surface = self.cells.? };
        ps_mod.paintSurface(self.root, &ps, &self.theme, &adapter);
        if (self.cfg.overlay) |layer| {
            // An entry may be pushed between frames; the opt-in is idempotent.
            for (layer.entries[0..layer.count]) |e| core.setNativePaintAll(e.control);
            layer.paintPixels(&ps, &self.theme, &adapter, self.gate.sched.ctx);
        }
    }

    fn paintCell(self: *PixelSession) void {
        const cells = &self.cells.?;
        @memset(cells.cells, .{});
        cells.theme = &self.theme;
        cells.host_focused = self.host_focused;
        self.root.render(cells);
        if (self.cfg.overlay) |layer| layer.render(cells, self.gate.sched.ctx);
        var ps = self.surface();
        var adapter = ps_mod.CellAdapter{ .ps = &ps, .surface = cells.* };
        adapter.flush();
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const controls = @import("../controls/controls.zig");
const theme_mod = @import("../core/theme.zig");
const Button = controls.Button;
const StackPanel = controls.StackPanel;
const TextBlock = controls.TextBlock;

var hits_a: u32 = 0;
var hits_b: u32 = 0;
fn hitA(_: *Control, _: ?*anyopaque) void {
    hits_a += 1;
}
fn hitB(_: *Control, _: ?*anyopaque) void {
    hits_b += 1;
}

/// Does any pixel in the half-open rect differ from the surface background?
fn inked(s: *const PixelSession, x: u32, y: u32, w: u32, h: u32) bool {
    var yy = y;
    while (yy < y + h) : (yy += 1) {
        var xx = x;
        while (xx < x + w) : (xx += 1) if (s.pixels()[yy * s.w + xx] != s.ptheme.bg) return true;
    }
    return false;
}

/// Two buttons in a panel, placed where they will live (the panel borrows the child array).
const Two = struct {
    a: Button = undefined,
    b: Button = undefined,
    kids: [2]*Control = undefined,
    panel: StackPanel = undefined,
    fn init(self: *Two) void {
        self.a = Button.init("AAAA", &.{.{ .verb = .invoke, .handler = hitA }});
        self.b = Button.init("BBBB", &.{.{ .verb = .invoke, .handler = hitB }});
        self.kids = .{ &self.a.control, &self.b.control };
        self.panel = StackPanel.init(&self.kids);
    }
};

test "PixelSession: a dirty tree paints, an idle frame leaves the buffer byte-identical" {
    var btn = Button.init("Go", &.{});
    var sess = try PixelSession.init(testing.allocator, &btn.control, .{});
    defer sess.deinit();
    try sess.resize(120, 40, 0);
    try testing.expectEqual(PixelSession.FrameResult.painted, sess.frame(core.Instant.fromMicros(0)));
    // The button fills the surface: its face is not the background.
    try testing.expect(inked(sess, 0, 0, 120, 40));
    const snap = try testing.allocator.dupe(u32, sess.pixels());
    defer testing.allocator.free(snap);
    try testing.expectEqual(PixelSession.FrameResult.idle, sess.frame(core.Instant.fromMicros(1)));
    try testing.expectEqualSlices(u32, snap, sess.pixels());
    // A real change repaints.
    btn.control.invalidate(.visual);
    try testing.expectEqual(PixelSession.FrameResult.painted, sess.frame(core.Instant.fromMicros(2)));
}

test "PixelSession: an overlay push that does not dirty the root paints; no push is idle" {
    var tb = TextBlock.init("base");
    var entry = Button.init("POP", &.{});
    var layer = OverlayLayer{};
    var sess = try PixelSession.init(testing.allocator, &tb.control, .{ .overlay = &layer });
    defer sess.deinit();
    try sess.resize(160, 80, 0);
    try testing.expectEqual(PixelSession.FrameResult.painted, sess.frame(core.Instant.fromMicros(0)));
    try testing.expectEqual(PixelSession.FrameResult.idle, sess.frame(core.Instant.fromMicros(1)));
    // Entry rect in PIXELS (the native look).
    _ = try layer.push(&entry.control, .{ .x = 80, .y = 40, .w = 64, .h = 32 }, null);
    try testing.expect(!tb.control.needs_render); // the root was not dirtied
    try testing.expectEqual(PixelSession.FrameResult.painted, sess.frame(core.Instant.fromMicros(2)));
    try testing.expect(inked(sess, 80, 40, 64, 32)); // the entry's pixels are present
    try testing.expectEqual(PixelSession.FrameResult.idle, sess.frame(core.Instant.fromMicros(3)));
}

test "PixelSession: the two looks differ, and the cell look is the CellAdapter flush of the cell render" {
    var t1: Two = undefined;
    t1.init();
    var t2: Two = undefined;
    t2.init();
    // Same pixel-capable theme, one session per look, the policy alone choosing.
    var native = try PixelSession.init(testing.allocator, &t1.panel.control, .{ .policy = .{ .override = .native } });
    defer native.deinit();
    var cell = try PixelSession.init(testing.allocator, &t2.panel.control, .{ .policy = .{ .override = .cell } });
    defer cell.deinit();
    try testing.expectEqual(ps_mod.Backend.native, native.look);
    try testing.expectEqual(ps_mod.Backend.cell, cell.look);
    try native.resize(160, 96, 0);
    try cell.resize(160, 96, 0);
    _ = native.frame(core.Instant.fromMicros(0));
    _ = cell.frame(core.Instant.fromMicros(0));
    try testing.expect(!std.mem.eql(u32, native.pixels(), cell.pixels()));

    // The cell look equals the plain cell render + CellAdapter flush of the same tree (the path
    // `renderToPixelSurface` takes), over the same font and themes.
    var t3: Two = undefined;
    t3.init();
    var t4: Two = undefined;
    t4.init();
    const m = ps_mod.font8x8_metrics;
    var s = try PixelSession.init(testing.allocator, &t3.panel.control, .{
        .theme = theme_mod.default,
        .ptheme = ps_mod.default_pixel_theme,
        .metrics = m,
    });
    defer s.deinit();
    try testing.expectEqual(ps_mod.Backend.cell, s.look); // a cell theme resolves cell
    try s.resize(160, 96, 0);
    try testing.expectEqual(PixelSession.FrameResult.painted, s.frame(core.Instant.fromMicros(0)));

    var surf = try core.Surface.init(testing.allocator, 20, 12);
    defer surf.deinit(testing.allocator);
    var sched = @import("../scheduling/scheduler.zig").Scheduler.init(&t4.panel.control);
    _ = sched.frame(&surf, .{ .x = 0, .y = 0, .w = 20, .h = 12 });
    const want = try testing.allocator.alloc(u32, 160 * 96);
    defer testing.allocator.free(want);
    @memset(want, 0);
    var ps = ps_mod.PixelSurface{ .pixels = want, .width = 160, .height = 96, .pitch = 160, .theme = &ps_mod.default_pixel_theme, .metrics = m };
    var adapter = ps_mod.CellAdapter{ .ps = &ps, .surface = surf };
    adapter.flush();
    try testing.expectEqualSlices(u32, want, s.pixels());
}

test "PixelSession: in the cell look a click at a button's cell centre invokes it, one cell outside does not" {
    var two: Two = undefined;
    two.init();
    const b = &two.b; // the SECOND button: its row differs between cell and pixel units
    var sess = try PixelSession.init(testing.allocator, &two.panel.control, .{ .policy = .{ .override = .cell } });
    defer sess.deinit();
    try testing.expectEqual(ps_mod.Backend.cell, sess.look);
    try sess.resize(160, 96, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    const cw: u32 = sess.metrics.font.cell_w;
    const ch: u32 = sess.metrics.line_height;
    const r = b.control.rect; // cells
    try testing.expect(r.w > 0 and r.h > 0 and r.y > 0);
    hits_a = 0;
    hits_b = 0;
    _ = sess.click(@intCast(r.x * cw + cw / 2), @intCast(r.y * ch + ch / 2), .{});
    try testing.expectEqual(@as(u32, 1), hits_b);
    try testing.expectEqual(@as(u32, 0), hits_a);
    // One cell past the button's right edge: the panel (no invoke) is hit, not the button.
    hits_b = 0;
    _ = sess.click(@intCast((r.x + r.w) * cw + cw / 2), @intCast(r.y * ch + ch / 2), .{});
    try testing.expectEqual(@as(u32, 0), hits_b);
}

test "PixelSession: a click gesture fires on up over the down target only, and down focuses a ring member" {
    var two: Two = undefined;
    two.init();
    const a = &two.a;
    const b = &two.b;
    const panel = &two.panel;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    var sess = try PixelSession.init(testing.allocator, &panel.control, .{ .ring = &ring });
    defer sess.deinit();
    try sess.resize(200, 120, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    const ra = a.control.rect;
    const rb = b.control.rect;
    const pa = PixelSession.Point{ .x = ra.x + ra.w / 2, .y = ra.y + ra.h / 2 };
    const pb = PixelSession.Point{ .x = rb.x + rb.w / 2, .y = rb.y + rb.h / 2 };
    hits_a = 0;
    hits_b = 0;
    // Down alone runs nothing; down+up on one button fires its action exactly once.
    _ = sess.pointer(.{ .down = pa });
    try testing.expectEqual(@as(u32, 0), hits_a);
    _ = sess.pointer(.{ .up = pa });
    try testing.expectEqual(@as(u32, 1), hits_a);
    // Down on A, up on B: neither fires.
    _ = sess.pointer(.{ .down = pa });
    _ = sess.pointer(.{ .up = pb });
    try testing.expectEqual(@as(u32, 1), hits_a);
    try testing.expectEqual(@as(u32, 0), hits_b);
    // Focus follows a down on a ring member; a down on a non-member leaves it.
    _ = sess.pointer(.{ .down = pb });
    try testing.expect(ring.focused().? == &b.control);
    _ = sess.pointer(.{ .up = pb });
    _ = sess.pointer(.{ .down = .{ .x = 199, .y = 119 } }); // the panel, not in the ring
    try testing.expect(ring.focused().? == &b.control);
    // A relayout drops the targets and the hovered flag.
    _ = sess.pointer(.{ .move = pa });
    try testing.expect(a.control.sem_state.hovered);
    try sess.resize(200, 120, 0);
    try testing.expect(!a.control.sem_state.hovered);
    try testing.expect(sess.hover == null and sess.press == null);
}

var tick_quit: bool = false;
fn tickSetsQuit(_: ?*anyopaque, _: core.Tick) void {
    tick_quit = true;
}

test "PixelSession: quit set inside the tick returns .quit from the same frame and paints nothing" {
    var tb = TextBlock.init("x");
    tick_quit = false;
    var sess = try PixelSession.init(testing.allocator, &tb.control, .{ .on_tick = tickSetsQuit, .quit_requested = &tick_quit });
    defer sess.deinit();
    try sess.resize(40, 20, 0);
    try testing.expectEqual(PixelSession.FrameResult.quit, sess.frame(core.Instant.fromMicros(0)));
    for (sess.pixels()) |p| try testing.expectEqual(@as(u32, 0), p); // nothing was painted
}
