//! What occupies one screen column: a `Color` and a `Cell` (a whole grapheme cluster). Grows here:
//! truecolor + attributes (bold/underline/italic) on the cell.

/// A 4-bit palette for now (truecolor + the theme system are later). `default` = the terminal's.
pub const Color = enum(u8) { default, black, red, green, yellow, blue, magenta, cyan, white };

/// The longest grapheme cluster a cell stores inline (base + a few combining marks / a short ZWJ
/// sequence). Longer clusters (e.g. a multi-person emoji) clamp — the documented v1 tail. Inline (not a
/// slice into source text) so a cell outlives the text it was rendered from — the diff compares two
/// frames whose source buffers may already have been reused.
pub const MAX_CLUSTER_BYTES = 16;

/// One screen column. Holds a whole grapheme CLUSTER as UTF-8 (the cell is the cluster, not a single
/// `u21`, so combining marks + emoji render correctly on a terminal). A width-2 cluster occupies this
/// cell plus a `cont` cell to its right (which paints nothing and the diff skips). The default `.{}` is
/// a single space, so `@memset(cells, .{})` clears to blanks.
pub const Cell = struct {
    bytes: [MAX_CLUSTER_BYTES]u8 = [_]u8{' '} ++ @as([MAX_CLUSTER_BYTES - 1]u8, @splat(0)),
    len: u8 = 1, // UTF-8 byte length of the cluster in `bytes` (0 for a continuation cell)
    width: u8 = 1, // display columns: 0 (continuation/combining) / 1 / 2
    cont: bool = false, // the right half of a wide cluster — owned by the cell to its left
    fg: Color = .default,
    bg: Color = .default,

    /// The cluster's UTF-8 bytes (the glyph). Empty for a continuation cell.
    pub fn glyph(self: *const Cell) []const u8 {
        return self.bytes[0..self.len];
    }
};
