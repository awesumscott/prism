//! Layout context — the per-projection measurement the layout pass consults. It is **threaded through
//! `measure`** (by value), not a global: a global would preclude two projections / windows in one
//! process (multi-window, mixed DPI) and make layout tests non-hermetic (the `glyphs` global already
//! shows that tax). The library ships the pure `cell` context (display columns × 1-row lines); a
//! pixel/native backend injects a font/native one.
//!
//! Only text-shaped numbers are unit-specific — leaf text width and the per-line height. The layout
//! *combinators* (StackPanel sum/max, Grid star-resolve) are unit-polymorphic and read nothing here.
//! Structural chrome a control *draws as text* (a `Button`'s `[ ]`, a `Border`'s frame glyphs) is
//! measured through `textWidth` too, so it scales with the unit. See docs/rendering-projections.md.

const unicode = @import("../text/unicode.zig");

pub const LayoutContext = struct {
    /// Natural display width of `str` in this projection's unit (cell: columns; pixel: device units).
    textWidth: *const fn (str: []const u8) u16,
    /// Height of one text line in this unit (cell: 1 row; pixel: the font's line height).
    line_height: u16 = 1,
    /// Size of one **abstract layout unit** in this projection's measure-units — what `Grid.Track.fixed`
    /// (and future spacing tokens) are authored in, so one tree's fixed sizes serve every projection.
    /// Cells: 1×1 (a fixed of 16 = 16 columns); a pixel context scales by these (16 = 16 unit-widths).
    unit_w: u16 = 1,
    unit_h: u16 = 1,
};

fn cellTextWidth(str: []const u8) u16 {
    return unicode.displayWidth(str);
}

/// The default: character cells. Pure, in the library; every terminal + framebuffer backend reuses it.
pub const cell: LayoutContext = .{ .textWidth = cellTextWidth, .line_height = 1 };
