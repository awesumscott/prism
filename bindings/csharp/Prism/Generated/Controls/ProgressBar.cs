using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's progressbar entry.
/// <summary>Value is either set directly or bound to a FloatSignal (Bind); a raw Value set while bound
/// is PRISM_ERR_STATE (the header's set_<field>-while-bound rule, R5).</summary>
public sealed class ProgressBar : Control
{
    private FloatSignal? _bound;
    public FloatSignal? BoundSignal => _bound;

    public unsafe ProgressBar(PrismTree tree, string name) : base(tree, Create(tree, name))
    {
    }

    private static unsafe nint Create(PrismTree tree, string name)
    {
        var bytes = Encoding.UTF8.GetBytes(name);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_progressbar_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_progressbar_new));
        }
    }

    public float Value
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_progressbar_set_value(Handle, value));
        }
    }

    public void Bind(FloatSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_progressbar_bind_value(Handle, signal.Handle));
        _bound = signal;
    }

    public void Unbind()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_progressbar_unbind_value(Handle));
        _bound = null;
    }
}
