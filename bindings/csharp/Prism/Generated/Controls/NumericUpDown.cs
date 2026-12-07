using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's numericupdown entry.
public sealed class NumericUpDown : Control, IFloatChanged
{
    private FloatSignal? _bound;
    private Action<NumericUpDown, float>? _changed;
    private bool _registered;

    public FloatSignal? BoundSignal => _bound;

    public NumericUpDown(PrismTree tree, float min, float max, float step, float value) : base(tree, Create(tree, min, max, step, value))
    {
    }

    private static nint Create(PrismTree tree, float min, float max, float step, float value)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_numericupdown_new(tree.Handle, min, max, step, value), nameof(NativeMethods.prism_numericupdown_new));
    }

    public float Value
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_numericupdown_set_value(Handle, value);
            Tree.RethrowIfParked();
            PrismException.ThrowIfError(status);
        }
    }

    public void BindValue(FloatSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_numericupdown_bind_value(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindValue()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_numericupdown_unbind_value(Handle));
        _bound = null;
    }

    public event Action<NumericUpDown, float>? Changed
    {
        add
        {
            EnsureRegistered();
            _changed += value;
        }
        remove => _changed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_numericupdown_on_change(Handle, Trampolines.Float32Fn));
        _registered = true;
    }

    void IFloatChanged.RaiseChanged(float value) => _changed?.Invoke(this, value);
}
