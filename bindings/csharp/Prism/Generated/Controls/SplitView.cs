using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's splitview entry.
public sealed class SplitView : Control
{
    public SplitView(PrismTree tree, Control first, Control second) : base(tree, Create(tree, first, second))
    {
    }

    private static nint Create(PrismTree tree, Control first, Control second)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(first);
        ArgumentNullException.ThrowIfNull(second);
        return PrismTree.CheckHandle(tree, NativeMethods.prism_splitview_new(tree.Handle, first.Handle, second.Handle), nameof(NativeMethods.prism_splitview_new));
    }

    public float Ratio
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_splitview_set_ratio(Handle, value));
        }
    }

}
