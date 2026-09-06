using System.Runtime.InteropServices;
using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's combobox entry (01M1ST0DX — class-C descriptor
// arrays). `items` is arena-copied at construction (a retained tree; no add/remove of items later).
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
        var nameBytes = Encoding.UTF8.GetBytes(name);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
            var ptrs = new byte*[items.Length];
            var lens = new nuint[items.Length];
            for (int i = 0; i < items.Length; i++)
            {
                DescMarshal.PinUtf8(items[i], handles, out ptrs[i], out lens[i]);
            }
            fixed (byte* namePtr = nameBytes)
            fixed (byte** ptrsPtr = ptrs)
            fixed (nuint* lensPtr = lens)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_combobox_new(tree.Handle, namePtr, (nuint)nameBytes.Length, ptrsPtr, lensPtr, (nuint)items.Length),
                    nameof(NativeMethods.prism_combobox_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Set the selected index directly. PRISM_ERR_STATE while <see cref="Bind"/> is bound (R5).</summary>
    public uint Index
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_combobox_set_index(Handle, value));
        }
    }

    public void Bind(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_combobox_bind_index(Handle, signal.Handle));
        _bound = signal;
    }

    public void Unbind()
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
