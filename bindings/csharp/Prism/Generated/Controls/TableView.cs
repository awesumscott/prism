using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `TableView` column — {title, width}. Mirrors `prism.Column` (text columns only; control
/// columns / cell buttons are not wired — see tools/frozen/tableview.zig.txt's header comment).</summary>
public readonly record struct Column(string Title, ushort Width);

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN tableview entry — `init` needs an
// allocator (like List/TreeView). Cells cross as a FLAT row-major array (rows.Length * columns.Length).
public sealed class TableView : Control
{
    public unsafe TableView(PrismTree tree, Column[] columns, string[][] rows)
        : base(tree, Create(tree, columns, rows))
    {
    }

    private static unsafe nint Create(PrismTree tree, Column[] columns, string[][] rows)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(columns);
        ArgumentNullException.ThrowIfNull(rows);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List collides with the bare name
        try
        {
            var colDescs = new NativeMethods.PrismTableColumnDesc[columns.Length];
            for (int i = 0; i < columns.Length; i++)
            {
                DescMarshal.PinUtf8(columns[i].Title, handles, out var titlePtr, out var titleLen);
                colDescs[i] = new NativeMethods.PrismTableColumnDesc { title_ptr = titlePtr, title_len = titleLen, width = columns[i].Width };
            }
            var cellPtrs = new byte*[rows.Length * columns.Length];
            var cellLens = new nuint[rows.Length * columns.Length];
            for (int r = 0; r < rows.Length; r++)
            {
                for (int c = 0; c < columns.Length; c++)
                {
                    var text = c < rows[r].Length ? rows[r][c] : string.Empty;
                    DescMarshal.PinUtf8(text, handles, out cellPtrs[r * columns.Length + c], out cellLens[r * columns.Length + c]);
                }
            }
            fixed (NativeMethods.PrismTableColumnDesc* colsPtr = colDescs)
            fixed (byte** cellPtrsPtr = cellPtrs)
            fixed (nuint* cellLensPtr = cellLens)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_tableview_new(tree.Handle, colsPtr, (nuint)columns.Length, cellPtrsPtr, cellLensPtr, (nuint)cellPtrs.Length, (nuint)rows.Length),
                    nameof(NativeMethods.prism_tableview_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    public void SetRowCursor(uint rowIndex)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tableview_set_row_cursor(Handle, rowIndex));
    }

    /// <summary>Toggle/activate sort on `colIndex`.</summary>
    public void ClickHeader(uint colIndex)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tableview_click_header(Handle, colIndex));
    }

    public unsafe bool SendKey(uint key)
    {
        Tree.CheckThread();
        byte consumed;
        PrismException.ThrowIfError(NativeMethods.prism_tableview_key(Handle, key, &consumed));
        return consumed != 0;
    }
}
