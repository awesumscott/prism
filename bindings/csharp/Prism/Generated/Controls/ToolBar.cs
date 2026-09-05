using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's toolbar entry. spacing is a plain post-construction
// field with no setter method — not reachable mechanically.
public sealed class ToolBar : Control
{
    public unsafe ToolBar(PrismTree tree, params Control[] children) : base(tree, Create(tree, children))
    {
    }

    private static unsafe nint Create(PrismTree tree, Control[] children)
    {
        var handles = new nint[children.Length];
        for (int i = 0; i < children.Length; i++)
        {
            handles[i] = children[i].Handle;
        }
        fixed (nint* p = handles)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_toolbar_new(tree.Handle, p, (nuint)handles.Length), nameof(NativeMethods.prism_toolbar_new));
        }
    }
}
