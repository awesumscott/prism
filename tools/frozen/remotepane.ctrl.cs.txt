using Prism.Native;

namespace Prism.Controls;

// HAND ADAPTER (class D, 01M1ST0E4) from src/cabi/spec.zig's FROZEN remotepane entry. Renders a remote
// window's reconstructed semantic projection, clipped to its rect. `caps` is copied by the native side at
// construction (a tree-owned, set-once copy -- not the mutable InvokeCaps path Button/Checkbox/
// RadioButton use).
public sealed class RemotePane : Control
{
    public unsafe RemotePane(PrismTree tree, uint handle, ushort[] caps) : base(tree, Create(tree, handle, caps))
    {
    }

    private static unsafe nint Create(PrismTree tree, uint handle, ushort[] caps)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(caps);
        fixed (ushort* p = caps)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_remotepane_new(tree.Handle, handle, p, (nuint)caps.Length), nameof(NativeMethods.prism_remotepane_new));
        }
    }

    /// <summary>bytes need not outlive the call -- reconstruction copies into the pane's own fixed node
    /// buffer synchronously.</summary>
    public unsafe void SetProjection(ReadOnlySpan<byte> bytes)
    {
        Tree.CheckThread();
        fixed (byte* p = bytes)
        {
            PrismException.ThrowIfError(NativeMethods.prism_remotepane_set_projection(Handle, p, (nuint)bytes.Length));
        }
    }

    public unsafe bool IsTruncated
    {
        get
        {
            Tree.CheckThread();
            byte v;
            PrismException.ThrowIfError(NativeMethods.prism_remotepane_is_truncated(Handle, &v));
            return v != 0;
        }
    }
}
