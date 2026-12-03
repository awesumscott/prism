using Prism;
using Prism.Controls;

namespace Prism.Tests;

/// <summary>TextBlock.Wrap / RichText.Wrap (01M8SDEFG): word wrap through prism_{textblock,richtext}_set_wrap.
/// Each test pairs "wrap on shows several rows" with "default and cleared show one", so a setter that
/// never reaches the control (or never invalidates measure) fails it.</summary>
public class WrapTests
{
    private static int NonEmptyRows(PrismTree tree, ushort h)
    {
        int n = 0;
        for (ushort y = 0; y < h; y++)
        {
            if (tree.RowText(y).Trim().Length > 0) n++;
        }
        return n;
    }

    [Fact]
    public void TextBlock_Wrap_wraps_to_the_arranged_width_and_clears()
    {
        using var tree = new PrismTree();
        var tb = new TextBlock(tree, "aaa bbb ccc ddd");
        tree.Root = tb;
        tree.Layout(8, 6);
        tree.Frame();
        Assert.Equal(1, NonEmptyRows(tree, 6));

        tb.Wrap = true;
        tree.Layout(8, 6);
        tree.Frame();
        Assert.True(NonEmptyRows(tree, 6) > 1);

        tb.Wrap = false;
        tree.Layout(8, 6);
        tree.Frame();
        Assert.Equal(1, NonEmptyRows(tree, 6));
    }

    [Fact]
    public void RichText_Wrap_wraps_across_runs_and_clears()
    {
        using var tree = new PrismTree();
        var rt = new RichText(tree, new[] { new RichTextRun("aaa bbb "), new RichTextRun("ccc ddd", Color.Red) });
        tree.Root = rt;
        tree.Layout(8, 6);
        tree.Frame();
        Assert.Equal(1, NonEmptyRows(tree, 6));

        rt.Wrap = true;
        tree.Layout(8, 6);
        tree.Frame();
        Assert.True(NonEmptyRows(tree, 6) > 1);

        rt.Wrap = false;
        tree.Layout(8, 6);
        tree.Frame();
        Assert.Equal(1, NonEmptyRows(tree, 6));
    }
}
