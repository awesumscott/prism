//! `TabControl` — N titled pages, one selected; renders a tab strip (the titles, the selected one
//! highlighted via the theme accent) above the selected page's content (WPF TabControl /
//! SysTabControl32 / GtkNotebook / NSTabView). Left/Right (and `h`/`l`) switch the selected tab.
//!
//! DECISION — only the selected page is live for layout/render/focus. The selected page is the only
//! one measured, arranged, and rendered. But the semantic (a11y) face now also carries the TAB STRIP:
//! each tab title is a `.button` semantic stub with a `.scroll` verb (switch to that tab), so an agent
//! or AT can enumerate all tabs and switch among them without synthesising keystrokes. The selected tab's
//! stub carries `sem_state.selected = true`. The selected page's content is included AFTER the tab stubs
//! in the children slice (so a reader sees: tabs first, then the live page).
//!
//! `childrenFn` returns both stubs + selected page via the `sem_all` scratch array (rebuilt on each call;
//! `children` takes `*Control`, so the walk-time write needs no cast).
//! The tab stubs live in `sem_tabs[0..MAX_TAB_TITLES]`; `sem_all` is `sem_tabs[0..n] ++ [page_ptr]`.
//! Extra tabs beyond `MAX_TAB_TITLES` are excluded from the semantic face only (layout unaffected).

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const text = @import("../text/text.zig"); // for displayWidth — narrow-strip guard in renderFn
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Bound = @import("../reactivity/reactivity.zig").Bound;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const Page = struct { title: []const u8, content: *Control };

/// Cap on the page titles a native backend reads off `widget().items` (a tab strip rarely exceeds it;
/// extra pages still render + switch in the cell projection — only the native title cache is bounded).
pub const MAX_TAB_TITLES = 32;

/// The scroll action offered by each tab stub: switch to that tab. The stub's `ctx` is its `*TabControl`
/// and its index is its offset in `sem_tabs`, so one shared const serves every stub (cap = PUBLIC).
const tab_scroll_action = [1]core.Action{.{ .verb = .scroll, .handler = tabStubSelect }};

fn tabStubSelect(node: *Control, ctx: ?*anyopaque) void {
    const tc: *TabControl = @ptrCast(@alignCast(ctx orelse return));
    const offset = @intFromPtr(node) - @intFromPtr(&tc.sem_tabs);
    const i = offset / @sizeOf(Control);
    if (i < tc.pages.len) tc.selectTab(i);
}

/// A tab stub: its label is the page title it carries as `name`; its chord selects that page (and focuses the TabControl).
const tab_stub_vtable = Control.VTable{
    .measure = core.noopMeasure,
    .arrange = core.noopArrange,
    .render = core.noopRender,
    .children = core.noopChildren,
    .label = tabStubLabel,
    .on_mnemonic = .{ .activate = tabStubMnemonic },
};

fn tabStubLabel(c: *const Control) []const u8 {
    return c.name;
}

fn tabStubMnemonic(c: *Control) void {
    tabStubSelect(c, c.ctx);
}

pub const TabControl = struct {
    control: Control,
    pages: []const Page,
    /// The selected index (clamped to `pages.len - 1` on read): the control's own (`selected.local`) or,
    /// when a `*Signal(usize)` is bound via `bindSelected` for the reactive path, the signal's (`selected.sig`).
    selected: Bound(usize) = Bound(usize).init(0),
    /// The selected tab's cell in the strip, laid over the control's own style (`Control.style`): `fg` inks its label
    /// in place of the accent, `bg` fills the tab. The other tabs and the page keep the control's style; `elevation`
    /// has no effect (the tab frame is the strip's). The focus cue stays above it.
    selected_tab_style: core.Style = .{},
    /// Height of the tab strip in lines (cell ⇒ 1). Resolved in measure from the layout context; read by
    /// `arrangeFn` AND `paintFn` (both via `pageRect` below) — never re-derived independently, so the two
    /// cannot disagree on where the strip ends.
    strip_h: u16 = 1,
    /// Bottom/side inset reserved for a native tab control's FRAME border so the page content sits inside
    /// the frame, not lapping its left/right/bottom edge. Zero in the cell render (no frame); a few px in a pixel
    /// projection: the widest side of the host's measured display inset (`PixelMetrics.tab_display_inset`, win32's
    /// `TCM_ADJUSTRECT`) when it has one, else a 3 px estimate. Resolved in measure from the layout context (like
    /// `strip_h`, which the same inset's `top` replaces); read by `arrangeFn` AND `paintFn` (both via `pageRect`).
    frame_pad: u16 = 0,
    /// Breathing room between the native frame and the page content, on all four sides of the page. The
    /// theme's `PixelMetrics.tab_page_pad` under the same `unit_h > 1` gate as `frame_pad`, else 0, so the
    /// cell projection (and Enix's native-look one) loses nothing per side. Resolved in measure; read by
    /// `arrangeFn`, `paintFn` (via `pageRect`) and win32's `realizeTabPages`.
    page_pad: u16 = 0,
    /// Scratch the descriptor's `items` slice points at — the page titles, repacked from `pages` on each
    /// `widget()` read (the descriptor needs a contiguous `[]const []const u8`; `pages` is a `[]const Page`,
    /// so the titles aren't contiguous). The native backend reads this to `TCM_INSERTITEMW` each tab.
    title_cache: [MAX_TAB_TITLES][]const u8 = undefined,
    /// Per-tab strip spans (" title " widths) in the MEASURE ctx's unit, captured by `measureFn` — the
    /// ONE span source `paintFn` (native strip) and `tabAt` (strip hit-test) both read, so the painted
    /// strip and the hit map cannot drift from each other or from the measured strip width. Tabs past
    /// MAX_TAB_TITLES have no span (they also have no semantic stub / native title). Zero = "never
    /// measured": paintFn falls back to its pad-based width and tabAt reports no hit.
    tab_spans: [MAX_TAB_TITLES]u16 = @splat(0),
    // ── Semantic-face backing for the tab strip ────────────────────────────────────────────────────
    /// Per-tab semantic stub Controls: role=.button, name=title, state.selected=true for the active tab,
    /// actions=[{.scroll}] (switch to this tab). Populated / refreshed in `childrenFn`.
    sem_tabs: [MAX_TAB_TITLES]Control = undefined,
    /// Combined children slice: sem_tabs[0..n] pointers + the selected page pointer. Rebuilt each call.
    sem_all: [MAX_TAB_TITLES + 1]*Control = undefined,

    pub const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .native = .{ .widget = widgetFn }, .paint = paintFn };

    /// Recover the `*TabControl` from its embedded control ONLY if `c` is genuinely one (its vtable matches).
    pub fn fromControl(c: *Control) ?*TabControl {
        return core.downcast(TabControl, c);
    }

    pub fn init(pages: []const Page) TabControl {
        return .{
            .control = .{ .vtable = &vtable, .role = .group, .on_keystroke = onKeystroke, .mnemonics = true },
            .pages = pages,
        };
    }

    /// Bind a `Signal(usize)` as the selected-index source. The signal drives the selection; switching
    /// tabs writes it (so a bound view re-renders reactively). Subscribe the control to it at `.measure`
    /// (a tab change re-lays-out the page). Unsubscribes any PRIOR bound signal first (mirrors
    /// `ComboBox.bindIndex` / `Calendar.bindDay`) so re-binding to a new signal can never leave a stale
    /// subscription on the old one.
    pub fn bindSelected(self: *TabControl, sig: *Signal(usize)) error{TooManySubscribers}!void {
        try self.selected.bind(&self.control, sig, .measure);
        self.selected.local = self.clampIndex(sig.get());
    }

    /// Drop the signal binding (teardown). Call before the `TabControl` — or the bound `Signal` itself —
    /// is freed or its storage reused, so the signal's subscriber list never holds a dangling `*Control`
    /// (a use-after-free the NEXT `sig.set()` would walk into). Falls back to the local `self.selected`
    /// mirror. Mirrors `ComboBox.unbind` / `Calendar.unbindDay`. Safe to call even if `bindSelected` was
    /// never invoked.
    pub fn unbindSelected(self: *TabControl) void {
        self.selected.unbind(&self.control);
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        // Repack the page titles into the contiguous `title_cache` so the descriptor can hand the native
        // backend a `[]const []const u8` (the realize loop `TCM_INSERTITEMW`s each, and the selected index
        // drives `TCM_SETCURSEL`). `@constCast` writes the per-instance scratch — the descriptor is read on
        // the (single-threaded) realize/sync passes, so mutating the cache here is safe.
        const self: *TabControl = @constCast(@fieldParentPtr("control", c));
        const n = @min(self.pages.len, MAX_TAB_TITLES);
        for (self.pages[0..n], 0..) |p, i| self.title_cache[i] = p.title;
        return .{ .payload = .{ .tab = .{ .items = self.title_cache[0..n], .selected = self.selectedIndex() } } };
    }

    fn clampIndex(self: *const TabControl, i: usize) usize {
        if (self.pages.len == 0) return 0;
        return @min(i, self.pages.len - 1);
    }

    fn selectedIndex(self: *const TabControl) usize {
        return self.clampIndex(self.selected.get(null));
    }

    fn selectedPage(self: *const TabControl) ?*Control {
        if (self.pages.len == 0) return null;
        return self.pages[self.selectedIndex()].content;
    }

    fn setSelected(self: *TabControl, i: usize) void {
        const clamped = self.clampIndex(i);
        self.selected.set(clamped);
        if (self.selected.sig == null) { // bound: writing the signal invalidates the subscribers
            self.control.invalidate(.measure); // a tab change re-lays-out the new page
        }
    }

    /// Drive the selection from outside the keyboard path (the native backend calls this when the OS tab
    /// strip fires `TCN_SELCHANGE` — the user clicked a tab). Clamps + takes the same reactive path as a
    /// key switch, so a bound `Signal` updates and the page subtree re-lays-out.
    pub fn selectTab(self: *TabControl, i: usize) void {
        self.setSelected(i);
    }

    /// The one narrow-strip guard `renderFn`, `paintFn` and `tabAt` share: the index of the selected tab when it
    /// must render ALONE at the strip start, because the tabs before it exhaust the strip `[x0, strip_end)`; else
    /// null. Reads the measure-time `tab_spans`, so it only covers the first `MAX_TAB_TITLES` tabs: a selection
    /// past that cap (which has no span) takes the normal left-to-right path in all three, never in only some.
    fn narrowSelected(self: *const TabControl, x0: u32, strip_end: u32) ?usize {
        const sel = self.selectedIndex();
        if (sel == 0 or sel >= @min(self.pages.len, MAX_TAB_TITLES)) return null;
        var sel_start: u32 = x0;
        for (self.tab_spans[0..sel]) |sp| sel_start +|= sp;
        return if (sel_start >= strip_end) sel else null;
    }

    /// Which tab's strip cell contains `(x, y)` — in the control's ARRANGED coordinate space (cells in
    /// a cell layout, pixels in native; the same space `control.rect`/`pointerDown` use), so a host maps
    /// a pointer press to a tab without re-deriving the strip layout (the drift progman's hand-rolled
    /// span math carried: it approximated the cell spans in native, where the painted widths differed).
    /// Reads the measure-time `tab_spans` — the same source the render/paint strips use — and mirrors
    /// the narrow-strip guard: when the selected tab renders alone at the strip start, a strip hit maps
    /// to it. Returns null off the strip (the page area, past the tabs, or before any measure/arrange).
    pub fn tabAt(self: *const TabControl, x: u16, y: u16) ?usize {
        const r = self.control.rect;
        if (r.w == 0 or r.h == 0 or self.pages.len == 0) return null;
        if (y < r.y or y >= r.y +| self.strip_h) return null; // the strip is the top strip_h rows
        const n = @min(self.pages.len, MAX_TAB_TITLES);
        const strip_end = r.x +| r.w;
        // Narrow-strip mirror (renderFn): the selected tab renders ALONE at the strip start when the
        // preceding tabs would push it off-screen — a strip hit inside its span maps to it.
        if (self.narrowSelected(r.x, strip_end)) |sel| {
            const end = @min(r.x +| self.tab_spans[sel], strip_end);
            return if (x >= r.x and x < end) sel else null;
        }
        var cx = r.x;
        for (self.tab_spans[0..n], 0..) |sp, i| {
            if (cx >= strip_end) break;
            const cell_end = @min(cx +| sp, strip_end);
            if (x >= cx and x < cell_end) return i;
            cx = cell_end;
        }
        return null;
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *TabControl = @fieldParentPtr("control", c);
        if (self.pages.len <= 1) return false;
        switch (ks) {
            .text => |cp| switch (cp) {
                'h' => return self.tabPrev(),
                'l' => return self.tabNext(),
                else => return false,
            },
            .chord => |ch| switch (ch.key) {
                .arrow_left => return self.tabPrev(),
                .arrow_right => return self.tabNext(),
                else => return false,
            },
        }
    }

    /// Arrow Left / 'h' (vi-style) — previous tab (clamped, no wrap).
    fn tabPrev(self: *TabControl) bool {
        const cur = self.selectedIndex();
        if (cur > 0) self.setSelected(cur - 1);
        return true;
    }

    /// Arrow Right / 'l' — next tab (clamped, no wrap).
    fn tabNext(self: *TabControl) bool {
        const cur = self.selectedIndex();
        if (cur + 1 < self.pages.len) self.setSelected(cur + 1);
        return true;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TabControl = @fieldParentPtr("control", c);
        // Strip height: bare line_height in the cell projection; + the theme's control_pad in a pixel
        // projection, matching the beveled tab cell `paintFn` actually draws (a raised tab row is taller
        // than the bare glyph — see the `strip_h`/`control_pad` arithmetic `paintFn` used to re-derive on
        // its own). Computed ONCE here: `arrangeFn` and `paintFn` both read this STORED value (through
        // `pageRect` below), never re-deriving it, so the two cannot disagree on where the strip ends.
        // THIRD reader: `tabAt` (the strip hit-test) also reads this field directly — before the
        // `+| m.control_pad` term was added here (01M0XH5MX), `tabAt` used bare `line_height` while
        // `paintFn` already drew `line_height + control_pad`, so the bottom `control_pad` px of every
        // painted tab were dead to clicks. Any future change to this formula must keep `tabAt` in sync.
        self.strip_h = if (ctx.pixel) |m| ctx.line_height +| m.control_pad else ctx.line_height;
        // A native tab control draws a frame with a border; reserve a few px at the bottom (+ sides) so the
        // content sits inside it. Zero in the cell render (unit_h == 1 ⇒ no frame).
        self.frame_pad = if (ctx.unit_h > 1) 3 else 0;
        self.page_pad = if (ctx.unit_h > 1) (if (ctx.pixel) |m| m.tab_page_pad else 0) else 0;
        // A native host that measured the real control (`PixelMetrics.tab_display_inset`, win32's `TCM_ADJUSTRECT`) replaces
        // both estimates: the strip is the display rect's top inset and the frame its widest other side (one value, as
        // `pageRect` insets left/right/bottom alike). The estimates stay for the drawn projections, whose strip `paintFn` draws.
        if (ctx.unit_h > 1) if (ctx.pixel) |m| if (m.tab_display_inset) |d| {
            self.strip_h = d.top;
            self.frame_pad = @max(d.left, @max(d.right, d.bottom));
        };
        // GEOMETRY REACH — the control's own MEASURED height (`reserve_h +| page_h` below) grows by
        // `control_pad` (via `strip_h`, above) under ANY pixel context, not just win32: Enix's own
        // native-look projection (`pixel_surface.layoutContextNative`, used by prism_windowed.zig /
        // uvedit_ui.zig) sets `ctx.pixel` non-null too. `frame_pad`'s extra few px is narrower: it only
        // fires when `ctx.unit_h > 1`, which `layoutContextNative` never sets (always 1) — only win32's
        // own `layoutPx` (unit_h = the real GDI line height) does, so `frame_pad` reaches ONLY the win32
        // backend, where it also shifts `realizeTabPages`'s non-selected-page geometry (win32.zig).
        // Tab strip width = sum of "[ title ]"-style cells across all titles (so a native strip /
        // the cell strip both fit); the page area gets the avail minus the strip height + frame inset.
        // Each tab's span is captured into `tab_spans` — the shared source paintFn + tabAt read.
        var strip_w: u16 = 0;
        for (self.pages, 0..) |p, i| {
            const span = tabCellWidth(ctx, p.title, c.mnemonics);
            if (i < MAX_TAB_TITLES) self.tab_spans[i] = span;
            strip_w +|= span;
        }
        const side = self.frame_pad +| self.page_pad; // left, right and bottom
        const reserve_w = side +| side;
        const reserve_h = self.strip_h +| self.page_pad +| side;
        const page_avail = Size{
            .w = avail.w -| reserve_w,
            .h = avail.h -| reserve_h,
        };
        var page_w: u16 = 0;
        var page_h: u16 = 0;
        if (self.selectedPage()) |pg| {
            const d = pg.measure(page_avail, ctx);
            page_w = d.w;
            page_h = d.h;
        }
        return .{ .w = @max(strip_w, page_w +| reserve_w), .h = reserve_h +| page_h };
    }

    /// Width one tab occupies in the strip: " title " (a space pad on each side), in the ctx unit.
    fn tabCellWidth(ctx: core.LayoutContext, title: []const u8, marked: bool) u16 {
        return ctx.textWidth(" ") +| ctx.labelWidth(title, marked) +| ctx.textWidth(" ");
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *TabControl = @fieldParentPtr("control", c);
        // The page occupies everything below the strip; only the selected page is arranged.
        if (self.selectedPage()) |pg| {
            pg.arrange(self.pageRect(final));
        }
    }

    /// THE page rect: the ONE computation `arrangeFn` (page content layout) and `paintFn` (page-panel
    /// fill + bevel) both call, so the two paths cannot independently drift the way they used to (arrange
    /// subtracted `frame_pad` from the page height; paint didn't, and re-derived `strip_h` from painter
    /// metrics instead of reading the stored value — two divergent sources of truth for the same rect).
    ///
    /// Everything below the tab strip (`self.strip_h`, set once at measure — never re-derived), inset by
    /// `self.frame_pad` + `self.page_pad` on the left/right/bottom (and `page_pad` under the strip). DECISION: `frame_pad` reserves room for a native tab frame's
    /// OWN border/chrome outside prism's own draw output (`frame_pad`'s doc comment: content must not lap
    /// that frame's edge) — not a margin prism's own page panel should paint into. So the panel `paintFn`
    /// fills + bevels is exactly the page CONTENT'S rect, not the full area below the strip; the
    /// `frame_pad` band along the control's true bottom/right edge is left for that external chrome and
    /// is not drawn here in the pixel projection either.
    pub fn pageRect(self: *const TabControl, outer: Rect) Rect {
        const side = self.frame_pad +| self.page_pad;
        const reserve_w = side +| side;
        const reserve_h = self.strip_h +| self.page_pad +| side;
        return .{
            .x = outer.x +| side,
            .y = outer.y +| self.strip_h +| self.page_pad,
            .w = outer.w -| reserve_w,
            .h = outer.h -| reserve_h,
        };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TabControl = @fieldParentPtr("control", c);
        const r = c.rect;
        const sel = self.selectedIndex();
        const fg = s.theme.color(.fg);
        const sel_ink: Color = self.selected_tab_style.fg orelse s.theme.color(.accent);
        const accent = sel_ink;
        const sel_bg = self.selected_tab_style.bg;
        const strip_end = r.x +| r.w;
        var x = r.x;

        // Narrow-strip guard: when the selected tab would be entirely off-screen (all preceding
        // tabs exhaust the strip width), render ONLY the selected tab at the strip start so the
        // selection indicator stays visible at any width. The normal left-to-right path is used
        // when the selected tab falls within the visible area (`narrowSelected` decides, as in tabAt/paintFn).
        if (self.narrowSelected(r.x, strip_end)) |alone| {
            // Selected tab is off-screen — render it first (accent, clipped to strip_end).
            x = render.drawText(s, x, r.y, strip_end, " ", accent);
            x = render.drawLabel(s, x, r.y, strip_end, self.pages[alone].title, c.mnemonics, accent);
            const end = render.drawText(s, x, r.y, strip_end, " ", accent);
            if (sel_bg) |bg| s.fillDefaultBg(.{ .x = r.x, .y = r.y, .w = end -| r.x, .h = 1 }, bg);
            render.focusCue(s, c, r.x, end, r.y); // the focused element is the selected tab
            if (self.selectedPage()) |pg| pg.render(s);
            return;
        }

        for (self.pages, 0..) |p, i| {
            if (x >= strip_end) break;
            const col: Color = if (i == sel) accent else fg; // selected tab highlighted via accent
            const x0 = x;
            x = render.drawText(s, x, r.y, strip_end, " ", col);
            x = render.drawLabel(s, x, r.y, strip_end, p.title, c.mnemonics, col);
            x = render.drawText(s, x, r.y, strip_end, " ", col);
            if (i == sel) {
                if (sel_bg) |bg| s.fillDefaultBg(.{ .x = x0, .y = r.y, .w = x -| x0, .h = 1 }, bg);
                render.focusCue(s, c, x0, x, r.y); // the focused element is the selected tab
            }
        }
        // Only the selected page paints (it was the only one arranged).
        if (self.selectedPage()) |pg| pg.render(s);
    }

    fn childrenFn(c: *Control) []const *Control {
        const self: *TabControl = @fieldParentPtr("control", c);
        if (self.pages.len == 0) return &.{};
        const sel = self.selectedIndex();
        const n = @min(self.pages.len, MAX_TAB_TITLES);
        // Rebuild the tab-title stubs (role=.button, name=title, state.selected, actions=[{scroll}]).
        // This mirrors widgetFn's title_cache repacking — single-threaded semantic-walk safe.
        // Rebuilding at the walked address is also what keeps `sem_all`'s self-pointers valid across a
        // move of the TabControl (01M28T85G BUG 6 audit). The stubs are born CLEAN: they draw nothing
        // (the strip is this control's own render), and a stub re-derived dirty on every `children()` call
        // made any tree holding a TabControl read as permanently dirty to the frame scheduler.
        for (self.pages[0..n], 0..) |p, i| {
            self.sem_tabs[i] = Control{
                .vtable = &tab_stub_vtable,
                .role = .button,
                .name = p.title,
                .mnemonics = c.mnemonics,
                .parent = c, // the chord focuses the TabControl through it; the rebuild must not drop what measure wired
                .sem_state = .{ .selected = (i == sel) },
                .actions = &tab_scroll_action,
                .ctx = self,
                .needs_measure = false,
                .needs_arrange = false,
                .needs_render = false,
            };
        }
        // Build sem_all: tab stubs first, then the selected page's content.
        for (0..n) |i| self.sem_all[i] = &self.sem_tabs[i];
        self.sem_all[n] = self.pages[sel].content;
        return self.sem_all[0 .. n + 1];
    }

    /// Pixel-paint vtable body (Projection 2) — the SysTabControl32 look: a strip of raised beveled tabs
    /// (the selected one drawn merged into the page, no shadow line beneath it) above a beveled page-panel
    /// frame. The selected page's CONTENT is descended by the dispatcher, not painted here.
    ///
    /// CHILD DESCENT: this paints ONLY the strip + page frame, NOT the page content (the pixel dispatcher
    /// owns child descent). The cell `render` descends the selected page itself; the pixel dispatcher
    /// (`paintNode`) now recurses for a mixed native/cell subtree — after the strip + frame paint, the
    /// selected page paints native or cell-rasterizes at its arranged rect, clipped to the page area. Note
    /// `childrenFn` also returns synthetic tab-title stubs with a ZERO rect; the dispatcher's clip guard
    /// (an empty `clip ∩ rect` is a no-op) skips them, so only the selected page actually paints.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TabControl = @fieldParentPtr("control", c);
        // cell-only / opt-out / zero-area ⇒ CellAdapter fallback owns it. Body works in `rect` directly.
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;

        const sel = self.selectedIndex();
        const bv = painter.bevelPairPx(theme, .raised); // lit from bevel_light, shadow calculated
        const edge_tl = bv.light;
        const edge_br = bv.dark;
        const face = painter.fill(theme, .bg);
        const sel_theme = self.selected_tab_style.themed(theme);
        const sel_face = painter.fill(&sel_theme, .bg);
        const fg = painter.ink(theme, .fg);
        const accent = if (self.selected_tab_style.fg != null) painter.ink(&sel_theme, .fg) else painter.ink(theme, .accent);

        // Strip height + the page-panel rect are read from the single `pageRect` source (self.strip_h,
        // set at measure) rather than re-derived here — this used to independently recompute strip_h from
        // painter metrics AND omit frame_pad from the page height, a two-sources-of-truth divergence from
        // `arrangeFn`'s own page rect (see `pageRect`'s doc comment).
        const strip_h: u32 = self.strip_h;
        const page_rect = self.pageRect(rect);
        // 1) The page-panel frame: a raised bevel below the strip (the body the tabs sit atop).
        const page = PixelRect{
            .x = page_rect.x,
            .y = page_rect.y,
            .w = page_rect.w,
            .h = page_rect.h,
        };
        if (page.w != 0 and page.h != 0) {
            painter.fillRect(page, face);
            painter.bevelFrame(page, edge_tl, edge_br, m.bevel_width);
        }

        // 2) The tab strip: each tab a raised beveled cell. The selected tab is drawn taller (overlapping the
        // page frame's top edge) and its label inks the accent — the "merged into the page" affordance.
        var x: u32 = rect.x;
        const strip_end = @as(u32, rect.x) +| @as(u32, rect.w);

        // Narrow-strip guard: when the selected tab would be entirely off-screen (all preceding tabs
        // exhaust the strip width), render ONLY the selected tab at the strip start so the selection
        // indicator stays visible at any width. Mirrors the tabAt + renderFn guard; reads tab_spans
        // (the measure-time one-source) for the pixel-unit widths.
        narrow_guard: {
            const nsel = self.narrowSelected(rect.x, strip_end) orelse break :narrow_guard;
            // Selected tab is off-screen — paint it alone at the strip start (priority pass).
            const p = self.pages[nsel];
            const text_w = @as(u32, painter.labelWidth(p.title, c.mnemonics));
            const captured: u32 = self.tab_spans[nsel]; // nsel < MAX_TAB_TITLES
            const tab_w: u32 = if (captured != 0) captured else text_w +| (2 *| @as(u32, m.control_pad));
            const tab_h = strip_h +| @as(u32, m.bevel_width); // selected tab always laps the page frame
            const tab = PixelRect{ .x = x, .y = rect.y, .w = @min(tab_w, strip_end -| x), .h = tab_h };
            painter.fillRect(tab, sel_face);
            painter.bevelFrame(tab, edge_tl, edge_br, m.bevel_width);
            const inset: u32 = if (tab_w > text_w) (tab_w - text_w) / 2 else 0;
            painter.drawLabel(
                x +| inset,
                @as(u32, rect.y) +| @as(u32, m.control_pad) / 2,
                p.title,
                c.mnemonics,
                accent,
                sel_face,
            );
            painter.focusCue(c, theme, tab, m);
            return;
        }

        for (self.pages, 0..) |p, i| {
            if (x >= strip_end) break;
            const text_w = @as(u32, painter.labelWidth(p.title, c.mnemonics));
            // The tab's width is its MEASURE-TIME span (" title " in the pixel ctx) — the same source
            // measure/tabAt use, so the painted strip and the hit map cannot drift (pre-unification
            // this used control_pad-based widths that disagreed with both). Fallback (tabs past
            // MAX_TAB_TITLES, or a direct paint with no prior measure — span 0) keeps the pad width.
            const captured: u32 = if (i < MAX_TAB_TITLES) self.tab_spans[i] else 0;
            const tab_w: u32 = if (captured != 0) captured else text_w +| (2 *| @as(u32, m.control_pad));
            const selected = (i == sel);
            // Selected tab extends one bevel_width lower so it laps the page frame (the merge); unselected
            // tabs stop at the strip baseline.
            const tab_h = if (selected) strip_h +| @as(u32, m.bevel_width) else strip_h;
            const tab = PixelRect{ .x = x, .y = rect.y, .w = @min(tab_w, strip_end -| x), .h = tab_h };
            const tab_face = if (selected) sel_face else face;
            painter.fillRect(tab, tab_face);
            painter.bevelFrame(tab, edge_tl, edge_br, m.bevel_width);
            const label_col = if (selected) accent else fg;
            // Center the label in the span (the span is " title "-derived, so this lands on the pad).
            const inset: u32 = if (tab_w > text_w) (tab_w - text_w) / 2 else 0;
            painter.drawLabel(x +| inset, @as(u32, rect.y) +| @as(u32, m.control_pad) / 2, p.title, c.mnemonics, label_col, tab_face);
            if (selected) painter.focusCue(c, theme, tab, m); // the focused element is the selected tab
            x +|= tab_w;
        }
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
    const wgt = tc.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.tab, wgt.kind());
}

test "TabControl: widget() carries the page titles + selected index for the native strip" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tc = TabControl.init(&.{
        .{ .title = "One", .content = &a.control },
        .{ .title = "Two", .content = &b.control },
        .{ .title = "Three", .content = &c.control },
    });
    const w0 = tc.control.nativeWidget().?;
    try testing.expectEqual(@as(usize, 3), w0.items().len); // every page title, repacked contiguously
    try testing.expectEqualStrings("One", w0.items()[0]);
    try testing.expectEqualStrings("Three", w0.items()[2]);
    try testing.expectEqual(@as(usize, 0), w0.payload.tab.selected); // tab 0 selected by default
    // selectTab drives the selection (the native TCN_SELCHANGE path) — the descriptor tracks it
    tc.selectTab(2);
    const w1 = tc.control.nativeWidget().?;
    try testing.expectEqual(@as(usize, 2), w1.payload.tab.selected);
    // children() = [tab0, tab1, tab2, page_content]: selected page is the last (at index n_pages=3).
    try testing.expectEqual(&c.control, tc.control.vtable.children(&tc.control)[3]); // page 3 now live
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

test "TabControl: children() returns tab stubs + the selected page" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    // 2 tabs + 1 page = 3 children. Tab stubs come first; the selected page is last.
    const kids0 = tc.control.vtable.children(&tc.control);
    try testing.expectEqual(@as(usize, 3), kids0.len);
    try testing.expectEqual(core.Role.button, kids0[0].role); // tab stub "A"
    try testing.expectEqualStrings("A", kids0[0].name);
    try testing.expectEqual(core.Role.button, kids0[1].role); // tab stub "B"
    try testing.expectEqualStrings("B", kids0[1].name);
    try testing.expectEqual(&a.control, kids0[2]); // selected page (index 2 = n_pages)
    tc.setSelected(1);
    const kids1 = tc.control.vtable.children(&tc.control);
    try testing.expectEqual(@as(usize, 3), kids1.len);
    try testing.expectEqual(&b.control, kids1[2]); // now page B at the last slot
}

test "TabControl: after the first paint an untouched tree is IDLE -- re-derived tab stubs are born clean" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var s = try Surface.init(testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    var sched = @import("../scheduling/scheduler.zig").Scheduler.init(&tc.control);
    const area = Rect{ .x = 0, .y = 0, .w = 20, .h = 4 };
    try testing.expect(sched.frame(&s, area)); // first frame paints
    try testing.expect(!sched.frame(&s, area)); // nothing changed ⇒ idle (was: every frame repainted)
    tc.setSelected(1);
    try testing.expect(sched.frame(&s, area)); // a real change still paints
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
    try testing.expect(tc.control.keystroke(Keystroke.key(.arrow_left)));
    try testing.expectEqual(@as(usize, 0), tc.selectedIndex());
    try testing.expect(tc.control.keystroke(Keystroke.key(.arrow_right))); // Right → tab 1
    try testing.expectEqual(@as(usize, 1), tc.selectedIndex());
    try testing.expect(tc.control.keystroke(Keystroke.key(.arrow_right))); // Right → tab 2
    try testing.expectEqual(@as(usize, 2), tc.selectedIndex());
    try testing.expect(tc.control.keystroke(Keystroke.key(.arrow_right))); // Right at the last tab: clamped
    try testing.expectEqual(@as(usize, 2), tc.selectedIndex());
    try testing.expect(tc.control.keystroke(Keystroke.key(.arrow_left))); // Left → tab 1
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
    try tc.bindSelected(&sig);
    // children() = [tabA_stub, tabB_stub, page_content]; page is at index 2.
    try testing.expectEqual(&a.control, tc.control.vtable.children(&tc.control)[2]);
    // switching via the key writes the signal…
    _ = tc.control.keystroke(Keystroke.key(.arrow_right)); // Right
    try testing.expectEqual(@as(usize, 1), sig.get());
    try testing.expectEqual(&b.control, tc.control.vtable.children(&tc.control)[2]);
    // …and writing the signal directly drives the selection too
    sig.set(0);
    try testing.expectEqual(&a.control, tc.control.vtable.children(&tc.control)[2]);
}

test "TabControl: unbindSelected after an external sig.set keeps the signal's value, not the stale mirror" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
        .{ .title = "C", .content = &c.control },
    });
    var sig = Signal(usize).init(0);
    try tc.bindSelected(&sig);
    sig.set(2); // external write; tc.selected is still the stale 0
    tc.unbindSelected();
    try testing.expectEqual(@as(usize, 2), tc.selected.local);
    try testing.expectEqual(@as(usize, 2), tc.selectedIndex());
}

test "TabControl: unbindSelected stops signal invalidation (teardown safety — no dangling subscriber)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var sig = Signal(usize).init(0);
    try tc.bindSelected(&sig);

    tc.unbindSelected();
    tc.control.needs_measure = false;

    // This would fail if unbindSelected were a no-op / absent: the control would still be a
    // subscriber and `sig.set` would re-mark it dirty through the (now supposedly dangling) pointer.
    sig.set(1);
    try testing.expect(!tc.control.needs_measure); // torn down — no dangling invalidation
    // The selection falls back to the local mirror (unaffected by the now-unbound signal).
    try testing.expectEqual(@as(usize, 0), tc.selectedIndex());
}

test "TabControl: bindSelected re-binding unsubscribes the PRIOR signal (no stale subscription)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var sig1 = Signal(usize).init(0);
    var sig2 = Signal(usize).init(0);
    try tc.bindSelected(&sig1);
    try tc.bindSelected(&sig2); // re-bind to a different signal

    tc.control.needs_measure = false;
    sig1.set(1); // the OLD signal — must no longer reach the control
    try testing.expect(!tc.control.needs_measure);

    sig2.set(1); // the NEW signal — must still drive the control
    try testing.expect(tc.control.needs_measure);
}

// ── TabControl semantic (a11y) face tests ────────────────────────────────────────────────────────
const semantic_tc = @import("../semantic/semantic.zig");

test "TabControl a11y: children() exposes tab stubs (role=button) + selected page" {
    var pa = TextBlock.init("content-A");
    var pb = TextBlock.init("content-B");
    var pc = TextBlock.init("content-C");
    var tc = TabControl.init(&.{
        .{ .title = "Alpha", .content = &pa.control },
        .{ .title = "Beta", .content = &pb.control },
        .{ .title = "Gamma", .content = &pc.control },
    });
    const kids = tc.control.vtable.children(&tc.control);
    // 3 tab stubs + 1 selected page = 4 children
    try testing.expectEqual(@as(usize, 4), kids.len);
    try testing.expectEqual(core.Role.button, kids[0].role);
    try testing.expectEqualStrings("Alpha", kids[0].name);
    try testing.expectEqual(core.Role.button, kids[1].role);
    try testing.expectEqualStrings("Beta", kids[1].name);
    try testing.expectEqual(core.Role.button, kids[2].role);
    try testing.expectEqualStrings("Gamma", kids[2].name);
    // The selected page is at the end
    try testing.expectEqual(&pa.control, kids[3]);
}

test "TabControl a11y: selected tab stub carries state.selected=true; others false" {
    var pa = TextBlock.init("a");
    var pb = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "X", .content = &pa.control },
        .{ .title = "Y", .content = &pb.control },
    });
    // Tab 0 selected by default
    const kids0 = tc.control.vtable.children(&tc.control);
    try testing.expect(kids0[0].sem_state.selected); // X is selected
    try testing.expect(!kids0[1].sem_state.selected); // Y is not

    tc.setSelected(1);
    const kids1 = tc.control.vtable.children(&tc.control);
    try testing.expect(!kids1[0].sem_state.selected); // X no longer selected
    try testing.expect(kids1[1].sem_state.selected); // Y now selected
}

test "TabControl a11y: each tab stub carries scroll verb for switching" {
    var pa = TextBlock.init("a");
    var tc = TabControl.init(&.{.{ .title = "T", .content = &pa.control }});
    const kids = tc.control.vtable.children(&tc.control);
    try testing.expectEqual(@as(usize, 1), kids[0].actions.len);
    try testing.expectEqual(core.Verb.scroll, kids[0].actions[0].verb);
    try testing.expectEqual(core.PUBLIC, kids[0].actions[0].cap);
}

test "TabControl a11y: invokeAction(.scroll) on a tab stub selects THAT tab" {
    var pa = TextBlock.init("a");
    var pb = TextBlock.init("b");
    var pc = TextBlock.init("c");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &pa.control },
        .{ .title = "B", .content = &pb.control },
        .{ .title = "C", .content = &pc.control },
    });
    const kids = tc.control.vtable.children(&tc.control);
    try semantic_tc.invokeAction(kids[2], .scroll, .{});
    try testing.expectEqual(@as(usize, 2), tc.selectedIndex());
    try semantic_tc.invokeAction(kids[1], .scroll, .{});
    try testing.expectEqual(@as(usize, 1), tc.selectedIndex());
    // An action nothing is wired to is an error, not a silent success.
    var bare = TextBlock.init("x");
    bare.control.actions = &.{.{ .verb = .invoke }};
    try testing.expectError(error.NoHandler, semantic_tc.invokeAction(&bare.control, .invoke, .{}));
}

test "TabControl a11y: semantic projection emits tab titles + page content (revert-proof)" {
    // Revert-proof: if childrenFn reverted to only returning the page, no tab stub would appear.
    var pa = TextBlock.init("page-content");
    pa.control.name = "page";
    var pb = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "Home", .content = &pa.control },
        .{ .title = "Settings", .content = &pb.control },
    });
    var v = semantic_tc.SemanticText{};
    semantic_tc.semanticView(&tc.control, .{ .host_focused = true, .overlay = null }, &v);
    const out = v.slice();
    // Both tab title stubs appear in the projection
    try testing.expect(std.mem.find(u8, out, "button \"Home\"") != null);
    try testing.expect(std.mem.find(u8, out, "button \"Settings\"") != null);
    // The scroll verb appears for both (cap=PUBLIC, so visible even without caps)
    const scroll_count = blk: {
        var cnt: usize = 0;
        var pos: usize = 0;
        while (std.mem.find(u8, out[pos..], "{scroll}")) |off| {
            cnt += 1;
            pos += off + 1;
        }
        break :blk cnt;
    };
    try testing.expectEqual(@as(usize, 2), scroll_count);
}

// ── S6: native pixel paint — the raised tab strip + page panel frame (rendering Projection 2) ──────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

/// Drives the REAL measure→arrange→paint pipeline (rather than poking `tc.control.rect` directly) so
/// `self.strip_h`/`self.frame_pad` are populated the way production code populates them — required now
/// that `paintFn` reads the STORED `self.strip_h` instead of re-deriving it from painter metrics.
fn paintTabNative(tc: *TabControl, ps: *PixelSurface, w: u16, h: u16) void {
    const pm = pxt.native_theme.pixel.?;
    const nctx = pixel_surface.layoutContextNative(ps.metrics, &pm);
    _ = tc.control.measure(.{ .w = w, .h = h }, nctx);
    tc.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = w, .h = h });
    tc.control.paint(&painter, tc.control.rect, &pxt.native_theme);
}

test "TabControl native paint: a raised tab STRIP + page panel frame are drawn (the defining feature)" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var tc = TabControl.init(&.{
        .{ .title = "One", .content = &a.control },
        .{ .title = "Two", .content = &b.control },
    });
    var ps = try PixelSurface.init(testing.allocator, 96, 64);
    defer ps.deinit(testing.allocator);
    paintTabNative(&tc, &ps, 96, 64);
    // The first tab's top-left edge inks the lit bevel (cyan) — a raised tab.
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(0, 0));
    // The selected tab (index 0) inks its label in the accent (yellow) somewhere in the strip row.
    const accent = pxt.rgbaOf(.yellow, false);
    var found_accent = false;
    var y: u32 = 0;
    while (y < ps.metrics.line_height +| 4 and !found_accent) : (y += 1) {
        var x: u32 = 0;
        while (x < 60) : (x += 1) {
            if (ps.get(x, y) == accent) {
                found_accent = true;
                break;
            }
        }
    }
    try testing.expect(found_accent);
    // The page panel below the strip carries a bevel frame: its left edge inks the lit bevel. Sample well
    // below the strip baseline so the selected tab's merge-overlap (which laps the frame's top) is clear.
    const strip_h: u32 = @as(u32, ps.metrics.line_height) + 4; // control_pad default = 4
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(0, strip_h + 8)); // page frame left edge = lit bevel
}

test "TabControl native paint: the painted page panel matches arrangeFn's page rect for a NON-TRIVIAL frame_pad" {
    // Pins the fix: `arrangeFn` and `paintFn` used to compute the page rect two different ways
    // (arrange subtracted frame_pad from the page height; paint didn't, and re-derived strip_h
    // independently instead of reading the stored value). frame_pad MUST be non-zero here — a
    // frame_pad==0 fixture would pass vacuously and prove nothing (both formulas agree at 0).
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var tc = TabControl.init(&.{
        .{ .title = "One", .content = &a.control },
        .{ .title = "Two", .content = &b.control },
    });
    const pm = pxt.native_theme.pixel.?; // control_pad=4, bevel_width=2
    var nctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    nctx.unit_h = 2; // measureFn: ctx.unit_h > 1 ⇒ frame_pad = 3 (non-trivial)
    var ps = try PixelSurface.init(testing.allocator, 50, 50);
    defer ps.deinit(testing.allocator);
    _ = tc.control.measure(.{ .w = 50, .h = 50 }, nctx);
    try testing.expect(tc.frame_pad != 0); // sanity: the fixture is genuinely non-trivial
    tc.control.arrange(.{ .x = 0, .y = 0, .w = 50, .h = 50 });
    // strip_h = line_height(8) + control_pad(4) = 12; frame_pad = 3, page_pad = 4 ⇒ side = 7, so
    // arrangeFn's page rect is {x: 7, y: 16, w: 36, h: 27} (rows [16, 43)) — the arranged-page-rect to pin.
    try testing.expectEqual(@as(u16, 7), a.control.rect.x);
    try testing.expectEqual(@as(u16, 36), a.control.rect.w);
    try testing.expectEqual(@as(u16, 16), a.control.rect.y);
    try testing.expectEqual(@as(u16, 27), a.control.rect.h);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 50, .h = 50 });
    tc.control.paint(&painter, tc.control.rect, &pxt.native_theme);
    // Positive: the page panel's own bottom bevel edge inks at row 42 — the arranged rect's LAST row
    // (16 + 27 - 1) — proving paintFn's panel really does stop exactly where arrange's content rect
    // stops (paired with the negative check below, not a negative-only assertion).
    try testing.expect(ps.get(10, 42) != 0);
    // …and its left edge inks at column 7, with the frame + pad band to its left (column 5) untouched.
    try testing.expect(ps.get(7, 25) != 0);
    try testing.expectEqual(@as(pixel_surface.Rgba, 0), ps.get(5, 25));
    // Negative + revert-sensitive: row 49 (the true bottom edge of the control, one past the
    // frame_pad band) must be UNPAINTED under the fix. The OLD paintFn (`.h = rect.h - strip_h`,
    // frame_pad omitted) painted its bevel's bottom edge exactly here instead — reverting to that
    // form turns this assertion red (see 01M0XH5MX close-out for the observed revert/re-fix run).
    try testing.expectEqual(@as(pixel_surface.Rgba, 0), ps.get(5, 49));
}

test "TabControl native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var a = TextBlock.init("A");
    var tc = TabControl.init(&.{.{ .title = "One", .content = &a.control }});
    var ps = try PixelSurface.init(testing.allocator, 96, 64);
    defer ps.deinit(testing.allocator);
    tc.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 64 };
    try testing.expect(!tc.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 64 });
    tc.control.paint(&painter, tc.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TabControl native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    var a = TextBlock.init("AAA");
    var b = TextBlock.init("BBB");
    var tc = TabControl.init(&.{
        .{ .title = "One", .content = &a.control },
        .{ .title = "Two", .content = &b.control },
    });
    var s = try layoutAndRender(&tc, testing.allocator, 30, 6);
    defer s.deinit(testing.allocator);
    // The cell strip still draws " One " starting at column 0 with a space pad (unchanged).
    try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "O")); // " One" — title after the leading space
    try testing.expectEqual(core.default_theme.color(.accent), s.at(1, 0).fg); // selected tab inks accent
}

test "TabControl native paint: narrow-strip priority pass renders selected tab at strip start" {
    // Mirror of the cell narrow-strip test for paintFn. "Programs" (8 chars, 80 px span with
    // font8x8 + control_pad=4 padding) and "Processes" (the selected tab). With tab_spans[0]=80
    // and a control width of 60 px, the selected tab's natural start (80) >= strip_end (60), so
    // the priority pass fires: "Processes" renders alone at x=0 in the accent colour.
    // Without the guard the loop would render "Programs" (unselected, fg/green) at x=0 and
    // "Processes" would be entirely off-screen.
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "Programs", .content = &a.control },
        .{ .title = "Processes", .content = &b.control },
    });
    tc.selectTab(1);
    // The narrow-strip condition (font8x8: 8 px/char) now comes from `paintTabNative`'s real measure
    // pass, not a manual poke: "Programs" span = 8+64+8 = 80 px > strip_end = 60 px → guard fires.
    // "Processes" span = 8+72+8 = 88 px.
    var ps = try PixelSurface.init(testing.allocator, 60, 64);
    defer ps.deinit(testing.allocator);
    paintTabNative(&tc, &ps, 60, 64);
    // Accent (yellow) MUST appear in the strip band: the selected "Processes" tab rendered at x=0.
    // With font8x8: text_w("Processes")=72, inset=(88-72)/2=8, text starts at x=8, y=control_pad/2=2.
    const accent = pxt.rgbaOf(.yellow, false);
    const line_h = ps.metrics.line_height; // 8 for font8x8
    var found_accent = false;
    var y: u32 = 0;
    while (y <= @as(u32, line_h) +| 4) : (y += 1) {
        var xi: u32 = 0;
        while (xi < 30) : (xi += 1) {
            if (ps.get(xi, y) == accent) {
                found_accent = true;
                break;
            }
        }
        if (found_accent) break;
    }
    try testing.expect(found_accent);
    // fg (green) must NOT appear in the strip band: "Programs" (unselected) was NOT rendered.
    const fg_color = pxt.rgbaOf(.green, false);
    var found_fg = false;
    y = 0;
    while (y <= @as(u32, line_h) +| 4) : (y += 1) {
        var xi: u32 = 0;
        while (xi < 30) : (xi += 1) {
            if (ps.get(xi, y) == fg_color) {
                found_fg = true;
                break;
            }
        }
        if (found_fg) break;
    }
    try testing.expect(!found_fg);
}

// ── narrow-strip fix tests ─────────────────────────────────────────────────────────────────────────

test "TabControl: narrow strip with non-zero selected tab — selected tab renders at strip start" {
    // "Programs" (10 cols incl. spaces) and "Processes" (12 cols). Strip width = 8 <
    // "Programs" width (10), so without the fix the entire width is consumed by "Programs"
    // and "Processes" (the selected tab) is invisible. With the fix, "Processes" renders
    // at the strip start in the accent colour so the selection is always visible.
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "Programs", .content = &a.control },
        .{ .title = "Processes", .content = &b.control },
    });
    tc.selectTab(1); // select "Processes" (index 1, which would be off-screen at width 8)
    var s = try layoutAndRender(&tc, testing.allocator, 8, 4);
    defer s.deinit(testing.allocator);
    // The strip row (y=0) must show the selected "Processes" title in the accent colour.
    // " Processe" occupies cols 0-7; the 'P' is at col 1 (after the leading space).
    try testing.expectEqual(core.default_theme.color(.accent), s.at(1, 0).fg);
    // And the glyph at col 1 is 'P' (first char of "Processes"), not 'P' of "Programs"
    // (same glyph — verified by the accent colour above distinguishing the two paths).
}

test "TabControl: tabAt maps a strip hit to its tab; page area and off-strip return null" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "A", .content = &a.control },
        .{ .title = "B", .content = &b.control },
    });
    var s = try layoutAndRender(&tc, testing.allocator, 30, 5);
    defer s.deinit(testing.allocator);
    // Strip layout: " A " cols 0-2, " B " cols 3-5 (spans = 3 each, captured at measure).
    try testing.expectEqual(@as(usize, 0), tc.tabAt(1, 0).?);
    try testing.expectEqual(@as(usize, 1), tc.tabAt(4, 0).?);
    try testing.expectEqual(@as(?usize, null), tc.tabAt(10, 0)); // past the tabs, still on the strip row
    try testing.expectEqual(@as(?usize, null), tc.tabAt(1, 1)); // the page area, below the strip
}

test "TabControl: tabAt reaches the bottom control_pad band under a pixel context" {
    // Before 01M0XH5MX, `measureFn` stored `strip_h = line_height` even in a pixel projection, while
    // `paintFn` independently drew a strip `line_height + control_pad` tall — so `tabAt` (which reads
    // the stored `strip_h`) missed the bottom `control_pad` rows of every painted tab: clicks there fell
    // through to a null hit. Unifying `strip_h` to include `control_pad` fixed `tabAt` along with
    // arrange/paint. This pins that fix with a fixture where `control_pad` (4) is NOT zero — a
    // frame_pad==0-style fixture would pass under either formula and prove nothing.
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "One", .content = &a.control },
        .{ .title = "Two", .content = &b.control },
    });
    const pm = pxt.native_theme.pixel.?; // control_pad = 4
    const nctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm); // line_height = 8
    _ = tc.control.measure(.{ .w = 60, .h = 64 }, nctx);
    tc.control.arrange(.{ .x = 0, .y = 0, .w = 60, .h = 64 });
    try testing.expectEqual(@as(u16, 12), tc.strip_h); // sanity: strip_h = line_height(8) + control_pad(4)
    // Tab "One" spans " One " = 5 chars * 8px = cols [0, 40).
    // Inside the strip, INCLUDING the bottom control_pad band (rows 8..11) that was dead before the fix:
    try testing.expectEqual(@as(usize, 0), tc.tabAt(1, 0).?); // top row — worked even before the fix
    try testing.expectEqual(@as(usize, 0), tc.tabAt(1, 8).?); // row 8 — the OLD (bare line_height) strip end
    try testing.expectEqual(@as(usize, 0), tc.tabAt(1, 11).?); // row 11 — the strip's true last row
    // Just outside the (fixed, taller) strip: the page area, not a tab hit.
    try testing.expectEqual(@as(?usize, null), tc.tabAt(1, 12));
}

test "TabControl: a host-measured display inset (TCM_ADJUSTRECT) replaces the strip and frame estimates" {
    var a = TextBlock.init("a");
    var tc = TabControl.init(&.{.{ .title = "One", .content = &a.control }});
    var pm = pxt.native_theme.pixel.?; // control_pad 4, tab_page_pad 4
    // What a v5 SysTabControl32 reported at 96 dpi on Windows (2026-12-03): 4 px frame, 22 px down to the display rect,
    // where the estimate is line_height(8) + control_pad(4) = 12 and a 3 px frame.
    pm.tab_display_inset = .{ .left = 4, .top = 22, .right = 4, .bottom = 4 };
    var nctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    nctx.unit_w = 8; // a win32-shaped context: the frame gate is unit_h > 1
    nctx.unit_h = 8;
    const d = tc.control.measure(.{ .w = 100, .h = 100 }, nctx);
    try testing.expectEqual(@as(u16, 22), tc.strip_h);
    try testing.expectEqual(@as(u16, 4), tc.frame_pad);
    tc.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 100 });
    // The page sits inside the OS display rect {4, 22, 96, 96} by page_pad on every side.
    try testing.expectEqual(Rect{ .x = 8, .y = 26, .w = 84, .h = 66 }, a.control.rect);
    // Measure reserves the same chrome: the desired height is the page's plus strip, frame and both pads.
    try testing.expectEqual(@as(u16, 22 + 4 + 4 + 4) + a.control.desired.h, d.h);
    // An asymmetric inset takes the widest side as the one frame value.
    pm.tab_display_inset = .{ .left = 2, .top = 20, .right = 5, .bottom = 3 };
    _ = tc.control.measure(.{ .w = 100, .h = 100 }, nctx);
    try testing.expectEqual(@as(u16, 5), tc.frame_pad);
}

test "TabControl: tabAt mirrors the narrow-strip guard (selected tab alone at the strip start)" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "Programs", .content = &a.control },
        .{ .title = "Processes", .content = &b.control },
    });
    tc.selectTab(1); // "Processes" would start past a width-8 strip → renders alone at the start
    var s = try layoutAndRender(&tc, testing.allocator, 8, 4);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), tc.tabAt(2, 0).?); // a strip hit maps to the SELECTED tab
}

test "TabControl: normal-width strip is unaffected by the narrow-strip guard" {
    // At full strip width (22+ cols) both tabs fit; the normal left-to-right order applies.
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var tc = TabControl.init(&.{
        .{ .title = "Programs", .content = &a.control },
        .{ .title = "Processes", .content = &b.control },
    });
    tc.selectTab(1);
    var s = try layoutAndRender(&tc, testing.allocator, 30, 4);
    defer s.deinit(testing.allocator);
    // Tab 0 "Programs" renders first at the strip start in fg (unselected).
    try testing.expectEqual(core.default_theme.color(.fg), s.at(1, 0).fg); // 'P' of "Programs" is fg
    // Tab 1 "Processes" renders after "Programs" (10 cols) in accent (selected).
    try testing.expectEqual(core.default_theme.color(.accent), s.at(11, 0).fg); // 'P' of "Processes" is accent
}

test "TabControl: takes Keystrokes; a text scalar in the old sentinel block is not an arrow" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    const pages = [_]Page{ .{ .title = "A", .content = &a.control }, .{ .title = "B", .content = &b.control } };
    var tc = TabControl.init(&pages);
    try testing.expect(tc.control.on_keystroke != null);
    try testing.expect(!tc.control.keystroke(Keystroke.char(0xF004)));
    try testing.expect(!tc.control.keystroke(Keystroke.char(0xF005)));
    try testing.expectEqual(@as(usize, 0), tc.selectedIndex());
}

test "TabControl.pageRect: the page is inset from the frame and the strip, symmetrically, and collapses without wrapping" {
    var tc = TabControl.init(&.{});
    tc.strip_h = 24;
    tc.frame_pad = 3;
    tc.page_pad = 4;
    const r = tc.pageRect(.{ .x = 10, .y = 20, .w = 200, .h = 100 });
    try testing.expectEqual(@as(u16, 17), r.x); // 10 + 3 + 4
    try testing.expectEqual(@as(u16, 48), r.y); // 20 + 24 + 4
    try testing.expectEqual(@as(u16, 186), r.w); // 200 - 2 * 7
    try testing.expectEqual(@as(u16, 65), r.h); // 100 - (24 + 4) - 7
    try testing.expectEqual(r.x - 10, (10 + 200) - (r.x + r.w)); // right gap equals the left gap
    try testing.expectEqual(r.x - 10, (20 + 100) - (r.y + r.h)); // and the bottom's
    const tiny = tc.pageRect(.{ .x = 0, .y = 0, .w = 5, .h = 5 });
    try testing.expectEqual(@as(u16, 0), tiny.w);
    try testing.expectEqual(@as(u16, 0), tiny.h);
    tc.strip_h = 1;
    tc.frame_pad = 0;
    tc.page_pad = 0;
    try testing.expectEqual(core.Rect{ .x = 2, .y = 2, .w = 30, .h = 9 }, tc.pageRect(.{ .x = 2, .y = 1, .w = 30, .h = 10 }));
}

test "TabControl: selection past the tab-span cap takes the normal path in render, tabAt and the guard (01M970B92)" {
    var blocks: [40]TextBlock = undefined;
    var pages: [40]Page = undefined;
    for (&blocks, &pages) |*b, *p| {
        b.* = TextBlock.init("x");
        p.* = .{ .title = "Tab", .content = &b.control };
    }
    var tc = TabControl.init(&pages);
    tc.selectTab(35); // past MAX_TAB_TITLES (32): no measure-time span
    var s = try layoutAndRender(&tc, testing.allocator, 20, 3);
    defer s.deinit(testing.allocator);
    // Render and hit-test agree: the strip reads left to right from tab 0 (fg), not "tab 35 alone" in accent.
    try testing.expectEqual(core.default_theme.color(.fg), s.at(1, 0).fg);
    try testing.expectEqual(@as(usize, 0), tc.tabAt(2, 0).?);
    try testing.expect(tc.narrowSelected(0, 20) == null);
    // The guard still fires for a selection inside the cap that does not fit.
    tc.selectTab(31);
    _ = tc.control.measure(.{ .w = 20, .h = 3 }, core.layout.cell);
    try testing.expectEqual(@as(?usize, 31), tc.narrowSelected(0, 20));
}

test "TabControl style: selected_tab_style inks and fills the selected tab only, in cells and pixels" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    var tc = TabControl.init(&.{
        .{ .title = "One", .content = &a.control },
        .{ .title = "Two", .content = &b.control },
    });
    tc.selected_tab_style = .{ .fg = .red, .bg = .blue };
    _ = tc.control.measure(.{ .w = 20, .h = 4 }, core.layout.cell);
    tc.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 4 });
    var s = try Surface.init(testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    tc.control.render(&s);
    // " One " is cells 0..5, " Two " is 5..10
    try testing.expectEqual(Color.red, s.at(1, 0).fg);
    try testing.expectEqual(Color.blue, s.at(1, 0).bg);
    try testing.expect(s.at(6, 0).fg != Color.red);
    try testing.expect(s.at(6, 0).bg != Color.blue);
    try testing.expect(s.at(0, 2).bg != Color.blue); // the page is untouched

    var ps = try PixelSurface.init(testing.allocator, 160, 64);
    defer ps.deinit(testing.allocator);
    paintTabNative(&tc, &ps, 160, 64);
    const first: u32 = tc.tab_spans[0];
    var red_in = false;
    var blue_in = false;
    var other = false;
    var y: u32 = 0;
    while (y < 64) : (y += 1) {
        var x: u32 = 0;
        while (x < 160) : (x += 1) {
            const px = ps.get(x, y);
            const hit = px == pxt.rgbaOf(.red, false) or px == pxt.rgbaOf(.blue, true);
            if (px == pxt.rgbaOf(.red, false) and x < first) red_in = true;
            if (px == pxt.rgbaOf(.blue, true) and x < first) blue_in = true;
            if (hit and x >= first) other = true;
        }
    }
    try testing.expect(red_in and blue_in);
    try testing.expect(!other);
}
