namespace Prism;

/// <summary>What <see cref="PrismTree.SetClipboardText"/> reports (prism_clipboard_set_text's status, mapped).</summary>
public enum ClipboardResult
{
    /// <summary>A native clipboard confirmed the write (Windows CF_UNICODETEXT): "copied".</summary>
    Ok,
    Unsupported,
    Failed,
    /// <summary>The host emitted a request nothing can confirm (a terminal's OSC 52, the browser's async write): "sent to the clipboard".</summary>
    Sent,
}

/// <summary>Mirrors prism_c.h's `enum prism_verb` (wire_sink.zig's stable verbId numbering).</summary>
public enum Verb : byte
{
    Invoke = 0,
    Toggle = 1,
    SetValue = 2,
    Focus = 3,
    Scroll = 4,
    Text = 5,
}

/// <summary>Mirrors prism_c.h's `enum prism_role` (the semantic-face role tag).</summary>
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

/// <summary>Mirrors prism_c.h's `enum prism_orientation`.</summary>
public enum Orientation : byte
{
    Vertical = 0,
    Horizontal = 1,
}

/// <summary>TileBox's own axis enum (tile_box.zig's `Orientation`) — a DISTINCT wire encoding from
/// <see cref="Orientation"/> above (reversed ordinals: Horizontal=0, Vertical=1), so it needs its own
/// C# type rather than reusing <see cref="Orientation"/> the way ScrollBar/Separator do.</summary>
public enum TileOrientation : byte
{
    Horizontal = 0,
    Vertical = 1,
}

/// <summary>Mirrors prism_c.h's `enum prism_run_mode`. Only Terminal and Native are wired in slice 1;
/// Window and Semantic return PRISM_ERR_UNSUPPORTED from prism_tree_run.</summary>
public enum RunMode : byte
{
    Terminal = 0,
    Window = 1,
    Native = 2,
    Semantic = 3,
}

/// <summary>Mirrors prism_c.h's `enum prism_theme` — the preset whose COLOR identity the host-embed
/// pixel seam paints in (<see cref="PrismTree.LayoutPixels"/>, c-abi.md §9c). Dimensional metrics are
/// supplied unconditionally by the library, so <see cref="Default"/> is a pixel-native black/green
/// program rather than a refusal to paint.</summary>
public enum PrismTheme : byte
{
    Default = 0,
    Light = 1,
    HighContrast = 2,
    Classic = 3,
    Native = 4,
}

/// <summary>Mirrors prism_c.h's `enum prism_font` — which BUILT-IN bitmap face the host-embed pixel
/// seam measures and rasterizes with (<see cref="PixelOptions.Font"/>, c-abi.md §9d). A prism
/// FontMetrics is function pointers plus a glyph table, so a caller names a face rather than supplying
/// one; <see cref="PixelOptions.FontScale"/> covers the sizes in between.</summary>
public enum PrismFont : byte
{
    /// <summary>8×16 — the seam's default face.</summary>
    Bitmap8x16 = 0,

    /// <summary>8×8 — same advance, half the line height.</summary>
    Bitmap8x8 = 1,
}

/// <summary>A host's own palette, box metrics, DPI and font for <see cref="PrismTree.LayoutPixels(ushort,
/// ushort, PixelOptions)"/> (prism_c.h's PrismPixelOptions, c-abi.md §9d) — what an embedding app uses to
/// make a prism surface match the chrome around it. Every property is optional: with none set this is
/// exactly <c>LayoutPixels(w, h, theme)</c>.</summary>
public sealed class PixelOptions
{
    /// <summary>The BASE preset. Supplies the palette and box metrics the two overrides replace.</summary>
    public PrismTheme Theme { get; init; } = PrismTheme.Native;

    /// <summary>The eight role colors as 0x00RRGGBB, in the order bg, fg, accent, danger, hover, border,
    /// bevelLight, bevelDark. Null (the default) keeps the preset's. A non-null array must have exactly
    /// eight entries. These replace the preset's palette outright — and become the cell color vocabulary
    /// for this surface too, so a control given an explicit <see cref="Color"/> N resolves to
    /// Colors[N-1] rather than to the dim-ANSI value that name carries elsewhere.</summary>
    public uint[]? Colors { get; init; }

    /// <summary>The native-widget box model in device pixels at the REFERENCE density (96 dpi) — <see
    /// cref="Dpi"/> rescales it, so you write one set of numbers whatever the display. Null keeps the
    /// preset's.</summary>
    public PixelMetrics? Metrics { get; init; }

    /// <summary>The display's DPI. 0 (the default) means 96 — no scaling. Scales the BOX MODEL; a bitmap
    /// face has no continuous size, so glyph scale is <see cref="FontScale"/>'s job and a DPI-aware host
    /// sets both.</summary>
    public ushort Dpi { get; init; }

    public PrismFont Font { get; init; } = PrismFont.Bitmap8x16;

    /// <summary>Integer glyph replication, 1..4 (prism_c.h's PRISM_MAX_FONT_SCALE); 0 reads as 1. Above
    /// the cap throws <see cref="PrismStatus.Arg"/> — never a silent clamp.</summary>
    public byte FontScale { get; init; }
}

/// <summary>The dimensional half of a <see cref="PixelOptions"/> — prism_c.h's PrismPixelOptions box-model
/// fields, at the reference density (96 dpi). Defaults are the Win9x/USER32 literals prism itself uses.</summary>
public sealed class PixelMetrics
{
    public ushort ControlPad { get; init; } = 4;
    public ushort ControlGap { get; init; } = 4;

    /// <summary>Bevel stroke width: 2 is the Win9x 3D look, 1 is flat/modern.</summary>
    public ushort BevelWidth { get; init; } = 2;

    /// <summary>A MODE (0 = solid edge, 1 = gradient), not a length — never rescaled by Dpi.</summary>
    public byte BevelDepth { get; init; }

    /// <summary>Corner radius; 0 is the square classic-USER32 corner.</summary>
    public ushort BorderRadius { get; init; }
    public ushort FocusRingInset { get; init; } = 1;
    public ushort FocusRingWidth { get; init; } = 2;
    public ushort ButtonPadH { get; init; } = 8;
    public ushort ButtonPadV { get; init; } = 4;
    public ushort CheckboxBoxPx { get; init; } = 13;
    public ushort ScrollbarThick { get; init; } = 16;

    /// <summary>How far a hovered Button/Checkbox/RadioButton face mixes toward the theme's hover color, over 255;
    /// 0 = no hover face. Prism's own default is 64.</summary>
    public byte HoverMix { get; init; } = 64;
}

/// <summary>Keystrokes for <c>SendKey</c>: a character (any <c>char</c> or scalar up to <see cref="MaxScalar"/>,
/// never a control character), or a chord built by <see cref="Chord"/>. See prism_c.h <c>PRISM_CHORD</c>.</summary>
public static class Key
{
    /// <summary>Bit 31: set marks a chord, clear a text scalar (prism_c.h <c>PRISM_KEYSTROKE_CHORD</c>).</summary>
    public const uint ChordBit = 0x80000000u;

    /// <summary>A named key, or a character key held with modifiers (prism_c.h <c>PRISM_CHORD</c>).</summary>
    public static uint Chord(PrismKey key, PrismMods mods = PrismMods.None) => ChordBit | ((uint)mods << 8) | (uint)key;

    public const uint Tab = ChordBit | (uint)PrismKey.Tab;
    public const uint BackTab = ChordBit | ((uint)PrismMods.Shift << 8) | (uint)PrismKey.Tab; // Shift-Tab
    public const uint Enter = ChordBit | (uint)PrismKey.Enter;
    public const uint Escape = ChordBit | (uint)PrismKey.Escape;
    public const uint Backspace = ChordBit | (uint)PrismKey.Backspace;
    public const uint Delete = ChordBit | (uint)PrismKey.Delete;
    public const uint Space = 0x20; // text, not a chord

    public const uint Up = ChordBit | (uint)PrismKey.ArrowUp;
    public const uint Down = ChordBit | (uint)PrismKey.ArrowDown;
    public const uint Left = ChordBit | (uint)PrismKey.ArrowLeft;
    public const uint Right = ChordBit | (uint)PrismKey.ArrowRight;
    public const uint Home = ChordBit | (uint)PrismKey.Home;
    public const uint End = ChordBit | (uint)PrismKey.End;
    public const uint PageUp = ChordBit | (uint)PrismKey.PageUp;
    public const uint PageDown = ChordBit | (uint)PrismKey.PageDown;
    /// <summary>The Menu key: a context request (also Shift+F10).</summary>
    public const uint ContextMenu = ChordBit | (uint)PrismKey.ContextMenu;

    /// <summary>The largest text scalar; above this prism_tree_key returns PRISM_ERR_ARG.</summary>
    public const uint MaxScalar = 0x10FFFF;
}

/// <summary>A control's arranged rect after the last layout, in the ACTIVE PROJECTION'S layout unit —
/// prism_control_rect's four out params. Cells after <see cref="PrismTree.Layout"/> or a terminal run;
/// client PIXELS after <see cref="PrismTree.LayoutPixels"/> or a native run (c-abi.md §9b/§9c), which is
/// what lets a host feed a rect from here straight back to <see cref="PrismTree.PointerDown"/>.</summary>
public readonly record struct Rect(ushort X, ushort Y, ushort Width, ushort Height);

/// <summary>PRISM_CAP_PUBLIC — the no-cap-required sentinel (core.PUBLIC).</summary>
public static class Cap
{
    public const ushort Public = 0;
}

/// <summary>Mirrors prism_c.h's `enum prism_color` (core/cell.zig Color) — TextBlock.Foreground and
/// Border.Foreground.</summary>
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
}

/// <summary>Mirrors prism_c.h's PRISM_STATE_* bits (core/control.zig TreeState) — Control.State.</summary>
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

/// <summary>Mirrors prism_c.h's PRISM_SEM_FLAG_* bits — byte 0 of a serialized semantic stream.</summary>
[Flags]
public enum SemanticFlags : byte
{
    None = 0,
    Truncated = 0x01, // the stream lacks something the tree had: events past PRISM_SEMANTIC_MAX_EVENTS were dropped, or a name/value/label was cut
    BadId = 0x02,     // an action-bearing node had no/over-long automation id; its verbs were withheld
}

/// <summary>PrismTree.Semantic's result: the parsed flags byte plus the full serialized stream
/// (including the flags and version bytes, so a caller wanting to hand-parse events still can).</summary>
public readonly record struct SemanticResult(SemanticFlags Flags, byte[] Bytes)
{
    /// <summary>The stream's in-band format version (byte 1 = 0x80 | version; c-abi.md §10), or 0 for a
    /// stream with no version byte. A hand-parser must check it equals <see
    /// cref="Limits.SemanticWireVersion"/> and refuse the stream otherwise — the per-event layout is
    /// positional, so a version it doesn't know is a layout it would misparse.</summary>
    public byte WireVersion => Bytes.Length > 1 && (Bytes[1] & 0x80) != 0 ? (byte)(Bytes[1] & 0x7F) : (byte)0;
}

/// <summary>Fixed-capacity limits from prism_c.h, mirrored for callers who want to reason about them
/// (e.g. PRISM_ERR_FULL from AddAction beyond MaxActions, or a signal beyond MaxSubs binds).</summary>
public static class Limits
{
    public const int MaxActions = Native.NativeMethods.MaxActions;  // PRISM_MAX_ACTIONS — per-control action slots, built-ins included
    public const int MaxSubs = 16;           // PRISM_MAX_SUBS — binds per signal
    public const int IdMax = 16;             // PRISM_ID_MAX — automation id bytes
    public const int SemanticMaxEvents = 64; // PRISM_SEMANTIC_MAX_EVENTS
    public const byte SemanticWireVersion = 2; // PRISM_SEM_WIRE_VERSION — the stream layout this binding's docs describe
    //                                            (2: open overlay entries follow the root, each behind a two-byte
    //                                            `layer` record [4][flags] — c-abi.md §10)
}
