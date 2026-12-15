//! The C ABI's vocabulary that is not a function: the status codes, the tag sets and bit sets that cross the boundary
//! as numbers, and the capacities. `cabi.zig` uses these, and `tools/gen-cabi.zig` formats the same declarations into
//! `include/prism_c.h` and the C# binding, so the header, the C# enums and the implementation read one definition.
//! A file of its own (importing only `prism`) because the generator cannot import `cabi.zig`: that imports the file
//! the generator writes.

const std = @import("std");
const prism = @import("prism");

/// Every export's status (c-abi.md §1). `PRISM_<NAME>` in the header: `ok` is `PRISM_OK`, `err_null` is `PRISM_ERR_NULL`.
pub const Status = enum(i32) {
    ok = 0,
    err_null = -1,
    err_kind = -2,
    err_oom = -3,
    err_arg = -4,
    err_full = -5,
    err_state = -6,
    err_unsupported = -7,
    err_denied = -8,
    err_not_found = -9,
    err_too_small = -10,
    err_io = -11,
};

/// The full `prism_run_mode` tag set -- used ONLY to tell a garbage tag (`PRISM_ERR_ARG`) from a recognized-but-
/// unsupported one (`PRISM_ERR_UNSUPPORTED`). Ordinals match `prism_app.Mode`'s declaration order 1:1.
pub const RunModeTag = enum(u8) { terminal = 0, window = 1, native = 2, semantic = 3 };

/// `prism_tree_layout_px`'s theme selector (c-abi.md §9c) -- the preset whose COLOR identity the host-embed pixel
/// surface is painted in. The wire tags are the order `theme.presetByName` lists. A closed set, but no longer the only
/// way to name a palette: `PrismPixelOptions` (§9d) takes a preset as its BASE and overrides the eight role colors.
/// `system` (5, ABI 5.3, appended: 0..4 unchanged) is `theme.system_native`, which `presetByName` does not list: the colours
/// the host reports through `prism_tree_set_system_colors` (the built-in classic light set until it does), the native metrics.
pub const ThemeTag = enum(u8) { default = 0, light = 1, high_contrast = 2, classic = 3, native = 4, system = 5 };

/// `PrismPixelOptions.font`'s selector -- which built-in bitmap face the pixel seam measures and rasterizes with.
/// Closed for a reason the theme tag's set is not: a `FontMetrics` is three FUNCTION POINTERS and a glyph table, not
/// data, so it cannot cross a C boundary as a struct; a caller names one of the library's own faces. `font_scale`
/// supplies the sizes in between. The atlas face is deliberately absent (per-glyph advances, incompatible with the
/// `CellAdapter` this seam builds).
pub const FontTag = enum(u8) { font_8x16 = 0, font_8x8 = 1 };

/// `PrismPixelOptions.flags` -- which OPTIONAL groups of the struct the caller filled in. Explicit bits rather than
/// sentinel values because every field in both groups has a legitimate zero, so "unset" is not expressible in the
/// value. An unknown bit is `PRISM_ERR_ARG`, the same rule §5 applies to a garbage enum tag.
pub const PixelOpt = packed struct(u32) {
    colors: bool = false,
    metrics: bool = false,
    _: u30 = 0,

    pub const known_mask: u32 = prism.knownMask(PixelOpt);
};

/// `prism_control_set_state`'s bits (`PRISM_STATE_*`), the semantic `TreeState` flags a caller can name. HOVERED is
/// known but not settable: the pointer router owns it.
pub const StateBit = packed struct(u8) {
    disabled: bool = false,
    checked: bool = false,
    selected: bool = false,
    hovered: bool = false,
    _: u4 = 0,

    pub const known_mask: u8 = prism.knownMask(StateBit);
};

/// The number of role colors `PrismPixelOptions.colors` carries: one per `core.ColorToken`.
pub const PIXEL_COLORS: usize = @typeInfo(prism.ColorToken).@"enum".field_names.len;

/// Per-control action slots, built-ins included (c-abi.md §4).
pub const MAX_ACTIONS: usize = 4;
/// Capacity of a Repl node's `eval_out_buf` scratch buffer (c-abi.md §4a): the one callback shape that returns data
/// writes into a tree-owned buffer of this size, and a longer result is truncated.
pub const EVAL_OUT_CAP: usize = 4096;
/// `prism_row_context_fn`'s `row` when no row was asked about (the header, below the rows, an empty table).
pub const ROW_NONE: u32 = 0xFFFF_FFFF;
/// `prism_statusbar_new_widths`' width that sizes that pane to its current text.
pub const PANE_FIT: u16 = 0xFFFF;

/// The byte capacity of a control's inline text buffer, read from its `buf` field (the `*Typed(cap)` type parameter).
pub fn bufCap(comptime T: type) usize {
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, ty| {
        if (comptime std.mem.eql(u8, name, "buf")) return @typeInfo(ty).array.len;
    }
    @compileError(@typeName(T) ++ " has no `buf` field");
}
pub const TEXTINPUT_CAP: usize = bufCap(prism.TextInput);
pub const TEXTAREA_CAP: usize = bufCap(prism.TextArea);
pub const MAX_ACCORDION_SECTIONS: usize = prism.AccordionMaxSections;
