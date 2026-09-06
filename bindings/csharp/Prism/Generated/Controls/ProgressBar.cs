using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's progressbar entry.
public sealed class ProgressBar : Control
{
    private FloatSignal? _bound;

    public FloatSignal? BoundSignal => _bound;

    public unsafe ProgressBar(PrismTree tree, string name) : base(tree, Create(tree, name))
    {
    }

    private static unsafe nint Create(PrismTree tree, string name)
    {
        tree.CheckThread();
        var nameBytes = Encoding.UTF8.GetBytes(name);
        fixed (byte* namePtr = nameBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_progressbar_new(tree.Handle, namePtr, (nuint)nameBytes.Length), nameof(NativeMethods.prism_progressbar_new));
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

    public void BindValue(FloatSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_progressbar_bind_value(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindValue()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_progressbar_unbind_value(Handle));
        _bound = null;
    }

}
