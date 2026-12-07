//! The prism CONTROL GALLERY as a platform-free **scene** (`prism.gallery.GalleryScene`).
//!
//! All 49 prism controls (accordion … tree_view) on 8 labeled TabControl pages (a host may append more
//! after them with `addPage`; `win32_gallery` adds its real-Windows check pages), wired ONCE into a
//! projection-agnostic Control tree that renders to ANY backend: the Enix DualMode windowed present
//! (`user/win/prismdemo.zig`), the native win32 widgets (`examples/win32_gallery.zig`), or a headless cell
//! Surface (host tests). It imports ONLY prism (via the barrel, relative path — the library's own
//! subsystems reach the flat API this way; a user program reaches it through the `prism` module) — no
//! ulib/window/backend — so it builds + host-tests anywhere.
//!
//! Format (`views.md`): a struct that owns its whole control subtree, `init(self, alloc)` in place
//! (NEVER moved after — the controls hold pointers to each other + the arena-backed internals), and
//! exposes `root()`. The gallery is MOSTLY STATIC (the item data is rodata; only the tree/accordion
//! nodes mutate in place), so there is no typed view-model — a scene struct + `root()` + per-page focus
//! items is enough (views.md: "typed VM only if there's real state"). The one command is the Page-0 Run
//! button; its `.invoke` handler sets `run_flag` via the opaque-context `Control.ctx` (set at wire time),
//! which a host polls (`runClicked()`) to observe a click end-to-end. The FocusRing is HOST-owned: the
//! scene exposes `pageFocusItems` (the interactive controls per page, incl. the accordion section
//! headers) and each host drives its own ring (Enix cell nav) or lets the platform own focus (win32).
//!
//! Allocator threaded, not owned: the five allocating controls (List/TreeView/TableView/ScrollViewer×2)
//! draw from the `alloc` the host hands `init` — a freestanding host passes a static `FixedBufferAllocator`
//! over `.bss`; a hosted host passes an arena. The scene stores no arena, so it has no `deinit` (no signal
//! subscriptions to unbind either — every control is static/unbound).

const std = @import("std");
const prism = @import("../prism.zig"); // the flat public barrel (relative self-reference — the library's own way in)

pub const NUM_PAGES = 8;
/// The most focus items any page has (Values: Slider, NumericUpDown, Stepper, ColorPicker, TimePicker, ScrollBar).
pub const MAX_PAGE_FOCUS = 6;

/// How many HOST pages `GalleryScene.addPage` can append after the 8 built-in ones (the Win32 checks
/// pages of `examples/win32_gallery.zig` ride this; the Enix host adds none).
pub const MAX_EXTRA_PAGES = 8;

// ── static item data (rodata — comptime-constant, no self-pointers, safe at file scope) ───────────

// Page 4: List items (30 entries — intentionally longer than a typical viewport to exercise the
// cell-mode ScrollViewer wrapper; the SV + follow_sv link keep the selection visible on arrow navigation).
const LIST_LEN = 30;
const list_items: [LIST_LEN][]const u8 = [_][]const u8{
    "item-000", "item-001", "item-002", "item-003", "item-004",
    "item-005", "item-006", "item-007", "item-008", "item-009",
    "item-010", "item-011", "item-012", "item-013", "item-014",
    "item-015", "item-016", "item-017", "item-018", "item-019",
    "item-020", "item-021", "item-022", "item-023", "item-024",
    "item-025", "item-026", "item-027", "item-028", "item-029",
};

// Page 4: PropertyGrid rows
const prop_rows_data: [4]prism.PropertyRow = .{
    .{ .name = "arch", .value = "i686" },
    .{ .name = "kernel", .value = "Enix 0.1" },
    .{ .name = "display", .value = "dual-mode" },
    .{ .name = "cells", .value = "128x48" },
};

// Page 4: TableView columns + rows
const tbl_cols_data = [_]prism.Column{
    .{ .title = "Control", .width = 14 },
    .{ .title = "Type", .width = 8 },
    .{ .title = "On-key", .width = 7 },
};
const tbl_r0 = [_][]const u8{ "Button", "action", "yes" };
const tbl_r1 = [_][]const u8{ "TextInput", "edit", "yes" };
const tbl_r2 = [_][]const u8{ "Slider", "value", "yes" };
const tbl_r3 = [_][]const u8{ "StatusBar", "display", "no" };
const tbl_r4 = [_][]const u8{ "Separator", "display", "no" };
const tbl_rows_data = [_][]const []const u8{
    &tbl_r0, &tbl_r1, &tbl_r2, &tbl_r3, &tbl_r4,
};

// Page 1: RichText runs
const rich_runs_data: [3]prism.RichTextRun = .{
    .{ .text = "rich ", .fg = .cyan },
    .{ .text = "styled ", .fg = .yellow },
    .{ .text = "text", .fg = .green },
};

// Page 1: ComboBox options
const combo_opts: [4][]const u8 = .{ "native", "cell", "pixel", "tui" };

// Page 3: Breadcrumb segments
const crumb_segs_data: [3]prism.BreadcrumbSegment = .{
    .{ .label = "home" },
    .{ .label = "prism" },
    .{ .label = "gallery" },
};

// Page 7: CompletionPopup candidates
const cands: [6][]const u8 = .{
    "accordion", "avatar", "breadcrumb", "calendar", "combo_box", "completion_popup",
};

// Page 7: ContextMenu items
const ctx_mi_a = prism.menu.MenuItem{ .label = "&Copy" };
const ctx_mi_b = prism.menu.MenuItem{ .label = "&Paste" };
const ctx_mi_sep = prism.menu.MenuItem{ .separator = true };
const ctx_mi_d = prism.menu.MenuItem{ .label = "&About" };
const ctx_items_data: [4]prism.ContextMenuItem = .{
    .{ .menu_item = ctx_mi_a },
    .{ .menu_item = ctx_mi_b },
    .{ .menu_item = ctx_mi_sep },
    .{ .menu_item = ctx_mi_d },
};

// Page 6: StatusBar panes
const status_panes_data: [2][]const u8 = .{ "prism gallery", "gallery v0" };

// Page 5: ScrollViewer content row labels (12 rows — taller than any realistic viewport)
const sv_labels: [12][]const u8 = .{
    "SV row 00 — arrow keys scroll",
    "SV row 01",
    "SV row 02",
    "SV row 03",
    "SV row 04",
    "SV row 05",
    "SV row 06",
    "SV row 07",
    "SV row 08",
    "SV row 09",
    "SV row 10",
    "SV row 11",
};

// Page 0: the Run button's `.invoke` action (comptime-const slice → promoted to a static constant; the
// handler reaches the scene through `Control.ctx`, set at wire time, so it needs no closure — views.md).
const run_actions = [_]prism.Action{.{ .verb = .invoke, .handler = onRun }};
fn onRun(_: *prism.Control, ctx: ?*anyopaque) void {
    sceneOf(ctx).run_flag = true;
}
inline fn sceneOf(ctx: ?*anyopaque) *GalleryScene {
    return @ptrCast(@alignCast(ctx.?));
}

// Page 6: Toolbar buttons — simple invocable placeholders
const tb_btn_actions = [_]prism.Action{.{ .verb = .invoke, .handler = onToolbarBtn }};
fn onToolbarBtn(_: *prism.Control, ctx: ?*anyopaque) void {
    sceneOf(ctx).tb_clicks += 1;
}
const tag_actions = [_]prism.Action{.{ .verb = .invoke, .handler = onTagClose }};
fn onTagClose(_: *prism.Control, ctx: ?*anyopaque) void {
    sceneOf(ctx).tag_closes += 1;
}

/// The 49-control, 8-page gallery scene. Owns every control instance as a field (stable addresses); the
/// tree/accordion node arrays mutate in place (fields, fixed up in `init`). `init` in place, never move.
pub const GalleryScene = struct {
    // === Page 0 "Basic": Button, Checkbox, RadioButton×2, TextInput, ProgressBar, Separator, TextBlock
    p0_hdr: prism.TextBlock = undefined,
    p0_btn: prism.Button = undefined, // invoke → onRun (sets run_flag; the host polls runClicked)
    p0_chk: prism.Checkbox = undefined,
    p0_radio_group: prism.Signal(usize) = undefined,
    p0_ra: prism.RadioButton = undefined,
    p0_rb: prism.RadioButton = undefined,
    p0_field: prism.TextInput = undefined,
    p0_bar: prism.ProgressBar = undefined,
    p0_sep: prism.Separator = undefined,
    p0_lbl: prism.TextBlock = undefined,
    p0_kids: [9]*prism.Control = undefined,
    p0_panel: prism.StackPanel = undefined,

    // === Page 1 "Text": TextArea, RichText, ComboBox, Badge, Avatar, Tag, Spinner
    p1_hdr: prism.TextBlock = undefined,
    p1_ta: prism.TextArea = undefined,
    p1_rich: prism.RichText = undefined,
    p1_combo: prism.ComboBox = undefined,
    p1_badge: prism.Badge = undefined,
    p1_avatar: prism.Avatar = undefined,
    p1_tag: prism.Tag = undefined, // closable (on_keystroke)
    p1_spin: prism.Spinner = undefined, // tick() called each frame
    p1_kids: [8]*prism.Control = undefined,
    p1_panel: prism.StackPanel = undefined,

    // === Page 2 "Values": Slider, NumericUpDown, Stepper, ColorPicker, TimePicker, ScrollBar
    p2_hdr: prism.TextBlock = undefined,
    p2_slider: prism.Slider = undefined,
    p2_nud: prism.NumericUpDown = undefined,
    p2_stepper: prism.Stepper = undefined,
    p2_color: prism.ColorPicker = undefined,
    p2_tpick: prism.TimePicker = undefined,
    p2_sbar: prism.ScrollBar = undefined, // horizontal
    p2_kids: [7]*prism.Control = undefined,
    p2_panel: prism.StackPanel = undefined,

    // === Page 3 "Date & Nav": DatePicker, Calendar, Pagination, Breadcrumb
    p3_hdr: prism.TextBlock = undefined,
    p3_dpick: prism.DatePicker = undefined,
    p3_cal: prism.Calendar = undefined,
    p3_pager: prism.Pagination = undefined,
    p3_crumb: prism.Breadcrumb = undefined,
    p3_kids: [5]*prism.Control = undefined,
    p3_panel: prism.StackPanel = undefined,

    // === Page 4 "Lists": List (in a ScrollViewer for cell-mode long-list scroll), PropertyGrid, TreeView, TableView
    p4_hdr: prism.TextBlock = undefined,
    p4_lst: prism.List = undefined,
    p4_sv_lst: prism.ScrollViewer = undefined, // cell-mode long-list viewport (native mode has built-in virtualization)
    p4_pgrid: prism.PropertyGrid = undefined,
    p4_tv: prism.TreeView = undefined,
    p4_tbl: prism.TableView = undefined,
    p4_kids: [5]*prism.Control = undefined,
    p4_panel: prism.StackPanel = undefined,

    // === Page 5 "Containers": GroupBox, Card, Expander, Accordion, SplitView, ScrollViewer
    p5_hdr: prism.TextBlock = undefined,
    p5_gb_lbl: prism.TextBlock = undefined,
    p5_gb: prism.GroupBox = undefined,
    p5_card_lbl: prism.TextBlock = undefined,
    p5_card: prism.Card = undefined,
    p5_exp_lbl: prism.TextBlock = undefined,
    p5_exp: prism.Expander = undefined, // interactive: Enter toggles
    p5_acc_la: prism.TextBlock = undefined,
    p5_acc_lb: prism.TextBlock = undefined,
    p5_acc: prism.Accordion = undefined, // its section headers are focus items; `childrenFn` seats their back-pointers
    p5_split_l: prism.TextBlock = undefined,
    p5_split_r: prism.TextBlock = undefined,
    p5_split: prism.SplitView = undefined, // interactive: Left/Right adjust divider
    p5_sv_lbls: [12]prism.TextBlock = undefined,
    p5_sv_kids: [12]*prism.Control = undefined,
    p5_sv_panel: prism.StackPanel = undefined,
    p5_sv: prism.ScrollViewer = undefined, // interactive: arrows scroll
    p5_kids: [7]*prism.Control = undefined,
    p5_panel: prism.StackPanel = undefined,

    // === Page 6 "Nav": Repl, StatusBar, ToolBar, Rebar, Image
    p6_hdr: prism.TextBlock = undefined,
    p6_repl: prism.Repl = undefined, // interactive: full REPL pane
    p6_status: prism.StatusBar = undefined,
    p6_tb_btn1: prism.Button = undefined,
    p6_tb_btn2: prism.Button = undefined,
    p6_tb_kids: [2]*prism.Control = undefined,
    p6_toolbar: prism.ToolBar = undefined,
    p6_rb_kids: [1]*prism.Control = undefined,
    p6_rebar: prism.Rebar = undefined,
    p6_img: prism.Image = undefined,
    p6_kids: [5]*prism.Control = undefined,
    p6_panel: prism.StackPanel = undefined,

    // === Page 7 "Misc": CompletionPopup, Popup, Tooltip, ContextMenu, Console
    //   + TextBlock placeholders for menu/message_box/remote_pane (no standalone Control)
    p7_hdr: prism.TextBlock = undefined,
    p7_completion: prism.CompletionPopup = undefined,
    p7_popup_lbl: prism.TextBlock = undefined,
    p7_popup: prism.Popup = undefined,
    p7_tip: prism.Tooltip = undefined,
    p7_ctx: prism.ContextMenu = undefined,
    p7_console: prism.Console = undefined, // interactive: on_keystroke; scrollback + input
    p7_ph_menu: prism.TextBlock = undefined,
    p7_ph_msgbox: prism.TextBlock = undefined,
    p7_ph_remote: prism.TextBlock = undefined,
    p7_kids: [9]*prism.Control = undefined,
    p7_panel: prism.StackPanel = undefined,

    // === TabControl + outer Border ===
    tab_pages: [NUM_PAGES]prism.TabPage = undefined,
    /// The strip's actual page list: `tab_pages` followed by up to `MAX_EXTRA_PAGES` host-added pages
    /// (`addPage`). `tab_ctl.pages` is `tab_all[0..NUM_PAGES + extra_pages]`.
    tab_all: [NUM_PAGES + MAX_EXTRA_PAGES]prism.TabPage = undefined,
    extra_pages: usize = 0,
    tab_ctl: prism.TabControl = undefined,
    outer: prism.Border = undefined,
    root_ctrl: *prism.Control = undefined,

    // === mutable node data (fields so the scene is self-contained + relocatable-once) ===
    tv_branch_children: [2]prism.TreeNode = undefined, // TreeView (Page 4): 3 roots, root[0] has 2 children
    tv_roots: [3]prism.TreeNode = undefined,
    acc_secs: [2]prism.AccordionSection = undefined, // Accordion sections (Page 5): 2 expandable

    // === scene state ===
    tb_clicks: u32 = 0, // Page 6's toolbar buttons' invoke count (a click reached the live tree)
    tag_closes: u32 = 0, // Page 1's closable Tag's close-action count
    run_flag: bool = false, // set by the Run button's .invoke handler (a click reached the live tree)
    current_page: usize = 0,

    /// Wire the whole 8-page subtree in place. Run ONCE at a stable address (the controls hold pointers
    /// to each other + the arena-backed internals). Fallible: List/TreeView/TableView allocate their
    /// rows from `alloc` (freestanding → a static FixedBufferAllocator; hosted → an arena).
    pub fn init(self: *GalleryScene, alloc: std.mem.Allocator) !void {
        self.run_flag = false;
        self.tb_clicks = 0;
        self.tag_closes = 0;
        self.current_page = 0;

        // ── Page 0: Basic ──────────────────────────────────────────────────────────────────────────
        self.p0_hdr = prism.TextBlock.init("[ Basic controls — Tab cycles focus ]");
        self.p0_btn = prism.Button.init("Run", &run_actions);
        self.p0_btn.control.ctx = self; // the invoke handler recovers the scene through this (views.md)
        self.p0_chk = prism.Checkbox.init("enabled", true);
        self.p0_radio_group = prism.Signal(usize).init(0);
        self.p0_ra = prism.RadioButton.init("native", 0, &self.p0_radio_group);
        self.p0_rb = prism.RadioButton.init("cell", 1, &self.p0_radio_group);
        self.p0_field = prism.TextInput.init();
        self.p0_bar = prism.ProgressBar.init("progress");
        self.p0_bar.setValue(0.6);
        self.p0_sep = prism.Separator.init(.horizontal);
        self.p0_lbl = prism.TextBlock.init("TextBlock: static label (display only)");
        self.p0_kids = .{
            &self.p0_hdr.control, &self.p0_btn.control, &self.p0_chk.control,
            &self.p0_ra.control,  &self.p0_rb.control,  &self.p0_field.control,
            &self.p0_bar.control, &self.p0_sep.control, &self.p0_lbl.control,
        };
        self.p0_panel = prism.StackPanel.init(&self.p0_kids);

        // ── Page 1: Text ───────────────────────────────────────────────────────────────────────────
        self.p1_hdr = prism.TextBlock.init("[ Text controls ]");
        self.p1_ta = prism.TextArea.init();
        self.p1_rich = prism.RichText.init(&rich_runs_data);
        self.p1_combo = prism.ComboBox.initNamed("mode", &combo_opts);
        self.p1_badge = prism.Badge.init("42");
        self.p1_avatar = prism.Avatar.init("SK");
        self.p1_tag = prism.Tag.initClosable("gallery", .{ .verb = .invoke });
        self.p1_tag.control.actions = &tag_actions; // the close verb dispatches through the control's own actions
        self.p1_tag.control.ctx = self;
        self.p1_spin = prism.Spinner.init();
        self.p1_kids = .{
            &self.p1_hdr.control,   &self.p1_ta.control,    &self.p1_rich.control,
            &self.p1_combo.control, &self.p1_badge.control, &self.p1_avatar.control,
            &self.p1_tag.control,   &self.p1_spin.control,
        };
        self.p1_panel = prism.StackPanel.init(&self.p1_kids);

        // ── Page 2: Values ─────────────────────────────────────────────────────────────────────────
        self.p2_hdr = prism.TextBlock.init("[ Value controls — arrows adjust ]");
        self.p2_slider = try prism.Slider.init(.{ .min = 0.0, .max = 1.0, .step = 0.1, .value = 0.5, .name = "volume" });
        self.p2_nud = try prism.NumericUpDown.init(.{ .min = 0.0, .max = 10.0, .step = 1.0, .value = 3.0, .name = "count" });
        self.p2_stepper = prism.Stepper.init(5, 1);
        self.p2_color = prism.ColorPicker.init(.green);
        self.p2_tpick = prism.TimePicker.init(14, 30);
        self.p2_sbar = prism.ScrollBar.initNamed("scroll", .horizontal);
        self.p2_kids = .{
            &self.p2_hdr.control,   &self.p2_slider.control,
            &self.p2_nud.control,   &self.p2_stepper.control,
            &self.p2_color.control, &self.p2_tpick.control,
            &self.p2_sbar.control,
        };
        self.p2_panel = prism.StackPanel.init(&self.p2_kids);

        // ── Page 3: Date & Nav ─────────────────────────────────────────────────────────────────────
        self.p3_hdr = prism.TextBlock.init("[ Date & Navigation controls ]");
        self.p3_dpick = try prism.DatePicker.init(2026, 7, 1);
        self.p3_cal = try prism.Calendar.init(2026, 7);
        self.p3_pager = prism.Pagination.init(10, 0);
        self.p3_crumb = prism.Breadcrumb.init(&crumb_segs_data);
        self.p3_kids = .{
            &self.p3_hdr.control,   &self.p3_dpick.control,
            &self.p3_cal.control,   &self.p3_pager.control,
            &self.p3_crumb.control,
        };
        self.p3_panel = prism.StackPanel.init(&self.p3_kids);

        // ── Page 4: Lists ──────────────────────────────────────────────────────────────────────────
        self.p4_hdr = prism.TextBlock.init("[ List & Grid controls — arrows navigate/scroll ]");

        // Long list (30 items) wrapped in a ScrollViewer for cell-mode scrolling. In native mode
        // the List's own paintFn virtualizes the rows; in cell mode the whole row stack is rendered
        // and an enclosing ScrollViewer provides the viewport. The `follow_sv` link keeps the
        // selected item visible as the user navigates with arrow keys (cursor-follow, no page-reload).
        self.p4_lst = try prism.List.init(alloc, &list_items);
        self.p4_lst.setSelected(0, false);
        self.p4_sv_lst = prism.ScrollViewer.init(alloc, &self.p4_lst.control);
        self.p4_sv_lst.show_scrollbar = true;
        self.p4_lst.follow_sv = &self.p4_sv_lst; // wire cell-mode cursor-follow

        self.p4_pgrid = prism.PropertyGrid.init(&prop_rows_data);

        self.tv_branch_children[0] = .{ .label = "child-A" };
        self.tv_branch_children[1] = .{ .label = "child-B" };
        self.tv_roots[0] = .{ .label = "branch (Right=expand)", .children = &self.tv_branch_children, .expanded = true };
        self.tv_roots[1] = .{ .label = "leaf-1" };
        self.tv_roots[2] = .{ .label = "leaf-2" };
        self.p4_tv = try prism.TreeView.init(alloc, &self.tv_roots);

        self.p4_tbl = try prism.TableView.init(alloc, &tbl_cols_data, &tbl_rows_data);

        self.p4_kids = .{
            &self.p4_hdr.control,   &self.p4_sv_lst.control, // ScrollViewer wraps the long List
            &self.p4_pgrid.control, &self.p4_tv.control,
            &self.p4_tbl.control,
        };
        self.p4_panel = prism.StackPanel.init(&self.p4_kids);

        // ── Page 5: Containers ─────────────────────────────────────────────────────────────────────
        self.p5_hdr = prism.TextBlock.init("[ Container controls — Enter/arrows interact ]");
        self.p5_gb_lbl = prism.TextBlock.init("GroupBox child content");
        self.p5_gb = prism.GroupBox.init("grouped", &self.p5_gb_lbl.control);
        self.p5_card_lbl = prism.TextBlock.init("Card body text");
        self.p5_card = prism.Card.init("Card title", &self.p5_card_lbl.control);
        self.p5_exp_lbl = prism.TextBlock.init("Expander: revealed on Enter");
        self.p5_exp = prism.Expander.init("expander", &self.p5_exp_lbl.control);
        self.p5_acc_la = prism.TextBlock.init("Alpha section body");
        self.p5_acc_lb = prism.TextBlock.init("Beta section body");
        // Accordion sections (mutable: expanded toggled in place)
        self.acc_secs[0] = .{ .title = "Alpha", .content = &self.p5_acc_la.control };
        self.acc_secs[1] = .{ .title = "Beta", .content = &self.p5_acc_lb.control };
        self.p5_acc = try prism.Accordion.init(&self.acc_secs, false); // the first layout walk seats the back-pointers

        self.p5_split_l = prism.TextBlock.init("left pane (Left/Right adjusts divider)");
        self.p5_split_r = prism.TextBlock.init("right pane");
        self.p5_split = prism.SplitView.init(&self.p5_split_l.control, &self.p5_split_r.control);

        // ScrollViewer child: 12 TextBlock rows (taller than any realistic viewport → scrollable)
        for (&self.p5_sv_lbls, 0..) |*lbl, i| lbl.* = prism.TextBlock.init(sv_labels[i]);
        for (&self.p5_sv_kids, 0..) |*kp, i| kp.* = &self.p5_sv_lbls[i].control;
        self.p5_sv_panel = prism.StackPanel.init(&self.p5_sv_kids);
        self.p5_sv = prism.ScrollViewer.init(alloc, &self.p5_sv_panel.control);
        self.p5_sv.show_scrollbar = true;

        self.p5_kids = .{
            &self.p5_hdr.control,  &self.p5_gb.control,
            &self.p5_card.control, &self.p5_exp.control,
            &self.p5_acc.control,  &self.p5_split.control,
            &self.p5_sv.control,
        };
        self.p5_panel = prism.StackPanel.init(&self.p5_kids);

        // ── Page 6: Nav ────────────────────────────────────────────────────────────────────────────
        self.p6_hdr = prism.TextBlock.init("[ Nav controls — Repl: type commands ]");
        self.p6_repl = prism.Repl.init();
        self.p6_repl.setPrompt("$ ");
        self.p6_repl.appendLine("prism gallery — Repl control");
        self.p6_repl.appendLine("type a command, press Enter");

        self.p6_status = prism.StatusBar.init(&status_panes_data);
        self.p6_tb_btn1 = prism.Button.init("File", &tb_btn_actions);
        self.p6_tb_btn1.control.ctx = self;
        self.p6_tb_btn2 = prism.Button.init("Edit", &tb_btn_actions);
        self.p6_tb_btn2.control.ctx = self;
        self.p6_tb_kids = .{ &self.p6_tb_btn1.control, &self.p6_tb_btn2.control };
        self.p6_toolbar = prism.ToolBar.init(&self.p6_tb_kids);
        self.p6_rb_kids = .{&self.p6_toolbar.control};
        self.p6_rebar = prism.Rebar.init(&self.p6_rb_kids);
        self.p6_img = prism.Image.init("[logo.png]");

        self.p6_kids = .{
            &self.p6_hdr.control,    &self.p6_repl.control,
            &self.p6_status.control, &self.p6_rebar.control,
            &self.p6_img.control,
        };
        self.p6_panel = prism.StackPanel.init(&self.p6_kids);

        // ── Page 7: Overlays & Misc ────────────────────────────────────────────────────────────────
        self.p7_hdr = prism.TextBlock.init("[ Overlay & misc controls ]");

        // Showcased in place in the page (not floated in an overlay): both render their content directly.
        self.p7_completion = prism.CompletionPopup.init(&cands);

        self.p7_popup_lbl = prism.TextBlock.init("Popup child content");
        self.p7_popup = prism.Popup.init(&self.p7_popup_lbl.control);

        self.p7_tip = prism.Tooltip.init("hover text here");

        self.p7_ctx = prism.ContextMenu.init(&ctx_items_data);

        self.p7_console = prism.Console.init();
        self.p7_console.appendLine("prism Console control");
        self.p7_console.appendLine("arrow keys scroll; Enter submits");

        // Placeholders for controls that cannot be instantiated standalone:
        //   menu      — namespace API only (MenuItem model, no retained Control widget)
        //   message_box — modal API: prism.message_box.Request/Result/ModalState, not a retained Control
        //   remote_pane — needs a live remote peer over IPC (prism.RemotePane + reconstruct)
        self.p7_ph_menu = prism.TextBlock.init("[menu] namespace: MenuItem model + parseMnemonic");
        self.p7_ph_msgbox = prism.TextBlock.init("[message_box] modal API: Request/Result/ModalState");
        self.p7_ph_remote = prism.TextBlock.init("[remote_pane] needs live remote peer");

        self.p7_kids = .{
            &self.p7_hdr.control,       &self.p7_completion.control,
            &self.p7_popup.control,     &self.p7_tip.control,
            &self.p7_ctx.control,       &self.p7_console.control,
            &self.p7_ph_menu.control,   &self.p7_ph_msgbox.control,
            &self.p7_ph_remote.control,
        };
        self.p7_panel = prism.StackPanel.init(&self.p7_kids);

        // ── TabControl: 8 pages (TabControl itself = one of the 49 controls) ─────────────────────────
        self.tab_pages = .{
            .{ .title = "Basic", .content = &self.p0_panel.control },
            .{ .title = "Text", .content = &self.p1_panel.control },
            .{ .title = "Values", .content = &self.p2_panel.control },
            .{ .title = "Date", .content = &self.p3_panel.control },
            .{ .title = "Lists", .content = &self.p4_panel.control },
            .{ .title = "Cntnrs", .content = &self.p5_panel.control },
            .{ .title = "Nav", .content = &self.p6_panel.control },
            .{ .title = "Misc", .content = &self.p7_panel.control },
        };
        self.extra_pages = 0;
        @memcpy(self.tab_all[0..NUM_PAGES], &self.tab_pages);
        self.tab_ctl = prism.TabControl.init(self.tab_all[0..NUM_PAGES]);
        self.tab_ctl.selectTab(self.current_page);

        self.outer = prism.Border.init(&self.tab_ctl.control);
        self.root_ctrl = &self.outer.control;
    }

    /// Append a HOST page to the tab strip after the built-in 8 (`error.TooManyPages` past `MAX_EXTRA_PAGES`).
    /// Call after `init`, before the tree is presented; `content` must outlive the scene. The built-in
    /// `page`/`NUM_PAGES`/`pageFocusItems` contract is unchanged: an extra page has no scene focus items.
    pub fn addPage(self: *GalleryScene, title: []const u8, content: *prism.Control) error{TooManyPages}!void {
        if (self.extra_pages >= MAX_EXTRA_PAGES) return error.TooManyPages;
        self.tab_all[NUM_PAGES + self.extra_pages] = .{ .title = title, .content = content };
        self.extra_pages += 1;
        self.tab_ctl.pages = self.tab_all[0 .. NUM_PAGES + self.extra_pages];
    }

    /// Total pages on the strip (`NUM_PAGES` + host-added).
    pub fn pageCount(self: *const GalleryScene) usize {
        return NUM_PAGES + self.extra_pages;
    }

    /// The scene's Control tree root (the outer Border), present()-able by any projection.
    pub fn root(self: *GalleryScene) *prism.Control {
        return self.root_ctrl;
    }

    /// The currently-visible page (0..NUM_PAGES).
    pub fn page(self: *const GalleryScene) usize {
        return self.current_page;
    }

    /// Switch the visible TabControl page. The host re-arranges + rebuilds its focus ring after.
    pub fn selectPage(self: *GalleryScene, p: usize) void {
        self.current_page = p % self.pageCount();
        self.tab_ctl.selectTab(self.current_page);
    }

    /// Advance to the next page (wraps). Returns the new page index.
    pub fn nextPage(self: *GalleryScene) usize {
        self.selectPage((self.current_page + 1) % self.pageCount());
        return self.current_page;
    }

    /// Retreat to the previous page (wraps). Returns the new page index.
    pub fn prevPage(self: *GalleryScene) usize {
        self.selectPage(if (self.current_page > 0) self.current_page - 1 else self.pageCount() - 1);
        return self.current_page;
    }

    /// Which tab the strip position `(x, y)` names, or null (`TabControl.tabAt` — the strip owns its
    /// own layout next to the renderer that defines it). A host routes a tab-strip click through this.
    pub fn tabAt(self: *GalleryScene, x: u16, y: u16) ?usize {
        return self.tab_ctl.tabAt(x, y);
    }

    /// Fill `out` with the INTERACTIVE (on_keystroke) controls on `p`, in tab order — the host's FocusRing
    /// items for that page (incl. the Accordion section headers, whose `_accordion` back-pointers `Accordion.childrenFn` seats on the first walk).
    /// Returns the count written; `MAX_PAGE_FOCUS` is the widest page's item count.
    pub fn pageFocusItems(self: *GalleryScene, p: usize, out: *[MAX_PAGE_FOCUS]*prism.Control) usize {
        var n: usize = 0;
        switch (p) {
            0 => { // Basic: Button, Checkbox, RadioA, RadioB, TextInput
                out[n] = &self.p0_btn.control;
                n += 1;
                out[n] = &self.p0_chk.control;
                n += 1;
                out[n] = &self.p0_ra.control;
                n += 1;
                out[n] = &self.p0_rb.control;
                n += 1;
                out[n] = &self.p0_field.control;
                n += 1;
            },
            1 => { // Text: TextArea, ComboBox, Tag (closable)
                out[n] = &self.p1_ta.control;
                n += 1;
                out[n] = &self.p1_combo.control;
                n += 1;
                out[n] = &self.p1_tag.control;
                n += 1;
            },
            2 => { // Values: Slider, NumericUpDown, Stepper, ColorPicker, TimePicker, ScrollBar
                out[n] = &self.p2_slider.control;
                n += 1;
                out[n] = &self.p2_nud.control;
                n += 1;
                out[n] = &self.p2_stepper.control;
                n += 1;
                out[n] = &self.p2_color.control;
                n += 1;
                out[n] = &self.p2_tpick.control;
                n += 1;
                out[n] = &self.p2_sbar.control;
                n += 1;
            },
            3 => { // Date & Nav: DatePicker, Calendar, Pagination
                out[n] = &self.p3_dpick.control;
                n += 1;
                out[n] = &self.p3_cal.control;
                n += 1;
                out[n] = &self.p3_pager.control;
                n += 1;
            },
            4 => { // Lists: List (focus on the List — follow_sv scrolls the viewport), PropertyGrid, TreeView, TableView
                out[n] = &self.p4_lst.control;
                n += 1; // List handles arrow nav; follow_sv scrolls the SV viewport
                out[n] = &self.p4_pgrid.control;
                n += 1;
                out[n] = &self.p4_tv.control;
                n += 1;
                out[n] = &self.p4_tbl.control;
                n += 1;
            },
            5 => { // Containers: Expander, Accordion sec headers, SplitView, ScrollViewer
                out[n] = &self.p5_exp.control;
                n += 1;
                out[n] = &self.acc_secs[0].header_ctrl;
                n += 1;
                out[n] = &self.acc_secs[1].header_ctrl;
                n += 1;
                out[n] = &self.p5_split.control;
                n += 1;
                out[n] = &self.p5_sv.control;
                n += 1;
            },
            6 => { // Nav: Repl, ToolBar buttons
                out[n] = &self.p6_repl.control;
                n += 1;
                out[n] = &self.p6_tb_btn1.control;
                n += 1;
                out[n] = &self.p6_tb_btn2.control;
                n += 1;
            },
            7 => { // Misc: Console
                out[n] = &self.p7_console.control;
                n += 1;
            },
            else => {},
        }
        return n;
    }

    /// True once the Page-0 Run button's `.invoke` handler has fired (a click/Enter reached the live
    /// tree). A host polls this after routing input to observe the click→invoke wire end-to-end.
    pub fn runClicked(self: *const GalleryScene) bool {
        return self.run_flag;
    }

    /// Advance any per-frame animation (the Page-1 Spinner). A host calls this each frame.
    pub fn tick(self: *GalleryScene) void {
        self.p1_spin.tick();
    }
};

// ── host tests (pulled into `zig build test` via the barrel; the scene imports only prism) ─────────
const testing = std.testing;

test "GalleryScene: init builds an 8-page tree; root() is the outer Border" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    try testing.expect(scene.root() == &scene.outer.control);
    try testing.expectEqual(@as(usize, 0), scene.page());
    // The TabControl carries all 8 pages.
    try testing.expectEqual(@as(usize, NUM_PAGES), scene.tab_ctl.pages.len);
    // The allocating controls populated their rows (revert-proof for the alloc threading).
    try testing.expectEqual(@as(usize, LIST_LEN), scene.p4_lst.items.len);
    try testing.expect(scene.p4_tv.rows.len >= 3); // 3 roots (branch expanded → +2 children)
    try testing.expectEqual(@as(usize, tbl_rows_data.len), scene.p4_tbl.rows.len);
}

test "GalleryScene: page navigation wraps + drives the TabControl selection" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    try testing.expectEqual(@as(usize, 1), scene.nextPage());
    try testing.expectEqual(@as(usize, 1), scene.tab_ctl.selected.local);
    try testing.expectEqual(@as(usize, 0), scene.prevPage());
    try testing.expectEqual(@as(usize, NUM_PAGES - 1), scene.prevPage()); // wraps below 0
    scene.selectPage(4);
    try testing.expectEqual(@as(usize, 4), scene.page());
}

test "GalleryScene: the Run button's action reaches run_flag through control.ctx (revert-proof)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    try testing.expect(!scene.runClicked());
    // Drive the command exactly as a click/keyboard invoke does.
    try prism.invokeAction(&scene.p0_btn.control, .invoke, .{ .held = &.{} });
    try testing.expect(scene.runClicked());
    // The ctx the handler recovers is the scene itself (the opaque-context contract).
    try testing.expect(scene.p0_btn.control.ctx == @as(?*anyopaque, &scene));
}

test "GalleryScene: the toolbar buttons and the closable Tag have live handlers (no NoHandler)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    try prism.invokeAction(&scene.p6_tb_btn1.control, .invoke, .{ .held = &.{} });
    try prism.invokeAction(&scene.p6_tb_btn2.control, .invoke, .{ .held = &.{} });
    try testing.expectEqual(@as(u32, 2), scene.tb_clicks);
    try prism.invokeAction(&scene.p1_tag.control, .invoke, .{ .held = &.{} });
    try testing.expectEqual(@as(u32, 1), scene.tag_closes);
}

test "GalleryScene: pageFocusItems returns each page's interactive controls in tab order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    var items: [MAX_PAGE_FOCUS]*prism.Control = undefined;
    try testing.expectEqual(@as(usize, 5), scene.pageFocusItems(0, &items)); // Basic: 5 interactive
    try testing.expect(items[0] == &scene.p0_btn.control);
    try testing.expectEqual(@as(usize, 6), scene.pageFocusItems(2, &items)); // Values: 6
    try testing.expectEqual(@as(usize, 5), scene.pageFocusItems(5, &items)); // Containers: 5 (incl. 2 acc headers)
    try testing.expect(items[1] == &scene.acc_secs[0].header_ctrl);
    try testing.expectEqual(@as(usize, 1), scene.pageFocusItems(7, &items)); // Misc: Console only
}

test "GalleryScene: Page 4 long list — ScrollViewer wrapper + follow_sv wired for cell-mode scroll" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    // The List has 30 items — intentionally longer than a typical viewport.
    try testing.expectEqual(@as(usize, LIST_LEN), scene.p4_lst.items.len);
    // The ScrollViewer wraps the List.
    try testing.expectEqual(&scene.p4_lst.control, scene.p4_sv_lst.child);
    // The follow_sv link is wired so arrow navigation auto-scrolls the viewport.
    try testing.expectEqual(&scene.p4_sv_lst, scene.p4_lst.follow_sv);
    // The scrollbar gutter is enabled.
    try testing.expect(scene.p4_sv_lst.show_scrollbar);
    // pageFocusItems for page 4 still exposes the List (not the ScrollViewer) as the focus target.
    var items: [MAX_PAGE_FOCUS]*prism.Control = undefined;
    try testing.expectEqual(@as(usize, 4), scene.pageFocusItems(4, &items));
    try testing.expect(items[0] == &scene.p4_lst.control); // List gets focus (not the SV)
}

test "GalleryScene: addPage appends host pages to the strip; navigation wraps over all of them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scene: GalleryScene = undefined;
    try scene.init(arena.allocator());
    var extra = prism.TextBlock.init("host page");
    try testing.expectEqual(@as(usize, NUM_PAGES), scene.pageCount());
    try scene.addPage("Host", &extra.control);
    try testing.expectEqual(@as(usize, NUM_PAGES + 1), scene.pageCount());
    try testing.expectEqual(@as(usize, NUM_PAGES + 1), scene.tab_ctl.pages.len);
    try testing.expect(scene.tab_ctl.pages[NUM_PAGES].content == &extra.control);
    scene.selectPage(NUM_PAGES);
    try testing.expectEqual(@as(usize, NUM_PAGES), scene.page());
    try testing.expectEqual(@as(usize, 0), scene.nextPage()); // wraps over the extra page too
    try testing.expectEqual(@as(usize, NUM_PAGES), scene.prevPage());
    var items: [MAX_PAGE_FOCUS]*prism.Control = undefined;
    try testing.expectEqual(@as(usize, 0), scene.pageFocusItems(NUM_PAGES, &items)); // no scene focus items
    var i: usize = 1;
    while (i < MAX_EXTRA_PAGES) : (i += 1) try scene.addPage("x", &extra.control);
    try testing.expectError(error.TooManyPages, scene.addPage("x", &extra.control));
}
