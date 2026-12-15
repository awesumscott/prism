using Prism.Controls;

namespace Prism.Tests;

/// <summary>List.Context (01M9VDHAT, ABI minor 3): the secondary press and the Menu key reach the program as
/// (row?, x, y), and a menu opened from the handler follows the request's source (keyboard on its first item,
/// pointer on none).</summary>
public class ListContextTests
{
    private static (List List, ContextMenu Menu) New(PrismTree tree)
    {
        var list = new List(tree, new[] { "aa", "bb", "cc" });
        var menu = new ContextMenu(tree, new[] { new MenuItem("Copy"), new MenuItem("Paste") });
        tree.Root = list;
        return (list, menu);
    }

    [Fact]
    public void Context_from_the_Menu_key_reports_the_selected_row_and_a_removed_handler_stops_taking_requests()
    {
        using var tree = new PrismTree();
        var (list, _) = New(tree);
        tree.Layout(20, 10);
        tree.SetFocus(list);
        list.SetSelected(1);

        int? row = -1;
        Action<List, int?, ushort, ushort> handler = (_, r, _, _) => row = r;
        list.Context += handler;
        Assert.True(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, row);

        list.Context -= handler;
        row = -1;
        Assert.False(tree.SendKey(Key.ContextMenu));
        Assert.Equal(-1, row);
    }

    [Fact]
    public void A_menu_opened_from_the_handler_highlights_its_first_item_for_the_keyboard()
    {
        using var tree = new PrismTree();
        var (list, menu) = New(tree);
        tree.Layout(20, 10);
        tree.SetFocus(list);
        list.SetSelected(0);
        list.Context += (_, _, x, y) => menu.Open(x, y);

        Assert.True(tree.SendKey(Key.ContextMenu));
        Assert.Equal(0u, menu.Highlight);
    }

    [Fact]
    public void A_menu_opened_from_the_handler_highlights_nothing_for_the_pointer()
    {
        using var tree = new PrismTree();
        var (list, menu) = New(tree);
        tree.LayoutPixels(120, 140, PrismTheme.Native);
        int? row = null;
        list.Context += (_, r, x, y) => { row = r; menu.Open(x, y); };

        var r = tree.PointerEvent(PrismPointerKind.Context, 10, 10);
        Assert.True(r.Consumed);
        Assert.Equal(0, row);
        Assert.Equal(uint.MaxValue, menu.Highlight);
    }
}
