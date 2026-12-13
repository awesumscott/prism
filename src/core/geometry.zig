//! Geometry primitives shared across layout. Grows here: `Point`, `Thickness` (margin/padding), the
//! alignment enums, etc.

pub const Size = struct { w: u16 = 0, h: u16 = 0 };
pub const Rect = struct {
    x: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    h: u16 = 0,

    /// Does the rect cover cell/pixel `(px, py)`? HALF-OPEN on both axes — `[x, x+w) × [y, y+h)` — so
    /// a control of width `w` covers exactly `w` columns and abutting rects never double-claim the shared
    /// edge (the cell at `x+w` belongs to the next rect, not this one). A zero-extent rect contains
    /// nothing. Saturating bounds so an `x+w` at the u16 ceiling can't wrap.
    pub fn contains(self: Rect, px: u16, py: u16) bool {
        return px >= self.x and px < self.x +| self.w and
            py >= self.y and py < self.y +| self.h;
    }

    /// `contains` at a signed point (a pointer outside the surface, or a point shifted by a scroll offset):
    /// a negative or past-the-edge coordinate is covered by nothing.
    pub fn containsSigned(self: Rect, px: i32, py: i32) bool {
        return px >= self.x and px < @as(i32, self.x) + self.w and
            py >= self.y and py < @as(i32, self.y) + self.h;
    }
};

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
    /// The margin in measure units: horizontal sides times `unit_w`, vertical sides times `unit_h`
    /// (saturating). The one place a panel turns its abstract-unit margin into the projection's units.
    pub fn scaled(self: Thickness, unit_w: u16, unit_h: u16) Thickness {
        return .{ .left = self.left *| unit_w, .right = self.right *| unit_w, .top = self.top *| unit_h, .bottom = self.bottom *| unit_h };
    }
};

test "Thickness.scaled: horizontal sides by unit_w, vertical by unit_h, saturating" {
    const t = (Thickness{ .left = 1, .top = 2, .right = 3, .bottom = 4 }).scaled(8, 16);
    try @import("std").testing.expectEqual(Thickness{ .left = 8, .top = 32, .right = 24, .bottom = 64 }, t);
    try @import("std").testing.expectEqual(@as(u16, 65535), (Thickness{ .left = 60000 }).scaled(2, 1).left);
}

/// Cross-axis alignment for a child in a `StackPanel`. `Stretch` (the default) fills the panel's
/// full cross extent. `Start`/`Center`/`End` size the child to its desired cross extent and pin it
/// to the near edge, centre, or far edge.
pub const Alignment = enum { stretch, start, center, end };
