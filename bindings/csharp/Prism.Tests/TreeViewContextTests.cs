using Prism.Controls;

namespace Prism.Tests;

/// <summary>TreeView.Context (01M93RDVZ, ABI minor 11): the secondary press and the Menu key reach the program as
/// (visible row?, x, y), the TableView.Context shape for a forest.</summary>
public class TreeViewContextTests
{
    private static TreeView NewTree(PrismTree tree)
    {
        var view = new TreeView(tree, new[]
        {
            new TreeNode("A", new[] { new TreeNode("a1"), new TreeNode("a2") }, Expanded: true),
            new TreeNode("B"),
        });
        tree.Root = view;
        return view;
    }

    [Fact]
    public void Context_reports_the_visible_row_under_the_point_and_null_below_the_rows()
    {
        using var tree = new PrismTree();
        var view = NewTree(tree);
        tree.LayoutPixels(120, 140, PrismTheme.Native);

        var seen = new List<(int? Row, ushort X, ushort Y)>();
        view.Context += (_, row, x, y) => seen.Add((row, x, y));

        var r = tree.PointerEvent(PrismPointerKind.Context, 10, 10); // inside the first row
        Assert.True(r.Consumed);
        Assert.Equal((0, (ushort)10, (ushort)10), Assert.Single(seen));

        tree.PointerEvent(PrismPointerKind.Context, 10, 130); // below the rows
        Assert.Null(seen[1].Row);
    }

    [Fact]
    public void Context_from_the_Menu_key_reports_the_cursor_row_and_a_removed_handler_stops_taking_requests()
    {
        using var tree = new PrismTree();
        var view = NewTree(tree);
        tree.Layout(20, 10);
        tree.SetFocus(view);
        view.SetCursor(1);

        int? row = -1;
        ushort kx = 0, ky = 0;
        Action<TreeView, int?, ushort, ushort> handler = (_, r, x, y) => { row = r; kx = x; ky = y; };
        view.Context += handler;
        Assert.True(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, row);
        Assert.Equal((ushort)2, kx); // "a1" is one indent in
        Assert.Equal((ushort)2, ky); // shown at y 1: bottom-left (2, 2)

        view.Context -= handler;
        row = -1;
        Assert.False(tree.SendKey(Key.ContextMenu)); // no hook: not taken
        Assert.Equal(-1, row);
    }
}
