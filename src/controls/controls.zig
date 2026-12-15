//! controls — the widgets (sub-barrel). Leaf controls live here; `panels/` holds the layout
//! containers and `decorators/` the single-child wrappers.

const std = @import("std");

pub const TextBlock = @import("text_block.zig").TextBlock;
pub const Button = @import("button.zig").Button;
pub const Checkbox = @import("checkbox.zig").Checkbox;
pub const List = @import("list.zig").List;
pub const Copy = @import("copy.zig").Copy; // List / TableView / TreeView copy mode
pub const OnCopied = @import("copy.zig").OnCopied;
// ── new controls (append-only; orchestrator may union-merge) ──────────────────────────────────────
pub const TextInput = @import("text_input.zig").TextInput;
pub const TextInputTyped = @import("text_input.zig").TextInputTyped;
pub const ProgressBar = @import("progress_bar.zig").ProgressBar;
pub const RadioButton = @import("radio_button.zig").RadioButton;
pub const ComboBox = @import("combo_box.zig").ComboBox;
pub const Slider = @import("slider.zig").Slider;
pub const RangeValue = @import("range_value.zig").RangeValue; // the bounded-value model Slider/NumericUpDown/ProgressBar share
pub const toI32Saturating = @import("range_value.zig").toI32Saturating; // f32 -> i32 for integer-backed natives (win32 updown): NaN 0, saturating
pub const ClampedIndex = @import("clamped_index.zig").ClampedIndex; // the clamped-position model Pagination/Stepper share
pub const ScrollBar = @import("scroll_bar.zig").ScrollBar;
pub const ScrollBarOrientation = @import("scroll_bar.zig").Orientation;
// container controls (compose children): a titled frame, a tabbed page container, a scrolling viewport
pub const Mount = @import("mount.zig").Mount; // stable one-child mount point — the subtree-swap seam
pub const GroupBox = @import("group_box.zig").GroupBox;
pub const TabControl = @import("tab_control.zig").TabControl;
pub const TabPage = @import("tab_control.zig").Page;
pub const ScrollViewer = @import("scroll_viewer.zig").ScrollViewer;
// data controls (compose children + custom render): a hierarchical tree, a columned grid
pub const TreeView = @import("tree_view.zig").TreeView;
pub const TreeNode = @import("tree_view.zig").TreeNode;
pub const TableView = @import("table_view.zig").TableView;
pub const Column = @import("table_view.zig").Column;
pub const CellButton = @import("table_view.zig").CellButton;
pub const DisplayRow = @import("table_view.zig").DisplayRow;
pub const DataRow = @import("table_view.zig").DataRow;

const panels = @import("panels/panels.zig");
pub const StackPanel = panels.StackPanel;
pub const Orientation = panels.Orientation;
pub const ChildAttrs = panels.ChildAttrs;
pub const Grid = panels.Grid;
pub const Track = panels.Track;
pub const GridPos = panels.GridPos;
pub const MAX_GRID_TRACKS = panels.MAX_GRID_TRACKS;
pub const GridChildAttrs = panels.GridChildAttrs;
// ── new panels (append-only; orchestrator may union-merge) ───────────────────────────────────────
pub const Canvas = panels.Canvas;
pub const CanvasPos = panels.CanvasPos;
pub const CanvasChildAttrs = panels.CanvasChildAttrs;
pub const DockPanel = panels.DockPanel;
pub const Dock = panels.Dock;
pub const DockChildAttrs = panels.DockChildAttrs;
pub const WrapPanel = panels.WrapPanel;
pub const WrapChildAttrs = panels.WrapChildAttrs;
pub const UniformGrid = panels.UniformGrid;
pub const UniformGridChildAttrs = panels.UniformGridChildAttrs;
pub const TileBox = panels.TileBox;
pub const TileOrientation = panels.TileOrientation;
pub const MAX_TILE_PEERS = panels.MAX_TILE_PEERS;

const decorators = @import("decorators/decorators.zig");
pub const Border = decorators.Border;
pub const Themed = decorators.Themed;
// ── long-tail controls (append-only; orchestrator may union-merge) ────────────────────────────────
pub const Separator = @import("separator.zig").Separator;
pub const NumericUpDown = @import("numeric_up_down.zig").NumericUpDown;
pub const Image = @import("image.zig").Image;
pub const Expander = @import("expander.zig").Expander;
pub const ToolBar = @import("tool_bar.zig").ToolBar;
pub const MAX_TB_BUTTONS = @import("tool_bar.zig").MAX_TB_BUTTONS;
pub const Rebar = @import("rebar.zig").Rebar;
pub const MAX_REBAR_BANDS = @import("rebar.zig").MAX_REBAR_BANDS;
pub const StatusBar = @import("status_bar.zig").StatusBar;
// Modal-message + menu MODELS (not retained controls — transient interaction / command structures).
pub const message_box = @import("message_box.zig");
pub const menu = @import("menu.zig");
pub const context_menu = @import("context_menu.zig"); // namespace: Item, cap-attenuation helpers
pub const SplitView = @import("split_view.zig").SplitView;
pub const SplitViewOrientation = @import("split_view.zig").Orientation;
pub const Breadcrumb = @import("breadcrumb.zig").Breadcrumb;
pub const BreadcrumbSegment = @import("breadcrumb.zig").Segment;
pub const Pagination = @import("pagination.zig").Pagination;
pub const Stepper = @import("stepper.zig").Stepper;
// ── composite cell controls (append-only; orchestrator may union-merge) ───────────────────────────
pub const Accordion = @import("accordion.zig").Accordion;
pub const AccordionSection = @import("accordion.zig").Section;
pub const AccordionMaxSections = @import("accordion.zig").MAX_SECTIONS;
pub const Card = @import("card.zig").Card;
pub const Badge = @import("badge.zig").Badge;
pub const Tag = @import("tag.zig").Tag;
pub const Avatar = @import("avatar.zig").Avatar;
pub const TextArea = @import("text_area.zig").TextArea;
pub const TextAreaTyped = @import("text_area.zig").TextAreaTyped;
pub const PropertyGrid = @import("property_grid.zig").PropertyGrid;
pub const PropertyRow = @import("property_grid.zig").PropertyRow;
pub const Spinner = @import("spinner.zig").Spinner;
// ── date/time/color composite cell controls (append-only) ────────────────────────────────────────
pub const Calendar = @import("calendar.zig").Calendar;
pub const weekdayOf1st = @import("calendar.zig").weekdayOf1st;
pub const daysInMonth = @import("calendar.zig").daysInMonth;
pub const CAL_MIN_W = @import("calendar.zig").CAL_MIN_W;
pub const CAL_ROWS = @import("calendar.zig").CAL_ROWS;
pub const DatePicker = @import("date_picker.zig").DatePicker;
pub const DATE_PICKER_H = @import("date_picker.zig").DATE_PICKER_H;
pub const TimePicker = @import("time_picker.zig").TimePicker;
pub const TIME_PICKER_W = @import("time_picker.zig").TIME_PICKER_W;
pub const ColorPicker = @import("color_picker.zig").ColorPicker;
pub const COLOR_PICKER_W = @import("color_picker.zig").COLOR_PICKER_W;
pub const COLOR_PICKER_H = @import("color_picker.zig").COLOR_PICKER_H;
pub const PALETTE = @import("color_picker.zig").PALETTE;
// ── overlay-layer controls (popups/flyouts/tooltips — float ABOVE the main tree via OverlayLayer) ─────
pub const Tooltip = @import("tooltip.zig").Tooltip;
pub const Popup = @import("popup.zig").Popup;
pub const ContextMenu = @import("context_menu.zig").ContextMenu;
pub const ContextMenuItem = @import("context_menu.zig").Item; // { menu_item: menu.MenuItem, cap }
pub const CompletionPopup = @import("completion_popup.zig").CompletionPopup;
pub const COMPLETION_POPUP_MAX_VISIBLE = @import("completion_popup.zig").DEFAULT_MAX_VISIBLE;

// ── styled-run inline text (append-only) ─────────────────────────────────────────────────────────
pub const RichText = @import("rich_text.zig").RichText;
pub const RichTextRun = @import("rich_text.zig").Run;
// ── terminal/REPL controls (append-only) ─────────────────────────────────────────────────────────
pub const Console = @import("console.zig").Console;
pub const ConsoleTyped = @import("console.zig").ConsoleTyped;
pub const ConsoleConfig = @import("console.zig").ConsoleConfig;
pub const Repl = @import("repl.zig").Repl;
pub const ReplTyped = @import("repl.zig").ReplTyped;
// ── embedded remote-projection control + its prism-pure consumer core (Enix's semantic-embed.md S1) ───────
pub const RemotePane = @import("remote_pane.zig").RemotePane;
pub const remote_pane = @import("remote_pane.zig"); // the reconstruct→render core: ReconNode/reconstruct/renderInto
pub const WindowLeaf = @import("window_leaf.zig").WindowLeaf; // the opaque-pixel tiling leaf (Enix's tiling-as-prism.md keystone)

// ContextMenu and CompletionPopup share one semantic-face cap (sem_items.zig): a file that restates it fails to build.
comptime {
    const sem_items = @import("sem_items.zig");
    std.debug.assert(@import("context_menu.zig").MAX_SEM_ITEMS == sem_items.MAX_SEM_ITEMS);
    std.debug.assert(@import("completion_popup.zig").MAX_SEM_ITEMS == sem_items.MAX_SEM_ITEMS);
    std.debug.assert(@import("context_menu.zig").ContextMenu.SEM_NAMES_CAP == sem_items.SEM_NAMES_CAP);
    std.debug.assert(@import("completion_popup.zig").SEM_NAMES_CAP == sem_items.SEM_NAMES_CAP);
}

test {
    std.testing.refAllDecls(@This()); // every exported control, so a control the lists below forget (Mount, Rebar) still runs its tests
    _ = @import("box_chrome.zig");
    _ = @import("scroll_cursor.zig");
    _ = @import("copy.zig");
    _ = @import("line_ring.zig");
    _ = @import("sem_items.zig");
    _ = @import("frame_glyphs.zig");
    _ = @import("frame_geom.zig");
    _ = @import("text_block.zig");
    _ = @import("button.zig");
    _ = @import("checkbox.zig");
    _ = @import("list.zig");
    _ = @import("text_input.zig");
    _ = @import("progress_bar.zig");
    _ = @import("radio_button.zig");
    _ = @import("combo_box.zig");
    _ = @import("slider.zig");
    _ = @import("scroll_bar.zig");
    _ = @import("group_box.zig");
    _ = @import("tab_control.zig");
    _ = @import("scroll_viewer.zig");
    _ = @import("tree_view.zig");
    _ = @import("table_view.zig");
    _ = panels;
    _ = decorators;
    _ = @import("separator.zig");
    _ = @import("numeric_up_down.zig");
    _ = @import("image.zig");
    _ = @import("expander.zig");
    _ = @import("disclosure.zig");
    _ = @import("tool_bar.zig");
    _ = @import("status_bar.zig");
    _ = @import("message_box.zig");
    _ = @import("menu.zig");
    _ = @import("split_view.zig");
    _ = @import("breadcrumb.zig");
    _ = @import("pagination.zig");
    _ = @import("stepper.zig");
    _ = @import("accordion.zig");
    _ = @import("card.zig");
    _ = @import("badge.zig");
    _ = @import("tag.zig");
    _ = @import("avatar.zig");
    _ = @import("text_area.zig");
    _ = @import("text_row.zig");
    _ = @import("property_grid.zig");
    _ = @import("spinner.zig");
    _ = @import("tier_glyphs_test.zig");
    _ = @import("focus_cue_test.zig");
    _ = @import("style_census_test.zig");
    _ = @import("elevation_test.zig");
    _ = @import("mnemonic_controls_test.zig");
    _ = @import("calendar.zig");
    _ = @import("date_picker.zig");
    _ = @import("time_picker.zig");
    _ = @import("color_picker.zig");
    _ = @import("tooltip.zig");
    _ = @import("popup.zig");
    _ = @import("context_menu.zig");
    _ = @import("completion_popup.zig");
    _ = @import("console.zig");
    _ = @import("repl.zig");
    _ = @import("rich_text.zig");
    _ = @import("remote_pane.zig");
    _ = @import("window_leaf.zig");
}
