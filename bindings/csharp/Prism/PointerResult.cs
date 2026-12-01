using Prism.Controls;

namespace Prism;

/// <summary>What <see cref="PrismTree.PointerEvent"/> answered: <see cref="Hit"/> is the control under the
/// pointer (or the one a completed click landed on), null on a miss.</summary>
public readonly record struct PointerResult(PrismPointerFlags Flags, Control? Hit)
{
    /// <summary>The hovered control changed.</summary>
    public bool HoverChanged => (Flags & PrismPointerFlags.HoverChanged) != 0;

    /// <summary>A control took the event: suppress the platform default (text selection, a drag).</summary>
    public bool Consumed => (Flags & PrismPointerFlags.Consumed) != 0;

    /// <summary>A control holds capture: keep the platform's mouse capture until it ends.</summary>
    public bool Captured => (Flags & PrismPointerFlags.Captured) != 0;
}
