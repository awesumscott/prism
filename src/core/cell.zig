//! What occupies one screen column: a `Color` and a `Cell` (a whole grapheme cluster). Grows here:
//! truecolor + attributes (bold/underline/italic) on the cell.

/// A 4-bit palette for now (truecolor is later). `default` = the host's own default colour. The `sys_*`
/// members append (every existing ordinal, on the C ABI and the wire, is unchanged) and mean "the host's colour
/// for this role", beside `.default`: they are what `theme.system` carries, resolved by the surface that
/// rasterizes the cell (`PixelTheme.system`, or the terminal's own palette), so a cell keeps the role.
pub const Color = enum(u8) {
    default,
    black,
    red,
    green,
    yellow,
    blue,
    magenta,
    cyan,
    white,
    sys_accent,
    sys_danger,
    sys_hover,
    sys_border,
    sys_bevel_light,
    sys_bevel_dark,
    /// The host's background / foreground as an explicit role (ordinals 15, 16): what `theme.system`'s `bg` and `fg` hold, so a system
    /// scope nested in a fixed theme paints the HOST's colours (`.default` there means the enclosing surface's own). On a terminal both
    /// are the default colour (SGR 49 / 39).
    sys_bg,
    sys_fg,
};

/// The longest grapheme cluster a cell stores inline (base + a few combining marks / a short ZWJ
/// sequence). Longer clusters (e.g. a multi-person emoji) clamp on a scalar boundary, dropping a trailing ZWJ, so the
/// cell is always valid UTF-8 — the documented v1 tail. Inline (not a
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
    /// Drawn underlined (an IME composition in progress).
    underline: bool = false,

    /// The cluster's UTF-8 bytes (the glyph). Empty for a continuation cell.
    pub fn glyph(self: *const Cell) []const u8 {
        return self.bytes[0..self.len];
    }

    /// Is this cell a lone C0 control (incl. ESC), DEL or C1 control (incl. U+009B CSI)? Such bytes must
    /// never reach a terminal as written; `dumpPlain` and the ANSI compositor show them as '?'.
    pub fn isControl(self: *const Cell) bool {
        const g = self.glyph();
        return switch (g.len) {
            1 => g[0] < 0x20 or g[0] == 0x7f,
            2 => g[0] == 0xC2 and g[1] >= 0x80 and g[1] <= 0x9F,
            else => false,
        };
    }
};
