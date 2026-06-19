//! Geometry primitives shared across layout. Grows here: `Point`, `Thickness` (margin/padding), the
//! alignment enums, etc.

pub const Size = struct { w: u16 = 0, h: u16 = 0 };
pub const Rect = struct { x: u16 = 0, y: u16 = 0, w: u16 = 0, h: u16 = 0 };

/// Per-side margin in **abstract layout units** — the same units as `Grid.Track.fixed` and
/// `StackPanel.spacing`. A panel scales these by `LayoutContext.unit_w`/`unit_h` during Measure +
/// Arrange, so one authored value works across cell and pixel projections.
pub const Thickness = struct {
    left: u16 = 0,
    top: u16 = 0,
    right: u16 = 0,
    bottom: u16 = 0,

    pub const zero: Thickness = .{};

    /// Total horizontal cost (left + right), in abstract units.
    pub fn horiz(self: Thickness) u16 {
        return self.left +| self.right;
    }
    /// Total vertical cost (top + bottom), in abstract units.
    pub fn vert(self: Thickness) u16 {
        return self.top +| self.bottom;
    }
};

/// Cross-axis alignment for a child in a `StackPanel`. `Stretch` (the default) fills the panel's
/// full cross extent. `Start`/`Center`/`End` size the child to its desired cross extent and pin it
/// to the near edge, centre, or far edge.
pub const Alignment = enum { stretch, start, center, end };
