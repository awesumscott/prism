//! panels — layout containers (sub-barrel): StackPanel, Grid, DockPanel, WrapPanel, Canvas, UniformGrid, TileBox.

const std = @import("std");

const stack_panel = @import("stack_panel.zig");
pub const StackPanel = stack_panel.StackPanel;
pub const Orientation = stack_panel.Orientation;
pub const ChildAttrs = stack_panel.ChildAttrs;

const grid = @import("grid.zig");
pub const Grid = grid.Grid;
pub const Track = grid.Track;
pub const GridPos = grid.GridPos;
pub const MAX_GRID_TRACKS = grid.MAX_GRID_TRACKS;
pub const GridChildAttrs = grid.GridChildAttrs;

// ── new panels (append-only; orchestrator may union-merge) ───────────────────────────────────────
const canvas = @import("canvas.zig");
pub const Canvas = canvas.Canvas;
pub const CanvasPos = canvas.CanvasPos;
pub const CanvasChildAttrs = canvas.CanvasChildAttrs;

const dock_panel = @import("dock_panel.zig");
pub const DockPanel = dock_panel.DockPanel;
pub const Dock = dock_panel.Dock;
pub const DockChildAttrs = dock_panel.DockChildAttrs;

const wrap_panel = @import("wrap_panel.zig");
pub const WrapPanel = wrap_panel.WrapPanel;
pub const WrapChildAttrs = wrap_panel.WrapChildAttrs;

const uniform_grid = @import("uniform_grid.zig");
pub const UniformGrid = uniform_grid.UniformGrid;
pub const UniformGridChildAttrs = uniform_grid.UniformGridChildAttrs;

const tile_box = @import("tile_box.zig");
pub const TileBox = tile_box.TileBox;
pub const TileOrientation = tile_box.Orientation; // distinct from StackPanel's `Orientation`
pub const MAX_TILE_PEERS = tile_box.MAX_PEERS;

const panel_attrs = @import("panel_attrs.zig");
pub const attrsAt = panel_attrs.attrsAt;
pub const distributeWeighted = panel_attrs.distributeWeighted;

test {
    std.testing.refAllDecls(@This()); // every exported decl, so a file the list below forgets still runs its tests
    _ = stack_panel;
    _ = grid;
    _ = canvas;
    _ = dock_panel;
    _ = wrap_panel;
    _ = uniform_grid;
    _ = tile_box;
    _ = panel_attrs;
}
