//! `List` — a dynamic control: a vertical stack of one row per item, built into a caller-supplied
//! allocator (the first "service" beyond a view-model — see `views.md`). Unlike the fixed
//! panels, its child count isn't known at compile time, so its rows live in the allocator (typically an
//! arena the owning View holds + frees on rebuild) and `init` is fallible. v1 rows are plain text; a
//! generic `List(comptime T)` with a per-item row factory is the documented generalization.
//!
//! **Copy**: Ctrl+C / Ctrl+Insert copy the selected item (`copy`, `on_copied`; `copy.zig`), also on an empty list.
//!
//! **Selection model**: `sel` is the one source of the highlighted index (`selectedIndex()` reads it; `null` =
//! nothing selected): a local index, or a bound `Signal(usize)` whose value `>= items.len` reads as none.
//! Up/Down (`k`/`j`), Home/End and PgUp/PgDn (`scroll_cursor.stepRow`) move the selection (clamped; does not wrap). A cell-look
//! List outside a ScrollViewer has no scroller to page, so PgUp/PgDn do nothing there. Enter confirms (fires `on_confirm` if set). A click selects
//! the row under it in every look, and a click on the already-selected row confirms (the second click of a LISTBOX). The
//! selected row is rendered with the `accent` foreground and with `sem_state.selected` set on its row
//! control (so the semantic projection can report it). A `Signal(usize)` can be bound via `bindSelected`
//! — changes driven externally (sig.set) move the selection and invalidate; changes from keys/clicks
//! propagate back through the signal. Win32 native: `LBN_SELCHANGE` → `setSelected(idx, false)` and
//! `LBN_DBLCLK` → `setSelected(idx, true)` are wired in the win32 backend's `onCommand` pump.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const bindOptional = @import("../reactivity/reactivity.zig").bindOptional;
const unbindOptional = @import("../reactivity/reactivity.zig").unbindOptional;
const TextBlock = @import("text_block.zig").TextBlock;
const ScrollViewer = @import("scroll_viewer.zig").ScrollViewer;
const scroll_cursor = @import("scroll_cursor.zig");
const copy_mod = @import("copy.zig");
const Copy = copy_mod.Copy;
const OnCopied = copy_mod.OnCopied;
const pointer = @import("../input/pointer.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

pub const List = struct {
    pub const Selection = union(enum) { local: ?usize, bound: *Signal(usize) };

    control: Control,
    rows: []TextBlock, // one per item, allocated (stable addresses for the kid pointers)
    kids: []*Control, // parallel pointers into `rows`, for the tree walk / layout
    items: []const []const u8, // the source item strings (caller-owned; for the native LISTBOX descriptor)
    /// Bumped by every mutator of `items` (`setItems`); the native backend compares it to refill its LISTBOX.
    items_gen: u64 = 0,
    /// The row whose `sem_state.selected` is set (`syncSemSelected` moves it); `sem_full` forces a whole-row
    /// sweep (fresh rows from `init`/`setItems`).
    sem_sel: ?usize = null,
    sem_full: bool = true,
    alloc: std.mem.Allocator, // captured by init so `setItems` reallocates from the same (arena) allocator
    /// The selection's ONE source: a local index (`null` = nothing selected) or a bound `Signal(usize)`
    /// (external `sig.set` moves the selection; keys and clicks write back through it). A bound value
    /// `>= items.len` reads as none. `selectedIndex()` is the only reader.
    sel: Selection = .{ .local = null },
    /// Optional context-request hook (a right-click or the Menu key on the list), the TableView's `on_context`
    /// shape: a pointer request selects the row under it, the keyboard asks about the selected row anchored at
    /// the bottom-left of its shown rect. `row` is null for the blank area (or an empty list); `source` is how the
    /// request arrived (pass it to `ContextMenu.openFor`). Returning from it consumes the request; unset, the request
    /// continues outward.
    on_context: ?*const fn (*Control, row: ?usize, x: u16, y: u16, source: core.ContextRequest.Source, ctx: ?*anyopaque) void = null,
    /// Optional callback fired when the user confirms a selection (Enter key or click).
    /// Receives `(*Control, confirmed_index, ctx)`.
    on_confirm: ?*const fn (*Control, index: usize, ctx: ?*anyopaque) void = null,
    /// The row window (`win.top` = first visible row in the NATIVE pixel paint, in rows). Cursor-follow keeps
    /// the selection inside it (`scrollToSelected`). Both looks arrange only `[win.lo, win.hi)` at a real rect
    /// (every other row's rect is empty). The CELL render paints every row (a List in cell mode relies on an
    /// enclosing scroll view), so `win.top` is consulted only by the native paintFn.
    win: scroll_cursor.RowWindow = .{},
    /// NATIVE pixel geometry captured by `measureFn` so `scrollToSelected` can size the row window without
    /// a painter. `geo.pitch == 0` ⇒ CELL mode (no pixel ctx): scrolling is a no-op (the cell render is whole).
    ///   * `geo.pitch` — pixel row pitch (`LayoutContext.line_height`; paint, hit-test and arrange all advance rows by it).
    ///   * `geo.inset` — `bevel_width + control_pad` (the sunken frame + interior inset, both sides).
    geo: scroll_cursor.RowStack = .{},
    /// Cell-mode cursor-follow: if set, `setSelected` calls `sv.ensureVisible` with the selected row's
    /// content-space coordinates so the enclosing viewport scrolls to keep the item visible. Wire this
    /// when wrapping a long List in a `ScrollViewer` for cell-mode scrolling — native mode has its own
    /// `scrollToSelected` / `paintFn` virtualization and does not use this link.
    follow_sv: ?*ScrollViewer = null,
    /// What Ctrl+C / Ctrl+Insert does (`copy.zig`): the built-in text, nothing (the key goes on), or the app's writer.
    copy: Copy = .selection,
    /// Told what the clipboard answered, after a copy that offered text (an app words "copied" for `.ok`, "sent" for `.sent`).
    on_copied: ?OnCopied = null,
    /// Row `index`'s style, laid over the list's own (`Control.style`). null: every row uses the list's style. Asked
    /// only for rows being drawn; `ctx` is `control.ctx`. The selection rule (`rowCue`) stays above it.
    row_style: ?*const fn (list: *const List, index: usize, ctx: ?*anyopaque) core.Style = null,

    pub const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .native = .{ .widget = widgetFn },
        .paint = paintFn,
        .activate_at = onPointer,
        // Content-owning paint leaf: paintFn draws ALL rows + the selection highlight itself, so the pixel
        // paint walk must NOT recurse into the row children (that re-painted each row a second time at its
        // arranged rect — the metal "doubled-list" bug). Hit-test/semantics still walk the rows.
        .paints_subtree = true,
        .content_view = contentViewFn,
    };

    /// Build a row per item into `alloc`. The allocation is the caller's to free (e.g. reset the arena
    /// on rebuild); `List` doesn't free — its lifetime is the allocator's (the allocator is CAPTURED for
    /// `setItems`). The `items` slice itself is also caller-owned and must outlive the control (the
    /// native LISTBOX descriptor exposes it directly).
    pub fn init(alloc: std.mem.Allocator, items: []const []const u8) !List {
        const built = try makeRows(alloc, items);
        return .{
            .control = .{ .vtable = &vtable, .role = .list, .on_keystroke = onKeystroke, .on_invalidate = onInvalidate, .on_wheel = onWheel, .on_context_request = onContextRequest },
            .rows = built.rows,
            .kids = built.kids,
            .items = items,
            .alloc = alloc,
        };
    }

    /// Rows project as NAMED LISTITEMS by default — a row is semantically an item, not an anonymous
    /// `.group` label, so a bare List no longer vanishes from the semantic face (pre-default, every
    /// agent-faced consumer re-augmented its rows by hand — the progman boilerplate). An app still adds
    /// per-row ACTIONS (+ ctx) itself: verbs are app policy; identity is not.
    fn makeRows(alloc: std.mem.Allocator, items: []const []const u8) !struct { rows: []TextBlock, kids: []*Control } {
        const rows = try alloc.alloc(TextBlock, items.len);
        const kids = try alloc.alloc(*Control, items.len);
        for (items, 0..) |item, i| {
            rows[i] = TextBlock.init(item);
            rows[i].control.role = .listitem;
            rows[i].control.name = item;
            kids[i] = &rows[i].control;
        }
        return .{ .rows = rows, .kids = kids };
    }

    /// Replace the item set IN PLACE, preserving the selection (clamped), the signal binding, and the
    /// handler wiring (`on_confirm`/`control.ctx`) — the retained-View rebuild path: reset the owning
    /// arena FIRST, then call this (it reallocates from the allocator `init` captured; the old rows'
    /// memory is the caller's arena to reclaim). Row augmentation (actions/ctx) must be re-applied by
    /// the caller — the rows are fresh controls.
    pub fn setItems(self: *List, items: []const []const u8) !void {
        const built = try makeRows(self.alloc, items);
        self.rows = built.rows;
        self.kids = built.kids;
        self.items = items;
        self.items_gen +%= 1;
        self.win.follow = .{}; // the next arrange re-follows the (clamped) selection
        self.win.forget(); // the fresh rows are unarranged
        self.sem_full = true;
        switch (self.sel) { // a bound signal is the app's: a value past the new end just reads as none
            .local => |l| if (l) |s| {
                self.sel = .{ .local = if (items.len == 0) null else @min(s, items.len - 1) };
            },
            .bound => {},
        }
        if (items.len == 0) {
            self.win.top = 0;
        } else if (self.win.top >= items.len) {
            self.win.top = items.len - 1;
        }
        self.control.invalidate(.measure);
    }

    /// `c` as the `List` embedding it, only if it really is one (vtable identity, not a descriptor kind).
    pub fn fromControl(c: *Control) ?*List {
        return core.downcast(List, c);
    }

    /// The effective selected index (reads through the bound signal if one is set).
    pub fn selectedIndex(self: *const List) ?usize {
        return switch (self.sel) {
            .local => |l| l,
            // A signal value past the current items length is treated as "nothing selected" gracefully.
            .bound => |s| if (s.get() >= self.items.len) null else s.get(),
        };
    }

    /// Set the selected index. Clamps to valid range (no-op on empty list). Propagates through the
    /// signal if one is bound, fires on_confirm if `confirm` is true, invalidates visually.
    pub fn setSelected(self: *List, idx: usize, confirm: bool) void {
        if (self.items.len == 0) return;
        const clamped = @min(idx, self.items.len - 1);
        const old = self.selectedIndex();
        switch (self.sel) {
            .local => self.sel = .{ .local = clamped },
            .bound => |s| s.set(clamped),
        }
        self.scrollToSelected(); // native: keep the new selection inside the visible row window
        // Cell-mode cursor-follow: notify the enclosing ScrollViewer (if wired) so the viewport
        // scrolls to keep the selection visible. Rows are arranged at y=0,1,… inside the SV's
        // content space (the SV re-arranges the List at origin 0,0 in its scratch), so rect.y
        // IS the content-space row index after the first layout pass.
        if (self.follow_sv) |sv| {
            const row = &self.rows[clamped];
            const ry = row.control.rect.y;
            // Use the arranged height; fall back to desired, then to 1 (single cell row).
            const rh: u16 = if (row.control.rect.h > 0) row.control.rect.h else if (row.control.desired.h > 0) row.control.desired.h else 1;
            sv.ensureVisible(ry, rh);
        }
        if (old != clamped) self.control.invalidate(.visual);
        if (confirm) {
            if (self.on_confirm) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Bind to a `Signal(usize)`. External `sig.set(n)` drives the List selection.
    pub fn bindSelected(self: *List, sig: *Signal(usize)) error{TooManySubscribers}!void {
        var cur: ?*Signal(usize) = switch (self.sel) {
            .bound => |b| b,
            .local => null,
        };
        try bindOptional(usize, &cur, &self.control, sig, .visual);
        self.sel = .{ .bound = sig };
        // Invalidate so `onInvalidate` (below) syncs `sem_state.selected` on the rows RIGHT NOW — a
        // semantic read immediately after bind, with no frame in between, must see the bound value
        // (01M28PCSY finding 1), not wait for the next render.
        self.control.invalidate(.visual);
    }

    /// Drop the signal binding.
    pub fn unbindSelected(self: *List) void {
        var cur: ?*Signal(usize) = switch (self.sel) {
            .bound => |b| b,
            .local => return,
        };
        const was = self.selectedIndex(); // keep showing what the signal showed
        unbindOptional(usize, &cur, null, &self.control);
        self.sel = .{ .local = was };
    }

    /// The built-in copy text: the selected item, nothing when none is selected.
    pub fn writeSelection(self: *const List, out: *std.Io.Writer) std.Io.Writer.Error!void {
        const idx = self.selectedIndex() orelse return;
        try copy_mod.writeCell(out, self.items[idx]);
    }

    /// What Ctrl+C does; also for a "Copy" menu row. null: `copy` is `.off`, or there was nothing to copy.
    pub fn copySelection(self: *List) ?core.clipboard.Result {
        return copy_mod.run(self, self.alloc);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *List = @fieldParentPtr("control", c);
        if (copy_mod.handleKey(self, self.alloc, ks)) return true; // before the empty early-out: see copy.zig
        if (self.items.len == 0) return false;
        if (scroll_cursor.stepRow(ks, self.selectedIndex(), self.items.len, if (self.geo.pitch == 0) 0 else self.viewportRows())) |to| {
            if (to != self.selectedIndex()) self.setSelected(to, false);
            return true;
        }
        switch (ks) {
            .chord => |ch| if (ch.key == .enter) { // confirm current selection
                if (self.selectedIndex()) |idx| self.setSelected(idx, true);
                return true;
            },
            .text => {},
        }
        return false;
    }

    /// Native projection: a scrollable single-select row list. The cell render stays a stack of text rows
    /// (unchanged); only the native-widget backend consults this. Items come straight from the caller's
    /// slice (which `List.init` retained) so the backend can `LB_ADDSTRING` each row.
    /// Win32: `LBN_SELCHANGE` → `setSelected(idx, false)` and `LBN_DBLCLK` → `setSelected(idx, true)`
    /// are routed from the backend's `onCommand` pump (win32.zig) — wired, no action needed here.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const List = @fieldParentPtr("control", c);
        const sel = self.selectedIndex();
        return .{ .payload = .{ .listbox = .{ .items = self.items, .items_gen = self.items_gen, .selected = sel } } };
    }

    // Vertical stack over the dynamic child set (the StackPanel algebra, unit-polymorphic via `ctx`).
    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *List = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.kids) |child| {
            const remaining = Size{ .w = avail.w, .h = avail.h -| h };
            const d = child.measure(remaining, ctx);
            w = @max(w, d.w);
            h +|= d.h;
        }
        // Native: add the LISTBOX frame inset the paintFn reserves (rows start at +pad and stop at
        // r.h-pad, pad = bevel_width+control_pad) so the field is tall enough for ALL rows — else the
        // last row falls past `inner_bottom` and clips (the metal "last item missing" bug). Also capture
        // the row pitch + inset so `scrollToSelected` can size the viewport without a painter.
        self.geo = scroll_cursor.RowStack.field(ctx);
        h +|= 2 *| self.geo.inset;
        return .{ .w = w, .h = h };
    }

    /// Rows that fit in the NATIVE viewport: the inner field height (rect.h minus the frame inset on both
    /// sides) divided by the row pitch — matching how many rows `paintFn` draws before breaking. At least 1.
    fn viewportRows(self: *const List) usize {
        if (self.geo.pitch == 0) return self.rows.len; // cell mode: the render paints every row
        return self.geo.rowsFit(self.control.rect.h);
    }

    /// NATIVE only: shift `win.top` so the selected row stays within the visible window (cursor-follow,
    /// mirroring `TableView.scrollToCursor`). No-op in CELL mode (the render paints every row) or before the
    /// first layout (rect.h == 0). Driven off `selectedIndex()` so a signal-driven selection follows too.
    fn scrollToSelected(self: *List) void {
        if (self.geo.pitch == 0 or self.control.rect.h == 0) return;
        const sel = self.selectedIndex() orelse return;
        self.win.followNow(sel, self.viewportRows());
        self.layoutRows(self.control.rect);
    }

    /// The arrange pass's follow: only when the selection or the viewport changed since the last one (the
    /// first layout, a resize, a selection a bound signal moved). A wheel moves `win.top` without the
    /// selection, and the layout that follows must leave it there.
    fn followIfChanged(self: *List) void {
        if (self.geo.pitch == 0 or self.control.rect.h == 0) return;
        const sel = self.selectedIndex() orelse return;
        self.win.followIfChanged(sel, self.viewportRows());
    }

    /// The wheel scrolls the native window by rows and never the selection. In the cell look a List has no
    /// window of its own (it paints every row), so it declines and the enclosing ScrollViewer takes it.
    fn onWheel(c: *Control, ev: pointer.WheelEvent) bool {
        const self: *List = @fieldParentPtr("control", c);
        if (self.geo.pitch == 0 or self.control.rect.h == 0) return false;
        if (!self.win.wheel(ev, self.rows.len, self.viewportRows(), self.geo.pitch)) return false;
        self.layoutRows(self.control.rect);
        self.control.invalidate(.visual);
        return true;
    }

    /// Arrange the rows of the window and give every other row an EMPTY rect (which covers nothing), in both
    /// looks. NATIVE: rows `[win.top, win.top + viewportRows)` at `final.y + (i - win.top) * geo.pitch` (relative
    /// to the window, so a row index of any size stays inside the u16 pixel range; an absolute `i * geo.pitch`
    /// saturated past row ~8191 and every later row hit-tested as the List). CELL: from row 0 down while a
    /// cell line is left, so a List shrunk below its rows does not leave the later rows at stale rects drawn
    /// past its bottom. Re-run whenever the window moves (arrange, wheel, cursor-follow); only the old and new
    /// windows are touched, so a scroll is O(window).
    fn layoutRows(self: *List, final: Rect) void {
        const n = self.kids.len;
        var lo: usize = 0;
        var hi: usize = 0;
        if (self.geo.pitch != 0) {
            lo = @min(self.win.top, n);
            hi = @min(n, lo +| self.viewportRows());
            const content = self.geo.content(); // kids sit in content space: `contentViewFn` adds the frame inset
            for (lo..hi) |i| {
                const y: u16 = @intCast(@min(content.bandTop(final, i - lo), std.math.maxInt(u16)));
                self.kids[i].arrange(.{ .x = final.x, .y = y, .w = final.w, .h = self.geo.pitch });
            }
        } else {
            var y = final.y;
            const bottom = final.y +| final.h;
            while (hi < n) : (hi += 1) {
                if (y >= bottom) break;
                const child = self.kids[hi];
                const ch = @min(child.desired.h, bottom - y);
                child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
                y +|= ch;
            }
        }
        const Empty = struct {
            list: *List,
            at: Rect,
            fn empty(e: @This(), i: usize) void {
                if (i < e.list.kids.len) e.list.kids[i].arrange(.{ .x = e.at.x, .y = e.at.y, .w = 0, .h = 0 });
            }
        };
        self.win.relayout(lo, hi, Empty{ .list = self, .at = final }, Empty.empty);
    }

    /// Click activation (`Control.VTable.activate_at`): select the row under the point in the cell and pixel
    /// looks too (the Win32 LISTBOX does it itself), and a click on the row that is already selected confirms
    /// it (`on_confirm`), as a second click does in a LISTBOX. A click that lands on no row is not taken.
    fn onPointer(c: *Control, _: u16, y: u16, _: core.CapSet) bool {
        const self: *List = @fieldParentPtr("control", c);
        const row = self.geo.rowAt(self.control.rect, y, &self.win, self.viewportRows(), self.rows.len) orelse return false;
        self.setSelected(row, self.selectedIndex() == row);
        return true;
    }

    /// The ONE model step of a context request, for every projection: a right-clicked row is selected, then the
    /// hook gets it. `row` null leaves the selection alone and reports a null row. False, with nothing done, when
    /// no hook is set, so the request continues outward.
    pub fn requestContext(self: *List, row: ?usize, x: u16, y: u16, source: core.ContextRequest.Source) bool {
        const hook = self.on_context orelse return false;
        var shown: ?usize = null;
        if (row) |r| if (r < self.rows.len) {
            if (self.selectedIndex() != r) self.setSelected(r, false);
            shown = r;
        };
        hook(&self.control, shown, x, y, source, self.control.ctx);
        return true;
    }

    /// `Control.on_context_request`: a pointer request resolves the row at the point (the frame and the blank
    /// area below the rows are a null row); the keyboard asks about the selected row, scrolled into view,
    /// anchored at the bottom-left of its shown rect.
    fn onContextRequest(c: *Control, req: core.ContextRequest) bool {
        const self: *List = @fieldParentPtr("control", c);
        if (self.on_context == null) return false;
        if (req.source == .keyboard) {
            const sel = self.selectedIndex() orelse return self.requestContext(null, req.x, req.y, req.source);
            self.scrollToSelected();
            const a = scroll_cursor.contextAnchor(self.rowShownRect(sel), req);
            return self.requestContext(sel, a.x, a.y, req.source);
        }
        const shown = core.shownRect(&self.control) orelse return self.requestContext(null, req.x, req.y, req.source);
        if (req.y < shown.y) return self.requestContext(null, req.x, req.y, req.source);
        const row = self.geo.rowAtOffset(req.y - shown.y, self.win.top, self.viewportRows(), self.rows.len);
        return self.requestContext(row, req.x, req.y, req.source);
    }

    /// Where row `i` is shown: its arranged rect (both looks arrange the window's rows at real rects).
    fn rowShownRect(self: *const List, i: usize) ?Rect {
        if (i >= self.rows.len) return null;
        return core.shownRect(&self.rows[i].control);
    }

    /// Write `sem_state.selected` on every row from `selectedIndex()` — the ONE place this happens,
    /// called from `onInvalidate` (below) so it runs at every change site that reaches
    /// `control.invalidate` (`setSelected`, `bindSelected`, `setItems`, AND an externally-bound
    /// signal's `sig.set()`, which invalidates `self.control` through the `bindOptional` subscription
    /// — the path a per-site call can't reach directly, since `Signal(T)` only fans out an
    /// invalidation level, never a callback). `renderFn` still calls this too (belt + suspenders: the
    /// definitive backstop for any invalidation path this doesn't yet cover) — 01M28PCSY finding 1: a
    /// semantic read with NO frame in between a change and the read must see the new selection, not
    /// wait for the next render.
    fn syncSemSelected(self: *List) void {
        const sel = self.selectedIndex();
        if (self.sem_full) {
            for (self.kids, 0..) |child, i| child.sem_state.selected = sel != null and i == sel.?;
            self.sem_full = false;
        } else if (sel != self.sem_sel) {
            // Only the row that lost the selection and the row that gained it change.
            if (self.sem_sel) |o| if (o < self.kids.len) {
                self.kids[o].sem_state.selected = false;
            };
            if (sel) |n| if (n < self.kids.len) {
                self.kids[n].sem_state.selected = true;
            };
        }
        self.sem_sel = sel;
    }

    /// `Control.on_invalidate` bridge (the same pattern `Computed`'s stub uses): fires synchronously
    /// on every `self.control.invalidate(...)`, regardless of source — including a bound signal's
    /// `notify()`, which invalidates `self.control` but has no other way to reach List's own code.
    fn onInvalidate(c: *Control) void {
        const self: *List = @fieldParentPtr("control", c);
        self.syncSemSelected();
    }

    /// Where the rows are shown. Cell look: where they were arranged. Native look: `paintFn` draws row `i`
    /// at `inner.y + (i - win.top) * lh` inside the frame, and the visible window's rows are arranged at
    /// `rect.y + (i - win.top) * lh` (see `layoutRows`), so the offset is just the frame inset; the
    /// clip is the field's whole rows, so the frame and the slack under the last row hit the List itself.
    fn contentViewFn(c: *const Control) core.ContentView {
        const self: *const List = @fieldParentPtr("control", c);
        const r = c.rect;
        if (self.geo.pitch == 0) return .{ .dx = 0, .dy = 0, .clip = r };
        const pad: u16 = self.geo.inset;
        const inner_h: u16 = r.h -| 2 *| pad;
        const whole: u16 = @intCast(@min(self.viewportRows() * self.geo.pitch, inner_h));
        return .{
            .dx = pad,
            .dy = pad,
            .clip = .{ .x = r.x +| pad, .y = r.y +| pad, .w = r.w -| 2 *| pad, .h = whole },
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *List = @fieldParentPtr("control", c);
        self.followIfChanged(); // native: re-sync the scroll offset to a changed selection or rect height
        self.layoutRows(final);
    }
    /// Row `i`'s effective style: the list's own with `row_style` laid over it. The rows are this list's parts, so
    /// they take it explicitly (`renderAs` / `themed`); nothing reaches content the app supplied.
    fn styleOf(self: *const List, i: usize) core.Style {
        const own = self.control.style;
        const f = self.row_style orelse return own;
        return f(self, i, self.control.ctx).over(own);
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const List = @fieldParentPtr("control", c);
        // Backstop: `onInvalidate` (above) is the primary sync point (every change site routes through
        // `control.invalidate`), but re-sync here too so render is never the one path that can regress
        // to stale (01M28KC9J: a bind that subscribed + invalidated but rendered a stale selection
        // passed silently).
        @constCast(self).syncSemSelected();
        const sel_idx = self.selectedIndex();
        for (self.kids, 0..) |child, i| {
            const st = self.styleOf(i);
            if (sel_idx != null and i == sel_idx.?) {
                // The selected row inks the accent; when the list is FOCUSED the row is also an accent-filled
                // band (bg ink over it), so a focused list reads differently from an unfocused one that
                // still shows its selection (01M8Y11TZ).
                child.renderAs(s, st);
                const r = child.rect;
                const cue = c.rowCue(true, s.host_focused);
                const row_theme = st.themed(s.theme);
                const fg = cue.ink(&row_theme);
                const has_focus = cue == .selected_focused;
                const accent = s.theme.color(.accent);
                var col: u16 = r.x;
                while (col < r.x +| r.w) : (col += 1) {
                    var row: u16 = r.y;
                    while (row < r.y +| r.h) : (row += 1) {
                        var cell = s.at(col, row);
                        cell.fg = fg;
                        if (has_focus) cell.bg = accent;
                        s.set(col, row, cell);
                    }
                }
            } else {
                child.renderAs(s, st);
            }
        }
    }
    fn childrenFn(c: *Control) []const *Control {
        const self: *const List = @fieldParentPtr("control", c);
        return self.kids;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native USER32 LISTBOX). DEFINING feature: a
    /// SUNKEN frame around a recessed row region, with the SELECTION highlight (accent-filled row) marking
    /// the selected item. Each row's text is drawn here (the pixel backend's `paintControl` is flat — it
    /// does not recurse into the row children), inset by the bevel + pad. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const List = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) Recessed field fill + the sunken frame (the LISTBOX border); `inner` is the content rect.
        const inner = painter.sunkenField(r, theme, m, c.style.elevationOr(.recessed));

        // 2) Rows, one pixel-line-height apart, inset by the bevel + pad. The selected row gets an accent
        //    fill (the selection highlight) with the bg color inked over it; others ink fg over bg.
        // The geometry layout captured (`measureFn`), so a painted row sits where its control was arranged and
        // hit-tests (an atlas layout context's line height is not the painter font's); the painter's own only when
        // never measured.
        const geo: scroll_cursor.RowStack = if (self.geo.native()) self.geo else .{ .pitch = painter.ps.metrics.line_height, .inset = @intCast(inner.x -| r.x) };
        const sel_idx = self.selectedIndex();

        // VIRTUALIZED: the visible window starts at `win.top` (cursor-follow keeps the selection inside
        // it — synced in arrange / setSelected). Display row `i` paints at the band of slot `i - win.top`.
        var i: usize = self.win.top;
        while (i < self.rows.len) : (i += 1) {
            const band = geo.rowRect(scroll_cursor.rectOf(r), i - self.win.top) orelse break; // past the inner field
            const is_sel = sel_idx != null and i == sel_idx.?;
            // Focused: accent-filled highlight row spanning the inner width. Unfocused: accent ink only.
            const cue = c.rowCue(is_sel, painter.ps.host_focused);
            const st = self.styleOf(i);
            const row_theme = st.themed(theme);
            const band_px = PixelRect{ .x = band.x, .y = band.y, .w = band.w, .h = band.h };
            if (cue != .selected_focused and st.bg != null) painter.fillRect(band_px, painter.fill(&row_theme, .bg));
            painter.rowBand(&row_theme, band_px, cue);
            painter.rowText(&row_theme, band.x, band.y, self.items[i], cue);
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "List: builds an arena-allocated row per item, stacked vertically" {
    var buf: [4096]u8 = undefined; // a stack arena: no per-row free, no leak-tracking
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "alpha", "beta", "gamma" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), list.control.desired.w); // widest row ("alpha"/"gamma")
    try testing.expectEqual(@as(u16, 3), list.control.desired.h); // one row per item
    list.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 10 });
    var s = try Surface.init(testing.allocator, 20, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "a")); // alpha  (row 0)
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "b")); // beta   (row 1)
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "g")); // gamma  (row 2)
}

test "List: an empty item set is a zero-size, child-free control" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var list = try List.init(fba.allocator(), &.{});
    const d = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
    try testing.expectEqual(@as(usize, 0), list.control.vtable.children(&list.control).len);
}

test "List: maps to WidgetKind.listbox, descriptor carries the source items" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "one", "two", "three" };
    var list = try List.init(fba.allocator(), &items);
    const wgt = list.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.listbox, wgt.kind());
    try testing.expectEqual(@as(usize, 3), wgt.items().len);
    try testing.expectEqualStrings("one", wgt.items()[0]);
    try testing.expectEqualStrings("three", wgt.items()[2]);
    try testing.expectEqual(core.Role.list, list.control.role); // semantic role set in init
}

// ── selection model tests ────────────────────────────────────────────────────────────────────────

test "List: selected is null by default; setSelected changes it and invalidates" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
    list.control.needs_render = false;
    list.setSelected(1, false);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    try testing.expect(list.control.needs_render); // invalidated
}

test "List: setSelected clamps to valid range (no panic on out-of-bounds)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "X", "Y" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(99, false); // clamped to len-1 = 1
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
}

test "List: setSelected is no-op on empty list (no panic)" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var list = try List.init(fba.allocator(), &.{});
    list.setSelected(0, false); // must not panic
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
}

test "List: Up/Down keys move selection; Down from null selects first; clamped at ends" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    // Down from null → selects index 0
    _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
    // Down → 1
    _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    // Down → 2
    _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    // Down at end — clamped, stays at 2 (no wrap)
    _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    // Up → 1
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    // Up → 0
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
    // Up at 0 — clamped, stays at 0
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
}

test "List: rows default to NAMED .listitem (a bare List no longer vanishes from the semantic face)" {
    const items = [_][]const u8{ "alpha", "beta" };
    const list = try List.init(testing.allocator, &items);
    defer testing.allocator.free(list.rows);
    defer testing.allocator.free(list.kids);
    try testing.expectEqual(core.Role.listitem, list.rows[0].control.role);
    try testing.expectEqualStrings("alpha", list.rows[0].control.name);
    try testing.expectEqual(core.Role.listitem, list.rows[1].control.role);
    try testing.expectEqualStrings("beta", list.rows[1].control.name);
    try testing.expectEqual(@as(usize, 0), list.rows[0].control.actions.len); // verbs stay app policy
}

test "List: setItems replaces rows in place, preserving selection (clamped) + handler wiring" {
    var arena_buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena_buf);
    const items3 = [_][]const u8{ "a", "b", "c" };
    var list = try List.init(fba.allocator(), &items3);
    var confirmed: usize = 99;
    const H = struct {
        fn f(_: *Control, idx: usize, ctx: ?*anyopaque) void {
            const p: *usize = @ptrCast(@alignCast(ctx.?));
            p.* = idx;
        }
    };
    list.on_confirm = H.f;
    list.control.ctx = &confirmed;
    list.setSelected(2, false);
    // The retained-View rebuild: reset the arena, then setItems — selection clamps, wiring survives.
    fba.reset();
    const items2 = [_][]const u8{ "x", "y" };
    try list.setItems(&items2);
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex()); // 2 clamped to the new last row
    try testing.expectEqualStrings("y", list.rows[1].control.name); // fresh named listitem rows
    list.setSelected(0, true); // confirm still reaches the SAME handler through the SAME ctx
    try testing.expectEqual(@as(usize, 0), confirmed);
}

test "List: setItems bumps items_gen (also for the same buffer) and the descriptor carries it" {
    var arena_buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena_buf);
    var buf = [_][]const u8{ "a", "b" };
    var list = try List.init(fba.allocator(), &buf);
    const g0 = list.control.nativeWidget().?.payload.listbox.items_gen;
    buf[0] = "changed"; // same buffer, new contents
    try list.setItems(&buf);
    const w1 = list.control.nativeWidget().?;
    try testing.expect(w1.payload.listbox.items_gen != g0);
    try testing.expectEqualStrings("changed", w1.items()[0]);
}

test "List: Enter key fires on_confirm with selected index" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var confirmed: usize = 999;
    const onConfirm = struct {
        fn f(_: *Control, idx: usize, ctx: ?*anyopaque) void {
            const p: *usize = @ptrCast(@alignCast(ctx.?));
            p.* = idx;
        }
    }.f;
    list.on_confirm = onConfirm;
    list.control.ctx = &confirmed;
    list.setSelected(2, false);
    _ = list.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(usize, 2), confirmed);
}

test "List: selected row is rendered with accent color; other rows use default fg" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false); // select "BB" (row 1)
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    const accent = s.theme.color(.accent);
    const fg = s.theme.color(.fg);
    // Row 1 ("BB" at y=1) must use accent color.
    try testing.expectEqual(accent, s.at(0, 1).fg);
    // Row 0 ("AA" at y=0) must use default fg (not accent).
    try testing.expectEqual(fg, s.at(0, 0).fg);
    // Row 2 ("CC" at y=2) must use default fg.
    try testing.expectEqual(fg, s.at(0, 2).fg);
}

test "List: render syncs sem_state.selected onto the selected row's control" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);

    list.setSelected(1, false); // select "BB" (row 1)
    list.control.render(&s);
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(list.kids[1].sem_state.selected);
    try testing.expect(!list.kids[2].sem_state.selected);

    // A stale render would leave row 1 marked selected — move the selection and re-render, so the
    // failable check is a REAL new-value assertion, not a fixture that happens to match once.
    list.setSelected(2, false); // select "CC" (row 2)
    list.control.render(&s);
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(!list.kids[1].sem_state.selected);
    try testing.expect(list.kids[2].sem_state.selected);
}

test "List: signal-driven selection also syncs sem_state.selected on render" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(0);
    try list.bindSelected(&sig);
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);

    sig.set(2); // external set, never touches List.setSelected
    list.control.render(&s);
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(!list.kids[1].sem_state.selected);
    try testing.expect(list.kids[2].sem_state.selected);
}

// ── 01M28PCSY finding 1: sem_state.selected syncs at every change site, NOT only at render ─────────

test "List: setSelected syncs sem_state.selected immediately, with NO frame in between" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false); // select "B" -- NO measure/arrange/render call before the check below
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(list.kids[1].sem_state.selected); // stale (false) before the fix
    try testing.expect(!list.kids[2].sem_state.selected);
}

test "List: bindSelected syncs sem_state.selected from the bound signal's CURRENT value immediately" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(2); // pre-set BEFORE binding
    try list.bindSelected(&sig); // NO measure/arrange/render call before the check below
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(!list.kids[1].sem_state.selected);
    try testing.expect(list.kids[2].sem_state.selected); // stale (false) before the fix
}

test "List: an external sig.set() (never touching setSelected) syncs sem_state.selected immediately" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(0);
    try list.bindSelected(&sig);
    // Drives List.control.invalidate(.visual) through the bindOptional subscription alone -- the path a
    // per-site call in List's own methods can't reach; onInvalidate is what picks it up. NO measure/
    // arrange/render call before the check below (the exact bug: a bind that subscribed + invalidated
    // but left the semantic read stale until the next frame).
    sig.set(2);
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(!list.kids[1].sem_state.selected);
    try testing.expect(list.kids[2].sem_state.selected); // stale (false) before the fix
}

test "List: setItems (fresh rows, clamped selection) syncs sem_state.selected immediately" {
    var arena_buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena_buf);
    const items3 = [_][]const u8{ "a", "b", "c" };
    var list = try List.init(fba.allocator(), &items3);
    list.setSelected(2, false); // select "c" (last row)
    fba.reset(); // the retained-View rebuild pattern (mirrors the setItems test below)
    const items2 = [_][]const u8{ "x", "y" }; // fewer rows -- selection clamps to the new last row (1)
    try list.setItems(&items2); // NO measure/arrange/render call before the check below
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(list.kids[1].sem_state.selected); // a fresh row defaults to false -- must be synced
}

test "List: signal binding — sig.set drives selection; local changes propagate back" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(0);
    try list.bindSelected(&sig);
    // Signal-driven: external set → list sees it
    list.control.needs_render = false;
    sig.set(2);
    try testing.expect(list.control.needs_render); // signal invalidated
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    // Local-driven: setSelected writes back through the signal
    list.setSelected(1, false);
    try testing.expectEqual(@as(usize, 1), sig.get());
}

test "List: signal past list end is treated as no selection (graceful clamp)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B" };
    var list = try List.init(fba.allocator(), &items);
    var sig = Signal(usize).init(99); // way past the end
    try list.bindSelected(&sig);
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
}

test "List: widget descriptor carries selected index" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "one", "two", "three" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(2, false);
    const wgt = list.control.nativeWidget().?;
    try testing.expectEqual(@as(?usize, 2), wgt.payload.listbox.selected);
}

test "List: widget descriptor reports NO selection (not row 0) when the model selection is null" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "one", "two" };
    var list = try List.init(fba.allocator(), &items);
    try testing.expectEqual(@as(?usize, null), list.control.nativeWidget().?.payload.listbox.selected);
    list.setSelected(0, false);
    try testing.expectEqual(@as(?usize, 0), list.control.nativeWidget().?.payload.listbox.selected);
}

// ── S5: native pixel paint — List (USER32 LISTBOX: sunken frame + rows + selection highlight) ───────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

test "List native paint: a sunken frame + an accent-filled selection-highlight row" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "alpha", "beta", "gamma" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false); // select "beta" (row 1)
    list.control.focused = true; // the accent FILL is the focused cue (01M8Y11TZ)
    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };

    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);

    // Sunken frame: top-left band reads the calculated shadow (a fixed darken of the lit edge).
    const lit = pxt.rgbaOf(.cyan, false); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0)); // shadow top-left (sunken)
    // The selection highlight inks the accent (yellow) as a row fill. The highlight starts at the inner
    // inset; row 1 sits one line height below row 0. Scan for an accent pixel in the highlight band.
    const accent = pxt.rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4; // bevel_width + control_pad
    const lh: u32 = 8; // font8x8 line height
    const row1_y = pad + lh;
    var found = false;
    var x: u32 = pad;
    while (x < 110) : (x += 1) {
        if (ps.get(x, row1_y + 2) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the selection highlight is present on the selected row
}

fn focusPaint(buf: []u8, focused: bool, host_focused: bool) !PixelSurface {
    var fba = std.heap.FixedBufferAllocator.init(buf);
    const items = [_][]const u8{ "alpha", "beta", "gamma" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false);
    list.control.focused = focused;
    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    ps.host_focused = host_focused;
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);
    return ps;
}

test "List native paint: focus cue — focused vs unfocused differ on the selected row ONLY; an unfocused selection still shows (01M8Y11TZ)" {
    var b1: [4096]u8 = undefined;
    var b2: [4096]u8 = undefined;
    var on = try focusPaint(&b1, true, true);
    defer on.deinit(testing.allocator);
    var off = try focusPaint(&b2, false, true);
    defer off.deinit(testing.allocator);
    const pad: u32 = 2 + 4;
    const lh: u32 = 8;
    const y0 = pad + lh; // row 1
    const d = pxt.bandDiff(&on, &off, y0, y0 + lh);
    try testing.expect(d.inside > 0);
    try testing.expectEqual(@as(usize, 0), d.outside);
    try testing.expectEqual(pxt.rgbaOf(.yellow, true), on.get(100, y0 + 1)); // focused: accent fill past the text
    try testing.expectEqual(pxt.rgbaOf(.black, true), off.get(100, y0 + 1)); // unfocused: no fill
    var found_ink = false; // …but the selection still inks accent
    var x: u32 = pad;
    while (x < 110) : (x += 1) {
        var y = y0;
        while (y < y0 + lh) : (y += 1) {
            if (off.get(x, y) == pxt.rgbaOf(.yellow, false)) found_ink = true;
        }
    }
    try testing.expect(found_ink);
}

test "List cell render: focus cue — focused vs unfocused differ on the selected row ONLY; an unfocused selection still shows (01M8Y11TZ)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false);
    _ = list.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var on = try Surface.init(testing.allocator, 10, 3);
    defer on.deinit(testing.allocator);
    var off = try Surface.init(testing.allocator, 10, 3);
    defer off.deinit(testing.allocator);
    list.control.focused = true;
    list.control.render(&on);
    list.control.focused = false;
    list.control.render(&off);
    var y: u16 = 0;
    while (y < 3) : (y += 1) {
        var x: u16 = 0;
        while (x < 10) : (x += 1) {
            const same = std.meta.eql(on.at(x, y), off.at(x, y));
            if (y == 1) {
                if (x < 2) try testing.expect(!same); // the row's text cells (the band is the row's full width)
            } else try testing.expect(same);
        }
    }
    try testing.expectEqual(on.theme.color(.accent), on.at(0, 1).bg); // focused: accent fill, bg ink
    try testing.expectEqual(on.theme.color(.bg), on.at(0, 1).fg);
    try testing.expectEqual(off.theme.color(.accent), off.at(0, 1).fg); // unfocused: accent ink, no fill
    try testing.expectEqual(core.Color.default, off.at(0, 1).bg);
}

test "List cell projection: the focused selected row presents its accent FILL as a background SGR, not just ink (01M9422ZT)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false);
    _ = list.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var back = try Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    list.control.focused = true;
    list.control.render(&back);
    var blank = try Surface.init(testing.allocator, back.w, back.h);
    defer blank.deinit(testing.allocator);
    var out = render.AnsiBuf{};
    try testing.expect(try render.diffToAnsi(&blank, &back, &out));
    const theme = back.theme;
    const ink = theme.color(.bg);
    const fill = theme.color(.accent);
    try testing.expect(ink != fill and fill != .default and ink != .default); // else the bytes below prove nothing
    // The row's first cell: cursor move, then fg = the bg token, bg = the accent token, then the glyph.
    const want = [_]u8{ 0x1b, '[', '3', '0' + (@backingInt(ink) - 1), 'm', 0x1b, '[', '4', '0' + (@backingInt(fill) - 1), 'm', "BB"[0] };
    const move = "\x1b[2;1H";
    const at = std.mem.find(u8, out.slice(), move) orelse return error.TestUnexpectedResult;
    try testing.expect(std.mem.startsWith(u8, out.slice()[at + move.len ..], &want));
}

test "List native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B" };
    var list = try List.init(fba.allocator(), &items);
    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };
    try testing.expect(!list.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "List native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false);
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    var s = try Surface.init(testing.allocator, 10, 10);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expectEqual(s.theme.color(.accent), s.at(0, 1).fg); // selected row accent — unperturbed
    try testing.expectEqual(s.theme.color(.fg), s.at(0, 0).fg); // unselected row fg
}

// ── 01KW9AVCY: native scrolling / virtualization — paintFn honors win.top + cursor-follow ──────────

const native_pm = core.PixelMetrics{}; // defaults: bevel_width=2, control_pad=4 → pad=6; font8x8 line_height=8

fn nativeCtx() core.LayoutContext {
    return pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &native_pm);
}

test "List native viewport: viewportRows = inner_h / line_height (native); cell mode shows all rows" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "a", "b", "c", "d", "e" };
    var list = try List.init(fba.allocator(), &items);
    // Native (font8x8): pad=6, lh=8. rect.h=40 → inner_h=28 → 3 rows fit.
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx());
    list.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 40 };
    try testing.expectEqual(@as(u16, 8), list.geo.pitch);
    try testing.expectEqual(@as(u16, 6), list.geo.inset);
    try testing.expectEqual(@as(usize, 3), list.viewportRows());
}

test "List native virt: cursor-follow scrolls the window; the selected row paints inside the field" {
    var buf: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "i0", "i1", "i2", "i3", "i4", "i5", "i6", "i7", "i8", "i9" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx()); // 3 rows visible
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    try testing.expectEqual(@as(usize, 3), list.viewportRows());
    // Select the LAST item: win.top must follow so it stays visible (the bug = it didn't, last was clipped).
    list.setSelected(9, false);
    try testing.expectEqual(@as(usize, 7), list.win.top); // window [7,8,9] keeps row 9 at the bottom
    // Paint: the selected row's accent highlight lands inside the field (it scrolled into view).
    var ps = try PixelSurface.init(testing.allocator, 200, 40);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 40 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);
    const accent = pxt.rgbaOf(.yellow, true);
    const pad: u32 = 6;
    const lh: u32 = 8;
    const rel: u32 = 9 - 7;
    const sel_y = pad + rel * lh + 2; // selected row band, a couple px in
    var found = false;
    var x: u32 = pad;
    while (x < 190) : (x += 1) {
        if (ps.get(x, sel_y) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the selected row is rendered within the viewport — reachable, not clipped off
}

test "List native virt: a list shorter than the viewport never scrolls (win.top stays 0)" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "x", "y" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 200, .h = 120 }, nativeCtx()); // plenty of room
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 120 });
    list.setSelected(1, false); // select the last (still within view)
    try testing.expectEqual(@as(usize, 0), list.win.top);
}

test "List native virt: an empty list does not scroll or panic (win.top stays 0)" {
    var fba = std.heap.FixedBufferAllocator.init(&[_]u8{});
    var list = try List.init(fba.allocator(), &.{});
    list.geo.pitch = 8; // pretend native; no rows, no selection
    list.geo.inset = 6;
    list.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 40 };
    list.scrollToSelected(); // must be a no-op (selectedIndex() is null)
    try testing.expectEqual(@as(usize, 0), list.win.top);
}

// ── 01KWBWDEC: cell-mode follow_sv — List + ScrollViewer viewport cursor-follow ─────────────────

test "List.follow_sv: setSelected scrolls the enclosing ScrollViewer to keep selection visible" {
    // Build a 20-item List wrapped in a 5-row ScrollViewer and wire follow_sv.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_][]const u8{
        "i00", "i01", "i02", "i03", "i04", "i05", "i06", "i07", "i08", "i09",
        "i10", "i11", "i12", "i13", "i14", "i15", "i16", "i17", "i18", "i19",
    };
    var list = try List.init(a, &items);
    var sv = ScrollViewer.init(testing.allocator, &list.control);
    defer sv.deinit();
    list.follow_sv = &sv;
    // Measure + arrange: the ScrollViewer arranges the List at (0,0), so row i → rect.y = i.
    _ = sv.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 5 }); // viewport 5 rows
    // Initial selection at row 0: scroll_y stays 0 (already visible).
    list.setSelected(0, false);
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
    // Select item 10 (rect.y=10): below the viewport (0+5=5 ≤ 10). sv.scroll_y should advance.
    // ensureVisible(10, 1): bottom = 11, vp_bottom = 0+5 = 5 < 11 → scroll_y = 11-5 = 6.
    list.setSelected(10, false);
    try testing.expectEqual(@as(u16, 6), sv.scroll_y); // row 10 at viewport bottom (rows 6..10)
    // Select item 19 (the last): scroll_y advances to max = 20-5 = 15.
    list.setSelected(19, false);
    try testing.expectEqual(@as(u16, 15), sv.scroll_y);
    // Select item 0 again: above the viewport (0 < 15). sv.scroll_y snaps to 0.
    list.setSelected(0, false);
    try testing.expectEqual(@as(u16, 0), sv.scroll_y);
}

test "List.follow_sv: null (default) — no crash, native behavior unaffected" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    try testing.expect(list.follow_sv == null); // default
    list.setSelected(2, false); // must not crash when follow_sv is null
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
}

test "List.follow_sv: wired with key navigation — arrows scroll the viewport" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_][]const u8{
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "j",
    };
    var list = try List.init(a, &items);
    var sv = ScrollViewer.init(testing.allocator, &list.control);
    defer sv.deinit();
    list.follow_sv = &sv;
    _ = sv.control.measure(.{ .w = 4, .h = 3 }, core.layout.cell); // viewport 3 rows
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 3 });
    // Navigate down past the initial viewport window via arrow keys.
    // 5× Down from null: press 1 selects 0, presses 2-5 advance to 1,2,3,4 → selected = 4.
    for (0..5) |_| _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 4), list.selectedIndex());
    // Row 4 at y=4, h=1: bottom=5 > scroll_y(0)+vp_h(3)=3. ensureVisible → scroll_y = 5-3 = 2.
    try testing.expectEqual(@as(u16, 2), sv.scroll_y); // viewport now shows rows 2..4
}

// ── 01KWFH2V1: Windows-style arrow-up nav — selection moves within viewport before scrolling ──────

test "List native nav: arrow-up at list bottom moves selection within viewport before scrolling" {
    // 10-item list, 3-row native viewport (pad=6, lh=8, rect.h=40 → inner_h=28 → vis=3).
    // Navigate DOWN to the last item (index 9) via key presses so win.top=7, viewport=[7,8,9].
    // Windows-style rule: pressing UP moves the SELECTION within the visible rows first;
    // the viewport (win.top) only advances ONCE the selection would leave the top of the window.
    var buf: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "i0", "i1", "i2", "i3", "i4", "i5", "i6", "i7", "i8", "i9" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx()); // 3 rows visible
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    // Navigate DOWN to the last item via arrow keys.
    for (0..10) |_| _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 9), list.selectedIndex());
    try testing.expectEqual(@as(usize, 7), list.win.top); // viewport [7,8,9]
    // UP press 1: selection moves 9→8, stays within viewport — win.top must NOT change.
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 8), list.selectedIndex());
    try testing.expectEqual(@as(usize, 7), list.win.top); // still [7,8,9]
    // UP press 2: selection moves 8→7 (viewport top) — win.top must still NOT change.
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 7), list.selectedIndex());
    try testing.expectEqual(@as(usize, 7), list.win.top); // still [7,8,9], sel at top
    // UP press 3: selection moves 7→6 (leaves the viewport top) — win.top advances by 1.
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 6), list.selectedIndex());
    try testing.expectEqual(@as(usize, 6), list.win.top); // now [6,7,8]
}

test "List.follow_sv: arrow-up at list bottom moves selection within viewport before scrolling" {
    // Cell-mode follow_sv variant: same Windows-style invariant. 10 items, 3-row viewport.
    // Navigate DOWN all the way to item 9 → scroll_y=7, viewport=[7,8,9]. Then press UP:
    //   - UP1/UP2: selection moves within viewport, scroll_y stays 7.
    //   - UP3:     selection leaves viewport top → scroll_y advances to 6 (new viewport [6,7,8]).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_][]const u8{
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "j",
    };
    var list = try List.init(a, &items);
    var sv = ScrollViewer.init(testing.allocator, &list.control);
    defer sv.deinit();
    list.follow_sv = &sv;
    _ = sv.control.measure(.{ .w = 4, .h = 3 }, core.layout.cell); // viewport 3 rows
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 3 });
    // Navigate DOWN to the last item via arrow keys.
    for (0..10) |_| _ = list.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(@as(?usize, 9), list.selectedIndex());
    try testing.expectEqual(@as(u16, 7), sv.scroll_y); // viewport [7,8,9]
    // UP press 1: selection moves 9→8, within viewport — scroll_y must NOT change.
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 8), list.selectedIndex());
    try testing.expectEqual(@as(u16, 7), sv.scroll_y); // still [7,8,9]
    // UP press 2: selection moves 8→7 (viewport top) — scroll_y must still NOT change.
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 7), list.selectedIndex());
    try testing.expectEqual(@as(u16, 7), sv.scroll_y); // still [7,8,9]
    // UP press 3: selection moves 7→6 (leaves viewport top) — scroll_y advances to 6.
    _ = list.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(@as(?usize, 6), list.selectedIndex());
    try testing.expectEqual(@as(u16, 6), sv.scroll_y); // now [6,7,8]
}

// ── the wheel (pointer-model.md item 7) ─────────────────────────────────────────────────────────

test "List native wheel: win.top moves by rows, never the selection, and a layout pass leaves a wheeled view where it is" {
    var buf: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "i0", "i1", "i2", "i3", "i4", "i5", "i6", "i7", "i8", "i9" };
    var list = try List.init(fba.allocator(), &items);
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx()); // 3 rows visible
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    list.setSelected(0, false);
    const wheel = list.control.on_wheel.?;
    try testing.expect(wheel(&list.control, .{ .dy = 360 })); // one detent: three rows
    try testing.expectEqual(@as(usize, 3), list.win.top);
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex()); // a wheel never moves the selection
    // An arrange pass with the selection unchanged keeps the wheeled view (it used to snap back to row 0).
    list.control.needs_arrange = true;
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    try testing.expectEqual(@as(usize, 3), list.win.top);
    // A selection change follows at the change.
    list.setSelected(9, false);
    try testing.expectEqual(@as(usize, 7), list.win.top);
    try testing.expect(wheel(&list.control, .{ .dy = -120 }));
    try testing.expectEqual(@as(usize, 6), list.win.top);
    // The limits decline, so the wheel passes outward.
    try testing.expect(wheel(&list.control, .{ .dy = 1200 }));
    try testing.expectEqual(@as(usize, 7), list.win.top);
    try testing.expect(!wheel(&list.control, .{ .dy = 120 }));
    list.win.top = 0;
    try testing.expect(!wheel(&list.control, .{ .dy = -120 }));
    // A pixel delta is divided by the row pitch (8 px), a remainder kept.
    try testing.expect(wheel(&list.control, .{ .dy = 4, .unit = .pixel })); // a partial row: taken, the view has not moved yet
    try testing.expect(wheel(&list.control, .{ .dy = 4, .unit = .pixel }));
    try testing.expectEqual(@as(usize, 1), list.win.top);
}

test "List cell look: the wheel is declined, so an enclosing ScrollViewer scrolls (through the router)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_][]const u8{
        "i00", "i01", "i02", "i03", "i04", "i05", "i06", "i07", "i08", "i09",
        "i10", "i11", "i12", "i13", "i14", "i15", "i16", "i17", "i18", "i19",
    };
    var list = try List.init(a, &items);
    var sv = ScrollViewer.init(testing.allocator, &list.control);
    defer sv.deinit();
    _ = sv.control.measure(.{ .w = 8, .h = 5 }, core.layout.cell);
    sv.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 5 });
    try testing.expect(!list.control.on_wheel.?(&list.control, .{ .dy = 360 })); // no window of its own
    var router = pointer.PointerRouter{};
    const r = router.input(.{ .root = &sv.control }, .{ .wheel = .{ .x = 1, .y = 1, .dy = 360 } });
    try testing.expect(r.consumed);
    try testing.expectEqual(@as(u16, 3), sv.scroll_y);
    try testing.expectEqual(@as(usize, 0), list.win.top);
}

test "List native: a 10000-row list still hit-tests the rows shown past the u16 pixel range" {
    const hit_test = @import("../input/hit_test.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = try a.alloc([]const u8, 10000);
    for (items) |*it| it.* = "row";
    var list = try List.init(a, items);
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx()); // 3 rows visible
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    list.setSelected(9000, false);
    try testing.expectEqual(@as(usize, 8998), list.win.top);
    // Pixel (10, 7) is the frame inset + one pixel: the first shown row.
    try testing.expectEqual(@as(?*Control, list.kids[8998]), hit_test.hitTest(&list.control, 10, 7));
    try testing.expectEqual(@as(?*Control, list.kids[9000]), hit_test.hitTest(&list.control, 10, 6 + 16));
    // A wheel re-windows the arranged rows.
    try testing.expect(list.control.on_wheel.?(&list.control, .{ .dy = -120 }));
    try testing.expectEqual(@as(?*Control, list.kids[8997]), hit_test.hitTest(&list.control, 10, 7));
}

test "List focus cue reads the conjunction: focused in a backgrounded window (host_focused = false) paints and renders as unfocused" {
    // Native look.
    var b1: [4096]u8 = undefined;
    var b2: [4096]u8 = undefined;
    var bg = try focusPaint(&b1, true, false);
    defer bg.deinit(testing.allocator);
    var off = try focusPaint(&b2, false, true);
    defer off.deinit(testing.allocator);
    const d = pxt.bandDiff(&bg, &off, 0, 64);
    try testing.expectEqual(@as(usize, 0), d.inside + d.outside);
    // Cell look.
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "AA", "BB", "CC" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(1, false);
    _ = list.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var s_bg = try Surface.init(testing.allocator, 10, 3);
    defer s_bg.deinit(testing.allocator);
    var s_off = try Surface.init(testing.allocator, 10, 3);
    defer s_off.deinit(testing.allocator);
    s_bg.host_focused = false;
    list.control.focused = true;
    list.control.render(&s_bg);
    list.control.focused = false;
    list.control.render(&s_off);
    for (s_bg.cells, s_off.cells) |x, y| try testing.expect(std.meta.eql(x, y));
}

test "List: takes Keystrokes" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    const list = try List.init(fba.allocator(), &items);
    try testing.expect(list.control.on_keystroke != null);
}

test "List: Ctrl+M is not Enter" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C" };
    var list = try List.init(fba.allocator(), &items);
    var confirmed: usize = 0;
    const onConfirm = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const p: *usize = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    }.f;
    list.on_confirm = onConfirm;
    list.control.ctx = &confirmed;
    list.setSelected(1, false);
    try testing.expect(!list.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expectEqual(@as(usize, 0), confirmed);
}

test "List: letters are text, arrows are chords" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const items = [_][]const u8{ "A", "B", "C", "D", "E" };
    var list = try List.init(fba.allocator(), &items);
    list.setSelected(0, false);
    try testing.expect(list.control.keystroke(Keystroke.char('j')));
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    try testing.expect(list.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    try testing.expect(!list.control.keystroke(Keystroke.with(.j, .{ .ctrl = true })));
    try testing.expect(!list.control.keystroke(Keystroke.char(0xF003)));
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    try testing.expect(list.control.keystroke(Keystroke.with(.arrow_down, .{ .shift = true })));
    try testing.expectEqual(@as(?usize, 3), list.selectedIndex());
}

// ── 01M970B8E: cell window, click selection, selection sync, measured pitch ──────────────────────

test "List cell: shrinking the arranged height empties the rows that no longer fit (no stale rect below the List)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" });
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    try testing.expectEqual(@as(u16, 1), list.kids[9].rect.h);
    list.control.needs_arrange = true;
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 5 });
    for (list.kids[0..5]) |k| try testing.expectEqual(@as(u16, 1), k.rect.h);
    for (list.kids[5..]) |k| try testing.expectEqual(@as(u16, 0), k.rect.h); // used to keep y = 5..9
    try testing.expectEqual(@as(?*Control, null), @import("../input/hit_test.zig").hitTest(&list.control, 1, 7));
}

test "List: a cell-look layout then a native one leaves no cell-unit rect on a row outside the native window" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" });
    _ = list.control.measure(.{ .w = 100, .h = 100 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 100 });
    try testing.expectEqual(@as(u16, 9), list.kids[9].rect.y);
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx()); // 3 rows visible
    list.control.needs_arrange = true;
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    for (list.kids[0..3]) |k| try testing.expectEqual(@as(u16, 8), k.rect.h);
    for (list.kids[3..]) |k| try testing.expectEqual(@as(u16, 0), k.rect.h);
}

var confirmed_row: ?usize = null;
fn recordConfirm(_: *Control, idx: usize, _: ?*anyopaque) void {
    confirmed_row = idx;
}

test "List: a click selects the row under it (cell look), and a second click on the selected row confirms" {
    const hit_test = @import("../input/hit_test.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d" });
    list.on_confirm = recordConfirm;
    confirmed_row = null;
    _ = list.control.measure(.{ .w = 10, .h = 10 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    _ = hit_test.pointerDown(&list.control, 1, 2, .{});
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    try testing.expectEqual(@as(?usize, null), confirmed_row); // the first click only selects
    _ = hit_test.pointerDown(&list.control, 1, 2, .{});
    try testing.expectEqual(@as(?usize, 2), confirmed_row); // a click on the selected row confirms it
    _ = hit_test.pointerDown(&list.control, 1, 1, .{});
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    try testing.expectEqual(@as(?usize, 2), confirmed_row); // moving the selection does not confirm
}

test "List: a click selects the row under it in the pixel look too (frame inset, wheeled window)" {
    const hit_test = @import("../input/hit_test.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "i0", "i1", "i2", "i3", "i4", "i5", "i6", "i7", "i8", "i9" });
    _ = list.control.measure(.{ .w = 200, .h = 40 }, nativeCtx()); // 3 rows visible
    list.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 40 });
    _ = hit_test.pointerDown(&list.control, 10, 6 + 8 + 1, .{}); // pad 6, second row
    try testing.expectEqual(@as(?usize, 1), list.selectedIndex());
    try testing.expect(list.control.on_wheel.?(&list.control, .{ .dy = 360 }));
    _ = hit_test.pointerDown(&list.control, 10, 6 + 1, .{}); // the first shown row is now row 3
    try testing.expectEqual(@as(?usize, 3), list.selectedIndex());
}

test "List: a selection change rewrites the two rows it touches, not every row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e" });
    list.setSelected(0, false);
    list.kids[4].sem_state.selected = true; // a mark no selection change may touch
    list.setSelected(2, false);
    try testing.expect(!list.kids[0].sem_state.selected);
    try testing.expect(list.kids[2].sem_state.selected);
    try testing.expect(list.kids[4].sem_state.selected);
}

test "List native: paint and arrange read the row pitch layout measured, not the painter's font" {
    const ga = @import("../render/glyph_atlas.zig");
    var at = ga.test_atlas;
    at.line_height = 12; // an atlas taller than the painter's 8px font
    var actx = pixel_surface.AtlasContext{ .atlas = &at };
    var lctx = pixel_surface.atlasLayoutContext(&at, &actx);
    lctx.pixel = &native_pm;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "one", "two", "three" });
    list.control.focused = true;
    _ = list.control.measure(.{ .w = 160, .h = 96 }, lctx);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 160, .h = 96 });
    list.setSelected(1, false);
    var ps = try PixelSurface.init(testing.allocator, 160, 96);
    defer ps.deinit(testing.allocator);
    ps.host_focused = true;
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 96 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);
    const band = core.shownRect(list.kids[1]).?; // arranged one 12px pitch down, inside the frame
    try testing.expectEqual(@as(u16, 6 + 12), band.y);
    const accent = pxt.rgbaOf(.yellow, true);
    try testing.expectEqual(accent, ps.get(8, band.y));
    try testing.expect(ps.get(8, band.y - 1) != accent);
}

test "List native: the painted band, the click and the arranged rect of a row agree under a taller layout line height (01M9V1JDS)" {
    const ga = @import("../render/glyph_atlas.zig");
    const hit_test = @import("../input/hit_test.zig");
    var at = ga.test_atlas;
    at.line_height = 12; // an atlas taller than the painter's 8px font
    var actx = pixel_surface.AtlasContext{ .atlas = &at };
    var lctx = pixel_surface.atlasLayoutContext(&at, &actx);
    lctx.pixel = &native_pm;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "one", "two", "three", "four" });
    list.control.focused = true;
    _ = list.control.measure(.{ .w = 160, .h = 96 }, lctx);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 160, .h = 96 });
    list.setSelected(2, false);
    var ps = try PixelSurface.init(testing.allocator, 160, 96);
    defer ps.deinit(testing.allocator);
    ps.host_focused = true;
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 96 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);
    const band = pxt.colorBand(&ps, 150, pxt.rgbaOf(.yellow, true)).?;
    const rect = core.shownRect(list.kids[2]).?;
    try testing.expectEqual(@as(u32, rect.y), band[0]);
    try testing.expectEqual(@as(u32, rect.y) + rect.h, band[1]);
    for ([_]u32{ band[0], band[1] - 1 }) |y| {
        list.setSelected(0, false);
        _ = hit_test.pointerDown(&list.control, 150, @intCast(y), .{});
        try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    }
}

// ── 01M970B8P: one stepRow, one selection source, a context request ────────────────────────────────

var conf_idx: ?usize = null;
fn recConfirm(_: *Control, idx: usize, _: ?*anyopaque) void {
    conf_idx = idx;
}

test "List: a signal-bound selection is the one source (Enter confirms it, Down steps from it)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e" });
    var sig = Signal(usize).init(0);
    try list.bindSelected(&sig);
    list.on_confirm = recConfirm;
    sig.set(2); // the app moves the selection, not the list
    conf_idx = null;
    try testing.expect(list.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(?usize, 2), conf_idx);
    try testing.expect(list.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(?usize, 3), list.selectedIndex());
    try testing.expectEqual(@as(usize, 3), sig.get());
}

test "List: a shrink leaves ONE answer: a bound value past the new end reads as none, and unbinding keeps it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e" });
    var sig = Signal(usize).init(4);
    try list.bindSelected(&sig);
    try list.setItems(&.{ "a", "b", "c" });
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
    conf_idx = null;
    list.on_confirm = recConfirm;
    _ = list.control.keystroke(Keystroke.key(.enter)); // nothing selected: nothing to confirm
    try testing.expectEqual(@as(?usize, null), conf_idx);
    list.unbindSelected();
    try testing.expectEqual(@as(?usize, null), list.selectedIndex());
    try testing.expectEqual(@as(usize, 0), sig.list.n_subs);
}

test "List: Home/End/PgUp/PgDn move the selection (PgUp/PgDn are left to the ScrollViewer in the cell look)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" });
    list.setSelected(5, false);
    try testing.expect(list.control.keystroke(Keystroke.key(.home)));
    try testing.expectEqual(@as(?usize, 0), list.selectedIndex());
    try testing.expect(list.control.keystroke(Keystroke.key(.end)));
    try testing.expectEqual(@as(?usize, 9), list.selectedIndex());
    _ = list.control.measure(.{ .w = 4, .h = 4 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 4 });
    // Cell mode has no window of its own: PgUp/PgDn are the enclosing ScrollViewer's, not End/Home.
    try testing.expect(!list.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectEqual(@as(?usize, 9), list.selectedIndex());
}

test "List: a native window pages by the viewport less a row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" });
    list.geo.pitch = 10;
    list.geo.inset = 2;
    list.control.rect = .{ .x = 0, .y = 0, .w = 50, .h = 44 }; // (44 - 4) / 10 = 4 rows
    list.setSelected(0, false);
    try testing.expect(list.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(@as(?usize, 3), list.selectedIndex());
    try testing.expect(list.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(@as(?usize, 6), list.selectedIndex());
    try testing.expect(list.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectEqual(@as(?usize, 3), list.selectedIndex());
}

var lctx_calls: u32 = 0;
var lctx_row: ?usize = null;
var lctx_x: u16 = 0;
var lctx_y: u16 = 0;
var lctx_source: core.ContextRequest.Source = .pointer;
fn lctxRecord(_: *Control, row: ?usize, x: u16, y: u16, source: core.ContextRequest.Source, _: ?*anyopaque) void {
    lctx_source = source;
    lctx_calls += 1;
    lctx_row = row;
    lctx_x = x;
    lctx_y = y;
}

test "List context request: the Menu key reports the selected row at its shown bottom-left; a click selects the row under it; blank is null; no hook declines" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "a", "b", "c" });
    _ = list.control.measure(.{ .w = 6, .h = 6 }, core.layout.cell);
    list.control.arrange(.{ .x = 1, .y = 1, .w = 6, .h = 6 }); // rows at y 1, 2, 3
    const req = list.control.on_context_request.?;
    try testing.expect(!req(&list.control, .{ .x = 0, .y = 0, .source = .keyboard })); // no hook
    lctx_calls = 0;
    list.on_context = lctxRecord;
    list.setSelected(1, false);
    try testing.expect(req(&list.control, .{ .x = 0, .y = 0, .source = .keyboard }));
    try testing.expectEqual(@as(u32, 1), lctx_calls);
    try testing.expectEqual(@as(?usize, 1), lctx_row);
    try testing.expectEqual(@as(u16, 1), lctx_x);
    try testing.expectEqual(@as(u16, 3), lctx_y); // row 1 shows at y 2, its bottom edge is 3
    try testing.expectEqual(core.ContextRequest.Source.keyboard, lctx_source);
    try testing.expect(req(&list.control, .{ .x = 2, .y = 3, .source = .pointer }));
    try testing.expectEqual(@as(?usize, 2), lctx_row);
    try testing.expectEqual(core.ContextRequest.Source.pointer, lctx_source);
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex()); // the right-clicked row is selected
    try testing.expectEqual(@as(u16, 3), lctx_y);
    try testing.expect(req(&list.control, .{ .x = 2, .y = 6, .source = .pointer })); // below the rows
    try testing.expectEqual(@as(?usize, null), lctx_row);
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
}

/// The y span (min, max inclusive) of pixels equal to `c`, or null when none.
fn pxSpan(ps: *const PixelSurface, c: Rgba) ?[2]u32 {
    var lo: ?u32 = null;
    var hi: u32 = 0;
    var y: u32 = 0;
    while (y < ps.height) : (y += 1) {
        var x: u32 = 0;
        while (x < ps.width) : (x += 1) {
            if (ps.get(x, y) == c) {
                if (lo == null) lo = y;
                hi = y;
            }
        }
    }
    return if (lo) |l| .{ l, hi } else null;
}

fn overdueSecond(_: *const List, index: usize, _: ?*anyopaque) core.Style {
    return if (index == 1) .{ .fg = .red } else .{};
}

fn cellRowFg(s: *const Surface, y: u16) Color {
    return s.at(0, y).fg;
}

test "List style: control style.fg shows on every row, in cells and pixels" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var list = try List.init(fba.allocator(), &.{ "one", "two", "six" });
    list.control.style = .{ .fg = .red };
    _ = list.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    for (0..3) |y| try testing.expectEqual(Color.red, cellRowFg(&s, @intCast(y)));

    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);
    const span = pxSpan(&ps, pxt.rgbaOf(.red, false)).?;
    const lh: u32 = ps.metrics.line_height;
    try testing.expect(span[1] - span[0] >= 2 * lh); // ink spans all three rows
}

test "List style: row_style colours only its rows, in cells and pixels" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var list = try List.init(fba.allocator(), &.{ "one", "two", "six" });
    list.row_style = overdueSecond;
    _ = list.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expectEqual(Color.red, cellRowFg(&s, 1));
    try testing.expect(cellRowFg(&s, 0) != Color.red);
    try testing.expect(cellRowFg(&s, 2) != Color.red);

    list.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 64 };
    var ps = try PixelSurface.init(testing.allocator, 120, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 64 });
    list.control.paint(&painter, list.control.rect, &pxt.native_theme);
    const span = pxSpan(&ps, pxt.rgbaOf(.red, false)).?;
    const lh: u32 = ps.metrics.line_height;
    const top: u32 = 2 + 4; // bevel_width + control_pad (the native test theme)
    try testing.expect(span[0] >= top + lh and span[1] < top + 2 * lh); // exactly row 1's band
}

test "List style: a selected row keeps the selection rule over its row_style" {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var list = try List.init(fba.allocator(), &.{ "one", "two", "six" });
    list.row_style = overdueSecond;
    list.setSelected(1, false);
    _ = list.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    list.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 });
    var s = try Surface.init(testing.allocator, 10, 3);
    defer s.deinit(testing.allocator);
    list.control.render(&s);
    try testing.expectEqual(s.theme.color(.accent), cellRowFg(&s, 1)); // unfocused selection: accent ink, not red
}
