using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's pagination entry.
public sealed class Pagination : Control, IUInt32Changed
{
    private UIntSignal? _bound;
    private Action<Pagination, uint>? _changed;
    private bool _registered;

    public UIntSignal? BoundSignal => _bound;

    public Pagination(PrismTree tree, uint pageCount, uint current) : base(tree, Create(tree, pageCount, current))
    {
    }

    private static nint Create(PrismTree tree, uint pageCount, uint current)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_pagination_new(tree.Handle, pageCount, current), nameof(NativeMethods.prism_pagination_new));
    }

    public uint Page
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_pagination_set_page(Handle, value);
            Tree.RethrowIfParked();
            PrismException.ThrowIfError(status);
        }
    }

    public void BindPage(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_pagination_bind_page(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindPage()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_pagination_unbind_page(Handle));
        _bound = null;
    }

    public event Action<Pagination, uint>? Changed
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
        PrismException.ThrowIfError(NativeMethods.prism_pagination_on_change(Handle, Trampolines.UInt32Fn));
        _registered = true;
    }

    void IUInt32Changed.RaiseChanged(uint value) => _changed?.Invoke(this, value);
}
