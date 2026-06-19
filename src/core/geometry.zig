//! Geometry primitives shared across layout. Grows here: `Point`, `Thickness` (margin/padding), the
//! alignment enums, etc.

pub const Size = struct { w: u16 = 0, h: u16 = 0 };
pub const Rect = struct { x: u16 = 0, y: u16 = 0, w: u16 = 0, h: u16 = 0 };
