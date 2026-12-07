using Prism.Native;

namespace Prism.Signals;

/// <summary>A tree-owned u8 Signal (destroyed with the tree — no separate free). One of the four signal
/// kinds the control set actually binds (census 2026-09-05); `bool`/`i32` were proposed but dropped —
/// no control binds either.</summary>
public sealed class ByteSignal
{
    internal nint Handle { get; }
    public PrismTree Tree { get; }

    public ByteSignal(PrismTree tree, byte initial)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        tree.CheckThread(); // the constructor is a native call: right thread, live tree, before it
        Handle = PrismTree.CheckHandle(tree, NativeMethods.prism_signal_u8_new(tree.Handle, initial), nameof(NativeMethods.prism_signal_u8_new));
    }

    public unsafe byte Value
    {
        get
        {
            Tree.CheckThread();
            byte v;
            PrismException.ThrowIfError(NativeMethods.prism_signal_u8_get(Handle, &v));
            return v;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_signal_u8_set(Handle, value));
        }
    }
}
