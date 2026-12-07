using Prism.Native;

namespace Prism.Signals;

/// <summary>A tree-owned u32 Signal (destroyed with the tree — no separate free); carries prism's
/// `usize` indices (census 2026-09-05: 5 controls bind this kind). One of the four signal kinds the
/// control set actually binds — `bool`/`i32` were proposed but dropped, no control binds either.</summary>
public sealed class UIntSignal
{
    internal nint Handle { get; }
    public PrismTree Tree { get; }

    public UIntSignal(PrismTree tree, uint initial)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        tree.CheckThread(); // the constructor is a native call: right thread, live tree, before it
        Handle = PrismTree.CheckHandle(tree, NativeMethods.prism_signal_u32_new(tree.Handle, initial), nameof(NativeMethods.prism_signal_u32_new));
    }

    public unsafe uint Value
    {
        get
        {
            Tree.CheckThread();
            uint v;
            PrismException.ThrowIfError(NativeMethods.prism_signal_u32_get(Handle, &v));
            return v;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_signal_u32_set(Handle, value));
        }
    }
}
