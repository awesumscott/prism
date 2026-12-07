using Prism.Controls;

namespace Prism.Tests;

/// <summary>TableView.Context (01M8XMBKFP, ABI minor 7): the secondary press and the Menu key reach the program as
/// (data row?, x, y). Pixel rows at the default native metrics: header 6..34, display row n at 34 + 28n.</summary>
public class TableViewContextTests
{
    private static TableView NewTable(PrismTree tree)
    {
        var table = new TableView(
            tree,
            new[] { new Column("Name", 6) },
            new[] { new[] { "c" }, new[] { "a" }, new[] { "b" } });
        tree.Root = table;
        return table;
    }

    [Fact]
    public void Context_reports_the_data_row_under_a_sort_and_null_for_the_header_and_the_blank_area()
    {
        using var tree = new PrismTree();
        var table = NewTable(tree);
        tree.LayoutPixels(120, 140, PrismTheme.Native);
        table.ClickHeader(0);
        table.ClickHeader(0); // descending: c, b, a = data rows 0, 2, 1
        tree.LayoutPixels(120, 140, PrismTheme.Native);

        var seen = new List<(int? Row, ushort X, ushort Y)>();
        table.Context += (_, row, x, y) => seen.Add((row, x, y));

        var r = tree.PointerEvent(PrismPointerKind.Context, 10, 70); // display row 1
        Assert.True(r.Consumed);
        Assert.Equal((2, (ushort)10, (ushort)70), Assert.Single(seen));

        tree.PointerEvent(PrismPointerKind.Context, 10, 10); // the header
        Assert.Null(seen[1].Row);
        tree.PointerEvent(PrismPointerKind.Context, 10, 130); // below the rows
        Assert.Null(seen[2].Row);
    }

    [Fact]
    public void SetContextSynthesis_false_makes_a_right_click_forwarded_with_its_Context_event_one_request()
    {
        using var tree = new PrismTree();
        var table = NewTable(tree);
        var rows = new List<int?>();
        table.Context += (_, row, _, _) => rows.Add(row);

        // Default: the router makes the request from the right button alone.
        tree.LayoutPixels(120, 140, PrismTheme.Native);
        tree.PointerEvent(PrismPointerKind.Down, 10, 70, PrismPointerButton.Secondary);
        tree.PointerEvent(PrismPointerKind.Up, 10, 70, PrismPointerButton.Secondary);
        Assert.Equal(new int?[] { 1 }, rows);

        // A host that also forwards its toolkit's ContextMenu event: off, so one right-click is one request,
        // and it holds across a relayout.
        tree.SetContextSynthesis(false);
        tree.LayoutPixels(120, 140, PrismTheme.Native);
        rows.Clear();
        tree.PointerEvent(PrismPointerKind.Down, 10, 70, PrismPointerButton.Secondary);
        tree.PointerEvent(PrismPointerKind.Up, 10, 70, PrismPointerButton.Secondary);
        tree.PointerEvent(PrismPointerKind.Context, 10, 70);
        Assert.Equal(new int?[] { 1 }, rows);
    }

    [Fact]
    public void Context_from_the_Menu_key_reports_the_cursor_row_and_a_removed_handler_stops_taking_requests()
    {
        using var tree = new PrismTree();
        var table = NewTable(tree);
        tree.Layout(30, 10);
        tree.SetFocus(table);
        table.SetRowCursor(1);

        int? row = -1;
        ushort ky = 0;
        Action<TableView, int?, ushort, ushort> handler = (_, r, _, y) => { row = r; ky = y; };
        table.Context += handler;
        Assert.True(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, row);
        Assert.Equal((ushort)3, ky); // header y 0, row 1 at y 2: bottom-left (0, 3)

        table.Context -= handler;
        row = -1;
        Assert.False(tree.SendKey(Key.ContextMenu)); // no hook: not taken
        Assert.Equal(-1, row);
    }
}
