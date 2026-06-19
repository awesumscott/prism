//! Example: the control gallery rendered as NATIVE win32 widgets (`zig build run-win32_gallery`,
//! Windows targets only). The SAME breadth of controls the headless `gallery` builds, but instead of a
//! cell-`Surface` dump it opens a real USER32 window and the win32 backend realizes each control as its
//! native widget (button → BUTTON, combo → COMBOBOX, tree → SysTreeView32, …) — the composite controls
//! that have no native mapping owner-draw their cell render. The native counterpart to `gallery`; a quick
//! visual shake-out of the whole control set + the comctl32-v6 theming.

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    // ── Signals ────────────────────────────────────────────────────────────────────────────────────
    var radio_group = prism.Signal(usize).init(0);
    var slider_val = prism.Signal(f32).init(0.4);
    var progress_val = prism.Signal(f32).init(0.65);

    // ── 1. TextBlock samples ───────────────────────────────────────────────────────────────────────
    var heading = prism.TextBlock.init("prism control gallery");
    heading.fg = .green;
    var sub = prism.TextBlock.init("one tree · many controls · native widgets");
    sub.fg = .cyan;
    var sep0 = prism.Separator.initOriented(.horizontal);

    // ── 2. Button row ─────────────────────────────────────────────────────────────────────────────
    var btn_ok = prism.Button.init("  OK  ", &.{.{ .verb = .invoke }});
    var btn_cancel = prism.Button.init("Cancel", &.{.{ .verb = .invoke }});
    var btn_help = prism.Button.init(" Help ", &.{.{ .verb = .invoke }});
    const btn_kids = [_]*prism.Control{ &btn_ok.control, &btn_cancel.control, &btn_help.control };
    var btn_row = prism.StackPanel.init(&btn_kids);
    btn_row.orientation = .horizontal;
    btn_row.spacing = 1;

    // ── 3. Checkbox ───────────────────────────────────────────────────────────────────────────────
    var cb_wrap = prism.Checkbox.init("Enable word wrap", false);
    var cb_bold = prism.Checkbox.init("Bold text", true);
    var cb_debug = prism.Checkbox.init("Debug output", false);

    // ── 4. RadioButton group ──────────────────────────────────────────────────────────────────────
    var rb0 = prism.RadioButton.init("Left", 0, &radio_group);
    var rb1 = prism.RadioButton.init("Centre", 1, &radio_group);
    var rb2 = prism.RadioButton.init("Right", 2, &radio_group);
    const rb_kids = [_]*prism.Control{ &rb0.control, &rb1.control, &rb2.control };
    var rb_stack = prism.StackPanel.init(&rb_kids);
    rb_stack.orientation = .horizontal;
    rb_stack.spacing = 2;
    var rb_box = prism.GroupBox.init("Alignment", &rb_stack.control);

    // ── 5. Slider ─────────────────────────────────────────────────────────────────────────────────
    var slider = prism.Slider.initNamed("Volume", 0, 1, 0.05, 0);
    slider.bindValue(&slider_val);

    // ── 6. ProgressBar ────────────────────────────────────────────────────────────────────────────
    var progress = prism.ProgressBar.init("Loading");
    progress.bindValue(&progress_val);

    // ── 7. ComboBox ───────────────────────────────────────────────────────────────────────────────
    const combo_items = [_][]const u8{ "Apples", "Oranges", "Bananas", "Grapes" };
    var combo = prism.ComboBox.initNamed("Fruit", &combo_items);

    // ── 8. TextInput ──────────────────────────────────────────────────────────────────────────────
    var text_input = prism.TextInput.init();
    text_input.setText("edit me");
    var input_label = prism.TextBlock.init("Search:");

    // ── 9. ScrollBar ──────────────────────────────────────────────────────────────────────────────
    var vscroll = prism.ScrollBar.initNamed("v-scroll", .vertical);
    vscroll.value = 0.3;
    vscroll.thumb_ratio = 0.2;
    var hscroll = prism.ScrollBar.initNamed("h-scroll", .horizontal);
    hscroll.value = 0.6;
    hscroll.thumb_ratio = 0.35;
    var scroll_label = prism.TextBlock.init("Scrollbars:");

    // ── 10. ToolBar ───────────────────────────────────────────────────────────────────────────────
    var tb_new = prism.Button.init("[New]", &.{.{ .verb = .invoke }});
    var tb_open = prism.Button.init("[Open]", &.{.{ .verb = .invoke }});
    var tb_save = prism.Button.init("[Save]", &.{.{ .verb = .invoke }});
    const toolbar_kids = [_]*prism.Control{ &tb_new.control, &tb_open.control, &tb_save.control };
    var toolbar = prism.ToolBar.init(&toolbar_kids);

    // ── 11. TreeView ──────────────────────────────────────────────────────────────────────────────
    var tree_children_a = [_]prism.TreeNode{
        .{ .label = "kernel", .children = &.{} },
        .{ .label = "user", .children = &.{} },
        .{ .label = "annex", .children = &.{} },
    };
    var tree_roots = [_]prism.TreeNode{
        .{ .label = "src", .children = &tree_children_a, .expanded = true },
        .{ .label = "docs", .children = &.{} },
        .{ .label = "tools", .children = &.{} },
    };
    var tree = try prism.TreeView.init(alloc, &tree_roots);
    var tree_label = prism.TextBlock.init("Files:");

    // ── 12. TableView ─────────────────────────────────────────────────────────────────────────────
    const columns = [_]prism.Column{
        .{ .title = "Name", .width = 16 },
        .{ .title = "Version", .width = 8 },
        .{ .title = "Status", .width = 10 },
    };
    const row0 = [_][]const u8{ "zig", "0.16", "installed" };
    const row1 = [_][]const u8{ "prism", "wave-4", "wip" };
    const row2 = [_][]const u8{ "enixnet", "2.1", "live" };
    const table_rows = [_][]const []const u8{ &row0, &row1, &row2 };
    var table = try prism.TableView.init(alloc, &columns, &table_rows);
    var table_label = prism.TextBlock.init("Packages:");

    // ── 13. TabControl with two pages ─────────────────────────────────────────────────────────────
    const form_items_a = [_]prism.Track{ .{ .fixed = 12 }, .{ .star = 1 } };
    const form_rows_a = [_]prism.Track{ .auto, .auto };
    var form_lbl_a0 = prism.TextBlock.init("Wrap");
    var form_lbl_a1 = prism.TextBlock.init("Fruit");
    const form_kids_a = [_]*prism.Control{
        &form_lbl_a0.control, &cb_wrap.control,
        &form_lbl_a1.control, &combo.control,
    };
    const form_place_a = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
    };
    var form_grid_a = prism.Grid.init(&form_items_a, &form_rows_a, &form_kids_a, &form_place_a);

    var page2_lbl_sl = prism.TextBlock.init("Volume");
    var page2_lbl_pr = prism.TextBlock.init("Loading");
    const form_items_b = [_]prism.Track{ .{ .fixed = 10 }, .{ .star = 1 } };
    const form_rows_b = [_]prism.Track{ .auto, .auto };
    const form_kids_b = [_]*prism.Control{
        &page2_lbl_sl.control, &slider.control,
        &page2_lbl_pr.control, &progress.control,
    };
    const form_place_b = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
    };
    var form_grid_b = prism.Grid.init(&form_items_b, &form_rows_b, &form_kids_b, &form_place_b);

    const tab_pages = [_]prism.TabPage{
        .{ .title = "Settings", .content = &form_grid_a.control },
        .{ .title = "Values", .content = &form_grid_b.control },
    };
    var tabs = prism.TabControl.init(&tab_pages);

    // ── 14. StatusBar ─────────────────────────────────────────────────────────────────────────────
    const status_panes = [_][]const u8{ "Ready", "Ln 1, Col 1", "UTF-8" };
    var status_bar = prism.StatusBar.init(&status_panes);

    // ── Compose the main body (labels col 0, controls col 1) ───────────────────────────────────────
    const form_cols = [_]prism.Track{ .{ .fixed = 12 }, .{ .star = 1 } };
    const form_rows = [_]prism.Track{ .auto, .auto, .auto, .auto, .auto, .auto };
    var empty0 = prism.TextBlock.init("");
    var empty1 = prism.TextBlock.init("");

    const cb_kids = [_]*prism.Control{ &cb_bold.control, &cb_debug.control };
    var cb_stack = prism.StackPanel.init(&cb_kids);

    const scroll_row_kids = [_]*prism.Control{ &hscroll.control, &vscroll.control };
    var scroll_row = prism.StackPanel.init(&scroll_row_kids);
    scroll_row.orientation = .horizontal;
    scroll_row.spacing = 1;

    const main_kids = [_]*prism.Control{
        &empty0.control,       &rb_box.control,
        &input_label.control,  &text_input.control,
        &empty1.control,       &cb_stack.control,
        &scroll_label.control, &scroll_row.control,
        &tree_label.control,   &tree.control,
        &table_label.control,  &table.control,
    };
    const main_place = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
        .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
        .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
        .{ .row = 4, .col = 0 }, .{ .row = 4, .col = 1 },
        .{ .row = 5, .col = 0 }, .{ .row = 5, .col = 1 },
    };
    var main_grid = prism.Grid.init(&form_cols, &form_rows, &main_kids, &main_place);
    main_grid.control.role = .group;

    // ── DockPanel: toolbar top, status bottom, tabs + main grid centre ─────────────────────────────
    var tabs_label = prism.TextBlock.init("Tab pages:");
    var empty_sep = prism.Separator.initOriented(.horizontal);
    const body_kids = [_]*prism.Control{ &tabs_label.control, &tabs.control, &empty_sep.control, &main_grid.control };
    var body_stack = prism.StackPanel.init(&body_kids);

    const dock_kids = [_]*prism.Control{ &toolbar.control, &status_bar.control, &body_stack.control };
    const docks = [_]prism.Dock{ .top, .bottom, .top };
    var dock = prism.DockPanel.init(&dock_kids);
    dock.docks = &docks;

    // ── Header: heading + sub + separator + buttons ────────────────────────────────────────────────
    const outer_kids = [_]*prism.Control{ &heading.control, &sub.control, &sep0.control, &btn_row.control, &dock.control };
    var outer = prism.StackPanel.init(&outer_kids);
    var root = prism.Border.init(&outer.control);
    root.fg = .blue;

    // ── Present as native widgets ──────────────────────────────────────────────────────────────────
    var w = try win32.Window.open("prism control gallery — native (win32)", 960, 680);
    try w.present(&root.control);
    w.startSync(); // the WM_TIMER tick pushes bound-Signal changes to the HWNDs
    w.pumpUntilClosed();
    w.deinit();
}
