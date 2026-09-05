using Prism.Native;

namespace Prism.Signals;

/// <summary>A tree-owned f32 Signal (destroyed with the tree — no separate free).</summary>
public sealed class FloatSignal
{
    internal nint Handle { get; }
    public PrismTree Tree { get; }

    public FloatSignal(PrismTree tree, float initial)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        Handle = NativeMethods.prism_signal_f32_new(tree.Handle, initial);
        if (Handle == 0) throw new PrismException(PrismStatus.Oom, "prism_signal_f32_new returned NULL");
    }

    public unsafe float Value
    {
        get
        {
            Tree.CheckThread();
            float v;
            PrismException.ThrowIfError(NativeMethods.prism_signal_f32_get(Handle, &v));
            return v;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_signal_f32_set(Handle, value));
        }
    }
}
