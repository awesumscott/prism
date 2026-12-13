using System.Runtime.InteropServices;
using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's combobox entry.
public sealed class ComboBox : Control, IUInt32Changed
{
    private UIntSignal? _bound;
    private Action<ComboBox, uint>? _changed;
    private bool _registered;

    public UIntSignal? BoundSignal => _bound;

    public unsafe ComboBox(PrismTree tree, string name, string[] items) : base(tree, Create(tree, name, items))
    {
    }

    private static unsafe nint Create(PrismTree tree, string name, string[] items)
    {
        tree.CheckThread();
        var nameBytes = Encoding.UTF8.GetBytes(name);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
        ArgumentNullException.ThrowIfNull(items);
        var itemsPtrs = new byte*[items.Length];
        var itemsLens = new nuint[items.Length];
        for (int i = 0; i < items.Length; i++)
        {
            DescMarshal.PinUtf8(items[i], handles, out itemsPtrs[i], out itemsLens[i]);
        }
        fixed (byte* namePtr = nameBytes)
        fixed (byte** itemsPtrsPtr = itemsPtrs)
        fixed (nuint* itemsLensPtr = itemsLens)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_combobox_new(tree.Handle, namePtr, (nuint)nameBytes.Length, itemsPtrsPtr, itemsLensPtr, (nuint)items.Length), nameof(NativeMethods.prism_combobox_new));
        }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    public uint Index
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_combobox_set_index(Handle, value);
            Tree.RethrowIfParked();
            PrismException.ThrowIfError(status);
        }
    }

    public void BindIndex(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_combobox_bind_index(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindIndex()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_combobox_unbind_index(Handle));
        _bound = null;
    }

    public event Action<ComboBox, uint>? Changed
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
        PrismException.ThrowIfError(NativeMethods.prism_combobox_on_change(Handle, Trampolines.UInt32Fn));
        _registered = true;
    }

    void IUInt32Changed.RaiseChanged(uint value) => _changed?.Invoke(this, value);
}
