using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `TableView` column — {title, width}. Mirrors `prism.Column`'s own `{title, width}`; a
/// column becomes a CONTROL column by supplying <see cref="CellButton"/>s for it at construction (they
/// are keyed by (row, col), not carried on the column — see <see cref="TableView"/>).</summary>
public readonly record struct Column(string Title, ushort Width);

/// <summary>One cell of a CONTROL column — an embedded interactive button in the cell at
/// (<paramref name="Row"/>, <paramref name="Col"/>), prism's `DataGridViewButtonColumn` analogue.
/// `Cap` gates the cell's own invoke; `InvokeCaps` is what THIS cell presents on keyboard (Enter)
/// activation (a pointer click presents the viewer's caps instead), mirroring `Button.InvokeCaps`.
/// A column that has any cell button must have one for rows 0..k-1 with no gaps (rows past k stay text
/// cells) — a hole throws <see cref="PrismException"/> from the constructor.</summary>
public readonly record struct CellButton(uint Row, uint Col, string Label, ushort Cap = 0, ushort[]? InvokeCaps = null);

// HAND ADAPTER (class C, 01M1SZMYSK; control columns 01M28J533) from src/cabi/spec.zig's FROZEN tableview
// entry — `init` needs an allocator (like List/TreeView). Cells cross as a FLAT row-major array
// (rows.Length * columns.Length); cell buttons cross as a flat (row, col)-keyed descriptor array.
public sealed class TableView : RowControl, ICellInvoked, IRowContext
{
    private Action<TableView, int?, ushort, ushort>? _context;
    private Action<TableView, uint, uint>? _cellInvoked;
    private bool _registered;

    public unsafe TableView(PrismTree tree, Column[] columns, string[][] rows, CellButton[]? cellButtons = null)
        : base(tree, Create(tree, columns, rows, cellButtons))
    {
    }

    private static unsafe nint Create(PrismTree tree, Column[] columns, string[][] rows, CellButton[]? cellButtons)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(columns);
        ArgumentNullException.ThrowIfNull(rows);
        cellButtons ??= Array.Empty<CellButton>();
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List collides with the bare name
        try
        {
            var colDescs = new PrismTableColumnDesc[columns.Length];
            for (int i = 0; i < columns.Length; i++)
            {
                DescMarshal.PinUtf8(columns[i].Title, handles, out var titlePtr, out var titleLen);
                colDescs[i] = new PrismTableColumnDesc { title_ptr = titlePtr, title_len = titleLen, width = columns[i].Width };
            }
            var cellPtrs = new byte*[rows.Length * columns.Length];
            var cellLens = new nuint[rows.Length * columns.Length];
            for (int r = 0; r < rows.Length; r++)
            {
                if (rows[r] is null) throw new ArgumentNullException(nameof(rows), $"row {r} is null");
                if (rows[r].Length > columns.Length)
                {
                    throw new ArgumentException($"row {r} has {rows[r].Length} cells but the table has {columns.Length} columns", nameof(rows));
                }
                for (int c = 0; c < columns.Length; c++)
                {
                    var text = c < rows[r].Length ? rows[r][c] : string.Empty;
                    DescMarshal.PinUtf8(text, handles, out cellPtrs[r * columns.Length + c], out cellLens[r * columns.Length + c]);
                }
            }
            var btnDescs = new PrismCellButtonDesc[cellButtons.Length];
            for (int i = 0; i < cellButtons.Length; i++)
            {
                DescMarshal.PinUtf8(cellButtons[i].Label, handles, out var labelPtr, out var labelLen);
                DescMarshal.PinCaps(cellButtons[i].InvokeCaps, handles, out var capsPtr, out var capsLen);
                btnDescs[i] = new PrismCellButtonDesc
                {
                    row = cellButtons[i].Row,
                    col = cellButtons[i].Col,
                    label_ptr = labelPtr,
                    label_len = labelLen,
                    cap = cellButtons[i].Cap,
                    invoke_caps_ptr = capsPtr,
                    invoke_caps_len = capsLen,
                };
            }
            fixed (PrismTableColumnDesc* colsPtr = colDescs)
            fixed (byte** cellPtrsPtr = cellPtrs)
            fixed (nuint* cellLensPtr = cellLens)
            fixed (PrismCellButtonDesc* btnPtr = btnDescs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_tableview_new(tree.Handle, colsPtr, (nuint)columns.Length, cellPtrsPtr, cellLensPtr, (nuint)cellPtrs.Length, (nuint)rows.Length, btnPtr, (nuint)btnDescs.Length),
                    nameof(NativeMethods.prism_tableview_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Raised when a control-column cell button fires — by a pointer click on it, or by Enter on
    /// the cell cursor — with the cell's DATA row and column. The row is the one supplied at construction,
    /// so it stays correct under <see cref="ClickHeader"/>'s sort.</summary>
    public event Action<TableView, uint, uint>? CellInvoked
    {
        add
        {
            EnsureRegistered();
            _cellInvoked += value;
        }
        remove => _cellInvoked -= value;
    }

    /// <summary>Raised when the user asks for the table's context menu: a right-click or the Menu key / Shift+F10
    /// (ABI minor 7). <c>row</c> is the DATA row asked about, as supplied at construction (so it is right under a
    /// sort), or null for the header, the blank area below the rows or an empty table; the table has already moved
    /// its row cursor there. <c>x</c>, <c>y</c> are a point in the root's layout space (cells, surface pixels, or
    /// window client pixels natively) that <see cref="ContextMenu.Open"/> takes as it is. With no handler the
    /// request is not taken and the platform keeps its default.</summary>
    public event Action<TableView, int?, ushort, ushort>? Context
    {
        add => AddContextHandler(ref _context, value, SetContextHook);
        remove => RemoveContextHandler(ref _context, value, SetContextHook);
    }

    private unsafe void SetContextHook(bool on) =>
        PrismException.ThrowIfError(NativeMethods.prism_tableview_on_context(Handle, on ? Trampolines.RowContextFn : null));

    void IRowContext.RaiseContext(int? row, ushort x, ushort y) => _context?.Invoke(this, row, x, y);

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tableview_on_cell_invoke(Handle, Trampolines.CellFn));
        _registered = true;
    }

    void ICellInvoked.RaiseCellInvoked(uint row, uint col) => _cellInvoked?.Invoke(this, row, col);

    /// <summary>The data cells of column <paramref name="col"/> take these colours over the table's own style and
    /// under <see cref="RowControl.RowStyle"/> (<see cref="Color.Default"/> leaves a field unset).</summary>
    public void SetColumnStyle(uint col, Color foreground = Color.Default, Color background = Color.Default)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tableview_set_column_style(Handle, col, (byte)foreground, (byte)background));
    }

    /// <summary>The header row's own colours.</summary>
    public void SetHeaderStyle(Color foreground = Color.Default, Color background = Color.Default)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tableview_set_header_style(Handle, (byte)foreground, (byte)background));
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

    /// <summary>Route one keystroke (<see cref="Key"/> constants or a character) through the control's own on_keystroke. Returns whether it was consumed.</summary>
    public unsafe bool SendKey(uint key)
    {
        Tree.CheckThread();
        byte consumed;
        var status = NativeMethods.prism_tableview_key(Handle, key, &consumed);
        Tree.RethrowIfParked(); // a handler fires inside the call: rethrow a parked exception before the status
        PrismException.ThrowIfError(status);
        return consumed != 0;
    }
}
