//! `TableView` — a columned data grid: a header row of column titles (inked in the theme accent) over
//! data rows, each cell aligned to its column's start (WPF DataGrid / SysListView32 report mode /
//! GtkTreeView columns / NSTableView). Arrow Up/Down move the selected row; Left/Right move the selected
//! cell within the row. The selected row inks the accent; cells are clipped to their column width.
//!
//! CONTROL COLUMNS — a `Column` may set `buttons` (one `CellButton` per data row) to make its cells an
//! embedded interactive `Button` (a `DataGridViewButtonColumn` equivalent) instead of text. Such cells
//! participate in hit-testing/`pointerDown` (the button's cap-checked `.invoke`), the cell cursor (Enter on
//! the focused cell fires its action), native paint (the embedded `Button`'s own beveled paint, reused —
//! no new mechanism), and the semantic projection (an actionable `.button` child, not a `.field`). The
//! per-row action handler rides `Control.ctx` (views.md), so it reaches the owning View/app knowing the row.
//!
//! COPY — Ctrl+C / Ctrl+Insert copy the cursor row (`copy`, `on_copied`; `copy.zig`): its text cells in column order
//! joined by TAB, the displayed row under a sort, a button column skipped.
//!
//! CLICKS — a click on a data row selects it (cell and pixel looks); a click on the header band is
//! `clickHeader` for the column under it. A click on a control-column cell button fires its action instead.
//!
//! COLUMN SORT — `clickHeader(col_index)` toggles ascending/descending sort on that column (or switches
//! to a new column). Pressing 's' applies the same sort-toggle on `col_cursor`. The active header renders
//! a sort indicator glyph trailing the title (▲/▼ on unicode/cp437, `^`/`v` on ascii7). The sort is
//! implemented as a row-index PERMUTATION (`perm`) stored alongside the data — the caller's `rows` slice
//! is NEVER mutated. `sortedRow(d)` maps a `DisplayRow` to the caller's `DataRow` — the one conversion
//! between two index spaces that are distinct types so they cannot be mixed. `perm = null` means
//! identity order (no active sort). The sort is stable (`std.sort.block`). On OOM the sort is skipped
//! (display falls back to unsorted order and the indicator is cleared, no crash). A sort re-places the rows at
//! once, so a cell button hits where it is painted without waiting for the next scroll.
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
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const FieldLeaf = @import("field_leaf.zig").FieldLeaf;
const Button = @import("button.zig").Button;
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
pub const Column = struct {
    title: []const u8,
    width: u16,
    buttons: ?[]const CellButton = null,
    /// This column's data cells (not its header: that is `TableView.header_style`), laid over the table's own style
    /// and under `TableView.row_style`.
    style: core.Style = .{},
};

/// A row position in DISPLAY order — the order the user sees, the cursor moves in, and the native
/// SysListView32 reports (`nmlv.iItem`). Under an active sort it is NOT a `rows` index; `sortedRow`
/// is the one conversion to a `DataRow`. The two index spaces are distinct opaque types (the `NsRoot`
/// precedent, Enix's vms-without-the-vm.md) so handing one where the other belongs is a compile error
/// (`expected type 'DataRow', found 'DisplayRow'`), not a comment the next edit forgets — four
/// hand-written "this is a DISPLAY index" comments had already drifted before the types existed.
pub const DisplayRow = enum(usize) {
    _,
    pub const first: DisplayRow = @fromBackingInt(0);
    pub fn at(i: usize) DisplayRow {
        return @fromBackingInt(@intCast(i));
    }
    pub fn index(self: DisplayRow) usize {
        return @backingInt(self);
    }
};

/// A row index into the caller's `rows` (and the parallel `items`/`Column.buttons`) — the record's
/// identity, which a sort never renumbers. See `DisplayRow`.
pub const DataRow = enum(usize) {
    _,
    pub fn at(i: usize) DataRow {
        return @fromBackingInt(@intCast(i));
    }
    pub fn index(self: DataRow) usize {
        return @backingInt(self);
    }
};

pub const TableView = struct {
    control: Control,
    columns: []const Column,
    rows: []const []const []const u8, // row × cell text (caller-owned)
    alloc: std.mem.Allocator,
    scratch: std.heap.ArenaAllocator,
    items: []RowItem, // one `.listitem` child per data row
    kids: []*Control, // pointers into `items`
    col_descs: []core.ColumnDesc, // the native `.table` descriptor's column schema (parallel to `columns`)
    /// Selected row (a DISPLAY position — map through `sortedRow` to reach its record) and column (into
    /// `columns`). Clamped to their lengths.
    row_cursor: DisplayRow = .first,
    col_cursor: usize = 0,
    /// What Ctrl+C / Ctrl+Insert does (`copy.zig`): the built-in text, nothing (the key goes on), or the app's writer.
    copy: Copy = .selection,
    /// Told what the clipboard answered, after a copy that offered text (an app words "copied" for `.ok`, "sent" for `.sent`).
    on_copied: ?OnCopied = null,
    /// The header row, laid over the table's own style (`Control.style`). Unset: the header keeps its accent ink and the
    /// table's surface.
    header_style: core.Style = .{},
    /// Row `row`'s style, laid over `Column.style` over the table's own (a cell resolves row over column over table).
    /// null: no per-row style. Asked only for rows being drawn; `ctx` is `control.ctx`. The selection rule
    /// (`rowCue`) stays above all three.
    row_style: ?*const fn (table: *const TableView, row: DataRow, ctx: ?*anyopaque) core.Style = null,
    /// The row window over DISPLAY rows: `win.top` is the first visible data row (the header row is always
    /// rendered above the viewport; kept in sync with `row_cursor` so the cursor stays visible), `[win.lo,
    /// win.hi)` the display rows arranged at a real rect (every other row's rect is empty, so a row scrolled
    /// out never wins a hit-test over the row now shown there).
    win: scroll_cursor.RowWindow = .{},
    /// The data row whose `selected`/cell-focus state is currently written (so a cursor move rewrites the old
    /// and the new row, not every row x column); `sem_full` forces a whole sweep (fresh rows).
    sem_ri: ?DataRow = null,
    sem_full: bool = true,
    /// Inter-column gutter (blank columns between a column's text and the next column's start).
    gutter: u16 = 1,
    /// Sort state: which column is active (null = no sort), and direction.
    sort_col: ?usize = null,
    sort_asc: bool = true,
    /// Row-index permutation for the active sort. perm[display_i] = data_row_i. null = identity order.
    /// Allocated from `scratch`, which `rebuildPerm` resets, so a header click retains at most ONE sort's worth.
    perm: ?[]DataRow = null,
    /// `rows` reordered into DISPLAY order (`perm_rows[display_i] = rows[perm[display_i]]`), rebuilt
    /// alongside `perm` by `rebuildPerm` — this is what `widgetFn` hands the native `.table` descriptor
    /// so the SysListView32 shows the SAME order the cell/pixel renderer paints (01M2M0GMX: the native
    /// path used to hand over `rows` unpermuted while `selected`/`row_cursor` stayed a display index, so
    /// under an active sort the native widget disagreed with the cell renderer about both order and which
    /// row `selected` named). `null` iff `perm` is null (identity order; `widgetFn` then hands `rows`
    /// directly — no wasted copy). Allocated from `scratch` like `perm`.
    perm_rows: ?[]const []const []const u8 = null,
    /// The sort permutation's own arena (seeded from `alloc`, the `TreeView.scratch` shape): `rebuildPerm` resets
    /// it before every sort, so clicking a header N times retains one `perm` + `perm_rows`, not N. Freed by
    /// `deinit`. A caller that resets the arena behind `alloc` and then calls `setRows` gets a fresh one.
    /// The row geometry captured by `measureFn` (from the pixel `LayoutContext`) so `arrangeFn` places the RowItem +
    /// cell-button rects at the SAME pixel positions the native `paintFn` draws and a click hit-tests (the
    /// arranged-rect == painted-rect invariant; the metal "buttons don't activate" bug). Pixel look: `pitch` is the
    /// bevel-inclusive row height (`line_height + 2×(bevel_width + control_pad)`, `LayoutContext.nativeControlH`, so a
    /// cell button gets full height and rows don't overlap), `header` the same (the column-title band is one row),
    /// `inset` the grid frame (`bevel_width + control_pad`). The cell look (`pitch == 0`, the default) is one header
    /// line and rows one cell tall, and `arrangeFn` takes the legacy cell-unit branch.
    geo: scroll_cursor.RowStack = .{ .header = 1 },
    /// One cell-column advance in px (the column-x scale; `colStart` is in cell units).
    nat_cw: u16 = 0,
    /// The program's context-request hook (a right-click or the Menu key on the table): `row` is the DATA row
    /// asked about (null on the header, below the rows, or in an empty table), `x`, `y` a point in the root's
    /// layout space that `ContextMenu.open` takes as it is, `source` how the request arrived (the keyboard: Shift+F10,
    /// the Menu key; or the pointer), `ctx` is `control.ctx`. The program opens its menu from here by pushing it, passing
    /// `source` to `ContextMenu.openFor` so a keyboard request highlights the first item and a pointer one none.
    /// Unset, the request is not taken and continues outward.
    on_context: ?*const fn (*Control, row: ?DataRow, x: u16, y: u16, source: core.ContextRequest.Source, ctx: ?*anyopaque) void = null,

    // `paints_subtree = true`: the native paintFn draws the WHOLE grid itself — header, every data row,
    // the selection highlight, and each control-column cell button (via the embedded Button's own paint).
    // So the pixel paint walk must NOT recurse into the RowItem children (that double-painted every row at
    // its arranged rect — the metal "doubled-list" bug). Hit-test/semantics still walk the rows + cells.
    pub const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .native = .{ .widget = widgetFn }, .paint = paintFn, .paints_subtree = true, .activate_at = onPointer };

    /// The native `.table` descriptor: the column schema (titles + widths) + the data rows, for a
    /// SysListView32 report-mode realization (header columns + report rows). `table_rows` carries the
    /// rows in DISPLAY order (`perm_rows` under an active sort, else `rows` unchanged) so the native
    /// widget's row order matches what the cell/pixel renderer paints (01M2M0GMX) — `selected` (the row
    /// cursor) is a display index either way, and now names the SAME row in both. Slices are
    /// caller/arena-backed and outlive the realize pass. The control still renders its OWN cells when no
    /// native backend is present.
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const TableView = @fieldParentPtr("control", c);
        const display_rows = self.perm_rows orelse self.rows;
        return .{
            .payload = .{
                .table = .{
                    .columns = self.col_descs,
                    .rows = display_rows,
                    // An empty table has no selection (null), not row 0.
                    .selected = if (display_rows.len == 0) null else self.row_cursor.index(),
                },
            },
        };
    }

    /// Build a TableView. Allocates one `.listitem` control per data row (with one `.field` child per
    /// column cell for the semantic face) from `alloc` (caller-owned arena).
    /// `columns`/`rows`/cells must outlive the control. Fallible (it allocates), like `List.init`.
    pub fn init(alloc: std.mem.Allocator, columns: []const Column, rows: []const []const []const u8) !TableView {
        const built = try buildRows(alloc, columns, rows);
        var self = TableView{
            .control = .{ .vtable = &vtable, .role = .list, .on_keystroke = onKeystroke, .on_wheel = onWheel, .on_context_request = onContextRequest },
            .columns = columns,
            .rows = rows,
            .alloc = alloc,
            .scratch = std.heap.ArenaAllocator.init(alloc),
            .items = built.items,
            .kids = built.kids,
            .col_descs = built.col_descs,
        };
        self.refreshItemState();
        return self;
    }

    // The row/descriptor build shared by `init` and `setRows` — one loop, no drift.
    fn buildRows(alloc: std.mem.Allocator, columns: []const Column, rows: []const []const []const u8) !struct { items: []RowItem, kids: []*Control, col_descs: []core.ColumnDesc } {
        const ncols = columns.len;
        const items = try alloc.alloc(RowItem, rows.len);
        const kids = try alloc.alloc(*Control, rows.len);
        for (rows, 0..) |row, i| {
            const name: []const u8 = if (row.len != 0) row[0] else "";
            // Allocate `ncols` FieldLeaf controls for the per-cell .field semantic face (text columns).
            const cell_fields = try alloc.alloc(FieldLeaf, ncols);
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
                        btn.control.mnemonics = false; // cell text is data, and one chord per row would be N duplicates
                        btn.control.ctx = cb.ctx; // handler reaches its target without @fieldParentPtr
                        btn.invoke_caps = cb.invoke_caps;
                        field_kids[ci] = &btn.control;
                        continue;
                    }
                }
                const cell_text: []const u8 = if (ci < row.len) row[ci] else "";
                cell_fields[ci] = FieldLeaf.init(col.title, cell_text, .edit);
                field_kids[ci] = &cell_fields[ci].control;
            }
            items[i] = RowItem.init(name, field_kids);
            kids[i] = &items[i].control;
        }
        // Mirror the column schema into the neutral descriptor type once (Column ≡ ColumnDesc in shape).
        const col_descs = try alloc.alloc(core.ColumnDesc, columns.len);
        for (columns, 0..) |col, i| col_descs[i] = .{ .title = col.title, .width = col.width };
        return .{ .items = items, .kids = kids, .col_descs = col_descs };
    }

    /// Frees `scratch`'s retained backing (the sort permutation). The cabi binding calls it from
    /// `Tree.deinit`, beside `TreeView.deinit`.
    pub fn deinit(self: *TableView) void {
        self.scratch.deinit();
    }

    /// Drop the sort and free the scratch behind it: display order becomes data order, the header shows no
    /// sort, the rows are re-placed and the table is invalidated. For a caller whose `alloc` is NOT an arena it
    /// will reset (a general-purpose allocator): call it before `setRows`, or the sort's pages leak, as
    /// everything `buildRows` allocates does. Never call it after the arena behind `alloc` was reset: the
    /// scratch's bookkeeping lives in that arena. Safe to call twice.
    pub fn releaseScratch(self: *TableView) void {
        self.clearWindow(); // empties the rects the current permutation placed
        self.scratch.deinit();
        self.scratch = std.heap.ArenaAllocator.init(self.alloc);
        self.perm = null;
        self.perm_rows = null;
        self.sort_col = null;
        if (self.control.rect.h != 0) self.layoutRows(self.control.rect);
        self.refreshItemState();
        self.control.invalidate(.measure);
    }

    /// Replace the data rows AND the column schema IN PLACE (a control column carries per-row button
    /// slices, so the schema changes with the row count), preserving the row/column cursors (clamped)
    /// and the control's handler wiring — the retained-View rebuild path: reset the owning arena FIRST,
    /// then call this (it reallocates from the allocator `init` captured; the old rows' memory is the
    /// caller's arena to reclaim). Sort state resets — a permutation over the old rows is meaningless.
    ///
    /// `setRows` never frees the OLD sort scratch: its pages and bookkeeping live in the arena the caller
    /// has just reset, so touching them (a `deinit`, a `free`) would read or roll back dead memory. The
    /// scratch is abandoned to that reset, and a fresh one starts. A caller with a general-purpose `alloc`
    /// (no arena to reset) calls `releaseScratch` before `setRows` instead.
    /// Cell augmentation (semantic renames etc.) must be re-applied by the caller — the cells are fresh.
    pub fn setRows(self: *TableView, columns: []const Column, rows: []const []const []const u8) !void {
        const built = try buildRows(self.alloc, columns, rows);
        self.scratch = std.heap.ArenaAllocator.init(self.alloc); // abandon the old one (see above)
        self.perm = null;
        self.perm_rows = null;
        self.columns = columns;
        self.rows = rows;
        self.items = built.items;
        self.kids = built.kids;
        self.col_descs = built.col_descs;
        self.win.forget(); // the fresh rows are unarranged
        self.sem_full = true;
        self.sem_ri = null;
        self.sort_col = null;
        self.clampCursors();
        self.refreshItemState();
        self.control.invalidate(.measure);
    }

    /// The ONE display → data conversion: the record shown at display position `d` (identity with no
    /// active sort; `perm[d]` under one). Total over the table's rows; a `d` past the end maps through
    /// identity, which every caller range-checks against `rows.len` first.
    pub fn sortedRow(self: *const TableView, d: DisplayRow) DataRow {
        if (self.perm) |p| {
            if (d.index() < p.len) return p[d.index()];
        }
        return .at(d.index());
    }

    /// vtable-guarded cast from `*Control` — returns null if `c` is not a TableView. Used by the win32
    /// backend to route LVN_ITEMCHANGED back to the prism row cursor without unsafe pointer arithmetic.
    pub fn fromControl(c: *Control) ?*TableView {
        return core.downcast(TableView, c);
    }

    /// Set the row cursor to display position `row`. No-ops if out of range. Fires `.visual`
    /// invalidation only. The native ListView is the interaction authority; this keeps the prism cursor
    /// in sync with what the user selected in the native widget — the win32 backend's
    /// `onListItemChange` feeds it `nmlv.iItem`, the index into the ListView it itself populated from
    /// `widgetFn`'s display-ordered `table_rows` (01M2M0GMX), so `iItem` is a display position too.
    pub fn setRowCursor(self: *TableView, row: DisplayRow) void {
        if (row.index() >= self.rows.len) return;
        self.moveRow(row);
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
        // `rebuildPerm` re-places the rows (below); the cursor's data row is recomputed next.
        // 01M0F4DCZ: rebuildPerm changes which DATA row row_cursor now names (refreshCellFocus maps
        // through sortedRow) — recompute focus/selection at this edge too, not just at cursor-move,
        // or the accent cursor + semantic publish keep naming the pre-sort cell until the user moves.
        self.refreshItemState();
        self.control.invalidate(.visual);
    }

    /// Rebuild the sort permutation for the current sort_col / sort_asc, AND `perm_rows` (the rows
    /// reordered to match it — what `widgetFn` hands the native descriptor, 01M2M0GMX). Identity
    /// (`perm = perm_rows = null`) if sort_col is null, the table is empty, or either allocation fails
    /// (OOM falls back to unsorted, matching the pre-existing `perm`-only OOM behavior — no crash).
    fn rebuildPerm(self: *TableView) void {
        self.clearWindow(); // the display -> data mapping is about to change
        self.buildPerm();
        // Arrange is memoized, so nothing else would place the rows at the new display order before the next
        // scroll: cell buttons would keep empty rects (a click on a painted button missing it). Re-place them now.
        if (self.control.rect.h != 0) self.layoutRows(self.control.rect);
    }

    fn buildPerm(self: *TableView) void {
        const n = self.rows.len;
        if (n == 0) {
            self.perm = null;
            self.perm_rows = null;
            return;
        }
        const sc = self.sort_col orelse {
            self.perm = null;
            self.perm_rows = null;
            return;
        };
        // The previous sort's storage is dead (`clearWindow` above dropped the mapping): reclaim it.
        _ = self.scratch.reset(.retain_capacity);
        self.perm = null;
        self.perm_rows = null;
        const p = self.scratch.allocator().alloc(DataRow, n) catch return self.sortFailed();
        for (p, 0..) |*v, i| v.* = .at(i);
        const SortCtx = struct {
            asc: bool,
            col: usize,
            rows: []const []const []const u8,
            fn lt(ctx: @This(), a: DataRow, b: DataRow) bool {
                const ra = ctx.rows[a.index()];
                const rb = ctx.rows[b.index()];
                const ca: []const u8 = if (ctx.col < ra.len) ra[ctx.col] else "";
                const cb: []const u8 = if (ctx.col < rb.len) rb[ctx.col] else "";
                const ord = std.mem.order(u8, ca, cb);
                return if (ctx.asc) ord == .lt else ord == .gt;
            }
        };
        const ctx = SortCtx{ .asc = self.sort_asc, .col = sc, .rows = self.rows };
        std.sort.block(DataRow, p, ctx, SortCtx.lt);
        const pr = self.scratch.allocator().alloc([]const []const u8, n) catch return self.sortFailed();
        for (pr, p) |*row, ri| row.* = self.rows[ri.index()];
        self.perm = p;
        self.perm_rows = pr;
    }

    /// The sort could not be built (OOM): display falls back to data order, and the header must not claim a sort
    /// that is not applied.
    fn sortFailed(self: *TableView) void {
        self.perm = null;
        self.perm_rows = null;
        self.sort_col = null;
    }

    /// Sort-indicator glyph for a column header. Empty string if not the active sort column.
    fn sortIndicator(self: *const TableView, col_index: usize) []const u8 {
        if (self.sort_col != col_index) return "";
        return glyphs.set(if (self.sort_asc) .spin_up else .spin_down);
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
    fn cellButton(self: *const TableView, ri: DataRow, ci: usize) ?*Control {
        const r = ri.index();
        if (ci >= self.columns.len or r >= self.items.len) return null;
        const btns = self.columns[ci].buttons orelse return null;
        if (r >= btns.len) return null;
        return self.items[r].fields[ci];
    }

    /// The row-level `selected` bit lands on the record the cursor names: `items` is keyed by DATA row,
    /// so the cursor maps through `sortedRow` (01M0F4DCZ), as the cell-level `focused` bit below does.
    /// Only the row that lost the cursor and the row that gained it are rewritten (a whole sweep when the rows
    /// are fresh), and only their control-column cells.
    ///
    /// Render-independent cell-focus recompute (01M0DSSXS). `cell.focused` on a control-column cell used
    /// to be written INSIDE `renderFn`/`paintFn` ("every cell each render, so none goes stale") — correct
    /// only while render was the tree's first (and only) consumer. Semantic publish now fires from
    /// `App.on_input_settled`, BEFORE the render decision (Enix's `semantic-ui.md`'s decoupled-publish ruling), so
    /// a render-timed recompute is recomputed too LATE for that earlier consumer. `row_cursor`/`col_cursor`
    /// are the cursor's own edge, but they are not the ONLY thing that changes which cell is focused
    /// (01M0F4DCZ): the focused row is `sortedRow(row_cursor)`, so a sort-permutation rebuild changes
    /// which DATA row the SAME cursor values name — `clickHeader` calls this for exactly that reason.
    /// Recomputing HERE, at every edge that can move the named cell — cursor move OR perm rebuild — rather
    /// than once per render, makes the bit correct for every consumer regardless of which one runs first
    /// this wake (`focus-model.md`'s recompute-at-consumption ruling).
    fn refreshItemState(self: *TableView) void {
        const now: ?DataRow = if (self.row_cursor.index() < self.rows.len) self.sortedRow(self.row_cursor) else null;
        if (self.sem_full) {
            for (self.items, 0..) |*it, i| it.control.sem_state.selected = now == DataRow.at(i);
            for (0..self.items.len) |i| self.setRowFocus(DataRow.at(i), now);
            self.sem_full = false;
        } else {
            if (self.sem_ri) |old| if (old.index() < self.items.len and old != now) {
                self.items[old.index()].control.sem_state.selected = false;
            };
            if (now) |n| self.items[n.index()].control.sem_state.selected = true;
            if (self.sem_ri) |old| if (old != now) self.setRowFocus(old, now);
            self.setRowFocus(now, now);
        }
        self.sem_ri = now;
    }

    /// The cell focus of data row `ri`'s control-column cells, given the data row `focus` the cursor names.
    fn setRowFocus(self: *TableView, ri: ?DataRow, focus: ?DataRow) void {
        const r = ri orelse return;
        for (self.columns, 0..) |_, ci| {
            if (self.cellButton(r, ci)) |cell| cell.focused = focus == r and ci == self.col_cursor;
        }
    }

    /// A column-cursor move changes only the focused cell of the cursor's own row.
    fn refreshCellFocus(self: *TableView) void {
        const now: ?DataRow = if (self.row_cursor.index() < self.rows.len) self.sortedRow(self.row_cursor) else null;
        self.setRowFocus(now, now);
    }

    fn clampCursors(self: *TableView) void {
        const last = self.rows.len -| 1;
        const was_cursor = self.row_cursor.index();
        self.row_cursor = .at(@min(self.row_cursor.index(), last));
        self.col_cursor = if (self.columns.len == 0) 0 else @min(self.col_cursor, self.columns.len - 1);
        // The window never starts past `rows.len - viewport` (a wheel can leave it far down), and when the
        // clamp moved either, the next arrange re-follows the cursor (as `List.setItems` does) so the
        // cursor is not left off screen.
        const last_top = if (self.control.rect.h == 0) last else self.rows.len -| self.dataViewportRows();
        const clamped = DisplayRow.at(@min(self.win.top, last_top));
        if (clamped.index() != self.win.top or self.row_cursor.index() != was_cursor) self.win.follow = .{};
        self.win.top = clamped.index();
    }

    /// Data rows visible in the viewport, in the active layout unit. CELL mode: `rect.h - 1` (the header
    /// occupies one cell line). NATIVE pixel mode (geometry captured by `measureFn`): the inner field
    /// height (rect.h minus the frame inset on both sides) divided by the bevel-inclusive row height, less
    /// the header band — matching exactly how many data rows `paintFn`/`layoutNative` fit before breaking.
    /// At least 1 either way.
    fn dataViewportRows(self: *const TableView) usize {
        return self.geo.rowsFit(self.control.rect.h);
    }

    /// Adjust `scroll_top` so that `row_cursor` is within the data-row viewport (cursor-follow), serving
    /// BOTH layout units via `dataViewportRows`. If the control has not been arranged yet (rect.h = 0),
    /// defer to the next arrange pass to avoid premature scroll_top updates from key events fired before
    /// the first layout.
    fn scrollToCursor(self: *TableView) void {
        if (self.control.rect.h == 0) return; // not yet laid out — defer to arrangeFn
        self.win.followNow(self.row_cursor.index(), self.dataViewportRows());
        self.layoutRows(self.control.rect);
    }

    /// The arrange pass's follow: only when the cursor or the viewport changed since the last one. A wheel
    /// moves `scroll_top` without the cursor, and the layout that follows must leave it there.
    fn followIfChanged(self: *TableView) void {
        if (self.control.rect.h == 0) return;
        self.win.followIfChanged(self.row_cursor.index(), self.dataViewportRows());
    }

    /// The wheel scrolls the data rows (the header stays) in both looks, never the cursor.
    fn onWheel(c: *Control, ev: pointer.WheelEvent) bool {
        const self: *TableView = @fieldParentPtr("control", c);
        if (self.control.rect.h == 0) return false;
        const px: i32 = @intCast(self.geo.step());
        if (!self.win.wheel(ev, self.rows.len, self.dataViewportRows(), px)) return false;
        self.layoutRows(self.control.rect);
        self.control.invalidate(.visual);
        return true;
    }

    /// The ONE model step of a context request, for every projection: a right-clicked row is selected (as the OS
    /// ListView selects it), then the program's hook gets the record shown there. `row` null leaves the cursor
    /// alone and reports a null row. False, with nothing done, when no hook is set, so the request continues
    /// outward and the platform keeps its default.
    pub fn requestContext(self: *TableView, row: ?DisplayRow, x: u16, y: u16, source: core.ContextRequest.Source) bool {
        const hook = self.on_context orelse return false;
        var data: ?DataRow = null;
        if (row) |d| if (d.index() < self.rows.len) {
            if (d.index() != self.row_cursor.index()) self.moveRow(d);
            data = self.sortedRow(d);
        };
        hook(&self.control, data, x, y, source, self.control.ctx);
        return true;
    }

    /// The cell and pixel faces' `on_context_request`: a pointer request resolves the `RowItem` at or above
    /// `hit` (the header and the blank area below the rows hit the table itself: a null row); the keyboard
    /// asks about the cursor row, scrolled into view, anchored at the bottom-left of its shown rect.
    fn onContextRequest(c: *Control, req: core.ContextRequest) bool {
        const self: *TableView = @fieldParentPtr("control", c);
        if (self.on_context == null) return false;
        if (req.source == .keyboard) {
            if (self.rows.len == 0) return self.requestContext(null, req.x, req.y, req.source);
            self.scrollToCursor();
            const ri = self.sortedRow(self.row_cursor);
            const at = scroll_cursor.contextAnchor(core.shownRect(&self.items[ri.index()].control), req);
            return self.requestContext(self.row_cursor, at.x, at.y, req.source);
        }
        var n: ?*Control = req.hit;
        while (n) |k| : (n = k.parent) {
            if (k == &self.control) break;
            if (k.vtable != &RowItem.vtable) continue;
            const item: *RowItem = @fieldParentPtr("control", k);
            const base = @intFromPtr(self.items.ptr);
            const at = @intFromPtr(item);
            if (at < base or at >= base + self.items.len * @sizeOf(RowItem)) break;
            return self.requestContext(self.displayRow(.at((at - base) / @sizeOf(RowItem))), req.x, req.y, req.source);
        }
        return self.requestContext(null, req.x, req.y, req.source);
    }

    /// Click activation (`Control.VTable.activate_at`), reached by a click that hits no cell button: a click on the
    /// header band sorts by the column under it (`clickHeader`); a click on a data row selects it (the cursor moves
    /// there, as Up/Down would) in the cell and pixel looks alike. `x`/`y` are in the table's own space. A click
    /// that lands on neither (the frame, the blank area below the rows) is not taken.
    fn onPointer(c: *Control, x: u16, y: u16, _: core.CapSet) bool {
        const self: *TableView = @fieldParentPtr("control", c);
        const r = self.control.rect;
        if (r.h == 0 or y < r.y) return false;
        const rel: usize = y - r.y;
        if (rel < self.geo.lead()) { // the header band (or the native frame above it)
            if (rel < self.geo.inset) return false;
            const col = self.columnAt(x) orelse return false;
            self.clickHeader(col);
            return true;
        }
        const row = self.geo.rowAt(r, y, &self.win, self.dataViewportRows(), self.rows.len) orelse return false;
        self.moveRow(.at(row));
        return true;
    }

    /// The column under table-space `x` (the gutter after a column counts as that column), or null in the frame or
    /// past the last column.
    fn columnAt(self: *const TableView, x: u16) ?usize {
        const r = self.control.rect;
        const native = self.geo.native();
        const origin: usize = @as(usize, r.x) + self.geo.inset;
        if (x < origin) return null;
        const unit: usize = if (native) @max(self.nat_cw, 1) else 1;
        const rel = (x - origin) / unit; // in cells
        for (self.columns, 0..) |col, ci| {
            const start: usize = self.colStart(ci);
            if (rel >= start and rel < start + col.width + self.gutter) return ci;
        }
        return null;
    }

    /// The inverse of `sortedRow`: where the record `d` is shown (identity with no active sort).
    pub fn displayRow(self: *const TableView, d: DataRow) DisplayRow {
        if (self.perm) |p| {
            for (p, 0..) |v, i| if (v == d) return .at(i);
        }
        return .at(d.index());
    }

    /// The built-in copy text: the cursor row's cells in column order, TAB-joined (the row under the cursor
    /// under an active sort; a button column is an action, not data, and contributes no field).
    pub fn writeSelection(self: *const TableView, out: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.row_cursor.index() >= self.rows.len) return;
        const row = self.rows[self.sortedRow(self.row_cursor).index()];
        var first = true;
        for (self.columns, 0..) |col, i| {
            if (col.buttons != null or i >= row.len) continue;
            if (!first) try out.writeByte('\t');
            first = false;
            try copy_mod.writeCell(out, row[i]);
        }
    }

    /// What Ctrl+C does; also for a "Copy" menu row. null: `copy` is `.off`, or there was nothing to copy.
    pub fn copySelection(self: *TableView) ?core.clipboard.Result {
        return copy_mod.run(self, self.alloc);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *TableView = @fieldParentPtr("control", c);
        if (copy_mod.handleKey(self, self.alloc, ks)) return true; // before the empty early-out: see copy.zig
        if (self.rows.len == 0) return false;
        const at = self.row_cursor.index();
        if (scroll_cursor.stepRow(ks, at, self.rows.len, self.dataViewportRows())) |to| {
            if (to != at) self.moveRow(.at(to));
            return true;
        }
        switch (ks) {
            .text => |cp| switch (cp) {
                'h' => return self.cursorLeft(),
                'l' => return self.cursorRight(),
                's' => { // Sort — toggle sort on the active column cursor
                    self.clickHeader(self.col_cursor);
                    return true;
                },
                else => return false,
            },
            .chord => |ch| switch (ch.key) {
                .arrow_left => return self.cursorLeft(),
                .arrow_right => return self.cursorRight(),
                .enter => { // Enter — activate the focused cell's action (only a CONTROL/button cell has one)
                    // The cursor maps through `sortedRow` exactly as `refreshCellFocus` does when it lights
                    // that same cell, so the LIT cell and the FIRED cell are one record under an active sort
                    // (01M28J533; the types make skipping the mapping a compile error).
                    if (self.cellButton(self.sortedRow(self.row_cursor), self.col_cursor)) |cell| {
                        return cell.keystroke(ks); // → Button.onKeystroke → cap-checked .invoke
                    }
                    return false;
                },
                else => return false,
            },
        }
    }

    /// Previous column.
    fn cursorLeft(self: *TableView) bool {
        if (self.col_cursor > 0) {
            self.col_cursor -= 1;
            self.refreshCellFocus(); // 01M0DSSXS: recompute at the cursor-move edge, not at render
            self.control.invalidate(.visual);
        }
        return true;
    }

    /// Next column.
    fn cursorRight(self: *TableView) bool {
        if (self.col_cursor + 1 < self.columns.len) {
            self.col_cursor += 1;
            self.refreshCellFocus(); // 01M0DSSXS: recompute at the cursor-move edge, not at render
            self.control.invalidate(.visual);
        }
        return true;
    }

    fn moveRow(self: *TableView, to: DisplayRow) void {
        self.row_cursor = to;
        self.scrollToCursor();
        self.refreshItemState();
        self.control.invalidate(.visual); // row-selection move is paint-only
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *TableView = @fieldParentPtr("control", c);
        const w_cells = self.totalWidth();
        const lines: usize = 1 + self.rows.len; // header + one row per data row
        const lines_u16: u16 = @intCast(@min(lines, std.math.maxInt(u16)));
        if (ctx.pixel) |m| {
            // NATIVE pixel measure: capture the geometry the paint draws with so arrange can match it.
            // Row height is bevel-inclusive (a beveled cell button needs more than the bare glyph line, or
            // it's a sliver and adjacent rows overlap — the metal bug). Width = whole-grid cells × cell
            // advance + the frame inset; height = the frame inset + a bevel-inclusive row per line.
            const cw = ctx.textWidth("M"); // one fixed-cell advance in px (proportional fonts: a typical em)
            const pad = m.fieldInset();
            const row_h = ctx.nativeControlH(avail.h); // line_height + 2×(bevel_width + control_pad), 0 if avail.h==0
            self.nat_cw = cw;
            self.geo = if (row_h == 0) .{ .header = 1 } else .{ .pitch = row_h, .inset = pad, .header = row_h };
            if (row_h == 0) return .{ .w = 0, .h = 0 };
            const w_px: u32 = @as(u32, w_cells) *| cw +| 2 *| @as(u32, pad);
            const h_px: u32 = 2 *| @as(u32, pad) +| @as(u32, row_h) *| @as(u32, lines_u16);
            return .{
                .w = @intCast(@min(@min(w_px, avail.w), std.math.maxInt(u16))),
                .h = @intCast(@min(@min(h_px, avail.h), std.math.maxInt(u16))),
            };
        }
        // CELL measure (legacy, unchanged): one cell row per line. Clear nat_* so arrange takes the cell branch.
        self.geo = .{ .header = 1 };
        self.nat_cw = 0;
        const h = ctx.line_height *| lines_u16;
        return .{ .w = @min(w_cells, avail.w), .h = @min(h, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *TableView = @fieldParentPtr("control", c);
        self.followIfChanged(); // re-sync scroll offset to a changed cursor or rect height
        self.layoutRows(final);
    }

    /// Arrange the visible window of data rows and give every other row an EMPTY rect. Re-run on every arrange
    /// AND whenever `scroll_top` moves between arranges (wheel, cursor-follow) and before a sort reorders the
    /// display (`clearWindow`), so a row scrolled out never keeps a stale rect that wins hit-test (later in
    /// the child list) over the row now shown there. Only the old and new windows are touched (O(window)).
    /// `di` is a DISPLAY index and `ri = sortedRow(di)` the data row shown there, the mapping `renderFn` and
    /// `paintFn` draw with (01M28J533: placing by data order put a click on the wrong record's cell button).
    fn layoutRows(self: *TableView, final: Rect) void {
        const lo = @min(self.win.top, self.items.len);
        const hi = if (self.geo.native()) self.layoutNative(final, lo) else self.layoutCell(final, lo);
        self.win.relayout(lo, hi, self, arrangeDisplayEmpty);
    }

    fn arrangeDisplayEmpty(self: *TableView, d: usize) void {
        if (d < self.items.len) self.arrangeRowEmpty(self.sortedRow(.at(d)));
    }

    /// Empty the old window's rects BEFORE the display order changes (the mapping `layoutRows` clears with
    /// is the current `sortedRow`), and forget the window so the next arrange lays out from scratch.
    fn clearWindow(self: *TableView) void {
        var d = self.win.lo;
        while (d < self.win.hi and d < self.items.len) : (d += 1) self.arrangeRowEmpty(self.sortedRow(.at(d)));
        self.win.forget();
    }

    fn arrangeRowEmpty(self: *TableView, ri: DataRow) void {
        const empty = Rect{ .x = self.control.rect.x, .y = self.control.rect.y, .w = 0, .h = 0 };
        self.items[ri.index()].control.arrange(empty);
        for (self.columns, 0..) |_, ci| {
            if (self.cellButton(ri, ci)) |cell| cell.arrange(empty);
        }
    }

    /// CELL layout: data rows start one line below the header, each listitem spans the table width on its
    /// row, control-column cell buttons sit in their column sub-rect (text cells keep a zero rect). Returns
    /// the end of the arranged display window.
    fn layoutCell(self: *TableView, final: Rect, lo: usize) usize {
        var y = final.y +| 1; // header occupies final.y
        const bottom = final.y +| final.h;
        var di = lo;
        while (di < self.items.len) : (di += 1) {
            if (y >= bottom) break;
            const ri = self.sortedRow(.at(di));
            self.items[ri.index()].control.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = 1 });
            for (self.columns, 0..) |col, ci| {
                if (self.cellButton(ri, ci)) |cell| {
                    const cx = final.x +| self.colStart(ci);
                    cell.arrange(.{ .x = cx, .y = y, .w = col.width, .h = 1 });
                }
            }
            y +|= 1;
        }
        return di;
    }

    /// NATIVE pixel layout: each RowItem + control-column cell button at the SAME pixel rect the native
    /// `paintFn` draws it, so a click on a painted button hit-tests onto it (the arranged-rect ==
    /// painted-rect invariant; the metal "buttons don't activate" bug). Header band at `final.y + pad`, then
    /// display row `di` (>= scroll_top) at `hdr_y + (di - scroll_top + 1)*row_h`, columns at
    /// `x0 + colStart(ci)*cw`. Returns the end of the arranged display window.
    fn layoutNative(self: *TableView, final: Rect, lo: usize) usize {
        const u16max = std.math.maxInt(u16);
        const pad: u32 = self.geo.inset;
        const cw: u32 = self.nat_cw;
        const x0: u32 = @as(u32, final.x) + pad;
        const inner_right: u32 = @as(u32, final.x) +| @as(u32, final.w) -| pad;
        var di: usize = lo;
        while (di < self.items.len) : (di += 1) {
            const band = self.geo.rowRect(final, di - lo) orelse break; // past the field bottom (paint breaks identically)
            const ri = self.sortedRow(.at(di));
            // The RowItem spans the full grid width on its pixel row (so hitTest descends into its cells).
            self.items[ri.index()].control.arrange(.{ .x = final.x, .y = band.y, .w = final.w, .h = band.h });
            for (self.columns, 0..) |col, ci| {
                if (self.cellButton(ri, ci)) |cell| {
                    const cx: u32 = x0 + @as(u32, self.colStart(ci)) *| cw;
                    if (cx >= inner_right) break;
                    const bw: u32 = @min(@as(u32, col.width) *| cw, inner_right - cx);
                    cell.arrange(.{
                        .x = @intCast(@min(cx, u16max)),
                        .y = band.y,
                        .w = @intCast(@min(bw, u16max)),
                        .h = band.h,
                    });
                }
            }
        }
        return di;
    }

    /// The style of the data cell (`row`, column `ci`): row over column over the table's own, in that fixed order.
    fn cellStyle(self: *const TableView, row: DataRow, ci: usize) core.Style {
        const col = if (ci < self.columns.len) self.columns[ci].style else core.Style{};
        const under = col.over(self.control.style);
        const f = self.row_style orelse return under;
        return f(self, row, self.control.ctx).over(under);
    }

    /// The style of the data cell at display row `d`, column `ci`, for a host that colours a native list itself (win32's `NM_CUSTOMDRAW`):
    /// `cellStyle` of the record shown there.
    pub fn nativeCellStyle(self: *const TableView, d: DisplayRow, ci: usize) core.Style {
        return self.cellStyle(self.sortedRow(d), ci);
    }

    /// Whether any row or column carries a style of its own (so a native list needs its per-item colour callbacks at all).
    pub fn hasPartStyles(self: *const TableView) bool {
        if (self.row_style != null) return true;
        for (self.columns) |col| if (!col.style.isUnset()) return true;
        return false;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TableView = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const hdr_theme = self.header_style.themed(s.theme);
        const hdr_ink: Color = self.header_style.fg orelse hdr_theme.accent;
        const accent = hdr_theme.accent;
        // The grid's focus cue: a FOCUSED table fills the cursor row with the accent (bg ink over it); an
        // unfocused one keeps the selection visible as accent ink only (01M8Y11TZ). The conjunction, not the
        // raw bit, so a backgrounded window drops the cue (focus-model.md).
        const end = r.x +| r.w;
        const bottom = r.y +| r.h;
        // header row (accent) — always rendered regardless of scroll position.
        for (self.columns, 0..) |col, ci| {
            const cx = r.x +| self.colStart(ci);
            if (cx >= end) break;
            const cend = @min(end, cx +| col.width);
            const after_title = render.drawText(s, cx, r.y, cend, col.title, hdr_ink);
            const ind = self.sortIndicator(ci);
            if (ind.len > 0) _ = render.drawText(s, after_title, r.y, cend, ind, hdr_ink);
        }
        if (self.header_style.bg) |bg| s.fillDefaultBg(.{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, bg);
        // data rows — virtualization: exactly `[win.top, win.top + viewport)`. Row di maps to screen
        // y = r.y + 1 + (di - win.top); the header occupies r.y.
        if (r.h < 2) return; // no room for data rows (only the header fits or less)
        const data_vh = @as(usize, r.h - 1); // visible data rows
        const top = @min(self.win.top, self.rows.len);
        const stop = @min(top +| data_vh, self.rows.len);
        for (top..stop) |di| {
            const rel = di - top; // 0-based row within the data viewport
            if (rel >= data_vh) break; // past the bottom
            const y = r.y +| 1 +| @as(u16, @intCast(@min(rel, std.math.maxInt(u16))));
            if (y >= bottom) break;
            const d = DisplayRow.at(di);
            const ri = self.sortedRow(d);
            const row = self.rows[ri.index()];
            const cue = c.rowCue(d == self.row_cursor, s.host_focused);
            for (self.columns, 0..) |col, ci| {
                const st = self.cellStyle(ri, ci);
                const cell_theme = st.themed(s.theme);
                const row_col: Color = if (cue == .plain) cell_theme.fg else accent; // the focused cell span is recoloured below
                const cx = r.x +| self.colStart(ci);
                if (cx >= end) break;
                // A CONTROL-column cell renders the embedded Button's own cell chrome ("[ label ]",
                // clipped to its arranged column rect), not text. A control cell carries no row-text to
                // ink with `row_col`, so the row/cell cursor would be INVISIBLE (the metal bug: a
                // TableView whose every column is a button gave no selection feedback). Drive the grid
                // cursor through the Button's own focus cue: the focused cell (cursor row + cursor column)
                // inks its label in `accent` via `sem_state.focused` (button.zig). `cell.focused` is set by
                // `refreshCellFocus` at cursor-move (01M0DSSXS) — render-independent, so a semantic publish
                // firing before this render still sees the current cursor's cell — never written here.
                if (self.cellButton(ri, ci)) |cell| {
                    cell.renderAs(s, st);
                    continue;
                }
                const cend = @min(end, cx +| col.width);
                const text: []const u8 = if (ci < row.len) row[ci] else "";
                _ = render.drawText(s, cx, y, cend, text, row_col);
                if (st.bg) |bg| s.fillDefaultBg(.{ .x = cx, .y = y, .w = cend - cx, .h = 1 }, bg);
                if (cue == .selected_focused) render.tintSpan(s, cx, @min(end, cx +| col.width +| self.gutter), y, cell_theme.bg, accent);
            }
        }
    }

    fn childrenFn(c: *Control) []const *Control {
        const self: *const TableView = @fieldParentPtr("control", c);
        return self.kids; // one listitem per data row (the header is chrome, not a semantic item)
    }

    /// Pixel-paint vtable body (rendering Projection 2 — the native SysListView32 report-mode grid).
    /// DEFINING feature: a SUNKEN grid frame around a RAISED header row of column titles, then data rows
    /// below — the selected (cursor) row inked as an accent highlight. Optional 1px column dividers in the
    /// border token. Each row's text is drawn here (the pixel backend's `paintControl` is flat — it does
    /// not recurse into the row children). Falls back (no-op) when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const TableView = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const hdr_theme = self.header_style.themed(theme);
        const accent_fg = if (self.header_style.fg != null) painter.ink(&hdr_theme, .fg) else painter.ink(theme, .accent);
        // Focused: the cursor row is an accent-filled band. Unfocused: the selection stays visible as accent
        // ink over the plain bg, no fill (01M8Y11TZ).
        const divider = painter.ink(theme, .border);

        // The geometry layout captured (`measureFn`), so a painted cell sits where its button was arranged: with an
        // atlas layout context `textWidth("M")` is not the painter font's cell width. The painter's own metrics
        // only when the table was never measured in the pixel look.
        const measured = self.geo.native();
        const lh = @as(u32, painter.ps.metrics.line_height);
        const cw: u32 = if (measured) self.nat_cw else @as(u32, painter.ps.metrics.cellW());
        const pad: u32 = if (measured) self.geo.inset else @as(u32, m.fieldInset());
        // Bevel-INCLUSIVE row height: a beveled cell button (or a highlight band) needs more than the bare
        // glyph line, or it's a sliver and adjacent rows overlap (the metal bug). Matches the native measure
        // (`LayoutContext.nativeControlH` = line_height + 2×(bevel_width + control_pad)) so arrange/paint agree.
        const row_h: u32 = if (measured) self.geo.pitch else lh + 2 * pad;
        const geo: scroll_cursor.RowStack = if (measured) self.geo else .{ .pitch = @intCast(row_h), .inset = @intCast(pad), .header = @intCast(row_h) };
        const tdy = pixel_surface.centerOffset(row_h, lh); // vertical inset to centre the glyph line in the taller row

        // 1) The recessed grid field fill + the SUNKEN frame (the LISTVIEW border); `inner` is the grid content rect.
        const inner = painter.sunkenField(r, theme, m, c.style.elevationOr(.recessed));
        const bevel = painter.bevelPairPx(theme, .raised); // lit/dark reused for the RAISED header bevel
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow

        const x0 = inner.x;
        const inner_right = inner.x +| inner.w;
        const inner_bottom = inner.y +| inner.h;

        // 2) The RAISED header row across the top: a button-faced strip carrying the column titles.
        const hdr_y = inner.y;
        if (hdr_y +| row_h <= inner_bottom) {
            const hdr = PixelRect{ .x = x0, .y = hdr_y, .w = inner_right -| x0, .h = row_h };
            const hdr_face = if (self.header_style.bg != null) painter.fill(&hdr_theme, .bg) else painter.fill(theme, .border);
            painter.fillRect(hdr, hdr_face);
            painter.bevelFrame(hdr, lit_c, dark_c, m.bevel_width);
            for (self.columns, 0..) |col, ci| {
                const cx = x0 +| @as(u32, self.colStart(ci)) *| cw;
                if (cx >= inner_right) break;
                painter.drawText(cx, hdr_y +| tdy, col.title, accent_fg, hdr_face);
            }
        }

        // 3) Data rows below the header, one bevel-inclusive row height apart. VIRTUALIZED: the visible
        //    window starts at `scroll_top` (cursor-follow keeps row_cursor inside it — synced in arrange).
        //    The selected (cursor) row gets an accent-filled highlight; the focused cell (cursor row ×
        //    cursor column) gets its Button focus cue. Others ink fg over bg. Optional 1px column dividers.
        const top = @min(self.win.top, self.rows.len);
        const stop = @min(self.rows.len, top +| self.dataViewportRows());
        var di: usize = top;
        while (di < stop) : (di += 1) {
            const band = geo.rowRect(scroll_cursor.rectOf(r), di - top) orelse break;
            const ty: u32 = band.y;
            const d = DisplayRow.at(di);
            const ri = self.sortedRow(d);
            const row = self.rows[ri.index()];
            const cue = c.rowCue(d == self.row_cursor, painter.ps.host_focused);
            const row_band = PixelRect{ .x = x0, .y = ty, .w = inner_right -| x0, .h = row_h };
            painter.rowBand(theme, row_band, cue);
            for (self.columns, 0..) |col, ci| {
                const cx = x0 +| @as(u32, self.colStart(ci)) *| cw;
                if (cx >= inner_right) break;
                // A CONTROL-column cell reuses the embedded Button's OWN native paint (NO new paint
                // mechanism): compute the cell's PIXEL rect in the grid and dispatch Button.paint into it.
                if (self.cellButton(ri, ci)) |cell| {
                    // Native cursor feedback (mirrors renderFn): the focused cell inks its label in accent
                    // via the Button's `sem_state.focused` cue — otherwise an all-button grid shows NO
                    // visible cursor in native (the highlight only inks TEXT cells). `cell.focused` is set
                    // by `refreshCellFocus` at cursor-move (01M0DSSXS), never written here — see renderFn's
                    // twin comment.
                    const bw = @min(@as(u32, col.width) *| cw, inner_right -| cx);
                    const cell_rect = Rect{
                        .x = @intCast(@min(cx, std.math.maxInt(u16))),
                        .y = @intCast(@min(ty, std.math.maxInt(u16))),
                        .w = @intCast(@min(bw, std.math.maxInt(u16))),
                        .h = @intCast(@min(row_h, std.math.maxInt(u16))),
                    };
                    cell.paintAs(painter_opaque, cell_rect, theme, self.cellStyle(ri, ci));
                    continue;
                }
                // 1px divider just before this column (skip the first).
                if (ci > 0) painter.fillRect(.{ .x = cx -| 1, .y = ty, .w = 1, .h = row_h }, divider);
                const text: []const u8 = if (ci < row.len) row[ci] else "";
                const st = self.cellStyle(ri, ci);
                const cell_theme = st.themed(theme);
                if (cue != .selected_focused and st.bg != null) {
                    const cw_px = @min(@as(u32, col.width) *| cw, inner_right -| cx);
                    painter.fillRect(.{ .x = cx, .y = ty, .w = cw_px, .h = row_h }, painter.fill(&cell_theme, .bg));
                }
                painter.rowText(&cell_theme, cx, ty +| tdy, text, cue);
            }
        }
    }
};

/// A state-only `.listitem` peer Control for one data row — it carries the row's name + selected state
/// for the semantic projection; the TableView paints the row, so this control renders nothing.
///
/// SEMANTIC FACE (`.field` projection): exposes one `.field` child per column via `fields` — a slice of
/// `*Control` pointing into arena-allocated `FieldLeaf` items built in `TableView.init`. Each `FieldLeaf` (kind `.edit`)
/// carries `role = .field, name = column.title` and `widget().text = cell_text`, so an a11y/agent consumer
/// reading the semantic tree sees per-cell labelled fields, not just a named row blob.
pub const RowItem = struct {
    control: Control,
    /// Per-cell `.field` children (arena-allocated, parallel to `TableView.columns`). Set by `TableView.init`.
    fields: []*Control,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = core.noopArrange, .render = renderFn, .children = childrenFn };

    fn init(name: []const u8, field_kids: []*Control) RowItem {
        return .{
            .control = .{ .vtable = &vtable, .role = .listitem, .name = name },
            .fields = field_kids,
        };
    }
    fn measureFn(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{ .w = 0, .h = 1 };
    }
    fn renderFn(_: *const Control, _: *Surface) void {}
    fn childrenFn(c: *Control) []const *Control {
        const self: *const RowItem = @fieldParentPtr("control", c);
        return self.fields;
    }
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
    try testing.expectEqual(DisplayRow.at(0), tbl.row_cursor);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row 1
    try testing.expectEqual(DisplayRow.at(1), tbl.row_cursor);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row 2
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down at last: clamped
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_up)); // Up → row 1
    try testing.expectEqual(DisplayRow.at(1), tbl.row_cursor);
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
    _ = tbl.control.keystroke(Keystroke.key(.arrow_left)); // Left at col 0: clamped
    try testing.expectEqual(@as(usize, 0), tbl.col_cursor);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // Right → 1
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // Right → 2
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // Right at last: clamped
    try testing.expectEqual(@as(usize, 2), tbl.col_cursor);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_left)); // Left → 1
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
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row 1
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
    try testing.expect(!tbl.control.keystroke(Keystroke.key(.arrow_down))); // no rows ⇒ a key is not consumed
}

test "TableView: maps to WidgetKind.table with a column schema + data rows descriptor" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{ "a.txt", "12" }, &.{ "b.zig", "340" } };
    var tbl = try TableView.init(a, &sample_cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row 1 selected
    const wgt = tbl.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.table, wgt.kind());
    try testing.expectEqual(@as(usize, 2), wgt.payload.table.columns.len);
    try testing.expectEqualStrings("Name", wgt.payload.table.columns[0].title);
    try testing.expectEqual(@as(u16, 6), wgt.payload.table.columns[0].width);
    try testing.expectEqual(@as(usize, 2), wgt.payload.table.rows.len);
    try testing.expectEqualStrings("a.txt", wgt.payload.table.rows[0][0]);
    try testing.expectEqual(@as(?usize, 1), wgt.payload.table.selected); // the row cursor rides `selected`
}

test "TableView: an empty table reports NO native selection (null), not row 0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const none = [_][]const []const u8{};
    var tbl = try TableView.init(arena.allocator(), &sample_cols, &none);
    try testing.expectEqual(@as(?usize, null), tbl.control.nativeWidget().?.payload.table.selected);
}

test "TableView: widgetFn hands the native descriptor rows in DISPLAY order under an active sort, not data order" {
    // Before the fix, widgetFn handed the native backend `self.rows` UNPERMUTED while `selected` stayed a
    // DISPLAY index — under an active sort the SysListView32 would show data order (charlie, alice, bob)
    // while the cell renderer painted sorted order (alice, bob, charlie), and `selected` named a different
    // row in each. This asserts the INCLUDE side: `table_rows` must reorder to match the sort. The sibling
    // test above ("maps to WidgetKind.table...") is the paired EXCLUDE side — no active sort, so
    // `table_rows` stays untouched (identity == `rows`), which this test's fixture alone can't distinguish
    // from a permute-always bug.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Score", .width = 5 } };
    const rows = [_][]const []const u8{
        &.{ "charlie", "30" },
        &.{ "alice", "10" },
        &.{ "bob", "20" },
    };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.clickHeader(0); // ascending sort on Name → display order: alice, bob, charlie
    const wgt = tbl.control.nativeWidget().?;
    try testing.expectEqual(@as(usize, 3), wgt.payload.table.rows.len);
    try testing.expectEqualStrings("alice", wgt.payload.table.rows[0][0]);
    try testing.expectEqualStrings("bob", wgt.payload.table.rows[1][0]);
    try testing.expectEqualStrings("charlie", wgt.payload.table.rows[2][0]);
    // `selected` is still a display index (row_cursor never moved off its default 0), and it now names
    // the SAME row the cell renderer paints at display 0: `wgt.payload.table.rows[wgt.payload.table.selected]` must agree with
    // `tbl.rows[tbl.sortedRow(tbl.row_cursor).index()]` — the cell/pixel side's own row lookup.
    try testing.expectEqual(@as(usize, 0), wgt.payload.table.selected);
    try testing.expectEqualStrings(tbl.rows[tbl.sortedRow(tbl.row_cursor).index()][0], wgt.payload.table.rows[wgt.payload.table.selected.?][0]);
    // Move the cursor to display row 1 ("bob") and re-derive the descriptor — the agreement must hold
    // there too, not just at the default cursor position.
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row_cursor 1 (display)
    const wgt2 = tbl.control.nativeWidget().?;
    try testing.expectEqual(@as(usize, 1), wgt2.payload.table.selected);
    try testing.expectEqualStrings("bob", wgt2.payload.table.rows[wgt2.payload.table.selected.?][0]);
    try testing.expectEqualStrings(tbl.rows[tbl.sortedRow(tbl.row_cursor).index()][0], wgt2.payload.table.rows[wgt2.payload.table.selected.?][0]);
}

// ── sort tests ──────────────────────────────────────────────────────────────────────────────────

test "TableView: DisplayRow → DataRow names ONE record on every path, under a sort where the two spaces differ at every row" {
    // The fixture's premise is asserted, not assumed: an ascending sort of (charlie, alice, bob) moves
    // EVERY row (display 0/1/2 ↔ data 1/2/0), so a path that skipped `sortedRow` — or a `sortedRow`
    // that ignored `perm` — reads a different record at every cursor position, never by coincidence.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{.{ .title = "Name", .width = 8 }};
    const rows = [_][]const []const u8{ &.{"charlie"}, &.{"alice"}, &.{"bob"} };
    var tbl = try TableView.init(a, &cols, &rows);

    // Unsorted: identity, so the two spaces coincide — the paired baseline the sorted half must break.
    for (0..rows.len) |i| try testing.expectEqual(DataRow.at(i), tbl.sortedRow(.at(i)));

    tbl.clickHeader(0); // ascending → display: alice, bob, charlie
    const want = [_][]const u8{ "alice", "bob", "charlie" };
    var seen: [rows.len]bool = @splat(false);
    for (0..rows.len) |i| {
        const d = DisplayRow.at(i);
        const ri = tbl.sortedRow(d);
        try testing.expect(ri.index() != d.index()); // the premise: this row MOVED
        try testing.expect(!seen[ri.index()]); // a bijection: no record shown twice…
        seen[ri.index()] = true;
        try testing.expectEqualStrings(want[i], tbl.rows[ri.index()][0]); // the cell/pixel path's record

        // The cursor path: setRowCursor takes the display position; the native descriptor reports it
        // back unchanged, and its row there is the SAME record the cell path paints.
        tbl.setRowCursor(d);
        const wgt = tbl.control.nativeWidget().?;
        try testing.expectEqual(d.index(), wgt.payload.table.selected);
        try testing.expectEqualStrings(want[i], wgt.payload.table.rows[wgt.payload.table.selected.?][0]);
        // The semantic path: `items` is keyed by DATA row, and exactly that record carries `selected`.
        for (tbl.items, 0..) |it, k| try testing.expectEqual(k == ri.index(), it.control.sem_state.selected);
    }
    for (seen) |s| try testing.expect(s); // …and none dropped
}

test "TableView: clickHeader sorts ascending on first click; descending on second; switches column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Score", .width = 5 } };
    const rows = [_][]const []const u8{
        &.{ "charlie", "30" },
        &.{ "alice", "10" },
        &.{ "bob", "20" },
    };
    var tbl = try TableView.init(a, &cols, &rows);
    // no sort by default: display order = data order
    try testing.expect(tbl.sort_col == null);
    try testing.expectEqual(DataRow.at(0), tbl.sortedRow(.at(0))); // identity
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(1)));
    try testing.expectEqual(DataRow.at(2), tbl.sortedRow(.at(2)));

    // click col 0 → ascending sort on "Name"
    tbl.clickHeader(0);
    try testing.expectEqual(@as(usize, 0), tbl.sort_col.?);
    try testing.expect(tbl.sort_asc);
    // alice(1) < bob(2) < charlie(0)
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(0))); // alice
    try testing.expectEqual(DataRow.at(2), tbl.sortedRow(.at(1))); // bob
    try testing.expectEqual(DataRow.at(0), tbl.sortedRow(.at(2))); // charlie

    // click col 0 again → descending
    tbl.clickHeader(0);
    try testing.expect(!tbl.sort_asc);
    try testing.expectEqual(DataRow.at(0), tbl.sortedRow(.at(0))); // charlie
    try testing.expectEqual(DataRow.at(2), tbl.sortedRow(.at(1))); // bob
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(2))); // alice

    // switch to col 1 → ascending sort on "Score"
    tbl.clickHeader(1);
    try testing.expectEqual(@as(usize, 1), tbl.sort_col.?);
    try testing.expect(tbl.sort_asc);
    // lexicographic: "10"(1) < "20"(2) < "30"(0)
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(0))); // "10" alice
    try testing.expectEqual(DataRow.at(2), tbl.sortedRow(.at(1))); // "20" bob
    try testing.expectEqual(DataRow.at(0), tbl.sortedRow(.at(2))); // "30" charlie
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
    _ = tbl.control.keystroke(Keystroke.char('s'));
    try testing.expectEqual(@as(usize, 0), tbl.sort_col.?);
    try testing.expect(tbl.sort_asc);
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(0))); // "a" < "z"
    try testing.expectEqual(DataRow.at(0), tbl.sortedRow(.at(1)));
}

test "TableView: sort indicator renders in the active header (ascii7 tier)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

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
    try testing.expectEqualStrings("a", tbl.rows[tbl.sortedRow(.at(0)).index()][0]);
    try testing.expectEqualStrings("b", tbl.rows[tbl.sortedRow(.at(1)).index()][0]);
    try testing.expectEqualStrings("c", tbl.rows[tbl.sortedRow(.at(2)).index()][0]);
}

test "TableView cell render: focus cue — focused vs unfocused differ on the cursor row ONLY; an unfocused selection still shows (01M8Y11TZ)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // cursor → data row 1 (screen y = 2)
    _ = tbl.control.measure(.{ .w = 11, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 11, .h = 4 });
    var on = try Surface.init(testing.allocator, 11, 4);
    defer on.deinit(testing.allocator);
    var off = try Surface.init(testing.allocator, 11, 4);
    defer off.deinit(testing.allocator);
    tbl.control.focused = true;
    tbl.control.render(&on);
    tbl.control.focused = false;
    tbl.control.render(&off);
    const theme = on.theme;
    var y: u16 = 0;
    while (y < 4) : (y += 1) {
        var x: u16 = 0;
        while (x < 11) : (x += 1) {
            const same = std.meta.eql(on.at(x, y), off.at(x, y));
            if (y == 2) {
                try testing.expect(!same); // the cursor row differs…
            } else try testing.expect(same); // …and only it
        }
    }
    // Focused: accent fill with the bg ink over it. Unfocused: accent ink on the default bg — still selected.
    try testing.expectEqual(theme.color(.accent), on.at(0, 2).bg);
    try testing.expectEqual(theme.color(.bg), on.at(0, 2).fg);
    try testing.expectEqual(theme.color(.accent), off.at(0, 2).fg);
    try testing.expectEqual(core.Color.default, off.at(0, 2).bg);
}

test "TableView cell projection: the focused selected row presents its accent FILL as a background SGR, not just ink (01M9422ZT)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // cursor -> data row 1 (screen y = 2)
    _ = tbl.control.measure(.{ .w = 11, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 11, .h = 4 });
    var back = try Surface.init(testing.allocator, 11, 4);
    defer back.deinit(testing.allocator);
    tbl.control.focused = true;
    tbl.control.render(&back);
    var blank = try Surface.init(testing.allocator, back.w, back.h);
    defer blank.deinit(testing.allocator);
    var out = render.AnsiBuf{};
    try testing.expect(try render.diffToAnsi(&blank, &back, &out));
    const theme = back.theme;
    const ink = theme.color(.bg);
    const fill = theme.color(.accent);
    try testing.expect(ink != fill and fill != .default and ink != .default); // else the bytes below prove nothing
    // The row's first cell: cursor move, then fg = the bg token, bg = the accent token, then the glyph.
    const want = [_]u8{ 0x1b, '[', '3', '0' + (@backingInt(ink) - 1), 'm', 0x1b, '[', '4', '0' + (@backingInt(fill) - 1), 'm', "beta"[0] };
    const move = "\x1b[3;1H";
    const at = std.mem.find(u8, out.slice(), move) orelse return error.TestUnexpectedResult;
    try testing.expect(std.mem.startsWith(u8, out.slice()[at + move.len ..], &want));
}

test "TableView: clickHeader recomputes cell focus + row selected for the cursor's NEW data row" {
    // Regression from the 01M0DSSXS relocation: clickHeader rebuilds the sort permutation but (pre-fix)
    // never recomputes focus/selection, so a sort left both cues naming the PRE-sort data row until the
    // user next moved the cursor. row_cursor never changes value here (stays 0) — only the mapping
    // `sortedRow(row_cursor)` reads changes, because `rebuildPerm` just ran. Revert the
    // `self.refreshItemState()` call added to `clickHeader` (right after `self.rebuildPerm()`) and this
    // fails: both assertions below still see data row 0 ("charlie") lit instead of data row 1 ("alice").
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{.{ .title = "Name", .width = 8, .buttons = &btns }};
    const rows = [_][]const []const u8{ &.{"charlie"}, &.{"alice"}, &.{"bob"} };
    var tbl = try TableView.init(a, &cols, &rows);
    // row_cursor is 0 (default); ascending sort puts "alice" (data row 1) first, so sortedRow(0) == 1.
    tbl.clickHeader(0);
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(0)));
    try testing.expectEqual(DisplayRow.at(0), tbl.row_cursor); // the cursor value itself never moved

    // Cell focus (finding 1's headline symptom) must follow the NEW mapping, not the pre-sort data row.
    try testing.expect(tbl.cellButton(.at(1), 0).?.focused);
    try testing.expect(!tbl.cellButton(.at(0), 0).?.focused);
    try testing.expect(!tbl.cellButton(.at(2), 0).?.focused);

    // Row-level `selected` must name the SAME data row as the cell focus above.
    const kids = tbl.control.vtable.children(&tbl.control);
    try testing.expect(kids[1].sem_state.selected);
    try testing.expect(!kids[0].sem_state.selected);
    try testing.expect(!kids[2].sem_state.selected);
}

test "TableView: refreshItemState maps `selected` through sortedRow, not raw row_cursor, under an active sort" {
    // Pre-existing, adjacent bug: refreshItemState compared `i == self.row_cursor` where `i` is a DATA
    // row index but `row_cursor` is a DISPLAY index (renderFn compares `di == row_cursor`; refreshCellFocus
    // already maps correctly via sortedRow). With an active sort those indices diverge, so the row-level
    // `selected` bit landed on the wrong item even though the cell-level `focused` bit was right. The raw
    // compare no longer compiles (`DisplayRow` vs `DataRow`); the runtime revert is an explicit
    // `DataRow.at(row_cursor.index())` in `refreshItemState`, and this then fails: it marks data row 2
    // ("bob") selected instead of data row 0 ("charlie").
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{.{ .title = "Name", .width = 8 }};
    const rows = [_][]const []const u8{ &.{"charlie"}, &.{"alice"}, &.{"bob"} };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.clickHeader(0); // ascending: display order alice(data 1), bob(data 2), charlie(data 0)
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(0)));
    try testing.expectEqual(DataRow.at(2), tbl.sortedRow(.at(1)));
    try testing.expectEqual(DataRow.at(0), tbl.sortedRow(.at(2)));
    // Drive the cursor to display row 2 via the real key path (moveRow → refreshItemState), same as a
    // Processes-pane user would.
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row_cursor 1 (display)
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row_cursor 2 (display)
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor);
    // Display row_cursor=2 maps to DATA row 0 ("charlie") — selected must land there, not on data index 2
    // ("bob"), which is exactly what a raw `i == row_cursor` comparison would mark.
    const kids = tbl.control.vtable.children(&tbl.control);
    try testing.expect(kids[0].sem_state.selected);
    try testing.expect(!kids[1].sem_state.selected);
    try testing.expect(!kids[2].sem_state.selected);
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
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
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
    try testing.expectEqual(@as(usize, 0), tbl.win.top);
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
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    // Navigate to row 8.
    for (0..8) |_| _ = tbl.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(DisplayRow.at(8), tbl.row_cursor);
    // scroll_top must keep cursor in [scroll_top, scroll_top+5).
    try testing.expect(tbl.win.top <= tbl.row_cursor.index());
    try testing.expect(tbl.row_cursor.index() < tbl.win.top + 5);
    // Render: cursor row "r08" appears at y = 1 + (row_cursor - scroll_top), inked accent.
    var s = try Surface.init(testing.allocator, 10, 6);
    defer s.deinit(testing.allocator);
    tbl.control.render(&s);
    const cursor_screen_y: u16 = 1 + @as(u16, @intCast(tbl.row_cursor.index() - tbl.win.top));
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
    try testing.expectEqual(@as(usize, 0), tbl.win.top);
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
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "T", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 5 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 5 });
    for (0..9) |_| _ = tbl.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(DisplayRow.at(9), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 6), tbl.win.top);
    // Down at the last row: clamped, scroll_top unchanged.
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(DisplayRow.at(9), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 6), tbl.win.top);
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
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "T", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    // Navigate to row 7, then all the way back up to row 0.
    for (0..7) |_| _ = tbl.control.keystroke(Keystroke.key(.arrow_down));
    for (0..7) |_| _ = tbl.control.keystroke(Keystroke.key(.arrow_up));
    try testing.expectEqual(DisplayRow.at(0), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 0), tbl.win.top);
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
        const f0_wgt = fields[0].nativeWidget().?;
        try testing.expectEqual(core.WidgetKind.edit, f0_wgt.kind());
        try testing.expectEqualStrings("a.txt", f0_wgt.text);
        // Field 1: name="Size", widget().text="12"
        try testing.expectEqual(core.Role.field, fields[1].role);
        try testing.expectEqualStrings("Size", fields[1].name);
        const f1_wgt = fields[1].nativeWidget().?;
        try testing.expectEqualStrings("12", f1_wgt.text);
    }

    // Row 1: "b.zig" / "340"
    {
        const row1 = listitems[1];
        const fields = row1.vtable.children(row1);
        try testing.expectEqual(@as(usize, 2), fields.len);
        try testing.expectEqualStrings("Name", fields[0].name);
        const f0_wgt = fields[0].nativeWidget().?;
        try testing.expectEqualStrings("b.zig", f0_wgt.text);
        try testing.expectEqualStrings("Size", fields[1].name);
        const f1_wgt = fields[1].nativeWidget().?;
        try testing.expectEqualStrings("340", f1_wgt.text);
    }
}

test "TableView: .field child carries empty text for missing cells (ragged rows)" {
    // A row with fewer cells than columns: missing cell → field.nativeWidget().text = "".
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
    try testing.expectEqualStrings("x", fields[0].nativeWidget().?.text); // present
    try testing.expectEqualStrings("y", fields[1].nativeWidget().?.text); // present
    try testing.expectEqualStrings("", fields[2].nativeWidget().?.text); // missing → ""
}

// ── S9: native pixel paint — TableView (sunken grid + raised header + selection highlight) ──────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

test "TableView native paint: a sunken grid frame + raised header + an accent selection highlight" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row 1 selected (cursor)
    tbl.control.focused = true; // the accent FILL is the focused cue (01M8Y11TZ)
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 96 };

    var ps = try PixelSurface.init(testing.allocator, 160, 96);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 96 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);

    // The SUNKEN grid frame: top-left band reads the calculated shadow (shade of the lit edge).
    const lit = pxt.rgbaOf(.cyan, false);
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0)); // sunken grid top-left → shadow (calculated)
    // The selection highlight inks the accent (yellow) as a row fill. The selected row (cursor at 1) sits
    // below the header row inside the inner inset. Rows are bevel-inclusive (row_h) tall now. Scan its band.
    const accent = pxt.rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4; // bevel_width + control_pad
    const lh: u32 = 8; // font8x8 line height
    const row_h: u32 = lh + 2 * pad; // bevel-inclusive row height (= nativeControlH)
    const sel_row_y = pad + 2 * row_h + 2; // header row, then data row 1 (cursor), a couple px in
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

/// Paint a 3-row table (cursor on row 1) in the native look, focused or not, into a fresh surface.
fn focusPaint(a: std.mem.Allocator, focused: bool, host_focused: bool) !PixelSurface {
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // cursor → row 1
    tbl.control.focused = focused;
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 120 };
    var ps = try PixelSurface.init(testing.allocator, 160, 120);
    ps.host_focused = host_focused;
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 120 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);
    return ps;
}

fn bandHas(ps: *const PixelSurface, y0: u32, y1: u32, want: Rgba) bool {
    var y = y0;
    while (y < y1) : (y += 1) {
        var x: u32 = 0;
        while (x < ps.width) : (x += 1) if (ps.get(x, y) == want) return true;
    }
    return false;
}

test "TableView native paint: focus cue — focused vs unfocused differ on the cursor row ONLY; an unfocused selection still shows (01M8Y11TZ)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var on = try focusPaint(arena.allocator(), true, true);
    defer on.deinit(testing.allocator);
    var off = try focusPaint(arena.allocator(), false, true);
    defer off.deinit(testing.allocator);
    const pad: u32 = 2 + 4;
    const row_h: u32 = 8 + 2 * pad;
    const y0 = pad + 2 * row_h; // header row, data row 0, then the cursor row (data row 1)
    const d = pxt.bandDiff(&on, &off, y0, y0 + row_h);
    try testing.expect(d.inside > 0); // the cue differs on the cursor row…
    try testing.expectEqual(@as(usize, 0), d.outside); // …and nowhere else
    // Focused: accent FILL on the cursor row. Unfocused: no fill, but the selection still reads as accent INK.
    const probe_y = y0 + 1; // a blank stretch of the band, right of the last column's text
    try testing.expectEqual(pxt.rgbaOf(.yellow, true), on.get(140, probe_y));
    try testing.expectEqual(pxt.rgbaOf(.black, true), off.get(140, probe_y));
    try testing.expect(bandHas(&off, y0, y0 + row_h, pxt.rgbaOf(.yellow, false))); // the cursor row's text still inks accent
}

test "TableView native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{&.{ "x", "y" }};
    var tbl = try TableView.init(a, &sample_cols, &rows);
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 64 };
    try testing.expect(!tbl.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 160, 64);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 64 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TableView native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{"one"}, &.{"two"} };
    const cols = [_]Column{.{ .title = "T", .width = 8 }};
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row 1 selected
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
    // control cell's Button focus cue (sem_state.focused → accent label, button.zig), computed at
    // cursor-move by `refreshCellFocus` (01M0DSSXS), NOT at render. Render still runs here (proving it no
    // longer touches `cell.focused` at all — the bit survives a render pass unchanged); drop the
    // `refreshCellFocus` call in `onKeystroke`/`refreshItemState` and this assert fails regardless.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.setRowCursor(.at(1)); // cursor on row 1 (moveRow → refreshItemState → refreshCellFocus)
    tbl.col_cursor = 1; // cursor on the control column (direct field write, like onKeystroke's own assignment)
    tbl.refreshCellFocus(); // the SAME edge-time recompute onKeystroke's Left/Right performs after that write
    var s = try layoutAndRender(&tbl, testing.allocator, 24, 6);
    defer s.deinit(testing.allocator);
    try testing.expect(tbl.cellButton(.at(1), 1).?.focused); // the focused cell is marked
    try testing.expect(!tbl.cellButton(.at(0), 1).?.focused); // a non-cursor cell is not
}

test "TableView control column: cell focus updates at cursor-move with NO render pass" {
    // The review finding's own regression case: semantic publish now fires from `on_input_settled`, BEFORE
    // the render decision, so `cell.focused` must already be correct the instant the cursor moves — no
    // `layoutAndRender` (or any render/paint call) runs anywhere in this test. Before the fix this could
    // only pass by accident (Button's zero-value default); reverting `refreshCellFocus`'s call sites
    // (onKeystroke's Left/Right, `refreshItemState`) leaves every cell unfocused and both asserts below fail.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    // Row cursor via the real onKeystroke path (Down), column cursor via the real onKeystroke path (Right) — the exact
    // edges a Processes-pane user drives, never a bare field write.
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row_cursor 1
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // Right → col_cursor 1
    try testing.expect(tbl.cellButton(.at(1), 1).?.focused); // the cursor's cell — lit with no render ever run
    try testing.expect(!tbl.cellButton(.at(0), 1).?.focused); // every other cell in the button column — never lit
}

test "semanticView: the host_focused gate on a TableView cursor cell RECOMPUTED AT CURSOR-MOVE" {
    // The fixture the ruling's own test obligation demands: a tree whose `focused` state is recomputed
    // through the control's REAL mechanism, not hand-set once — a fixture that only ever SETS the bit once
    // cannot catch the write-back race finding 01KZTA4B3 documents (a per-frame recompute always wins over
    // an edge-written mask). That mechanism used to be renderFn/paintFn (01KZTTZMA); 01M0DSSXS relocated it
    // to cursor-move (`refreshCellFocus`) because semantic publish now fires BEFORE render
    // (`on_input_settled`), so a render-timed recompute would be one wake stale for that earlier consumer.
    // No render pass runs in this test at all — the gate below reads a bit that is correct independent of
    // render, which is the whole point of the relocation.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.setRowCursor(.at(1));
    tbl.col_cursor = 1;
    tbl.refreshCellFocus(); // the SAME cursor-move recompute onKeystroke's Left/Right performs
    try testing.expect(tbl.cellButton(.at(1), 1).?.focused); // sanity: the tree-local base bit IS lit here
    try testing.expect(!tbl.cellButton(.at(0), 1).?.focused); // …and nowhere else

    // NEGATIVE: a backgrounded window (host_focused = false) — NO emitted event carries state.focused,
    // even though the tree-local base bit above is true. Alone this would pass vacuously if the gate
    // emitted `false` unconditionally, so it is paired with the positive leg below (substrate contract:
    // a negative-only assertion is forbidden).
    var neg = semantic.SemanticWire{};
    semantic.semanticView(&tbl.control, .{ .host_focused = false, .overlay = null }, &neg);
    for (neg.slice()) |e| try testing.expect(!e.state.focused);

    // PAIRED POSITIVE: host_focused = true — EXACTLY ONE emitted event carries state.focused (the
    // cursor cell's button; the sanity checks above pin which tree-local node that is).
    var pos = semantic.SemanticWire{};
    semantic.semanticView(&tbl.control, .{ .host_focused = true, .overlay = null }, &pos);
    var focused_count: usize = 0;
    for (pos.slice()) |e| {
        if (e.kind == .open and e.state.focused) focused_count += 1;
    }
    try testing.expectEqual(@as(usize, 1), focused_count);

    // REVERT-PROOF (documented — the mechanism has no toggle to flip from a test): projection.zig's
    // Adapter.open emits `.focused = n.focused and view.host_focused`. Delete the `and view.host_focused`
    // conjunct (emit `n.focused` raw) and the NEGATIVE leg above finds the cursor cell focused=true even
    // under host_focused=false — since the sanity check proves the tree-local bit really is lit there —
    // so this test fails the moment the gate is reverted.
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
    const ADMIN: core.Cap = @fromBackingInt(@intCast(7));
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
    try testing.expect(!tbl.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(usize, 999), fired);
    // Move the cell cursor to the button column; Enter fires row 0's action (row_cursor = 0).
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // Right → col_cursor 1
    fired = 999;
    try testing.expect(tbl.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(usize, 0), fired);
    // Down → row 1, Enter fires row 1's action.
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → row_cursor 1
    fired = 999;
    _ = tbl.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(usize, 1), fired);
}

/// 3 rows whose first column is deliberately OUT of order ("c","a","b"), with a control column whose
/// every cell carries its own data-row ctx — so an ascending sort on column 0 really permutes (display
/// 0,1,2 → data 1,2,0) and any display/data confusion shows up as the WRONG row firing. Shared by the two
/// sort-mapping tests below (01M28J533); each one owns the returned TableView.
const SortedFixture = struct {
    tbl: TableView,
    ctxs: *[3]RowCtx,

    fn init(a: std.mem.Allocator, fired: *usize) !SortedFixture {
        const ctxs = try a.create([3]RowCtx);
        ctxs.* = .{ .{ .row = 0, .fired = fired }, .{ .row = 1, .fired = fired }, .{ .row = 2, .fired = fired } };
        const btns = try a.alloc(CellButton, 3);
        for (btns, 0..) |*b, i| b.* = .{ .label = "X", .handler = rowCtxHandler, .ctx = &ctxs[i] };
        const cols = try a.alloc(Column, 2);
        cols[0] = .{ .title = "Name", .width = 6 };
        cols[1] = .{ .title = "Act", .width = 6, .buttons = btns };
        const rows = try a.alloc([]const []const u8, 3);
        rows[0] = &.{ "c", "-" };
        rows[1] = &.{ "a", "-" };
        rows[2] = &.{ "b", "-" };
        return .{ .tbl = try TableView.init(a, cols, rows), .ctxs = ctxs };
    }
};

test "TableView control column: Enter fires the cell the CURSOR LIGHTS, under an active sort" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fired: usize = 999;
    var fx = try SortedFixture.init(a, &fired);
    const tbl = &fx.tbl;
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // Right → the control column
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down → display row 1

    // UNSORTED (the paired positive): display 1 IS data 1 — an implementation that ignores the
    // permutation passes here, which is exactly why this half cannot stand alone.
    fired = 999;
    _ = tbl.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(usize, 1), fired);

    // SORTED ascending on column 0: display 1 is now data row 2 ("b"), and `refreshCellFocus` LIGHTS that
    // cell — so Enter must fire it. (Before the fix, `onKeystroke` passed the display index straight to
    // `cellButton`, firing data row 1's button while the highlight sat on data row 2's.)
    tbl.clickHeader(0);
    try testing.expectEqual(DataRow.at(2), tbl.sortedRow(.at(1))); // the fixture really permutes
    try testing.expect(tbl.cellButton(.at(2), 1).?.focused); // …and the cursor lights data row 2's cell
    fired = 999;
    _ = tbl.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(usize, 2), fired);
}

test "TableView control column: a CELL-mode click lands on the row PAINTED there, under an active sort" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fired: usize = 999;
    var fx = try SortedFixture.init(a, &fired);
    const tbl = &fx.tbl;
    const btn_x: u16 = 7; // col 0 width 6 + the 1-cell gutter
    const disp1_y: u16 = 2; // header at y 0, display row 0 at y 1, display row 1 at y 2

    // UNSORTED (the paired positive): display 1 is data 1.
    _ = tbl.control.measure(.{ .w = 24, .h = 8 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 8 });
    fired = 999;
    _ = hit_test.pointerDown(&tbl.control, btn_x, disp1_y, .{});
    try testing.expectEqual(@as(usize, 1), fired);

    // SORTED: `renderFn` paints data row `sortedRow(di)` on display line `di`, so the button the user SEES
    // at that line is data row 2's. The cell-mode arrange used to walk `items` in DATA order and place row
    // `di`'s rect there instead, so the click hit-tested onto the wrong record's button — silently, and
    // with the right-looking label under the cursor.
    tbl.clickHeader(0); // no manual arrange: the sort re-places the rows itself (01M970B8E)
    fired = 999;
    _ = hit_test.pointerDown(&tbl.control, btn_x, disp1_y, .{});
    try testing.expectEqual(@as(usize, 2), fired);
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
    semantic.semanticView(&tbl.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(std.mem.find(u8, sink.slice(), "button \"Run\" {invoke}") != null);
}

test "TableView control column native paint: the embedded Button paints a beveled cell (reused, no new mechanism)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 96 };

    var ps = try PixelSurface.init(testing.allocator, 200, 96);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 96 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);

    // Button cell (col 1, data row 0): x0 = pad(6) + colStart(1)=7 × cell_w(8) = 62; its top edge is at
    // hdr_y + row_h = pad + row_h (one bevel-inclusive row below the header). Button.paintFn lays the RAISED
    // bevel_light (cyan) along its top edge. Scan that band for a cyan pixel.
    const lit = pxt.rgbaOf(.cyan, false);
    const pad: u32 = 2 + 4;
    const cw: u32 = 8;
    const lh: u32 = 8;
    const row_h: u32 = lh + 2 * pad; // bevel-inclusive row height
    const cell_x = pad + 7 * cw; // 62
    const top_y = pad + row_h; // first data row's top (header occupies the first row_h band)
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

// ── 01KW96: native pixel geometry — bevel-inclusive rows + arranged-rect == painted-rect (hit consistency) ──

const native_pm = core.PixelMetrics{}; // defaults: bevel_width=2, control_pad=4 → pad=6, row_h=8+12=20 (font8x8)

fn nativeCtx() core.LayoutContext {
    return pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &native_pm);
}

test "TableView native measure: rows are bevel-inclusive (row_h = line_height + 2×(bevel+pad)); no overlap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);

    _ = tbl.control.measure(.{ .w = 400, .h = 300 }, nativeCtx());
    // Captured geometry: bevel-inclusive row height (the buttons-overlap fix — a bare 8px row is a sliver).
    try testing.expectEqual(@as(u16, 20), tbl.geo.pitch); // 8 + 2×(2+4)
    try testing.expectEqual(@as(u16, 6), tbl.geo.inset);
    try testing.expectEqual(@as(u16, 8), tbl.nat_cw);
    // Measured height fits header + 2 data rows at row_h, plus the frame inset.
    try testing.expectEqual(@as(u16, 2 * 6 + 20 * 3), tbl.control.desired.h); // 72

    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 400, .h = 300 });
    // Adjacent rows' control-button cells are vertically DISJOINT (don't overlap): row0 [26,46), row1 [46,66).
    const b0 = tbl.cellButton(.at(0), 1).?;
    const b1 = tbl.cellButton(.at(1), 1).?;
    try testing.expectEqual(@as(u16, 20), b0.rect.h); // a full bevel-inclusive cell, not a sliver
    try testing.expectEqual(@as(u16, 20), b1.rect.h);
    try testing.expect(b1.rect.y >= b0.rect.y +| b0.rect.h); // no vertical overlap
}

test "TableView native arrange: a hitTest at a row's arranged cell rect resolves to that row's CellButton (BUG #4)" {
    const hit = @import("../input/hit_test.zig");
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

    _ = tbl.control.measure(.{ .w = 200, .h = 200 }, nativeCtx());
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 200 });

    // A click at the CENTRE of row 1's button cell (its arranged rect) must hit THAT button — proving the
    // arranged rect coincides with the painted position (paint + arrange share the row_h/colStart geometry).
    const b1 = tbl.cellButton(.at(1), 1).?;
    const px: u16 = b1.rect.x + b1.rect.w / 2;
    const py: u16 = b1.rect.y + b1.rect.h / 2;
    const target = hit.hitTest(&tbl.control, px, py) orelse return error.NoHit;
    try testing.expectEqual(@as(*Control, b1), target); // the click lands on row 1's CellButton, not a stale row
    // pointerDown there fires row 1's per-row action.
    fired = 999;
    _ = hit.pointerDown(&tbl.control, px, py, .{});
    try testing.expectEqual(@as(usize, 1), fired);
    // Row 0's button cell fires row 0.
    const b0 = tbl.cellButton(.at(0), 1).?;
    fired = 999;
    _ = hit.pointerDown(&tbl.control, b0.rect.x + 1, b0.rect.y + 1, .{});
    try testing.expectEqual(@as(usize, 0), fired);
}

test "TableView native paint: the focused cell (row+col cursor) gets sem_state.focused — native cursor feedback" {
    // Without this the native (all-button) grid shows NO visible cursor — the highlight only inks TEXT cells,
    // and the doubled-paint that previously leaked a cursor cue is now gone (BUG #1). The focused Button cue
    // is set by `refreshCellFocus` at cursor-move (01M0DSSXS), not by paint — this test proves paint leaves
    // it alone (still correct after a paint pass).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    tbl.setRowCursor(.at(1));
    tbl.col_cursor = 1;
    tbl.refreshCellFocus(); // the SAME edge-time recompute onKeystroke's Left/Right performs
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 96 };

    var ps = try PixelSurface.init(testing.allocator, 200, 96);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 96 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);

    try testing.expect(tbl.cellButton(.at(1), 1).?.focused); // the cursor cell is inked focused in native
    try testing.expect(!tbl.cellButton(.at(0), 1).?.focused); // a non-cursor cell is not
}

// ── 01KW9AVCY: native scrolling / virtualization — paint+arrange honor scroll_top + cursor-follow ──────

test "TableView native viewport: dataViewportRows = inner_h/row_h − 1 (native), rect.h − 1 (cell)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    const rows = [_][]const []const u8{ &.{"r0"}, &.{"r1"} };
    var tbl = try TableView.init(a, &cols, &rows);
    // Native geometry (font8x8 defaults): pad=6, row_h=20. rect.h=100 → inner_h=88 → fit=4 → 3 data rows.
    _ = tbl.control.measure(.{ .w = 400, .h = 100 }, nativeCtx());
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 400, .h = 100 };
    try testing.expectEqual(@as(usize, 3), tbl.dataViewportRows());
    // Cell mode: header takes one line, so a height-6 viewport shows 5 data rows.
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 6 };
    try testing.expectEqual(@as(usize, 5), tbl.dataViewportRows());
}

test "TableView native virt: cursor-follow scrolls the window; the cursor row paints inside the field" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_data: [10][1][]const u8 = undefined;
    var labels: [10][4]u8 = undefined;
    var row_ptrs: [10][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    tbl.control.focused = true; // the accent FILL is the focused cue (01M8Y11TZ)
    _ = tbl.control.measure(.{ .w = 400, .h = 100 }, nativeCtx()); // 3 data rows visible
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 400, .h = 100 });
    try testing.expectEqual(@as(usize, 3), tbl.dataViewportRows());
    // Navigate to the LAST row: scroll_top must follow so the cursor stays visible (the bug = it didn't).
    for (0..9) |_| _ = tbl.control.keystroke(Keystroke.key(.arrow_down));
    try testing.expectEqual(DisplayRow.at(9), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 7), tbl.win.top); // window [7,8,9] keeps row 9 at the bottom
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 400, .h = 100 }); // re-layout the frame (post-navigation)
    // Paint: the selected (cursor) row's accent highlight lands inside the field (it scrolled into view).
    var ps = try PixelSurface.init(testing.allocator, 400, 100);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 400, .h = 100 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);
    const accent = pxt.rgbaOf(.yellow, true);
    const pad: u32 = 2 + 4;
    const row_h: u32 = 8 + 2 * pad; // 20
    const rel: u32 = 9 - 7; // cursor row's display position in the window
    const cur_y = pad + row_h + rel * row_h + 2; // header band, then the cursor row, a couple px in
    var found = false;
    var x: u32 = pad;
    while (x < 390) : (x += 1) {
        if (ps.get(x, cur_y) == accent) {
            found = true;
            break;
        }
    }
    try testing.expect(found); // the cursor row is rendered within the viewport — reachable, not clipped off

    // The native ARRANGE places row 9's listitem at the same painted y (arranged-rect == painted-rect).
    try testing.expectEqual(@as(u16, @intCast(pad + row_h + rel * row_h)), tbl.items[9].control.rect.y);
}

test "TableView native virt: a dataset smaller than the viewport never scrolls (scroll_top stays 0)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][]const []const u8{ &.{"a"}, &.{"b"} };
    const cols = [_]Column{.{ .title = "T", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.measure(.{ .w = 400, .h = 200 }, nativeCtx()); // plenty of room
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 400, .h = 200 });
    for (0..5) |_| _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down past the end (clamps at row 1)
    try testing.expectEqual(DisplayRow.at(1), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 0), tbl.win.top); // small dataset: no scroll
}

test "TableView: setRows replaces rows+schema in place, preserving cursors (clamped) + resetting sort" {
    var arena_buf: [16 * 1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena_buf);
    const cols = [_]Column{ .{ .title = "N", .width = 8 }, .{ .title = "V", .width = 8 } };
    const rows3 = [_][]const []const u8{ &.{ "a", "1" }, &.{ "b", "2" }, &.{ "c", "3" } };
    var tv = try TableView.init(fba.allocator(), &cols, &rows3);
    tv.setRowCursor(.at(2));
    tv.col_cursor = 1;
    tv.clickHeader(0); // activate a sort — setRows must retire it (the permutation indexes old rows)
    // The retained-View rebuild: reset the arena (sort active), then setRows — cursors clamp, wiring survives.
    fba.reset();
    const rows2 = [_][]const []const u8{ &.{ "x", "9" }, &.{ "y", "8" } };
    const tv_alias = &tv; // exercise via the captured control pointer shape a chrome would hold
    try tv_alias.setRows(&cols, &rows2);
    try std.testing.expectEqual(DisplayRow.at(1), tv.row_cursor); // 2 clamped to the new last row
    try std.testing.expectEqual(@as(usize, 1), tv.col_cursor); // column cursor preserved
    try std.testing.expectEqual(@as(?usize, null), tv.sort_col); // sort retired with the old rows
    try std.testing.expect(tv.perm == null);
    try std.testing.expectEqual(@as(usize, 2), tv.items.len); // fresh listitem rows
    try std.testing.expectEqualStrings("y", tv.items[1].control.name);
}

test "TableView wheel: scrolls the data rows (header stays) and never the cursor; a layout pass keeps the view; a cursor move follows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_data: [20][1][]const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    var row_ptrs: [20][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 }); // header + 5 data rows
    const wheel = tbl.control.on_wheel.?;
    try testing.expect(wheel(&tbl.control, .{ .dy = 360 }));
    try testing.expectEqual(@as(usize, 3), tbl.win.top);
    try testing.expectEqual(DisplayRow.at(0), tbl.row_cursor);
    tbl.control.needs_arrange = true;
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    try testing.expectEqual(@as(usize, 3), tbl.win.top); // not snapped back to the cursor
    try testing.expect(wheel(&tbl.control, .{ .dy = 12000 }));
    try testing.expectEqual(@as(usize, 15), tbl.win.top); // 20 rows less the 5 shown
    try testing.expect(!wheel(&tbl.control, .{ .dy = 120 }));
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // Down: the cursor moves to row 1 and the view follows it
    try testing.expectEqual(@as(usize, 1), tbl.win.top);
    // The native look scrolls by its bevel-inclusive row pitch.
    var nat = try TableView.init(a, &cols, &row_ptrs);
    _ = nat.control.measure(.{ .w = 100, .h = 112 }, nativeCtx());
    nat.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 112 });
    try testing.expect(nat.geo.pitch > 0);
    try testing.expect(nat.control.on_wheel.?(&nat.control, .{ .dy = 120 }));
    try testing.expectEqual(@as(usize, 1), nat.win.top);
    try testing.expect(nat.control.on_wheel.?(&nat.control, .{ .dy = @as(i32, nat.geo.pitch) * 2, .unit = .pixel }));
    try testing.expectEqual(@as(usize, 3), nat.win.top);
}

test "TableView: setRows that shrinks the rows after a wheel leaves the cursor in view, not a stale window past the end" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row_data: [20][1][]const u8 = undefined;
    var row_ptrs: [20][]const []const u8 = undefined;
    for (&row_data, 0..) |*rd, i| {
        rd[0] = "x";
        row_ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    var tbl = try TableView.init(a, &cols, &row_ptrs);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 }); // header + 5 data rows
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = 12000 }));
    try testing.expectEqual(@as(usize, 15), tbl.win.top);
    try tbl.setRows(&cols, row_ptrs[0..8]);
    try testing.expectEqual(@as(usize, 3), tbl.win.top); // rows less the viewport, not rows - 1 = 7
    tbl.control.needs_arrange = true;
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    const top = tbl.win.top;
    try testing.expect(tbl.row_cursor.index() >= top and tbl.row_cursor.index() < top + 5);
}

// ── review of 0b01886..f997edd: rows scrolled out of the window keep NO rect ─────────────────────

fn scrollTable(a: std.mem.Allocator, rows_buf: *[20][1][]const u8, ptrs: *[20][]const []const u8, labels: *[20][4]u8) !*TableView {
    for (rows_buf, 0..) |*rd, i| {
        _ = std.mem.print(&labels[i], "r{d:0>2}", .{i}) catch unreachable;
        rd[0] = &labels[i];
        ptrs[i] = rd;
    }
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    const cols_p = try a.dupe(Column, &cols);
    const tbl = try a.create(TableView);
    tbl.* = try TableView.init(a, cols_p, ptrs);
    return tbl;
}

test "TableView: a wheel down then up leaves no stale rect on a row scrolled out (cell mode)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rb: [20][1][]const u8 = undefined;
    var ptrs: [20][]const []const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    const tbl = try scrollTable(a, &rb, &ptrs, &labels);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = 360 }));
    tbl.control.needs_arrange = true;
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = -360 }));
    // Before the next arrange the wheel itself has re-windowed: y=3 is row 2, never row 5.
    try testing.expectEqual(@as(?*Control, &tbl.items[2].control), hit_test.hitTest(&tbl.control, 1, 3));
    tbl.control.needs_arrange = true;
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    try testing.expectEqual(@as(?*Control, &tbl.items[2].control), hit_test.hitTest(&tbl.control, 1, 3));
    // Rows outside the window cover nothing.
    try testing.expectEqual(@as(u16, 0), tbl.items[5].control.rect.w);
    try testing.expectEqual(@as(u16, 0), tbl.items[19].control.rect.w);
}

test "TableView: a wheel down then up leaves no stale rect (native pixel mode)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rb: [20][1][]const u8 = undefined;
    var ptrs: [20][]const []const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    const tbl = try scrollTable(a, &rb, &ptrs, &labels);
    _ = tbl.control.measure(.{ .w = 100, .h = 112 }, nativeCtx());
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 112 });
    const rh = tbl.geo.pitch;
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = 120 * 3 }));
    tbl.control.needs_arrange = true;
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 112 });
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = -120 * 3 }));
    // Data row 2 sits at hdr_y + rh + 2*rh; probe its middle.
    const y: u16 = tbl.geo.inset + rh + 2 * rh + rh / 2;
    try testing.expectEqual(@as(?*Control, &tbl.items[2].control), hit_test.hitTest(&tbl.control, 20, y));
}

test "TableView: a sort after scrolling leaves no stale rect on the rows the old order showed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rb: [20][1][]const u8 = undefined;
    var ptrs: [20][]const []const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    const tbl = try scrollTable(a, &rb, &ptrs, &labels);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 });
    tbl.clickHeader(0); // ascending: identity order here
    tbl.clickHeader(0); // descending: display di shows data row 19 - di (no manual arrange: the sort re-places the rows)
    // Display rows 0..4 (data 19..15) are on screen; data rows 0..4 (the previous ascending window) must be gone.
    try testing.expectEqual(@as(?*Control, &tbl.items[17].control), hit_test.hitTest(&tbl.control, 1, 3));
    try testing.expectEqual(@as(u16, 0), tbl.items[2].control.rect.w);
    // Wheel down 3 then up 3 under the sort: still the sorted row at y=3.
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = 360 }));
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = -360 }));
    try testing.expectEqual(@as(?*Control, &tbl.items[17].control), hit_test.hitTest(&tbl.control, 1, 3));
}

// ── context requests (01M8XMBKE) ────────────────────────────────────────────────────────────────
const overlay_mod = @import("../render/overlay.zig");
const FocusRing = @import("../input/focus.zig").FocusRing;

var ctx_calls: u32 = 0;
var ctx_row: ?DataRow = null;
var ctx_x: u16 = 0;
var ctx_y: u16 = 0;
var ctx_tag: ?*anyopaque = null;
var ctx_source: core.ContextRequest.Source = .pointer;
fn ctxRecord(_: *Control, row: ?DataRow, x: u16, y: u16, source: core.ContextRequest.Source, tag: ?*anyopaque) void {
    ctx_source = source;
    ctx_calls += 1;
    ctx_row = row;
    ctx_x = x;
    ctx_y = y;
    ctx_tag = tag;
}

const ctx_rows = [_][]const []const u8{ &.{"a"}, &.{"b"}, &.{"c"}, &.{"d"} };
const ctx_cols = [_]Column{.{ .title = "Name", .width = 6 }};

/// A right-click on display row 2 of a descending sort (data row 1), the header, below the rows, then the
/// Menu key: the same proof in the cell look and the pixel look (the caller's coordinates are cells or pixels).
fn contextProof(tbl: *TableView, final: Rect, x: i32, header_y: i32, row2_y: i32, below_y: i32, kb_x: u16, kb_y: u16) !void {
    ctx_calls = 0;
    var tag: u8 = 0;
    tbl.control.ctx = &tag;
    tbl.on_context = ctxRecord;
    tbl.clickHeader(0);
    tbl.clickHeader(0); // descending: display d, c, b, a
    try testing.expectEqual(DataRow.at(1), tbl.sortedRow(.at(2)));
    tbl.control.arrange(final); // the sort cleared the window; the next layout re-places the rows
    var r = pointer.PointerRouter{ .synth_context = false };
    const sc = pointer.Scene{ .root = &tbl.control };

    const hit = r.input(sc, .{ .context = .{ .x = x, .y = row2_y } });
    try testing.expect(hit.consumed);
    try testing.expectEqual(@as(u32, 1), ctx_calls);
    try testing.expectEqual(@as(?DataRow, DataRow.at(1)), ctx_row); // the record, not display index 2
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor); // the right-clicked row is selected
    try testing.expectEqual(@as(u16, @intCast(x)), ctx_x);
    try testing.expectEqual(@as(u16, @intCast(row2_y)), ctx_y);
    try testing.expect(ctx_tag == @as(?*anyopaque, &tag));
    try testing.expectEqual(core.ContextRequest.Source.pointer, ctx_source);

    // The header and the blank area below the rows: a null row, the cursor unmoved.
    try testing.expect(r.input(sc, .{ .context = .{ .x = x, .y = header_y } }).consumed);
    try testing.expectEqual(@as(u32, 2), ctx_calls);
    try testing.expectEqual(@as(?DataRow, null), ctx_row);
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor);
    try testing.expect(r.input(sc, .{ .context = .{ .x = x, .y = below_y } }).consumed);
    try testing.expectEqual(@as(?DataRow, null), ctx_row);
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor);

    // The Menu key: the cursor's record at that row's shown bottom-left.
    tbl.moveRow(.at(1));
    var members = [_]*Control{&tbl.control};
    var ring = FocusRing.init(&members);
    try testing.expectEqual(overlay_mod.LoopKey.handled, overlay_mod.routeLoopKey(null, null, &ring, Keystroke.key(.context_menu), false));
    try testing.expectEqual(@as(u32, 4), ctx_calls);
    try testing.expectEqual(@as(?DataRow, DataRow.at(2)), ctx_row);
    try testing.expectEqual(kb_x, ctx_x);
    try testing.expectEqual(kb_y, ctx_y);
    try testing.expectEqual(core.ContextRequest.Source.keyboard, ctx_source); // the hook is told how the request arrived

    // No hook: not taken, the request continues outward, the cursor stays.
    tbl.on_context = null;
    tbl.moveRow(.at(0));
    try testing.expect(!r.input(sc, .{ .context = .{ .x = x, .y = row2_y } }).consumed);
    try testing.expect(!tbl.control.on_context_request.?(&tbl.control, .{ .x = 0, .y = 0, .source = .keyboard }));
    try testing.expectEqual(DisplayRow.at(0), tbl.row_cursor);
    try testing.expectEqual(@as(u32, 4), ctx_calls);
}

test "TableView context request, cell look: a right-click reports the data row under a sort and selects it; header null; the Menu key anchors on the cursor row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &ctx_cols, &ctx_rows);
    _ = tbl.control.measure(.{ .w = 10, .h = 8 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 8 });
    // header y 0, display rows at y 1..4, blank at 6; display row 1 shows at y 2, so its bottom-left is (0, 3).
    try contextProof(&tbl, .{ .x = 0, .y = 0, .w = 10, .h = 8 }, 2, 0, 3, 6, 0, 3);
}

test "TableView context request, pixel look: the same proof at the native pixel rows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &ctx_cols, &ctx_rows);
    _ = tbl.control.measure(.{ .w = 100, .h = 140 }, nativeCtx());
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 140 });
    try testing.expectEqual(@as(u16, 20), tbl.geo.pitch);
    // pad 6: header band y 6..26, display row n at 26 + 20n; the blank below the 4 rows starts at 106.
    // Display row 1 shows at y 46..66, so its bottom-left is (0, 66).
    try contextProof(&tbl, .{ .x = 0, .y = 0, .w = 100, .h = 140 }, 10, 10, 70, 120, 0, 66);
}

test "TableView context request: a Menu key on a wheeled-away cursor scrolls it into view first" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &ctx_cols, &ctx_rows);
    _ = tbl.control.measure(.{ .w = 10, .h = 3 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 3 }); // header + 2 rows
    tbl.on_context = ctxRecord;
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = 240 }));
    try testing.expectEqual(@as(usize, 2), tbl.win.top); // cursor 0 is off screen
    try testing.expect(tbl.control.on_context_request.?(&tbl.control, .{ .x = 0, .y = 3, .source = .keyboard }));
    try testing.expectEqual(@as(usize, 0), tbl.win.top);
    try testing.expectEqual(@as(u16, 2), ctx_y); // row 0 shows at y 1, its bottom edge is 2
}

test "TableView focus cue reads the conjunction: focused in a backgrounded window (host_focused = false) paints and renders as unfocused" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // Native look.
    var bg = try focusPaint(arena.allocator(), true, false);
    defer bg.deinit(testing.allocator);
    var off = try focusPaint(arena.allocator(), false, true);
    defer off.deinit(testing.allocator);
    const d = pxt.bandDiff(&bg, &off, 0, 120);
    try testing.expectEqual(@as(usize, 0), d.inside + d.outside);
    // Cell look.
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(arena.allocator(), &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down));
    _ = tbl.control.measure(.{ .w = 11, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 11, .h = 4 });
    var s_bg = try Surface.init(testing.allocator, 11, 4);
    defer s_bg.deinit(testing.allocator);
    var s_off = try Surface.init(testing.allocator, 11, 4);
    defer s_off.deinit(testing.allocator);
    s_bg.host_focused = false;
    tbl.control.focused = true;
    tbl.control.render(&s_bg);
    tbl.control.focused = false;
    tbl.control.render(&s_off);
    for (s_bg.cells, s_off.cells) |x, y| try testing.expect(std.meta.eql(x, y));
}

test "TableView: takes Keystrokes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    const rows = [_][]const []const u8{&.{"alpha"}};
    const tbl = try TableView.init(arena.allocator(), &cols, &rows);
    try testing.expect(tbl.control.on_keystroke != null);
}

test "TableView: Ctrl+M is not Enter" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fired: usize = 999;
    var ctxs = [_]RowCtx{.{ .row = 0, .fired = &fired }};
    const btns = [_]CellButton{.{ .label = "X", .handler = rowCtxHandler, .ctx = &ctxs[0] }};
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{&.{ "alpha", "-" }};
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // cursor on the button cell
    try testing.expect(!tbl.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expectEqual(@as(usize, 999), fired);
}

// ── 01M970B8E: sort re-places rows, click selection, header click, OOM, sync, measured geometry ──

test "TableView native: a sort re-places the cell buttons at the new display order with no manual arrange" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fired: usize = 999;
    var fx = try SortedFixture.init(a, &fired);
    const tbl = &fx.tbl;
    _ = tbl.control.measure(.{ .w = 200, .h = 120 }, nativeCtx());
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 120 });
    const px: u16 = tbl.geo.inset + 7 * tbl.nat_cw + 3; // inside the button column
    const py: u16 = tbl.geo.inset + 2 * tbl.geo.pitch + tbl.geo.pitch / 2; // display row 1
    _ = hit_test.pointerDown(&tbl.control, px, py, .{});
    try testing.expectEqual(@as(usize, 1), fired); // unsorted: display 1 is data 1
    tbl.clickHeader(0); // display 1 is now data row 2
    fired = 999;
    _ = hit_test.pointerDown(&tbl.control, px, py, .{});
    try testing.expectEqual(@as(usize, 2), fired);
}

const click_cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
const click_rows = [_][]const []const u8{ &.{ "c", "1" }, &.{ "a", "3" }, &.{ "b", "2" }, &.{ "d", "4" } };

test "TableView: a click on a data row selects it; a click on a header sorts by that column (cell look)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &click_cols, &click_rows);
    _ = tbl.control.measure(.{ .w = 20, .h = 8 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 8 });
    _ = hit_test.pointerDown(&tbl.control, 2, 3, .{}); // header at y 0, row 0 at y 1: y 3 is row 2
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor);
    _ = hit_test.pointerDown(&tbl.control, 2, 9, .{}); // below the rows: not taken
    try testing.expectEqual(DisplayRow.at(2), tbl.row_cursor);
    // The header: column 0 ascending, again descending, then column 1 (x 7 is past 6 + gutter).
    _ = hit_test.pointerDown(&tbl.control, 2, 0, .{});
    try testing.expectEqual(@as(?usize, 0), tbl.sort_col);
    try testing.expect(tbl.sort_asc);
    try testing.expectEqualStrings("a", tbl.rows[tbl.sortedRow(.at(0)).index()][0]);
    _ = hit_test.pointerDown(&tbl.control, 2, 0, .{});
    try testing.expect(!tbl.sort_asc);
    _ = hit_test.pointerDown(&tbl.control, 8, 0, .{});
    try testing.expectEqual(@as(?usize, 1), tbl.sort_col);
    // A click on a row under the sort selects the DISPLAY row it shows.
    _ = hit_test.pointerDown(&tbl.control, 2, 2, .{});
    try testing.expectEqual(DisplayRow.at(1), tbl.row_cursor);
}

test "TableView: a click selects rows and sorts headers in the pixel look (frame inset, header band, wheeled window)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &click_cols, &click_rows);
    _ = tbl.control.measure(.{ .w = 200, .h = 76 }, nativeCtx()); // header + 2 data rows
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 76 });
    const pad = tbl.geo.inset;
    const rh = tbl.geo.pitch;
    _ = hit_test.pointerDown(&tbl.control, 10, pad + 2 * rh + 2, .{}); // the second data row
    try testing.expectEqual(DisplayRow.at(1), tbl.row_cursor);
    _ = hit_test.pointerDown(&tbl.control, 3, 1, .{}); // the frame above the header: nothing
    try testing.expectEqual(@as(?usize, null), tbl.sort_col);
    _ = hit_test.pointerDown(&tbl.control, pad + 7 * tbl.nat_cw + 1, pad + 3, .{}); // the second header cell
    try testing.expectEqual(@as(?usize, 1), tbl.sort_col);
    try testing.expect(tbl.control.on_wheel.?(&tbl.control, .{ .dy = 120 })); // one row down
    _ = hit_test.pointerDown(&tbl.control, 10, pad + rh + 2, .{}); // the first SHOWN row is display row 1
    try testing.expectEqual(DisplayRow.at(1), tbl.row_cursor);
}

test "TableView: a sort that cannot allocate falls back to data order and clears the sort indicator" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var fa = std.testing.FailingAllocator.init(arena.allocator(), .{});
    var tbl = try TableView.init(fa.allocator(), &click_cols, &click_rows);
    defer tbl.deinit();
    fa.fail_index = fa.alloc_index;
    tbl.clickHeader(0);
    try testing.expect(tbl.perm == null);
    try testing.expectEqual(@as(?usize, null), tbl.sort_col); // the header must not claim a sort that is not applied
    try testing.expectEqualStrings("", tbl.sortIndicator(0));
    // The next click, with memory back, sorts.
    fa.fail_index = std.math.maxInt(usize);
    tbl.clickHeader(0);
    try testing.expectEqual(@as(?usize, 0), tbl.sort_col);
    try testing.expect(tbl.perm != null);
}

test "TableView: setRows after a reset with a sort active touches no dead memory and leaks nothing" {
    // The documented order: reset the owning arena first, then setRows. `.free_all` returns the pages to
    // the testing allocator, so a `deinit`/`free` of the old sort scratch would read freed memory.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &click_cols, &click_rows);
    tbl.clickHeader(0);
    try testing.expect(tbl.perm != null);
    _ = arena.reset(.free_all);
    try tbl.setRows(&click_cols, &click_rows);
    try testing.expect(tbl.perm == null);
    try testing.expectEqual(@as(?usize, null), tbl.sort_col);
    tbl.clickHeader(1); // a fresh scratch works
    try testing.expect(tbl.perm != null);
    tbl.deinit();
}

test "TableView: releaseScratch drops the whole sort (indicator, rects, perm), frees its pages and invalidates" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var fa = std.testing.FailingAllocator.init(arena.allocator(), .{});
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" }, .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    var tbl = try TableView.init(fa.allocator(), &cols, &click_rows);
    defer tbl.deinit();
    _ = tbl.control.measure(.{ .w = 20, .h = 3 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 3 }); // header + two data rows
    tbl.clickHeader(0); // display: a (data 1), b (data 2), ...
    try testing.expectEqual(@as(u16, 1), tbl.cellButton(.at(1), 1).?.rect.y);
    try testing.expectEqual(@as(u16, 2), tbl.cellButton(.at(2), 1).?.rect.y);
    tbl.control.needs_measure = false;
    const before = fa.freed_bytes;
    tbl.releaseScratch();
    try testing.expect(fa.freed_bytes > before); // the sort's pages went back
    try testing.expectEqual(@as(?usize, null), tbl.sort_col); // no header claiming an unapplied sort
    try testing.expect(tbl.perm == null);
    try testing.expect(tbl.control.needs_measure);
    // Data order is placed again: rows 0 and 1 are shown, and row 2 (which the sort had placed) has no rect.
    try testing.expectEqual(@as(u16, 1), tbl.cellButton(.at(0), 1).?.rect.y);
    try testing.expectEqual(@as(u16, 2), tbl.cellButton(.at(1), 1).?.rect.y);
    try testing.expectEqual(@as(u16, 0), tbl.cellButton(.at(2), 1).?.rect.h);
}

test "TableView: a cursor move rewrites the rows it touches, not every row x column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" }, .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    var tbl = try TableView.init(a, &cols, &click_rows);
    tbl.items[3].control.sem_state.selected = true; // marks no cursor move may touch
    tbl.cellButton(.at(3), 1).?.focused = true;
    _ = tbl.control.keystroke(Keystroke.key(.arrow_right)); // the button column
    _ = tbl.control.keystroke(Keystroke.key(.arrow_down)); // row 1
    try testing.expect(!tbl.items[0].control.sem_state.selected);
    try testing.expect(tbl.items[1].control.sem_state.selected);
    try testing.expect(tbl.cellButton(.at(1), 1).?.focused);
    try testing.expect(!tbl.cellButton(.at(0), 1).?.focused);
    try testing.expect(tbl.items[3].control.sem_state.selected);
    try testing.expect(tbl.cellButton(.at(3), 1).?.focused);
}

test "TableView native: paint places each cell at the column advance layout measured, not the painter's font" {
    const ga = @import("../render/glyph_atlas.zig");
    var at = ga.test_atlas; // "M" falls back to a 6px advance; the painter's 8x8 font advances 8
    var actx = pixel_surface.AtlasContext{ .atlas = &at };
    var lctx = pixel_surface.atlasLayoutContext(&at, &actx);
    lctx.pixel = &native_pm;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const btns = [_]CellButton{ .{ .label = "X" }, .{ .label = "X" } };
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Act", .width = 6, .buttons = &btns } };
    const rows = [_][]const []const u8{ &.{ "alpha", "-" }, &.{ "beta", "-" } };
    var tbl = try TableView.init(a, &cols, &rows);
    _ = tbl.control.measure(.{ .w = 200, .h = 96 }, lctx);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 96 });
    try testing.expectEqual(@as(u16, 6), tbl.nat_cw);
    const cell = tbl.cellButton(.at(0), 1).?;
    var ps = try PixelSurface.init(testing.allocator, 200, 96);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 96 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);
    // The embedded button's raised bevel runs along its top edge, from the arranged rect's x.
    const lit = pxt.rgbaOf(.cyan, false);
    var left: ?u32 = null;
    var x: u32 = 2 * tbl.geo.inset + 20; // right of the text column's contents
    while (x < 200) : (x += 1) {
        if (ps.get(x, cell.rect.y) == lit) {
            left = x;
            break;
        }
    }
    try testing.expectEqual(@as(?u32, cell.rect.x), left);
}

test "TableView native: the painted band, the click and the arranged rect of a row agree under a taller layout line height (01M9V1JDS)" {
    const ga = @import("../render/glyph_atlas.zig");
    var at = ga.test_atlas;
    at.line_height = 12; // an atlas taller than the painter's 8px font
    var actx = pixel_surface.AtlasContext{ .atlas = &at };
    var lctx = pixel_surface.atlasLayoutContext(&at, &actx);
    lctx.pixel = &native_pm;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &click_cols, &click_rows);
    tbl.control.focused = true;
    _ = tbl.control.measure(.{ .w = 200, .h = 200 }, lctx);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 200, .h = 200 });
    tbl.moveRow(.at(2));
    var ps = try PixelSurface.init(testing.allocator, 200, 200);
    defer ps.deinit(testing.allocator);
    ps.host_focused = true;
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 200 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);
    const band = pxt.colorBand(&ps, 190, pxt.rgbaOf(.yellow, true)).?;
    const rect = core.shownRect(&tbl.items[tbl.sortedRow(.at(2)).index()].control).?;
    try testing.expectEqual(@as(u32, rect.y), band[0]);
    try testing.expectEqual(@as(u32, rect.y) + rect.h, band[1]);
    for ([_]u32{ band[0], band[1] - 1 }) |y| {
        tbl.moveRow(.at(0));
        _ = hit_test.pointerDown(&tbl.control, 190, @intCast(y), .{});
        try testing.expectEqual(@as(usize, 2), tbl.row_cursor.index());
    }
}

test "TableView: Home/End/PgUp/PgDn move the row cursor (a page is the viewport less a row)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var rb: [20][1][]const u8 = undefined;
    var ptrs: [20][]const []const u8 = undefined;
    var labels: [20][4]u8 = undefined;
    const tbl = try scrollTable(arena.allocator(), &rb, &ptrs, &labels);
    _ = tbl.control.measure(.{ .w = 10, .h = 6 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 6 }); // header + 5 data rows
    try testing.expect(tbl.control.keystroke(Keystroke.key(.end)));
    try testing.expectEqual(DisplayRow.at(19), tbl.row_cursor);
    try testing.expect(tbl.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectEqual(DisplayRow.at(15), tbl.row_cursor);
    try testing.expect(tbl.control.keystroke(Keystroke.key(.home)));
    try testing.expectEqual(DisplayRow.at(0), tbl.row_cursor);
    try testing.expect(tbl.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(DisplayRow.at(4), tbl.row_cursor);
    try testing.expectEqual(@as(usize, 0), tbl.win.top); // row 4 is the fifth shown row
    try testing.expect(tbl.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(DisplayRow.at(8), tbl.row_cursor);
    try testing.expect(tbl.win.top > 0); // the cursor was followed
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

fn rowTwoMagenta(_: *const TableView, row: DataRow, _: ?*anyopaque) core.Style {
    return if (row.index() == 1) .{ .fg = .magenta } else .{};
}

fn tableCells(tbl: *TableView) !Surface {
    _ = tbl.control.measure(.{ .w = 16, .h = 4 }, core.layout.cell);
    tbl.control.arrange(.{ .x = 0, .y = 0, .w = 16, .h = 4 });
    var s = try Surface.init(testing.allocator, 16, 4);
    tbl.control.render(&s);
    return s;
}

test "TableView style: Column.style colours that column's cells and no header" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5, .style = .{ .fg = .red } } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(arena.allocator(), &cols, &rows);
    var s = try tableCells(&tbl);
    defer s.deinit(testing.allocator);
    const x1: u16 = @intCast(tbl.colStart(1));
    for ([_]u16{ 2, 3 }) |y| { // plain rows (row 0 is the cursor row)
        try testing.expectEqual(Color.red, s.at(x1, y).fg);
        try testing.expect(s.at(0, y).fg != Color.red);
    }
    try testing.expect(s.at(x1, 0).fg != Color.red); // the header
    try testing.expect(s.at(0, 0).fg != Color.red);
}

test "TableView style: a cell resolves row over column over table; the selected row keeps the selection rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]Column{ .{ .title = "Name", .width = 6, .style = .{ .fg = .red } }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(arena.allocator(), &cols, &rows);
    tbl.control.style = .{ .fg = .blue };
    tbl.row_style = rowTwoMagenta;
    var s = try tableCells(&tbl);
    defer s.deinit(testing.allocator);
    const x1: u16 = @intCast(tbl.colStart(1));
    try testing.expectEqual(Color.magenta, s.at(0, 2).fg); // row over column
    try testing.expectEqual(Color.magenta, s.at(x1, 2).fg); // row over table
    try testing.expectEqual(Color.red, s.at(0, 3).fg); // column over table
    try testing.expectEqual(Color.blue, s.at(x1, 3).fg); // table alone
    // row 0 is the cursor row: accent ink whatever its column style says
    try testing.expectEqual(s.theme.color(.accent), s.at(0, 1).fg);
}

test "TableView style: header_style inks and fills the header only" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]Column{.{ .title = "Name", .width = 6 }};
    const rows = [_][]const []const u8{ &.{"alpha"}, &.{"beta"} };
    var tbl = try TableView.init(arena.allocator(), &cols, &rows);
    tbl.header_style = .{ .fg = .magenta, .bg = .cyan };
    var s = try tableCells(&tbl);
    defer s.deinit(testing.allocator);
    try testing.expectEqual(Color.magenta, s.at(0, 0).fg);
    try testing.expectEqual(Color.cyan, s.at(0, 0).bg);
    try testing.expect(s.at(0, 2).fg != Color.magenta);
    try testing.expect(s.at(0, 2).bg != Color.cyan);
}

test "TableView style: pixels: row over column over table, header_style on the header only" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]Column{ .{ .title = "Name", .width = 6, .style = .{ .fg = .red } }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "alpha", "12" }, &.{ "beta", "34" }, &.{ "gamma", "56" } };
    var tbl = try TableView.init(arena.allocator(), &cols, &rows);
    tbl.row_style = rowTwoMagenta;
    tbl.header_style = .{ .fg = .white };
    tbl.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 120 };
    var ps = try PixelSurface.init(testing.allocator, 200, 120);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 120 });
    tbl.control.paint(&painter, tbl.control.rect, &pxt.native_theme);
    const lh: u32 = ps.metrics.line_height;
    const hdr = pxSpan(&ps, pxt.rgbaOf(.white, false)).?;
    const red = pxSpan(&ps, pxt.rgbaOf(.red, false)).?;
    const row = pxSpan(&ps, pxt.rgbaOf(.magenta, false)).?;
    try testing.expect(red[0] > hdr[1] and row[0] > hdr[1]); // header above every data row
    try testing.expect(row[1] - row[0] >= lh / 2); // row 1 drew its colour
}

test "TableView: displayRow is the inverse of sortedRow, identity unsorted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rows = [_][]const []const u8{ &.{ "a", "12" }, &.{ "b", "340" }, &.{ "c", "7" } };
    var tbl = try TableView.init(arena.allocator(), &sample_cols, &rows);
    try testing.expectEqual(@as(usize, 1), tbl.displayRow(.at(1)).index());
    tbl.clickHeader(1);
    tbl.clickHeader(1);
    for (0..3) |d| try testing.expectEqual(d, tbl.displayRow(tbl.sortedRow(.at(d))).index());
    try testing.expectEqual(@as(usize, 0), tbl.displayRow(.at(2)).index()); // "7" sorts first, descending as text
}
