using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's FROZEN themed entry — regenerated
// symbol-for-symbol; edit tools/frozen/themed.ctrl.cs.txt, not this file.
/// <summary>An explicit theme scope for one child: everything under it draws with the palette (an outer theme's
/// non-colour fields kept), and a control's own style still wins inside. A style set on the Themed itself has no
/// effect.</summary>
public sealed class Themed : Control
{
    /// <summary>Scope the palette of a preset theme.</summary>
    public Themed(PrismTree tree, Control child, PrismTheme theme)
        : base(tree, Create(tree, child, theme))
    {
    }

    /// <summary>Scope the eight colours given.</summary>
    public Themed(PrismTree tree, Control child, Palette palette)
        : base(tree, CreateColors(tree, child, palette))
    {
    }

    private static nint Create(PrismTree tree, Control child, PrismTheme theme)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(child);
        return PrismTree.CheckHandle(tree, NativeMethods.prism_themed_new(tree.Handle, child.Handle, (byte)theme), nameof(NativeMethods.prism_themed_new));
    }

    private static unsafe nint CreateColors(PrismTree tree, Control child, Palette palette)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(child);
        byte* colors = stackalloc byte[8];
        palette.CopyTo(colors);
        return PrismTree.CheckHandle(tree, NativeMethods.prism_themed_new_colors(tree.Handle, child.Handle, colors, 8), nameof(NativeMethods.prism_themed_new_colors));
    }
}
