using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `PropertyGrid` row — {name, value}. Mirrors `prism.PropertyRow`.</summary>
public readonly record struct PropertyRow(string Name, string Value);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's propertygrid entry (01M1ST0DX). Ctor only:
// `selected` has no setter method and `on_commit`'s `(row, new_value)` payload doesn't fit any CbKind
// (filed, 01M1SZMYSK).
public sealed class PropertyGrid : Control
{
    public unsafe PropertyGrid(PrismTree tree, PropertyRow[] rows) : base(tree, Create(tree, rows))
    {
    }

    private static unsafe nint Create(PrismTree tree, PropertyRow[] rows)
    {
        var handles = new List<GCHandle>();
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
}
