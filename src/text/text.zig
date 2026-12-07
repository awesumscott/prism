//! text — grapheme segmentation + display width (sub-barrel). Grows here: BiDi, and
//! richer shaping. The width/segmentation seam (`unicode.zig`) is regeneration-friendly — see its
//! header + `tools/gen-unicode.py`.

const unicode = @import("unicode.zig");
pub const Cluster = unicode.Cluster;
pub const GraphemeIterator = unicode.GraphemeIterator;
pub const charWidth = unicode.charWidth;
pub const displayWidth = unicode.displayWidth;

/// Greedy word wrap by cluster and display width (any measurer). See `wrap.zig`.
pub const wrap = @import("wrap.zig");

/// The editing core (buffer + caret + selection) every text control shares. See `edit.zig`.
pub const edit = @import("edit.zig");

/// CP437 (IBM-PC / VGA text) encoding — for a VGA-text backend's present path. See `cp437.zig`.
pub const cp437 = @import("cp437.zig");

test {
    _ = unicode;
    _ = cp437;
    _ = wrap;
    _ = edit;
}
