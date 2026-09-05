using Prism.Native;

namespace Prism.Signals;

/// <summary>A tree-owned bool Signal (destroyed with the tree — no separate free).</summary>
public sealed class BoolSignal
{
    internal nint Handle { get; }
    public PrismTree Tree { get; }

    public BoolSignal(PrismTree tree, bool initial)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        Handle = NativeMethods.prism_signal_bool_new(tree.Handle, (byte)(initial ? 1 : 0));
        if (Handle == 0) throw new PrismException(PrismStatus.Oom, "prism_signal_bool_new returned NULL");
    }

    public unsafe bool Value
    {
        get
        {
            Tree.CheckThread();
            byte v;
            PrismException.ThrowIfError(NativeMethods.prism_signal_bool_get(Handle, &v));
            return v != 0;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_signal_bool_set(Handle, (byte)(value ? 1 : 0)));
        }
    }
}
