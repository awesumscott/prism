//! `TableView` — a columned data grid: a header row of column titles (inked in the theme accent) over
//! data rows, each cell aligned to its column's start (WPF DataGrid / SysListView32 report mode /
//! GtkTreeView columns / NSTableView). Arrow Up/Down move the selected row; Left/Right move the selected
//! cell within the row. The selected row inks the accent; cells are clipped to their column width.
//!
//! CONTROL COLUMNS — a `Column` may set `buttons` (one `CellButton` per data row) to make its cells an
//! embedded interactive `Button` (a `DataGridViewButtonColumn` equivalent) instead of text. Such cells
//! participate in hit-testing/`pointerDown` (the button's cap-checked `.invoke`), the cell cursor (Enter on
//! the focused cell fires its action), `native_paint` (the embedded `Button`'s own beveled paint, reused —
//! no new mechanism), and the semantic projection (an actionable `.button` child, not a `.field`). The
//! per-row action handler rides `Control.ctx` (views.md), so it reaches the owning View/app knowing the row.
//!
//! COLUMN SORT — `clickHeader(col_index)` toggles ascending/descending sort on that column (or switches
//! to a new column). Pressing 's' applies the same sort-toggle on `col_cursor`. The active header renders
//! a sort indicator glyph trailing the title (▲/▼ on unicode/cp437, `^`/`v` on ascii7). The sort is
//! implemented as a row-index PERMUTATION (`perm`) stored alongside the data — the caller's `rows` slice
//! is NEVER mutated. `sortedRow(i)` maps display index i to the caller's data row. `perm = null` means
//! identity order (no active sort). The sort is stable (std.sort.stable). On OOM the sort is skipped
//! (display falls back to unsorted order, no crash).
//!
//! SEMANTIC FACE — role `.list`, with one `.listitem` child per DATA row (the header is chrome, not a
//! semantic item — it labels the columns, it isn't a selectable record). Each listitem's `name` is its
//! row's first cell (the record's primary text); its `selected` state tracks the row cursor. So an agent
//! reads the rows as a list + knows which is current; column structure is presentation. (A richer face —
//! per-cell `field` children, column headers as labels — is a documented follow-on; this v1 keeps the
//! list shape that the projection + a native LISTVIEW both already understand.)
//!
//! DATA OWNERSHIP — `columns`, `rows`, and every cell string are CALLER-SUPPLIED + caller-owned and must
//! outlive the control (slice- or arena-backed, like `List`). The control allocates the per-row `.listitem`
//! child controls + the sort permutation from a caller-supplied allocator; it does NOT free (its lifetime
//! is the allocator's). `init` is fallible.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Button = @import("button.zig").Button;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const Action = core.Action;
const glyphs = core.glyphs;

/// A control/button column's per-row cell — prism's `DataGridViewButtonColumn` analogue. One `CellButton`
/// per data row, supplied parallel to `rows` on `Column.buttons`; caller-owned + arena-backed, must outlive
/// the control (like `rows`). The TableView builds an embedded interactive `Button` per cell carrying a
/// per-row `.invoke` action: `handler` (cap-gated by `cap`) runs with the cell button's `control` + this
/// `ctx` (the opaque owner pointer — the views.md command path, no `@fieldParentPtr`), so a click/Enter
/// reaches the owning View/app knowing WHICH row fired.
pub const CellButton = struct {
    label: []const u8,
    handler: ?*const fn (*Control, ?*anyopaque) void = null,
    cap: core.Cap = core.PUBLIC,
    ctx: ?*anyopaque = null,
    /// Caps PRESENTED on keyboard (Enter) activation of the focused cell (mirrors `Button.invoke_caps`).
    /// A pointer click presents the viewer's caps via `pointerDown` instead. Default PUBLIC-only.
    invoke_caps: core.CapSet = .{},
};

/// A column: a header `title` and a fixed `width` (in the layout unit — cells). A TEXT column (`buttons ==
/// null`, the default) clips cell text to `width` (less a one-column gutter) so columns never bleed. A
/// CONTROL column (`buttons` non-null, one entry per data row, parallel to `rows`) hosts an interactive
/// `Button` per row instead of text — participating in hit-testing, the cell cursor (Enter activates),
/// native paint, and the semantic projection (the cell is an actionable `.button` child, not chrome).
pub const Column = struct { title: []const u8, width: u16, buttons: ?[]const CellButton = null };

pub const TableView = struct {
    control: Control,
    columns: []const Column,
    rows: []const []const []const u8, // row × cell text (caller-owned)
    alloc: std.mem.Allocator,
    items: []RowItem, // one `.listitem` child per data row
    kids: []*Control, // pointers into `items`
    col_descs: []core.ColumnDesc, // the native `.table` descriptor's column schema (parallel to `columns`)
    /// Selected row (an index into `rows`) and column (into `columns`). Clamped to their lengths.
    row_cursor: usize = 0,
    col_cursor: usize = 0,
    /// First visible data row (scroll offset, in display rows). The header row is always rendered
    /// above the viewport. Kept in sync with `row_cursor` so the cursor stays visible.
    scroll_top: usize = 0,
    /// Inter-column gutter (blank columns between a column's text and the next column's start).
    gutter: u16 = 1,
    /// Sort state: which column is active (null = no sort), and direction.
    sort_col: ?usize = null,
    sort_asc: bool = true,
    /// Row-index permutation for the active sort. perm[display_i] = data_row_i. null = identity order.
    /// Allocated from `alloc`; leaks into the arena like the other allocations (by design).
    perm: ?[]usize = null,
    /// Optional prism `Theme` override for the native owner-draw path (mirrors `Button.theme`). When
    /// non-null, the win32 backend themes the SysListView32 rows via NM_CUSTOMDRAW (item text/bg colors
    /// from this theme's tokens) instead of the OS system colors. `null` ⇒ OS visual style (the default).
    /// Pointer must outlive the realize pass; typically `&theme.default`, `&theme.classic`, etc.
    theme: ?*const core.Theme = null,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .widget = widgetFn, .paint = paintFn };

    /// The native `.table` descriptor: the column schema (titles + widths) + the data rows, for a
    /// SysListView32 report-mode realization (header columns + report rows). The selected row rides
    /// `selected` (the row cursor). Slices are caller/arena-backed and outlive the realize pass. The control
    /// still renders its OWN cells when no native backend is present.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TableView = @fieldParentPtr("control", c);
        return .{ .kind = .table, .columns = self.col_descs, .table_rows = self.rows, .selected = self.row_cursor, .theme = self.theme };
    }

    /// Build a TableView. Allocates one `.listitem` control per data row (with one `.field` child per
    /// column cell for the semantic face) from `alloc` (caller-owned arena).
    /// `columns`/`rows`/cells must outlive the control. Fallible (it allocates), like `List.init`.
    pub fn init(alloc: std.mem.Allocator, columns: []const Column, rows: []const []const []const u8) !TableView {
        const ncols = columns.len;
        const items = try alloc.alloc(RowItem, rows.len);
        const kids = try alloc.alloc(*Control, rows.len);
        for (rows, 0..) |row, i| {
            const name: []const u8 = if (row.len != 0) row[0] else "";
            // Allocate `ncols` CellField controls for the per-cell .field semantic face (text columns).
            const cell_fields = try alloc.alloc(CellField, ncols);
            const field_kids = try alloc.alloc(*Control, ncols);
            for (columns, 0..) |col, ci| {
                // A CONTROL column with a cell for this row → an embedded interactive `Button` instead of
                // a text `.field`. The per-row action rides `Control.ctx` (the views.md opaque-context path).
                if (col.buttons) |btns| {
                    if (i < btns.len) {
                        const cb = btns[i];
                        const acts = try alloc.alloc(Action, 1); // stable per-cell .invoke action slice
                        acts[0] = .{ .verb = .invoke, .cap = cb.cap, .handler = cb.handler };
                        const btn = try alloc.create(Button);
                        btn.* = Button.init(cb.label, acts);
                        btn.control.ctx = cb.ctx; // handler reaches its target without @fieldParentPtr
                        btn.invoke_caps = cb.invoke_caps;
                        btn.control.native_paint = true; // engaged when TableView.paintFn drives btn.paint (native)
                        field_kids[ci] = &btn.control;
                        continue;
                    }
                }
                const cell_text: []const u8 = if (ci < row.len) row[ci] else "";
                cell_fields[ci] = CellField.init(col.title, cell_text);
                field_kids[ci] = &cell_fields[ci].control;
            }
            items[i] = RowItem.init(name, field_kids);
            kids[i] = &items[i].control;
        }
        // Mirror the column schema into the neutral descriptor type once (Column ≡ ColumnDesc in shape).
        const col_descs = try alloc.alloc(core.ColumnDesc, columns.len);
        for (columns, 0..) |col, i| col_descs[i] = .{ .title = col.title, .width = col.width };
        var self = TableView{
            .control = .{ .vtable = &vtable, .role = .list, .on_key = onKey },
            .columns = columns,
            .rows = rows,
            .alloc = alloc,
            .items = items,
            .kids = kids,
            .col_descs = col_descs,
        };
        self.refreshItemState();
        return self;
    }

    /// Map a display row index to the underlying data row index (accounts for an active sort permutation).
    pub fn sortedRow(self: *const TableView, display_i: usize) usize {
        if (self.perm) |p| {
            if (display_i < p.len) return p[display_i];
        }
        return display_i;
    }

    /// vtable-guarded cast from `*Control` — returns null if `c` is not a TableView. Used by the win32
    /// backend to route LVN_ITEMCHANGED back to the prism row cursor without unsafe pointer arithmetic.
    pub fn fromControl(c: *Control) ?*TableView {
        if (c.vtable != &vtable) return null;
        return @fieldParentPtr("control", c);
    }

    /// Set the row cursor to `row_index` (a data-row index, 0-based). No-ops if out of range.
    /// Fires `.visual` invalidation only. The native ListView is the interaction authority; this keeps
    /// the prism cursor in sync with what the user selected in the native widget.
    pub fn setRowCursor(self: *TableView, row_index: usize) void {
        if (row_index >= self.rows.len) return;
        self.moveRow(row_index);
    }

    /// Toggle sort on `col_index`: if already sorting on that column, flip asc/desc; otherwise activate
    /// it ascending. Builds/rebuilds the permutation. On OOM falls back to no-sort silently.
    pub fn clickHeader(self: *TableView, col_index: usize) void {
        if (col_index >= self.columns.len) return;
        if (self.sort_col == col_index) {
            self.sort_asc = !self.sort_asc;
        } else {
            self.sort_col = col_index;
            self.sort_asc = true;
        }
        self.rebuildPerm();
        self.control.invalidate(.visual);
    }

    /// Rebuild the sort permutation for the current sort_col / sort_asc. Identity if sort_col is null.
    fn rebuildPerm(self: *TableView) void {
        const n = self.rows.len;
        if (n == 0) { self.perm = null; return; }
        const sc = self.sort_col orelse { self.perm = null; return; };
        // Allocate (arena-backed; leaks intentionally, like items/kids).
        const p = self.alloc.alloc(usize, n) catch { self.perm = null; return; };
        for (p, 0..) |*v, i| v.* = i;
        const SortCtx = struct {
            asc: bool,
            col: usize,
            rows: []const []const []const u8,
            fn lt(ctx: @This(), a: usize, b: usize) bool {
                const ra = ctx.rows[a];
                const rb = ctx.rows[b];
                const ca: []const u8 = if (ctx.col < ra.len) ra[ctx.col] else "";
                const cb: []const u8 = if (ctx.col < rb.len) rb[ctx.col] else "";
                const ord = std.mem.order(u8, ca, cb);
                return if (ctx.asc) ord == .lt else ord == .gt;
            }
        };
        const ctx = SortCtx{ .asc = self.sort_asc, .col = sc, .rows = self.rows };
        std.sort.block(usize, p, ctx, SortCtx.lt);
        self.perm = p;
    }

    /// Sort-indicator glyph for a column header. Empty string if not the active sort column.
    fn sortIndicator(self: *const TableView, col_index: usize) []const u8 {
        if (self.sort_col != col_index) return "";
        return switch (glyphs.current()) {
            .ascii7 => if (self.sort_asc) "^" else "v",
            .cp437, .unicode => if (self.sort_asc) "\u{25b2}" else "\u{25bc}", // ▲ / ▼
        };
    }

    /// Total width across all columns (each column = its `width` + the gutter).
    fn totalWidth(self: *const TableView) u16 {
        var w: u16 = 0;
        for (self.columns) |c| w +|= c.width +| self.gutter;
        return w;
    }

    /// The starting column (x offset) of column `idx` within the table's rect.
    fn colStart(self: *const TableView, idx: usize) u16 {
        var x: u16 = 0;
        for (self.columns[0..@min(idx, self.columns.len)]) |c| x +|= c.width +| self.gutter;
        return x;
    }

    /// The embedded cell `Button` control at (data row `ri`, column `ci`), or null if that cell is a plain
    /// text cell (the column is text-mode, or this row has no `CellButton`). Used by arrange/render/paint/
    /// the Enter handler to route the control-column cells through the embedded `Button`.
    fn cellButton(self: *const TableView, ri: usize, ci: usize) ?*Control {
        if (ci >= self.columns.len or ri >= self.items.len) return null;
        const btns = self.columns[ci].buttons orelse return null;
        if (ri >= btns.len) return null;
        return self.items[ri].fields[ci];
    }

    fn refreshItemState(self: *TableView) void {
        for (self.items, 0..) |*it, i| it.control.sem_state = .{ .selected = (i == self.row_cursor) };
    }

    fn clampCursors(self: *TableView) void {
        self.row_cursor = if (self.rows.len == 0) 0 else @min(self.row_cursor, self.rows.len - 1);
        self.col_cursor = if (self.columns.len == 0) 0 else @min(self.col_cursor, self.columns.len - 1);
        if (self.rows.len == 0) self.scroll_top = 0 else self.scroll_top = @min(self.scroll_top, self.rows.len - 1);
    }

    /// Adjust `scroll_top` so that `row_cursor` is within the data-row viewport. The viewport
    /// height (in data rows) = rect.h - 1 (subtracting the header row). If the control has not
    /// been arranged yet (rect.h = 0), defer to the next arrange pass to avoid premature
    /// scroll_top updates from key events fired before the first layout.
    fn scrollToCursor(self: *TableView) void {
        if (self.control.rect.h == 0) return; // not yet laid out — defer to arrangeFn
        const data_vh = if (self.control.rect.h > 1) @as(usize, self.control.rect.h - 1) else 1;
        // Scroll down: cursor is below the bottom of the viewport
        if (self.row_cursor >= self.scroll_top + data_vh) {
            self.scroll_top = self.row_cursor - data_vh + 1;
        }
        // Scroll up: cursor is above the top of the viewport
        if (self.row_cursor < self.scroll_top) {
            self.scroll_top = self.row_cursor;
        }
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *TableView = @fieldParentPtr("control", c);
        if (self.rows.len == 0) return false;
        switch (key) {
            0x26, 'k' => { // Up — previous row
                if (self.row_cursor > 0) self.moveRow(self.row_cursor - 1);
                return true;
            },
            0x28, 'j' => { // Down — next row
                if (self.row_cursor + 1 < self.rows.len) self.moveRow(self.row_cursor + 1);
                return true;
            },
            0x25, 'h' => { // Left — previous column
                if (self.col_cursor > 0) {
                    self.col_cursor -= 1;
                    self.control.invalidate(.visual);
                }
                return true;
            },
            0x27, 'l' => { // Right — next column
                if (self.col_cursor + 1 < self.columns.len) {
                    self.col_cursor += 1;
                    self.control.invalidate(.visual);
                }
                return true;
            },
            's' => { // Sort — toggle sort on the active column cursor
                self.clickHeader(self.col_cursor);
                return true;
            },
            '\r', '\n' => { // Enter — activate the focused cell's action (only a CONTROL/button cell has one)
                if (self.cellButton(self.row_cursor, self.col_cursor)) |cell| {
                    if (cell.on_key) |k| return k(cell, key); // → Button.onKey → cap-checked .invoke
                }
                return false;
            },
            else => return false,
        }
    }

    fn moveRow(self: *TableView, to: usize) void {
        self.row_cursor = to;
        self.scrollToCursor();
        self.refreshItemState();
        self.control.invalidate(.visual); // row-selection move is paint-only
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TableView = @fieldParentPtr("control", c);
        const w = self.totalWidth();
        // header row + one row per data row, each line_height tall
        const lines = 1 + self.rows.len;
        const h = ctx.line_height *| @as(u16, @intCast(@min(lines, std.math.maxInt(u16))));
        return .{ .w = @min(w, avail.w), .h = @min(h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *TableView = @fieldParentPtr("control", c);
        // Data rows start one line below the header. Each listitem spans the table width on its row.
        // Virtualization: start from scroll_top (skip rows above the viewport).
        self.scrollToCursor(); // re-sync scroll offset to the latest rect height
        var y = final.y +| 1; // header occupies final.y
        const bottom = final.y +| final.h;
        var di = self.scroll_top; // data-row index of `it`
        for (self.items[self.scroll_top..]) |*it| {
            if (y >= bottom) break;
            it.control.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = 1 });
            // Arrange any CONTROL-column cell buttons to their column sub-rect so hit-testing reaches them
            // (text cells keep a zero rect — a click on them lands on the row, the prior behavior).
            for (self.columns, 0..) |col, ci| {
                if (self.cellButton(di, ci)) |cell| {
                    const cx = final.x +| self.colStart(ci);
                    cell.arrange(.{ .x = cx, .y = y, .w = col.width, .h = 1 });
                }
            }
            di += 1;
            y +|= 1;
        }
    }

    /// Extra display rows attempted beyond the strict viewport top/bottom for render continuity.
    const OVERSCAN: usize = 2;

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TableView = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const accent = s.theme.color(.accent);
        const fg = s.theme.color(.fg);
        const end = r.x +| r.w;
        const bottom = r.y +| r.h;
        // header row (accent) — always rendered regardless of scroll position.
        for (self.columns, 0..) |col, ci| {
            const cx = r.x +| self.colStart(ci);
            if (cx >= end) break;
            const cend = @min(end, cx +| col.width);
            const after_title = render.drawText(s, cx, r.y, cend, col.title, accent);
            const ind = self.sortIndicator(ci);
            if (ind.len > 0) _ = render.drawText(s, after_title, r.y, cend, ind, accent);
        }
        // data rows — virtualization: start from scroll_top (minus overscan), stop after viewport.
        // Row di maps to screen y = r.y + 1 + (di - scroll_top); the header occupies r.y.
        if (r.h < 2) return; // no room for data rows (only the header fits or less)
        const data_vh = @as(usize, r.h - 1); // visible data rows
        const start = if (self.scroll_top > OVERSCAN) self.scroll_top - OVERSCAN else 0;
        const stop = @min(self.scroll_top +| data_vh +| OVERSCAN, self.rows.len);
        for (start..stop) |di| {
            if (di < self.scroll_top) continue; // overscan rows above the viewport: skip
            const rel = di - self.scroll_top; // 0-based row within the data viewport
            if (rel >= data_vh) break; // past the bottom
            const y = r.y +| 1 +| @as(u16, @intCast(@min(rel, std.math.maxInt(u16))));
            if (y >= bottom) break;
            const ri = self.sortedRow(di);
            const row = self.rows[ri];
            const sel = (di == self.row_cursor);
            const row_col: Color = if (sel) accent else fg;
            for (self.columns, 0..) |col, ci| {
                const cx = r.x +| self.colStart(ci);
                if (cx >= end) break;
                // A CONTROL-column cell renders the embedded Button's own cell chrome ("[ label ]",
                // clipped to its arranged column rect), not text. A control cell carries no row-text to
                // ink with `row_col`, so the row/cell cursor would be INVISIBLE (the metal bug: a
                // TableView whose every column is a button gave no selection feedback). Drive the grid
                // cursor through the Button's own focus cue: the focused cell (cursor row + cursor column)
                // inks its label in `accent` via `sem_state.focused` (button.zig). Set on every control
                // cell each render so there's never a stale-focused cell.
                if (self.cellButton(ri, ci)) |cell| {
                    cell.sem_state.focused = sel and (ci == self.col_cursor);
                    cell.render(s);
                    continue;
                }
                const cend = @min(end, cx +| col.width);
                const text: []const u8 = if (ci < row.len) row[ci] else "";
                _ = render.drawText(s, cx, y, cend, text, row_col);
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        const self: *const TableView = @fieldParentPtr("control", c);
        return self.kids; // one listitem per data row (the header is chrome, not a semantic item)
    }

    /// Backend-select decision (mirrors `Button.paintEngages`). Engages only on opt-in + a pixel-capable
    /// theme; a cell-only theme never engages (closes the no-crash red-team case).
    pub fn paintEngages(self: *const TableView, theme: *const Theme) bool {
        return self.control.paintEngages(theme);
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native SysListView32 report-mode grid).
    /// DEFINING feature: a SUNKEN grid frame around a RAISED header row of column titles, then data rows
    /// below — the selected (cursor) row inked as an accent highlight. Optional 1px column dividers in the
    /// border token. Each row's text is drawn here (the pixel backend's `paintControl` is flat — it does
    /// not recurse into the row children). Falls back (no-op) when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TableView = @fieldParentPtr("control", c);
        const painter = PixelPainter.from(painter_opaque);
        const m = if (self.paintEngages(theme)) theme.pixel.? else return;

        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        if (r.w == 0 or r.h == 0) return;

        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        const lit_c = painter.resolveColor(theme.color(.bevel_light), false);
        const dark_c = painter.resolveColor(theme.color(.bevel_dark), false);
        const fg_rgba = painter.resolveColor(theme.color(.fg), false);
        const accent_bg = painter.resolveColor(theme.color(.accent), true);
        const accent_fg = painter.resolveColor(theme.color(.accent), false);
        const sel_text = painter.resolveColor(theme.color(.bg), false);
        const divider = painter.resolveColor(theme.color(.border), false);

        const lh = @as(u32, painter.ps.metrics.line_height);
        const cw = @as(u32, painter.ps.metrics.font.cell_w);
        const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);

        // 1) The recessed grid field fill + the SUNKEN frame (the LISTVIEW border).
        painter.fillRect(r, bg_rgba);
        painter.sunkenFrame(r, lit_c, dark_c, m.bevel_width);

        const x0 = r.x +| pad;
        const inner_right = r.x +| r.w -| pad;
        const inner_bottom = r.y +| r.h -| pad;

        // 2) The RAISED header row across the top: a button-faced strip carrying the column titles.
        const hdr_y = r.y +| pad;
        if (hdr_y +| lh <= inner_bottom) {
            const hdr = PixelRect{ .x = x0, .y = hdr_y, .w = inner_right -| x0, .h = lh };
            const hdr_face = painter.resolveColor(theme.color(.border), true);
            painter.fillRect(hdr, hdr_face);
            painter.bevelFrame(hdr, lit_c, dark_c, m.bevel_width);
            for (self.columns, 0..) |col, ci| {
                const cx = x0 +| @as(u32, self.colStart(ci)) *| cw;
                if (cx >= inner_right) break;
                painter.drawText(cx, hdr_y, col.title, accent_fg, hdr_face);
            }
        }

        // 3) Data rows below the header, one pixel-line-height apart. The selected (cursor) row gets an
        //    accent-filled highlight; others ink fg over bg. Optional 1px column dividers in the border token.
        var di: usize = 0;
        while (di < self.rows.len) : (di += 1) {
            const ty = hdr_y +| lh +| @as(u32, @intCast(di)) *| lh;
            if (ty +| lh > inner_bottom) break;
            const ri = self.sortedRow(di);
            const row = self.rows[ri];
            const is_sel = (di == self.row_cursor);
            if (is_sel) {
                const hl = PixelRect{ .x = x0, .y = ty, .w = inner_right -| x0, .h = lh };
                painter.fillRect(hl, accent_bg);
            }
            for (self.columns, 0..) |col, ci| {
                const cx = x0 +| @as(u32, self.colStart(ci)) *| cw;
                if (cx >= inner_right) break;
                // A CONTROL-column cell reuses the embedded Button's OWN native paint (NO new paint
                // mechanism): compute the cell's PIXEL rect in the grid and dispatch Button.paint into it.
                if (self.cellButton(ri, ci)) |cell| {
                    const bw = @min(@as(u32, col.width) *| cw, inner_right -| cx);
                    const cell_rect = Rect{
                        .x = @intCast(@min(cx, std.math.maxInt(u16))),
                        .y = @intCast(@min(ty, std.math.maxInt(u16))),
                        .w = @intCast(@min(bw, std.math.maxInt(u16))),
                        .h = @intCast(@min(lh, std.math.maxInt(u16))),
                    };
                    cell.paint(painter_opaque, cell_rect, theme);
                    continue;
                }
                // 1px divider just before this column (skip the first).
                if (ci > 0) painter.fillRect(.{ .x = cx -| 1, .y = ty, .w = 1, .h = lh }, divider);
                const text: []const u8 = if (ci < row.len) row[ci] else "";
                const ink = if (is_sel) sel_text else fg_rgba;
                const bg = if (is_sel) accent_bg else bg_rgba;
                painter.drawText(cx, ty, text, ink, bg);
            }
        }
    }
};

/// A state-only `.listitem` peer Control for one data row — it carries the row's name + selected state
/// for the semantic projection; the TableView paints the row, so this control renders nothing.
///
/// SEMANTIC FACE (`.field` projection): exposes one `.field` child per column via `fields` — a slice of
/// `*Control` pointing into arena-allocated `CellField` items built in `TableView.init`. Each `CellField`
/// carries `role = .field, name = column.title` and `widget().text = cell_text`, so an a11y/agent consumer
/// reading the semantic tree sees per-cell labelled fields, not just a named row blob.
pub const RowItem = struct {
    control: Control,
    /// Per-cell `.field` children (arena-allocated, parallel to `TableView.columns`). Set by `TableView.init`.
    fields: []*Control,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    fn init(name: []const u8, field_kids: []*Control) RowItem {
        return .{
            .control = .{ .vtable = &vtable, .role = .listitem, .name = name },
            .fields = field_kids,
        };
    }
    fn measureFn(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{ .w = 0, .h = 1 };
    }
    fn arrangeFn(_: *Control, _: Rect) void {}
    fn renderFn(_: *const Control, _: *Surface) void {}
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const RowItem = @fieldParentPtr("control", c);
        return self.fields;
    }
};

/// An arena-allocated `.field` Control for one table cell in the semantic face.
/// `name = column.title` (the field label); `widget().text = cell_text` (the field value).
/// Paints nothing; measure returns zero; no children. Allocated by `TableView.init`.
pub const CellField = struct {
    control: Control,
    text: []const u8,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
    };

    fn init(col_title: []const u8, cell_text: []const u8) CellField {
        return .{
            .control = .{ .vtable = &vtable, .role = .field, .name = col_title },
            .text = cell_text,
        };
    }
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const CellField = @fieldParentPtr("control", c);
        return .{ .kind = .edit, .text = self.text };
    }
    fn measureFn(_: *Control, _: Size, _: core.LayoutContext) Size { return .{}; }
    fn arrangeFn(_: *Control, _: Rect) void {}
    fn renderFn(_: *const Control, _: *Surface) void {}
    fn childrenFn(_: *const Control) []const *Control { return &.{}; }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

const sample_cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };

fn layoutAndRender(tbl: *TableView, alloc: std.mem.Allocator, w: u16, h: u16) !Surface {
    _ = tbl.control.measure(.{ .w = w, .h = h }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    var s = try Surface.init(alloc, w, h);
    tbl.control.render(&s);
    return s;
}

test "TableView: renders a header row + aligned data columns" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{
        &.{ "a.txt", "12" },
        &.{ "b.zig", "340" },
    };
    var tbl = try TableView.init(a, &sample_cols, &rows);
    var s = try layoutAndRender(&tbl, testing.allocator, 20, 6);
    defer s.deinit(testing.allocator);
    // header at y=0: "Name" at col 0, "Size" at the second column's start (width 6 + gutter 1 = 7)
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "N")); // "Name"
    try testing.expect(std.mem.eql(u8, s.at(7, 0).glyph(), "S")); // "Size" aligned at col 7
    // row 0 at y=1: "a.txt" at col 0, "12" at col 7
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "a"));
    try testing.expect(std.mem.eql(u8, s.at(7, 1).glyph(), "1"));
    // row 1 at y=2
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "b"));
    try testing.expect(std.mem.eql(u8, s.at(7, 2).glyph(), "3"));
}

test "TableView: the header inks the theme accent; data rows ink fg" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{&.{ "x", "y" }};
    var tbl = try TableView.init(a, &sample_cols, &rows);
    var s = try layoutAndRender(&tbl, testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // header "Name" → accent
    // row 0 is the selected row by default ⇒ it also inks accent; verify with a second, unselected row below
}

test "TableView: cell text is clipped to its column width (no bleed into the next column)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // a narrow first column (width 3) with an over-long cell — only 3 chars may land before col 2 (start 4)
    const cols = [_]Column{ .{ .title = "C1", .width = 3 }, .{ .title = "C2", .width = 4 } };
    const rows = [_][]const []const u8{&.{ "ABCDEFG", "ok" }};
    var tbl = try TableView.init(a, &cols, &rows);
    var s = try layoutAndRender(&tbl, testing.allocator, 20, 4);
    defer s.deinit(testing.allocator);
    // col 2 starts at width(3)+gutter(1) = 4; the long cell is clipped at col 3, so col 3 is blank…
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "A"));
    try testing.expect(std.mem.eql(u8, s.at(2, 1).glyph(), "C"));
    try testing.expect(std.mem.eql(u8, s.at(3, 1).glyph(), " ")); // clipped: "D" did not bleed in
    // …and the second column's cell "ok" lands at its start (col 4), un-corrupted
    try testing.expect(std.mem.eql(u8, s.at(4, 1).glyph(), "o"));
}

test "TableView: arrow Up/Down move the row selection; the selected row inks the accent" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{"one"}, &.{"two"}, &.{"three"} };
    const cols = [_]Column{.{ .title = "T", .width = 8 }};
    var tbl = try TableView.init(a, &cols, &rows);
    try testing.expectEqual(@as(usize, 0), tbl.row_cursor);
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row 1
    try testing.expectEqual(@as(usize, 1), tbl.row_cursor);
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row 2
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down at last: clamped
    try testing.expectEqual(@as(usize, 2), tbl.row_cursor);
    _ = tbl.control.on_key.?(&tbl.control, 0x26); // Up → row 1
    try testing.expectEqual(@as(usize, 1), tbl.row_cursor);
    var s = try layoutAndRender(&tbl, testing.allocator, 12, 6);
    defer s.deinit(testing.allocator);
    // row 1 ("two") is selected → accent at y=2 (header y=0, row0 y=1, row1 y=2); row 0 inks fg
    try testing.expectEqual(core.Color.yellow, s.at(0, 2).fg); // selected "two"
    try testing.expectEqual(core.Color.green, s.at(0, 1).fg); // unselected "one"
}

test "TableView: Left/Right move the cell-column cursor (clamped)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{&.{ "x", "y", "z" }};
    const cols = [_]Column{ .{ .title = "A", .width = 2 }, .{ .title = "B", .width = 2 }, .{ .title = "C", .width = 2 } };
    var tbl = try TableView.init(a, &cols, &rows);
    try testing.expectEqual(@as(usize, 0), tbl.col_cursor);
    _ = tbl.control.on_key.?(&tbl.control, 0x25); // Left at col 0: clamped
    try testing.expectEqual(@as(usize, 0), tbl.col_cursor);
    _ = tbl.control.on_key.?(&tbl.control, 0x27); // Right → 1
    _ = tbl.control.on_key.?(&tbl.control, 0x27); // Right → 2
    _ = tbl.control.on_key.?(&tbl.control, 0x27); // Right at last: clamped
    try testing.expectEqual(@as(usize, 2), tbl.col_cursor);
    _ = tbl.control.on_key.?(&tbl.control, 0x25); // Left → 1
    try testing.expectEqual(@as(usize, 1), tbl.col_cursor);
}

test "TableView: one `.listitem` per DATA row (header is not an item); selected row carries state" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{ "alpha", "1" }, &.{ "beta", "2" } };
    var tbl = try TableView.init(a, &sample_cols, &rows);
    const kids = tbl.control.vtable.children(&tbl.control);
    try testing.expectEqual(@as(usize, 2), kids.len); // two data rows, NOT 3 (the header is not an item)
    try testing.expectEqual(core.Role.listitem, kids[0].role);
    try testing.expectEqualStrings("alpha", kids[0].name); // name = the row's first cell
    try testing.expectEqualStrings("beta", kids[1].name);
    try testing.expect(kids[0].sem_state.selected); // row 0 selected by default
    try testing.expect(!kids[1].sem_state.selected);
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row 1
    try testing.expect(!kids[0].sem_state.selected);
    try testing.expect(kids[1].sem_state.selected);
}

test "TableView: an empty row set is a header-only, child-free control" {
    // zero data rows ⇒ no row allocations, but the column schema descriptor is still allocated (header).
    var fba_buf: [256]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
    var tbl = try TableView.init(fba.allocator(), &sample_cols, &.{});
    const d = tbl.control.measure(.{ .w = 30, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h); // just the header line
    try testing.expectEqual(@as(usize, 0), tbl.control.vtable.children(&tbl.control).len);
    try testing.expect(!tbl.control.on_key.?(&tbl.control, 0x28)); // no rows ⇒ a key is not consumed
}

test "TableView: maps to WidgetKind.table with a column schema + data rows descriptor" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{ "a.txt", "12" }, &.{ "b.zig", "340" } };
    var tbl = try TableView.init(a, &sample_cols, &rows);
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row 1 selected
    const wgt = tbl.control.vtable.widget.?(&tbl.control);
    try testing.expectEqual(core.WidgetKind.table, wgt.kind);
    try testing.expectEqual(@as(usize, 2), wgt.columns.len);
    try testing.expectEqualStrings("Name", wgt.columns[0].title);
    try testing.expectEqual(@as(u16, 6), wgt.columns[0].width);
    try testing.expectEqual(@as(usize, 2), wgt.table_rows.len);
    try testing.expectEqualStrings("a.txt", wgt.table_rows[0][0]);
    try testing.expectEqual(@as(usize, 1), wgt.selected); // the row cursor rides `selected`
}

// ── sort tests ──────────────────────────────────────────────────────────────────────────────────

test "TableView: clickHeader sorts ascending on first click; descending on second; switches column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Score", .width = 5 } };
    const rows = [_][]const []const u8{
        &.{ "charlie", "30" },
        &.{ "alice",   "10" },
        &.{ "bob",     "20" },
    };
    var tbl = try TableView.init(a, &cols, &rows);
    // no sort by default: display order = data order
    try testing.expect(tbl.sort_col == null);
    try testing.expectEqual(@as(usize, 0), tbl.sortedRow(0)); // identity
    try testing.expectEqual(@as(usize, 1), tbl.sortedRow(1));
    try testing.expectEqual(@as(usize, 2), tbl.sortedRow(2));

    // click col 0 → ascending sort on "Name"
    tbl.clickHeader(0);
    try testing.expectEqual(@as(usize, 0), tbl.sort_col.?);
    try testing.expect(tbl.sort_asc);
    // alice(1) < bob(2) < charlie(0)
    try testing.expectEqual(@as(usize, 1), tbl.sortedRow(0)); // alice
    try testing.expectEqual(@as(usize, 2), tbl.sortedRow(1)); // bob
    try testing.expectEqual(@as(usize, 0), tbl.sortedRow(2)); // charlie

    // click col 0 again → descending
    tbl.clickHeader(0);
    try testing.expect(!tbl.sort_asc);
    try testing.expectEqual(@as(usize, 0), tbl.sortedRow(0)); // charlie
    try testing.expectEqual(@as(usize, 2), tbl.sortedRow(1)); // bob
    try testing.expectEqual(@as(usize, 1), tbl.sortedRow(2)); // alice

    // switch to col 1 → ascending sort on "Score"
    tbl.clickHeader(1);
    try testing.expectEqual(@as(usize, 1), tbl.sort_col.?);
    try testing.expect(tbl.sort_asc);
    // lexicographic: "10"(1) < "20"(2) < "30"(0)
    try testing.expectEqual(@as(usize, 1), tbl.sortedRow(0)); // "10" alice
    try testing.expectEqual(@as(usize, 2), tbl.sortedRow(1)); // "20" bob
    try testing.expectEqual(@as(usize, 0), tbl.sortedRow(2)); // "30" charlie
}

test "TableView: 's' key sorts on the col_cursor column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "A", .width = 4 }, .{ .title = "B", .width = 4 } };
    const rows = [_][]const []const u8{ &.{ "z", "1" }, &.{ "a", "2" } };
    var tbl = try TableView.init(a, &cols, &rows);
    try testing.expect(tbl.sort_col == null);
    // 's' on col_cursor 0 → ascending sort on col 0
    _ = tbl.control.on_key.?(&tbl.control, 's');
    try testing.expectEqual(@as(usize, 0), tbl.sort_col.?);
    try testing.expect(tbl.sort_asc);
    try testing.expectEqual(@as(usize, 1), tbl.sortedRow(0)); // "a" < "z"
    try testing.expectEqual(@as(usize, 0), tbl.sortedRow(1));
}

test "TableView: sort indicator renders in the active header (ascii7 tier)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Column widths large enough that the indicator fits: "Name" (4 chars) + "^" = 5 chars in width 8
    const cols = [_]Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "b", "2" }, &.{ "a", "1" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.clickHeader(0); // ascending sort on col 0

    var s = try layoutAndRender(&tbl, testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    // header y=0: "Name" starts at col 0, indicator "^" follows at col 4
    try testing.expectEqualStrings("N", s.at(0, 0).glyph());
    try testing.expectEqualStrings("a", s.at(1, 0).glyph()); // "Name"[1]
    try testing.expectEqualStrings("^", s.at(4, 0).glyph()); // asc indicator
    // col 1 "Size" has no indicator
    try testing.expectEqualStrings("S", s.at(9, 0).glyph()); // "Size" at col 9 (8+1)

    // descending sort → "v" indicator
    tbl.clickHeader(0);
    var s2 = try layoutAndRender(&tbl, testing.allocator, 20, 5);
    defer s2.deinit(testing.allocator);
    try testing.expectEqualStrings("v", s2.at(4, 0).glyph());
}

test "TableView: sort reorders display rows but caller's data slice is not mutated" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var data_rows = [_][]const []const u8{ &.{"c"}, &.{"a"}, &.{"b"} };
    const cols = [_]Column{.{ .title = "V", .width = 4 }};
    var tbl = try TableView.init(a, &cols, &data_rows);
    tbl.clickHeader(0); // ascending
    // data_rows is unchanged
    try testing.expectEqualStrings("c", data_rows[0][0]);
    try testing.expectEqualStrings("a", data_rows[1][0]);
    try testing.expectEqualStrings("b", data_rows[2][0]);
    // display order: a(1), b(2), c(0)
    try testing.expectEqualStrings("a", tbl.rows[tbl.sortedRow(0)][0]);
    try testing.expectEqualStrings("b", tbl.rows[tbl.sortedRow(1)][0]);
    try testing.expectEqualStrings("c", tbl.rows[tbl.sortedRow(2)][0]);
}

// ── virtualization tests ─────────────────────────────────────────────────────────────────────────

test "TableView virt: only the visible window of rows is rendered for a large dataset" {
    // 20 data rows, viewport h = 6 (header + 5 data rows). scroll_top = 0 → data rows 0–4 render.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 20 rows with distinct labels: "r00".."r19"
    var row_data: [20][1][]const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    var row_ptrs: [20][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    var s = try Surface.init(testing.allocator, 10, 6);
    defer s.deinit(testing.allocator);
    tbl.control.render(&s);
    // scroll_top = 0; header at y=0; data rows 0–4 at y=1..5
    try testing.expectEqual(@as(usize, 20), tbl.rows.len);
    try testing.expectEqual(@as(usize, 0), tbl.scroll_top);
    // header "Name" at y=0
    try testing.expectEqualStrings("N", s.at(0, 0).glyph());
    // data row 0 "r00" at y=1
    try testing.expectEqualStrings("r", s.at(0, 1).glyph());
    // data row 4 "r04" at y=5 (last rendered)
    try testing.expectEqualStrings("r", s.at(0, 5).glyph());
    // surface has only 6 rows (y=0..5); rows 5–19 are not renderable beyond that
}

test "TableView virt: scrolling shifts the rendered window correctly" {
    // 20 data rows, viewport h = 6 (header + 5 data rows). Navigate Down ×8: cursor=8, scroll_top shifts.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_data: [20][1][]const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    var row_ptrs: [20][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    // Navigate to row 8.
    for (0..8) |_| _ = tbl.control.on_key.?(&tbl.control, 0x28);
    try testing.expectEqual(@as(usize, 8), tbl.row_cursor);
    // scroll_top must keep cursor in [scroll_top, scroll_top+5).
    try testing.expect(tbl.scroll_top <= tbl.row_cursor);
    try testing.expect(tbl.row_cursor < tbl.scroll_top + 5);
    // Render: cursor row "r08" appears at y = 1 + (row_cursor - scroll_top), inked accent.
    var s = try Surface.init(testing.allocator, 10, 6);
    defer s.deinit(testing.allocator);
    tbl.control.render(&s);
    const cursor_screen_y: u16 = 1 + @as(u16, @intCast(tbl.row_cursor - tbl.scroll_top));
    try testing.expectEqualStrings("r", s.at(0, cursor_screen_y).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, cursor_screen_y).fg); // accent
    // Header is always at y=0 regardless of scroll.
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // header accent
}

test "TableView virt: edge case — dataset smaller than the viewport" {
    // 3 data rows, viewport h = 8 (header + 7 slots). All 3 rows render; scroll_top stays 0.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{"alpha"}, &.{"beta"}, &.{"gamma"} };
    const cols = [_]Column{.{ .title = "V", .width = 7 }};
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.measure(.{ .w = 10, .h = 8 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 8 });
    var s = try Surface.init(testing.allocator, 10, 8);
    defer s.deinit(testing.allocator);
    tbl.control.render(&s);
    try testing.expectEqual(@as(usize, 0), tbl.scroll_top);
    try testing.expectEqualStrings("a", s.at(0, 1).glyph()); // "alpha"
    try testing.expectEqualStrings("b", s.at(0, 2).glyph()); // "beta"
    try testing.expectEqualStrings("g", s.at(0, 3).glyph()); // "gamma"
    try testing.expectEqualStrings(" ", s.at(0, 4).glyph()); // blank (no row 3)
}

test "TableView virt: edge case — cursor scrolled to the bottom" {
    // 10 data rows, viewport h = 5 (header + 4 data). Navigate to row 9; scroll_top = 9-4+1 = 6.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_data: [10][1][]const u8 = undefined;
    var labels: [10][4]u8 = undefined;
    var row_ptrs: [10][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "T", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 5 });
    for (0..9) |_| _ = tbl.control.on_key.?(&tbl.control, 0x28);
    try testing.expectEqual(@as(usize, 9), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 6), tbl.scroll_top);
    // Down at the last row: clamped, scroll_top unchanged.
    _ = tbl.control.on_key.?(&tbl.control, 0x28);
    try testing.expectEqual(@as(usize, 9), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 6), tbl.scroll_top);
    // Render: cursor row at y = 1 + (9-6) = 4.
    var s = try Surface.init(testing.allocator, 10, 5);
    defer s.deinit(testing.allocator);
    tbl.control.render(&s);
    try testing.expectEqualStrings("r", s.at(0, 4).glyph()); // "r09" at y=4
    try testing.expectEqual(core.Color.yellow, s.at(0, 4).fg); // accent (selected)
}

test "TableView virt: edge case — cursor at the top after navigating back up" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_data: [8][1][]const u8 = undefined;
    var labels: [8][4]u8 = undefined;
    var row_ptrs: [8][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        _ = std.fmt.bufPrint(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "T", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    // Navigate to row 7, then all the way back up to row 0.
    for (0..7) |_| _ = tbl.control.on_key.?(&tbl.control, 0x28);
    for (0..7) |_| _ = tbl.control.on_key.?(&tbl.control, 0x26);
    try testing.expectEqual(@as(usize, 0), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 0), tbl.scroll_top);
}

// ── .field semantic face tests ───────────────────────────────────────────────────────────────────

test "TableView: each listitem exposes .field children, one per column (name=title, widget.text=cell)" {
    // A 2-column, 2-row table. Each RowItem (listitem) should expose exactly 2 .field children:
    // one per column, with name = column.title and widget().text = cell value.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{
        &.{ "a.txt", "12" },
        &.{ "b.zig", "340" },
    };
    var tbl = try TableView.init(a, &cols, &rows);

    const listitems = tbl.control.vtable.children(&tbl.control);
    try testing.expectEqual(@as(usize, 2), listitems.len); // two data rows

    // Row 0: "a.txt" / "12"
    {
        const row0 = listitems[0];
        try testing.expectEqual(core.Role.listitem, row0.role);
        try testing.expectEqualStrings("a.txt", row0.name); // name = first cell (existing behavior)
        const fields = row0.vtable.children(row0);
        try testing.expectEqual(@as(usize, 2), fields.len); // one field per column
        // Field 0: name="Name", widget().text="a.txt"
        try testing.expectEqual(core.Role.field, fields[0].role);
        try testing.expectEqualStrings("Name", fields[0].name);
        const f0_wgt = fields[0].vtable.widget.?(fields[0]);
        try testing.expectEqual(core.WidgetKind.edit, f0_wgt.kind);
        try testing.expectEqualStrings("a.txt", f0_wgt.text);
        // Field 1: name="Size", widget().text="12"
        try testing.expectEqual(core.Role.field, fields[1].role);
        try testing.expectEqualStrings("Size", fields[1].name);
        const f1_wgt = fields[1].vtable.widget.?(fields[1]);
        try testing.expectEqualStrings("12", f1_wgt.text);
    }

    // Row 1: "b.zig" / "340"
    {
        const row1 = listitems[1];
        const fields = row1.vtable.children(row1);
        try testing.expectEqual(@as(usize, 2), fields.len);
        try testing.expectEqualStrings("Name", fields[0].name);
        const f0_wgt = fields[0].vtable.widget.?(fields[0]);
        try testing.expectEqualStrings("b.zig", f0_wgt.text);
        try testing.expectEqualStrings("Size", fields[1].name);
        const f1_wgt = fields[1].vtable.widget.?(fields[1]);
        try testing.expectEqualStrings("340", f1_wgt.text);
    }
}

test "TableView: .field child carries empty text for missing cells (ragged rows)" {
    // A row with fewer cells than columns: missing cell → field.widget().text = "".
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "A", .width = 4 }, .{ .title = "B", .width = 4 }, .{ .title = "C", .width = 4 } };
    // row 0 has only 2 cells (missing "C")
    const rows = [_][]const []const u8{&.{ "x", "y" }};
    var tbl = try TableView.init(a, &cols, &rows);
    const listitems = tbl.control.vtable.children(&tbl.control);
    try testing.expectEqual(@as(usize, 1), listitems.len);
    const fields = listitems[0].vtable.children(listitems[0]);
    try testing.expectEqual(@as(usize, 3), fields.len); // one field per column, even if cell is absent
    try testing.expectEqualStrings("x", fields[0].vtable.widget.?(fields[0]).text); // present
    try testing.expectEqualStrings("y", fields[1].vtable.widget.?(fields[1]).text); // present
    try testing.expectEqualStrings("",  fields[2].vtable.widget.?(fields[2]).text); // missing → ""
}

// ── S9: native pixel paint — TableView (sunken grid + raised header + selection highlight) ──────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
    .hover = .cyan, .border = .blue, .bevel_light = .cyan, .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "TableView native paint: a sunken grid frame + raised header + an accent selection highlight" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row 1 selected (cursor)
    tbl.control.native_paint = true;
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 64 };

    var ps = try PixelSurface.init(testing.allocator, 160, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 64 });
    tbl.control.paint(&painter, tbl.control.rect, &native_test_theme);

    // The SUNKEN grid frame: top-left band reads the bevel_dark (shadow).
    try testing.expectEqual(rgbaOf(.red, false), ps.get(0, 0)); // sunken grid top-left → shadow
    // The selection highlight inks the accent (yellow) as a row fill. The selected row (cursor at 1) sits
    // below the header row inside the inner inset. Scan for an accent pixel in that row's band.
    const accent = rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4; // bevel_width + control_pad
    const lh: u32 = 8; // font8x8 line height
    const sel_row_y = pad + lh + lh + 2; // header row, then data row 1 (cursor), a couple px in
    var found = false;
    var x: u32 = pad;
    while (x < 150) : (x += 1) {
        if (ps.get(x, sel_row_y) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the selection highlight is present on the cursor row
}

test "TableView native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{&.{ "x", "y" }};
    var tbl = try TableView.init(a, &sample_cols, &rows);
    tbl.control.native_paint = true;
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 64 };
    const cell_only = core.Theme{
        .bg = .black, .fg = .green, .accent = .yellow, .danger = .red,
        .hover = .cyan, .border = .blue, .bevel_light = .white, .bevel_dark = .black,
    };
    try testing.expect(!tbl.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 160, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 64 });
    tbl.control.paint(&painter, tbl.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TableView native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{"one"}, &.{"two"} };
    const cols = [_]Column{.{ .title = "T", .width = 8 }};
    var tbl = try TableView.init(a, &cols, &rows); // native_paint = false (default)
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row 1 selected
    var s = try layoutAndRender(&tbl, testing.allocator, 12, 6);
    defer s.deinit(testing.allocator);
    // header inks accent; selected row 1 ("two", y=2) inks accent; unselected row 0 inks fg — cell contract.
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // header accent
    try testing.expectEqual(core.Color.yellow, s.at(0, 2).fg); // selected row accent
    try testing.expectEqual(core.Color.green, s.at(0, 1).fg); // unselected row fg
}

// ── control/button columns (the DataGridViewButtonColumn equivalent) ───────────────────────────────

const hit_test = @import("../input/hit_test.zig");
const semantic = @import("../semantic/semantic.zig");

// A 2-row table: column 0 is text ("Name"), column 1 is a CONTROL column whose cells are buttons labelled
// "X" carrying a per-row action. Shared by the cell/dispatch/cursor/semantic tests below.
const RowCtx = struct { row: usize, fired: *usize };
fn rowCtxHandler(_: *Control, ctx: ?*anyopaque) void {
    const cc: *RowCtx = @ptrCast(@alignCast(ctx.?));
    cc.fired.* = cc.row;
}

test "TableView control column: cell renders the embedded Button chrome ([ label ]) at its column start" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    var s = try layoutAndRender(&tbl, testing.allocator, 24, 6);
    defer s.deinit(testing.allocator);
    // col 1 starts at width(6)+gutter(1)=7. The button cell paints "[ X ]" there (its own cell chrome).
    try testing.expectEqualStrings("a", s.at(0, 1).glyph()); // text cell unchanged ("alpha")
    try testing.expectEqualStrings("[", s.at(7, 1).glyph()); // button chrome lead bracket
    try testing.expectEqualStrings("X", s.at(9, 1).glyph()); // "[ X" → label at col+2
    try testing.expectEqualStrings("[", s.at(7, 2).glyph()); // row 1's button too
}

test "TableView control column: the focused cell (row+col cursor) gets sem_state.focused — the grid cursor" {
    // Revert-proof for the metal bug (1000HA): a TableView whose every column is a button gave NO visible
    // selection feedback, because the row accent only inks TEXT cells. The cursor must drive the focused
    // control cell's Button focus cue (sem_state.focused → accent label, button.zig). Drop the renderFn
    // `cell.sem_state.focused = ...` line → every cell renders identically and this assert fails.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.setRowCursor(1); // cursor on row 1
    tbl.col_cursor = 1; // cursor on the control column
    var s = try layoutAndRender(&tbl, testing.allocator, 24, 6);
    defer s.deinit(testing.allocator);
    try testing.expect(tbl.cellButton(1, 1).?.sem_state.focused); // the focused cell is marked
    try testing.expect(!tbl.cellButton(0, 1).?.sem_state.focused); // a non-cursor cell is not
}

test "TableView control column: text cells stay BYTE-IDENTICAL (a text column is untouched)" {
    // The same table type, but with NO button column: the cell path must be exactly the v1 behavior.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{ "a.txt", "12" }, &.{ "b.zig", "340" } };
    var tbl = try TableView.init(a, &sample_cols, &rows);
    var s = try layoutAndRender(&tbl, testing.allocator, 20, 6);
    defer s.deinit(testing.allocator);
    try testing.expectEqualStrings("N", s.at(0, 0).glyph());
    try testing.expectEqualStrings("a", s.at(0, 1).glyph());
    try testing.expectEqualStrings("1", s.at(7, 1).glyph()); // "12" at col 7, no button chrome
}

test "TableView control column: hitTest + pointerDown fire the focused row's action with its ctx" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fired: usize = 999;
    var ctxs = [_]RowCtx{ .{ .row = 0, .fired = &fired }, .{ .row = 1, .fired = &fired } };
    const btns = [_]CellButton{
        .{ .label = "X", .handler = rowCtxHandler, .ctx = &ctxs[0] },
        .{ .label = "X", .handler = rowCtxHandler, .ctx = &ctxs[1] },
    };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.measure(.{ .w = 24, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 6 });

    // hitTest at the button cell of row 1 (col 1 start = 7, data row 1 → y = 2) lands on the BUTTON, not the row.
    const hit = hit_test.hitTest(&tbl.control, 7, 2) orelse return error.NoHit;
    try testing.expectEqual(core.Role.button, hit.role);
    // pointerDown there invokes that row's action with that row's ctx (per-row dispatch).
    fired = 999;
    _ = hit_test.pointerDown(&tbl.control, 7, 2, .{});
    try testing.expectEqual(@as(usize, 1), fired); // row 1's handler fired
    // Row 0's button (y = 1) fires row 0.
    fired = 999;
    _ = hit_test.pointerDown(&tbl.control, 7, 1, .{});
    try testing.expectEqual(@as(usize, 0), fired);
    // A click on the TEXT cell (col 0) hits the row, has no .invoke → fires nothing.
    fired = 999;
    _ = hit_test.pointerDown(&tbl.control, 0, 1, .{});
    try testing.expectEqual(@as(usize, 999), fired);
}

test "TableView control column: a cap-gated cell action is DENIED without the cap (enforcement)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ADMIN: core.Cap = 7;
    var fired: usize = 999;
    var ctxs = [_]RowCtx{.{ .row = 0, .fired = &fired }};
    const btns = [_]CellButton{.{ .label = "Kill", .handler = rowCtxHandler, .cap = ADMIN, .ctx = &ctxs[0] }};
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 8, .buttons = &btns } };
    const rows = [_][]const []const u8{&.{ "proc", "-" }};
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.measure(.{ .w = 24, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 4 });
    // No caps held: the click hits the button but the invoke is DENIED.
    _ = hit_test.pointerDown(&tbl.control, 7, 1, .{});
    try testing.expectEqual(@as(usize, 999), fired);
    // Holding ADMIN: it fires.
    _ = hit_test.pointerDown(&tbl.control, 7, 1, .{ .held = &.{ADMIN} });
    try testing.expectEqual(@as(usize, 0), fired);
}

test "TableView control column: Enter on the focused cell activates that cell's action" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fired: usize = 999;
    var ctxs = [_]RowCtx{ .{ .row = 0, .fired = &fired }, .{ .row = 1, .fired = &fired } };
    const btns = [_]CellButton{
        .{ .label = "X", .handler = rowCtxHandler, .ctx = &ctxs[0] },
        .{ .label = "X", .handler = rowCtxHandler, .ctx = &ctxs[1] },
    };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    // Enter on the focused TEXT cell (col 0) does nothing (no action there) and is not consumed.
    try testing.expect(!tbl.control.on_key.?(&tbl.control, '\r'));
    try testing.expectEqual(@as(usize, 999), fired);
    // Move the cell cursor to the button column; Enter fires row 0's action (row_cursor = 0).
    _ = tbl.control.on_key.?(&tbl.control, 0x27); // Right → col_cursor 1
    fired = 999;
    try testing.expect(tbl.control.on_key.?(&tbl.control, '\r'));
    try testing.expectEqual(@as(usize, 0), fired);
    // Down → row 1, Enter fires row 1's action.
    _ = tbl.control.on_key.?(&tbl.control, 0x28); // Down → row_cursor 1
    fired = 999;
    _ = tbl.control.on_key.?(&tbl.control, '\r');
    try testing.expectEqual(@as(usize, 1), fired);
}

test "TableView control column: the cell projects as an actionable .button child (semantic face)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "Run" }, .{ .label = "Run" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    // Direct face: row 0's children are [field "Name", button "Run"{invoke}].
    const listitems = tbl.control.vtable.children(&tbl.control);
    const cells = listitems[0].vtable.children(listitems[0]);
    try testing.expectEqual(core.Role.field, cells[0].role); // text column stays a .field
    try testing.expectEqual(core.Role.button, cells[1].role); // control column → .button
    try testing.expectEqual(core.Verb.invoke, cells[1].actions[0].verb);
    // And it surfaces in the semantic projection as an actionable button.
    var sink = semantic.SemanticText{};
    semantic.semanticView(&tbl.control, .{}, &sink);
    try testing.expect(std.mem.indexOf(u8, sink.slice(), "button \"Run\" {invoke}") != null);
}

test "TableView control column native paint: the embedded Button paints a beveled cell (reused, no new mechanism)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.control.native_paint = true;
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 64 };

    var ps = try PixelSurface.init(testing.allocator, 200, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 64 });
    tbl.control.paint(&painter, tbl.control.rect, &native_test_theme);

    // Button cell (col 1, data row 0): x0 = pad(6) + colStart(1)=7 × cell_w(8) = 62; top edge y = pad + lh = 14.
    // Button.paintFn lays the RAISED bevel_light (cyan) along its top edge. Scan that band for a cyan pixel.
    const lit = rgbaOf(.cyan, false);
    const pad: u32 = 2 + 4;
    const cw: u32 = 8;
    const lh: u32 = 8;
    const cell_x = pad + 7 * cw; // 62
    const top_y = pad + lh; // 14 — first data row's top
    var found = false;
    var x: u32 = cell_x;
    while (x < cell_x + 6 * cw) : (x += 1) {
        if (ps.get(x, top_y) == lit) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // a beveled button is drawn in the grid cell via the embedded Button's paint
}
