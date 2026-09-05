using Prism.Native;

namespace Prism.Signals;

/// <summary>A tree-owned i32 Signal (destroyed with the tree — no separate free).</summary>
public sealed class IntSignal
{
    internal nint Handle { get; }
    public PrismTree Tree { get; }

    public IntSignal(PrismTree tree, int initial)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        Handle = NativeMethods.prism_signal_i32_new(tree.Handle, initial);
        if (Handle == 0) throw new PrismException(PrismStatus.Oom, "prism_signal_i32_new returned NULL");
    }

    public unsafe int Value
    {
        get
        {
            Tree.CheckThread();
            int v;
            PrismException.ThrowIfError(NativeMethods.prism_signal_i32_get(Handle, &v));
            return v;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_signal_i32_set(Handle, value));
        }
    }
}
