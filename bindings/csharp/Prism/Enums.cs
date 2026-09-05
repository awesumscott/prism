namespace Prism;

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

/// <summary>Mirrors prism_c.h's `enum prism_run_mode`. Only Terminal and Native are wired in slice 1;
/// Window and Semantic return PRISM_ERR_UNSUPPORTED from prism_tree_run.</summary>
public enum RunMode : byte
{
    Terminal = 0,
    Window = 1,
    Native = 2,
    Semantic = 3,
}

/// <summary>Key codes for PrismTree.SendKey: a Unicode scalar, or one of prism's routing sentinels
/// (prism_c.h's PRISM_KEY_* + the ASCII control codes it documents inline).</summary>
public static class Key
{
    public const uint Tab = 0x09;
    public const uint Enter = 0x0D;
    public const uint Space = 0x20;
    public const uint Escape = 0x1B;

    public const uint Up = 0xF002;
    public const uint Down = 0xF003;
    public const uint Left = 0xF004;
    public const uint Right = 0xF005;
    public const uint PageUp = 0xF00C;
    public const uint PageDown = 0xF00D;
}

/// <summary>A control's arranged rect after the last layout (cells) — prism_control_rect's four out
/// params.</summary>
public readonly record struct Rect(ushort X, ushort Y, ushort Width, ushort Height);

/// <summary>PRISM_CAP_PUBLIC — the no-cap-required sentinel (core.PUBLIC).</summary>
public static class Cap
{
    public const ushort Public = 0;
}
