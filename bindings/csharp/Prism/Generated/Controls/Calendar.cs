using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's calendar entry.
public sealed class Calendar : Control
{
    private ByteSignal? _bound;

    public ByteSignal? BoundSignal => _bound;

    public Calendar(PrismTree tree, ushort year, byte month) : base(tree, Create(tree, year, month))
    {
    }

    private static nint Create(PrismTree tree, ushort year, byte month)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_calendar_new(tree.Handle, year, month), nameof(NativeMethods.prism_calendar_new));
    }

    public void BindDay(ByteSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_calendar_bind_day(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindDay()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_calendar_unbind_day(Handle));
        _bound = null;
    }

}
