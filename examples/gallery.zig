//! Example: the control gallery (headless — `zig build run-gallery`, runs anywhere, no TTY).
//!
//! Builds ONE large tree mixing the breadth of prism controls — TextBlock, Button, Checkbox,
//! RadioButton group, Slider, ProgressBar, ComboBox, TextInput, a TabControl with two pages,
//! a GroupBox, a TreeView, a TableView, a ToolBar, a StatusBar, a ScrollBar, all composed
//! inside StackPanels, a Grid, and a DockPanel — renders it to a cell `Surface`, and dumps
//! the result as plain text. Proves the controls compose and lay out together.
//!
//! The gallery is assertion-free and deterministic (no user input, no signals that mutate during
//! the run). It's a demonstration, not a test — but it must compile and produce output.

const std = @import("std");
const prism = @import("prism");

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    // ── Surface dimensions for the render ──────────────────────────────────────────────────────────
    const W: u16 = 72;
    const H: u16 = 50;

    // ── Signals ────────────────────────────────────────────────────────────────────────────────────
    var radio_group = prism.Signal(usize).init(0);
    var slider_val  = prism.Signal(f32).init(0.4);
    var progress_val = prism.Signal(f32).init(0.65);

    // ── 1. TextBlock samples ───────────────────────────────────────────────────────────────────────
    var heading = prism.TextBlock.init("prism control gallery");
    heading.fg = .green;
    var sub = prism.TextBlock.init("one tree · many controls · single cell render");
    sub.fg = .cyan;
    var sep0 = prism.Separator.initOriented(.horizontal);

    // ── 2. Button row ─────────────────────────────────────────────────────────────────────────────
    var btn_ok     = prism.Button.init("  OK  ", &.{.{ .verb = .invoke }});
    var btn_cancel = prism.Button.init("Cancel", &.{.{ .verb = .invoke }});
    var btn_help   = prism.Button.init(" Help ", &.{.{ .verb = .invoke }});
    const btn_kids = [_]*prism.Control{
        &btn_ok.control, &btn_cancel.control, &btn_help.control,
    };
    var btn_row = prism.StackPanel.init(&btn_kids);
    btn_row.orientation = .horizontal;
    btn_row.spacing = 1;

    // ── 3. Checkbox ───────────────────────────────────────────────────────────────────────────────
    var cb_wrap  = prism.Checkbox.init("Enable word wrap", false);
    var cb_bold  = prism.Checkbox.init("Bold text",        true);
    var cb_debug = prism.Checkbox.init("Debug output",     false);

    // ── 4. RadioButton group ──────────────────────────────────────────────────────────────────────
    var rb0 = prism.RadioButton.init("Left",   0, &radio_group);
    var rb1 = prism.RadioButton.init("Centre", 1, &radio_group);
    var rb2 = prism.RadioButton.init("Right",  2, &radio_group);
    const rb_kids = [_]*prism.Control{
        &rb0.control, &rb1.control, &rb2.control,
    };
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

    // ── 9. ScrollBar (new this wave) ──────────────────────────────────────────────────────────────
    var vscroll = prism.ScrollBar.initNamed("v-scroll", .vertical);
    vscroll.value = 0.3;
    vscroll.thumb_ratio = 0.2;
    var hscroll = prism.ScrollBar.initNamed("h-scroll", .horizontal);
    hscroll.value = 0.6;
    hscroll.thumb_ratio = 0.35;
    var scroll_label = prism.TextBlock.init("Scrollbars:");

    // ── 10. ToolBar ───────────────────────────────────────────────────────────────────────────────
    var tb_new  = prism.Button.init("[New]",  &.{.{ .verb = .invoke }});
    var tb_open = prism.Button.init("[Open]", &.{.{ .verb = .invoke }});
    var tb_save = prism.Button.init("[Save]", &.{.{ .verb = .invoke }});
    const toolbar_kids = [_]*prism.Control{
        &tb_new.control, &tb_open.control, &tb_save.control,
    };
    var toolbar = prism.ToolBar.init(&toolbar_kids);

    // ── 11. TreeView ──────────────────────────────────────────────────────────────────────────────
    var tree_children_a = [_]prism.TreeNode{
        .{ .label = "kernel",  .children = &.{} },
        .{ .label = "user",    .children = &.{} },
        .{ .label = "annex",   .children = &.{} },
    };
    var tree_roots = [_]prism.TreeNode{
        .{ .label = "src",  .children = &tree_children_a, .expanded = true },
        .{ .label = "docs", .children = &.{} },
        .{ .label = "tools",.children = &.{} },
    };
    var tree = try prism.TreeView.init(alloc, &tree_roots);
    var tree_label = prism.TextBlock.init("Files:");

    // ── 12. TableView ─────────────────────────────────────────────────────────────────────────────
    const columns = [_]prism.Column{
        .{ .title = "Name",    .width = 16 },
        .{ .title = "Version", .width = 8  },
        .{ .title = "Status",  .width = 10 },
    };
    const row0 = [_][]const u8{ "zig",      "0.16",   "installed" };
    const row1 = [_][]const u8{ "prism",    "wave-4", "wip"       };
    const row2 = [_][]const u8{ "enixnet",  "2.1",    "live"      };
    const table_rows = [_][]const []const u8{ &row0, &row1, &row2 };
    var table = try prism.TableView.init(alloc, &columns, &table_rows);
    var table_label = prism.TextBlock.init("Packages:");

    // ── 13. TabControl with two pages ─────────────────────────────────────────────────────────────
    // Page 1: a small form with Checkbox + ComboBox
    const form_items_a = [_]prism.Track{ .{ .fixed = 12 }, .{ .star = 1 } };
    const form_rows_a  = [_]prism.Track{ .auto, .auto };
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

    // Page 2: Slider + ProgressBar
    var page2_lbl_sl  = prism.TextBlock.init("Volume");
    var page2_lbl_pr  = prism.TextBlock.init("Loading");
    const form_items_b = [_]prism.Track{ .{ .fixed = 10 }, .{ .star = 1 } };
    const form_rows_b  = [_]prism.Track{ .auto, .auto };
    const form_kids_b  = [_]*prism.Control{
        &page2_lbl_sl.control,  &slider.control,
        &page2_lbl_pr.control,  &progress.control,
    };
    const form_place_b = [_]prism.GridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
    };
    var form_grid_b = prism.Grid.init(&form_items_b, &form_rows_b, &form_kids_b, &form_place_b);

    const tab_pages = [_]prism.TabPage{
        .{ .title = "Settings", .content = &form_grid_a.control },
        .{ .title = "Values",   .content = &form_grid_b.control },
    };
    var tabs = prism.TabControl.init(&tab_pages);

    // ── 14. StatusBar ─────────────────────────────────────────────────────────────────────────────
    const status_panes = [_][]const u8{ "Ready", "Ln 1, Col 1", "UTF-8" };
    var status_bar = prism.StatusBar.init(&status_panes);

    // ── Compose the main body ──────────────────────────────────────────────────────────────────────
    // A Grid form: labels in col 0, controls in col 1.
    const form_cols = [_]prism.Track{ .{ .fixed = 12 }, .{ .star = 1 } };
    const form_rows = [_]prism.Track{
        .auto, // row 0: radio buttons (span handled by giving them to col 1 — label empty)
        .auto, // row 1: input
        .auto, // row 2: checkboxes
        .auto, // row 3: scrollbars
        .auto, // row 4: tree
        .auto, // row 5: table
    };
    var empty0 = prism.TextBlock.init("");
    var empty1 = prism.TextBlock.init("");

    // Checkbox column (vertical StackPanel)
    const cb_kids = [_]*prism.Control{
        &cb_bold.control, &cb_debug.control,
    };
    var cb_stack = prism.StackPanel.init(&cb_kids);

    // Scrollbar row: hscroll + vscroll side by side (we give them a small stack to show both)
    const scroll_row_kids = [_]*prism.Control{
        &hscroll.control, &vscroll.control,
    };
    var scroll_row = prism.StackPanel.init(&scroll_row_kids);
    scroll_row.orientation = .horizontal;
    scroll_row.spacing = 1;

    const main_kids = [_]*prism.Control{
        &empty0.control,           &rb_box.control,
        &input_label.control,      &text_input.control,
        &empty1.control,           &cb_stack.control,
        &scroll_label.control,     &scroll_row.control,
        &tree_label.control,       &tree.control,
        &table_label.control,      &table.control,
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

    // ── DockPanel: toolbar top, status bar bottom, tabs + main grid centre ────────────────────────
    var tabs_label = prism.TextBlock.init("Tab pages:");
    var empty_sep = prism.Separator.initOriented(.horizontal);
    const body_kids = [_]*prism.Control{
        &tabs_label.control, &tabs.control, &empty_sep.control, &main_grid.control,
    };
    var body_stack = prism.StackPanel.init(&body_kids);

    // Outer DockPanel: toolbar top, status bottom, body fills centre
    const dock_kids = [_]*prism.Control{
        &toolbar.control,    // top
        &status_bar.control, // bottom
        &body_stack.control, // fill (last child)
    };
    const docks = [_]prism.Dock{ .top, .bottom, .top };
    var dock = prism.DockPanel.init(&dock_kids);
    dock.docks = &docks;

    // ── Header: heading + sub + separator + buttons ────────────────────────────────────────────────
    const outer_kids = [_]*prism.Control{
        &heading.control,
        &sub.control,
        &sep0.control,
        &btn_row.control,
        &dock.control,
    };
    var outer = prism.StackPanel.init(&outer_kids);
    var root = prism.Border.init(&outer.control);
    root.fg = .blue;

    // ── Render ────────────────────────────────────────────────────────────────────────────────────
    var surface = try prism.Surface.init(alloc, W, H);
    defer surface.deinit(alloc);
    var sched = prism.Scheduler.init(&root.control);
    const area = prism.Rect{ .x = 0, .y = 0, .w = W, .h = H };

    _ = sched.frame(&surface, area);

    std.debug.print("prism gallery — {d}×{d} cell render\n", .{ W, H });
    std.debug.print("controls: TextBlock, Button×6, Checkbox×3, RadioButton×3, Slider,\n", .{});
    std.debug.print("  ProgressBar, ComboBox, TextInput, TabControl (2 pages), GroupBox,\n", .{});
    std.debug.print("  TreeView, TableView, ToolBar, StatusBar, ScrollBar (V+H), Border,\n", .{});
    std.debug.print("  StackPanel, Grid, DockPanel, Separator\n\n", .{});
    surface.dumpPlain();

    // ── Show a second frame after a ScrollBar reactive update ─────────────────────────────────────
    vscroll.setValue(0.8);
    _ = sched.frame(&surface, area);
    std.debug.print("\n[after scrollbar adjust to 0.8 — reactive repaint]\n", .{});
    surface.dumpPlain();

    // ── Semantic view (untrusted agent sees the public control structure) ──────────────────────────
    std.debug.print("\nsemantic projection (untrusted agent, no caps):\n", .{});
    var sem = prism.SemanticText{};
    prism.semanticView(&root.control, .{}, &sem);
    std.debug.print("{s}", .{sem.slice()});
}
