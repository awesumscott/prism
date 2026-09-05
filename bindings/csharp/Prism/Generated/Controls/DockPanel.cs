using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's dockpanel entry. Per-child dock edge (docks)/
// margin (child_attrs) and last_child_fill are plain post-construction fields with no setter method —
// not reachable from the mechanical table; set them via a hand-rolled Zig-side helper if ever needed
// from C#.
public sealed class DockPanel : Control
{
    public unsafe DockPanel(PrismTree tree, params Control[] children) : base(tree, Create(tree, children))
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
            return PrismTree.CheckHandle(tree, NativeMethods.prism_dockpanel_new(tree.Handle, p, (nuint)handles.Length), nameof(NativeMethods.prism_dockpanel_new));
        }
    }
}
