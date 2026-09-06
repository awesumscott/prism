using System.Runtime.InteropServices;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN list entry — `init(alloc, items)`
// needs an allocator (like TreeView/TableView), which no ArgKind expresses.
public sealed class List : Control, IIndexInvoked
{
    private UIntSignal? _bound;
    private Action<List, uint>? _confirmed;
    private bool _registered;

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
    /// cref="Confirmed"/>. PRISM_ERR_STATE while <see cref="Bind"/> is bound (R5).</summary>
    public void SetSelected(uint? index, bool confirm = false)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_list_set_selected(Handle, (byte)(index.HasValue ? 1 : 0), index ?? 0, (byte)(confirm ? 1 : 0)));
    }

    public void Bind(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_list_bind_selected(Handle, signal.Handle));
        _bound = signal;
    }

    public void Unbind()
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

    void IIndexInvoked.RaiseIndexInvoked(uint index) => _confirmed?.Invoke(this, index);
}
