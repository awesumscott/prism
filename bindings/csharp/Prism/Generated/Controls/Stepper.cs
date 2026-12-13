using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's stepper entry.
public sealed class Stepper : Control, IUInt32Changed
{
    private UIntSignal? _bound;
    private Action<Stepper, uint>? _changed;
    private bool _registered;

    public UIntSignal? BoundSignal => _bound;

    public Stepper(PrismTree tree, uint stepCount, uint current) : base(tree, Create(tree, stepCount, current))
    {
    }

    private static nint Create(PrismTree tree, uint stepCount, uint current)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_stepper_new(tree.Handle, stepCount, current), nameof(NativeMethods.prism_stepper_new));
    }

    public uint Current
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_stepper_set_current(Handle, value);
            Tree.RethrowIfParked();
            PrismException.ThrowIfError(status);
        }
    }

    public void BindStep(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_stepper_bind_step(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindStep()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_stepper_unbind_step(Handle));
        _bound = null;
    }

    public event Action<Stepper, uint>? Changed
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
        PrismException.ThrowIfError(NativeMethods.prism_stepper_on_change(Handle, Trampolines.UInt32Fn));
        _registered = true;
    }

    void IUInt32Changed.RaiseChanged(uint value) => _changed?.Invoke(this, value);
}
