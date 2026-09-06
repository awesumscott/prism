using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's FROZEN stackpanel entry — regenerated
// symbol-for-symbol; edit tools/frozen/stackpanel.ctrl.cs.txt, not this file.
/// <summary>Children are copied into the tree's arena at construction (a retained tree; no add/remove —
/// c-abi.md §2/§9 comment on prism_stackpanel_new). Every child must belong to the same tree — else
/// NULL + PRISM_ERR_ARG (surfaced with the real reason via prism_tree_last_error).</summary>
public sealed class StackPanel : Control
{
    public unsafe StackPanel(PrismTree tree, Orientation orientation, params Control[] children)
        : base(tree, Create(tree, orientation, children))
    {
    }

    private static unsafe nint Create(PrismTree tree, Orientation orientation, Control[] children)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(children);
        var handles = new nint[children.Length];
        for (int i = 0; i < children.Length; i++)
        {
            handles[i] = children[i].Handle;
        }
        fixed (nint* p = handles)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_stackpanel_new(tree.Handle, (byte)orientation, p, (nuint)handles.Length), nameof(NativeMethods.prism_stackpanel_new));
        }
    }
}
