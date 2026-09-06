using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's FROZEN border entry — regenerated
// symbol-for-symbol; edit tools/frozen/border.ctrl.cs.txt, not this file.
public sealed class Border : Control
{
    public Border(PrismTree tree, Control child)
        : base(tree, Create(tree, child))
    {
    }

    private static nint Create(PrismTree tree, Control child)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(child);
        return PrismTree.CheckHandle(tree, NativeMethods.prism_border_new(tree.Handle, child.Handle), nameof(NativeMethods.prism_border_new));
    }

    /// <summary>prism_border_set_fg.</summary>
    public Color Foreground
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_border_set_fg(Handle, (byte)value)); }
    }
}
