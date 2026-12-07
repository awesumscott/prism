using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's scrollbar entry.
public sealed class ScrollBar : Control, IFloatChanged
{
    private FloatSignal? _bound;
    private Action<ScrollBar, float>? _changed;
    private bool _registered;

    public FloatSignal? BoundSignal => _bound;

    public ScrollBar(PrismTree tree, Orientation orientation) : base(tree, Create(tree, orientation))
    {
    }

    private static nint Create(PrismTree tree, Orientation orientation)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_scrollbar_new(tree.Handle, (byte)orientation), nameof(NativeMethods.prism_scrollbar_new));
    }

    public float Value
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_scrollbar_set_value(Handle, value);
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
        PrismException.ThrowIfError(NativeMethods.prism_scrollbar_bind_value(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindValue()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_scrollbar_unbind_value(Handle));
        _bound = null;
    }

    public event Action<ScrollBar, float>? Changed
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
        PrismException.ThrowIfError(NativeMethods.prism_scrollbar_on_change(Handle, Trampolines.Float32Fn));
        _registered = true;
    }

    void IFloatChanged.RaiseChanged(float value) => _changed?.Invoke(this, value);
}
