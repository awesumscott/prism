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

/// <summary>A control's frame affordance override (<see cref="Controls.Control.Elevation"/>). The wire byte is 0 for unset,
/// then flat, raised, recessed (prism_elevation).</summary>
public enum Elevation : byte
{
    /// <summary>Unset: the control type's own default (a button raised, a text field recessed, a group box flat).</summary>
    Default = 0,
    Flat = 1,
    Raised = 2,
    Recessed = 3,
}

/// <summary>What the copy chord does on a List, TableView or TreeView (<see cref="Controls.RowControl.Copy"/>).</summary>
public enum CopyMode : byte
{
    /// <summary>The control's built-in text for the selection.</summary>
    Selection = 0,
    /// <summary>The control does not handle the chord; the key goes on as any unclaimed key.</summary>
    Off = 1,
}

/// <summary>An appearance override: <see cref="Color.Default"/> and <see cref="Elevation.Default"/> leave a field unset.
/// What a <see cref="Controls.RowControl.RowStyle"/> callback returns for a row.</summary>
public readonly record struct Style(Color Foreground = Color.Default, Color Background = Color.Default, Elevation Elevation = Elevation.Default);

/// <summary>TileBox's own axis enum (tile_box.zig's `Orientation`) — a DISTINCT wire encoding from
/// <see cref="Orientation"/> above (reversed ordinals: Horizontal=0, Vertical=1), so it needs its own
/// C# type rather than reusing <see cref="Orientation"/> the way ScrollBar/Separator do.</summary>
public enum TileOrientation : byte
{
    Horizontal = 0,
    Vertical = 1,
}

/// <summary>A host's own palette, box metrics, DPI and font for <see cref="PrismTree.LayoutPixels(ushort,
/// ushort, PixelOptions)"/> (prism_c.h's PrismPixelOptions, c-abi.md §9d) — what an embedding app uses to
/// make a prism surface match the chrome around it. Every property is optional: with none set this is
/// exactly <c>LayoutPixels(w, h, theme)</c>.</summary>
public sealed class PixelOptions
{
    /// <summary>The BASE preset. Supplies the palette and box metrics the two overrides replace.</summary>
    public PrismTheme Theme { get; init; } = PrismTheme.Native;

    /// <summary>The role colors as 0x00RRGGBB, in the order bg, fg, accent, danger, hover, border,
    /// bevelLight, bevelDark. Null (the default) keeps the preset's. A non-null array must have exactly
    /// <see cref="Limits.PixelColors"/> (eight) entries. These replace the preset's palette outright — and become the cell color vocabulary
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

    /// <summary>Integer glyph replication, 1..<see cref="Limits.MaxFontScale"/> (prism_c.h's PRISM_MAX_FONT_SCALE); 0 reads as 1. Above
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

/// <summary>The host's own colours for the pixel seam (<see cref="PrismTree.SetSystemColors"/>), each <c>0x00RRGGBB</c>: what
/// <see cref="PrismTheme.System"/> and the <see cref="Color.SysAccent"/> to <see cref="Color.SysBevelDark"/> cell colours paint in.</summary>
public readonly record struct SystemColors(
    uint Bg, uint Fg, uint Accent, uint Danger, uint Hover, uint Border, uint BevelLight, uint BevelDark,
    bool Dark = false, bool HighContrast = false);
