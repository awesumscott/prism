using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `PropertyGrid` row — {name, value}. Mirrors `prism.PropertyRow`.</summary>
public readonly record struct PropertyRow(string Name, string Value);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's propertygrid entry (01M1ST0DX). `Selected` (a plain
// field, no setSelected method) + `Committed` (on_commit's `(row, new_value)`, via the new
// prism_index_str_fn) landed 01M1SZMYSK.
public sealed class PropertyGrid : Control, IIndexStrChanged
{
    private Action<PropertyGrid, uint, string>? _committed;
    private bool _registered;

    public unsafe PropertyGrid(PrismTree tree, PropertyRow[] rows) : base(tree, Create(tree, rows))
    {
    }

    private static unsafe nint Create(PrismTree tree, PropertyRow[] rows)
    {
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
            var descs = new PrismPropertyRow[rows.Length];
            for (int i = 0; i < rows.Length; i++)
            {
                DescMarshal.PinUtf8(rows[i].Name, handles, out var namePtr, out var nameLen);
                DescMarshal.PinUtf8(rows[i].Value, handles, out var valuePtr, out var valueLen);
                descs[i] = new PrismPropertyRow
                {
                    name_ptr = namePtr,
                    name_len = nameLen,
                    value_ptr = valuePtr,
                    value_len = valueLen,
                };
            }
            fixed (PrismPropertyRow* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_propertygrid_new(tree.Handle, descsPtr, (nuint)rows.Length),
                    nameof(NativeMethods.prism_propertygrid_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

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
            EnsureRegistered();
            _committed += value;
        }
        remove => _committed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_propertygrid_on_commit(Handle, Trampolines.IndexStrFn));
        _registered = true;
    }

    void IIndexStrChanged.RaiseIndexStrChanged(uint index, string value) => _committed?.Invoke(this, index, value);
}
