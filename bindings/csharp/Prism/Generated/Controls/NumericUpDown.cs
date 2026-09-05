using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's numericupdown entry.
/// <summary>Value is either set directly or bound to a FloatSignal (Bind); a raw Value set while bound
/// is PRISM_ERR_STATE (the header's set_<field>-while-bound rule, R5).</summary>
public sealed class NumericUpDown : Control, IFloatChanged
{
    private FloatSignal? _bound;
    private Action<NumericUpDown, float>? _changed;
    private bool _registered;

    public FloatSignal? BoundSignal => _bound;

    public NumericUpDown(PrismTree tree, float min, float max, float step, float value)
        : base(tree, Create(tree, min, max, step, value))
    {
    }

    private static nint Create(PrismTree tree, float min, float max, float step, float value)
    {
        return PrismTree.CheckHandle(tree, NativeMethods.prism_numericupdown_new(tree.Handle, min, max, step, value), nameof(NativeMethods.prism_numericupdown_new));
    }

    public float Value
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_numericupdown_set_value(Handle, value));
        }
    }

    public void Bind(FloatSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_numericupdown_bind_value(Handle, signal.Handle));
        _bound = signal;
    }

    public void Unbind()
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
