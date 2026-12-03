namespace Prism;

/// <summary>GENERATED (c-abi.md §9d) from prism.PointerKind by tools/gen-cabi.zig. Cancel is a gesture taken
/// away (a lost capture): held buttons are released. Ordinals are append-only.</summary>
public enum PrismPointerKind : byte
{
    Move = 0,
    Down = 1,
    Up = 2,
    Leave = 3,
    Cancel = 4,
    Context = 5,
}

/// <summary>GENERATED. The button a pointer down or up is for.</summary>
public enum PrismPointerButton : byte
{
    Primary = 0,
    Secondary = 1,
    Middle = 2,
}

/// <summary>GENERATED. A wheel delta's unit: Line and Page are in 120ths of a unit, Pixel in surface pixels.</summary>
public enum PrismWheelUnit : byte
{
    Line = 0,
    Pixel = 1,
    Page = 2,
}

/// <summary>GENERATED. The mouse buttons held.</summary>
[Flags]
public enum PrismButtons : byte
{
    None = 0,
    Primary = 0x01,
    Secondary = 0x02,
    Middle = 0x04,
}

/// <summary>GENERATED. What a pointer event answered.</summary>
[Flags]
public enum PrismPointerFlags : uint
{
    None = 0,
    Hit = 0x01,
    HoverChanged = 0x02,
    Consumed = 0x04,
    Captured = 0x08,
}
