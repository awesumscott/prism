using Prism.Native;

namespace Prism.Controls;

// HAND HALF of PropertyGrid (BUG-F, 01M1T2JKAH) — PropertyGrid's spec.zig entry is mechanical (ctor
// only; the generated half lives in Generated/Controls/PropertyGrid.cs), but `Selected` (a plain field,
// no setSelected method) and `Committed` (on_commit's `(row, new_value)` payload, via the new
// prism_index_str_fn) don't fit the generic Setter/Callback vocabulary — landed 01M1SZMYSK as hand
// exports beside the mechanical entry (spec.zig's module doc comment; NativeMethods.cs's own comment on
// prism_propertygrid_set_selected/on_commit).
public sealed partial class PropertyGrid : IIndexStrChanged
{
    private Action<PropertyGrid, uint, string>? _committed;
    private bool _committedRegistered;

    /// <summary>Set (or clear, passing null) the selected row index.</summary>
    public void SetSelected(uint? index)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_propertygrid_set_selected(Handle, (byte)(index.HasValue ? 1 : 0), index ?? 0));
    }

    /// <summary>Fires with `(row, newValue)` when the user confirms an inline edit (Enter on an editing
    /// selected row).</summary>
    public event Action<PropertyGrid, uint, string>? Committed
    {
        add
        {
            EnsureCommittedRegistered();
            _committed += value;
        }
        remove => _committed -= value;
    }

    private unsafe void EnsureCommittedRegistered()
    {
        if (_committedRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_propertygrid_on_commit(Handle, Trampolines.IndexStrFn));
        _committedRegistered = true;
    }

    void IIndexStrChanged.RaiseIndexStrChanged(uint index, string value) => _committed?.Invoke(this, index, value);
}
