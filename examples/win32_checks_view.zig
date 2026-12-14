//! The "Win32 checks" pages of `win32_gallery` — the real-Windows validation checklist (tracker 01M8QEP4K)
//! as a prism program: every item testable from prism is reachable here, each with a one-line instruction
//! and an on-screen EVENT LOG (`log_area`, the bottom pane the host mounts) showing what fired and how often.
//!
//! Projection-agnostic and host-tested like `gallery_view.zig`: it imports ONLY `prism`, never the backend.
//! The two host-only seams are plain data the host wires in three lines (see `win32_gallery.zig`):
//!   - `layer`    : the `OverlayLayer` the menus / popups / the Repl's completion popup are pushed on
//!                  (`Window.setOverlay(&view.layer)`); open IS the push, close IS the entry leaving the layer.
//!   - `tickHook` : the per-tick hook (`Window.on_tick`), which closes the menu from code on a timer
//!                  (checklist 5) and logs overlay open/close and cursor changes it observes.
//! Capabilities are runtime state of the ContextMenu itself (`invoke_caps`, read at every open), so the
//! "grant the cap" checkbox needs nothing from the window.
//!
//! Items 9 (trk-gui) and 19 are not in-program; the first page says so.

const std = @import("std");
const prism = @import("prism");

const Control = prism.Control;
const Track = prism.Track;

/// The cap the gated menu row demands; the checkbox grants/revokes it by swapping `menu.invoke_caps`.
pub const GATED_CAP: prism.Cap = @fromBackingInt(@intCast(7));
const cap_held = [_]prism.Cap{GATED_CAP};

/// Per-row fire counters (checklist 4: a chosen row fires ONCE). Index = `Row`.
pub const Row = enum(u8) { leaf, gated, child1, child2 };
const ROWS = @typeInfo(Row).@"enum".field_names.len;
const row_names = [ROWS][]const u8{ "Leaf", "Gated (needs cap)", "Child 1", "Child 2" };

const LogArea = prism.TextAreaTyped(6144);

// ── static data ─────────────────────────────────────────────────────────────────────────────────────

fn labels(comptime prefix: []const u8, comptime n: usize) [n][]const u8 {
    @setEvalBranchQuota(100_000);
    var out: [n][]const u8 = undefined;
    for (&out, 0..) |*s, i| s.* = std.fmt.comptimePrint("{s}{d:0>3}", .{ prefix, i });
    return out;
}

const LIST_N = 60;
const items_a: [LIST_N][]const u8 = labels("alpha-", LIST_N);
const items_b: [12][]const u8 = labels("beta-", 12);
const combo_a = [_][]const u8{ "Apples", "Oranges", "Bananas", "Grapes" };
const combo_b = [_][]const u8{ "Red", "Green", "Blue" };
const leaf_labels: [12][]const u8 = labels("leaf-", 12);
const candidates = [_][]const u8{ "alpha", "alpine", "beta", "gamma", "delta" };

const TABLE_ROWS = 60;
const table_cols = [_]prism.Column{ .{ .title = "Row", .width = 10 }, .{ .title = "Value", .width = 10 } };

const sb_short = "fit: ok";
const sb_long = "fit: this text is much longer than the short one";
const sb_units = "units: 14 - this text overflows its fixed width";
const sb_last = "last pane: a long message that cannot fit in what is left of the bar, so it must truncate (hover for a tip)";

/// The cursor targets the "move from code" buttons use (far enough down that the reveal is visible).
pub const TABLE_TARGET: usize = 45;
pub const TREE_TARGET: usize = 30;
pub const LIST_TARGET: usize = 50;

// ── layout plumbing ─────────────────────────────────────────────────────────────────────────────────

const one_col = [_]Track{.{ .star = 1 }};
const trio_cols = [_]Track{ .{ .star = 1 }, .{ .star = 1 }, .{ .star = 1 } };
const trio_rows = [_]Track{.{ .star = 1 }};
const trio_pos = [_]prism.GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, .{ .row = 0, .col = 2 } };

/// A one-column page whose row `i` is `units[i]` layout units tall (one child per row).
fn Page(comptime units: []const u16) type {
    return struct {
        const Self = @This();
        const rows: [units.len]Track = blk: {
            var r: [units.len]Track = undefined;
            for (&r, units) |*t, u| t.* = .{ .fixed = u };
            break :blk r;
        };
        kids: [units.len]*Control = undefined,
        pos: [units.len]prism.GridPos = undefined,
        grid: prism.Grid = undefined,

        fn build(self: *Self, items: [units.len]*Control) !void {
            self.kids = items;
            for (&self.pos, 0..) |*p, i| p.* = .{ .row = @intCast(i), .col = 0 };
            self.grid = try prism.Grid.init(&one_col, &Self.rows, &self.kids, &self.pos);
        }
    };
}

const MenusPage = Page(&.{ 1, 1, 2, 1, 1, 1, 2, 1, 1, 1, 8, 1 });
const BarsPage = Page(&.{ 1, 1, 2, 2, 1, 1, 1, 2, 2, 1, 1, 2, 4 });
const SplitPage = Page(&.{ 1, 1, 9, 1, 9 });
const ScrollPage = Page(&.{ 1, 1, 9, 1, 6, 1, 5 });
const CursorPage = Page(&.{ 1, 1, 9, 2, 1, 1, 1, 6, 2, 1 });

const HROW_MAX = 5;
const HRow = struct {
    kids: [HROW_MAX]*Control = undefined,
    sp: prism.StackPanel = undefined,
};

/// An action whose handler recovers the `*ChecksView` from the button's `control.ctx` and calls `f`.
fn actFor(comptime f: fn (*ChecksView) void) []const prism.Action {
    const S = struct {
        const a = [_]prism.Action{.{ .verb = .invoke, .handler = trampoline }};
        fn trampoline(_: *Control, ctx: ?*anyopaque) void {
            f(@ptrCast(@alignCast(ctx.?)));
        }
    };
    return &S.a;
}

const RowTag = struct { view: *ChecksView, row: Row };

// ── the view ────────────────────────────────────────────────────────────────────────────────────────

pub const ChecksView = struct {
    /// The overlay layer every floating thing here is pushed on; the host binds it to the window.
    layer: prism.OverlayLayer = .{},
    /// The on-screen event log (read-only, tail-following); the host mounts it under the tab control.
    log_area: LogArea = undefined,
    log_n: u32 = 0,

    // pools (filled by `init`; a pool overrun is an index panic caught by the init test)
    tb: [40]prism.TextBlock = undefined,
    n_tb: usize = 0,
    sep: [10]prism.Separator = undefined,
    n_sep: usize = 0,
    btn: [20]prism.Button = undefined,
    n_btn: usize = 0,
    hrow: [8]HRow = undefined,
    n_hrow: usize = 0,

    // pages
    menus: MenusPage = undefined,
    bars: BarsPage = undefined,
    split: SplitPage = undefined,
    scroll: ScrollPage = undefined,
    cursor: CursorPage = undefined,

    // ── 1-5 ContextMenu ──
    menu: prism.ContextMenu = undefined,
    cascade: prism.ContextMenu.Cascade(3) = .{},
    menu_items: [4]prism.ContextMenuItem = undefined,
    sub_items: [2]prism.ContextMenuItem = undefined,
    row_tags: [ROWS]RowTag = undefined,
    /// How many times each row's action fired (the "fires once" proof).
    fires: [ROWS]u32 = @splat(0),
    cap_chk: prism.Checkbox = undefined,
    cap_granted: bool = false,
    menu_was_open: bool = false,
    close_armed: bool = false,
    /// The tick that started the 3 s close countdown (null until the first tick after arming).
    armed_at: ?prism.Instant = null,
    /// Closes requested from code (the EndMenu-from-outside check), whether or not a menu was up.
    code_closes: u32 = 0,

    // ── 6-8 Popup + Repl ──
    popup_body: prism.TextBlock = undefined,
    popup: prism.Popup = undefined,
    popup_was_open: bool = false,
    repl: prism.Repl = undefined,
    completion: prism.CompletionPopup = undefined,
    repl_pop_was_open: bool = false,
    repl_evals: u32 = 0,

    // ── 10 StatusBar ──
    sb_panes: [3][]const u8 = .{ sb_units, sb_short, sb_last },
    sb_sizes: [3]prism.StatusBar.PaneWidth = .{ .{ .units = 14 }, .fit, .{ .units = 0 } },
    status: prism.StatusBar = undefined,
    sb_long_on: bool = false,

    // ── 11 SplitViews ──
    sp_tbl: prism.TableView = undefined,
    sp_ta_r: prism.TextArea = undefined,
    sp_h: prism.SplitView = undefined,
    sp_lst: prism.List = undefined,
    sp_ta_b: prism.TextArea = undefined,
    sp_v: prism.SplitView = undefined,

    // ── 12 masked TextInput, 18 typing ──
    mask_in: prism.TextInput = undefined,
    mask_on: bool = true,
    mask_changes: u32 = 0,
    mask_len: usize = 0,
    ti: prism.TextInput = undefined,
    ti_changes: u32 = 0,
    ta: prism.TextArea = undefined,
    ta_changes: u32 = 0,

    // ── 13 controls inside a ScrollViewer ──
    sv13_tv_kids: [3]prism.TreeNode = undefined,
    sv13_tv_roots: [2]prism.TreeNode = undefined,
    sv13_tv: prism.TreeView = undefined,
    sv13_tbl: prism.TableView = undefined,
    sv13_slider: prism.Slider = undefined,
    sv13_nud: prism.NumericUpDown = undefined,
    sv13_btn: prism.Button = undefined,
    sv13_kids: [9]*Control = undefined,
    sv13_panel: prism.StackPanel = undefined,
    sv13: prism.ScrollViewer = undefined,
    slider_changes: u32 = 0,
    nud_changes: u32 = 0,
    themed_clicks: u32 = 0,

    // ── 14 List paging ──
    sh_lst: prism.List = undefined,
    sh_kids: [3]*Control = undefined,
    sh_panel: prism.StackPanel = undefined,
    sh: prism.ScrollViewer = undefined,
    lone_lst: prism.List = undefined,
    lone: prism.ScrollViewer = undefined,

    // ── 15 cursors from code, lazy tree; 16 setItems / dblclick; 17 combo ──
    c_tbl: prism.TableView = undefined,
    /// 20 row context menu: the "Copy ID" menu the table's `on_context` pushes, and the data row it was opened for.
    ctx_menu: prism.ContextMenu = undefined,
    ctx_items: [1]prism.ContextMenuItem = undefined,
    ctx_row: ?prism.DataRow = null,
    ctx_requests: u32 = 0,
    /// 20 the tree's "Copy label" menu and the node it was opened for.
    tctx_menu: prism.ContextMenu = undefined,
    tctx_items: [1]prism.ContextMenuItem = undefined,
    tctx_node: ?*prism.TreeNode = null,
    tctx_requests: u32 = 0,
    /// 20 Ctrl+C: the table's and tree's own `on_keystroke`, which the copy handlers wrap (the chord goes to the wrapper first).
    tbl_keys: ?*const fn (*Control, prism.Keystroke) bool = null,
    tv_keys: ?*const fn (*Control, prism.Keystroke) bool = null,
    c_tv_roots: [5]prism.TreeNode = undefined,
    c_tv_groups: [4][12]prism.TreeNode = undefined,
    c_tv_placeholder: [1]prism.TreeNode = undefined,
    c_tv_lazy: [3]prism.TreeNode = undefined,
    c_tv: prism.TreeView = undefined,
    c_tv_filled: bool = false,
    c_lst: prism.List = undefined,
    c_trio_kids: [3]*Control = undefined,
    c_trio: prism.Grid = undefined,
    combo: prism.ComboBox = undefined,
    items_swapped: bool = false,
    confirms: u32 = 0,
    expands: u32 = 0,
    /// Last cursor values the log has accounted for (a code move records its own, so only a USER move logs from the poll).
    w_c_tbl: usize = 0,
    w_c_tv: usize = 0,
    w_c_lst: ?usize = null,
    w_sv_tbl: usize = 0,
    w_sv_tv: usize = 0,
    ticks: u64 = 0,

    // ── event log ──

    /// Append one numbered line to the on-screen log.
    pub fn logf(self: *ChecksView, comptime fmt: []const u8, args: anytype) void {
        var buf: [112]u8 = undefined;
        self.log_n += 1;
        const head = std.mem.print(&buf, "{d:0>3} ", .{self.log_n}) catch unreachable;
        const body = std.mem.print(buf[head.len..], fmt, args) catch buf[head.len..];
        self.log_area.appendLine(buf[0 .. head.len + body.len]);
    }

    /// The newest log line (tests read it).
    pub fn lastLog(self: *const ChecksView) []const u8 {
        return self.log_area.lastLine();
    }

    // ── construction helpers ──

    fn text(self: *ChecksView, s: []const u8) *Control {
        const t = &self.tb[self.n_tb];
        self.n_tb += 1;
        t.* = prism.TextBlock.init(s);
        return &t.control;
    }

    fn rule(self: *ChecksView) *Control {
        const s = &self.sep[self.n_sep];
        self.n_sep += 1;
        s.* = prism.Separator.init(.horizontal);
        return &s.control;
    }

    fn button(self: *ChecksView, label: []const u8, comptime f: fn (*ChecksView) void) *Control {
        const b = &self.btn[self.n_btn];
        self.n_btn += 1;
        b.* = prism.Button.init(label, actFor(f));
        b.control.ctx = self;
        return &b.control;
    }

    fn row(self: *ChecksView, items: []const *Control) *Control {
        const h = &self.hrow[self.n_hrow];
        self.n_hrow += 1;
        @memcpy(h.kids[0..items.len], items);
        h.sp = prism.StackPanel.init(h.kids[0..items.len]);
        h.sp.orientation = .horizontal;
        return &h.sp.control;
    }

    fn rows(alloc: std.mem.Allocator, n: usize, tag: []const u8) ![]const []const []const u8 {
        const out = try alloc.alloc([]const []const u8, n);
        for (out, 0..) |*r, i| {
            const cells = try alloc.alloc([]const u8, 2);
            cells[0] = try alloc.print("{s}-{d:0>3}", .{ tag, i });
            cells[1] = try alloc.print("value {d}", .{i * 7});
            r.* = cells;
        }
        return out;
    }

    fn tagFor(self: *ChecksView, r: Row) *RowTag {
        return &self.row_tags[@backingInt(r)];
    }

    /// Build every page in place. `alloc` backs the List/TreeView/TableView/ScrollViewer internals (an
    /// arena that outlives the window, like `GalleryScene.init`'s). `self` must never move afterwards.
    pub fn init(self: *ChecksView, alloc: std.mem.Allocator) !void {
        // The caller may hand uninitialised memory (`alloc.create`), so every defaulted field is set here.
        self.layer = .{};
        self.cascade = .{};
        self.n_tb = 0;
        self.n_sep = 0;
        self.n_btn = 0;
        self.n_hrow = 0;
        self.fires = @splat(0);
        self.cap_granted = false;
        self.menu_was_open = false;
        self.close_armed = false;
        self.armed_at = null;
        self.code_closes = 0;
        self.popup_was_open = false;
        self.repl_pop_was_open = false;
        self.repl_evals = 0;
        self.sb_panes = .{ sb_units, sb_short, sb_last };
        self.sb_sizes = .{ .{ .units = 14 }, .fit, .{ .units = 0 } };
        self.sb_long_on = false;
        self.mask_on = true;
        self.mask_changes = 0;
        self.mask_len = 0;
        self.ti_changes = 0;
        self.ta_changes = 0;
        self.slider_changes = 0;
        self.nud_changes = 0;
        self.themed_clicks = 0;
        self.confirms = 0;
        self.expands = 0;
        self.ticks = 0;
        self.log_area.initInPlace();
        self.log_area.follow_tail = true;
        self.log_area.read_only = true;
        self.log_n = 0;
        self.log_area.appendLine("event log - each check below says what to do; what fires shows up here");

        try self.initMenus();
        try self.initBars();
        try self.initSplit(alloc);
        try self.initScroll(alloc);
        try self.initCursor(alloc);
        self.logf("ready: 5 pages (Menus, Bars, Split, Scroll, Cursor); on_tick not seen yet", .{});
    }

    fn initMenus(self: *ChecksView) !void {
        // The menu: leaf, cap-gated leaf, separator, branch with two children. Every action carries its row tag.
        for (&self.row_tags, 0..) |*t, i| t.* = .{ .view = self, .row = @fromBackingInt(@intCast(i)) };
        self.sub_items = .{
            .{ .menu_item = .{ .label = "Child &1", .action = menuFire, .ctx = self.tagFor(.child1) } },
            .{ .menu_item = .{ .label = "Child &2", .action = menuFire, .ctx = self.tagFor(.child2) } },
        };
        self.menu_items = .{
            .{ .menu_item = .{ .label = "&Leaf", .action = menuFire, .ctx = self.tagFor(.leaf) } },
            .{ .menu_item = .{ .label = "&Gated (needs cap)", .action = menuFire, .ctx = self.tagFor(.gated) }, .cap = GATED_CAP },
            .{ .menu_item = .{ .separator = true } },
            .{ .menu_item = .{ .label = "&More" }, .sub_items = &self.sub_items },
        };
        self.menu = prism.ContextMenu.init(&self.menu_items);
        self.menu.submenu = self.cascade.hook();

        self.cap_chk = prism.Checkbox.init("grant cap", false);
        self.cap_chk.on_change = onCapChange;
        self.cap_chk.control.ctx = self;

        self.popup_body = prism.TextBlock.init("Popup: click the window's client area to dismiss me");
        self.popup = prism.Popup.init(&self.popup_body.control);

        self.completion = prism.CompletionPopup.init(&candidates);
        self.repl = prism.Repl.init();
        self.repl.setPrompt("> ");
        self.repl.appendLine("type 'a' or 'b' then press Tab: the completion popup must sit on the caret row");
        self.repl.control.ctx = self;
        self.repl.on_eval = onReplEval;
        self.repl.popup = .{ .popup = &self.completion, .layer = &self.layer };
        self.repl.on_candidates = onReplCandidates;

        try self.menus.build(.{
            self.text("[1-5] ContextMenu: 'Open menu' must show an OS menu once. Choose Leaf: log shows fire count 1 (never 2)."),
            self.text("Gated is gray until 'grant cap' is checked (then choosable). Separator and More > Child 1/2 cascade; Esc closes."),
            self.row(&.{
                self.button("Open menu", openMenu),
                &self.cap_chk.control,
                self.button("Arm: close menu in 3 s", armClose),
                self.button("Open + close in 3 s", openAndArm),
            }),
            self.rule(),
            self.text("[6/7] Popup: 'Push popup' shows a no-activate popup; the window keeps focus (title bar stays active)."),
            self.text("Click the window's client area: the popup must close (log: 'popup left the layer'); no orphan window stays."),
            self.row(&.{self.button("Push popup", pushPopup)}),
            self.rule(),
            self.text("[8] Repl (below): type 'a' + Tab - candidate popup lands on the Repl's caret row, Esc/Enter still reach the Repl."),
            self.text("Repl evals and popup open/close are logged. Page 'Lists/Nav' of the gallery also has a plain Repl."),
            &self.repl.control,
            self.text("[9] and [19] are not testable here (19 = trk-gui --mode native). [4]: log lines count every fire per row."),
        });
    }

    fn initBars(self: *ChecksView) !void {
        self.status = prism.StatusBar.initSized(&self.sb_panes, &self.sb_sizes);

        self.mask_in = prism.TextInput.init();
        self.mask_in.setMask(true);
        self.mask_in.on_change = onMaskChange;
        self.mask_in.control.ctx = self;

        self.ti = prism.TextInput.init();
        self.ti.on_change = onTiChange;
        self.ti.control.ctx = self;
        self.ta = prism.TextArea.init();
        self.ta.on_change = onTaChange;
        self.ta.control.ctx = self;

        try self.bars.build(.{
            self.text("[10] StatusBar: pane 1 is units (14) and always truncates - hover it: a tooltip with its full text is expected; pane 2 is .fit - it must exactly hold its text; no clipping, no gap."),
            self.text("Press short/long: pane 2 re-fits. The last pane fills the rest and truncates only when the window is narrow (then it has a tooltip too)."),
            &self.status.control,
            self.row(&.{ self.button("fit: short", fitShort), self.button("fit: long", fitLong) }),
            self.rule(),
            self.text("[12] Masked TextInput: type here - dots/stars, never the text; log counts on_change and shows the LENGTH only."),
            self.text("'Toggle mask' flips it live (setMask): the glyph must match a created-masked field; text stays as typed."),
            &self.mask_in.control,
            self.row(&.{ self.button("Toggle mask", toggleMask), self.button("Clear text", clearMask) }),
            self.rule(),
            self.text("[18] Typing reads back: type in the TextInput and the TextArea; log shows one on_change per keystroke; caret stays."),
            &self.ti.control,
            &self.ta.control,
        });
    }

    fn initSplit(self: *ChecksView, alloc: std.mem.Allocator) !void {
        self.sp_tbl = try prism.TableView.init(alloc, &table_cols, try rows(alloc, 12, "split"));
        self.sp_ta_r = prism.TextArea.init();
        self.sp_ta_r.appendLine("right pane (TextArea): drag the sash; it must stop at min_pane");
        self.sp_h = prism.SplitView.init(&self.sp_tbl.control, &self.sp_ta_r.control);
        self.sp_h.min_pane = 12;

        self.sp_lst = try prism.List.init(alloc, &items_a);
        self.sp_ta_b = prism.TextArea.init();
        self.sp_ta_b.appendLine("bottom pane (TextArea) of the STACKED split");
        self.sp_v = prism.SplitView.init(&self.sp_lst.control, &self.sp_ta_b.control);
        self.sp_v.orientation = .vertical;
        self.sp_v.min_pane = 3;

        try self.split.build(.{
            self.text("[11] SplitView over native controls (TableView | TextArea): resize cursor over the sash; drag; stops at min_pane (12)."),
            self.text("Also: Alt-Tab mid-drag ends cleanly; click the sash then Left/Right nudges; sash hides when you leave this tab."),
            &self.sp_h.control,
            self.text("Stacked split (List over TextArea, min_pane 3): north-south cursor, drag, Up/Down nudge after a click."),
            &self.sp_v.control,
        });
    }

    fn initScroll(self: *ChecksView, alloc: std.mem.Allocator) !void {
        self.sv13_tv_kids = .{ .{ .label = "child-a" }, .{ .label = "child-b" }, .{ .label = "child-c" } };
        self.sv13_tv_roots = .{
            .{ .label = "branch (expand me)", .children = &self.sv13_tv_kids, .expanded = true },
            .{ .label = "leaf" },
        };
        self.sv13_tv = try prism.TreeView.init(alloc, &self.sv13_tv_roots);
        self.sv13_tbl = try prism.TableView.init(alloc, &table_cols, try rows(alloc, 6, "sv"));
        self.sv13_slider = try prism.Slider.init(.{ .min = 0, .max = 100, .step = 5, .value = 30 });
        self.sv13_slider.on_change = onSlider;
        self.sv13_slider.control.ctx = self;
        self.sv13_nud = try prism.NumericUpDown.init(.{ .min = 0, .max = 50, .step = 1, .value = 10 });
        self.sv13_nud.on_change = onNud;
        self.sv13_nud.control.ctx = self;
        self.sv13_btn = prism.Button.init("themed owner-draw button", actFor(themedClick));
        self.sv13_btn.control.ctx = self;
        self.sv13_btn.theme = prism.default_theme;
        self.sv13_kids = .{
            self.text("scroll content top"),
            &self.sv13_tv.control,
            &self.sv13_tbl.control,
            &self.sv13_slider.control,
            &self.sv13_nud.control,
            &self.sv13_btn.control,
            self.text("scroll content: filler row 1"),
            self.text("scroll content: filler row 2"),
            self.text("scroll content bottom"),
        };
        self.sv13_panel = prism.StackPanel.init(&self.sv13_kids);
        self.sv13 = prism.ScrollViewer.init(alloc, &self.sv13_panel.control);
        self.sv13.show_scrollbar = true;

        self.sh_lst = try prism.List.init(alloc, &items_a);
        self.sh_kids = .{ self.text("shared ScrollViewer: List below, more content after it"), &self.sh_lst.control, self.text("--- end of shared content ---") };
        self.sh_panel = prism.StackPanel.init(&self.sh_kids);
        self.sh = prism.ScrollViewer.init(alloc, &self.sh_panel.control);
        self.sh.show_scrollbar = true;

        self.lone_lst = try prism.List.init(alloc, &items_a);
        self.lone = prism.ScrollViewer.init(alloc, &self.lone_lst.control);
        self.lone.show_scrollbar = true;

        self.w_sv_tbl = self.sv13_tbl.row_cursor.index();
        self.w_sv_tv = self.sv13_tv.cursor;

        try self.scroll.build(.{
            self.text("[13] Controls inside a ScrollViewer (content taller than viewport): select tree/table rows, drag slider, spin the"),
            self.text("number box, click the themed button; each reaches the log; the scroll bars still scroll the content."),
            &self.sv13.control,
            self.text("[14] List sharing a ScrollViewer (above): click a row, PgUp/PgDn page by the viewport; caret stays right."),
            &self.sh.control,
            self.text("A LONE List in a ScrollViewer (below) scrolls itself natively: keyboard + wheel, no host scroll bar."),
            &self.lone.control,
        });
    }

    fn initCursor(self: *ChecksView, alloc: std.mem.Allocator) !void {
        self.c_tbl = try prism.TableView.init(alloc, &table_cols, try rows(alloc, TABLE_ROWS, "row"));
        self.c_tbl.control.ctx = self;
        self.c_tbl.on_context = onTableContext;
        self.tbl_keys = self.c_tbl.control.on_keystroke;
        self.c_tbl.control.on_keystroke = onTableKey;
        self.ctx_items = .{.{ .menu_item = .{ .label = "Copy &ID", .action = copyId, .ctx = self } }};
        self.ctx_menu = prism.ContextMenu.init(&self.ctx_items);
        self.ctx_menu.right_button_activates = true; // the classic context-menu convention: a right-click on 'Copy ID' runs it
        self.ctx_row = null;
        self.ctx_requests = 0;

        // Tree: root 0 is LAZY (a placeholder child, filled by on_expand); roots 1..4 are expanded groups of 12.
        self.c_tv_placeholder = .{.{ .label = "(placeholder - expand fills me)" }};
        self.c_tv_lazy = .{ .{ .label = "lazy child 1" }, .{ .label = "lazy child 2" }, .{ .label = "lazy child 3" } };
        self.c_tv_roots[0] = .{ .label = "lazy node (expand me)", .children = &self.c_tv_placeholder };
        const group_names = [4][]const u8{ "group A", "group B", "group C", "group D" };
        for (&self.c_tv_groups, 0..) |*g, gi| {
            for (g, 0..) |*n, i| n.* = .{ .label = leaf_labels[i] };
            self.c_tv_roots[gi + 1] = .{ .label = group_names[gi], .children = g, .expanded = true };
        }
        self.c_tv = try prism.TreeView.init(alloc, &self.c_tv_roots);
        self.c_tv.on_expand = onExpand;
        self.c_tv.on_expand_ctx = self;
        self.c_tv.control.ctx = self;
        self.c_tv.on_context = onTreeContext;
        self.tctx_items = .{.{ .menu_item = .{ .label = "Copy &label", .action = copyLabel, .ctx = self } }};
        self.tctx_menu = prism.ContextMenu.init(&self.tctx_items);
        self.tctx_menu.right_button_activates = true;
        self.tctx_node = null;
        self.tctx_requests = 0;
        self.c_tv_filled = false;
        self.tv_keys = self.c_tv.control.on_keystroke;
        self.c_tv.control.on_keystroke = onTreeKey;

        // List: starts with NO selection (item 15); double-click / Enter confirms (item 16).
        self.c_lst = try prism.List.init(alloc, &items_a);
        self.c_lst.on_confirm = onConfirm;
        self.c_lst.control.ctx = self;

        self.combo = prism.ComboBox.initNamed("fruit", &combo_a);
        self.combo.on_change = onCombo;
        self.combo.control.ctx = self;

        self.c_trio_kids = .{ &self.c_tbl.control, &self.c_tv.control, &self.c_lst.control };
        self.c_trio = try prism.Grid.init(&trio_cols, &trio_rows, &self.c_trio_kids, &trio_pos);

        self.w_c_tbl = self.c_tbl.row_cursor.index();
        self.w_c_tv = self.c_tv.cursor;
        self.w_c_lst = self.c_lst.selectedIndex();
        self.items_swapped = false;

        try self.cursor.build(.{
            self.text("[15] Cursor from code: the buttons move the table / tree / list cursor to a row far down; it must highlight AND scroll in."),
            self.text("No change event may echo for a code move (log says 'from code'). The list starts with NO selection. Expand the lazy node."),
            &self.c_trio.control,
            self.row(&.{ self.button("Table cursor -> row 45", moveTable), self.button("Tree cursor -> row 30", moveTree), self.button("List select -> row 50", moveList) }),
            self.rule(),
            self.text("[16] 'Swap items' calls List.setItems + ComboBox.setItems with another set; double-click a list row: log has its text."),
            self.text("[17] ComboBox (below): the dropdown must open and show its items, with AND without the manifest (see the no-manifest exe)."),
            &self.combo.control,
            self.row(&.{self.button("Swap items (List + ComboBox)", swapItems)}),
            self.text("[20] Right-click a row of the table above (or select one and press the Menu key / Shift+F10): 'Copy ID' puts its id on the clipboard (a right-click on the open 'Copy ID' menu runs it too: this menu sets right_button_activates). The cursor-page tree does the same: right-click a node or press Shift+F10 on the cursor node for 'Copy label'; blank space below the last node opens nothing. Ctrl+C in the cursor-page table or tree copies the cursor row."),
        });
    }

    /// Every page, in tab order, for the host's `GalleryScene.addPage`.
    pub const Tab = struct { title: []const u8, content: *Control };
    pub fn tabs(self: *ChecksView) [5]Tab {
        return .{
            .{ .title = "W32 Menus", .content = &self.menus.grid.control },
            .{ .title = "W32 Bars", .content = &self.bars.grid.control },
            .{ .title = "W32 Split", .content = &self.split.grid.control },
            .{ .title = "W32 Scroll", .content = &self.scroll.grid.control },
            .{ .title = "W32 Cursor", .content = &self.cursor.grid.control },
        };
    }

    // ── handlers: menus / popups ──

    fn menuFire(ctx: ?*anyopaque) void {
        const tag: *RowTag = @ptrCast(@alignCast(ctx.?));
        const v = tag.view;
        const i = @backingInt(tag.row);
        v.fires[i] += 1;
        v.logf("menu: '{s}' fired (count {d})", .{ row_names[i], v.fires[i] });
    }

    fn onCapChange(_: *Control, checked: bool, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.setCap(checked);
    }

    /// Grant or revoke the cap the gated row needs (read at the next open).
    pub fn setCap(self: *ChecksView, grant: bool) void {
        self.cap_granted = grant;
        self.menu.invoke_caps = if (grant) .{ .held = &cap_held } else .{};
        self.logf("cap {s}: the Gated row is {s} the next time the menu opens", .{ if (grant) "GRANTED" else "revoked", if (grant) "enabled in" else "grayed on" });
    }

    fn openMenu(self: *ChecksView) void {
        self.openMenuNow();
    }

    /// Open the menu under its button (idempotent while open).
    pub fn openMenuNow(self: *ChecksView) void {
        if (self.layer.contains(&self.menu.control)) {
            self.logf("menu: already open (push ignored)", .{});
            return;
        }
        self.menu.resetForOpen();
        const b = &self.menus.kids[2].rect; // the button row's rect: anchor under it
        self.menu.open(&self.layer, null, b.x, b.y +| b.h) catch |e| {
            self.logf("menu: open failed ({s})", .{@errorName(e)});
            return;
        };
        self.logf("menu: pushed on the layer (cap {s}); an OS menu must appear exactly once", .{if (self.cap_granted) "granted" else "not granted"});
    }

    fn armClose(self: *ChecksView) void {
        self.close_armed = true;
        self.armed_at = null; // set from the next tick's clock
        self.logf("timer armed: the menu closes from code 3 s after the next tick - open it now", .{});
    }

    fn openAndArm(self: *ChecksView) void {
        self.openMenuNow();
        self.armClose();
    }

    /// Close the menu from code, from outside its modal loop (checklist 5).
    pub fn closeMenuFromCode(self: *ChecksView) void {
        const was = self.layer.contains(&self.menu.control);
        self.menu.closeCascade();
        self.code_closes += 1;
        self.logf("closed from code (menu was {s}); EndMenu must dismiss it", .{if (was) "OPEN" else "not open"});
    }

    fn pushPopup(self: *ChecksView) void {
        if (self.layer.contains(&self.popup.control)) {
            self.logf("popup: already open", .{});
            return;
        }
        const b = &self.menus.kids[6].rect;
        self.popup.openIn(&self.layer, null, b.x, b.y +| b.h, self.menus.kids[6].last_ctx orelse prism.layout.cell) catch |e| {
            self.logf("popup: open failed ({s})", .{@errorName(e)});
            return;
        };
        self.logf("popup: pushed; click the client area to light-dismiss it", .{});
    }

    fn onReplEval(_: *Control, cmd: []const u8, ctx: ?*anyopaque) ?[]const u8 {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.repl_evals += 1;
        v.logf("repl: eval #{d} '{s}'", .{ v.repl_evals, cmd[0..@min(cmd.len, 40)] });
        return null;
    }

    fn onReplCandidates(_: *Control, _: []const u8, _: ?*anyopaque) ?[]const []const u8 {
        return &candidates;
    }

    // ── handlers: bars ──

    fn fitShort(self: *ChecksView) void {
        self.setFit(false);
    }
    fn fitLong(self: *ChecksView) void {
        self.setFit(true);
    }
    /// Change the `.fit` pane's text (short/long); it re-fits at the next layout.
    pub fn setFit(self: *ChecksView, long: bool) void {
        self.sb_long_on = long;
        self.sb_panes[1] = if (long) sb_long else sb_short;
        self.status.control.invalidate(.measure);
        self.logf("statusbar: fit pane text now {s}", .{if (long) "LONG" else "short"});
    }

    fn toggleMask(self: *ChecksView) void {
        self.mask_on = !self.mask_on;
        self.mask_in.setMask(self.mask_on);
        self.logf("mask: now {s} (text length {d})", .{ if (self.mask_on) "ON" else "off", self.mask_in.ed.len });
    }
    fn clearMask(self: *ChecksView) void {
        self.mask_in.setText("");
        self.logf("mask: text cleared from code", .{});
    }
    fn onMaskChange(_: *Control, txt: []const u8, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.mask_changes += 1;
        v.mask_len = txt.len;
        v.logf("masked input: on_change #{d}, length {d}", .{ v.mask_changes, txt.len });
    }
    fn onTiChange(_: *Control, txt: []const u8, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.ti_changes += 1;
        v.logf("text input: on_change #{d}, length {d}", .{ v.ti_changes, txt.len });
    }
    fn onTaChange(_: *Control, _: []const u8, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.ta_changes += 1;
        v.logf("text area: on_change #{d}, {d} line(s)", .{ v.ta_changes, v.ta.lineCount() });
    }

    // ── handlers: scroll page ──

    fn onSlider(_: *Control, value: f32, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.slider_changes += 1;
        v.logf("slider (in ScrollViewer): {d:.0} (change #{d})", .{ value, v.slider_changes });
    }
    fn onNud(_: *Control, value: f32, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.nud_changes += 1;
        v.logf("number box (in ScrollViewer): {d:.0} (change #{d})", .{ value, v.nud_changes });
    }
    fn themedClick(self: *ChecksView) void {
        self.themed_clicks += 1;
        self.logf("themed owner-draw button (in ScrollViewer): click #{d}", .{self.themed_clicks});
    }

    // ── handlers: cursor page ──

    fn moveTable(self: *ChecksView) void {
        self.c_tbl.setRowCursor(.at(TABLE_TARGET));
        self.w_c_tbl = self.c_tbl.row_cursor.index();
        self.logf("table cursor moved from code to row {d} (no echo expected)", .{self.w_c_tbl});
    }
    /// The table's `on_context` (a right-click or the Menu key, native and cell/pixel alike): a row opens the "Copy ID" menu at the point;
    /// the header or the blank area (a null row) opens none, and logs it.
    fn onTableContext(_: *Control, hit: ?prism.DataRow, x: u16, y: u16, ctx: ?*anyopaque) void {
        const self: *ChecksView = @ptrCast(@alignCast(ctx.?));
        self.ctx_requests += 1;
        const r = hit orelse {
            self.logf("table context request #{d}: no row at ({d},{d}) - no menu", .{ self.ctx_requests, x, y });
            return;
        };
        self.ctx_row = r;
        self.logf("table context request #{d}: row {s} at ({d},{d}) - Copy ID menu pushed", .{ self.ctx_requests, self.c_tbl.rows[r.index()][0], x, y });
        if (self.layer.contains(&self.ctx_menu.control)) self.ctx_menu.close();
        self.ctx_menu.resetForOpen();
        self.ctx_menu.openFor(&self.layer, &self.c_tbl.control, .{ .x = x, .y = y, .source = self.c_tbl.context_source }) catch |e| self.logf("table context menu: open failed ({s})", .{@errorName(e)});
    }

    /// The tree's `on_context`: a node opens the "Copy label" menu at the point; blank space (a null node) opens none, and logs it.
    fn onTreeContext(_: *Control, node: ?*prism.TreeNode, x: u16, y: u16, ctx: ?*anyopaque) void {
        const self: *ChecksView = @ptrCast(@alignCast(ctx.?));
        self.tctx_requests += 1;
        const n = node orelse {
            self.logf("tree context request #{d}: no node at ({d},{d}) - no menu", .{ self.tctx_requests, x, y });
            return;
        };
        self.tctx_node = n;
        self.logf("tree context request #{d}: '{s}' at ({d},{d}) - Copy label menu pushed", .{ self.tctx_requests, n.label, x, y });
        if (self.layer.contains(&self.tctx_menu.control)) self.tctx_menu.close();
        self.tctx_menu.resetForOpen();
        self.tctx_menu.openFor(&self.layer, &self.c_tv.control, .{ .x = x, .y = y, .source = self.c_tv.context_source }) catch |e| self.logf("tree context menu: open failed ({s})", .{@errorName(e)});
    }

    fn copyLabel(ctx: ?*anyopaque) void {
        const self: *ChecksView = @ptrCast(@alignCast(ctx.?));
        const n = self.tctx_node orelse return;
        self.logf("Copy label: \"{s}\" -> clipboard {s}", .{ n.label, @tagName(prism.clipboard.setText(n.label)) });
    }

    /// The menu row: the id of the row the request was for goes to the OS clipboard.
    fn copyId(ctx: ?*anyopaque) void {
        const self: *ChecksView = @ptrCast(@alignCast(ctx.?));
        const r = self.ctx_row orelse return;
        const id = self.c_tbl.rows[r.index()][0];
        self.logf("Copy ID: \"{s}\" -> clipboard {s}", .{ id, @tagName(prism.clipboard.setText(id)) });
    }

    /// Ctrl+C on the focused table (the win32 pump offers the chord to a native ListView's `on_keystroke`, the cell and pixel faces
    /// route it through the focus ring): the cursor row's id goes to the clipboard. Every other key is the table's own.
    fn onTableKey(c: *Control, ks: prism.Keystroke) bool {
        const self: *ChecksView = @ptrCast(@alignCast(c.ctx.?));
        if (isCopy(ks)) {
            if (self.c_tbl.rows.len == 0) return false;
            const id = self.c_tbl.rows[self.c_tbl.sortedRow(self.c_tbl.row_cursor).index()][0];
            self.logf("Ctrl+C: \"{s}\" -> clipboard {s}", .{ id, @tagName(prism.clipboard.setText(id)) });
            return true;
        }
        return self.tbl_keys.?(c, ks);
    }

    /// Ctrl+C on the focused tree: the cursor item's label.
    fn onTreeKey(c: *Control, ks: prism.Keystroke) bool {
        const self: *ChecksView = @ptrCast(@alignCast(c.ctx.?));
        if (isCopy(ks)) {
            if (self.c_tv.cursor >= self.c_tv.rows.len) return false;
            const label = self.c_tv.rows[self.c_tv.cursor].node.label;
            self.logf("Ctrl+C: \"{s}\" -> clipboard {s}", .{ label, @tagName(prism.clipboard.setText(label)) });
            return true;
        }
        return self.tv_keys.?(c, ks);
    }

    fn isCopy(ks: prism.Keystroke) bool {
        return std.meta.eql(ks, prism.Keystroke.with(.c, .{ .ctrl = true }));
    }

    fn moveTree(self: *ChecksView) void {
        self.c_tv.setCursor(TREE_TARGET);
        self.w_c_tv = self.c_tv.cursor;
        self.logf("tree cursor moved from code to row {d} (no echo expected)", .{self.w_c_tv});
    }
    fn moveList(self: *ChecksView) void {
        self.c_lst.setSelected(LIST_TARGET, false);
        self.w_c_lst = self.c_lst.selectedIndex();
        self.logf("list selection moved from code to row {d} (no echo expected)", .{LIST_TARGET});
    }

    fn onExpand(ctx: ?*anyopaque, node: *prism.TreeNode, expanded: bool) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.expands += 1;
        if (expanded and node == &v.c_tv_roots[0] and !v.c_tv_filled) {
            node.children = &v.c_tv_lazy;
            v.c_tv_filled = true;
            v.logf("tree: '{s}' expanded -> filled 3 children (on_expand #{d})", .{ node.label, v.expands });
            return;
        }
        v.logf("tree: '{s}' {s} (on_expand #{d})", .{ node.label, if (expanded) "expanded" else "collapsed", v.expands });
    }

    fn onConfirm(_: *Control, index: usize, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.confirms += 1;
        v.logf("list: confirm #{d} on row {d} = '{s}'", .{ v.confirms, index, v.c_lst.items[index] });
    }

    fn onCombo(_: *Control, index: usize, ctx: ?*anyopaque) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.logf("combo: selected {d} = '{s}'", .{ index, v.combo.selectedText() });
    }

    fn swapItems(self: *ChecksView) void {
        self.swapNow() catch |e| self.logf("swap: List.setItems failed ({s})", .{@errorName(e)});
    }

    /// `List.setItems` + `ComboBox.setItems` with the other set (A <-> B).
    pub fn swapNow(self: *ChecksView) !void {
        self.items_swapped = !self.items_swapped;
        if (self.items_swapped) {
            try self.c_lst.setItems(&items_b);
            self.combo.setItems(&combo_b);
        } else {
            try self.c_lst.setItems(&items_a);
            self.combo.setItems(&combo_a);
        }
        self.w_c_lst = self.c_lst.selectedIndex();
        self.logf("swap: list now {d} items ({s}..), combo now {d} items (shows '{s}')", .{
            self.c_lst.items.len, self.c_lst.items[0], self.combo.items.len, self.combo.selectedText(),
        });
    }

    // ── the per-tick hook ──

    /// Pass as `Window.on_tick` (with `tick_ctx = view`). Fires the armed close, logs overlay open/close
    /// transitions (so a light-dismiss / choice / cancel shows up) and USER-made cursor moves.
    pub fn tickHook(ctx: ?*anyopaque, tick: prism.Tick) void {
        const v: *ChecksView = @ptrCast(@alignCast(ctx.?));
        v.onTick(tick.now);
    }

    pub fn onTick(self: *ChecksView, now: prism.Instant) void {
        self.ticks += 1;
        if (self.ticks == 1) self.logf("on_tick hook is live (the sync timer reaches the app)", .{});

        if (self.close_armed) {
            if (self.armed_at) |at| {
                if (now.since(at).us() >= 3_000_000) {
                    self.close_armed = false;
                    self.armed_at = null;
                    self.closeMenuFromCode();
                }
            } else {
                self.armed_at = now; // the 3 s run from this tick
            }
        }

        self.watchOpen(&self.menu_was_open, self.layer.contains(&self.menu.control), "menu");
        self.watchOpen(&self.popup_was_open, self.layer.contains(&self.popup.control), "popup");
        self.watchOpen(&self.repl_pop_was_open, self.repl.isPopupOpen(), "repl completion popup");

        const t = self.c_tbl.row_cursor.index();
        if (t != self.w_c_tbl) {
            self.w_c_tbl = t;
            self.logf("table cursor now row {d} (user)", .{t});
        }
        if (self.c_tv.cursor != self.w_c_tv) {
            self.w_c_tv = self.c_tv.cursor;
            self.logf("tree cursor now row {d} (user)", .{self.w_c_tv});
        }
        if (self.c_lst.selectedIndex() != self.w_c_lst) {
            self.w_c_lst = self.c_lst.selectedIndex();
            self.logf("list selection now {?d} (user)", .{self.w_c_lst});
        }
        const st = self.sv13_tbl.row_cursor.index();
        if (st != self.w_sv_tbl) {
            self.w_sv_tbl = st;
            self.logf("table (in ScrollViewer) cursor now row {d}", .{st});
        }
        if (self.sv13_tv.cursor != self.w_sv_tv) {
            self.w_sv_tv = self.sv13_tv.cursor;
            self.logf("tree (in ScrollViewer) cursor now row {d}", .{self.w_sv_tv});
        }
    }

    fn watchOpen(self: *ChecksView, was: *bool, now_open: bool, what: []const u8) void {
        if (was.* == now_open) return;
        was.* = now_open;
        self.logf("{s} {s} the layer", .{ what, if (now_open) "entered" else "LEFT" });
    }
};

// ── host tests (no backend: the layer and the tick are plain data) ──────────────────────────────────

const testing = std.testing;

fn newView(arena: *std.heap.ArenaAllocator) !*ChecksView {
    const v = try arena.allocator().create(ChecksView);
    try v.init(arena.allocator());
    v.layer.bounds = .{ .w = 1000, .h = 700 }; // what a composited frame publishes; `open` needs it
    return v;
}

fn press(b: *Control) !void {
    try prism.invokeAction(b, .invoke, .{ .held = &.{} });
}

fn btnNamed(v: *ChecksView, label: []const u8) *Control {
    for (v.btn[0..v.n_btn]) |*b| if (std.mem.eql(u8, b.label, label)) return &b.control;
    unreachable;
}

test "ChecksView: init builds five pages and the pools are not overrun" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    const tabs = v.tabs();
    try testing.expectEqual(@as(usize, 5), tabs.len);
    try testing.expect(v.n_tb <= v.tb.len and v.n_btn <= v.btn.len and v.n_sep <= v.sep.len and v.n_hrow <= v.hrow.len);
    try testing.expect(v.log_n >= 1);
    try testing.expectEqual(@as(usize, LIST_N), v.c_lst.items.len);
    try testing.expectEqual(@as(?usize, null), v.c_lst.selectedIndex()); // item 15: starts with no selection
}

test "menu rows: a chosen row fires exactly once; the gated row is inert until the cap is granted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    v.menu.highlight = 0;
    try testing.expect(v.menu.activate(v.menu.invoke_caps));
    try testing.expectEqual(@as(u32, 1), v.fires[@backingInt(Row.leaf)]);
    try testing.expect(std.mem.find(u8, v.lastLog(), "'Leaf' fired (count 1)") != null);
    v.menu.highlight = 1; // gated, cap not held
    try testing.expect(!v.menu.activate(v.menu.invoke_caps));
    try testing.expectEqual(@as(u32, 0), v.fires[@backingInt(Row.gated)]);
    // the checkbox grants the cap through its on_change (the real wire)
    v.cap_chk.set(true);
    try testing.expect(v.cap_granted);
    try testing.expect(v.menu.activate(v.menu.invoke_caps));
    try testing.expectEqual(@as(u32, 1), v.fires[@backingInt(Row.gated)]);
    v.cap_chk.set(false);
    try testing.expect(!v.menu.activate(v.menu.invoke_caps)); // revoked again
    try testing.expectEqual(@as(u32, 1), v.fires[@backingInt(Row.gated)]);
    // the branch children carry their own counters
    try testing.expectEqual(@as(usize, 2), v.menu_items[3].sub_items.len);
    v.menu_items[3].sub_items[1].menu_item.action.?(v.menu_items[3].sub_items[1].menu_item.ctx);
    try testing.expectEqual(@as(u32, 1), v.fires[@backingInt(Row.child2)]);
}

test "ChecksView: Open + close in 3 s opens the menu, then the tick hook closes it from code" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try press(btnNamed(v, "Open + close in 3 s"));
    try testing.expect(v.layer.contains(&v.menu.control));
    try testing.expect(v.close_armed);
    const base: u64 = 10_000_000;
    v.onTick(prism.Instant.fromMicros(base)); // first tick starts the 3 s
    try testing.expect(v.layer.contains(&v.menu.control));
    v.onTick(prism.Instant.fromMicros(base + 2_900_000));
    try testing.expect(v.layer.contains(&v.menu.control)); // not yet
    v.onTick(prism.Instant.fromMicros(base + 3_000_000));
    try testing.expect(!v.layer.contains(&v.menu.control)); // closed by the hook
    try testing.expect(!v.close_armed);
    try testing.expectEqual(@as(u32, 1), v.code_closes);
    // the observed transition is logged on the same tick
    try testing.expect(std.mem.find(u8, v.lastLog(), "LEFT the layer") != null);
    // tickHook is the same path through the Window's (ctx, Tick) shape
    v.close_armed = true;
    v.armed_at = prism.Instant.fromMicros(0);
    ChecksView.tickHook(v, .{ .now = prism.Instant.fromMicros(base + 4_000_000) });
    try testing.expectEqual(@as(u32, 2), v.code_closes);
}

test "the 3 s close countdown survives a host clock origin near the u64 limit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try press(btnNamed(v, "Open + close in 3 s"));
    const base: u64 = std.math.maxInt(u64) - 1_000_000;
    v.onTick(prism.Instant.fromMicros(base)); // arms; must not add 3 s to the raw count
    try testing.expect(v.layer.contains(&v.menu.control));
    v.onTick(prism.Instant.fromMicros(base + 999_999));
    try testing.expect(v.layer.contains(&v.menu.control));
}

test "popup: push opens it; leaving the layer is observed and logged" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try press(btnNamed(v, "Push popup"));
    try testing.expect(v.layer.contains(&v.popup.control));
    v.onTick(prism.Instant.fromMicros(1));
    _ = v.layer.remove(&v.popup.control); // the backend's light-dismiss
    v.onTick(prism.Instant.fromMicros(2));
    try testing.expect(std.mem.find(u8, v.lastLog(), "popup LEFT the layer") != null);
}

test "repl: Tab opens the completion popup on the view's layer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try testing.expect(!v.repl.isPopupOpen());
    try testing.expect(v.repl.control.keystroke(prism.Keystroke.char('a')));
    try testing.expect(v.repl.control.keystroke(prism.Keystroke.key(.tab)));
    try testing.expect(v.repl.isPopupOpen());
    try testing.expect(v.layer.contains(&v.completion.control));
}

test "status bar: the fit pane's text swaps short/long" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try testing.expectEqualStrings(sb_short, v.status.panes[1]);
    v.setFit(true);
    try testing.expectEqualStrings(sb_long, v.status.panes[1]);
    v.setFit(false);
    try testing.expectEqualStrings(sb_short, v.status.panes[1]);
    try testing.expectEqual(prism.StatusBar.PaneWidth.fit, v.sb_sizes[1]);
}

test "status bar: pane 0 truncates at the gallery's layout whatever the width" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try testing.expectEqualStrings(sb_units, v.status.panes[0]);
    var cut: [3]bool = undefined;
    for ([_]u16{ 200, 1000, 4000 }) |total| {
        try testing.expectEqual(@as(usize, 3), v.status.truncatedIn(total, prism.layout.cell, null, &cut));
        try testing.expect(cut[0]);
        try testing.expect(!cut[1]);
    }
}

test "masked input: typing counts on_change and logs the length only; toggle flips setMask" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try testing.expect(v.mask_in.mask);
    _ = v.mask_in.control.keystroke(prism.Keystroke.char('s'));
    _ = v.mask_in.control.keystroke(prism.Keystroke.char('e'));
    try testing.expectEqual(@as(u32, 2), v.mask_changes);
    try testing.expectEqual(@as(usize, 2), v.mask_len);
    try testing.expect(std.mem.find(u8, v.lastLog(), "length 2") != null);
    try testing.expect(std.mem.find(u8, v.lastLog(), "se") == null); // the secret is never logged
    try press(btnNamed(v, "Toggle mask"));
    try testing.expect(!v.mask_in.mask);
    try testing.expect(std.mem.find(u8, v.lastLog(), "mask: now off (text length 2)") != null);
    try press(btnNamed(v, "Toggle mask"));
    try testing.expect(v.mask_in.mask);
}

test "text input / text area on_change are counted per edit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    _ = v.ti.control.keystroke(prism.Keystroke.char('x'));
    _ = v.ti.control.keystroke(prism.Keystroke.char('y'));
    _ = v.ta.control.keystroke(prism.Keystroke.char('z'));
    try testing.expectEqual(@as(u32, 2), v.ti_changes);
    try testing.expectEqual(@as(u32, 1), v.ta_changes);
}

test "cursor buttons move the table, tree and list from code without a user-move log line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    v.moveTable();
    v.moveTree();
    v.moveList();
    try testing.expectEqual(TABLE_TARGET, v.c_tbl.row_cursor.index());
    try testing.expectEqual(TREE_TARGET, v.c_tv.cursor);
    try testing.expectEqual(@as(?usize, LIST_TARGET), v.c_lst.selectedIndex());
    const before = v.log_n;
    v.onTick(prism.Instant.fromMicros(1)); // first tick logs only "on_tick is live"; no '(user)' lines
    try testing.expectEqual(before + 1, v.log_n);
    // a USER move (model changed behind the code's back) IS logged
    v.c_tbl.setRowCursor(.at(3));
    v.onTick(prism.Instant.fromMicros(2));
    try testing.expect(std.mem.find(u8, v.lastLog(), "table cursor now row 3 (user)") != null);
}

test "table context request: a row pushes the Copy ID menu at the point and logs; the menu row copies that row's id; a null row opens none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    try testing.expect(v.c_tbl.requestContext(.at(2), 7, 9));
    try testing.expect(std.mem.find(u8, v.lastLog(), "table context request #1: row row-002 at (7,9)") != null);
    try testing.expect(v.layer.contains(&v.ctx_menu.control));
    try testing.expect(v.ctx_menu.right_button_activates); // the gallery keeps right-click-runs-the-item
    try testing.expectEqual(@as(usize, 2), v.c_tbl.row_cursor.index()); // a right-clicked row is selected
    v.ctx_items[0].menu_item.action.?(v.ctx_items[0].menu_item.ctx);
    try testing.expect(std.mem.find(u8, v.lastLog(), "Copy ID: \"row-002\" -> clipboard") != null);
    v.ctx_menu.close();
    try testing.expect(v.c_tbl.requestContext(null, 1, 1)); // the header / blank area: reported, no menu
    try testing.expect(std.mem.find(u8, v.lastLog(), "no row at (1,1)") != null);
    try testing.expect(!v.layer.contains(&v.ctx_menu.control));
}

test "lazy tree node: expanding fills its placeholder with real children" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    const rows_before = v.c_tv.rows.len;
    try testing.expectEqualStrings("(placeholder - expand fills me)", v.c_tv_roots[0].children[0].label);
    v.c_tv.setRowExpanded(0, true);
    try testing.expect(v.c_tv_filled);
    try testing.expectEqualStrings("lazy child 1", v.c_tv_roots[0].children[0].label);
    try testing.expectEqual(rows_before + 3, v.c_tv.rows.len); // collapsed: the placeholder was hidden; expanded: 3 real children
    try testing.expect(v.expands == 1);
}

test "swap items: List.setItems + ComboBox.setItems change the sets and back" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    v.c_lst.setSelected(40, false);
    try v.swapNow();
    try testing.expectEqual(@as(usize, 12), v.c_lst.items.len);
    try testing.expectEqual(@as(?usize, 11), v.c_lst.selectedIndex()); // kept, clamped
    try testing.expectEqual(@as(usize, 3), v.combo.items.len);
    try v.swapNow();
    try testing.expectEqual(@as(usize, LIST_N), v.c_lst.items.len);
    try testing.expectEqual(@as(usize, 4), v.combo.items.len);
}

test "list confirm logs the row's text and counts" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    v.c_lst.setSelected(2, true);
    try testing.expectEqual(@as(u32, 1), v.confirms);
    try testing.expect(std.mem.find(u8, v.lastLog(), "'alpha-002'") != null);
}

test "scroll page controls reach the log" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    v.sv13_slider.setValue(55);
    v.sv13_nud.setValue(12);
    try press(&v.sv13_btn.control);
    try testing.expect(v.slider_changes >= 1 and v.nud_changes >= 1);
    try testing.expectEqual(@as(u32, 1), v.themed_clicks);
    v.sv13_tbl.setRowCursor(.at(2));
    v.onTick(prism.Instant.fromMicros(1));
    v.onTick(prism.Instant.fromMicros(2));
    try testing.expect(std.mem.find(u8, v.log_area.slice(), "table (in ScrollViewer) cursor now row 2") != null);
}

var copied_buf: [64]u8 = undefined;
var copied_len: usize = 0;
fn captureClip(_: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
    copied_len = @min(utf8.len, copied_buf.len);
    @memcpy(copied_buf[0..copied_len], utf8[0..copied_len]);
    return .ok;
}

test "Ctrl+C on the cursor page's table and tree copies the cursor row (01M9RQX5G: the gallery wired no copy handler)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    prism.clipboard.install(.{ .set = captureClip });
    defer prism.clipboard.uninstall(null);
    const ctrl_c = prism.Keystroke.with(.c, .{ .ctrl = true });

    copied_len = 0;
    v.c_tbl.setRowCursor(.at(3));
    try testing.expect(v.c_tbl.control.keystroke(ctrl_c));
    try testing.expectEqualStrings("row-003", copied_buf[0..copied_len]);
    try testing.expect(std.mem.find(u8, v.lastLog(), "Ctrl+C: \"row-003\" -> clipboard ok") != null);
    // The control's own keys still work through the wrapper.
    try testing.expect(v.c_tbl.control.keystroke(prism.Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(usize, 4), v.c_tbl.row_cursor.index());

    copied_len = 0;
    v.c_tv.setCursor(1); // "group A"
    try testing.expect(v.c_tv.control.keystroke(ctrl_c));
    try testing.expectEqualStrings("group A", copied_buf[0..copied_len]);
    try testing.expect(v.c_tv.control.keystroke(prism.Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(usize, 2), v.c_tv.cursor);
}

test "tree context request: a node pushes the Copy label menu; the menu row copies that label; a null node opens none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const v = try newView(&arena);
    prism.clipboard.install(.{ .set = captureClip });
    defer prism.clipboard.uninstall(null);
    copied_len = 0;
    try testing.expect(v.c_tv.requestContext(1, 5, 6)); // "group A"
    try testing.expect(std.mem.find(u8, v.lastLog(), "tree context request #1: 'group A' at (5,6)") != null);
    try testing.expect(v.layer.contains(&v.tctx_menu.control));
    try testing.expect(v.tctx_menu.right_button_activates);
    v.tctx_items[0].menu_item.action.?(v.tctx_items[0].menu_item.ctx);
    try testing.expectEqualStrings("group A", copied_buf[0..copied_len]);
    v.tctx_menu.close();
    try testing.expect(v.c_tv.requestContext(null, 1, 1));
    try testing.expect(std.mem.find(u8, v.lastLog(), "no node at (1,1)") != null);
    try testing.expect(!v.layer.contains(&v.tctx_menu.control));
}
