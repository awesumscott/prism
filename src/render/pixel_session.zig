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
const key_edges = @import("../input/key_edges.zig");
const key_mod = @import("../input/key.zig");
const edit_mod = @import("../text/edit.zig");
const unicode = @import("../text/unicode.zig");
const pointer_mod = @import("../input/pointer.zig");

const Control = core.Control;
const OverlayLayer = overlay_mod.OverlayLayer;

pub const PixelSession = struct {
    pub const Config = struct {
        /// The cell/semantic token set a `paint` body reads. `pixel` must be set for the native look.
        theme: core.Theme = @import("../core/theme.zig").native,
        /// The truecolor twin. Null derives it from `theme` and `system` (`pixelThemeFromSys`).
        ptheme: ?ps_mod.PixelTheme = null,
        /// The host's own colours: what `sys_*` cell colours (and `.default` under `theme.system`) resolve to.
        /// The host owns the struct, rewrites it in place and calls `systemColorsChanged`. Default: the built-in
        /// classic light set. A `ptheme` given explicitly keeps its own `system`.
        system: *const core.SystemColors = &@import("../core/theme.zig").classic_system_colors,
        /// A caller palette's eight values, copied into the session so `PixelTheme.palette` (a pointer)
        /// has a lifetime. Null leaves `ptheme.palette` as given.
        palette: ?[8]u32 = null,
        policy: ps_mod.BackendPolicy = .{},
        /// The face measure and paint share. With `atlas` set it is the BITMAP face of the cell grid (the cell
        /// look and any paint-less control draw through it; an atlas has no cell glyphs), not the text face.
        metrics: ps_mod.FontMetrics = ps_mod.font8x16_metrics,
        /// Proportional text through a baked atlas: the native look's text face (measure and paint). The cell
        /// grid keeps tiling and drawing with `metrics`' bitmap face. It must outlive the session.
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
        /// The host's own edge hook, offered every key `down` before the focused control's
        /// `on_key_edge` (`KeyEdges.route`). True = consumed.
        on_key_edge: ?*const fn (ctx: ?*anyopaque, edge: key_mod.KeyEdge) bool = null,
        key_edge_ctx: ?*anyopaque = null,
    };

    pub const FrameResult = enum { idle, painted, quit };
    pub const Point = struct { x: u16, y: u16 };
    /// What `pointer` takes: signed surface pixels, the wheel's unit kept (`PointerRouter`).
    pub const PointerInput = pointer_mod.PointerInput;
    /// `hit`: the control under the pointer, or the one a completed click landed on. `hover_changed`:
    /// the hovered control changed. `consumed`: the host suppresses its platform default. `captured`: the
    /// host holds platform capture.
    pub const PointerResult = pointer_mod.Result;

    alloc: std.mem.Allocator,
    root: *Control,
    cfg: Config,
    /// The theme as configured (box metrics before the DPI scale) and the working copy.
    base_theme: core.Theme,
    theme: core.Theme,
    ptheme: ps_mod.PixelTheme,
    palette: [8]u32 = @splat(0),
    /// The text face: what measure and paint share. An atlas session's is the atlas; the cell grid then uses
    /// `gridMetrics`.
    metrics: ps_mod.FontMetrics,
    /// A face `setMetrics` named, committed by the next `resize` that succeeds (so a resize that fails leaves the
    /// metrics and the grid both as they were).
    pending_metrics: ?ps_mod.FontMetrics = null,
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
    mnemonic_cues: bool = true,
    /// The control the host's composition was handed to (`preedit`); null when none is in progress. Compared by
    /// address only unless it is still in the focus ring, so a control that was freed is never touched.
    preedit_owner: ?*Control = null,
    /// A copy of the composition's text (`preedit`), so a focus move can commit it into its owner.
    preedit_text: [edit_mod.max_preedit]u8 = undefined,
    preedit_len: u16 = 0,
    /// Bytes of `preedit_text` an internal focus move just committed into the old owner: the platform's own commit of
    /// the same text, if it arrives before the host takes the cancel, is swallowed (it would land in the new field). A
    /// commit that is a prefix of what is left is swallowed too (an IME may commit piecewise); `committed_off` is how
    /// much of it has been.
    committed_len: u16 = 0,
    committed_off: u16 = 0,
    /// An internal focus move committed the composition into its owner: the host tells the IME to discard
    /// what it still holds (`takeCompositionCancel`), or it would commit the same text into the new field.
    composition_cancel_pending: bool = false,
    /// Hover, press, capture and the held buttons (the pointer's pairing table).
    router: pointer_mod.PointerRouter = .{},
    /// Which recipient consumed each held key's `down` (the pairing table).
    keys: key_edges.KeyEdges = .{},
    force: bool = true,
    /// The surface pixels the last painted frame wrote: the whole surface, or the damaged rect snapped
    /// outward to the cell grid. Empty (`w == 0`) when the painted frame changed nothing that shows.
    painted: ps_mod.PixelRect = .{},

    pub fn init(alloc: std.mem.Allocator, root: *Control, cfg: Config) !*PixelSession {
        const self = try alloc.create(PixelSession);
        self.* = .{
            .alloc = alloc,
            .root = root,
            .cfg = cfg,
            .base_theme = cfg.theme,
            .theme = cfg.theme,
            .ptheme = cfg.ptheme orelse ps_mod.pixelThemeFromSys(&cfg.theme, cfg.system),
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
        self.releaseInput();
        if (self.buf.len > 0) self.alloc.free(self.buf);
        if (self.cells) |*c| c.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    /// Set the surface size (pixels) and the DPI the box model is scaled for (0 = reference). Allocates
    /// the new buffer and grid before touching anything, so an OOM leaves the session as it was: the
    /// pointer is not released, a face `setMetrics` named stays pending, and the old grid and metrics stand.
    /// Once the allocations hold, the pointer is released (a resize is a relayout: hover, press and capture
    /// end with the synthetic edges the pairing owes), the pending face is committed, the layout context's
    /// `generation` moves so cached sizes re-measure, and the next `frame` paints in full.
    pub fn resize(self: *PixelSession, w: u16, h: u16, dpi: u16) !void {
        const face = self.pending_metrics orelse self.metrics;
        const npix = @as(usize, w) * @as(usize, h);
        const fresh = try self.alloc.alloc(u32, npix);
        errdefer self.alloc.free(fresh);
        @memset(fresh, 0);
        // The grid tiles the surface at the face's cell size; `CellAdapter.init` sizes it.
        var probe = try ps_mod.PixelSurface.wrap(fresh, w, h, w, .{
            .theme = &self.ptheme,
            .metrics = face,
            .cell_metrics = gridOf(face, self.cfg.metrics),
        });
        const adapter = try ps_mod.CellAdapter.init(self.alloc, &probe);
        // Nothing below can fail: commit.
        self.router.release(self.scene());
        @memset(adapter.surface.cells, .{});
        if (self.buf.len > 0) self.alloc.free(self.buf);
        if (self.cells) |*c| c.deinit(self.alloc);
        self.buf = fresh;
        self.cells = adapter.surface;
        self.w = w;
        self.h = h;
        self.cfg.dpi = dpi;
        self.metrics = face;
        self.pending_metrics = null;
        self.applyLook();
    }

    /// `resize` for a host that knows its device scale (`scale_milli`, thousandths; 0 = unknown, the
    /// reference 96 dpi): the box model's dpi follows it, and with `scale_bitmap` the bitmap face takes the
    /// rounded integer scale (`scaledBitmapMetrics`, an atlas session ignores that). Both pixel hosts share
    /// this rule. A huge scale saturates the dpi and the face's scale instead of trapping.
    pub fn resizeScaled(self: *PixelSession, w: u16, h: u16, scale_milli: u32, scale_bitmap: bool) !void {
        const dpi: u16 = if (scale_milli == 0) 0 else @intCast(@min(@as(u64, scale_milli) * 96 / 1000, std.math.maxInt(u16)));
        if (scale_bitmap) {
            const k: u8 = @intCast(std.math.clamp((@as(u64, scale_milli) + 500) / 1000, 1, ps_mod.max_font_scale));
            self.setMetrics(ps_mod.scaledBitmapMetrics(ps_mod.font8x16_metrics, k));
        } else {
            // This call no longer asks for a scaled face: one a failed earlier call left pending is superseded.
            self.pending_metrics = null;
        }
        try self.resize(w, h, dpi);
    }

    /// Whether the focused control takes committed text (a `TextInput`).
    pub fn textFocused(self: *const PixelSession) bool {
        const ring = self.cfg.ring orelse return false;
        const f = ring.focused() orelse return false;
        return f.acceptsText();
    }

    /// Commit UTF-8 text to the focused text control, one scalar at a time through `key` as `.text` (never a command). An invalid
    /// string is dropped whole. Control characters are not text and are skipped, as is everything when the
    /// focused control takes none. Returns the scalars delivered.
    pub fn text(self: *PixelSession, utf8: []const u8) u32 {
        const view = std.unicode.Utf8View.init(utf8) catch return 0; // validates: the one check
        if (!self.beginCommit(utf8)) return 0;
        if (!self.textFocused()) return 0;
        var n: u32 = 0;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            const ks = key_mod.Keystroke.fromScalar(cp) orelse continue;
            _ = self.key(ks);
            n += 1;
        }
        return n;
    }

    /// What a platform commit of `utf8` (valid) does before it is delivered: it ends the composition, and it is swallowed
    /// (false) when it repeats the start of what an internal focus move already committed into the old field, whole or
    /// piece by piece. The C ABI's `prism_tree_key` calls this for each text key, so a host feeding scalars gets the
    /// same composition end and swallow as `text`.
    pub fn beginCommit(self: *PixelSession, utf8: []const u8) bool {
        self.dropPreedit(.commit); // a commit ends the composition
        if (self.committed_len == 0) return true;
        const rest = self.preedit_text[self.committed_off..self.committed_len];
        if (utf8.len > 0 and std.mem.startsWith(u8, rest, utf8)) {
            self.committed_off += @intCast(utf8.len);
            if (self.committed_off == self.committed_len) self.clearCommitted();
            return false;
        }
        self.clearCommitted();
        return true;
    }

    fn clearCommitted(self: *PixelSession) void {
        self.committed_len = 0;
        self.committed_off = 0;
    }

    /// The IME composition in progress, drawn by the focused text control at its caret and never part of its text;
    /// empty `utf8` clears it. `cursor` is a byte range into `utf8`. Invalid UTF-8 counts as empty. False when no
    /// control is focused or the focused control draws no composition.
    pub fn preedit(self: *PixelSession, utf8: []const u8, cursor: ?core.PreeditCursor) bool {
        const txt = if (std.unicode.utf8ValidateSlice(utf8)) utf8 else "";
        const f = (self.cfg.ring orelse return false).focused() orelse return false;
        if (!f.acceptsText() or f.vtable.text_preedit == null) return false;
        self.clearCommitted();
        // A composition in another control (focus moved since) ends first.
        if (self.preedit_owner != null and self.preedit_owner.? != f) self.dropPreedit(.commit_if_moved);
        _ = f.setPreedit(txt, cursor);
        if (txt.len > 0) {
            self.preedit_owner = f;
            const kept = unicode.cutScalar(txt, edit_mod.max_preedit);
            @memcpy(self.preedit_text[0..kept.len], kept);
            self.preedit_len = @intCast(kept.len);
        } else {
            self.preedit_owner = null;
            self.preedit_len = 0;
        }
        return true;
    }

    /// Whether a primary press is held in a capture the frame repeats (`PointerRouter.held`): a host that sleeps between events
    /// keeps calling `frame` while this holds.
    pub fn repeating(self: *const PixelSession) bool {
        return self.router.repeating();
    }

    /// Whether an internal focus move committed a composition into its old owner since the last call; clears the
    /// flag. The host then tells the IME to discard the composition it still holds.
    pub fn takeCompositionCancel(self: *PixelSession) bool {
        const was = self.composition_cancel_pending;
        self.clearCommitted();
        self.composition_cancel_pending = false;
        return was;
    }

    const DropWhen = enum {
        /// Only when the owner is no longer the focused control: an internal focus move, which commits.
        commit_if_moved,
        /// A commit arrived: the composition ends wherever its owner is; its text is inserted only after a focus move.
        commit,
        /// A primary press: the composition is committed into its owner, which keeps the focus, as after a focus move.
        pointer,
        /// The host lost focus: its commit already arrived (the platform delivers empty preedit, then the
        /// text, then focus loss), so only the drawing is cleared; the text is never inserted.
        host_focus_lost,
    };

    /// End the composition drawn in `preedit_owner`. After an internal focus move (the owner is not the focused
    /// control) its text is inserted into the owner, as a committed `text` would be, and
    /// `composition_cancel_pending` is set. An owner no longer in the focus ring may be freed: it is dropped without a call.
    fn dropPreedit(self: *PixelSession, when: DropWhen) void {
        const owner = self.preedit_owner orelse return;
        const focused = if (self.cfg.ring) |r| r.focused() else null;
        if (when == .commit_if_moved and focused == owner) return;
        const moved = when == .pointer or (when != .host_focus_lost and focused != owner);
        self.preedit_owner = null;
        const n = self.preedit_len;
        self.preedit_len = 0;
        const ring = self.cfg.ring orelse return;
        for (ring.items) |it| {
            if (it != owner) continue;
            _ = owner.setPreedit("", null);
            if (moved) {
                var iter = (std.unicode.Utf8View.init(self.preedit_text[0..n]) catch return).iterator();
                while (iter.nextCodepoint()) |cp| {
                    const ks = key_mod.Keystroke.fromScalar(cp) orelse continue;
                    _ = owner.keystroke(ks);
                }
                self.composition_cancel_pending = true;
                self.committed_len = n;
                self.committed_off = 0;
            }
            return;
        }
    }

    /// Replace the face measure and paint share (a host that learns its device pixel ratio after `init`
    /// picks the bitmap face's integer scale). Stored as pending: it takes effect when the next `resize`
    /// succeeds, which re-derives the layout context and the grid from it. Ignored when the session was
    /// built with an atlas.
    pub fn setMetrics(self: *PixelSession, metrics: ps_mod.FontMetrics) void {
        if (self.cfg.atlas == null) self.pending_metrics = metrics;
    }

    /// The bitmap face the cell grid tiles and draws with: the text face itself when it is a bitmap, else
    /// the configured `metrics` (an atlas session keeps a bitmap face for the grid).
    fn gridMetrics(self: *const PixelSession) ps_mod.FontMetrics {
        return gridOf(self.metrics, self.cfg.metrics);
    }

    fn gridOf(m: ps_mod.FontMetrics, cfg_metrics: ps_mod.FontMetrics) ps_mod.FontMetrics {
        return switch (m.face) {
            .bitmap => m,
            .atlas => switch (cfg_metrics.face) {
                .bitmap => cfg_metrics,
                .atlas => ps_mod.font8x16_metrics,
            },
        };
    }

    /// Show or hide the underline under a marked label's mnemonic character (default on). Off, labels still
    /// draw stripped. A repaint of the whole tree follows.
    pub fn setMnemonicCues(self: *PixelSession, on: bool) void {
        if (self.mnemonic_cues == on) return;
        self.mnemonic_cues = on;
        self.root.invalidate(.visual);
    }

    /// The host rewrote its `SystemColors` in place: re-derive the role colours from them, invalidate the root
    /// `.visual` and repaint the whole surface. Colours only: no measure pass. A tree on a fixed theme holds no
    /// `sys_*` colour and repaints the same pixels. Meaningful only when the session was configured from a theme
    /// (`cfg.ptheme == null`); an explicit `ptheme` keeps its own role colours and only its `system` pointer is read.
    pub fn systemColorsChanged(self: *PixelSession) void {
        if (self.cfg.ptheme == null) {
            const pal = self.ptheme.palette;
            self.ptheme = ps_mod.pixelThemeFromSys(&self.base_theme, self.cfg.system);
            self.ptheme.palette = pal;
        }
        self.root.invalidate(.visual);
        self.force = true;
    }

    /// Switch the backend policy at runtime: a re-arrange in the new look, repainted whole.
    pub fn setPolicy(self: *PixelSession, policy: ps_mod.BackendPolicy) void {
        self.router.release(self.scene());
        self.policy = policy;
        self.applyLook();
    }

    /// The focused text control's caret rect in surface pixels (the cell look multiplied out by the cell
    /// size), where a host places its platform input element. Null when nothing is focused, the focused
    /// control takes no text, or it has not been measured.
    pub fn textAnchor(self: *const PixelSession) ?ps_mod.PixelRect {
        const ring = self.cfg.ring orelse return null;
        const f = ring.focused() orelse return null;
        if (!f.acceptsText()) return null;
        const caret = f.vtable.text_caret orelse return null;
        const own = caret(f);
        if (own.w == 0 and own.h == 0) return null;
        // The caret is where it is SHOWN: a TextInput inside a scrolled viewer is not at its arranged rect,
        // and one scrolled out of view has no anchor.
        const r = core.shownRectOf(f, own) orelse return null;
        return self.surfaceRect(r);
    }

    /// What one layout unit is in surface pixels: 1 in the native look, the cell size in the cell look.
    pub fn surfaceScale(self: *const PixelSession) struct { w: u32, h: u32 } {
        if (self.look == .native) return .{ .w = 1, .h = 1 };
        const c = self.cellSize();
        return .{ .w = c.w, .h = c.h };
    }

    /// `r` (a control's rect, in layout units) in surface pixels: as it is in the native look, multiplied out
    /// by the cell size in the cell look.
    pub fn surfaceRect(self: *const PixelSession, r: core.Rect) ps_mod.PixelRect {
        const c = self.surfaceScale();
        return .{ .x = @as(u32, r.x) * c.w, .y = @as(u32, r.y) * c.h, .w = @as(u32, r.w) * c.w, .h = @as(u32, r.h) * c.h };
    }

    pub fn hostFocus(self: *PixelSession, focused: bool) void {
        if (!focused) self.dropPreedit(.host_focus_lost);
        // A host that lost focus will never see the matching key-ups or the pointer's up.
        if (!focused) self.releaseInput();
        if (self.host_focused == focused) return;
        self.host_focused = focused;
        self.root.invalidate(.visual); // the focus ring's ink reads it
    }

    /// Release every held key and the pointer (a synthetic `up` for each button its capture took, a
    /// `leave` for the hover) into the controls that were told of them. A program that rebuilds controls
    /// in place calls this first: the router and the key table compare addresses, and an arena reset
    /// returns the same addresses for different controls.
    pub fn releaseInput(self: *PixelSession) void {
        self.keys.releaseAll();
        self.router.release(self.scene());
    }

    /// Replace the tree. Held keys and the pointer are released into the old tree first; the next frame
    /// paints in full.
    pub fn replaceRoot(self: *PixelSession, root: *Control) void {
        self.releaseInput();
        self.root = root;
        self.gate.sched.root = root;
        self.applyLook();
    }

    /// Replace the focus ring (null = none). Held keys are released first.
    pub fn replaceRing(self: *PixelSession, ring: ?*FocusRing) void {
        self.keys.releaseAll();
        self.cfg.ring = ring;
    }

    /// The painted RGB words (`0x00RRGGBB`), `w` per row.
    pub fn pixels(self: *const PixelSession) []const u32 {
        return self.buf;
    }

    /// The region the last `frame` that returned `painted` rewrote, in surface pixels; every pixel outside
    /// it is as the frame before left it. A host that presents a partial region (a canvas
    /// `putImageData` dirty rect, a window's invalid rect) presents this; one that presents the whole
    /// buffer may ignore it. It is the whole surface after a resize, a look or policy switch, a tree or
    /// overlay change, any layout pass, and always in the cell look.
    pub fn damage(self: *const PixelSession) ps_mod.PixelRect {
        return self.painted;
    }

    /// Force the next `frame` to repaint the whole surface. For a program that changed what a control
    /// shows without invalidating it, which a clipped repaint would otherwise leave stale.
    pub fn repaintAll(self: *PixelSession) void {
        self.force = true;
    }

    /// A frame without the paint, for a host whose surface cannot be seen: the app's tick and the quit check, and nothing
    /// is painted or gated. What the tick invalidated stays owed; `repaintAll` before the next `frame` repaints whatever the
    /// buffer no longer holds.
    pub fn tickOnly(self: *PixelSession, now: core.Instant) FrameResult {
        if (self.cfg.on_tick) |tick| tick(self.cfg.tick_ctx, .{ .now = now });
        if (self.cfg.quit_requested) |qr| if (qr.*) return .quit;
        return .idle;
    }

    /// One frame: the app's tick, the quit check, the gate, the paint. `now` is the host's monotonic
    /// frame time, handed to the tick.
    pub fn frame(self: *PixelSession, now: core.Instant) FrameResult {
        self.dropPreedit(.commit_if_moved);
        if (self.cfg.on_tick) |tick| tick(self.cfg.tick_ctx, .{ .now = now });
        if (self.cfg.quit_requested) |qr| if (qr.*) return .quit;
        if (self.cells == null) return .idle;
        // A press held still is repeated to the control that captured it (a text field's drag past its edge), before the gate sees what it dirtied.
        _ = self.router.held(self.scene(), now);
        if (!self.gate.begin(self.area(), self.force)) return .idle;
        self.force = false;
        // A layout pass moved or resized controls under a still pointer: the hover follows them.
        if (self.gate.sched.damage.full) _ = self.router.reresolve(self.scene());
        switch (self.look) {
            .native => {
                self.painted = self.snapToCells(self.gate.sched.damage.within(self.area()));
                self.paintNative();
            },
            .cell => {
                self.painted = .{ .w = self.w, .h = self.h };
                self.paintCell();
            },
        }
        return .painted;
    }

    /// The pointer device, through the router: `move`, `down`, `up`, `wheel`, `leave` and `cancel`, in
    /// signed surface pixels (floor-divided into cells in the cell look, so a negative pixel is a
    /// negative cell). A `down` focuses the nearest ring member at or above the hit, then is offered
    /// outward to each control's `on_pointer_event`; the first to take it holds capture and no click
    /// runs, otherwise the click gesture is unchanged (a primary `up` over the `down` control clicks). A
    /// wheel is offered outward to each `on_wheel` until one moves.
    pub fn pointer(self: *PixelSession, in: PointerInput) PointerResult {
        // A primary press ends a composition in progress, as Windows and macOS do: its text is committed into its owner (before the
        // press moves anything) and the platform's own commit of it is swallowed (`takeCompositionCancel`).
        switch (in) {
            .down => |s| if (s.button == .primary) self.dropPreedit(.pointer),
            else => {},
        }
        const mapped: PointerInput = switch (in) {
            .move => |s| .{ .move = self.sampleToArea(s) },
            .down => |s| .{ .down = self.sampleToArea(s) },
            .up => |s| .{ .up = self.sampleToArea(s) },
            .context => |s| .{ .context = self.sampleToArea(s) },
            .wheel => |w| self.wheelToArea(w),
            .leave => .leave,
            .cancel => .cancel,
        };
        return self.router.input(self.scene(), mapped);
    }

    /// One event from a host that REPORTS the device (the browser page, the C ABI): `kind`, a signed
    /// position (the router clamps it to `coord_limit`), the button a `down`/`up` is for and `buttons`, the mask the host
    /// says is held after the event. A `move` or `down` whose mask lacks a button the router still holds
    /// means the host missed that `up` (released outside the window, a capture lost without a report): the
    /// router is owed it first, at this position, marked `missed` (it ends the gesture and releases a
    /// capture, its `up` `synthetic`, but completes no click).
    pub fn pointerReported(self: *PixelSession, kind: pointer_mod.Kind, x: i32, y: i32, button: pointer_mod.Button, buttons: pointer_mod.Buttons, mods: key_mod.Mods) PointerResult {
        const s = pointer_mod.Sample{
            .x = x,
            .y = y,
            .button = button,
            .mods = mods,
        };
        var owed: PointerResult = .{};
        if (kind == .move or kind == .down) {
            inline for (.{ pointer_mod.Button.primary, pointer_mod.Button.secondary, pointer_mod.Button.middle }) |b| {
                if (self.router.buttons.has(b) and !buttons.has(b) and !(kind == .down and b == button)) {
                    var u = s;
                    u.button = b;
                    u.missed = true;
                    const r = self.pointer(.{ .up = u });
                    owed.consumed = owed.consumed or r.consumed;
                    owed.hover_changed = owed.hover_changed or r.hover_changed;
                }
            }
        }
        var r = self.pointer(switch (kind) {
            .move => .{ .move = s },
            .down => .{ .down = s },
            .up => .{ .up = s },
            .context => .{ .context = s },
            .leave => .leave,
            .cancel => .cancel,
        });
        r.consumed = r.consumed or owed.consumed;
        r.hover_changed = r.hover_changed or owed.hover_changed;
        return r;
    }

    /// One reported wheel event (`pointerReported`'s sibling): position and deltas (the router clamps
    /// them to `coord_limit`), `line`/`page` deltas in 120ths, `pixel` in surface pixels.
    pub fn wheelReported(self: *PixelSession, x: i32, y: i32, dx: i32, dy: i32, unit: pointer_mod.WheelUnit, mods: key_mod.Mods) PointerResult {
        return self.pointer(.{ .wheel = .{
            .x = x,
            .y = y,
            .dx = dx,
            .dy = dy,
            .unit = unit,
            .mods = mods,
        } });
    }

    /// Replace the capabilities pointer clicks run under (a host that carries them per call, as the C
    /// ABI does, sets them around the call and clears them after).
    pub fn setCaps(self: *PixelSession, caps: core.CapSet) void {
        self.cfg.caps = caps;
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
    /// an arrow to the focused control (`FocusRing.handleArrow`; it never moves focus, and one nobody keeps is `.declined`), else the ring. `.quit` is an Escape nothing claimed; a host that does not quit on it ignores it.
    pub fn key(self: *PixelSession, ks: key_mod.Keystroke) overlay_mod.LoopKey {
        var none = FocusRing{ .items = &.{} };
        return overlay_mod.routeLoopKey(self.cfg.overlay, null, self.cfg.ring orelse &none, ks, false);
    }

    /// One physical key edge through the pairing table: no delivery while an overlay entry owns the
    /// keyboard, else the host hook, then the focused control's `on_key_edge`. True = consumed: the host
    /// then sends no translated key for this press. An `up` never translates whatever it returns.
    pub fn keyEdge(self: *PixelSession, edge: key_mod.KeyEdge) bool {
        const hook: ?key_edges.HostEdgeHook = if (self.cfg.on_key_edge) |f| .{ .f = f, .ctx = self.cfg.key_edge_ctx } else null;
        return self.keys.route(self.cfg.overlay, hook, self.cfg.ring, edge);
    }

    // ── internals ──────────────────────────────────────────────────────────────────────────────

    fn scene(self: *const PixelSession) pointer_mod.Scene {
        return .{ .root = self.root, .overlay = self.cfg.overlay, .ring = self.cfg.ring, .caps = self.cfg.caps };
    }

    /// A signed surface pixel in the units the tree is arranged in: floor-divided by the cell in the cell
    /// look.
    fn toUnit(self: *const PixelSession, v: i32, axis: enum { x, y }) i32 {
        return switch (self.look) {
            .native => v,
            .cell => blk: {
                const c = self.cellSize();
                break :blk @divFloor(v, @as(i32, @intCast(if (axis == .x) c.w else c.h)));
            },
        };
    }

    fn sampleToArea(self: *const PixelSession, s: pointer_mod.Sample) pointer_mod.Sample {
        var r = s;
        r.x = self.toUnit(s.x, .x);
        r.y = self.toUnit(s.y, .y);
        return r;
    }

    /// The cell look has no pixel scroll: a pixel delta becomes lines (the cell height) in 120ths.
    fn wheelToArea(self: *const PixelSession, w: pointer_mod.WheelSample) PointerInput {
        var r = w;
        r.x = self.toUnit(w.x, .x);
        r.y = self.toUnit(w.y, .y);
        if (self.look == .cell and w.unit == .pixel) {
            const c = self.cellSize();
            r.dx = std.math.lossyCast(i32, @divTrunc(@as(i64, w.dx) * 120, c.w));
            r.dy = std.math.lossyCast(i32, @divTrunc(@as(i64, w.dy) * 120, c.h));
            r.unit = .line;
        }
        return .{ .wheel = r };
    }

    /// The cell size the grid tiles the surface at, in pixels: what a host multiplies a cell rect by to
    /// get surface pixels in the cell look.
    pub fn cellSize(self: *const PixelSession) struct { w: u32, h: u32 } {
        const g = self.gridMetrics();
        return .{ .w = g.cellW(), .h = @max(g.line_height, 1) };
    }

    /// Re-derive everything that depends on the look: the DPI-scaled box metrics, the layout context
    /// and a forced full relayout.
    fn applyLook(self: *PixelSession) void {
        self.theme = self.base_theme;
        if (self.theme.pixel) |pm| {
            if (self.cfg.dpi != 0 and self.cfg.dpi != core.PixelMetrics.reference_dpi)
                self.theme.pixel = pm.scaledFor(self.cfg.dpi);
        }
        self.look = self.policy.resolve(&self.theme);
        const generation = self.gate.sched.ctx.generation;
        switch (self.look) {
            .cell => self.gate.sched.ctx = core.layout.cell,
            .native => self.gate.sched.ctx = ps_mod.layoutContextNative(self.metrics, &self.theme.pixel.?),
        }
        // The metrics behind the context changed in place (a face, a DPI): a new generation re-measures
        // every node instead of serving the memo.
        self.gate.sched.ctx.generation = generation +% 1;
        self.force = true;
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

    fn surface(self: *PixelSession) ps_mod.PixelSurface {
        return .{
            .pixels = self.buf,
            .width = self.w,
            .height = self.h,
            .pitch = self.w,
            .theme = &self.ptheme,
            .metrics = self.metrics,
            .cell_metrics = self.gridMetrics(),
            .backend_policy = self.policy,
            .host_focused = self.host_focused,
            .mnemonic_cues = self.mnemonic_cues,
        };
    }

    /// A pixel-arranged rect widened outward to whole cells and cut to the surface. The cell adapter
    /// emits whole cells, so a clip that cuts one would let a flush write outside it.
    fn snapToCells(self: *const PixelSession, r: core.Rect) ps_mod.PixelRect {
        if (r.w == 0 or r.h == 0) return .{};
        const c = self.cellSize();
        const x0 = @as(u32, r.x) / c.w * c.w;
        const y0 = @as(u32, r.y) / c.h * c.h;
        const x1 = @min(@divCeil(@as(u32, r.x) + r.w, c.w) * c.w, self.w);
        const y1 = @min(@divCeil(@as(u32, r.y) + r.h, c.h) * c.h, self.h);
        if (x0 >= x1 or y0 >= y1) return .{};
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }

    fn paintNative(self: *PixelSession) void {
        if (self.painted.w == 0 or self.painted.h == 0) return; // nothing that shows changed
        const whole = ps_mod.PixelRect{ .w = self.w, .h = self.h };
        if (self.paintRegion(self.painted)) return;
        // A draw the clip cannot cut (an atlas run starting before it) was skipped: the region is missing
        // ink, so the whole surface is repainted instead.
        self.painted = whole;
        _ = self.paintRegion(whole);
    }

    /// Clear `region` to the theme background and paint the tree and the overlay entries into it; pixels
    /// outside it are not touched. False when a draw could not be cut to it (`PixelSurface.clip_unsafe`).
    fn paintRegion(self: *PixelSession, region: ps_mod.PixelRect) bool {
        var ps = self.surface();
        // A native paint draws only the widgets, so any pixel no node paints would otherwise keep the
        // previous frame.
        var y = region.y;
        while (y < region.y + region.h) : (y += 1) {
            const row = @as(usize, y) * self.w;
            @memset(self.buf[row + region.x ..][0..region.w], self.ptheme.bg);
        }
        var adapter = ps_mod.CellAdapter{ .ps = &ps, .surface = self.cells.? };
        ps_mod.paintSurfaceClipped(self.root, &ps, &self.theme, &adapter, region);
        if (self.cfg.overlay) |layer| {
            layer.paintPixelsClipped(&ps, &self.theme, &adapter, self.gate.sched.ctx, region);
        }
        return !ps.clip_unsafe;
    }

    fn paintCell(self: *PixelSession) void {
        const cells = &self.cells.?;
        @memset(cells.cells, .{});
        cells.theme = &self.theme;
        cells.host_focused = self.host_focused;
        cells.mnemonic_cues = self.mnemonic_cues;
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

fn P(p: PixelSession.Point) pointer_mod.Sample {
    return .{ .x = p.x, .y = p.y };
}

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
    var ps = try ps_mod.PixelSurface.wrap(want, 160, 96, 160, .{ .theme = &ps_mod.default_pixel_theme, .metrics = m });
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
    const cw: u32 = sess.metrics.cellW();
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
    _ = sess.pointer(.{ .down = P(pa) });
    try testing.expectEqual(@as(u32, 0), hits_a);
    _ = sess.pointer(.{ .up = P(pa) });
    try testing.expectEqual(@as(u32, 1), hits_a);
    // Down on A, up on B: neither fires.
    _ = sess.pointer(.{ .down = P(pa) });
    _ = sess.pointer(.{ .up = P(pb) });
    try testing.expectEqual(@as(u32, 1), hits_a);
    try testing.expectEqual(@as(u32, 0), hits_b);
    // Focus follows a down on a ring member; a down on a non-member leaves it.
    _ = sess.pointer(.{ .down = P(pb) });
    try testing.expect(ring.focused().? == &b.control);
    _ = sess.pointer(.{ .up = P(pb) });
    _ = sess.pointer(.{ .down = .{ .x = 199, .y = 119 } }); // the panel, not in the ring
    try testing.expect(ring.focused().? == &b.control);
    // A relayout drops the targets and the hovered flag.
    _ = sess.pointer(.{ .move = P(pa) });
    try testing.expect(a.control.sem_state.hovered);
    try sess.resize(200, 120, 0);
    try testing.expect(!a.control.sem_state.hovered);
    try testing.expect(sess.router.hover == null and sess.router.press == null);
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

// ── key-edge proofs ─────────────────────────────────────────────────────────────────────────────
const KeyEdge = key_mod.KeyEdge;
const Keystroke = key_mod.Keystroke;
const Key = key_mod.Key;

/// A recording edge consumer. Every consumer switches exhaustively on `action`, with no `else`.
const Rec = struct {
    tb: TextBlock,
    downs: u32 = 0,
    repeats: u32 = 0,
    ups: u32 = 0,
    synth_ups: u32 = 0,
    accept: bool = true,
    fn onEdge(c: *Control, e: KeyEdge) bool {
        const self: *Rec = @fieldParentPtr("tb", @as(*TextBlock, @fieldParentPtr("control", c)));
        switch (e.action) {
            .down => {
                self.downs += 1;
                return self.accept;
            },
            .repeat => {
                self.repeats += 1;
                return true;
            },
            .up => {
                self.ups += 1;
                if (e.synthetic) self.synth_ups += 1;
                return true;
            },
        }
    }
    fn init(self: *Rec) void {
        self.* = .{ .tb = TextBlock.init("") };
        self.tb.control.on_key_edge = onEdge;
    }
    fn ctl(self: *Rec) *Control {
        return &self.tb.control;
    }
};

fn kev(key: Key, action: key_mod.KeyAction) KeyEdge {
    return .{ .key = key, .action = action };
}

test "key edges: an up goes to the control that consumed the down, not the one focused now" {
    var a: Rec = undefined;
    a.init();
    var b: Rec = undefined;
    b.init();
    const items = [_]*Control{ a.ctl(), b.ctl() };
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    try testing.expect(sess.keyEdge(kev(.w, .down)));
    ring.move(1);
    try testing.expect(sess.keyEdge(kev(.w, .repeat)));
    try testing.expect(sess.keyEdge(kev(.w, .up)));
    try testing.expectEqual(@as(u32, 1), a.downs);
    try testing.expectEqual(@as(u32, 1), a.repeats);
    try testing.expectEqual(@as(u32, 1), a.ups);
    try testing.expectEqual(@as(u32, 0), b.downs + b.repeats + b.ups);
}

test "key edges: blur releases every held key to its holder as a synthetic up, and a later real up is dropped" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    _ = sess.keyEdge(kev(.w, .down));
    _ = sess.keyEdge(kev(.space, .down));
    sess.hostFocus(false);
    try testing.expectEqual(@as(u32, 2), a.ups);
    try testing.expectEqual(@as(u32, 2), a.synth_ups);
    try testing.expect(!sess.keyEdge(kev(.w, .up)));
    try testing.expect(!sess.keyEdge(kev(.space, .up)));
    try testing.expectEqual(@as(u32, 2), a.ups);
}

test "key edges: an unpaired up reaches nobody; down then up reaches the consumer twice" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    try testing.expect(!sess.keyEdge(kev(.a, .up)));
    try testing.expectEqual(@as(u32, 0), a.ups);
    try testing.expect(sess.keyEdge(kev(.a, .down)));
    try testing.expect(sess.keyEdge(kev(.a, .up)));
    try testing.expectEqual(@as(u32, 2), a.downs + a.ups);
    try testing.expectEqual(@as(usize, 0), sess.keys.heldCount());
}

test "key edges: a second down for a held key delivers a synthetic up between the two downs" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    _ = sess.keyEdge(kev(.w, .down));
    _ = sess.keyEdge(kev(.w, .down));
    try testing.expectEqual(@as(u32, 2), a.downs);
    try testing.expectEqual(@as(u32, 1), a.ups);
    try testing.expectEqual(@as(u32, 1), a.synth_ups);
}

test "key edges: an open overlay that owns the keyboard takes no edge; closed, the same edge reaches the control" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var layer = OverlayLayer{};
    var menu = controls.ContextMenu.init(&.{});
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring, .overlay = &layer });
    defer sess.deinit();
    _ = try layer.push(&menu.control, .{ .x = 0, .y = 0, .w = 4, .h = 2 }, null);
    try testing.expect(!sess.keyEdge(kev(.w, .down)));
    try testing.expectEqual(@as(u32, 0), a.downs);
    _ = layer.remove(&menu.control);
    try testing.expect(sess.keyEdge(kev(.w, .down)));
    try testing.expectEqual(@as(u32, 1), a.downs);
}

test "key edges: one channel — a consumed down returns true, a declined one false and is not recorded" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    try testing.expect(sess.keyEdge(kev(.q, .down)));
    a.accept = false;
    try testing.expect(!sess.keyEdge(kev(.e, .down)));
    try testing.expectEqual(@as(usize, 1), sess.keys.heldCount());
}

test "key edges: Tab and Shift-Tab reach only a control that wants_tab, so an edge consumer cannot trap focus" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    // The consumer takes every down it is offered, yet Tab is not offered: the translated Tab moves focus.
    try testing.expect(!sess.keyEdge(kev(.tab, .down)));
    try testing.expect(!sess.keyEdge(.{ .key = .tab, .action = .down, .mods = .{ .shift = true } }));
    try testing.expectEqual(@as(u32, 0), a.downs);
    try testing.expectEqual(@as(usize, 0), sess.keys.heldCount());
    try testing.expect(sess.keyEdge(kev(.q, .down))); // any other key still reaches it
    // A control that asks for Tab (a Repl) is offered it, as `FocusRing.handleKey` offers the translated one.
    a.ctl().wants_tab = true;
    try testing.expect(sess.keyEdge(kev(.tab, .down)));
    try testing.expectEqual(@as(u32, 2), a.downs);
    // ... but never Shift+Tab: it is always the ring's, on the edge channel as on the translated one.
    try testing.expect(!sess.keyEdge(.{ .key = .tab, .action = .down, .mods = .{ .shift = true } }));
    try testing.expectEqual(@as(u32, 2), a.downs);
    try testing.expectEqual(@as(usize, 1), sess.keys.heldCount()); // only the earlier Tab is held
}

var host_ups: u32 = 0;
fn hostHook(_: ?*anyopaque, e: KeyEdge) bool {
    switch (e.action) {
        .down => {},
        .repeat => {},
        .up => host_ups += 1,
    }
    return e.key == .f1;
}

test "key edges: the host hook sees a down before the focused control and is paired like a control" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    host_ups = 0;
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring, .on_key_edge = hostHook });
    defer sess.deinit();
    try testing.expect(sess.keyEdge(kev(.f1, .down)));
    try testing.expectEqual(@as(u32, 0), a.downs); // the hook took it
    try testing.expect(sess.keyEdge(kev(.w, .down))); // declined by the hook, taken by the control
    try testing.expectEqual(@as(u32, 1), a.downs);
    sess.replaceRing(null); // a ring replacement releases both
    try testing.expectEqual(@as(u32, 1), host_ups);
    try testing.expectEqual(@as(u32, 1), a.synth_ups);
}

test "key edges: a root replacement releases the held keys" {
    var a: Rec = undefined;
    a.init();
    const items = [_]*Control{a.ctl()};
    var ring = FocusRing.init(&items);
    var root = TextBlock.init("r");
    var root2 = TextBlock.init("r2");
    var sess = try PixelSession.init(testing.allocator, &root.control, .{ .ring = &ring });
    defer sess.deinit();
    _ = sess.keyEdge(kev(.w, .down));
    sess.replaceRoot(&root2.control);
    try testing.expectEqual(@as(u32, 1), a.synth_ups);
    try testing.expectEqual(@as(usize, 0), sess.keys.heldCount());
}

test "acceptsText: true on a TextInput, false on a Button" {
    const ti = controls.TextInput.init();
    const btn = Button.init("b", &.{});
    try testing.expect(ti.control.acceptsText());
    try testing.expect(!btn.control.acceptsText());
}

/// A TextInput holding "abc" with a Button beside it, in a panel that lives as long as the test.
const TextRow = struct {
    ti: controls.TextInput = undefined,
    btn: Button = undefined,
    kids: [2]*Control = undefined,
    panel: StackPanel = undefined,
    items: [2]*Control = undefined,
    ring: FocusRing = undefined,
    fn init(self: *TextRow) void {
        self.ti = controls.TextInput.init();
        self.ti.setText("abc");
        self.btn = Button.init("b", &.{});
        self.kids = .{ &self.ti.control, &self.btn.control };
        self.panel = StackPanel.init(&self.kids);
        self.items = self.kids;
        self.ring = FocusRing.init(&self.items);
    }
};

test "text_caret: caret at 1 and at 3 differ by exactly two glyph advances, in both looks" {
    inline for (.{ ps_mod.Backend.native, ps_mod.Backend.cell }) |look| {
        var row: TextRow = undefined;
        row.init();
        var sess = try PixelSession.init(testing.allocator, &row.panel.control, .{ .ring = &row.ring, .policy = .{ .override = look } });
        defer sess.deinit();
        try sess.resize(320, 96, 0);
        _ = sess.frame(core.Instant.fromMicros(0));
        const caret = row.ti.control.vtable.text_caret.?;
        row.ti.ed.caret = 1;
        const x1 = caret(&row.ti.control).x;
        row.ti.ed.caret = 3;
        const x3 = caret(&row.ti.control).x;
        const advance: u16 = switch (look) {
            .native => @intCast(sess.metrics.textWidth("a")),
            .cell => 1,
        };
        try testing.expect(advance > 0);
        try testing.expectEqual(2 * advance, x3 - x1);
    }
}

test "textAnchor: in the cell look it is the caret's cell rect times the cell size" {
    var row: TextRow = undefined;
    row.init();
    var sess = try PixelSession.init(testing.allocator, &row.panel.control, .{ .ring = &row.ring, .policy = .{ .override = .cell } });
    defer sess.deinit();
    try sess.resize(320, 96, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    _ = row.ring.focus(&row.ti.control);
    const c = row.ti.control.vtable.text_caret.?(&row.ti.control); // cells
    try testing.expect(c.w > 0 and c.h > 0);
    const cs = sess.cellSize();
    const a = sess.textAnchor().?;
    try testing.expectEqual(@as(u32, c.x) * cs.w, a.x);
    try testing.expectEqual(@as(u32, c.y) * cs.h, a.y);
    try testing.expectEqual(@as(u32, c.w) * cs.w, a.w);
    try testing.expectEqual(@as(u32, c.h) * cs.h, a.h);
}

test "textAnchor: null with a Button focused, non-null with a TextInput focused" {
    var row: TextRow = undefined;
    row.init();
    var sess = try PixelSession.init(testing.allocator, &row.panel.control, .{ .ring = &row.ring });
    defer sess.deinit();
    try sess.resize(320, 96, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    _ = row.ring.focus(&row.btn.control);
    try testing.expect(sess.textAnchor() == null);
    _ = row.ring.focus(&row.ti.control);
    try testing.expect(sess.textAnchor() != null);
}

/// A header line, then a ScrollViewer over 20 rows of which row 10 is a TextInput; the surface is 20 x 8
/// cells, so the viewer (at y = 1) shows 7 rows.
const ScrolledInput = struct {
    rows: [20]TextBlock = undefined,
    ti: controls.TextInput = undefined,
    kids: [20]*Control = undefined,
    inner: StackPanel = undefined,
    sv: controls.ScrollViewer = undefined,
    head: TextBlock = undefined,
    top_kids: [2]*Control = undefined,
    root: StackPanel = undefined,
    items: [1]*Control = undefined,
    ring: FocusRing = undefined,
    fn init(self: *ScrolledInput) void {
        for (&self.rows, 0..) |*r, i| {
            r.* = TextBlock.init(" ");
            self.kids[i] = &r.control;
        }
        self.ti = controls.TextInput.init();
        self.ti.setText("WWW");
        self.kids[10] = &self.ti.control;
        self.inner = StackPanel.init(&self.kids);
        self.sv = controls.ScrollViewer.init(testing.allocator, &self.inner.control);
        self.head = TextBlock.init(" ");
        self.top_kids = .{ &self.head.control, &self.sv.control };
        self.root = StackPanel.init(&self.top_kids);
        self.items = .{&self.ti.control};
        self.ring = FocusRing.init(&self.items);
    }
};

/// The bounding box of the ink (any pixel unlike `bg`) in the pixel rows `[y0, y1)`, or null.
const InkBox = struct { x0: u32, y0: u32, x1: u32, y1: u32 };
fn inkBox(sess: *const PixelSession, bg: u32, y0: u32, y1: u32) ?InkBox {
    const w: u32 = sess.w;
    var box: ?InkBox = null;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            if (sess.pixels()[y * w + x] == bg) continue;
            if (box) |*b| {
                b.x0 = @min(b.x0, x);
                b.x1 = @max(b.x1, x);
                b.y0 = @min(b.y0, y);
                b.y1 = @max(b.y1, y);
            } else box = .{ .x0 = x, .y0 = y, .x1 = x, .y1 = y };
        }
    }
    return box;
}

test "shownRect: a TextInput in a scrolled viewer is where its pixels are, and null once scrolled out" {
    var f: ScrolledInput = undefined;
    f.init();
    defer f.sv.deinit();
    var sess = try PixelSession.init(testing.allocator, &f.root.control, .{ .ring = &f.ring, .policy = .{ .override = .cell } });
    defer sess.deinit();
    const cs = sess.cellSize();
    try sess.resize(@intCast(20 * cs.w), @intCast(8 * cs.h), 0);
    _ = sess.frame(core.Instant.fromMicros(0)); // measure + arrange, so the viewer knows its extent
    f.sv.setScroll(0, 8);
    _ = sess.frame(core.Instant.fromMicros(1));
    const shown = core.shownRect(&f.ti.control).?;
    try testing.expectEqual(@as(u16, 1 + 10 - 8), shown.y); // viewer y + row - scroll, not the arranged y
    try testing.expect(f.ti.control.rect.y != shown.y);
    const bg = sess.pixels()[sess.pixels().len - 1];
    // The only ink in the viewer's rows is the TextInput's, and it lies inside the shown rect.
    const box = inkBox(sess, bg, 1 * cs.h, 8 * cs.h).?;
    try testing.expect(box.y0 >= @as(u32, shown.y) * cs.h and box.y1 < @as(u32, shown.y + shown.h) * cs.h);
    try testing.expect(box.x0 >= @as(u32, shown.x) * cs.w and box.x1 < @as(u32, shown.x + shown.w) * cs.w);
    // Scrolled to the top, row 10 is below the 7 rows shown: nothing of it shows.
    f.sv.setScroll(0, 0);
    _ = sess.frame(core.Instant.fromMicros(2));
    try testing.expect(core.shownRect(&f.ti.control) == null);
    try testing.expect(inkBox(sess, bg, 1 * cs.h, 8 * cs.h) == null);
}

test "textAnchor: moves with the scroll, and is null once the focused TextInput is scrolled out" {
    var f: ScrolledInput = undefined;
    f.init();
    defer f.sv.deinit();
    var sess = try PixelSession.init(testing.allocator, &f.root.control, .{ .ring = &f.ring, .policy = .{ .override = .cell } });
    defer sess.deinit();
    const cs = sess.cellSize();
    try sess.resize(@intCast(20 * cs.w), @intCast(8 * cs.h), 0);
    _ = f.ring.focus(&f.ti.control);
    _ = sess.frame(core.Instant.fromMicros(0)); // measure + arrange, so the viewer knows its extent
    f.sv.setScroll(0, 6);
    _ = sess.frame(core.Instant.fromMicros(1));
    const a6 = sess.textAnchor().?;
    f.sv.setScroll(0, 8);
    _ = sess.frame(core.Instant.fromMicros(2));
    const a8 = sess.textAnchor().?;
    try testing.expectEqual(@as(u32, 2) * cs.h, a6.y - a8.y); // two rows further scrolled, two rows higher
    try testing.expectEqual(a6.x, a8.x);
    f.sv.setScroll(0, 0);
    _ = sess.frame(core.Instant.fromMicros(3));
    try testing.expect(sess.textAnchor() == null);
}

test "PixelSession.key's keystroke parameter is typed" {
    try testing.expect(@typeInfo(@TypeOf(PixelSession.key)).@"fn".param_types[1].? == key_mod.Keystroke);
}

test "routeLoopKey: a scalar above U+00FF reaches a focused TextInput; PageUp (a chord the TextInput leaves) is handled" {
    var ti = controls.TextInput.init();
    const items = [_]*Control{&ti.control};
    var ring = FocusRing.init(&items);
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &ring, Keystroke.char(0x3042), false));
    try testing.expectEqualStrings("\xE3\x81\x82", ti.slice());
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &ring, Keystroke.key(.page_up), false));
    try testing.expectEqualStrings("\xE3\x81\x82", ti.slice());
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &ring, Keystroke.char(0x20AC), false));
    try testing.expectEqualStrings("\xE3\x81\x82\xE2\x82\xAC", ti.slice());
}

var ctx_calls: u32 = 0;
var ctx_last: core.ContextRequest = .{ .x = 0, .y = 0 };
var ctx_answer: bool = true;
fn ctxHook(_: *Control, req: core.ContextRequest) bool {
    ctx_calls += 1;
    ctx_last = req;
    return ctx_answer;
}
fn declineKey(_: *Control, _: Keystroke) bool {
    return false;
}

test "routeLoopKey: the context-request chord is a keyboard request at the focused control's shown bottom-left, hooks walking outward" {
    ctx_calls = 0;
    ctx_answer = true;
    // A focused control with the hook: the request is at the bottom-left of its rect, no hit, keyboard source.
    var tb = controls.TextBlock.init("row");
    tb.control.rect = .{ .x = 2, .y = 3, .w = 5, .h = 2 };
    tb.control.on_context_request = ctxHook;
    const own = [_]*Control{&tb.control};
    var own_ring = FocusRing.init(&own);
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &own_ring, Keystroke.key(.context_menu), false));
    try testing.expectEqual(@as(u32, 1), ctx_calls);
    try testing.expectEqual(@as(u16, 2), ctx_last.x);
    try testing.expectEqual(@as(u16, 5), ctx_last.y);
    try testing.expectEqual(core.ContextRequest.Source.keyboard, ctx_last.source);
    try testing.expect(ctx_last.hit == null);

    // An overlay key owner takes the key exclusively: no request.
    var owner = controls.TextBlock.init("menu");
    owner.control.on_keystroke = declineKey;
    var layer = overlay_mod.OverlayLayer{};
    _ = try layer.push(&owner.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, null);
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(&layer, null, &own_ring, Keystroke.key(.context_menu), false));
    try testing.expectEqual(@as(u32, 1), ctx_calls);

    // A focused TextInput declines the sentinel (nothing inserted); an ancestor's hook gets it, at the
    // input's SHOWN bottom-left inside a scrolled viewer, not its arranged one.
    var f: ScrolledInput = undefined;
    f.init();
    defer f.sv.deinit();
    f.inner.control.on_context_request = ctxHook;
    var sess = try PixelSession.init(testing.allocator, &f.root.control, .{ .ring = &f.ring, .policy = .{ .override = .cell } });
    defer sess.deinit();
    const cs = sess.cellSize();
    try sess.resize(@intCast(20 * cs.w), @intCast(8 * cs.h), 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    f.sv.setScroll(0, 8);
    _ = sess.frame(core.Instant.fromMicros(1));
    const shown = core.shownRect(&f.ti.control).?;
    try testing.expect(f.ti.control.rect.y != shown.y);
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &f.ring, Keystroke.key(.context_menu), false));
    try testing.expectEqual(@as(u32, 2), ctx_calls);
    try testing.expectEqual(shown.x, ctx_last.x);
    try testing.expectEqual(shown.y + shown.h, ctx_last.y);
    try testing.expectEqualStrings("WWW", f.ti.slice());

    // Nothing answers: still handled, no crash, one more offer.
    ctx_answer = false;
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &f.ring, Keystroke.key(.context_menu), false));
    try testing.expectEqual(@as(u32, 3), ctx_calls);
}

// ── damage-clipped repaint ──────────────────────────────────────────────────────────────────────

/// A panel of a button, a bound-pixel `Image`, a label and a second button, a focus ring over the two
/// buttons and an overlay layer: one tree twice (clipped and reference) to compare, step by step.
const Rig = struct {
    const img_w = 80;
    const img_h = 60;
    btn: Button = undefined,
    img: controls.Image = undefined,
    tb: TextBlock = undefined,
    btn2: Button = undefined,
    kids: [4]*Control = undefined,
    panel: StackPanel = undefined,
    items: [2]*Control = undefined,
    ring: FocusRing = undefined,
    layer: OverlayLayer = .{},
    pop: Button = undefined,
    pix: [img_w * img_h]u32 = undefined,
    sess: *PixelSession = undefined,

    fn init(self: *Rig, atlas: ?*const ps_mod.GlyphAtlas) !void {
        return self.initScaled(atlas, 0);
    }

    fn initScaled(self: *Rig, atlas: ?*const ps_mod.GlyphAtlas, scale_milli: u32) !void {
        self.btn = Button.init("One", &.{});
        self.img = controls.Image.initSized("screen", img_w, img_h);
        self.tb = TextBlock.init("label");
        self.btn2 = Button.init("Two", &.{});
        self.pop = Button.init("POP", &.{});
        self.layer = .{};
        self.kids = .{ &self.btn.control, &self.img.control, &self.tb.control, &self.btn2.control };
        self.panel = StackPanel.init(&self.kids);
        self.items = .{ &self.btn.control, &self.btn2.control };
        self.ring = FocusRing.init(&self.items);
        for (&self.pix, 0..) |*p, i| p.* = @as(u32, @truncate(i)) *% 0x010203;
        self.img.bindPixels(img_w, img_h, &self.pix);
        self.sess = try PixelSession.init(testing.allocator, &self.panel.control, .{ .ring = &self.ring, .overlay = &self.layer, .atlas = atlas });
        if (scale_milli == 0) try self.sess.resize(320, 240, 0) else try self.sess.resizeScaled(320, 240, scale_milli, true);
    }

    fn deinit(self: *Rig) void {
        self.sess.deinit();
    }

    fn center(c: *const Control) PixelSession.Point {
        return .{ .x = c.rect.x + c.rect.w / 2, .y = c.rect.y + c.rect.h / 2 };
    }
};

const Step = enum { image_frame, hover_btn, hover_img, hover_leave, focus_btn2, blur_host, label_longer, popup_open, popup_close, popup_hover };

fn apply(r: *Rig, step: Step, n: u32) void {
    switch (step) {
        .image_frame => {
            for (&r.pix, 0..) |*p, i| p.* = @as(u32, @truncate(i)) *% 0x010203 +% n *% 0x070707;
            r.img.control.invalidate(.visual);
        },
        .hover_btn => _ = r.sess.pointer(.{ .move = P(Rig.center(&r.btn.control)) }),
        .hover_img => _ = r.sess.pointer(.{ .move = P(Rig.center(&r.img.control)) }),
        .hover_leave => _ = r.sess.pointer(.leave),
        .focus_btn2 => _ = r.ring.focus(&r.btn2.control),
        .blur_host => r.sess.hostFocus(n % 2 == 0),
        .label_longer => {
            r.tb.text.local = if (n % 2 == 0) "label" else "a much longer label than before";
            r.tb.control.invalidate(.measure);
        },
        .popup_open => _ = r.layer.push(&r.pop.control, .{ .x = r.img.control.rect.x + 20, .y = r.img.control.rect.y + 10, .w = 64, .h = 32 }, null) catch unreachable,
        .popup_close => _ = r.layer.remove(&r.pop.control),
        .popup_hover => _ = r.sess.pointer(.{ .move = .{ .x = r.img.control.rect.x + 30, .y = r.img.control.rect.y + 20 } }),
    }
}

/// Run `steps` on a clipped session and on one forced to repaint whole after every step: the pixels must
/// match after each, whatever the clipped one decided to skip.
fn expectSameAsFull(steps: []const Step, atlas: ?*const ps_mod.GlyphAtlas) !void {
    var a: Rig = undefined;
    var b: Rig = undefined;
    try a.init(atlas);
    defer a.deinit();
    try b.init(atlas);
    defer b.deinit();
    var t: u64 = 0;
    _ = a.sess.frame(core.Instant.fromMicros(t));
    _ = b.sess.frame(core.Instant.fromMicros(t));
    try testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels());
    for (steps, 0..) |s, i| {
        t += 1;
        apply(&a, s, @intCast(i));
        apply(&b, s, @intCast(i));
        _ = a.sess.frame(core.Instant.fromMicros(t));
        b.sess.repaintAll();
        _ = b.sess.frame(core.Instant.fromMicros(t));
        testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels()) catch |e| {
            std.debug.print("stale pixels after step {d} ({s})\n", .{ i, @tagName(s) });
            return e;
        };
    }
}

test "damage: an Image-only invalidation repaints just the Image's cells and equals a full repaint" {
    var a: Rig = undefined;
    try a.init(null);
    defer a.deinit();
    try testing.expectEqual(PixelSession.FrameResult.painted, a.sess.frame(core.Instant.fromMicros(0)));
    const first = a.sess.damage();
    try testing.expectEqual(@as(u32, 320), first.w); // a first frame is the whole surface
    try testing.expectEqual(@as(u32, 240), first.h);
    apply(&a, .image_frame, 1);
    try testing.expectEqual(PixelSession.FrameResult.painted, a.sess.frame(core.Instant.fromMicros(1)));
    const d = a.sess.damage();
    const r = a.img.control.rect;
    const cs = a.sess.cellSize();
    // Covers the image, is cell aligned, and is nothing like the surface.
    try testing.expect(d.x <= r.x and d.y <= r.y and d.x + d.w >= r.x + r.w and d.y + d.h >= r.y + r.h);
    try testing.expect(d.x % cs.w == 0 and d.y % cs.h == 0);
    try testing.expect(d.x + d.w - (r.x + r.w) < cs.w and d.y + d.h - (r.y + r.h) < cs.h);
    try testing.expect(d.w * d.h < 320 * 240 / 2);
    try expectSameAsFull(&.{ .image_frame, .image_frame, .image_frame }, null);
}

const Sigl = @import("../reactivity/reactivity.zig").Signal;

/// A status line bound to a signal, set from printed text each update: `alternate` flips between two buffers (the pattern a
/// `Signal` slice needs), otherwise one buffer is rewritten in place under the slice the signal still holds.
const StatusRig = struct {
    sig: Sigl([]const u8) = Sigl([]const u8).init(""),
    tb: TextBlock = TextBlock.init(""),
    btn: Button = Button.init("Click me", &.{}),
    kids: [2]*Control = undefined,
    panel: StackPanel = undefined,
    sess: *PixelSession = undefined,
    buf: [2][128]u8 = undefined,
    bi: u1 = 0,

    fn init(self: *StatusRig, scale_milli: u32) !void {
        self.* = .{};
        try self.tb.bindText(&self.sig);
        self.sig.set("keys held: 0  clicks: 0  paused: 0  slider: 0  scroll: 0");
        self.kids = .{ &self.btn.control, &self.tb.control };
        self.panel = StackPanel.init(&self.kids);
        self.sess = try PixelSession.init(testing.allocator, &self.panel.control, .{});
        try self.sess.resizeScaled(1080, 432, scale_milli, true);
    }

    fn set(self: *StatusRig, i: usize, alternate: bool) void {
        if (alternate) self.bi ^= 1;
        self.sig.set(std.mem.print(&self.buf[self.bi], "keys held: {d}  clicks: {d}  paused: {d}  slider: {d}  scroll: {d}", .{ i % 2, i % 3, (i / 2) % 2, i % 7, i % 10 }) catch "x");
    }
};

/// Updates the status line `n` times on a clipped session and on one forced to repaint whole after each; the pixels must match.
fn statusStaleCount(scale_milli: u32, alternate: bool, n: usize) !u32 {
    var a: StatusRig = undefined;
    var b: StatusRig = undefined;
    try a.init(scale_milli);
    defer a.sess.deinit();
    try b.init(scale_milli);
    defer b.sess.deinit();
    _ = a.sess.frame(core.Instant.fromMicros(0));
    _ = b.sess.frame(core.Instant.fromMicros(0));
    var stale: u32 = 0;
    for (1..n) |i| {
        a.set(i, alternate);
        b.set(i, alternate);
        _ = a.sess.frame(core.Instant.fromMicros(i));
        b.sess.repaintAll();
        _ = b.sess.frame(core.Instant.fromMicros(i));
        if (!std.mem.eql(u32, a.sess.pixels(), b.sess.pixels())) stale += 1;
    }
    return stale;
}

test "damage: a bound status line set from alternating buffers repaints at every scale" {
    for ([_]u32{ 1000, 1500, 2000, 2250, 3000 }) |sc| try testing.expectEqual(@as(u32, 0), try statusStaleCount(sc, true, 60));
}

test "damage: a signal set from a buffer rewritten in place is not told of a same-length change (the hazard Signal.set documents)" {
    try testing.expect(try statusStaleCount(2250, false, 60) > 0);
}

test "damage: a label change and image frames equal a full repaint at every scale" {
    for ([_]u32{ 1000, 1250, 1500, 1750, 2000, 2250, 2500, 3000 }) |sc| {
        var a: Rig = undefined;
        var b: Rig = undefined;
        try a.initScaled(null, sc);
        defer a.deinit();
        try b.initScaled(null, sc);
        defer b.deinit();
        var t: u64 = 0;
        _ = a.sess.frame(core.Instant.fromMicros(t));
        _ = b.sess.frame(core.Instant.fromMicros(t));
        for (0..40) |i| {
            t += 1;
            const st: Step = if (i % 2 == 0) .label_longer else .image_frame;
            apply(&a, st, @intCast(i));
            apply(&b, st, @intCast(i));
            _ = a.sess.frame(core.Instant.fromMicros(t));
            b.sess.repaintAll();
            _ = b.sess.frame(core.Instant.fromMicros(t));
            testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels()) catch |e| {
                std.debug.print("scale {d} step {d} {s} damage {any}\n", .{ sc, i, @tagName(st), a.sess.damage() });
                return e;
            };
        }
    }
}

const all_steps = [_]Step{
    .hover_btn,   .hover_img,    .hover_leave, .focus_btn2,   .blur_host,
    .blur_host,   .label_longer, .image_frame, .label_longer, .image_frame,
    .popup_open,  .image_frame,  .popup_hover, .hover_leave,  .image_frame,
    .popup_close, .image_frame,  .hover_btn,   .popup_open,   .popup_close,
};

test "damage: hover, focus, host focus, a label change and the overlay open and close never leave stale pixels" {
    try expectSameAsFull(&all_steps, null);
}

test "damage: an atlas run that starts before the clip falls back to a whole repaint, never missing ink" {
    const atlas = &@import("glyph_atlas.zig").test_atlas;
    const Tree = struct {
        spacer: controls.Image = controls.Image.initSized("s", 4, 5),
        label: TextBlock = TextBlock.init("iWiW"),
        live: controls.Image = controls.Image.initSized("v", 40, 20),
        pix_s: [4 * 5]u32 = @splat(0x00112233),
        pix_l: [40 * 20]u32 = @splat(0x00445566),
        kids: [3]*Control = undefined,
        panel: StackPanel = undefined,
        sess: *PixelSession = undefined,
        fn init(self: *@This()) !void {
            self.* = .{};
            self.spacer.bindPixels(4, 5, &self.pix_s); // a placeholder Image measures text through a null context
            self.live.bindPixels(40, 20, &self.pix_l);
            self.kids = .{ &self.spacer.control, &self.label.control, &self.live.control };
            self.panel = StackPanel.init(&self.kids);
            self.sess = try PixelSession.init(testing.allocator, &self.panel.control, .{ .atlas = atlas });
            try self.sess.resize(64, 48, 0);
        }
    };
    var a: Tree = undefined;
    var b: Tree = undefined;
    try a.init();
    defer a.sess.deinit();
    try b.init();
    defer b.sess.deinit();
    _ = a.sess.frame(core.Instant.fromMicros(0));
    _ = b.sess.frame(core.Instant.fromMicros(0));
    // The label sits across a cell boundary, so the live view's snapped clip begins inside its text line.
    const cs = a.sess.cellSize();
    try testing.expect(a.label.control.rect.y % cs.h != 0);
    try testing.expect(a.live.control.rect.y > a.label.control.rect.y);
    a.live.control.invalidate(.visual);
    b.live.control.invalidate(.visual);
    _ = a.sess.frame(core.Instant.fromMicros(1));
    b.sess.repaintAll();
    _ = b.sess.frame(core.Instant.fromMicros(1));
    try testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels());
    try testing.expectEqual(@as(u32, 48), a.sess.damage().h); // widened to the whole surface by the fallback
    try testing.expectEqual(@as(u32, 64), a.sess.damage().w);
}

test "damage: a clipped paint equals the full paint inside the clip and leaves every pixel outside it alone" {
    var a: Rig = undefined;
    try a.init(null);
    defer a.deinit();
    _ = a.sess.frame(core.Instant.fromMicros(0));
    const s = a.sess;
    const full = try testing.allocator.dupe(u32, s.pixels());
    defer testing.allocator.free(full);
    // A clip that cuts the image, the label and a button: cell aligned, not the whole surface.
    const clip = ps_mod.PixelRect{ .x = 16, .y = 32, .w = 96, .h = 112 };
    const sentinel: u32 = 0x00A5A5A5;
    @memset(s.buf, sentinel);
    var y = clip.y;
    while (y < clip.y + clip.h) : (y += 1) @memset(s.buf[y * s.w + clip.x ..][0..clip.w], s.ptheme.bg);
    var ps = s.surface();
    var adapter = ps_mod.CellAdapter{ .ps = &ps, .surface = s.cells.? };
    ps_mod.paintSurfaceClipped(s.root, &ps, &s.theme, &adapter, clip);
    var inside_ink = false;
    for (s.pixels(), 0..) |px, i| {
        const x: u32 = @intCast(i % s.w);
        const yy: u32 = @intCast(i / s.w);
        if (clip.contains(x, yy)) {
            try testing.expectEqual(full[i], px);
            if (px != s.ptheme.bg) inside_ink = true;
        } else try testing.expectEqual(sentinel, px);
    }
    try testing.expect(inside_ink);
}

test "damage: a resize, a look switch, a layout change and an overlay change each damage the whole surface" {
    var a: Rig = undefined;
    try a.init(null);
    defer a.deinit();
    _ = a.sess.frame(core.Instant.fromMicros(0));
    apply(&a, .image_frame, 1);
    _ = a.sess.frame(core.Instant.fromMicros(1));
    try testing.expect(a.sess.damage().h < 240);
    // Layout change: the label grows.
    apply(&a, .label_longer, 1);
    _ = a.sess.frame(core.Instant.fromMicros(2));
    try testing.expectEqual(@as(u32, 320), a.sess.damage().w);
    try testing.expectEqual(@as(u32, 240), a.sess.damage().h);
    apply(&a, .image_frame, 2);
    _ = a.sess.frame(core.Instant.fromMicros(3));
    try testing.expect(a.sess.damage().h < 240);
    // Resize.
    try a.sess.resize(200, 160, 0);
    _ = a.sess.frame(core.Instant.fromMicros(4));
    try testing.expectEqual(@as(u32, 200), a.sess.damage().w);
    try testing.expectEqual(@as(u32, 160), a.sess.damage().h);
    apply(&a, .image_frame, 3);
    _ = a.sess.frame(core.Instant.fromMicros(5));
    try testing.expect(a.sess.damage().h < 160);
    // Look switch.
    a.sess.setPolicy(.{ .override = .cell });
    _ = a.sess.frame(core.Instant.fromMicros(6));
    try testing.expectEqual(@as(u32, 200), a.sess.damage().w);
    // The cell look is whole-surface every frame.
    a.img.control.invalidate(.visual);
    _ = a.sess.frame(core.Instant.fromMicros(7));
    try testing.expectEqual(@as(u32, 200), a.sess.damage().w);
    try testing.expectEqual(@as(u32, 160), a.sess.damage().h);
    // An overlay change: the entry sits over the image, whose damage alone would not cover it.
    a.sess.setPolicy(.{});
    _ = a.sess.frame(core.Instant.fromMicros(8));
    apply(&a, .popup_open, 0);
    _ = a.sess.frame(core.Instant.fromMicros(9));
    try testing.expectEqual(@as(u32, 200), a.sess.damage().w);
}

test "damage: scrolling and a repaint of a control inside a scroll viewer match a full repaint" {
    const Sv = struct {
        labels: [14]TextBlock = undefined,
        kids: [14]*Control = undefined,
        content: StackPanel = undefined,
        sv: controls.ScrollViewer = undefined,
        img: controls.Image = undefined,
        top: [2]*Control = undefined,
        root: StackPanel = undefined,
        sess: *PixelSession = undefined,
        fn init(self: *@This()) !void {
            for (&self.labels, 0..) |*l, i| {
                l.* = TextBlock.init(if (i % 2 == 0) "even row of text" else "odd row of more text");
                self.kids[i] = &l.control;
            }
            self.content = StackPanel.init(&self.kids);
            self.sv = controls.ScrollViewer.init(testing.allocator, &self.content.control);
            self.img = controls.Image.initSized("x", 8, 8);
            self.top = .{ &self.img.control, &self.sv.control };
            self.root = StackPanel.init(&self.top);
            self.sess = try PixelSession.init(testing.allocator, &self.root.control, .{});
            try self.sess.resize(200, 120, 0);
        }
        fn deinit(self: *@This()) void {
            self.sess.deinit();
            self.sv.deinit();
        }
    };
    var a: Sv = undefined;
    var b: Sv = undefined;
    try a.init();
    defer a.deinit();
    try b.init();
    defer b.deinit();
    _ = a.sess.frame(core.Instant.fromMicros(0));
    _ = b.sess.frame(core.Instant.fromMicros(0));
    try testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels());
    var t: u64 = 0;
    const scrolls = [_]u16{ 7, 16, 23, 40, 0, 31 };
    for (scrolls) |sy| {
        t += 1;
        inline for (.{ &a, &b }) |r| {
            r.sv.setScroll(0, sy);
            r.labels[3].control.invalidate(.visual);
        }
        _ = a.sess.frame(core.Instant.fromMicros(t));
        b.sess.repaintAll();
        _ = b.sess.frame(core.Instant.fromMicros(t));
        try testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels());
        // A lone repaint of a label in the viewer: the viewer's rect, never the label's unscrolled rect.
        t += 1;
        inline for (.{ &a, &b }) |r| {
            // Same width, different ink: a visual change that needs no relayout.
            r.labels[5].text.local = if (sy % 2 == 0) "even row of text" else "EVEN ROW OF TEXT";
            r.labels[5].control.invalidate(.visual);
        }
        _ = a.sess.frame(core.Instant.fromMicros(t));
        b.sess.repaintAll();
        _ = b.sess.frame(core.Instant.fromMicros(t));
        try testing.expectEqualSlices(u32, b.sess.pixels(), a.sess.pixels());
    }
}

test "atlas face: every control that measures text at paint time paints without a null measure context" {
    const atlas = &@import("glyph_atlas.zig").test_atlas;
    var btn = Button.init("Go", &.{});
    var img = controls.Image.init("alt");
    var av = controls.Avatar.init("AB");
    var tb = TextBlock.init("hi");
    var gb = controls.GroupBox.init("T", &tb.control);
    var pag = controls.Pagination.init(5, 2);
    var tp = controls.TimePicker.init(10, 30);
    var ti = controls.TextInput.init();
    ti.setText("abc");
    ti.ed.anchor = 0;
    ti.ed.caret = 2;
    var bc = controls.Breadcrumb.init(&.{ .{ .label = "a" }, .{ .label = "b" } });
    var rt = controls.RichText.init(&.{.{ .text = "run" }});
    var tc = controls.TabControl.init(&.{ .{ .title = "One", .content = &btn.control }, .{ .title = "Two", .content = &av.control } });
    var kids = [_]*Control{ &img.control, &av.control, &gb.control, &pag.control, &tp.control, &ti.control, &bc.control, &rt.control, &tc.control };
    var panel = StackPanel.init(&kids);
    var sess = try PixelSession.init(testing.allocator, &panel.control, .{ .atlas = atlas });
    defer sess.deinit();
    try sess.resize(320, 400, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
}

// ── the pointer stream: capture, pairing, the wheel (pointer-model.md items 2-6) ──────────────────

const Recorder = @import("../input/pointer_testing.zig").Recorder;

/// A recording control and a Button in one panel, in the native look at 200 x 120.
const PtrRig = struct {
    rec: Recorder = undefined,
    btn: Button = undefined,
    kids: [2]*Control = undefined,
    panel: StackPanel = undefined,
    sess: *PixelSession = undefined,

    fn init(self: *PtrRig, policy: ps_mod.BackendPolicy) !void {
        self.rec = Recorder.init();
        self.rec.want = .{ .w = 60, .h = 30 };
        self.rec.control.actions = &.{.{ .verb = .invoke, .handler = hitA }};
        self.btn = Button.init("BBBB", &.{.{ .verb = .invoke, .handler = hitB }});
        self.kids = .{ &self.rec.control, &self.btn.control };
        self.panel = StackPanel.init(&self.kids);
        self.sess = try PixelSession.init(testing.allocator, &self.panel.control, .{ .policy = policy });
        try self.sess.resize(200, 120, 0);
        _ = self.sess.frame(core.Instant.fromMicros(0));
        hits_a = 0;
        hits_b = 0;
    }

    fn deinit(self: *PtrRig) void {
        self.sess.deinit();
    }

    fn mid(c: *const Control) pointer_mod.Sample {
        return .{ .x = c.rect.x + c.rect.w / 2, .y = c.rect.y + c.rect.h / 2 };
    }
};

test "PixelSession pointer: a consumed press reaches one control relative to its shown origin and runs no click; a Button's runs once" {
    var rig: PtrRig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const s = rig.sess;
    const rec = &rig.rec;
    const r = rec.control.rect;
    const rx: i32 = r.x;
    const ry: i32 = r.y;

    const d = s.pointer(.{ .down = .{ .x = rx + 5, .y = ry + 7 } });
    try testing.expect(d.consumed and d.captured);
    const m = s.pointer(.{ .move = .{ .x = -9, .y = -4 } });
    try testing.expect(m.consumed and m.captured);
    const u = s.pointer(.{ .up = .{ .x = 190, .y = 110 } });
    try testing.expect(u.consumed and !u.captured);
    try testing.expectEqual(@as(u32, 0), hits_a); // no click ran

    const di = rec.find(.down, 0).?;
    try testing.expectEqual(@as(i32, 5), rec.log[di].x);
    try testing.expectEqual(@as(i32, 7), rec.log[di].y);
    const mi = rec.find(.move, di).?;
    try testing.expectEqual(-9 - rx, rec.log[mi].x);
    try testing.expectEqual(-4 - ry, rec.log[mi].y);
    const ui = rec.find(.up, mi).?;
    try testing.expectEqual(190 - rx, rec.log[ui].x);
    try testing.expectEqual(@as(usize, 1), rec.count(.up));

    // The same press on a control that takes none is the click gesture, unchanged.
    rec.take_down = false;
    _ = s.pointer(.{ .down = .{ .x = rx + 5, .y = ry + 7 } });
    const unconsumed = s.pointer(.{ .up = .{ .x = rx + 5, .y = ry + 7 } });
    try testing.expect(!unconsumed.consumed);
    try testing.expectEqual(@as(u32, 1), hits_a);
    const b = PtrRig.mid(&rig.btn.control);
    const bd = s.pointer(.{ .down = b });
    try testing.expect(!bd.consumed and !bd.captured);
    _ = s.pointer(.{ .up = .{ .x = b.x, .y = b.y } });
    try testing.expectEqual(@as(u32, 1), hits_b);
}

test "PixelSession pointer: hostFocus(false) mid-capture delivers one synthetic up, and a later real up delivers nothing" {
    var rig: PtrRig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const s = rig.sess;
    const rec = &rig.rec;
    const p = PtrRig.mid(&rec.control);
    _ = s.pointer(.{ .down = p });
    try testing.expectEqual(@as(usize, 0), rec.count(.up));
    s.hostFocus(false);
    try testing.expectEqual(@as(usize, 1), rec.count(.up));
    try testing.expect(rec.log[rec.find(.up, 0).?].synthetic);
    try testing.expect(s.router.capture == null);
    const n = rec.n;
    const late = s.pointer(.{ .up = p });
    try testing.expect(!late.consumed and !late.captured);
    try testing.expectEqual(n, rec.n);
    try testing.expectEqual(@as(usize, 1), rec.count(.up));
}

test "PixelSession pointer: every enter has one leave across leave, resize, setPolicy and replaceRoot" {
    var rig: PtrRig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const s = rig.sess;
    const rec = &rig.rec;
    const p = PtrRig.mid(&rec.control);
    _ = s.pointer(.{ .move = p });
    try testing.expectEqual(@as(usize, 1), rec.count(.enter));
    _ = s.pointer(.{ .move = .{ .x = p.x + 1, .y = p.y } }); // inside: a move, not another enter
    try testing.expectEqual(@as(usize, 1), rec.count(.enter));
    _ = s.pointer(.leave);
    try testing.expectEqual(@as(usize, 1), rec.count(.leave));
    _ = s.pointer(.{ .move = p });
    try s.resize(200, 120, 0);
    try testing.expectEqual(@as(usize, 2), rec.count(.leave));
    _ = s.frame(core.Instant.fromMicros(1));
    // The pointer is not re-entered until it moves again.
    try testing.expectEqual(@as(usize, 2), rec.count(.enter));
    _ = s.pointer(.{ .move = p });
    s.setPolicy(.{ .override = .cell });
    try testing.expectEqual(@as(usize, 3), rec.count(.leave));
    _ = s.frame(core.Instant.fromMicros(2));
    const q = PtrRig.mid(&rec.control);
    const cz = s.cellSize();
    _ = s.pointer(.{ .move = .{ .x = q.x * @as(i32, @intCast(cz.w)), .y = q.y * @as(i32, @intCast(cz.h)) } });
    try testing.expectEqual(@as(usize, 4), rec.count(.enter));
    var other = Button.init("other", &.{});
    s.replaceRoot(&other.control);
    try testing.expectEqual(@as(usize, 4), rec.count(.leave));
    try testing.expectEqual(rec.count(.enter), rec.count(.leave));
}

test "PixelSession pointer: capture survives a relayout and local coordinates are recomputed" {
    var rig: PtrRig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const s = rig.sess;
    const rec = &rig.rec;
    // A gap above the recording control: growing it shifts the control down.
    var gap = Recorder.init();
    gap.want = .{ .w = 60, .h = 10 };
    gap.control.on_pointer_event = null;
    gap.control.on_wheel = null;
    var kids = [_]*Control{ &gap.control, &rec.control };
    var panel = StackPanel.init(&kids);
    s.replaceRoot(&panel.control);
    _ = s.frame(core.Instant.fromMicros(1));
    const y0 = rec.control.rect.y;
    const p = PtrRig.mid(&rec.control);
    _ = s.pointer(.{ .down = p });
    const di = rec.find(.down, 0).?;
    try testing.expectEqual(@as(i32, p.y) - y0, rec.log[di].y);

    gap.want = .{ .w = 60, .h = 30 };
    gap.control.invalidate(.measure);
    _ = s.frame(core.Instant.fromMicros(2));
    const y1 = rec.control.rect.y;
    try testing.expect(y1 > y0);
    const mv = s.pointer(.{ .move = .{ .x = p.x, .y = p.y } });
    try testing.expect(mv.captured and mv.consumed);
    try testing.expectEqual(@as(usize, 1), rec.count(.down));
    try testing.expectEqual(@as(usize, 0), rec.count(.up));
    const mi = rec.find(.move, di).?;
    try testing.expectEqual(@as(i32, p.y) - y1, rec.log[mi].y);
}

test "PixelSession pointer: a wheel goes to the inner scroller until it declines, then the outer; both declining is not consumed" {
    var inner = Recorder.init();
    inner.room = 2;
    inner.want = .{ .w = 60, .h = 40 };
    var kids = [_]*Control{&inner.control};
    var outer = Recorder.init();
    outer.kids = &kids;
    outer.inset = 5;
    outer.room = 1;
    var sess = try PixelSession.init(testing.allocator, &outer.control, .{});
    defer sess.deinit();
    try sess.resize(200, 120, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    const p = PtrRig.mid(&inner.control);
    const w = PixelSession.PointerInput{ .wheel = .{ .x = p.x, .y = p.y, .dy = 360 } };
    try testing.expect(sess.pointer(w).consumed);
    try testing.expect(sess.pointer(w).consumed);
    try testing.expect(sess.pointer(w).consumed); // the inner is out of room: the outer takes it
    try testing.expect(!sess.pointer(w).consumed); // both decline: left to the host
    try testing.expectEqual(@as(u32, 4), inner.wheel_calls);
    try testing.expectEqual(@as(u32, 2), outer.wheel_calls);
}

test "PixelSession pointer: a cell-look pixel floors into a negative cell" {
    var rig: PtrRig = undefined;
    try rig.init(.{ .override = .cell });
    defer rig.deinit();
    const s = rig.sess;
    const rec = &rig.rec;
    const cs = s.cellSize();
    const r = rec.control.rect;
    _ = s.pointer(.{ .down = .{ .x = @as(i32, r.x) * @as(i32, @intCast(cs.w)), .y = @as(i32, r.y) * @as(i32, @intCast(cs.h)) } });
    _ = s.pointer(.{ .move = .{ .x = -1, .y = -1 } }); // pixel -1 is cell -1, not cell 0
    const mi = rec.find(.move, 0).?;
    try testing.expectEqual(-1 - @as(i32, r.x), rec.log[mi].x);
    try testing.expectEqual(-1 - @as(i32, r.y), rec.log[mi].y);
    _ = s.pointer(.{ .up = .{ .x = -1, .y = -1 } });
}

test "PixelSession pointer: a wheel moves the hover with the content and a layout pass under a still pointer re-resolves it" {
    var f = [2]Recorder{ Recorder.init(), Recorder.init() };
    f[0].want = .{ .w = 100, .h = 60 };
    f[1].want = .{ .w = 100, .h = 60 };
    var kids = [_]*Control{ &f[0].control, &f[1].control };
    var sv = Recorder.init();
    sv.kids = &kids;
    sv.room = 1;
    sv.step = 60;
    sv.control.on_pointer_event = null;
    var sess = try PixelSession.init(testing.allocator, &sv.control, .{});
    defer sess.deinit();
    try sess.resize(200, 60, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    const p = PtrRig.mid(&f[0].control);
    _ = sess.pointer(.{ .move = p });
    try testing.expect(sess.router.hover == &f[0].control);
    const w = sess.pointer(.{ .wheel = .{ .x = p.x, .y = p.y, .dy = 120 } });
    try testing.expect(w.consumed and w.hover_changed);
    try testing.expect(sess.router.hover == &f[1].control);
    try testing.expect(f[1].control.sem_state.hovered and !f[0].control.sem_state.hovered);

    // A relayout under the stationary pointer: the first control shrinks to put itself under it, and the
    // hover follows at the frame with no move.
    sv.scroll = 0;
    f[0].want = .{ .w = 100, .h = 40 };
    f[0].control.invalidate(.measure);
    _ = sess.frame(core.Instant.fromMicros(1));
    try testing.expect(sess.router.hover == &f[0].control);
    try testing.expectEqual(@as(usize, 1), f[1].count(.enter));
    try testing.expectEqual(@as(usize, 1), f[1].count(.leave));
    try testing.expectEqual(@as(usize, 2), f[0].count(.enter));
}

test "key: Up/Down stay in a multi-line text field at its first/last line and still leave a single-line one" {
    const Row = struct {
        a: controls.TextInput = undefined,
        b: controls.TextInput = undefined,
        kids: [2]*Control = undefined,
        panel: StackPanel = undefined,
        items: [2]*Control = undefined,
        ring: FocusRing = undefined,
        fn init(self: *@This()) void {
            self.a = controls.TextInput.init();
            self.b = controls.TextInput.init();
            self.kids = .{ &self.a.control, &self.b.control };
            self.panel = StackPanel.init(&self.kids);
            self.items = .{ &self.a.control, &self.b.control };
            self.ring = FocusRing.init(&self.items);
        }
    };
    var row: Row = undefined;
    row.init();
    var sess = try PixelSession.init(testing.allocator, &row.panel.control, .{ .ring = &row.ring });
    defer sess.deinit();
    try sess.resize(320, 96, 0);
    _ = sess.frame(core.Instant.fromMicros(0));

    // Single-line: Down at its only line is declined by the field: `.declined`, focus stays.
    _ = row.ring.focus(&row.a.control);
    try testing.expectEqual(overlay_mod.LoopKey.declined, sess.key(Keystroke.key(.arrow_down)));
    try testing.expect(row.ring.focused().? == &row.a.control);
    try testing.expectEqual(overlay_mod.LoopKey.declined, sess.key(Keystroke.key(.arrow_up)));
    try testing.expect(row.ring.focused().? == &row.a.control);

    // A multi-line TextArea likewise.
    var ta = controls.TextArea.init();
    try testing.expect(ta.control.vtable.text_multiline.?(&ta.control));
    try testing.expect(row.b.control.vtable.text_multiline == null);
}

test "text: commits to a focused TextInput one scalar at a time; invalid, control and unfocused input insert nothing" {
    var ti = controls.TextInput.init();
    var btn = controls.Button.init("go", &.{});
    var items = [_]*Control{ &ti.control, &btn.control };
    var ring = FocusRing.init(&items);
    var kids = items;
    var stack = controls.StackPanel.init(&kids);
    const sess = try PixelSession.init(testing.allocator, &stack.control, .{ .ring = &ring });
    defer sess.deinit();
    try sess.resize(160, 120, 0);
    _ = ring.focus(&ti.control);
    try testing.expect(sess.textFocused());
    try testing.expectEqual(@as(u32, 2), sess.text("a\xE3\x81\x82"));
    try testing.expectEqualStrings("a\xE3\x81\x82", ti.slice());
    try testing.expectEqual(@as(u32, 0), sess.text("b\xE3\x81")); // truncated: dropped whole, the 'b' included
    try testing.expectEqual(@as(u32, 1), sess.text("\x01c\x7F")); // control characters are not text
    try testing.expectEqualStrings("a\xE3\x81\x82c", ti.slice());
    _ = ring.focus(&btn.control);
    try testing.expect(!sess.textFocused());
    try testing.expectEqual(@as(u32, 0), sess.text("d"));
    try testing.expectEqualStrings("a\xE3\x81\x82c", ti.slice());
}

test "committed PUA text is not a command" {
    var ti = controls.TextInput.init();
    var items = [_]*Control{&ti.control};
    var ring = FocusRing.init(&items);
    const sess = try PixelSession.init(testing.allocator, &ti.control, .{ .ring = &ring });
    defer sess.deinit();
    try sess.resize(160, 120, 0);
    ti.setText("ab");
    try testing.expectEqual(@as(usize, 2), ti.ed.caret);
    _ = sess.text("\u{F004}");
    try testing.expectEqualStrings("ab\u{F004}", ti.slice());
    try testing.expectEqual(@as(usize, 5), ti.ed.caret);
}

test "resizeScaled: the scale sets the dpi and the bitmap face's integer scale; 0 is the reference; huge saturates" {
    var root = controls.TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &root.control, .{});
    defer sess.deinit();
    try sess.resizeScaled(32, 32, 0, true);
    const h1 = sess.metrics.line_height;
    try testing.expectEqual(@as(u16, 0), sess.cfg.dpi);
    try sess.resizeScaled(32, 32, 1500, true); // 1.5 rounds to 2
    try testing.expectEqual(h1 * 2, sess.metrics.line_height);
    try testing.expectEqual(@as(u16, 144), sess.cfg.dpi);
    try sess.resizeScaled(32, 32, 2000, false); // the face is left as it was
    try testing.expectEqual(h1 * 2, sess.metrics.line_height);
    try testing.expectEqual(@as(u16, 192), sess.cfg.dpi);
    try sess.resizeScaled(32, 32, std.math.maxInt(u32), true);
    try testing.expectEqual(ps_mod.max_font_scale * h1, sess.metrics.line_height);
}

// ── 01M970B8K: the face union in a session ──────────────────────────────────────────────────────────

const ga_mod = @import("glyph_atlas.zig");

/// Pixels of `s` that differ from `other`.
fn diffCount(a: []const u32, b: []const u32) usize {
    var n: usize = 0;
    for (a, b) |x, y| {
        if (x != y) n += 1;
    }
    return n;
}

test "atlas session, cell look: the grid draws through the bitmap face, so a text change shows (not a stale frame)" {
    // An atlas session's cell look used to draw nothing (the atlas face's glyph draw was a no-op), leaving
    // whatever the buffer held. The grid keeps a BITMAP face for exactly this.
    var tb = TextBlock.init("AAAA");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{ .atlas = &ga_mod.test_atlas, .policy = .{ .override = .cell } });
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    _ = sess.frame(core.Instant.fromMicros(0));
    try testing.expect(inked(sess, 0, 0, 64, 32)); // glyphs are drawn at all
    const first = try testing.allocator.dupe(u32, sess.pixels());
    defer testing.allocator.free(first);

    tb.text.local = "BBBB";
    tb.control.invalidate(.measure);
    _ = sess.frame(core.Instant.fromMicros(1));
    try testing.expect(diffCount(first, sess.pixels()) > 0); // the new text's glyph pixels replaced the old
    // The cell size is the bitmap grid's (8x16), not the atlas's space advance.
    try testing.expectEqual(@as(u32, 8), sess.cellSize().w);
    try testing.expectEqual(@as(u32, 16), sess.cellSize().h);
}

test "resize: a failing allocation leaves the metrics, the grid and the pointer as they were, and the pending face stays pending" {
    var tb = TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{});
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    const old_h = sess.metrics.line_height;
    const old_cells = sess.cells.?;
    const old_buf = sess.buf;
    sess.setMetrics(ps_mod.scaledBitmapMetrics(ps_mod.font8x16_metrics, 2));
    try testing.expectEqual(old_h, sess.metrics.line_height); // stored, not applied

    // Fail every allocation `resize` could make, in turn: whichever fails, nothing moved.
    var fail_at: usize = 0;
    while (fail_at < 4) : (fail_at += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_at });
        const real = sess.alloc;
        sess.alloc = failing.allocator();
        const r = sess.resize(128, 64, 0);
        sess.alloc = real;
        if (r) |_| {
            // The allocator had room for this many: stop sweeping; the resize succeeded, so the face committed.
            try testing.expectEqual(old_h * 2, sess.metrics.line_height);
            return;
        } else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(old_h, sess.metrics.line_height);
            try testing.expectEqual(@as(u16, 64), sess.w);
            try testing.expectEqual(old_cells.w, sess.cells.?.w);
            try testing.expectEqual(old_cells.h, sess.cells.?.h);
            try testing.expectEqual(old_buf.ptr, sess.buf.ptr);
            try testing.expect(sess.pending_metrics != null);
        }
    }
    return error.TestUnexpectedResult; // the sweep must reach a success: a resize makes at most 3 allocations
}

test "resize: a pending face commits once, and the layout context's generation moves with it" {
    var tb = TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{});
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    const g0 = sess.gate.sched.ctx.generation;
    const h0 = sess.metrics.line_height;
    sess.setMetrics(ps_mod.scaledBitmapMetrics(ps_mod.font8x16_metrics, 2));
    try testing.expectEqual(g0, sess.gate.sched.ctx.generation); // not yet
    // Nothing but a successful `resize` commits it: a policy switch re-derives the context from the OLD face.
    sess.setPolicy(.{});
    try testing.expectEqual(h0, sess.gate.sched.ctx.line_height);
    try testing.expectEqual(h0, sess.metrics.line_height);
    const g1 = sess.gate.sched.ctx.generation;
    try sess.resize(64, 32, 0);
    try testing.expectEqual(h0 * 2, sess.metrics.line_height);
    try testing.expect(sess.pending_metrics == null);
    try testing.expectEqual(g1 +% 1, sess.gate.sched.ctx.generation); // cached sizes re-measure
    try testing.expectEqual(h0 * 2, sess.gate.sched.ctx.line_height); // the context carries the new face
}

test "resizeScaled: a failing resize leaves the old face on the old grid (the face is not committed first)" {
    var tb = TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{});
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    const h1 = sess.metrics.line_height;
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const real = sess.alloc;
    sess.alloc = failing.allocator();
    try testing.expectError(error.OutOfMemory, sess.resizeScaled(64, 32, 2000, true));
    sess.alloc = real;
    try testing.expectEqual(h1, sess.metrics.line_height);
    try testing.expectEqual(h1, sess.cellSize().h);
}

test "pointer wheel: a pixel delta whose line conversion overflows i32 saturates instead of trapping" {
    var tb = TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{ .policy = .{ .override = .cell } });
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    _ = sess.pointer(.{ .wheel = .{ .x = 1, .y = 1, .dx = std.math.maxInt(i32), .dy = std.math.minInt(i32), .unit = .pixel } });
}

test "CellAdapter: an atlas face with a zero space advance still tiles the grid (no divide by zero)" {
    const e = [_]ga_mod.GlyphEntry{};
    const zero_space = ga_mod.GlyphAtlas.init(&e, &.{}, .{
        .sheet = &.{0},
        .sheet_w = 1,
        .sheet_h = 1,
        .fallback = ga_mod.test_atlas.fallback,
        .ascent = 4,
        .space_advance = 0,
    });
    var tb = TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{ .atlas = &zero_space });
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    try testing.expect(sess.cellSize().w >= 1);
    // And a hand-built bitmap face with an empty source box clamps instead of dividing by zero.
    var s = try ps_mod.PixelSurface.init(testing.allocator, 16, 16);
    defer s.deinit(testing.allocator);
    s.metrics = .{ .textWidthFn = ps_mod.font8x8_metrics.textWidthFn, .line_height = 0, .face = .{ .bitmap = .{ .src_w = 0, .src_h = 0, .glyph = ps_mod.font8x8.glyph } } };
    var ad = try ps_mod.CellAdapter.init(testing.allocator, &s);
    defer ad.deinit(testing.allocator);
    ad.flush();
}

test "resizeScaled: a face left pending by a failed call is superseded by a later call that wants none" {
    var tb = TextBlock.init("x");
    const sess = try PixelSession.init(testing.allocator, &tb.control, .{});
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    const h1 = sess.metrics.line_height;
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const real = sess.alloc;
    sess.alloc = failing.allocator();
    try testing.expectError(error.OutOfMemory, sess.resizeScaled(64, 32, 3000, true)); // 3x left pending
    sess.alloc = real;
    try testing.expect(sess.pending_metrics != null);
    // The host has changed its mind (a scale without the bitmap face): the 3x face must not appear.
    try sess.resizeScaled(64, 32, 3000, false);
    try testing.expectEqual(h1, sess.metrics.line_height);
    try sess.resize(64, 32, 0); // nor on a plain resize afterwards
    try testing.expectEqual(h1, sess.metrics.line_height);
}

// ── IME composition (01M972P6X) ─────────────────────────────────────────────────────────────────

/// Two TextInputs and a Button in a ring, in a session of their own.
const TwoFields = struct {
    a: controls.TextInput = undefined,
    b: controls.TextInput = undefined,
    btn: Button = undefined,
    items: [3]*Control = undefined,
    kids: [3]*Control = undefined,
    panel: StackPanel = undefined,
    ring: FocusRing = undefined,
    sess: *PixelSession = undefined,
    fn init(self: *TwoFields) !void {
        self.a = controls.TextInput.init();
        self.b = controls.TextInput.init();
        self.btn = Button.init("b", &.{});
        self.items = .{ &self.a.control, &self.b.control, &self.btn.control };
        self.kids = self.items;
        self.panel = StackPanel.init(&self.kids);
        self.ring = FocusRing.init(&self.items);
        self.sess = try PixelSession.init(testing.allocator, &self.panel.control, .{ .ring = &self.ring });
        try self.sess.resize(320, 120, 0);
        _ = self.sess.frame(core.Instant.fromMicros(0));
    }
    fn deinit(self: *TwoFields) void {
        self.sess.deinit();
    }
};

test "preedit reaches the focused text control; no text control focused answers false" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("に", null));
    try testing.expectEqualStrings("に", f.a.preedit.slice());
    try testing.expect(f.sess.preedit("bad\xE3", null)); // invalid UTF-8 counts as empty
    try testing.expect(!f.a.preedit.active());
    _ = f.ring.focus(&f.btn.control);
    try testing.expect(!f.sess.preedit("に", null));
    f.sess.replaceRing(null);
    try testing.expect(!f.sess.preedit("に", null));
}

test "moving focus clears the owner's preedit at the next frame" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("に", null));
    _ = f.ring.focus(&f.b.control);
    _ = f.sess.frame(core.Instant.fromMicros(1));
    try testing.expect(!f.a.preedit.active());
    try testing.expect(!f.b.preedit.active());
}

test "an internal focus move commits the preedit into the old field and requests a cancel" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    f.a.setText("x");
    try testing.expect(f.sess.preedit("にほ", null));
    _ = f.ring.focus(&f.b.control);
    _ = f.sess.frame(core.Instant.fromMicros(1));
    try testing.expectEqualStrings("xにほ", f.a.slice());
    try testing.expectEqualStrings("", f.b.slice());
    try testing.expect(!f.a.preedit.active());
    try testing.expect(f.sess.takeCompositionCancel());
    try testing.expect(!f.sess.takeCompositionCancel());
}

test "host focus loss clears it" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("に", null));
    f.sess.hostFocus(false);
    try testing.expect(!f.a.preedit.active());
    try testing.expectEqualStrings("", f.a.slice()); // the commit is the platform's to send, never ours
    try testing.expect(!f.sess.takeCompositionCancel());
}

test "host focus loss does not double-insert" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("に", null));
    try testing.expect(f.sess.preedit("", null)); // the platform's order: empty preedit,
    _ = f.sess.text("に"); // the commit,
    f.sess.hostFocus(false); // then focus loss
    try testing.expectEqualStrings("に", f.a.slice());
    try testing.expect(!f.sess.takeCompositionCancel());
}

test "a commit clears it before the text lands" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("に", null));
    _ = f.sess.text("日");
    try testing.expectEqualStrings("日", f.a.slice());
    try testing.expect(!f.a.preedit.active());
    try testing.expect(f.sess.preedit_owner == null);
}

var hook_calls: u32 = 0;
fn countingHook(_: *Control, _: []const u8, _: ?core.PreeditCursor) void {
    hook_calls += 1;
}

test "an owner no longer in the ring is dropped without a call" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    var counting = f.a.control.vtable.*;
    counting.text_preedit = countingHook;
    f.a.control.vtable = &counting;
    hook_calls = 0;
    try testing.expect(f.sess.preedit("に", null));
    try testing.expectEqual(@as(u32, 1), hook_calls);
    // The control leaves the ring (it may be freed): the owner is dropped, never called.
    var rest = [_]*Control{ &f.b.control, &f.btn.control };
    f.ring.replace(&rest);
    _ = f.sess.frame(core.Instant.fromMicros(1));
    try testing.expectEqual(@as(u32, 1), hook_calls);
    try testing.expect(f.sess.preedit_owner == null);
    try testing.expect(!f.sess.takeCompositionCancel());
}

test "preedit is delivered only to a control that accepts text (b11 L3)" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    var v = f.btn.control.vtable.*;
    v.text_preedit = countingHook;
    f.btn.control.vtable = &v;
    _ = f.ring.focus(&f.btn.control); // a control with a text_preedit hook but no text_caret
    try testing.expect(!f.btn.control.acceptsText());
    try testing.expect(!f.sess.preedit("に", null));
}

test "a platform commit of the text a focus move just committed is not typed into the new field (b11 L2)" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("に", null));
    _ = f.ring.focus(&f.b.control);
    try testing.expectEqual(@as(u32, 0), f.sess.text("に")); // same pump, before the frame: the IME's own commit
    try testing.expectEqualStrings("に", f.a.slice());
    try testing.expectEqualStrings("", f.b.slice());
    try testing.expect(f.sess.takeCompositionCancel());
    try testing.expectEqual(@as(u32, 1), f.sess.text("に")); // later typing is real
    try testing.expectEqualStrings("に", f.b.slice());
}

test "a piecewise platform commit of the text a focus move committed is swallowed up to its length (b12 L3)" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("にほん", null));
    _ = f.ring.focus(&f.b.control);
    try testing.expectEqual(@as(u32, 0), f.sess.text("に")); // the IME commits it a scalar at a time
    try testing.expectEqual(@as(u32, 0), f.sess.text("ほ"));
    try testing.expectEqual(@as(u32, 0), f.sess.text("ん"));
    try testing.expectEqualStrings("にほん", f.a.slice());
    try testing.expectEqualStrings("", f.b.slice());
    try testing.expectEqual(@as(u32, 1), f.sess.text("に")); // past its length, typing is real
    try testing.expectEqualStrings("に", f.b.slice());
}

test "a commit that is not the start of what a focus move committed ends the swallow (b12 L3)" {
    var f: TwoFields = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(f.sess.preedit("にほん", null));
    _ = f.ring.focus(&f.b.control);
    try testing.expectEqual(@as(u32, 0), f.sess.text("に"));
    try testing.expectEqual(@as(u32, 1), f.sess.text("x")); // not the next piece: typed
    try testing.expectEqual(@as(u32, 1), f.sess.text("ほ")); // and the swallow is over
    try testing.expectEqualStrings("xほ", f.b.slice());
}

test "PixelSession: systemColorsChanged repaints the system theme from the rewritten colours, with no measure pass" {
    var sys = theme_mod.classic_system_colors;
    var tb = TextBlock.init("hi");
    var sess = try PixelSession.init(testing.allocator, &tb.control, .{ .theme = theme_mod.system_native, .system = &sys });
    defer sess.deinit();
    try sess.resize(64, 32, 0);
    try testing.expectEqual(PixelSession.FrameResult.painted, sess.frame(core.Instant.fromMicros(0)));
    try testing.expectEqual(sys.bg, sess.pixels()[sess.w * 31 + 63]); // the surface clear is the host's bg
    try testing.expectEqual(PixelSession.FrameResult.idle, sess.frame(core.Instant.fromMicros(1)));

    sys.bg = 0x123456; // the host rewrote its colours in place
    sess.systemColorsChanged();
    try testing.expect(!tb.control.needs_measure); // colours only
    try testing.expect(!tb.control.needs_arrange);
    try testing.expectEqual(PixelSession.FrameResult.painted, sess.frame(core.Instant.fromMicros(2)));
    try testing.expectEqual(@as(u32, 0x123456), sess.pixels()[sess.w * 31 + 63]);
}

test "PixelSession: a tree on a fixed theme is byte-identical whatever the host's colours, before and after systemColorsChanged" {
    var other = theme_mod.classic_system_colors;
    other.bg = 0x123456;
    other.fg = 0x654321;
    other.accent = 0x00FF00;
    var t1: Two = undefined;
    t1.init();
    var t2: Two = undefined;
    t2.init();
    var a = try PixelSession.init(testing.allocator, &t1.panel.control, .{ .theme = theme_mod.native });
    defer a.deinit();
    var b = try PixelSession.init(testing.allocator, &t2.panel.control, .{ .theme = theme_mod.native, .system = &other });
    defer b.deinit();
    try a.resize(160, 96, 0);
    try b.resize(160, 96, 0);
    _ = a.frame(core.Instant.fromMicros(0));
    _ = b.frame(core.Instant.fromMicros(0));
    try testing.expectEqualSlices(u32, a.pixels(), b.pixels());
    const snap = try testing.allocator.dupe(u32, b.pixels());
    defer testing.allocator.free(snap);
    other.bg = 0x0A0B0C;
    b.systemColorsChanged();
    _ = b.frame(core.Instant.fromMicros(1));
    try testing.expectEqualSlices(u32, snap, b.pixels());
}

// ── a held press repeats; a press commits a composition (01M9XJFQ0) ───────────────────────────────

/// One TextInput as the whole tree, 40 cells wide (the cell look), holding sixty characters.
const WideField = struct {
    ti: controls.TextInput = undefined,
    items: [1]*Control = undefined,
    ring: FocusRing = undefined,
    sess: *PixelSession = undefined,
    fn init(self: *WideField) !void {
        self.ti = controls.TextInput.init();
        self.ti.setText("012345678901234567890123456789012345678901234567890123456789");
        self.items = .{&self.ti.control};
        self.ring = FocusRing.init(&self.items);
        self.sess = try PixelSession.init(testing.allocator, &self.ti.control, .{ .ring = &self.ring });
        try self.sess.resize(320, 16, 0);
        _ = self.sess.frame(core.Instant.fromMicros(0));
        _ = self.ring.focus(&self.ti.control);
        _ = self.sess.frame(core.Instant.fromMicros(1000));
    }
    fn deinit(self: *WideField) void {
        self.sess.deinit();
    }
    fn press(self: *WideField, kind: pointer_mod.Kind, col: i32) void {
        const cw: i32 = @intCast(self.sess.cellSize().w);
        _ = self.sess.pointerReported(kind, col * cw + 1, 1, .primary, .{ .primary = kind != .up }, .{});
    }
};

fn msAt(ms: u64) core.Instant {
    return core.Instant.fromMicros(ms * 1000);
}

test "a frame repeats a held press, so a drag resting past the field's edge scrolls on a host that has no timer in its controls" {
    var f: WideField = undefined;
    try f.init();
    defer f.deinit();
    try testing.expect(!f.sess.repeating());
    f.press(.down, 10);
    try testing.expect(f.sess.repeating());
    const first0 = f.ti.first;
    const anchor0 = f.ti.ed.caret; // the press put the caret, which a drag keeps as its anchor
    f.press(.move, -5); // past the left edge: a real move only clamps to the first shown boundary
    const clamped = f.ti.ed.caret;
    try testing.expectEqual(first0, clamped);
    // frames: the first starts the wait, one 50 ms later steps, frames inside the interval do not
    _ = f.sess.frame(msAt(100));
    try testing.expectEqual(clamped, f.ti.ed.caret);
    _ = f.sess.frame(msAt(120));
    try testing.expectEqual(clamped, f.ti.ed.caret);
    _ = f.sess.frame(msAt(150));
    try testing.expectEqual(clamped - 1, f.ti.ed.caret);
    _ = f.sess.frame(msAt(199));
    try testing.expectEqual(clamped - 1, f.ti.ed.caret);
    _ = f.sess.frame(msAt(200));
    _ = f.sess.frame(msAt(250));
    try testing.expectEqual(clamped - 3, f.ti.ed.caret);
    try testing.expect(f.ti.first < first0); // and the view followed it
    try testing.expectEqual(@as(?usize, anchor0), f.ti.ed.anchor);
    // the release ends it
    f.press(.up, -5);
    try testing.expect(!f.sess.repeating());
    const at = f.ti.ed.caret;
    _ = f.sess.frame(msAt(400));
    _ = f.sess.frame(msAt(500));
    try testing.expectEqual(at, f.ti.ed.caret);
}

test "a primary press commits a composition into its owner and asks the host to cancel the IME's own" {
    var f: WideField = undefined;
    try f.init();
    defer f.deinit();
    f.ti.setText("abc");
    _ = f.sess.frame(msAt(10));
    try testing.expect(f.sess.preedit("にほ", .{ .start = 6, .end = 6 }));
    try testing.expect(f.sess.preedit_owner != null);
    f.press(.down, 30); // far right of the text: the press lands in the field
    // the composition is committed where it stood, and the press then moves the caret
    try testing.expectEqualStrings("abcにほ", f.ti.slice());
    try testing.expect(!f.ti.preedit.active());
    try testing.expect(f.sess.preedit_owner == null);
    // the platform's own commit of the same text, arriving before the host takes the cancel, is swallowed, not typed twice
    try testing.expectEqual(@as(u32, 0), f.sess.text("にほ"));
    try testing.expectEqualStrings("abcにほ", f.ti.slice());
    try testing.expect(f.sess.takeCompositionCancel());
    try testing.expect(!f.sess.takeCompositionCancel());
    // a secondary press or a press with no composition changes nothing
    f.press(.up, 30);
    try testing.expect(!f.sess.takeCompositionCancel());
    f.press(.down, 2);
    try testing.expect(!f.sess.takeCompositionCancel());
}
