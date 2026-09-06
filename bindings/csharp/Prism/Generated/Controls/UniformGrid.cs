using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's uniformgrid entry.
public sealed class UniformGrid : Control
{
    public unsafe UniformGrid(PrismTree tree, params Control[] children) : base(tree, Create(tree, children))
    {
    }

    private static unsafe nint Create(PrismTree tree, params Control[] children)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(children);
        var childrenHandles = new nint[children.Length];
        for (int i = 0; i < children.Length; i++)
        {
            childrenHandles[i] = children[i].Handle;
        }
        fixed (nint* childrenPtr = childrenHandles)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_uniformgrid_new(tree.Handle, childrenPtr, (nuint)childrenHandles.Length), nameof(NativeMethods.prism_uniformgrid_new));
        }
    }

}
