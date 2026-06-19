//! render — turning the tree/surface into output (sub-barrel): `drawText` paints into a Surface;
//! the compositor presents one as a minimal ANSI delta. Grows here: damage tracking, more backends'
//! present paths.

pub const drawText = @import("draw.zig").drawText;

const compositor = @import("compositor.zig");
pub const AnsiBuf = compositor.AnsiBuf;
pub const diffToAnsi = compositor.diffToAnsi;

test {
    _ = @import("draw.zig");
    _ = compositor;
}
