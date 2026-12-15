namespace Prism;

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_verb` (wire_sink.zig's stable verbId numbering).</summary>
public enum Verb : byte
{
    Invoke = 0,
    Toggle = 1,
    SetValue = 2,
    Focus = 3,
    Scroll = 4,
    Text = 5,
}

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_role` (the semantic-face role tag).</summary>
public enum Role : byte
{
    Group = 0,
    Region = 1,
    Label = 2,
    Button = 3,
    Field = 4,
    Toggle = 5,
    List = 6,
    ListItem = 7,
    MenuItem = 8,
}

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_color` (core/cell.zig Color) — TextBlock.Foreground and Border.Foreground.</summary>
public enum Color : byte
{
    Default = 0,
    Black = 1,
    Red = 2,
    Green = 3,
    Yellow = 4,
    Blue = 5,
    Magenta = 6,
    Cyan = 7,
    White = 8,
    SysAccent = 9,
    SysDanger = 10,
    SysHover = 11,
    SysBorder = 12,
    SysBevelLight = 13,
    SysBevelDark = 14,
    SysBg = 15,
    SysFg = 16,
}

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_orientation`.</summary>
public enum Orientation : byte
{
    Vertical = 0,
    Horizontal = 1,
}

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_run_mode`. Terminal and Native run everywhere; Window needs a library built with the desktop host, and Semantic is not built yet — an unavailable mode returns PRISM_ERR_UNSUPPORTED from prism_tree_run.</summary>
public enum RunMode : byte
{
    Terminal = 0,
    Window = 1,
    Native = 2,
    Semantic = 3,
}

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_theme` — the preset whose COLOR identity the host-embed pixel seam paints in (<see cref="PrismTree.LayoutPixels"/>, c-abi.md §9c). Dimensional metrics are supplied unconditionally by the library, so <see cref="Default"/> is a pixel-native black/green program rather than a refusal to paint.</summary>
public enum PrismTheme : byte
{
    Default = 0,
    Light = 1,
    HighContrast = 2,
    Classic = 3,
    Native = 4,
    System = 5,
}

/// <summary>GENERATED (c-abi.md §12) from the Zig tag set by tools/gen-cabi.zig. Mirrors prism_c.h's `enum prism_font` — which BUILT-IN bitmap face the host-embed pixel seam measures and rasterizes with (<see cref="PixelOptions.Font"/>, c-abi.md §9d). A prism FontMetrics is function pointers plus a glyph table, so a caller names a face rather than supplying one; <see cref="PixelOptions.FontScale"/> covers the sizes in between.</summary>
public enum PrismFont : byte
{
    /// <summary>8×16 — the seam's default face.</summary>
    Bitmap8x16 = 0,
    /// <summary>8×8 — same advance, half the line height.</summary>
    Bitmap8x8 = 1,
}

/// <summary>GENERATED (c-abi.md §12) from abi.Status by tools/gen-cabi.zig. Mirrors prism_c.h's PRISM_ERR_* tags (c-abi.md §7: every export returns a status code, never a panic). PRISM_OK itself never surfaces as a status here: it means "no error".</summary>
public enum PrismStatus
{
    /// <summary>PRISM_ERR_NULL: a required pointer argument was NULL</summary>
    Null = -1,
    /// <summary>PRISM_ERR_KIND: the handle is not the control/signal kind this function expects</summary>
    Kind = -2,
    /// <summary>PRISM_ERR_OOM: allocation failed</summary>
    Oom = -3,
    /// <summary>PRISM_ERR_ARG: an argument was out of range (bad enum tag, over-cap id, w/h 0, a key Keystroke.fromWire refuses, y &gt;= h, a child from another tree or already parented, re-registering a built-in verb)</summary>
    Arg = -4,
    /// <summary>PRISM_ERR_FULL: a fixed-capacity slot set is full (PRISM_MAX_ACTIONS actions; PRISM_MAX_SUBS binds on one signal)</summary>
    Full = -5,
    /// <summary>PRISM_ERR_STATE: call out of order (row_text before layout, run re-entered, destroy/run from a callback; an overlay entry that is already open)</summary>
    State = -6,
    /// <summary>PRISM_ERR_UNSUPPORTED: the run mode is not available on this target</summary>
    Unsupported = -7,
    /// <summary>PRISM_ERR_DENIED: invoke: the caps presented do not satisfy the action's cap</summary>
    Denied = -8,
    /// <summary>PRISM_ERR_NOT_FOUND: invoke: the control offers no action with that verb</summary>
    NotFound = -9,
    /// <summary>PRISM_ERR_TOO_SMALL: an output buffer was too small</summary>
    TooSmall = -10,
    /// <summary>PRISM_ERR_IO: a backend I/O failure</summary>
    Io = -11,
}

/// <summary>GENERATED. Mirrors prism_c.h's PRISM_STATE_* bits (abi.StateBit) — Control.State.</summary>
[Flags]
public enum ControlState : byte
{
    None = 0,
    Disabled = 0x01,
    Checked = 0x02,
    Selected = 0x04,
    /// <summary>The pointer router owns this bit: <see cref="Control.State"/> ignores it and keeps the current hover.</summary>
    Hovered = 0x08,
}

/// <summary>GENERATED. Mirrors prism_c.h's PRISM_SEM_FLAG_* bits — byte 0 of a serialized semantic stream.</summary>
[Flags]
public enum SemanticFlags : byte
{
    None = 0,
    /// <summary>The stream lacks something the tree had: events past PRISM_SEMANTIC_MAX_EVENTS were dropped, or a name/value/label was cut.</summary>
    Truncated = 0x01,
    /// <summary>An action-bearing node had no/over-long automation id; its verbs were withheld.</summary>
    BadId = 0x02,
}

/// <summary>GENERATED. PRISM_CAP_PUBLIC — the no-cap-required sentinel (core.PUBLIC).</summary>
public static class Cap
{
    public const ushort Public = 0;
}

/// <summary>GENERATED. Fixed-capacity limits from prism_c.h, mirrored for callers who want to reason about them
/// (e.g. PRISM_ERR_FULL from AddAction beyond MaxActions, or a signal beyond MaxSubs binds).</summary>
public static class Limits
{
    /// <summary>PRISM_MAX_ACTIONS — per-control action slots, built-ins included.</summary>
    public const int MaxActions = 4;
    /// <summary>PRISM_MAX_SUBS — binds per signal.</summary>
    public const int MaxSubs = 16;
    /// <summary>PRISM_ID_MAX — automation id bytes.</summary>
    public const int IdMax = 16;
    /// <summary>PRISM_SEMANTIC_MAX_EVENTS — events per semantic stream; beyond it the stream is flagged truncated.</summary>
    public const int SemanticMaxEvents = 64;
    /// <summary>PRISM_SEM_WIRE_VERSION — the stream layout this binding's docs describe (c-abi.md §10).</summary>
    public const byte SemanticWireVersion = 3;
    /// <summary>PRISM_MAX_GRID_TRACKS — Grid's column/row cap.</summary>
    public const int MaxGridTracks = 16;
    /// <summary>PRISM_MAX_OVERLAYS — the overlay layer's stack depth.</summary>
    public const int MaxOverlays = 8;
    /// <summary>PRISM_MAX_SUB_ITEMS — a ContextMenu branch's direct-children cap.</summary>
    public const int MaxSubItems = 64;
    /// <summary>PRISM_TEXTINPUT_CAP — a TextInput's text capacity in bytes.</summary>
    public const int TextInputCap = 256;
    /// <summary>PRISM_TEXTAREA_CAP — a TextArea's text capacity in bytes ('\n' included).</summary>
    public const int TextAreaCap = 4096;
    /// <summary>PRISM_MAX_ACCORDION_SECTIONS — an Accordion's section cap.</summary>
    public const int MaxAccordionSections = 16;
    /// <summary>PRISM_MAX_FONT_SCALE — PixelOptions.FontScale's cap.</summary>
    public const byte MaxFontScale = 4;
    /// <summary>PRISM_PIXEL_COLORS — the role colors in PixelOptions.Colors, one per color token.</summary>
    public const int PixelColors = 8;
}
