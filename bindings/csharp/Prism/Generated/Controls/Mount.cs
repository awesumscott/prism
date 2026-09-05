using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's mount entry.
/// <summary>A stable one-child mount point — a swap seam, not a layout (mount.zig). `child` may be null
/// (an empty mount). SetChild swaps the subtree; the OUTGOING child is released and may be re-parented
/// elsewhere (this is the whole point of Mount).</summary>
public sealed class Mount : Control
{
    public Mount(PrismTree tree, Control? child) : base(tree, Create(tree, child))
    {
    }

    private static nint Create(PrismTree tree, Control? child)
    {
        return PrismTree.CheckHandle(tree, NativeMethods.prism_mount_new(tree.Handle, child?.Handle ?? 0), nameof(NativeMethods.prism_mount_new));
    }

    public void SetChild(Control? child)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_mount_set_child(Handle, child?.Handle ?? 0));
    }
}
