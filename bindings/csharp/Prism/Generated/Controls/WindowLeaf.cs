using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's windowleaf entry.
public sealed class WindowLeaf : Control
{
    public WindowLeaf(PrismTree tree, uint handle, uint incarnation) : base(tree, Create(tree, handle, incarnation))
    {
    }

    private static nint Create(PrismTree tree, uint handle, uint incarnation)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_windowleaf_new(tree.Handle, handle, incarnation), nameof(NativeMethods.prism_windowleaf_new));
    }

}
