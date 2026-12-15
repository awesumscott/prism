using System.Runtime.InteropServices;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN list entry — `init(alloc, items)`
// needs an allocator (like TreeView/TableView), which no ArgKind expresses.
public sealed class List : RowControl, IIndexInvoked, IRowContext
{
    private UIntSignal? _bound;
    private Action<List, uint>? _confirmed;
    private bool _registered;
    private Action<List, int?, ushort, ushort>? _context;

    public UIntSignal? BoundSignal => _bound;

    public unsafe List(PrismTree tree, string[] items) : base(tree, Create(tree, items))
    {
    }

    private static unsafe nint Create(PrismTree tree, string[] items)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(items);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // this class IS named List; qualify to disambiguate
        try
        {
            var ptrs = new byte*[items.Length];
            var lens = new nuint[items.Length];
            for (int i = 0; i < items.Length; i++)
            {
                DescMarshal.PinUtf8(items[i], handles, out ptrs[i], out lens[i]);
            }
            fixed (byte** ptrsPtr = ptrs)
            fixed (nuint* lensPtr = lens)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_list_new(tree.Handle, ptrsPtr, lensPtr, (nuint)items.Length),
                    nameof(NativeMethods.prism_list_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Set (or clear, passing null) the selected index. `confirm` also fires <see
    /// cref="Confirmed"/>. PRISM_ERR_STATE while <see cref="BindSelected"/> is bound (R5). An
    /// out-of-range index is PRISM_ERR_ARG (N3, 01M1TAHM6C) -- the ABI boundary's uniform convention,
    /// even though the underlying native `List.setSelected` itself clamps.</summary>
    public void SetSelected(uint? index, bool confirm = false)
    {
        Tree.CheckThread();
        int status = NativeMethods.prism_list_set_selected(Handle, (byte)(index.HasValue ? 1 : 0), index ?? 0, (byte)(confirm ? 1 : 0));
        Tree.RethrowIfParked(); // `confirm` fires Confirmed inside the call: rethrow a parked exception before the status
        PrismException.ThrowIfError(status);
    }

    /// <summary>Named `BindSelected`, not bare `Bind` (N5, 01M1TAHM6C), matching the mechanical
    /// generator's uniform `Bind&lt;Suffix&gt;` rule.</summary>
    public void BindSelected(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): managed twin of the native cross-tree check.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_list_bind_selected(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindSelected()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_list_unbind_selected(Handle));
        _bound = null;
    }

    /// <summary>Enter, or a confirming click, on a row.</summary>
    public event Action<List, uint>? Confirmed
    {
        add
        {
            EnsureRegistered();
            _confirmed += value;
        }
        remove => _confirmed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_list_on_confirm(Handle, Trampolines.IndexFn));
        _registered = true;
    }

    /// <summary>Raised when the user asks for the list's context menu: a right-click or the Menu key / Shift+F10
    /// (ABI minor 3). <c>row</c> is the row asked about (a right-clicked row is selected first), or null for the frame,
    /// the blank area below the rows, or a keyboard request with nothing selected. <c>x</c>, <c>y</c> are a point in
    /// the root's layout space that <see cref="ContextMenu.Open"/> takes as it is. With no handler the request is not
    /// taken and the platform keeps its default.</summary>
    public event Action<List, int?, ushort, ushort>? Context
    {
        add => AddContextHandler(ref _context, value, SetContextHook);
        remove => RemoveContextHandler(ref _context, value, SetContextHook);
    }

    private unsafe void SetContextHook(bool on) =>
        PrismException.ThrowIfError(NativeMethods.prism_list_on_context(Handle, on ? Trampolines.RowContextFn : null));

    void IRowContext.RaiseContext(int? row, ushort x, ushort y) => _context?.Invoke(this, row, x, y);

    void IIndexInvoked.RaiseIndexInvoked(uint index) => _confirmed?.Invoke(this, index);
}
