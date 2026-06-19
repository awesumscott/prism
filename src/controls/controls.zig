//! controls — the widgets (sub-barrel). Leaf controls live here; `panels/` holds the layout
//! containers and `decorators/` the single-child wrappers. Grows widely: Checkbox, TextInput, Slider,
//! ProgressBar, List, … (leaves); Dock/Wrap/Canvas (panels); ScrollViewer/Viewbox (decorators).

pub const TextBlock = @import("text_block.zig").TextBlock;
pub const Button = @import("button.zig").Button;
pub const Checkbox = @import("checkbox.zig").Checkbox;
pub const List = @import("list.zig").List;
// ── new controls (append-only; orchestrator may union-merge) ──────────────────────────────────────
pub const TextInput = @import("text_input.zig").TextInput;
pub const TextInputTyped = @import("text_input.zig").TextInputTyped;
pub const ProgressBar = @import("progress_bar.zig").ProgressBar;
pub const RadioButton = @import("radio_button.zig").RadioButton;
pub const ComboBox = @import("combo_box.zig").ComboBox;
pub const Slider = @import("slider.zig").Slider;

const panels = @import("panels/panels.zig");
pub const StackPanel = panels.StackPanel;
pub const Orientation = panels.Orientation;
pub const ChildAttrs = panels.ChildAttrs;
pub const Grid = panels.Grid;
pub const Track = panels.Track;
pub const GridPos = panels.GridPos;
pub const MAX_GRID_TRACKS = panels.MAX_GRID_TRACKS;
pub const GridChildAttrs = panels.GridChildAttrs;

const decorators = @import("decorators/decorators.zig");
pub const Border = decorators.Border;

test {
    _ = @import("text_block.zig");
    _ = @import("button.zig");
    _ = @import("checkbox.zig");
    _ = @import("list.zig");
    _ = @import("text_input.zig");
    _ = @import("progress_bar.zig");
    _ = @import("radio_button.zig");
    _ = @import("combo_box.zig");
    _ = @import("slider.zig");
    _ = panels;
    _ = decorators;
}
