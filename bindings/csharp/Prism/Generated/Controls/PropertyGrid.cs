using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

public readonly record struct PropertyRow(string Name, string Value);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's propertygrid entry.
// PropertyGrid also carries a HAND export beside this mechanical entry (spec.zig's module doc
// comment) -- see bindings/csharp/Prism/Controls/PropertyGrid.Extra.cs for that half.
public sealed partial class PropertyGrid : Control
{
    public unsafe PropertyGrid(PrismTree tree, PropertyRow[] rows) : base(tree, Create(tree, rows))
    {
    }

    private static unsafe nint Create(PrismTree tree, PropertyRow[] rows)
    {
        tree.CheckThread();
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
        ArgumentNullException.ThrowIfNull(rows);
        var rowsDescs = new PrismPropertyRow[rows.Length];
        for (int i = 0; i < rows.Length; i++)
        {
            DescMarshal.PinUtf8(rows[i].Name, handles, out var namePtr, out var nameLen);
            DescMarshal.PinUtf8(rows[i].Value, handles, out var valuePtr, out var valueLen);
            rowsDescs[i] = new PrismPropertyRow
            {
                name_ptr = namePtr,
                name_len = nameLen,
                value_ptr = valuePtr,
                value_len = valueLen,
            };
        }
        fixed (PrismPropertyRow* rowsDescsPtr = rowsDescs)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_propertygrid_new(tree.Handle, rowsDescsPtr, (nuint)rows.Length), nameof(NativeMethods.prism_propertygrid_new));
        }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

}
