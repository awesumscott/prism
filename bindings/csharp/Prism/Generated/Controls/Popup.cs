using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's popup entry.
public sealed class Popup : Control
{
    public Popup(PrismTree tree, Control child) : base(tree, Create(tree, child))
    {
    }

    private static nint Create(PrismTree tree, Control child)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(child);
        return PrismTree.CheckHandle(tree, NativeMethods.prism_popup_new(tree.Handle, child.Handle), nameof(NativeMethods.prism_popup_new));
    }

}
