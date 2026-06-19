//! text — grapheme segmentation + display width (sub-barrel). Grows here: line wrapping, BiDi, and
//! richer shaping. The width/segmentation seam (`unicode.zig`) is regeneration-friendly — see its
//! header + `tools/gen-unicode.py`.

const unicode = @import("unicode.zig");
pub const Cluster = unicode.Cluster;
pub const GraphemeIterator = unicode.GraphemeIterator;
pub const charWidth = unicode.charWidth;
pub const displayWidth = unicode.displayWidth;

/// CP437 (IBM-PC / VGA text) encoding — for a VGA-text backend's present path. See `cp437.zig`.
pub const cp437 = @import("cp437.zig");

test {
    _ = unicode;
    _ = cp437;
}
