using Prism.Native;

namespace Prism.Controls;

/// <summary>Children are copied into the tree's arena at construction (a retained tree; no add/remove —
/// c-abi.md §2/§9 comment on prism_stackpanel_new). Every child must belong to the same tree.</summary>
public sealed class StackPanel : Control
{
    public unsafe StackPanel(PrismTree tree, Orientation orientation, params Control[] children)
        : base(tree, Create(tree, orientation, children))
    {
    }

    private static unsafe nint Create(PrismTree tree, Orientation orientation, Control[] children)
    {
        var handles = new nint[children.Length];
        for (int i = 0; i < children.Length; i++)
        {
            handles[i] = children[i].Handle;
        }
        fixed (nint* p = handles)
        {
            return NativeMethods.prism_stackpanel_new(tree.Handle, (byte)orientation, p, (nuint)handles.Length);
        }
    }
}
